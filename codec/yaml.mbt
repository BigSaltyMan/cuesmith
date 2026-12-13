///|
priv enum YamlNode {
  Null(@syntax.Span)
  Bool(Bool, @syntax.Span)
  Int(BigInt, @syntax.Span)
  Float(@eval.Decimal, String, Bool, @syntax.Span)
  String(String, @syntax.Span)
  Seq(Array[YamlNode], @syntax.Span)
  Map(Array[(String, @syntax.Span, YamlNode)], @syntax.Span)
}

///|
fn YamlNode::span(self : YamlNode) -> @syntax.Span {
  match self {
    Null(sp)
    | Bool(_, sp)
    | Int(_, sp)
    | Float(_, _, _, sp)
    | String(_, sp)
    | Seq(_, sp)
    | Map(_, sp) => sp
  }
}

///|
priv enum YamlTag {
  TagStr
  TagNull
  TagBool
  TagInt
  TagFloat
  TagSeq
  TagMap
}

///|
priv enum YamlChomp {
  Clip
  Strip
  Keep
}

///|
priv suberror YamlParseFail {
  YamlParseFail(@eval.CueError)
}

///|
fn bump_yaml_ast_nodes(
  count : Ref[Int32],
  add : Int32,
  budget : @eval.EvalBudget,
) -> Unit raise YamlParseFail {
  let max_nodes = budget.limits().max_ast_nodes
  if max_nodes < 0 || add > max_nodes - count.val {
    let attempted = if add <= 2147483647 - count.val {
      count.val + add
    } else {
      2147483647
    }
    let msg = @eval.LimitError::AstNodesExceeded(attempted, max_nodes).message()
    raise YamlParseFail(@eval.CueError::new(ResourceLimit, msg))
  }
  count.val += add
}

///|
fn yaml_node_to_expr_with_budget(
  node : YamlNode,
  budget : @eval.EvalBudget,
  count : Ref[Int32],
) -> @syntax.Expr raise YamlParseFail {
  match node {
    Null(sp) => {
      bump_yaml_ast_nodes(count, 1, budget)
      @syntax.Expr::Null(sp)
    }
    Bool(b, sp) => {
      bump_yaml_ast_nodes(count, 1, budget)
      @syntax.Expr::Bool(b, sp)
    }
    Int(n, sp) =>
      if n < 0N {
        bump_yaml_ast_nodes(count, 2, budget)
        @syntax.Expr::Unary(Minus, @syntax.Expr::Int((-n).to_string(), sp), sp)
      } else {
        bump_yaml_ast_nodes(count, 1, budget)
        @syntax.Expr::Int(n.to_string(), sp)
      }
    Float(_, unsigned_raw, is_neg, sp) =>
      if is_neg {
        bump_yaml_ast_nodes(count, 2, budget)
        @syntax.Expr::Unary(Minus, @syntax.Expr::Float(unsigned_raw, sp), sp)
      } else {
        bump_yaml_ast_nodes(count, 1, budget)
        @syntax.Expr::Float(unsigned_raw, sp)
      }
    String(s, sp) => {
      bump_yaml_ast_nodes(count, 1, budget)
      @syntax.Expr::String(s, sp)
    }
    Seq(items, sp) => {
      bump_yaml_ast_nodes(count, 1, budget)
      let elems : Array[@syntax.ListElem] = []
      for item in items {
        elems.push(
          @syntax.ListElem::Expr(
            yaml_node_to_expr_with_budget(item, budget, count),
          ),
        )
      }
      @syntax.Expr::List(elems, None, false, sp)
    }
    Map(entries, sp) => {
      bump_yaml_ast_nodes(count, 1, budget)
      let decls : Array[@syntax.Decl] = []
      for entry in entries {
        let (key, key_span, val_node) = entry
        bump_yaml_ast_nodes(count, 3, budget)
        let val_expr = yaml_node_to_expr_with_budget(val_node, budget, count)
        let field_label : @syntax.FieldLabel = {
          alias_name: None,
          label: @syntax.Label::StringLit(key, key_span),
          constraint: Normal,
          span: key_span,
        }
        let field_span : @syntax.Span = {
          start: key_span.start,
          end: val_expr.span().end,
        }
        decls.push(@syntax.Decl::Field([field_label], val_expr, [], field_span))
      }
      @syntax.Expr::Struct(decls, sp)
    }
  }
}

///|
fn yaml_node_to_value(node : YamlNode) -> @eval.Value {
  match node {
    Null(_) => @eval.Value::Null
    Bool(b, _) => @eval.Value::Bool(b)
    Int(n, _) => @eval.Value::Int(n)
    Float(d, _, _, _) => @eval.Value::Float(d)
    String(s, _) => @eval.Value::String(s)
    Seq(items, _) => {
      let elems : Array[@eval.Value] = []
      for item in items {
        elems.push(yaml_node_to_value(item))
      }
      @eval.Value::List({ elems, tail: None, })
    }
    Map(entries, _) => {
      let fields : Array[@eval.StructField] = []
      for entry in entries {
        let (key, _, val_node) = entry
        fields.push({
          name: key,
          kind: Regular,
          constraint: Normal,
          value: yaml_node_to_value(val_node),
        })
      }
      @eval.Value::Struct(@eval.StructValue::normalized(fields, [], [], false))
    }
  }
}

///|
fn yaml_node_to_value_with_budget(
  node : YamlNode,
  budget : @eval.EvalBudget,
) -> @eval.Value raise YamlParseFail {
  match budget.consume_step() {
    Err(e) =>
      raise YamlParseFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) =>
      raise YamlParseFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match node {
    Null(_) => @eval.Value::Null
    Bool(b, _) => @eval.Value::Bool(b)
    Int(n, _) => @eval.Value::Int(n)
    Float(d, _, _, _) => @eval.Value::Float(d)
    String(s, _) => @eval.Value::String(s)
    Seq(items, _) => {
      let elems : Array[@eval.Value] = []
      for item in items {
        elems.push(yaml_node_to_value_with_budget(item, budget))
      }
      @eval.Value::List({ elems, tail: None, })
    }
    Map(entries, _) => {
      let fields : Array[@eval.StructField] = []
      for entry in entries {
        let (key, _, val_node) = entry
        fields.push({
          name: key,
          kind: Regular,
          constraint: Normal,
          value: yaml_node_to_value_with_budget(val_node, budget),
        })
      }
      @eval.Value::Struct(@eval.StructValue::normalized(fields, [], [], false))
    }
  }
}

///|
fn is_yaml_dec_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_yaml_oct_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '7'
}

///|
fn is_yaml_hex_digit(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'f') ||
  (ch >= 'A' && ch <= 'F')
}

///|
fn is_yaml_nonfinite_float(s : String) -> Bool {
  s == ".inf" ||
  s == ".Inf" ||
  s == ".INF" ||
  s == "+.inf" ||
  s == "+.Inf" ||
  s == "+.INF" ||
  s == "-.inf" ||
  s == "-.Inf" ||
  s == "-.INF" ||
  s == ".nan" ||
  s == ".NaN" ||
  s == ".NAN"
}

///|
fn is_yaml_null_token(s : String) -> Bool {
  s.is_empty() || s == "null" || s == "Null" || s == "NULL" || s == "~"
}

///|
fn parse_yaml_bool_token(s : String) -> Bool? {
  if s == "true" || s == "True" || s == "TRUE" {
    Some(true)
  } else if s == "false" || s == "False" || s == "FALSE" {
    Some(false)
  } else {
    None
  }
}

///|
fn parse_yaml_int_token(s : String) -> BigInt? {
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 {
    return None
  }
  // YAML 1.2 Core Schema: 0o[0-7]+
  if len >= 3 && chars[0] == '0' && chars[1] == 'o' {
    let sb = StringBuilder()
    for i in 2..<len {
      if !is_yaml_oct_digit(chars[i]) {
        return None
      }
      sb.write_char(chars[i])
    }
    let parsed = @string.parse_bigint(sb.to_string(), radix=8) catch {
      _ => return None
    }
    return Some(parsed)
  }
  // YAML 1.2 Core Schema: 0x[0-9a-fA-F]+
  if len >= 3 && chars[0] == '0' && chars[1] == 'x' {
    let sb = StringBuilder()
    for i in 2..<len {
      if !is_yaml_hex_digit(chars[i]) {
        return None
      }
      sb.write_char(chars[i])
    }
    let parsed = @string.parse_bigint(sb.to_string(), radix=16) catch {
      _ => return None
    }
    return Some(parsed)
  }
  // YAML 1.2 Core Schema: [-+]?[0-9]+
  let mut idx = 0
  let mut neg = false
  if chars[0] == '-' {
    neg = true
    idx = 1
  } else if chars[0] == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let sb = StringBuilder()
  for i in idx..<len {
    if !is_yaml_dec_digit(chars[i]) {
      return None
    }
    sb.write_char(chars[i])
  }
  let mag = @string.parse_bigint(sb.to_string(), radix=10) catch {
    _ => return None
  }
  Some(if neg { -mag } else { mag })
}

///|
/// Matches YAML 1.2 Core Schema finite float syntax.
/// When `require_dot_or_exp` is true (plain untagged scalar), requires `.` or `e`/`E`.
/// Returns `Some((unsigned_raw, is_neg))` when syntactically valid.
fn match_yaml_float_syntax(
  s : String,
  require_dot_or_exp : Bool,
) -> (String, Bool)? {
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  if chars[0] == '-' {
    neg = true
    idx = 1
  } else if chars[0] == '+' {
    idx = 1
  }
  if idx >= len {
    return None
  }
  let start_unsigned = idx
  let mut has_dot = false
  let mut has_exp = false
  if chars[idx] == '.' {
    has_dot = true
    idx += 1
    let frac_start = idx
    while idx < len && is_yaml_dec_digit(chars[idx]) {
      idx += 1
    }
    if idx == frac_start {
      return None
    }
  } else if is_yaml_dec_digit(chars[idx]) {
    while idx < len && is_yaml_dec_digit(chars[idx]) {
      idx += 1
    }
    if idx < len && chars[idx] == '.' {
      has_dot = true
      idx += 1
      while idx < len && is_yaml_dec_digit(chars[idx]) {
        idx += 1
      }
    }
  } else {
    return None
  }
  if idx < len && (chars[idx] == 'e' || chars[idx] == 'E') {
    has_exp = true
    idx += 1
    if idx < len && (chars[idx] == '+' || chars[idx] == '-') {
      idx += 1
    }
    let exp_start = idx
    while idx < len && is_yaml_dec_digit(chars[idx]) {
      idx += 1
    }
    if idx == exp_start {
      return None
    }
  }
  if idx != len {
    return None
  }
  if require_dot_or_exp && !has_dot && !has_exp {
    return None
  }
  let sb = StringBuilder()
  for i in start_unsigned..<len {
    sb.write_char(chars[i])
  }
  if !has_dot && !has_exp {
    sb.write_string(".0")
  }
  Some((sb.to_string(), neg))
}

///|
fn resolve_yaml_float(
  raw : String,
  require_dot_or_exp : Bool,
  span : @syntax.Span,
) -> YamlNode? raise YamlParseFail {
  if is_yaml_nonfinite_float(raw) {
    raise YamlParseFail(
      @eval.CueError::new(
        InvalidOp,
        "non-finite YAML float '\{raw}' is not supported",
        span~,
      ),
    )
  }
  match match_yaml_float_syntax(raw, require_dot_or_exp) {
    None => None
    Some((unsigned_raw, neg)) =>
      match @eval.parse_decimal_literal(unsigned_raw) {
        Err(msg) =>
          raise YamlParseFail(
            @eval.CueError::new(
              InvalidOp,
              "invalid YAML float '\{raw}': \{msg}",
              span~,
            ),
          )
        Ok(d) => {
          let signed = if neg { d.neg() } else { d }
          Some(YamlNode::Float(signed, unsigned_raw, neg, span))
        }
      }
  }
}

///|
fn resolve_yaml_plain_scalar(
  raw : String,
  span : @syntax.Span,
) -> YamlNode raise YamlParseFail {
  if is_yaml_null_token(raw) {
    return YamlNode::Null(span)
  }
  match parse_yaml_bool_token(raw) {
    Some(b) => return YamlNode::Bool(b, span)
    None => ()
  }
  match parse_yaml_int_token(raw) {
    Some(n) => return YamlNode::Int(n, span)
    None => ()
  }
  match resolve_yaml_float(raw, true, span) {
    Some(node) => return node
    None => ()
  }
  YamlNode::String(raw, span)
}

///|
fn apply_yaml_tag_to_scalar(
  tag : YamlTag,
  raw : String,
  span : @syntax.Span,
) -> YamlNode raise YamlParseFail {
  match tag {
    TagStr => YamlNode::String(raw, span)
    TagNull =>
      if is_yaml_null_token(raw) {
        YamlNode::Null(span)
      } else {
        raise YamlParseFail(
          @eval.CueError::new(
            SyntaxError,
            "invalid !!null value '\{raw}'",
            span~,
          ),
        )
      }
    TagBool =>
      match parse_yaml_bool_token(raw) {
        Some(b) => YamlNode::Bool(b, span)
        None =>
          raise YamlParseFail(
            @eval.CueError::new(
              SyntaxError,
              "invalid !!bool value '\{raw}'",
              span~,
            ),
          )
      }
    TagInt =>
      match parse_yaml_int_token(raw) {
        Some(n) => YamlNode::Int(n, span)
        None =>
          raise YamlParseFail(
            @eval.CueError::new(
              SyntaxError,
              "invalid !!int value '\{raw}'",
              span~,
            ),
          )
      }
    TagFloat =>
      match resolve_yaml_float(raw, false, span) {
        Some(node) => node
        None =>
          raise YamlParseFail(
            @eval.CueError::new(
              SyntaxError,
              "invalid !!float value '\{raw}'",
              span~,
            ),
          )
      }
    TagSeq =>
      raise YamlParseFail(
        @eval.CueError::new(
          SyntaxError,
          "!!seq tag cannot be applied to scalar",
          span~,
        ),
      )
    TagMap =>
      raise YamlParseFail(
        @eval.CueError::new(
          SyntaxError,
          "!!map tag cannot be applied to scalar",
          span~,
        ),
      )
  }
}

///|
priv struct YamlParser {
  chars : Array[Char]
  mut idx : Int32
  mut offset : Int32
  mut line : Int32
  mut col : Int32
  budget : @eval.EvalBudget
  mut nodes : Int32
  anchors : Map[String, YamlNode]
  active_anchors : Array[String]
}

///|
fn YamlParser::new(source : String, budget : @eval.EvalBudget) -> YamlParser {
  let chars : Array[Char] = []
  let mut offset = 0
  let mut first = true
  for ch in source {
    if first && ch == '\u{FEFF}' {
      first = false
      offset = 3
      continue
    }
    first = false
    chars.push(ch)
  }
  {
    chars,
    idx: 0,
    offset,
    line: 1,
    col: 1,
    budget,
    nodes: 0,
    anchors: Map([]),
    active_anchors: [],
  }
}

///|
fn YamlParser::pos(self : YamlParser) -> @syntax.Position {
  { offset: self.offset, line: self.line, column: self.col, }
}

///|
fn YamlParser::peek(self : YamlParser) -> Char? {
  if self.idx < self.chars.length() {
    Some(self.chars[self.idx])
  } else {
    None
  }
}

///|
fn YamlParser::peek_at(self : YamlParser, delta : Int32) -> Char? {
  let i = self.idx + delta
  if i >= 0 && i < self.chars.length() {
    Some(self.chars[i])
  } else {
    None
  }
}

///|
fn YamlParser::advance(self : YamlParser) -> Char? {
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
fn is_yaml_break(ch : Char) -> Bool {
  ch == '\n' || ch == '\r'
}

///|
fn is_yaml_hspace(ch : Char) -> Bool {
  ch == ' ' || ch == '\t'
}

///|
fn is_yaml_ws_or_eof(ch : Char?) -> Bool {
  match ch {
    None => true
    Some(c) => c == ' ' || c == '\t' || c == '\n' || c == '\r'
  }
}

///|
fn YamlParser::consume_break(self : YamlParser) -> Bool {
  match self.peek() {
    Some('\r') => {
      let _ = self.advance()
      if self.peek() == Some('\n') {
        let _ = self.advance()
      } else {
        self.line += 1
        self.col = 1
      }
      true
    }
    Some('\n') => {
      let _ = self.advance()
      true
    }
    _ => false
  }
}

///|
fn YamlParser::fail(
  self : YamlParser,
  start : @syntax.Position,
  message : String,
) -> Unit raise YamlParseFail {
  let end = self.pos()
  raise YamlParseFail(
    @eval.CueError::new(SyntaxError, message, span={ start, end, }),
  )
}

///|
fn YamlParser::step(self : YamlParser) -> Unit raise YamlParseFail {
  match self.budget.consume_step() {
    Err(e) =>
      raise YamlParseFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn YamlParser::count_node(self : YamlParser) -> Unit raise YamlParseFail {
  let next = self.nodes + 1
  let max_nodes = self.budget.limits().max_ast_nodes
  if next > max_nodes {
    let msg = @eval.LimitError::AstNodesExceeded(next, max_nodes).message()
    raise YamlParseFail(@eval.CueError::new(ResourceLimit, msg))
  }
  self.nodes = next
}

///|
fn YamlParser::enter_depth(self : YamlParser) -> Unit raise YamlParseFail {
  match self.budget.enter_depth() {
    Err(e) =>
      raise YamlParseFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn YamlParser::skip_hspaces(self : YamlParser) -> Unit {
  while self.peek() is Some(ch) && is_yaml_hspace(ch) {
    let _ = self.advance()
  }
}

///|
fn YamlParser::skip_spaces_only(self : YamlParser) -> Int32 {
  let mut count = 0
  while self.peek() == Some(' ') {
    let _ = self.advance()
    count += 1
  }
  count
}

///|
fn YamlParser::skip_comment_to_eol(self : YamlParser) -> Unit {
  if self.peek() == Some('#') {
    while self.peek() is Some(ch) && !is_yaml_break(ch) {
      let _ = self.advance()
    }
  }
}

///|
fn YamlParser::is_doc_marker_at_bol(self : YamlParser, marker : Char) -> Bool {
  self.col == 1 &&
  self.peek_at(0) == Some(marker) &&
  self.peek_at(1) == Some(marker) &&
  self.peek_at(2) == Some(marker) &&
  is_yaml_ws_or_eof(self.peek_at(3))
}

///|
fn YamlParser::is_doc_start_at_bol(self : YamlParser) -> Bool {
  self.is_doc_marker_at_bol('-')
}

///|
fn YamlParser::is_doc_end_at_bol(self : YamlParser) -> Bool {
  self.is_doc_marker_at_bol('.')
}

///|
fn YamlParser::is_seq_indicator_here(self : YamlParser) -> Bool {
  self.peek() == Some('-') && is_yaml_ws_or_eof(self.peek_at(1))
}

///|
/// Skips blank lines and comment-only lines starting from BOL.
/// Leaves cursor at BOL of the next content line, or at EOF.
fn YamlParser::skip_blank_and_comment_lines(
  self : YamlParser,
) -> Unit raise YamlParseFail {
  while self.peek() is Some(_) {
    self.step()
    let mut i = self.idx
    let len = self.chars.length()
    while i < len && is_yaml_hspace(self.chars[i]) {
      i += 1
    }
    if i >= len {
      while self.idx < len {
        let _ = self.advance()
      }
      break
    }
    let ch = self.chars[i]
    if ch == '#' || is_yaml_break(ch) {
      while self.idx < i {
        let _ = self.advance()
      }
      self.skip_comment_to_eol()
      let _ = self.consume_break()
    } else {
      break
    }
  }
}

///|
/// Inspects indentation at BOL without consuming.
/// Rejects tab indentation on content lines.
fn YamlParser::peek_content_indent(
  self : YamlParser,
) -> Int32 raise YamlParseFail {
  let mut i = self.idx
  let len = self.chars.length()
  let mut spaces = 0
  while i < len {
    let ch = self.chars[i]
    if ch == ' ' {
      spaces += 1
      i += 1
    } else if ch == '\t' {
      let err_pos : @syntax.Position = {
        offset: self.offset + spaces,
        line: self.line,
        column: self.col + spaces,
      }
      raise YamlParseFail(
        @eval.CueError::new(
          SyntaxError,
          "tab indentation is not allowed in YAML",
          span={ start: err_pos, end: err_pos, },
        ),
      )
    } else {
      break
    }
  }
  spaces
}

///|
fn YamlParser::parse_hex_n(
  self : YamlParser,
  count : Int32,
  esc_start : @syntax.Position,
  label : String,
) -> Int32 raise YamlParseFail {
  let mut val = 0
  for _ in 0..<count {
    match self.advance() {
      Some(ch) =>
        match json_hex_val(ch) {
          Some(d) => val = (val << 4) | d
          None => self.fail(esc_start, "invalid hex digit in YAML \{label}")
        }
      None => self.fail(esc_start, "incomplete YAML \{label}")
    }
  }
  val
}

///|
fn YamlParser::parse_double_quoted(
  self : YamlParser,
) -> (String, @syntax.Span) raise YamlParseFail {
  let start = self.pos()
  let _ = self.advance() // '"'
  let buf = StringBuilder()
  let pending_ws = StringBuilder()
  while true {
    self.step()
    let ch_pos = self.pos()
    match self.peek() {
      None => self.fail(start, "unterminated YAML double-quoted string")
      Some('"') => {
        let _ = self.advance()
        buf.write_string(pending_ws.to_string())
        return (buf.to_string(), { start, end: self.pos(), })
      }
      Some(' ') | Some('\t') => pending_ws.write_char(self.advance().unwrap())
      Some('\r') | Some('\n') => {
        // Discard unescaped trailing whitespace before line break.
        pending_ws.reset()
        let mut breaks = 0
        while true {
          if self.consume_break() {
            breaks += 1
            while self.peek() is Some(c) && is_yaml_hspace(c) {
              let _ = self.advance()
            }
          } else {
            break
          }
        }
        if breaks == 1 {
          buf.write_char(' ')
        } else {
          for _ in 1..<breaks {
            buf.write_char('\n')
          }
        }
      }
      Some('\\') => {
        buf.write_string(pending_ws.to_string())
        pending_ws.reset()
        let _ = self.advance()
        match self.peek() {
          None => self.fail(ch_pos, "unterminated escape in YAML string")
          Some('\r') | Some('\n') => {
            let _ = self.consume_break()
            while self.peek() is Some(c) && is_yaml_hspace(c) {
              let _ = self.advance()
            }
          }
          Some(esc) => {
            let _ = self.advance()
            match esc {
              '0' => buf.write_char('\u{0000}')
              'a' => buf.write_char('\u{0007}')
              'b' => buf.write_char('\u{0008}')
              't' | '\t' => buf.write_char('\t')
              'n' => buf.write_char('\n')
              'v' => buf.write_char('\u{000b}')
              'f' => buf.write_char('\u{000c}')
              'r' => buf.write_char('\r')
              'e' => buf.write_char('\u{001b}')
              ' ' => buf.write_char(' ')
              '"' => buf.write_char('"')
              '/' => buf.write_char('/')
              '\\' => buf.write_char('\\')
              'N' => buf.write_char('\u{0085}')
              '_' => buf.write_char('\u{00a0}')
              'L' => buf.write_char('\u{2028}')
              'P' => buf.write_char('\u{2029}')
              'x' => {
                let cp = self.parse_hex_n(2, ch_pos, "\\x escape")
                match cp.to_char() {
                  Some(c) => buf.write_char(c)
                  None => self.fail(ch_pos, "invalid \\x character")
                }
              }
              'u' => {
                let u1 = self.parse_hex_n(4, ch_pos, "\\u escape")
                if u1 >= 0xD800 && u1 <= 0xDBFF {
                  let low_pos = self.pos()
                  if self.advance() != Some('\\') || self.advance() != Some('u') {
                    self.fail(
                      ch_pos, "unpaired high UTF-16 surrogate in YAML string",
                    )
                  }
                  let u2 = self.parse_hex_n(4, low_pos, "\\u escape")
                  if u2 < 0xDC00 || u2 > 0xDFFF {
                    self.fail(
                      ch_pos, "invalid low UTF-16 surrogate in YAML string",
                    )
                  }
                  let cp = 0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00)
                  match cp.to_char() {
                    Some(c) => buf.write_char(c)
                    None => self.fail(ch_pos, "invalid Unicode scalar value")
                  }
                } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
                  self.fail(
                    ch_pos, "unpaired low UTF-16 surrogate in YAML string",
                  )
                } else {
                  match u1.to_char() {
                    Some(c) => buf.write_char(c)
                    None => self.fail(ch_pos, "invalid Unicode scalar value")
                  }
                }
              }
              'U' => {
                let cp = self.parse_hex_n(8, ch_pos, "\\U escape")
                if cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) {
                  self.fail(
                    ch_pos, "invalid Unicode code point in YAML \\U escape",
                  )
                }
                match cp.to_char() {
                  Some(c) => buf.write_char(c)
                  None => self.fail(ch_pos, "invalid Unicode scalar value")
                }
              }
              other =>
                self.fail(ch_pos, "invalid YAML escape sequence '\\\{other}'")
            }
          }
        }
      }
      Some(_) => {
        buf.write_string(pending_ws.to_string())
        pending_ws.reset()
        buf.write_char(self.advance().unwrap())
      }
    }
  }
  ("", { start, end: self.pos(), })
}

///|
fn YamlParser::parse_single_quoted(
  self : YamlParser,
) -> (String, @syntax.Span) raise YamlParseFail {
  let start = self.pos()
  let _ = self.advance() // '\''
  let buf = StringBuilder()
  let pending_ws = StringBuilder()
  while true {
    self.step()
    match self.peek() {
      None => self.fail(start, "unterminated YAML single-quoted string")
      Some('\'') => {
        let _ = self.advance()
        if self.peek() == Some('\'') {
          let _ = self.advance()
          buf.write_string(pending_ws.to_string())
          pending_ws.reset()
          buf.write_char('\'')
        } else {
          buf.write_string(pending_ws.to_string())
          return (buf.to_string(), { start, end: self.pos(), })
        }
      }
      Some(' ') | Some('\t') => pending_ws.write_char(self.advance().unwrap())
      Some('\r') | Some('\n') => {
        pending_ws.reset()
        let mut breaks = 0
        while true {
          if self.consume_break() {
            breaks += 1
            while self.peek() is Some(c) && is_yaml_hspace(c) {
              let _ = self.advance()
            }
          } else {
            break
          }
        }
        if breaks == 1 {
          buf.write_char(' ')
        } else {
          for _ in 1..<breaks {
            buf.write_char('\n')
          }
        }
      }
      Some(_) => {
        buf.write_string(pending_ws.to_string())
        pending_ws.reset()
        buf.write_char(self.advance().unwrap())
      }
    }
  }
  ("", { start, end: self.pos(), })
}

///|
fn YamlParser::parse_tag(
  self : YamlParser,
  in_flow : Bool,
) -> (YamlTag, @syntax.Span) raise YamlParseFail {
  let start = self.pos()
  let buf = StringBuilder()
  if self.peek() == Some('!') && self.peek_at(1) == Some('<') {
    buf.write_char(self.advance().unwrap())
    buf.write_char(self.advance().unwrap())
    let mut closed = false
    while self.peek() is Some(ch) && !is_yaml_hspace(ch) && !is_yaml_break(ch) {
      let c = self.advance().unwrap()
      buf.write_char(c)
      if c == '>' {
        closed = true
        break
      }
    }
    if !closed {
      self.fail(start, "unterminated verbatim YAML tag '\{buf.to_string()}'")
    }
    let valid_after = match self.peek() {
      None | Some(' ') | Some('\t') | Some('\n') | Some('\r') => true
      Some(',') | Some(']') | Some('}') => in_flow
      Some(':') =>
        match self.peek_at(1) {
          None | Some(' ') | Some('\t') | Some('\n') | Some('\r') => true
          Some(',') | Some(']') | Some('}') => in_flow
          _ => false
        }
      _ => false
    }
    if !valid_after {
      self.fail(
        self.pos(),
        "expected whitespace or delimiter after verbatim YAML tag",
      )
    }
  } else {
    while self.peek() is Some(ch) &&
          !is_yaml_hspace(ch) &&
          !is_yaml_break(ch) &&
          ch != ',' &&
          ch != '[' &&
          ch != ']' &&
          ch != '{' &&
          ch != '}' {
      buf.write_char(self.advance().unwrap())
    }
  }
  let raw = buf.to_string()
  let span : @syntax.Span = { start, end: self.pos(), }
  let tag = match raw {
    "!!str" | "!<tag:yaml.org,2002:str>" => TagStr
    "!!null" | "!<tag:yaml.org,2002:null>" => TagNull
    "!!bool" | "!<tag:yaml.org,2002:bool>" => TagBool
    "!!int" | "!<tag:yaml.org,2002:int>" => TagInt
    "!!float" | "!<tag:yaml.org,2002:float>" => TagFloat
    "!!seq" | "!<tag:yaml.org,2002:seq>" => TagSeq
    "!!map" | "!<tag:yaml.org,2002:map>" => TagMap
    _ => {
      self.fail(start, "unsupported YAML tag '\{raw}'")
      TagStr
    }
  }
  (tag, span)
}

///|
fn YamlParser::parse_block_scalar(
  self : YamlParser,
  parent_indent : Int32,
) -> (String, @syntax.Span) raise YamlParseFail {
  let start = self.pos()
  let style = self.advance().unwrap() // '|' or '>'
  let is_folded = style == '>'
  let mut chomp = YamlChomp::Clip
  let mut has_chomp = false
  let mut explicit_indent = 0
  while self.peek() is Some(ch) && !is_yaml_hspace(ch) && !is_yaml_break(ch) {
    if ch == '-' {
      if has_chomp {
        self.fail(self.pos(), "duplicate chomping indicator in block scalar")
      }
      chomp = Strip
      has_chomp = true
      let _ = self.advance()
    } else if ch == '+' {
      if has_chomp {
        self.fail(self.pos(), "duplicate chomping indicator in block scalar")
      }
      chomp = Keep
      has_chomp = true
      let _ = self.advance()
    } else if ch >= '1' && ch <= '9' {
      if explicit_indent != 0 {
        self.fail(self.pos(), "duplicate indentation indicator in block scalar")
      }
      explicit_indent = ch.to_int() - '0'.to_int()
      let _ = self.advance()
    } else if ch == '0' {
      self.fail(self.pos(), "block scalar indentation indicator cannot be 0")
    } else {
      self.fail(self.pos(), "invalid character '\{ch}' in block scalar header")
    }
  }
  self.skip_hspaces()
  if self.peek() == Some('#') {
    self.skip_comment_to_eol()
  }
  match self.peek() {
    None => return ("", { start, end: self.pos(), })
    Some(ch) if is_yaml_break(ch) => {
      let _ = self.consume_break()
    }
    Some(ch) =>
      self.fail(
        self.pos(),
        "unexpected character '\{ch}' after block scalar header",
      )
  }
  let base_indent = if parent_indent < 0 { 0 } else { parent_indent }
  let min_content_indent = if parent_indent < 0 { 0 } else { parent_indent + 1 }
  let mut content_indent = if explicit_indent > 0 {
    base_indent + explicit_indent
  } else {
    -1
  }
  // Each collected line: (is_blank, text_after_content_indent, had_break)
  // Leading blank lines before content_indent is known store (space_count, had_break).
  let leading_blank_spaces : Array[(Int32, Bool)] = []
  let lines : Array[(Bool, String, Bool)] = []
  let mut max_leading_spaces = 0
  while self.peek() is Some(_) {
    self.step()
    let line_start_idx = self.idx
    let line_start_offset = self.offset
    let line_start_line = self.line
    let line_start_col = self.col
    let mut spaces = 0
    while self.peek() == Some(' ') {
      let _ = self.advance()
      spaces += 1
    }
    match self.peek() {
      None => {
        // Space-only final line without newline
        if content_indent < 0 {
          leading_blank_spaces.push((spaces, false))
          if spaces > max_leading_spaces {
            max_leading_spaces = spaces
          }
        } else if spaces > content_indent {
          let extra = StringBuilder()
          for _ in content_indent..<spaces {
            extra.write_char(' ')
          }
          lines.push((false, extra.to_string(), false))
        } else if spaces > 0 {
          lines.push((true, "", false))
        }
        break
      }
      Some(ch) if is_yaml_break(ch) => {
        let _ = self.consume_break()
        if content_indent < 0 {
          leading_blank_spaces.push((spaces, true))
          if spaces > max_leading_spaces {
            max_leading_spaces = spaces
          }
        } else if spaces > content_indent {
          let extra = StringBuilder()
          for _ in content_indent..<spaces {
            extra.write_char(' ')
          }
          lines.push((false, extra.to_string(), true))
        } else {
          lines.push((true, "", true))
        }
      }
      Some('\t') => {
        // Tab is allowed ONLY if spaces >= content_indent (and content_indent is known or spaces >= min_content_indent).
        let needed = if content_indent >= 0 {
          content_indent
        } else {
          min_content_indent
        }
        if spaces < needed {
          if spaces < min_content_indent {
            // Dedented line starting with tab - restore cursor so outer parser rejects tab indent.
            self.idx = line_start_idx
            self.offset = line_start_offset
            self.line = line_start_line
            self.col = line_start_col
            break
          }
          self.fail(self.pos(), "tab indentation is not allowed in YAML")
        }
        if content_indent < 0 {
          if spaces < max_leading_spaces {
            self.fail(
              self.pos(),
              "leading blank line in block scalar is more indented than content",
            )
          }
          content_indent = spaces
          for lb_entry in leading_blank_spaces {
            lines.push((true, "", lb_entry.1))
          }
        }
        let lb = StringBuilder()
        for _ in content_indent..<spaces {
          lb.write_char(' ')
        }
        while self.peek() is Some(c) && !is_yaml_break(c) {
          lb.write_char(self.advance().unwrap())
        }
        let had_break = self.consume_break()
        lines.push((false, lb.to_string(), had_break))
      }
      Some(_) => {
        // Non-space content character
        if content_indent < 0 {
          if spaces < min_content_indent ||
            (
              parent_indent < 0 &&
              spaces == 0 &&
              (
                (
                  self.peek_at(0) == Some('-') &&
                  self.peek_at(1) == Some('-') &&
                  self.peek_at(2) == Some('-') &&
                  is_yaml_ws_or_eof(self.peek_at(3))
                ) ||
                (
                  self.peek_at(0) == Some('.') &&
                  self.peek_at(1) == Some('.') &&
                  self.peek_at(2) == Some('.') &&
                  is_yaml_ws_or_eof(self.peek_at(3))
                )
              )
            ) {
            self.idx = line_start_idx
            self.offset = line_start_offset
            self.line = line_start_line
            self.col = line_start_col
            break
          }
          if spaces < max_leading_spaces {
            self.fail(
              self.pos(),
              "leading blank line in block scalar is more indented than content",
            )
          }
          content_indent = spaces
          for lb_entry in leading_blank_spaces {
            lines.push((true, "", lb_entry.1))
          }
        } else if spaces < content_indent ||
          (
            content_indent == 0 &&
            spaces == 0 &&
            (
              (
                self.peek_at(0) == Some('-') &&
                self.peek_at(1) == Some('-') &&
                self.peek_at(2) == Some('-') &&
                is_yaml_ws_or_eof(self.peek_at(3))
              ) ||
              (
                self.peek_at(0) == Some('.') &&
                self.peek_at(1) == Some('.') &&
                self.peek_at(2) == Some('.') &&
                is_yaml_ws_or_eof(self.peek_at(3))
              )
            )
          ) {
          self.idx = line_start_idx
          self.offset = line_start_offset
          self.line = line_start_line
          self.col = line_start_col
          break
        }
        let lb = StringBuilder()
        for _ in content_indent..<spaces {
          lb.write_char(' ')
        }
        while self.peek() is Some(c) && !is_yaml_break(c) {
          lb.write_char(self.advance().unwrap())
        }
        let had_break = self.consume_break()
        lines.push((false, lb.to_string(), had_break))
      }
    }
  }
  let span : @syntax.Span = { start, end: self.pos(), }
  // If no content line was ever found, only leading blank lines exist.
  if content_indent < 0 {
    match chomp {
      Keep => {
        let out = StringBuilder()
        for lb_entry in leading_blank_spaces {
          if lb_entry.1 {
            out.write_char('\n')
          }
        }
        return (out.to_string(), span)
      }
      Clip | Strip => return ("", span)
    }
  }
  // Find last non-blank content line index.
  let mut last_content = -1
  for i, entry in lines {
    if !entry.0 {
      last_content = i
    }
  }
  if last_content < 0 {
    match chomp {
      Keep => {
        let out = StringBuilder()
        for entry in lines {
          if entry.2 {
            out.write_char('\n')
          }
        }
        return (out.to_string(), span)
      }
      Clip | Strip => return ("", span)
    }
  }
  let out = StringBuilder()
  if !is_folded {
    for i in 0..<=last_content {
      if i > 0 {
        out.write_char('\n')
      }
      out.write_string(lines[i].1)
    }
  } else {
    // Folded block scalar ('>') per YAML 1.2 section 8.1.3.
    let mut prev_kind = 0 // 0 = start, 1 = normal, 2 = more-indented
    let mut blank_run = 0
    for i in 0..<=last_content {
      let (is_blank, text, _) = lines[i]
      if is_blank {
        blank_run += 1
      } else {
        let more_indented = text.has_prefix(" ") || text.has_prefix("\t")
        let cur_kind = if more_indented { 2 } else { 1 }
        if prev_kind == 0 {
          for _ in 0..<blank_run {
            out.write_char('\n')
          }
        } else if prev_kind == 1 && cur_kind == 1 {
          if blank_run == 0 {
            out.write_char(' ')
          } else {
            for _ in 0..<blank_run {
              out.write_char('\n')
            }
          }
        } else {
          out.write_char('\n')
          for _ in 0..<blank_run {
            out.write_char('\n')
          }
        }
        out.write_string(text)
        prev_kind = cur_kind
        blank_run = 0
      }
    }
  }
  let last_had_break = lines[last_content].2
  match chomp {
    Strip => ()
    Clip => if last_had_break { out.write_char('\n') }
    Keep => {
      if last_had_break {
        out.write_char('\n')
      }
      for i in (last_content + 1)..<lines.length() {
        if lines[i].2 {
          out.write_char('\n')
        }
      }
    }
  }
  (out.to_string(), span)
}

///|
fn is_yaml_flow_indicator(ch : Char) -> Bool {
  ch == ',' || ch == '[' || ch == ']' || ch == '{' || ch == '}'
}

///|
/// Checks whether `:` at the current cursor ends a mapping key/value separator.
fn YamlParser::is_colon_sep(self : YamlParser, in_flow : Bool) -> Bool {
  if self.peek() != Some(':') {
    return false
  }
  match self.peek_at(1) {
    None => true
    Some(c) =>
      is_yaml_hspace(c) ||
      is_yaml_break(c) ||
      (in_flow && is_yaml_flow_indicator(c))
  }
}

///|
fn trim_trailing_hspaces(s : String) -> String {
  let chars = s.to_array()
  let mut end = chars.length()
  while end > 0 && is_yaml_hspace(chars[end - 1]) {
    end -= 1
  }
  if end == chars.length() {
    return s
  }
  let sb = StringBuilder()
  for i in 0..<end {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
/// Reads a plain scalar on the current line, plus optional indented continuation
/// lines in block context (`min_cont_indent >= 0`) or flow context (`in_flow = true`).
fn YamlParser::parse_plain_scalar_raw(
  self : YamlParser,
  in_flow : Bool,
  min_cont_indent : Int32,
  fail_on_colon_msg~ : String = "unexpected ': ' inside plain YAML scalar",
) -> (String, @syntax.Span) raise YamlParseFail {
  let start = self.pos()
  let out = StringBuilder()
  let mut last_end = start
  let mut first_line = true
  let mut pending_breaks = 0
  while true {
    self.step()
    let line_buf = StringBuilder()
    let mut prev_was_space = false
    let mut saw_non_space = false
    let mut hit_comment = false
    while self.peek() is Some(ch) && !is_yaml_break(ch) {
      if ch == '#' && prev_was_space {
        self.skip_comment_to_eol()
        hit_comment = true
        break
      }
      if self.is_colon_sep(in_flow) {
        if in_flow {
          break
        } else {
          self.fail(self.pos(), fail_on_colon_msg)
        }
      }
      if in_flow && is_yaml_flow_indicator(ch) {
        break
      }
      let _ = self.advance()
      line_buf.write_char(ch)
      if is_yaml_hspace(ch) {
        prev_was_space = true
      } else {
        prev_was_space = false
        saw_non_space = true
        last_end = self.pos()
      }
    }
    let chunk = trim_trailing_hspaces(line_buf.to_string())
    if first_line {
      out.write_string(chunk)
      first_line = false
    } else if saw_non_space {
      if pending_breaks == 1 {
        out.write_char(' ')
      } else {
        for _ in 1..<pending_breaks {
          out.write_char('\n')
        }
      }
      out.write_string(chunk)
    }
    pending_breaks = 0
    // If stopped before EOL (e.g. flow indicator or comment), stop plain scalar.
    if hit_comment || (self.peek() is Some(ch) && !is_yaml_break(ch)) {
      break
    }
    // Check if there is a valid continuation line.
    let saved_idx = self.idx
    let saved_offset = self.offset
    let saved_line = self.line
    let saved_col = self.col
    let mut breaks = 0
    let mut can_continue = false
    while self.peek() is Some(_) {
      self.step()
      if !self.consume_break() {
        break
      }
      breaks += 1
      let mut sp = 0
      let mut has_tab = false
      while self.peek() is Some(c) && is_yaml_hspace(c) {
        if c == '\t' {
          has_tab = true
        } else if !has_tab {
          sp += 1
        }
        let _ = self.advance()
      }
      match self.peek() {
        None => break
        Some(c) if is_yaml_break(c) => continue
        Some('#') => break
        Some(c) => {
          if !in_flow && has_tab {
            // Let outer parser handle tab indent unless clearly inside continuation.
            if sp >= min_cont_indent {
              self.fail(self.pos(), "tab indentation is not allowed in YAML")
            }
            break
          }
          if !in_flow {
            if sp < min_cont_indent {
              break
            }
            if sp == 0 &&
              (
                (
                  self.peek_at(0) == Some('-') &&
                  self.peek_at(1) == Some('-') &&
                  self.peek_at(2) == Some('-') &&
                  is_yaml_ws_or_eof(self.peek_at(3))
                ) ||
                (
                  self.peek_at(0) == Some('.') &&
                  self.peek_at(1) == Some('.') &&
                  self.peek_at(2) == Some('.') &&
                  is_yaml_ws_or_eof(self.peek_at(3))
                )
              ) {
              break
            }
          } else if is_yaml_flow_indicator(c) {
            break
          }
          can_continue = true
          pending_breaks = breaks
          break
        }
      }
    }
    if !can_continue {
      self.idx = saved_idx
      self.offset = saved_offset
      self.line = saved_line
      self.col = saved_col
      break
    }
  }
  (out.to_string(), { start, end: last_end, })
}

///|
fn YamlParser::skip_flow_ws(self : YamlParser) -> Unit raise YamlParseFail {
  let mut can_comment = self.col == 1 ||
    (
      self.idx > 0 &&
      (
        is_yaml_hspace(self.chars[self.idx - 1]) ||
        is_yaml_break(self.chars[self.idx - 1])
      )
    )
  while self.peek() is Some(ch) {
    self.step()
    if is_yaml_hspace(ch) {
      let _ = self.advance()
      can_comment = true
    } else if is_yaml_break(ch) {
      let _ = self.consume_break()
      can_comment = true
    } else if ch == '#' && can_comment {
      self.skip_comment_to_eol()
    } else {
      break
    }
  }
}

///|
fn is_yaml_anchor_char(ch : Char) -> Bool {
  !is_yaml_hspace(ch) && !is_yaml_break(ch) && !is_yaml_flow_indicator(ch)
}

///|
fn YamlParser::charge_expanded_node(
  self : YamlParser,
  node : YamlNode,
) -> Unit raise YamlParseFail {
  self.step()
  self.count_node()
  self.enter_depth()
  defer self.budget.leave_depth()
  match node {
    Null(_) | Bool(_, _) | Int(_, _) | Float(_, _, _, _) | String(_, _) => ()
    Seq(items, _) =>
      for item in items {
        self.charge_expanded_node(item)
      }
    Map(entries, _) =>
      for entry in entries {
        self.count_node()
        self.charge_expanded_node(entry.2)
      }
  }
}

///|
fn YamlParser::parse_anchor_or_alias_name(
  self : YamlParser,
  indicator : Char,
  in_flow : Bool,
) -> (String, @syntax.Span) raise YamlParseFail {
  let start = self.pos()
  let _ = self.advance() // '&' or '*'
  let buf = StringBuilder()
  while self.peek() is Some(ch) &&
        is_yaml_anchor_char(ch) &&
        !self.is_colon_sep(in_flow) {
    buf.write_char(self.advance().unwrap())
  }
  let name = buf.to_string()
  if name.is_empty() {
    if indicator == '&' {
      self.fail(start, "empty YAML anchor name")
    } else {
      self.fail(start, "empty YAML alias name")
    }
  }
  let valid_after = match self.peek() {
    None | Some(' ') | Some('\t') | Some('\n') | Some('\r') => true
    Some(',') | Some(']') | Some('}') => in_flow
    Some(':') => self.is_colon_sep(in_flow)
    _ => false
  }
  if !valid_after {
    self.fail(
      self.pos(),
      "expected whitespace or delimiter after YAML anchor/alias '\{name}'",
    )
  }
  (name, { start, end: self.pos(), })
}

///|
fn YamlParser::parse_node_properties(
  self : YamlParser,
  in_flow : Bool,
  initial_tag : YamlTag?,
) -> (YamlTag?, String?) raise YamlParseFail {
  let mut tag : YamlTag? = initial_tag
  let mut anchor : String? = None
  while true {
    if in_flow {
      self.skip_flow_ws()
    } else {
      self.skip_hspaces()
    }
    match self.peek() {
      Some('!') => {
        if tag is Some(_) {
          self.fail(self.pos(), "duplicate YAML tag on the same node")
        }
        let (t, _) = self.parse_tag(in_flow)
        tag = Some(t)
      }
      Some('&') => {
        if anchor is Some(_) {
          self.fail(self.pos(), "duplicate YAML anchor on the same node")
        }
        let (name, _) = self.parse_anchor_or_alias_name('&', in_flow)
        anchor = Some(name)
      }
      _ => break
    }
  }
  if in_flow {
    self.skip_flow_ws()
  } else {
    self.skip_hspaces()
  }
  (tag, anchor)
}

///|
fn YamlParser::with_anchor(
  self : YamlParser,
  anchor_opt : String?,
  parse_fn : () -> YamlNode raise YamlParseFail,
) -> YamlNode raise YamlParseFail {
  match anchor_opt {
    None => parse_fn()
    Some(name) => {
      self.active_anchors.push(name)
      defer {
        let _ = self.active_anchors.pop()
      }
      let node = parse_fn()
      self.anchors[name] = node
      node
    }
  }
}

///|
fn YamlParser::resolve_alias(
  self : YamlParser,
  name : String,
  start : @syntax.Position,
) -> YamlNode raise YamlParseFail {
  if self.active_anchors.contains(name) {
    self.fail(start, "anchor \"\{name}\" value contains itself")
  }
  match self.anchors.get(name) {
    None => {
      self.fail(start, "unknown anchor '\{name}' referenced")
      YamlNode::Null({ start, end: start, })
    }
    Some(target) => {
      self.charge_expanded_node(target)
      target
    }
  }
}

///|
fn YamlParser::apply_yaml_map_entry(
  self : YamlParser,
  entries : Array[(String, @syntax.Span, YamlNode)],
  explicit_keys : Map[String, Bool],
  entry_idx : Map[String, Int32],
  key : String,
  key_span : @syntax.Span,
  is_merge : Bool,
  val : YamlNode,
) -> Unit raise YamlParseFail {
  if !is_merge {
    if explicit_keys.contains(key) {
      self.fail(key_span.start, "duplicate YAML key '\{key}'")
    }
    explicit_keys[key] = true
    self.count_node()
    match entry_idx.get(key) {
      Some(idx) => entries[idx] = (key, key_span, val)
      None => {
        entry_idx[key] = entries.length()
        entries.push((key, key_span, val))
      }
    }
    return
  }
  let sources : Array[Array[(String, @syntax.Span, YamlNode)]] = []
  match val {
    YamlNode::Map(ms, _) => sources.push(ms)
    YamlNode::Seq(items, _) =>
      for item in items {
        match item {
          YamlNode::Map(ms, _) => sources.push(ms)
          _ =>
            self.fail(
              key_span.start,
              "YAML map merge requires a mapping or sequence of mappings",
            )
        }
      }
    _ =>
      self.fail(
        key_span.start,
        "YAML map merge requires a mapping or sequence of mappings",
      )
  }
  let seen_in_this_merge : Map[String, Bool] = Map([])
  for ms in sources {
    for entry in ms {
      let (mk, mksp, mv) = entry
      if seen_in_this_merge.contains(mk) {
        continue
      }
      seen_in_this_merge[mk] = true
      self.step()
      self.count_node()
      match entry_idx.get(mk) {
        Some(idx) => entries[idx] = (mk, mksp, mv)
        None => {
          entry_idx[mk] = entries.length()
          entries.push((mk, mksp, mv))
        }
      }
    }
  }
}

///|
fn YamlParser::check_forbidden_indicator(
  self : YamlParser,
) -> Unit raise YamlParseFail {
  match self.peek() {
    Some('@') | Some('`') =>
      self.fail(
        self.pos(),
        "reserved YAML indicator character is not allowed here",
      )
    Some('%') => self.fail(self.pos(), "YAML directives are not supported")
    _ => ()
  }
}

///|
fn YamlParser::parse_flow_node(
  self : YamlParser,
) -> YamlNode raise YamlParseFail {
  self.skip_flow_ws()
  let start = self.pos()
  let (tag, anchor) = self.parse_node_properties(true, None)
  self.check_forbidden_indicator()
  if self.peek() == Some('*') {
    if tag is Some(_) || anchor is Some(_) {
      self.fail(start, "YAML alias cannot have anchor or tag properties")
    }
    let (name, sp) = self.parse_anchor_or_alias_name('*', true)
    return self.resolve_alias(name, sp.start)
  }
  self.with_anchor(anchor, () => {
    match self.peek() {
      Some('[') => {
        let seq = self.parse_flow_seq()
        match tag {
          None | Some(TagSeq) => seq
          Some(_) => {
            self.fail(start, "incompatible YAML tag applied to sequence")
            seq
          }
        }
      }
      Some('{') => {
        let map = self.parse_flow_map()
        match tag {
          None | Some(TagMap) => map
          Some(_) => {
            self.fail(start, "incompatible YAML tag applied to mapping")
            map
          }
        }
      }
      Some('"') => {
        let (raw, sp) = self.parse_double_quoted()
        self.count_node()
        match tag {
          None => YamlNode::String(raw, sp)
          Some(t) => apply_yaml_tag_to_scalar(t, raw, { start, end: sp.end, })
        }
      }
      Some('\'') => {
        let (raw, sp) = self.parse_single_quoted()
        self.count_node()
        match tag {
          None => YamlNode::String(raw, sp)
          Some(t) => apply_yaml_tag_to_scalar(t, raw, { start, end: sp.end, })
        }
      }
      Some('|') | Some('>') => {
        self.fail(start, "block scalar is not allowed in YAML flow collection")
        YamlNode::Null({ start, end: start, })
      }
      Some('?') if is_yaml_ws_or_eof(self.peek_at(1)) => {
        self.fail(start, "mapping keys are not allowed in this context")
        YamlNode::Null({ start, end: start, })
      }
      Some(',') | Some(']') | Some('}') | None => {
        self.count_node()
        let sp : @syntax.Span = { start, end: self.pos(), }
        match tag {
          None => YamlNode::Null(sp)
          Some(t) => apply_yaml_tag_to_scalar(t, "", sp)
        }
      }
      _ => {
        let (raw, sp) = self.parse_plain_scalar_raw(true, 0)
        self.count_node()
        match tag {
          None => resolve_yaml_plain_scalar(raw, sp)
          Some(t) => apply_yaml_tag_to_scalar(t, raw, { start, end: sp.end, })
        }
      }
    }
  })
}

///|
priv struct YamlKeyCandidate {
  node : YamlNode
  raw_lexeme : String
  span : @syntax.Span
  is_quoted : Bool
  is_merge : Bool
  pending_anchor : String?
}

///|
fn empty_yaml_key_candidate(pos : @syntax.Position) -> YamlKeyCandidate {
  let sp : @syntax.Span = { start: pos, end: pos, }
  {
    node: YamlNode::Null(sp),
    raw_lexeme: "",
    span: sp,
    is_quoted: false,
    is_merge: false,
    pending_anchor: None,
  }
}

///|
fn YamlParser::finalize_yaml_key(
  self : YamlParser,
  cand : YamlKeyCandidate,
) -> (String, @syntax.Span, Bool) raise YamlParseFail {
  let key = match cand.node {
    YamlNode::String(s, _) => s
    YamlNode::Bool(b, _) => if b { "true" } else { "false" }
    YamlNode::Null(_) => "null"
    YamlNode::Int(_, _) => cand.raw_lexeme
    YamlNode::Float(_, _, _, _) => cand.raw_lexeme
    YamlNode::Seq(_, sp) => {
      raise YamlParseFail(
        @eval.CueError::new(SyntaxError, "invalid YAML map key: !!seq", span=sp),
      )
      ""
    }
    YamlNode::Map(_, sp) => {
      raise YamlParseFail(
        @eval.CueError::new(SyntaxError, "invalid YAML map key: !!map", span=sp),
      )
      ""
    }
  }
  match cand.pending_anchor {
    Some(name) => self.anchors[name] = cand.node
    None => ()
  }
  (key, cand.span, cand.is_merge)
}

///|
fn YamlParser::is_yaml_flow_explicit_q(self : YamlParser) -> Bool {
  if self.peek() != Some('?') {
    return false
  }
  match self.peek_at(1) {
    None
    | Some(' ')
    | Some('\t')
    | Some('\n')
    | Some('\r')
    | Some(',')
    | Some('}')
    | Some(']')
    | Some(':')
    | Some('[')
    | Some('{') => true
    _ => false
  }
}

///|
fn YamlParser::parse_flow_key_candidate(
  self : YamlParser,
  is_explicit : Bool,
) -> YamlKeyCandidate raise YamlParseFail {
  self.skip_flow_ws()
  let start = self.pos()
  let (tag, anchor) = self.parse_node_properties(true, None)
  self.check_forbidden_indicator()
  if self.peek() == Some('*') {
    if tag is Some(_) || anchor is Some(_) {
      self.fail(start, "YAML alias cannot have anchor or tag properties")
    } else {
      self.fail(start, "YAML alias cannot be used as a mapping key")
    }
  }
  match self.peek() {
    Some('[') => {
      self.fail(start, "invalid YAML map key: !!seq")
      empty_yaml_key_candidate(start)
    }
    Some('{') => {
      self.fail(start, "invalid YAML map key: !!map")
      empty_yaml_key_candidate(start)
    }
    Some('|') | Some('>') => {
      self.fail(start, "block scalar is not allowed in YAML flow collection")
      empty_yaml_key_candidate(start)
    }
    Some('"') => {
      let (raw, sp) = self.parse_double_quoted()
      let full_span : @syntax.Span = { start, end: sp.end, }
      let node = match tag {
        None => YamlNode::String(raw, sp)
        Some(t) => apply_yaml_tag_to_scalar(t, raw, full_span)
      }
      {
        node,
        raw_lexeme: raw,
        span: full_span,
        is_quoted: true,
        is_merge: false,
        pending_anchor: anchor,
      }
    }
    Some('\'') => {
      let (raw, sp) = self.parse_single_quoted()
      let full_span : @syntax.Span = { start, end: sp.end, }
      let node = match tag {
        None => YamlNode::String(raw, sp)
        Some(t) => apply_yaml_tag_to_scalar(t, raw, full_span)
      }
      {
        node,
        raw_lexeme: raw,
        span: full_span,
        is_quoted: true,
        is_merge: false,
        pending_anchor: anchor,
      }
    }
    Some(':') | Some(',') | Some('}') | Some(']') | None if self.peek() !=
      Some(':') ||
      self.is_colon_sep(true) =>
      if is_explicit || tag is Some(_) || anchor is Some(_) {
        let sp : @syntax.Span = { start, end: self.pos(), }
        let node = match tag {
          None => YamlNode::Null(sp)
          Some(t) => apply_yaml_tag_to_scalar(t, "", sp)
        }
        {
          node,
          raw_lexeme: "",
          span: sp,
          is_quoted: false,
          is_merge: false,
          pending_anchor: anchor,
        }
      } else {
        self.fail(start, "did not find expected key")
        empty_yaml_key_candidate(start)
      }
    _ => {
      let (raw, sp) = self.parse_plain_scalar_raw(true, 0)
      let full_span : @syntax.Span = { start, end: sp.end, }
      let is_merge = tag is None && raw == "<<"
      let node = if is_merge {
        YamlNode::String(raw, sp)
      } else {
        match tag {
          None => resolve_yaml_plain_scalar(raw, sp)
          Some(t) => apply_yaml_tag_to_scalar(t, raw, full_span)
        }
      }
      {
        node,
        raw_lexeme: raw,
        span: full_span,
        is_quoted: false,
        is_merge,
        pending_anchor: anchor,
      }
    }
  }
}

///|
fn YamlParser::ensure_single_line_flow_implicit_key(
  self : YamlParser,
  cand : YamlKeyCandidate,
  cand_end_line : Int32,
) -> Unit raise YamlParseFail {
  if cand.span.start.line != cand.span.end.line ||
    cand.span.start.line != cand_end_line ||
    self.line != cand.span.start.line {
    self.fail(
      cand.span.start,
      "multiline implicit YAML mapping key is not allowed",
    )
  }
}

///|
fn YamlParser::build_single_pair_flow_map(
  self : YamlParser,
  pair_start : @syntax.Position,
  cand : YamlKeyCandidate,
  colon_pos_valid : Bool,
) -> YamlNode raise YamlParseFail {
  self.enter_depth()
  defer self.budget.leave_depth()
  self.count_node()
  let (key, key_span, is_merge) = self.finalize_yaml_key(cand)
  let val = if colon_pos_valid {
    let _ = self.advance() // ':'
    self.skip_flow_ws()
    match self.peek() {
      Some(',') | Some(']') => {
        self.count_node()
        YamlNode::Null({ start: self.pos(), end: self.pos(), })
      }
      _ => self.parse_flow_node()
    }
  } else {
    self.count_node()
    YamlNode::Null({ start: key_span.start, end: key_span.start, })
  }
  let entries : Array[(String, @syntax.Span, YamlNode)] = []
  let explicit_keys : Map[String, Bool] = Map([])
  let entry_idx : Map[String, Int32] = Map([])
  self.apply_yaml_map_entry(
    entries, explicit_keys, entry_idx, key, key_span, is_merge, val,
  )
  YamlNode::Map(entries, { start: pair_start, end: self.pos(), })
}

///|
fn YamlParser::parse_flow_seq(
  self : YamlParser,
) -> YamlNode raise YamlParseFail {
  self.enter_depth()
  defer self.budget.leave_depth()
  let start = self.pos()
  let _ = self.advance() // '['
  self.count_node()
  let items : Array[YamlNode] = []
  self.skip_flow_ws()
  if self.peek() == Some(']') {
    let _ = self.advance()
    return YamlNode::Seq(items, { start, end: self.pos(), })
  }
  while true {
    self.step()
    self.skip_flow_ws()
    if self.peek() == Some(']') {
      let _ = self.advance()
      break
    }
    if self.peek() == Some(',') {
      self.fail(self.pos(), "unexpected ',' in YAML flow sequence")
    }
    let item = if self.peek() == Some('?') && is_yaml_ws_or_eof(self.peek_at(1)) {
      let pair_start = self.pos()
      let _ = self.advance() // '?'
      self.skip_flow_ws()
      let cand = self.parse_flow_key_candidate(true)
      self.skip_flow_ws()
      match self.peek() {
        Some(',') | Some(']') =>
          self.build_single_pair_flow_map(pair_start, cand, false)
        Some(':') if cand.is_quoted || self.is_colon_sep(true) =>
          self.build_single_pair_flow_map(pair_start, cand, true)
        _ => {
          self.fail(
            self.pos(),
            "expected ':', ',' or ']' in YAML flow sequence",
          )
          YamlNode::Null(cand.span)
        }
      }
    } else if self.peek() == Some('?') &&
      (
        self.peek_at(1) == Some(',') ||
        self.peek_at(1) == Some(']') ||
        self.peek_at(1) == Some('}') ||
        self.peek_at(1) == Some(':')
      ) {
      self.fail(self.pos(), "unexpected '?' indicator in YAML flow sequence")
      YamlNode::Null({ start: self.pos(), end: self.pos(), })
    } else {
      let item_start = self.pos()
      let saved_idx = self.idx
      let saved_offset = self.offset
      let saved_line = self.line
      let saved_col = self.col
      let saved_nodes = self.nodes
      let _ = self.parse_node_properties(true, None)
      let starts_col_or_alias = match self.peek() {
        Some('[') | Some('{') | Some('*') => true
        _ => false
      }
      self.idx = saved_idx
      self.offset = saved_offset
      self.line = saved_line
      self.col = saved_col
      self.nodes = saved_nodes
      if starts_col_or_alias {
        let parsed = self.parse_flow_node()
        self.skip_flow_ws()
        if self.peek() == Some(':') {
          match parsed {
            YamlNode::Seq(_, sp) =>
              raise YamlParseFail(
                @eval.CueError::new(
                  SyntaxError,
                  "invalid YAML map key: !!seq",
                  span=sp,
                ),
              )
            YamlNode::Map(_, sp) =>
              raise YamlParseFail(
                @eval.CueError::new(
                  SyntaxError,
                  "invalid YAML map key: !!map",
                  span=sp,
                ),
              )
            _ =>
              self.fail(
                item_start, "YAML alias cannot be used as a mapping key",
              )
          }
        }
        parsed
      } else {
        let cand = self.parse_flow_key_candidate(false)
        let cand_end_line = self.line
        self.skip_flow_ws()
        if self.peek() == Some(':') &&
          (cand.is_quoted || self.is_colon_sep(true)) {
          self.ensure_single_line_flow_implicit_key(cand, cand_end_line)
          self.build_single_pair_flow_map(item_start, cand, true)
        } else {
          match cand.pending_anchor {
            Some(name) => self.anchors[name] = cand.node
            None => ()
          }
          self.count_node()
          cand.node
        }
      }
    }
    items.push(item)
    self.skip_flow_ws()
    match self.peek() {
      Some(',') => {
        let _ = self.advance()
        self.skip_flow_ws()
        if self.peek() == Some(']') {
          let _ = self.advance()
          break
        }
      }
      Some(']') => {
        let _ = self.advance()
        break
      }
      _ => self.fail(self.pos(), "expected ',' or ']' in YAML flow sequence")
    }
  }
  YamlNode::Seq(items, { start, end: self.pos(), })
}

///|
fn YamlParser::parse_flow_map(
  self : YamlParser,
) -> YamlNode raise YamlParseFail {
  self.enter_depth()
  defer self.budget.leave_depth()
  let start = self.pos()
  let _ = self.advance() // '{'
  self.count_node()
  let entries : Array[(String, @syntax.Span, YamlNode)] = []
  let explicit_keys : Map[String, Bool] = Map([])
  let entry_idx : Map[String, Int32] = Map([])
  self.skip_flow_ws()
  if self.peek() == Some('}') {
    let _ = self.advance()
    return YamlNode::Map(entries, { start, end: self.pos(), })
  }
  while true {
    self.step()
    self.skip_flow_ws()
    if self.peek() == Some('}') {
      let _ = self.advance()
      break
    }
    if self.peek() == Some(',') {
      self.fail(self.pos(), "unexpected ',' in YAML flow mapping")
    }
    let is_explicit = self.is_yaml_flow_explicit_q()
    let cand = if is_explicit {
      let _ = self.advance() // '?'
      self.skip_flow_ws()
      self.parse_flow_key_candidate(true)
    } else {
      self.parse_flow_key_candidate(false)
    }
    let cand_end_line = self.line
    self.skip_flow_ws()
    if !is_explicit &&
      self.peek() == Some(':') &&
      (cand.is_quoted || self.is_colon_sep(true)) {
      self.ensure_single_line_flow_implicit_key(cand, cand_end_line)
    }
    let (key, key_span, is_merge) = self.finalize_yaml_key(cand)
    let val = match self.peek() {
      Some(',') | Some('}') => {
        self.count_node()
        YamlNode::Null({ start: key_span.start, end: key_span.start, })
      }
      Some(':') if cand.is_quoted || self.is_colon_sep(true) => {
        let _ = self.advance() // ':'
        self.skip_flow_ws()
        match self.peek() {
          Some(',') | Some('}') => {
            self.count_node()
            YamlNode::Null({ start: self.pos(), end: self.pos(), })
          }
          _ => self.parse_flow_node()
        }
      }
      _ => {
        self.fail(self.pos(), "expected ':' after YAML flow mapping key")
        YamlNode::Null(key_span)
      }
    }
    self.apply_yaml_map_entry(
      entries, explicit_keys, entry_idx, key, key_span, is_merge, val,
    )
    self.skip_flow_ws()
    match self.peek() {
      Some(',') => {
        let _ = self.advance()
        self.skip_flow_ws()
        if self.peek() == Some('}') {
          let _ = self.advance()
          break
        }
      }
      Some('}') => {
        let _ = self.advance()
        break
      }
      _ => self.fail(self.pos(), "expected ',' or '}' in YAML flow mapping")
    }
  }
  YamlNode::Map(entries, { start, end: self.pos(), })
}

///|
/// Attempts to parse an implicit block mapping key followed by `:` at the current cursor.
/// Returns `Some(cand)` with cursor positioned right after `:`,
/// or restores cursor and returns `None` if no implicit block mapping entry starts here.
fn YamlParser::try_parse_block_map_key(
  self : YamlParser,
) -> YamlKeyCandidate? raise YamlParseFail {
  let saved_idx = self.idx
  let saved_offset = self.offset
  let saved_line = self.line
  let saved_col = self.col
  let saved_nodes = self.nodes
  let start = self.pos()
  if self.is_colon_sep(false) {
    self.fail(start, "did not find expected key")
  }
  if self.peek() == Some('*') {
    let _ = self.parse_anchor_or_alias_name('*', false)
    self.skip_hspaces()
    if self.is_colon_sep(false) {
      self.fail(start, "YAML alias cannot be used as a mapping key")
    }
    self.idx = saved_idx
    self.offset = saved_offset
    self.line = saved_line
    self.col = saved_col
    self.nodes = saved_nodes
    return None
  }
  if self.is_seq_indicator_here() ||
    self.peek() == Some('|') ||
    self.peek() == Some('>') ||
    self.peek() == Some('#') ||
    (self.peek() == Some('?') && is_yaml_ws_or_eof(self.peek_at(1))) {
    return None
  }
  self.check_forbidden_indicator()
  let (tag, anchor) = self.parse_node_properties(false, None)
  if self.peek() == Some('*') {
    self.fail(start, "YAML alias cannot have anchor or tag properties")
  }
  if self.peek() is None ||
    self.peek() == Some('\n') ||
    self.peek() == Some('\r') ||
    self.peek() == Some('#') {
    self.idx = saved_idx
    self.offset = saved_offset
    self.line = saved_line
    self.col = saved_col
    self.nodes = saved_nodes
    return None
  }
  if self.peek() == Some('[') || self.peek() == Some('{') {
    self.idx = saved_idx
    self.offset = saved_offset
    self.line = saved_line
    self.col = saved_col
    self.nodes = saved_nodes
    return None
  }
  if (tag is Some(_) || anchor is Some(_)) && self.is_colon_sep(false) {
    let key_span : @syntax.Span = { start, end: self.pos(), }
    let _ = self.advance() // ':'
    let node = match tag {
      None => YamlNode::Null(key_span)
      Some(t) => apply_yaml_tag_to_scalar(t, "", key_span)
    }
    return Some({
      node,
      raw_lexeme: "",
      span: key_span,
      is_quoted: false,
      is_merge: false,
      pending_anchor: anchor,
    })
  }
  match self.peek() {
    Some('"') | Some('\'') => {
      let (raw, sp) = if self.peek() == Some('"') {
        self.parse_double_quoted()
      } else {
        self.parse_single_quoted()
      }
      let on_same_line = self.line == saved_line
      self.skip_hspaces()
      if self.is_colon_sep(false) {
        if !on_same_line {
          self.fail(start, "multiline implicit YAML mapping key is not allowed")
        }
        let _ = self.advance() // ':'
        let full_span : @syntax.Span = { start, end: sp.end, }
        let node = match tag {
          None => YamlNode::String(raw, sp)
          Some(t) => apply_yaml_tag_to_scalar(t, raw, full_span)
        }
        Some({
          node,
          raw_lexeme: raw,
          span: full_span,
          is_quoted: true,
          is_merge: false,
          pending_anchor: anchor,
        })
      } else {
        self.idx = saved_idx
        self.offset = saved_offset
        self.line = saved_line
        self.col = saved_col
        self.nodes = saved_nodes
        None
      }
    }
    _ => {
      let buf = StringBuilder()
      let mut prev_space = false
      let mut last_end = start
      while self.peek() is Some(ch) && !is_yaml_break(ch) {
        if ch == '#' && prev_space {
          break
        }
        if self.is_colon_sep(false) {
          let raw = trim_trailing_hspaces(buf.to_string())
          if raw.is_empty() && tag is None && anchor is None {
            self.fail(start, "did not find expected key")
          }
          let key_span : @syntax.Span = { start, end: last_end, }
          let _ = self.advance() // ':'
          let is_merge = tag is None && raw == "<<"
          let node = if is_merge {
            YamlNode::String(raw, key_span)
          } else {
            match tag {
              None => resolve_yaml_plain_scalar(raw, key_span)
              Some(t) => apply_yaml_tag_to_scalar(t, raw, key_span)
            }
          }
          return Some({
            node,
            raw_lexeme: raw,
            span: key_span,
            is_quoted: false,
            is_merge,
            pending_anchor: anchor,
          })
        }
        let _ = self.advance()
        buf.write_char(ch)
        if is_yaml_hspace(ch) {
          prev_space = true
        } else {
          prev_space = false
          last_end = self.pos()
        }
      }
      self.idx = saved_idx
      self.offset = saved_offset
      self.line = saved_line
      self.col = saved_col
      self.nodes = saved_nodes
      None
    }
  }
}

///|
fn YamlParser::expect_eol_after_flow(
  self : YamlParser,
  collection_kind~ : String? = None,
) -> Unit raise YamlParseFail {
  let start_idx = self.idx
  self.skip_hspaces()
  if self.peek() == Some('#') && self.idx > start_idx {
    self.skip_comment_to_eol()
  }
  if self.is_colon_sep(false) {
    match collection_kind {
      Some(kind) => self.fail(self.pos(), "invalid YAML map key: \{kind}")
      None => self.fail(self.pos(), "unexpected ': ' on YAML line")
    }
  }
  match self.peek() {
    None => ()
    Some(ch) if is_yaml_break(ch) => {
      let _ = self.consume_break()
    }
    Some(ch) =>
      self.fail(
        self.pos(),
        "unexpected trailing character '\{ch}' on YAML line",
      )
  }
}

///|
fn YamlParser::parse_block_seq(
  self : YamlParser,
  seq_indent : Int32,
) -> YamlNode raise YamlParseFail {
  self.enter_depth()
  defer self.budget.leave_depth()
  let start = self.pos()
  self.count_node()
  let items : Array[YamlNode] = []
  while true {
    self.step()
    let dash_pos = self.pos()
    let _ = self.advance() // '-'
    self.skip_hspaces()
    let item = match self.peek() {
      None => {
        self.count_node()
        YamlNode::Null({ start: dash_pos, end: self.pos(), })
      }
      Some('#') | Some('\n') | Some('\r') => {
        self.skip_comment_to_eol()
        let _ = self.consume_break()
        self.skip_blank_and_comment_lines()
        if self.peek() is None ||
          self.is_doc_start_at_bol() ||
          self.is_doc_end_at_bol() {
          self.count_node()
          YamlNode::Null({ start: dash_pos, end: dash_pos, })
        } else {
          let next_indent = self.peek_content_indent()
          if next_indent > seq_indent {
            let _ = self.skip_spaces_only()
            self.parse_block_node(next_indent, seq_indent, true)
          } else {
            self.count_node()
            YamlNode::Null({ start: dash_pos, end: dash_pos, })
          }
        }
      }
      _ => {
        let inline_indent = self.col - 1
        self.parse_block_node(inline_indent, seq_indent, true)
      }
    }
    items.push(item)
    self.skip_blank_and_comment_lines()
    if self.peek() is None ||
      self.is_doc_start_at_bol() ||
      self.is_doc_end_at_bol() {
      break
    }
    let next_indent = self.peek_content_indent()
    if next_indent != seq_indent {
      break
    }
    if self.peek_at(seq_indent) == Some('-') &&
      is_yaml_ws_or_eof(self.peek_at(seq_indent + 1)) {
      let _ = self.skip_spaces_only()
    } else {
      break
    }
  }
  let end = if items.is_empty() {
    self.pos()
  } else {
    items[items.length() - 1].span().end
  }
  YamlNode::Seq(items, { start, end, })
}

///|
fn YamlParser::parse_block_value_after_colon(
  self : YamlParser,
  map_indent : Int32,
  colon_pos : @syntax.Position,
  allow_inline_val_map~ : Bool = false,
) -> YamlNode raise YamlParseFail {
  self.skip_hspaces()
  match self.peek() {
    None => {
      self.count_node()
      YamlNode::Null({ start: colon_pos, end: self.pos(), })
    }
    Some('#') | Some('\n') | Some('\r') => {
      self.skip_comment_to_eol()
      let _ = self.consume_break()
      self.skip_blank_and_comment_lines()
      if self.peek() is None ||
        self.is_doc_start_at_bol() ||
        self.is_doc_end_at_bol() {
        self.count_node()
        return YamlNode::Null({ start: colon_pos, end: colon_pos, })
      }
      let next_indent = self.peek_content_indent()
      if next_indent > map_indent {
        let _ = self.skip_spaces_only()
        self.parse_block_node(next_indent, map_indent, true)
      } else if next_indent == map_indent &&
        self.peek_at(next_indent) == Some('-') &&
        is_yaml_ws_or_eof(self.peek_at(next_indent + 1)) {
        // Compact sequence at same indent as mapping key.
        let _ = self.skip_spaces_only()
        self.parse_block_seq(next_indent)
      } else {
        self.count_node()
        YamlNode::Null({ start: colon_pos, end: colon_pos, })
      }
    }
    _ => {
      let val_indent = self.col - 1
      self.parse_block_node(
        val_indent,
        map_indent,
        allow_inline_val_map,
        allow_compact_seq=true,
      )
    }
  }
}

///|
fn YamlParser::parse_block_explicit_key_node(
  self : YamlParser,
  _cur_indent : Int32,
  parent_indent : Int32,
  inherited_tag~ : YamlTag? = None,
  inherited_anchor~ : String? = None,
) -> YamlKeyCandidate raise YamlParseFail {
  self.step()
  self.enter_depth()
  defer self.budget.leave_depth()
  let start = self.pos()
  if self.is_seq_indicator_here() {
    self.fail(start, "invalid YAML map key: !!seq")
  }
  if self.peek() == Some('?') && is_yaml_ws_or_eof(self.peek_at(1)) {
    self.fail(start, "invalid YAML map key: !!map")
  }
  if self.is_colon_sep(false) {
    self.fail(start, "did not find expected key")
  }
  let (tag, local_anchor) = self.parse_node_properties(false, inherited_tag)
  let eff_anchor = match (inherited_anchor, local_anchor) {
    (Some(_), Some(_)) => {
      self.fail(start, "duplicate YAML anchor on the same node")
      inherited_anchor
    }
    (Some(a), None) => Some(a)
    (None, Some(b)) => Some(b)
    (None, None) => None
  }
  self.check_forbidden_indicator()
  if self.peek() == Some('*') {
    if tag is Some(_) || eff_anchor is Some(_) {
      self.fail(start, "YAML alias cannot have anchor or tag properties")
    } else {
      self.fail(start, "YAML alias cannot be used as a mapping key")
    }
  }
  match self.peek() {
    Some('[') => {
      self.fail(start, "invalid YAML map key: !!seq")
      empty_yaml_key_candidate(start)
    }
    Some('{') => {
      self.fail(start, "invalid YAML map key: !!map")
      empty_yaml_key_candidate(start)
    }
    Some('|') | Some('>') => {
      let (raw, sp) = self.parse_block_scalar(parent_indent)
      let full_span : @syntax.Span = { start, end: sp.end, }
      let node = match tag {
        None => YamlNode::String(raw, sp)
        Some(t) => apply_yaml_tag_to_scalar(t, raw, full_span)
      }
      {
        node,
        raw_lexeme: raw,
        span: full_span,
        is_quoted: true,
        is_merge: false,
        pending_anchor: eff_anchor,
      }
    }
    Some('"') | Some('\'') => {
      let (raw, sp) = if self.peek() == Some('"') {
        self.parse_double_quoted()
      } else {
        self.parse_single_quoted()
      }
      self.expect_eol_after_flow(collection_kind=Some("!!map"))
      let full_span : @syntax.Span = { start, end: sp.end, }
      let node = match tag {
        None => YamlNode::String(raw, sp)
        Some(t) => apply_yaml_tag_to_scalar(t, raw, full_span)
      }
      {
        node,
        raw_lexeme: raw,
        span: full_span,
        is_quoted: true,
        is_merge: false,
        pending_anchor: eff_anchor,
      }
    }
    None | Some('#') | Some('\n') | Some('\r') => {
      self.skip_comment_to_eol()
      let _ = self.consume_break()
      if tag is None && eff_anchor is None {
        return empty_yaml_key_candidate(start)
      }
      self.skip_blank_and_comment_lines()
      if !(self.peek() is None ||
        self.is_doc_start_at_bol() ||
        self.is_doc_end_at_bol()) {
        let next_ind = self.peek_content_indent()
        if next_ind > parent_indent {
          let _ = self.skip_spaces_only()
          return self.parse_block_explicit_key_node(
            next_ind,
            parent_indent,
            inherited_tag=tag,
            inherited_anchor=eff_anchor,
          )
        } else if next_ind == parent_indent &&
          self.peek_at(next_ind) == Some('-') &&
          is_yaml_ws_or_eof(self.peek_at(next_ind + 1)) {
          self.fail(self.pos(), "invalid YAML map key: !!seq")
        }
      }
      let sp : @syntax.Span = { start, end: start, }
      let node = match tag {
        None => YamlNode::Null(sp)
        Some(t) => apply_yaml_tag_to_scalar(t, "", sp)
      }
      {
        node,
        raw_lexeme: "",
        span: sp,
        is_quoted: false,
        is_merge: false,
        pending_anchor: eff_anchor,
      }
    }
    _ => {
      let min_cont = if parent_indent < 0 { 0 } else { parent_indent + 1 }
      let (raw, sp) = self.parse_plain_scalar_raw(
        false,
        min_cont,
        fail_on_colon_msg="invalid YAML map key: !!map",
      )
      self.expect_eol_after_flow()
      let full_span : @syntax.Span = { start, end: sp.end, }
      let is_merge = tag is None && raw == "<<"
      let node = if is_merge {
        YamlNode::String(raw, sp)
      } else {
        match tag {
          None => resolve_yaml_plain_scalar(raw, sp)
          Some(t) => apply_yaml_tag_to_scalar(t, raw, full_span)
        }
      }
      {
        node,
        raw_lexeme: raw,
        span: full_span,
        is_quoted: false,
        is_merge,
        pending_anchor: eff_anchor,
      }
    }
  }
}

///|
fn YamlParser::parse_block_explicit_entry(
  self : YamlParser,
  map_indent : Int32,
) -> (String, @syntax.Span, Bool, YamlNode) raise YamlParseFail {
  let q_pos = self.pos()
  let _ = self.advance() // '?'
  self.skip_hspaces()
  let cand = match self.peek() {
    None | Some('#') | Some('\n') | Some('\r') => {
      self.skip_comment_to_eol()
      let _ = self.consume_break()
      self.skip_blank_and_comment_lines()
      if self.peek() is None ||
        self.is_doc_start_at_bol() ||
        self.is_doc_end_at_bol() {
        empty_yaml_key_candidate(q_pos)
      } else {
        let next_indent = self.peek_content_indent()
        if next_indent > map_indent {
          let _ = self.skip_spaces_only()
          self.parse_block_explicit_key_node(next_indent, map_indent)
        } else if next_indent == map_indent &&
          self.peek_at(next_indent) == Some('-') &&
          is_yaml_ws_or_eof(self.peek_at(next_indent + 1)) {
          self.fail(self.pos(), "invalid YAML map key: !!seq")
          empty_yaml_key_candidate(q_pos)
        } else {
          empty_yaml_key_candidate(q_pos)
        }
      }
    }
    _ => {
      let key_indent = self.col - 1
      self.parse_block_explicit_key_node(key_indent, map_indent)
    }
  }
  let (key, key_span, is_merge) = self.finalize_yaml_key(cand)
  self.skip_blank_and_comment_lines()
  if !(self.peek() is None ||
    self.is_doc_start_at_bol() ||
    self.is_doc_end_at_bol()) &&
    self.peek_content_indent() == map_indent &&
    self.peek_at(map_indent) == Some(':') &&
    is_yaml_ws_or_eof(self.peek_at(map_indent + 1)) {
    let _ = self.skip_spaces_only()
    let colon_pos = self.pos()
    let _ = self.advance() // ':'
    let val = self.parse_block_value_after_colon(
      map_indent,
      colon_pos,
      allow_inline_val_map=true,
    )
    (key, key_span, is_merge, val)
  } else {
    self.count_node()
    (key, key_span, is_merge, YamlNode::Null(key_span))
  }
}

///|
fn YamlParser::parse_block_map_loop(
  self : YamlParser,
  map_indent : Int32,
  map_start : @syntax.Position,
  first_explicit : Bool,
  first_implicit_cand : YamlKeyCandidate?,
) -> YamlNode raise YamlParseFail {
  self.enter_depth()
  defer self.budget.leave_depth()
  self.count_node()
  let entries : Array[(String, @syntax.Span, YamlNode)] = []
  let explicit_keys : Map[String, Bool] = Map([])
  let entry_idx : Map[String, Int32] = Map([])
  let record_implicit = fn(cand : YamlKeyCandidate) raise YamlParseFail {
    let colon_pos = self.pos()
    let (k, ksp, is_merge) = self.finalize_yaml_key(cand)
    let val = self.parse_block_value_after_colon(map_indent, colon_pos)
    self.apply_yaml_map_entry(
      entries, explicit_keys, entry_idx, k, ksp, is_merge, val,
    )
  }
  if first_explicit {
    let (k, ksp, is_merge, val) = self.parse_block_explicit_entry(map_indent)
    self.apply_yaml_map_entry(
      entries, explicit_keys, entry_idx, k, ksp, is_merge, val,
    )
  } else {
    record_implicit(first_implicit_cand.unwrap())
  }
  while true {
    self.step()
    self.skip_blank_and_comment_lines()
    if self.peek() is None ||
      self.is_doc_start_at_bol() ||
      self.is_doc_end_at_bol() {
      break
    }
    let next_indent = self.peek_content_indent()
    if next_indent < map_indent {
      break
    }
    if next_indent > map_indent {
      self.fail(self.pos(), "unexpected indentation inside YAML block mapping")
    }
    let _ = self.skip_spaces_only()
    if self.peek() == Some('?') && is_yaml_ws_or_eof(self.peek_at(1)) {
      let (k, ksp, is_merge, val) = self.parse_block_explicit_entry(map_indent)
      self.apply_yaml_map_entry(
        entries, explicit_keys, entry_idx, k, ksp, is_merge, val,
      )
    } else {
      match self.try_parse_block_map_key() {
        Some(cand) => record_implicit(cand)
        None =>
          self.fail(
            self.pos(),
            "expected YAML mapping key at indentation level",
          )
      }
    }
  }
  let end = if entries.is_empty() {
    self.pos()
  } else {
    entries[entries.length() - 1].2.span().end
  }
  YamlNode::Map(entries, { start: map_start, end, })
}

///|
fn validate_yaml_collection_tag(
  tag : YamlTag?,
  node : YamlNode,
  start : @syntax.Position,
) -> YamlNode raise YamlParseFail {
  match (tag, node) {
    (None, _) => node
    (Some(TagSeq), YamlNode::Seq(_, _)) => node
    (Some(TagMap), YamlNode::Map(_, _)) => node
    (Some(_), _) =>
      raise YamlParseFail(
        @eval.CueError::new(
          SyntaxError,
          "incompatible YAML tag for collection node",
          span={ start, end: node.span().end, },
        ),
      )
  }
}

///|
fn YamlParser::parse_block_node(
  self : YamlParser,
  cur_indent : Int32,
  parent_indent : Int32,
  allow_inline_map : Bool,
  allow_compact_seq~ : Bool = false,
  inherited_tag~ : YamlTag? = None,
) -> YamlNode raise YamlParseFail {
  let start = self.pos()
  if allow_inline_map {
    if self.peek() == Some('?') && is_yaml_ws_or_eof(self.peek_at(1)) {
      let map = self.parse_block_map_loop(cur_indent, start, true, None)
      return validate_yaml_collection_tag(inherited_tag, map, start)
    }
    match self.try_parse_block_map_key() {
      Some(cand) => {
        let map = self.parse_block_map_loop(
          cur_indent,
          start,
          false,
          Some(cand),
        )
        return validate_yaml_collection_tag(inherited_tag, map, start)
      }
      None => ()
    }
  }
  if self.is_seq_indicator_here() {
    if !allow_inline_map {
      self.fail(
        start, "block sequence cannot start inline after ':' on the same line",
      )
    }
    let seq = self.parse_block_seq(cur_indent)
    return validate_yaml_collection_tag(inherited_tag, seq, start)
  }
  let (tag, anchor) = self.parse_node_properties(false, inherited_tag)
  self.check_forbidden_indicator()
  if self.peek() == Some('*') {
    if tag is Some(_) || anchor is Some(_) {
      self.fail(start, "YAML alias cannot have anchor or tag properties")
    }
    let (name, sp) = self.parse_anchor_or_alias_name('*', false)
    self.expect_eol_after_flow()
    return self.resolve_alias(name, sp.start)
  }
  match self.peek() {
    None | Some('#') | Some('\n') | Some('\r') => {
      self.skip_comment_to_eol()
      let _ = self.consume_break()
      if tag is None && anchor is None {
        self.count_node()
        YamlNode::Null({ start, end: self.pos(), })
      } else {
        self.skip_blank_and_comment_lines()
        if self.peek() is None ||
          self.is_doc_start_at_bol() ||
          self.is_doc_end_at_bol() {
          return self.with_anchor(anchor, () => {
            self.count_node()
            match tag {
              None => YamlNode::Null({ start, end: start, })
              Some(t) => apply_yaml_tag_to_scalar(t, "", { start, end: start, })
            }
          })
        }
        let next_indent = self.peek_content_indent()
        let is_child = next_indent > parent_indent ||
          (parent_indent < 0 && next_indent >= 0) ||
          (
            allow_compact_seq &&
            next_indent == parent_indent &&
            self.peek_at(next_indent) == Some('-') &&
            is_yaml_ws_or_eof(self.peek_at(next_indent + 1))
          )
        if !is_child {
          return self.with_anchor(anchor, () => {
            self.count_node()
            match tag {
              None => YamlNode::Null({ start, end: start, })
              Some(t) => apply_yaml_tag_to_scalar(t, "", { start, end: start, })
            }
          })
        }
        self.with_anchor(anchor, () => {
          let _ = self.skip_spaces_only()
          self.parse_block_node(
            next_indent,
            parent_indent,
            true,
            inherited_tag=tag,
          )
        })
      }
    }
    _ =>
      self.with_anchor(anchor, () => {
        match self.peek() {
          Some('[') => {
            let seq = self.parse_flow_seq()
            self.expect_eol_after_flow(collection_kind=Some("!!seq"))
            validate_yaml_collection_tag(tag, seq, start)
          }
          Some('{') => {
            let map = self.parse_flow_map()
            self.expect_eol_after_flow(collection_kind=Some("!!map"))
            validate_yaml_collection_tag(tag, map, start)
          }
          Some('"') => {
            let (raw, sp) = self.parse_double_quoted()
            self.expect_eol_after_flow()
            self.count_node()
            match tag {
              None => YamlNode::String(raw, sp)
              Some(t) =>
                apply_yaml_tag_to_scalar(t, raw, { start, end: sp.end, })
            }
          }
          Some('\'') => {
            let (raw, sp) = self.parse_single_quoted()
            self.expect_eol_after_flow()
            self.count_node()
            match tag {
              None => YamlNode::String(raw, sp)
              Some(t) =>
                apply_yaml_tag_to_scalar(t, raw, { start, end: sp.end, })
            }
          }
          Some('|') | Some('>') => {
            let (raw, sp) = self.parse_block_scalar(parent_indent)
            self.count_node()
            match tag {
              None => YamlNode::String(raw, sp)
              Some(t) =>
                apply_yaml_tag_to_scalar(t, raw, { start, end: sp.end, })
            }
          }
          Some('?') if is_yaml_ws_or_eof(self.peek_at(1)) => {
            self.fail(start, "mapping keys are not allowed in this context")
            YamlNode::Null({ start, end: start, })
          }
          _ => {
            let min_cont = if parent_indent < 0 { 0 } else { parent_indent + 1 }
            let (raw, sp) = self.parse_plain_scalar_raw(false, min_cont)
            self.expect_eol_after_flow()
            self.count_node()
            match tag {
              None => resolve_yaml_plain_scalar(raw, sp)
              Some(t) =>
                apply_yaml_tag_to_scalar(t, raw, { start, end: sp.end, })
            }
          }
        }
      })
  }
}

///|
fn YamlParser::parse_stream(
  self : YamlParser,
) -> Array[YamlNode] raise YamlParseFail {
  let docs : Array[YamlNode] = []
  let mut after_doc_end = false
  self.skip_blank_and_comment_lines()
  if self.peek() is None {
    self.count_node()
    docs.push(YamlNode::Null({ start: self.pos(), end: self.pos(), }))
    return docs
  }
  while self.peek() is Some(_) {
    self.step()
    if self.is_doc_end_at_bol() {
      self.fail(self.pos(), "did not find expected node content")
    }
    if after_doc_end && !self.is_doc_start_at_bol() {
      self.fail(self.pos(), "did not find expected <document start>")
    }
    after_doc_end = false
    let doc_start = self.pos()
    let mut root : YamlNode? = None
    if self.is_doc_start_at_bol() {
      let _ = self.advance()
      let _ = self.advance()
      let _ = self.advance()
      self.skip_hspaces()
      match self.peek() {
        None | Some('#') | Some('\n') | Some('\r') => {
          self.skip_comment_to_eol()
          let _ = self.consume_break()
          self.skip_blank_and_comment_lines()
        }
        _ => {
          let inline_indent = self.col - 1
          root = Some(self.parse_block_node(inline_indent, -1, false))
        }
      }
    }
    let node = match root {
      Some(n) => n
      None =>
        if self.peek() is None ||
          self.is_doc_end_at_bol() ||
          self.is_doc_start_at_bol() {
          self.count_node()
          YamlNode::Null({ start: doc_start, end: self.pos(), })
        } else {
          let root_indent = self.peek_content_indent()
          let _ = self.skip_spaces_only()
          self.parse_block_node(root_indent, -1, true)
        }
    }
    docs.push(node)
    self.skip_blank_and_comment_lines()
    if self.is_doc_end_at_bol() {
      let _ = self.advance()
      let _ = self.advance()
      let _ = self.advance()
      self.expect_eol_after_flow()
      self.skip_blank_and_comment_lines()
      after_doc_end = true
      if self.peek() is None {
        break
      }
    } else if self.is_doc_start_at_bol() {
      continue
    } else if self.peek() is Some(_) {
      self.fail(self.pos(), "unexpected trailing content in YAML document")
    } else {
      break
    }
  }
  docs
}

///|
fn parse_yaml_stream_nodes_with_budget(
  source : String,
  budget : @eval.EvalBudget,
) -> Result[Array[YamlNode], Array[@eval.CueError]] {
  let byte_len = utf8_string_byte_len(source)
  match budget.check_source_bytes(byte_len) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let parser = YamlParser::new(source, budget)
  Ok(parser.parse_stream()) catch {
    YamlParseFail(err) => Err([err])
  }
}

///|
fn parse_yaml_node_with_budget(
  source : String,
  budget : @eval.EvalBudget,
) -> Result[YamlNode, Array[@eval.CueError]] {
  match parse_yaml_stream_nodes_with_budget(source, budget) {
    Err(errs) => Err(errs)
    Ok(docs) =>
      if docs.length() > 1 {
        Err([
          @eval.CueError::new(
            SyntaxError,
            "multi-document YAML streams are not supported",
            span=docs[1].span(),
          ),
        ])
      } else {
        Ok(docs[0])
      }
  }
}

///|
/// Parses a YAML 1.2 Core Schema stream (single or multi-document separated by
/// `---`/`...`, with anchors/aliases `&`/`*` and merge keys `<<`) into an array
/// of `@eval.Value` documents using an explicit `EvalBudget`.
pub fn parse_yaml_stream_values_with_budget(
  source : String,
  budget : @eval.EvalBudget,
) -> Result[Array[@eval.Value], Array[@eval.CueError]] {
  match parse_yaml_stream_nodes_with_budget(source, budget) {
    Err(errs) => Err(errs)
    Ok(nodes) => {
      let out : Array[@eval.Value] = []
      for node in nodes {
        out.push(yaml_node_to_value_with_budget(node, budget)) catch {
          YamlParseFail(err) => return Err([err])
        }
      }
      Ok(out)
    }
  }
}

///|
/// Parses a YAML 1.2 Core Schema stream into an array of `@eval.Value`
/// documents.
pub fn parse_yaml_stream_values(
  source : String,
  limits? : @eval.EvalLimits,
) -> Result[Array[@eval.Value], Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  parse_yaml_stream_values_with_budget(
    source,
    @eval.EvalBudget::new(eff_limits),
  )
}

///|
/// Parses a YAML 1.2 Core Schema stream into an array of `@syntax.Expr`
/// documents using an explicit `EvalBudget`.
pub fn parse_yaml_stream_exprs_with_budget(
  source : String,
  budget : @eval.EvalBudget,
) -> Result[Array[@syntax.Expr], Array[@eval.CueError]] {
  match parse_yaml_stream_nodes_with_budget(source, budget) {
    Err(errs) => Err(errs)
    Ok(nodes) => {
      let out : Array[@syntax.Expr] = []
      let count : Ref[Int32] = { val: 0, }
      for node in nodes {
        out.push(yaml_node_to_expr_with_budget(node, budget, count)) catch {
          YamlParseFail(err) => return Err([err])
        }
      }
      Ok(out)
    }
  }
}

///|
/// Parses a YAML 1.2 Core Schema stream into an array of `@syntax.Expr`
/// documents.
pub fn parse_yaml_stream_exprs(
  source : String,
  limits? : @eval.EvalLimits,
) -> Result[Array[@syntax.Expr], Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  parse_yaml_stream_exprs_with_budget(source, @eval.EvalBudget::new(eff_limits))
}

///|
/// Parses a single-document YAML 1.2 Core Schema string into a `@syntax.Expr`
/// using an explicit `EvalBudget`.
///
/// All mapping keys are lowered to `@syntax.Label::StringLit` so names like
/// `"#Def"`, `"_x"`, `"_#Hidden"`, `"null"`, and `"true"` remain ordinary data fields.
pub fn parse_yaml_expr_with_budget(
  source : String,
  budget : @eval.EvalBudget,
) -> Result[@syntax.Expr, Array[@eval.CueError]] {
  match parse_yaml_node_with_budget(source, budget) {
    Ok(node) => {
      let count : Ref[Int32] = { val: 0, }
      Ok(yaml_node_to_expr_with_budget(node, budget, count)) catch {
        YamlParseFail(err) => Err([err])
      }
    }
    Err(errs) => Err(errs)
  }
}

///|
/// Parses a single-document YAML 1.2 Core Schema string into a `@syntax.Expr`.
pub fn parse_yaml_expr(
  source : String,
  limits? : @eval.EvalLimits,
) -> Result[@syntax.Expr, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  parse_yaml_expr_with_budget(source, @eval.EvalBudget::new(eff_limits))
}

///|
/// Parses a single-document YAML 1.2 Core Schema string directly into a
/// concrete `@eval.Value` using an explicit `EvalBudget`.
pub fn parse_yaml_value_with_budget(
  source : String,
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  match parse_yaml_node_with_budget(source, budget) {
    Ok(node) => {
      let val = yaml_node_to_value_with_budget(node, budget) catch {
        YamlParseFail(err) => return Err([err])
      }
      Ok(val)
    }
    Err(errs) => Err(errs)
  }
}

///|
/// Parses a single-document YAML 1.2 Core Schema string directly into a
/// concrete `@eval.Value`.
pub fn parse_yaml_value(
  source : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  parse_yaml_value_with_budget(source, @eval.EvalBudget::new(eff_limits))
}

///|
fn ascii_lower_string(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    if ch >= 'A' && ch <= 'Z' {
      sb.write_char((ch.to_int() + 32).to_char().unwrap())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn is_yaml_reserved_word(s : String) -> Bool {
  if s.length() > 5 {
    return false
  }
  let lower = ascii_lower_string(s)
  lower == "null" ||
  lower == "~" ||
  lower == "true" ||
  lower == "false" ||
  lower == "yes" ||
  lower == "no" ||
  lower == "on" ||
  lower == "off" ||
  lower == "y" ||
  lower == "n" ||
  lower == ".inf" ||
  lower == "+.inf" ||
  lower == "-.inf" ||
  lower == ".nan" ||
  s == "<<" ||
  s == "---" ||
  s == "..."
}

///|
fn is_yaml_int_lexical(chars : Array[Char]) -> Bool {
  let len = chars.length()
  if len == 0 {
    return false
  }
  if len >= 3 && chars[0] == '0' && (chars[1] == 'o' || chars[1] == 'O') {
    for i in 2..<len {
      if !is_yaml_oct_digit(chars[i]) {
        return false
      }
    }
    return true
  }
  if len >= 3 && chars[0] == '0' && (chars[1] == 'x' || chars[1] == 'X') {
    for i in 2..<len {
      if !is_yaml_hex_digit(chars[i]) {
        return false
      }
    }
    return true
  }
  let mut idx = 0
  if chars[0] == '-' || chars[0] == '+' {
    idx = 1
  }
  if idx >= len {
    return false
  }
  for i in idx..<len {
    if !is_yaml_dec_digit(chars[i]) {
      return false
    }
  }
  true
}

///|
fn is_yaml_float_lexical(chars : Array[Char]) -> Bool {
  let len = chars.length()
  if len == 0 {
    return false
  }
  let mut idx = 0
  if chars[0] == '-' || chars[0] == '+' {
    idx = 1
  }
  if idx >= len {
    return false
  }
  if chars[idx] == '.' {
    idx += 1
    let frac_start = idx
    while idx < len && is_yaml_dec_digit(chars[idx]) {
      idx += 1
    }
    if idx == frac_start {
      return false
    }
  } else if is_yaml_dec_digit(chars[idx]) {
    while idx < len && is_yaml_dec_digit(chars[idx]) {
      idx += 1
    }
    if idx < len && chars[idx] == '.' {
      idx += 1
      while idx < len && is_yaml_dec_digit(chars[idx]) {
        idx += 1
      }
    }
  } else {
    return false
  }
  if idx < len && (chars[idx] == 'e' || chars[idx] == 'E') {
    idx += 1
    if idx < len && (chars[idx] == '+' || chars[idx] == '-') {
      idx += 1
    }
    let exp_start = idx
    while idx < len && is_yaml_dec_digit(chars[idx]) {
      idx += 1
    }
    if idx == exp_start {
      return false
    }
  }
  idx == len
}

///|
fn is_yaml_leading_indicator(ch : Char) -> Bool {
  ch == '-' ||
  ch == '?' ||
  ch == ':' ||
  ch == ',' ||
  ch == '[' ||
  ch == ']' ||
  ch == '{' ||
  ch == '}' ||
  ch == '#' ||
  ch == '&' ||
  ch == '*' ||
  ch == '!' ||
  ch == '|' ||
  ch == '>' ||
  ch == '\'' ||
  ch == '"' ||
  ch == '%' ||
  ch == '@' ||
  ch == '`'
}

///|
fn is_safe_yaml_plain_scalar(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  let chars = s.to_array()
  let len = chars.length()
  if chars[0] == ' ' || chars[len - 1] == ' ' {
    return false
  }
  if is_yaml_leading_indicator(chars[0]) {
    return false
  }
  if chars[len - 1] == ':' {
    return false
  }
  for i in 0..<len {
    let ch = chars[i]
    let code = ch.to_int()
    if code < 0x20 ||
      code == 0x7F ||
      (code >= 0x80 && code <= 0x9F) ||
      code == 0x2028 ||
      code == 0x2029 ||
      code == 0xFEFF {
      return false
    }
    if i + 1 < len {
      if ch == ':' && chars[i + 1] == ' ' {
        return false
      }
      if ch == ' ' && chars[i + 1] == '#' {
        return false
      }
    }
  }
  if is_yaml_reserved_word(s) {
    return false
  }
  if is_yaml_int_lexical(chars) || is_yaml_float_lexical(chars) {
    return false
  }
  true
}

///|
priv struct YamlWriter {
  buf : StringBuilder
  mut byte_len : Int64
  budget : @eval.EvalBudget
}

///|
fn YamlWriter::new(budget : @eval.EvalBudget) -> YamlWriter {
  { buf: StringBuilder(), byte_len: 0L, budget, }
}

///|
fn YamlWriter::check_additional_bytes(
  self : YamlWriter,
  add : Int64,
) -> Unit raise ExportFail {
  if add <= 0L {
    return
  }
  let max_int = self.budget.limits().max_output_bytes
  let max_bytes = max_int.to_int64()
  if max_bytes < 0L ||
    self.byte_len > max_bytes ||
    add > max_bytes - self.byte_len {
    let msg = if add <= 2147483647L - self.byte_len {
      @eval.LimitError::OutputBytesExceeded(
        (self.byte_len + add).to_int(),
        max_int,
      ).message()
    } else {
      "output size (>2147483647 bytes) exceeds limit (\{max_int} bytes)"
    }
    raise ExportFail(@eval.CueError::new(ResourceLimit, msg))
  }
}

///|
fn YamlWriter::reserve_bytes(
  self : YamlWriter,
  add : Int64,
) -> Unit raise ExportFail {
  if add <= 0L {
    return
  }
  self.check_additional_bytes(add)
  self.byte_len += add
}

///|
fn YamlWriter::write_ascii(
  self : YamlWriter,
  s : String,
) -> Unit raise ExportFail {
  self.reserve_bytes(s.length().to_int64())
  self.buf.write_string(s)
}

///|
fn YamlWriter::write_char(
  self : YamlWriter,
  ch : Char,
) -> Unit raise ExportFail {
  self.reserve_bytes(utf8_char_byte_len(ch).to_int64())
  self.buf.write_char(ch)
}

///|
fn YamlWriter::write_spaces(
  self : YamlWriter,
  count : Int64,
) -> Unit raise ExportFail {
  if count <= 0L {
    return
  }
  self.reserve_bytes(count)
  let n = count.to_int()
  for _ in 0..<n {
    self.buf.write_char(' ')
  }
}

///|
fn YamlWriter::check_bigint_fits(
  self : YamlWriter,
  n : BigInt,
) -> Unit raise ExportFail {
  let max_bytes = self.budget.limits().max_output_bytes.to_int64()
  if max_bytes < 0L || self.byte_len >= max_bytes {
    self.check_additional_bytes(1L)
  }
  if n.is_zero() {
    return
  }
  let remaining = max_bytes - self.byte_len
  let sign_bytes : Int64 = if n < 0N { 1L } else { 0L }
  let abs_n = if n < 0N { -n } else { n }
  let bits = abs_n.bit_length()
  let min_digits : Int64 = (bits - 1).to_int64() * 301029L / 1000000L + 1L
  let max_digits : Int64 = bits.to_int64() * 301030L / 1000000L + 1L
  let min_bytes = min_digits + sign_bytes
  if min_bytes > remaining {
    self.check_additional_bytes(min_bytes)
  }
  let max_bytes_needed = max_digits + sign_bytes
  if max_bytes_needed > remaining {
    let digit_budget = remaining - sign_bytes
    if digit_budget <= 1024L {
      let threshold = pow10_bigint(digit_budget.to_int())
      if abs_n >= threshold {
        self.check_additional_bytes(remaining + 1L)
      }
    }
  }
}

///|
fn YamlWriter::write_yaml_quoted_string(
  self : YamlWriter,
  text : String,
) -> Unit raise ExportFail {
  self.write_char('"')
  for ch in text {
    match ch {
      '"' => self.write_ascii("\\\"")
      '\\' => self.write_ascii("\\\\")
      '\u{0008}' => self.write_ascii("\\b")
      '\u{000c}' => self.write_ascii("\\f")
      '\n' => self.write_ascii("\\n")
      '\r' => self.write_ascii("\\r")
      '\t' => self.write_ascii("\\t")
      '\u{FEFF}' => self.write_ascii("\\uFEFF")
      _ => {
        let code = ch.to_int()
        if code < 0x20 ||
          code == 0x7F ||
          (code >= 0x80 && code <= 0x9F) ||
          code == 0x2028 ||
          code == 0x2029 {
          self.write_ascii("\\u")
          self.write_char(hex_lower(code >> 12))
          self.write_char(hex_lower(code >> 8))
          self.write_char(hex_lower(code >> 4))
          self.write_char(hex_lower(code))
        } else {
          self.write_char(ch)
        }
      }
    }
  }
  self.write_char('"')
}

///|
fn YamlWriter::write_yaml_string(
  self : YamlWriter,
  text : String,
) -> Unit raise ExportFail {
  let max_bytes = self.budget.limits().max_output_bytes.to_int64()
  if max_bytes < 0L || self.byte_len > max_bytes {
    self.check_additional_bytes(1L)
  }
  let remaining = max_bytes - self.byte_len
  let min_units = text.length().to_int64()
  if min_units > remaining {
    self.check_additional_bytes(min_units)
  }
  let min_utf8 = utf8_string_byte_len(text).to_int64()
  if min_utf8 > remaining {
    self.check_additional_bytes(min_utf8)
  }
  if is_safe_yaml_plain_scalar(text) {
    for ch in text {
      self.write_char(ch)
    }
  } else {
    self.write_yaml_quoted_string(text)
  }
}

///|
fn format_yaml_float(d : @eval.Decimal) -> Result[String, @eval.CueError] {
  Ok(d.format_cue())
}

///|
fn collect_regular_yaml_fields(
  s : @eval.StructValue,
) -> Array[@eval.StructField] {
  let regular : Array[@eval.StructField] = []
  for f in s.fields {
    if f.kind == Regular && f.constraint == Normal {
      regular.push(f)
    }
  }
  regular.sort_by(fn(a, b) { @eval.compare_cue_string(a.name, b.name) })
  regular
}

///|
fn is_non_empty_yaml_block(val : @eval.Value) -> Bool {
  match val {
    Struct(s) => {
      for f in s.fields {
        if f.kind == Regular && f.constraint == Normal {
          return true
        }
      }
      false
    }
    List(l) => !l.elems.is_empty()
    _ => false
  }
}

///|
fn YamlWriter::write_value(
  self : YamlWriter,
  val : @eval.Value,
  indent : Int64,
  inline_first : Bool,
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
    Null => self.write_ascii("null")
    Bool(true) => self.write_ascii("true")
    Bool(false) => self.write_ascii("false")
    Int(n) => {
      self.check_bigint_fits(n)
      self.write_ascii(n.to_string())
    }
    Float(d) =>
      match format_yaml_float(d) {
        Ok(s) => self.write_ascii(s)
        Err(e) => raise ExportFail(e)
      }
    String(s) => self.write_yaml_string(s)
    Bytes(bs) => {
      let b64_len : Int64 = if bs.length() == 0 {
        0L
      } else {
        (bs.length().to_int64() + 2L) / 3L * 4L
      }
      self.reserve_bytes(b64_len + 2L)
      self.buf.write_char('"')
      write_base64_into(self.buf, bs)
      self.buf.write_char('"')
    }
    Struct(s) => {
      let regular = collect_regular_yaml_fields(s)
      if regular.is_empty() {
        self.write_ascii("{}")
      } else {
        for i, f in regular {
          if i > 0 {
            self.write_char('\n')
            self.write_spaces(indent)
          } else if !inline_first {
            self.write_spaces(indent)
          }
          self.write_yaml_string(f.name)
          if is_non_empty_yaml_block(f.value) {
            self.write_ascii(":\n")
            self.write_value(f.value, indent + 2L, false)
          } else {
            self.write_ascii(": ")
            self.write_value(f.value, indent + 2L, true)
          }
        }
      }
    }
    List(l) =>
      if l.elems.is_empty() {
        self.write_ascii("[]")
      } else {
        for i, elem in l.elems {
          if i > 0 {
            self.write_char('\n')
            self.write_spaces(indent)
          } else if !inline_first {
            self.write_spaces(indent)
          }
          self.write_ascii("- ")
          self.write_value(elem, indent + 2L, true)
        }
      }
    _ =>
      raise ExportFail(
        @eval.CueError::new(
          Incomplete,
          "cannot export non-concrete value to YAML: \{format_value(val)}",
        ),
      )
  }
}

///|
/// Serializes an already-concrete `@eval.Value` into deterministic YAML 1.2
/// Core Schema text using an explicit `EvalBudget`.
///
/// Regular normal struct fields are emitted in canonical `@eval.compare_cue_string`
/// order, `Float` values always preserve a float representation (`.0` or exponent),
/// and `Bytes` values are exported as double-quoted standard Base64 strings
/// (which decode back as `string` when parsed as YAML).
pub fn write_concrete_yaml_with_budget(
  concrete : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let writer = YamlWriter::new(budget)
  try {
    writer.write_value(concrete, 0L, false)
    Ok(writer.buf.to_string())
  } catch {
    ExportFail(err) => Err([err])
  }
}
