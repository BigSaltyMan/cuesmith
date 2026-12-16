///|
/// Maximum indentation spaces accepted by `export_cue`.
const MAX_EXPORT_INDENT : Int32 = 16

///|
/// Fixed small JSON fallback returned whenever serializing any response would
/// exceed `limits.max_output_bytes`.
const OUTPUT_LIMIT_FALLBACK_JSON : String = "{\"ok\":false,\"errors\":[{\"path\":[],\"kind\":\"ResourceLimit\",\"message\":\"output size exceeds limit\"}]}"

///|
/// Maximum characters retained when echoing an unrecognized argument name in a
/// diagnostic message.
const MAX_DIAG_ARG_CHARS : Int32 = 64

///|
/// Computes the UTF-8 byte length of a single Unicode scalar value.
fn utf8_char_byte_len(ch : Char) -> Int32 {
  let code = ch.to_int()
  if code <= 0x7F {
    1
  } else if code <= 0x7FF {
    2
  } else if code <= 0xFFFF {
    3
  } else {
    4
  }
}

///|
/// Adds the UTF-8 byte length of `s` to `acc`, stopping early once `limit` is exceeded.
fn add_utf8_bytes_bounded(acc : Int64, s : String, limit : Int64) -> Int64 {
  let mut total = acc
  for ch in s {
    total += utf8_char_byte_len(ch).to_int64()
    if total > limit {
      return total
    }
  }
  total
}

///|
/// Checks cumulative UTF-8 byte length of `sources` against `limits.max_source_bytes`.
fn check_sources_bytes(
  sources : Array[String],
  limits : @eval.EvalLimits,
) -> Result[Unit, Array[@eval.CueError]] {
  let max_bytes = limits.max_source_bytes
  let max_i64 = max_bytes.to_int64()
  let mut total : Int64 = 0L
  for src in sources {
    total = add_utf8_bytes_bounded(total, src, max_i64)
    if max_i64 < 0L || total > max_i64 {
      let msg = if total <= 2147483647L {
        @eval.LimitError::SourceBytesExceeded(total.to_int(), max_bytes).message()
      } else {
        "source size (>2147483647 bytes) exceeds limit (\{max_bytes} bytes)"
      }
      return Err([@eval.CueError::new(ResourceLimit, msg)])
    }
  }
  Ok(())
}

///|
/// Trims leading and trailing ASCII whitespace characters.
fn trim_ws(s : String) -> String {
  let chars = s.to_array()
  let len = chars.length()
  let mut start = 0
  while start < len && is_ascii_ws(chars[start]) {
    start += 1
  }
  let mut end = len
  while end > start && is_ascii_ws(chars[end - 1]) {
    end -= 1
  }
  if start == 0 && end == len {
    return s
  }
  let buf = StringBuilder()
  for i in start..<end {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn is_ascii_ws(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n'
}

///|
fn ascii_lower(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 65 && c <= 90 {
      match (c + 32).to_char() {
        Some(lower) => buf.write_char(lower)
        None => buf.write_char(ch)
      }
    } else {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn hex_digit_lower(n : Int32) -> Char {
  match n & 0xF {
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
/// Produces a short, printable preview of an untrusted argument string so error
/// diagnostics never echo unbounded or control-heavy user inputs verbatim.
fn sanitize_short_arg(s : String, max_chars : Int32) -> String {
  let buf = StringBuilder()
  let mut count = 0
  let mut truncated = false
  for ch in s {
    if count >= max_chars {
      truncated = true
      break
    }
    let code = ch.to_int()
    if code < 0x20 || code == 0x7F {
      buf.write_string("\\u00")
      buf.write_char(hex_digit_lower(code >> 4))
      buf.write_char(hex_digit_lower(code))
    } else {
      buf.write_char(ch)
    }
    count += 1
  }
  if truncated {
    buf.write_string("...")
  }
  buf.to_string()
}

///|
/// Budgeted JSON builder that tracks exact escaped UTF-8 byte count on every
/// write against `limits.max_output_bytes`. Once the budget would be exceeded,
/// subsequent writes short-circuit and `finish` returns
/// `OUTPUT_LIMIT_FALLBACK_JSON`.
priv struct BoundedJsonWriter {
  buf : StringBuilder
  max_bytes : Int64
  mut used_bytes : Int64
  mut exceeded : Bool
}

///|
fn BoundedJsonWriter::new(limits : @eval.EvalLimits) -> BoundedJsonWriter {
  let max_bytes = limits.max_output_bytes.to_int64()
  { buf: StringBuilder(), max_bytes, used_bytes: 0L, exceeded: max_bytes < 0L, }
}

///|
fn BoundedJsonWriter::write_raw_char(
  self : BoundedJsonWriter,
  ch : Char,
) -> Unit {
  if self.exceeded {
    return
  }
  let next = self.used_bytes + utf8_char_byte_len(ch).to_int64()
  if next > self.max_bytes {
    self.exceeded = true
    return
  }
  self.used_bytes = next
  self.buf.write_char(ch)
}

///|
fn BoundedJsonWriter::write_raw_string(
  self : BoundedJsonWriter,
  s : String,
) -> Unit {
  if self.exceeded {
    return
  }
  for ch in s {
    let next = self.used_bytes + utf8_char_byte_len(ch).to_int64()
    if next > self.max_bytes {
      self.exceeded = true
      return
    }
    self.used_bytes = next
    self.buf.write_char(ch)
  }
}

///|
fn BoundedJsonWriter::write_json_string(
  self : BoundedJsonWriter,
  s : String,
) -> Unit {
  self.write_raw_char('"')
  if self.exceeded {
    return
  }
  for ch in s {
    if self.exceeded {
      return
    }
    match ch {
      '"' => self.write_raw_string("\\\"")
      '\\' => self.write_raw_string("\\\\")
      '\u{08}' => self.write_raw_string("\\b")
      '\u{0c}' => self.write_raw_string("\\f")
      '\n' => self.write_raw_string("\\n")
      '\r' => self.write_raw_string("\\r")
      '\t' => self.write_raw_string("\\t")
      _ => {
        let code = ch.to_int()
        if code < 0x20 {
          self.write_raw_string("\\u00")
          self.write_raw_char(hex_digit_lower(code >> 4))
          self.write_raw_char(hex_digit_lower(code))
        } else {
          self.write_raw_char(ch)
        }
      }
    }
  }
  self.write_raw_char('"')
}

///|
fn BoundedJsonWriter::write_json_string_array(
  self : BoundedJsonWriter,
  items : Array[String],
) -> Unit {
  self.write_raw_char('[')
  for i, item in items {
    if self.exceeded {
      return
    }
    if i > 0 {
      self.write_raw_char(',')
    }
    self.write_json_string(item)
  }
  self.write_raw_char(']')
}

///|
fn BoundedJsonWriter::remaining_bytes_i32(self : BoundedJsonWriter) -> Int32 {
  if self.exceeded {
    return 0
  }
  let rem = self.max_bytes - self.used_bytes
  if rem <= 0L {
    0
  } else if rem > 2147483647L {
    2147483647
  } else {
    rem.to_int()
  }
}

///|
fn BoundedJsonWriter::finish(self : BoundedJsonWriter) -> String {
  if self.exceeded {
    OUTPUT_LIMIT_FALLBACK_JSON
  } else {
    self.buf.to_string()
  }
}

///|
fn error_kind_name(kind : @eval.CueErrorKind) -> String {
  match kind {
    SyntaxError => "SyntaxError"
    TypeConflict => "TypeConflict"
    ValueConflict => "ValueConflict"
    BoundsConflict => "BoundsConflict"
    RegexConflict => "RegexConflict"
    FieldNotAllowed => "FieldNotAllowed"
    MissingRequired => "MissingRequired"
    Incomplete => "Incomplete"
    AmbiguousDefault => "AmbiguousDefault"
    CycleError => "CycleError"
    UndefinedRef => "UndefinedRef"
    InvalidOp => "InvalidOp"
    ResourceLimit => "ResourceLimit"
    InvalidArg => "InvalidArg"
  }
}

///|
fn write_json_error(w : BoundedJsonWriter, err : @eval.CueError) -> Unit {
  if w.exceeded {
    return
  }
  w.write_raw_string("{\"path\":")
  w.write_json_string_array(err.path)
  w.write_raw_string(",\"kind\":")
  w.write_json_string(error_kind_name(err.kind))
  w.write_raw_string(",\"message\":")
  w.write_json_string(err.message)
  match err.span {
    Some(sp) => {
      w.write_raw_string(",\"line\":")
      w.write_raw_string(sp.start.line.to_string())
      w.write_raw_string(",\"column\":")
      w.write_raw_string(sp.start.column.to_string())
    }
    None => w.write_raw_string(",\"line\":null,\"column\":null")
  }
  w.write_raw_char('}')
}

///|
fn write_json_errors(
  w : BoundedJsonWriter,
  errs : Array[@eval.CueError],
) -> Unit {
  if w.exceeded {
    return
  }
  w.write_raw_char('[')
  for i, err in errs {
    if w.exceeded {
      return
    }
    if i > 0 {
      w.write_raw_char(',')
    }
    write_json_error(w, err)
  }
  w.write_raw_char(']')
}

///|
fn json_error_envelope(
  errs : Array[@eval.CueError],
  limits : @eval.EvalLimits,
) -> String {
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":false,\"errors\":")
  write_json_errors(w, errs)
  w.write_raw_char('}')
  w.finish()
}

///|
fn json_single_error(
  kind : @eval.CueErrorKind,
  message : String,
  limits : @eval.EvalLimits,
) -> String {
  json_error_envelope([@eval.CueError::new(kind, message)], limits)
}

///|
fn json_ok_single_field(
  field_name : String,
  value : String,
  limits : @eval.EvalLimits,
) -> String {
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":true,")
  w.write_json_string(field_name)
  w.write_raw_char(':')
  w.write_json_string(value)
  w.write_raw_char('}')
  w.finish()
}

///|
fn syntax_err_to_cue(err : @syntax.SyntaxError) -> @eval.CueError {
  @eval.CueError::new(SyntaxError, err.message(), span=err.span())
}

///|
/// Evaluates CUE `source` (with an optional `-e` expression `expr` and optional
/// concreteness requirement `concrete`) under `EvalLimits::default()`.
///
/// Returns a JSON envelope:
/// - `{"ok": true, "output": "..."}` on success
/// - `{"ok": false, "errors": [...]}` on syntax, evaluation, concreteness, or guardrail errors
#export_name("eval_cue")
pub fn eval_cue(source : String, expr : String, concrete : Bool) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([source, expr], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let trimmed_expr = trim_ws(expr)
  let cfg = @builtins.default_eval_config(limits~)
  let val = if trimmed_expr.is_empty() {
    @eval.eval_source_with_config(source, cfg)
  } else {
    @eval.eval_sources_expr_with_config([source], trimmed_expr, cfg)
  }
  let budget = @eval.EvalBudget::new(limits)
  let rendered : Result[String, Array[@eval.CueError]] = if concrete {
    match
      @codec.check_concrete_with_budget(
        val,
        budget,
        validator?=cfg.validator_resolver,
      ) {
      Ok(cv) =>
        @codec.format_value_with_budget(cv, budget, include_imports=true)
      Err(errs) => Err(errs)
    }
  } else {
    let checked = @eval.validate_determined_constraints(
      val,
      budget,
      validator?=cfg.validator_resolver,
    )
    let errs = @eval.collect_errors(checked)
    if !errs.is_empty() {
      Err(errs)
    } else {
      @codec.format_value_with_budget(checked, budget, include_imports=true)
    }
  }
  match rendered {
    Ok(output) => json_ok_single_field("output", output, limits)
    Err(errs) => json_error_envelope(errs, limits)
  }
}

///|
/// Validates `data` (in `"json"`, `"yaml"`, or `"cue"` format) against CUE `schema`
/// (optionally targeting `def_name` such as `"#Server"`) under `EvalLimits::default()`.
///
/// Returns a JSON envelope:
/// - `{"ok": true, "cue": "...", "json": "..."}` on success
/// - `{"ok": false, "errors": [...]}` on error
#export_name("vet_data")
pub fn vet_data(
  schema : String,
  data : String,
  data_format : String,
  def_name : String,
) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([schema, data, def_name, data_format], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let fmt = ascii_lower(trim_ws(data_format))
  if fmt != "json" && fmt != "yaml" && fmt != "cue" {
    let preview = sanitize_short_arg(data_format, MAX_DIAG_ARG_CHARS)
    return json_single_error(
      InvalidArg,
      "unsupported data format `\{preview}` (expected \"json\", \"yaml\", or \"cue\")",
      limits,
    )
  }
  let trimmed_def = trim_ws(def_name)
  let def_opt : String? = if trimmed_def.is_empty() {
    None
  } else {
    Some(trimmed_def)
  }
  let vetted = match fmt {
    "json" => @cuesmith.vet_json(schema, data, def_name?=def_opt, limits~)
    "yaml" => @cuesmith.vet_yaml(schema, data, def_name?=def_opt, limits~)
    _ => @cuesmith.vet(schema, data, def_name?=def_opt, limits~)
  }
  let val = match vetted {
    Ok(v) => v
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let cfg = @builtins.default_eval_config(limits~)
  let budget = @eval.EvalBudget::new(limits)
  let cue_text = match
    @codec.format_value_with_budget(val, budget, include_imports=true) {
    Ok(text) => text
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let json_text = match
    @codec.export_json_value_with_budget(
      val,
      budget,
      indent=2,
      validator?=cfg.validator_resolver,
    ) {
    Ok(text) => text
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":true,\"cue\":")
  w.write_json_string(cue_text)
  w.write_raw_string(",\"json\":")
  w.write_json_string(json_text)
  w.write_raw_char('}')
  w.finish()
}

///|
/// Evaluates `source` and exports the concretized result as `"json"`, `"yaml"`, or `"cue"`.
///
/// Validates `indent >= 0` (clamped at `MAX_EXPORT_INDENT`) and enforces `EvalLimits::default()`.
#export_name("export_cue")
pub fn export_cue(
  source : String,
  out_format : String,
  indent : Int32,
) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([source, out_format], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let fmt = ascii_lower(trim_ws(out_format))
  if fmt != "json" && fmt != "yaml" && fmt != "cue" {
    let preview = sanitize_short_arg(out_format, MAX_DIAG_ARG_CHARS)
    return json_single_error(
      InvalidArg,
      "unsupported output format `\{preview}` (expected \"json\", \"yaml\", or \"cue\")",
      limits,
    )
  }
  if indent < 0 {
    return json_single_error(
      InvalidArg,
      "indent must be non-negative, got \{indent}",
      limits,
    )
  }
  let eff_indent = if indent > MAX_EXPORT_INDENT {
    MAX_EXPORT_INDENT
  } else {
    indent
  }
  let rendered : Result[String, Array[@eval.CueError]] = match fmt {
    "json" => @cuesmith.export_json([source], limits~, indent=eff_indent)
    "yaml" => @cuesmith.export_yaml([source], limits~)
    _ => {
      let cfg = @builtins.default_eval_config(limits~)
      let val = @eval.eval_source_with_config(source, cfg)
      let budget = @eval.EvalBudget::new(limits)
      match
        @codec.check_concrete_with_budget(
          val,
          budget,
          validator?=cfg.validator_resolver,
        ) {
        Ok(cv) =>
          @codec.format_value_with_budget(cv, budget, include_imports=true)
        Err(errs) => Err(errs)
      }
    }
  }
  match rendered {
    Ok(output) => json_ok_single_field("output", output, limits)
    Err(errs) => json_error_envelope(errs, limits)
  }
}

///|
priv enum FormatAstItem {
  FDecl(@syntax.Decl)
  FExpr(@syntax.Expr)
  FLabel(@syntax.Label)
  FClause(@syntax.Clause)
  FListElem(@syntax.ListElem)
}

///|
/// Iteratively verifies that the parsed AST depth does not exceed `max_depth`
/// so recursive formatting cannot overflow the stack on deeply nested or long
/// left-associative expression chains.
fn check_file_ast_depth(
  file : @syntax.File,
  max_depth : Int32,
) -> Result[Unit, @eval.LimitError] {
  if max_depth < 0 {
    return Err(@eval.LimitError::MaxDepthExceeded(1, max_depth))
  }
  let work : Array[(FormatAstItem, Int32)] = []
  for decl in file.decls {
    work.push((FDecl(decl), 1))
  }
  while !work.is_empty() {
    let (item, depth) = work.pop().unwrap()
    if depth > max_depth {
      return Err(@eval.LimitError::MaxDepthExceeded(depth, max_depth))
    }
    let next_depth = depth + 1
    match item {
      FDecl(decl) =>
        match decl {
          Field(labels, value, _, _) => {
            work.push((FExpr(value), next_depth))
            for fl in labels {
              work.push((FLabel(fl.label), next_depth))
            }
          }
          Let(_, value, _) => work.push((FExpr(value), next_depth))
          Embed(expr, _, _) => work.push((FExpr(expr), next_depth))
          Ellipsis(_) | Attribute(_) => ()
          Comprehension(clauses, decls, _) => {
            for d in decls {
              work.push((FDecl(d), next_depth))
            }
            for c in clauses {
              work.push((FClause(c), next_depth))
            }
          }
        }
      FLabel(label) =>
        match label {
          Ident(_, _, _) | StringLit(_, _) => ()
          DynamicExpr(expr, _) | Pattern(_, expr, _) =>
            work.push((FExpr(expr), next_depth))
          DynamicInterp(parts, _) =>
            for part in parts {
              match part {
                Text(_) => ()
                Expr(expr) => work.push((FExpr(expr), next_depth))
              }
            }
        }
      FClause(clause) =>
        match clause {
          For(_, _, iter, _) => work.push((FExpr(iter), next_depth))
          If(cond, _) => work.push((FExpr(cond), next_depth))
          Let(_, value, _) => work.push((FExpr(value), next_depth))
        }
      FListElem(elem) =>
        match elem {
          Expr(expr) => work.push((FExpr(expr), next_depth))
          Comprehension(clauses, body, _) => {
            work.push((FExpr(body), next_depth))
            for c in clauses {
              work.push((FClause(c), next_depth))
            }
          }
        }
      FExpr(expr) =>
        match expr {
          Null(_)
          | Bool(_, _)
          | Int(_, _)
          | Float(_, _)
          | String(_, _)
          | Bytes(_, _)
          | Bottom(_)
          | Ident(_, _, _) => ()
          StringInterp(parts, _) =>
            for part in parts {
              match part {
                Text(_) => ()
                Expr(inner) => work.push((FExpr(inner), next_depth))
              }
            }
          BytesInterp(parts, _) =>
            for part in parts {
              match part {
                BytesChunk(_) => ()
                Expr(inner) => work.push((FExpr(inner), next_depth))
              }
            }
          Unary(_, inner, _)
          | Paren(inner, _)
          | Alias(_, inner, _)
          | Selector(inner, _, _) => work.push((FExpr(inner), next_depth))
          Binary(_, lhs, rhs, _) | Index(lhs, rhs, _) => {
            work.push((FExpr(rhs), next_depth))
            work.push((FExpr(lhs), next_depth))
          }
          Struct(decls, _) =>
            for d in decls {
              work.push((FDecl(d), next_depth))
            }
          List(elems, tail_opt, _, _) => {
            match tail_opt {
              Some(t) => work.push((FExpr(t), next_depth))
              None => ()
            }
            for el in elems {
              work.push((FListElem(el), next_depth))
            }
          }
          Slice(target, lo, hi, _) => {
            match hi {
              Some(h) => work.push((FExpr(h), next_depth))
              None => ()
            }
            match lo {
              Some(l) => work.push((FExpr(l), next_depth))
              None => ()
            }
            work.push((FExpr(target), next_depth))
          }
          Call(callee, args, _) => {
            for arg in args {
              work.push((FExpr(arg), next_depth))
            }
            work.push((FExpr(callee), next_depth))
          }
        }
    }
  }
  Ok(())
}

///|
fn format_cue_with_limits(source : String, limits : @eval.EvalLimits) -> String {
  match check_sources_bytes([source], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let (_, comments) = match @syntax.tokenize_with_comments(source) {
    Ok(res) => res
    Err(err) =>
      return json_error_envelope(
        [syntax_err_to_cue(@syntax.SyntaxError::Lex(err))],
        limits,
      )
  }
  let file = match @syntax.parse_file(source) {
    Ok(f) => f
    Err(err) => return json_error_envelope([syntax_err_to_cue(err)], limits)
  }
  match @eval.count_file_ast_nodes(file, limits.max_ast_nodes) {
    Err(e) => return json_single_error(ResourceLimit, e.message(), limits)
    Ok(_) => ()
  }
  match check_file_ast_depth(file, limits.max_depth) {
    Err(e) => return json_single_error(ResourceLimit, e.message(), limits)
    Ok(_) => ()
  }
  let formatted = match
    @syntax.format_file_with_comments_bounded(
      file,
      comments,
      limits.max_output_bytes,
    ) {
    Ok(text) => text
    Err(msg) => return json_single_error(ResourceLimit, msg, limits)
  }
  json_ok_single_field("output", formatted, limits)
}

///|
/// Formats CUE `source` into canonical `cue fmt`-style text while preserving
/// comments and enforcing `max_source_bytes`, AST depth/node caps, and
/// `max_output_bytes`.
#export_name("format_cue")
pub fn format_cue(source : String) -> String {
  format_cue_with_limits(source, @eval.EvalLimits::default())
}

// ============================================================================
// Lattice Convergence Inspector (`inspect_lattice`)
// ============================================================================

///|
const UNAVAILABLE_DUE_TO_CONFLICT : String = "(unavailable due to conflict)"

///|
priv enum FieldLookup {
  Direct(@eval.Value)
  TailConstraint(@eval.Value)
}

///|
priv struct FieldView {
  lookup : FieldLookup
  constraint : @syntax.FieldConstraint
}

///|
fn FieldView::value(self : FieldView) -> @eval.Value {
  match self.lookup {
    Direct(v) | TailConstraint(v) => v
  }
}

///|
fn FieldView::direct(
  value : @eval.Value,
  constraint~ : @syntax.FieldConstraint = Normal,
) -> FieldView {
  { lookup: Direct(value), constraint, }
}

///|
fn FieldView::tail(
  value : @eval.Value,
  constraint~ : @syntax.FieldConstraint = Normal,
) -> FieldView {
  { lookup: TailConstraint(value), constraint, }
}

///|
priv struct LatticeRow {
  path : Array[String]
  left : String
  right : String
  unified : String
  left_state : String
  right_state : String
  unified_state : String
  converged : Bool
  errors : Array[@eval.CueError]
}

///|
priv suberror InspectFail {
  InspectFail(@eval.CueError)
}

///|
fn consume_inspect_step(budget : @eval.EvalBudget) -> Unit raise InspectFail {
  match budget.consume_step() {
    Err(e) => raise InspectFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn check_output_bytes_budget(
  bytes : Int64,
  limits : @eval.EvalLimits,
) -> Unit raise InspectFail {
  let max_out = limits.max_output_bytes.to_int64()
  if max_out < 0L || bytes > max_out {
    let actual = if bytes <= 2147483647L { bytes.to_int() } else { 2147483647 }
    raise InspectFail(
      @eval.CueError::new(
        ResourceLimit,
        @eval.LimitError::OutputBytesExceeded(actual, limits.max_output_bytes).message(),
      ),
    )
  }
}

///|
priv struct ErrorTrieNode {
  children : Map[String, ErrorTrieNode]
  exact : Array[@eval.CueError]
  mut subtree_count : Int32
}

///|
fn ErrorTrieNode::new() -> ErrorTrieNode {
  { children: Map([]), exact: [], subtree_count: 0, }
}

///|
/// Shared prefix-trie index of `CueError`s by path segments so long shared
/// prefixes are stored once regardless of leaf fan-out, and exact / subtree
/// lookups run in O(depth) steps under `EvalBudget`.
priv struct ErrorPathIndex {
  root : ErrorTrieNode
}

///|
fn ErrorPathIndex::build(
  errs : Array[@eval.CueError],
  budget : @eval.EvalBudget,
) -> ErrorPathIndex raise InspectFail {
  let limits = budget.limits()
  let max_out = limits.max_output_bytes.to_int64()
  let mut trie_bytes : Int64 = 0L
  check_output_bytes_budget(trie_bytes, limits)
  let root = ErrorTrieNode::new()
  for err in errs {
    consume_inspect_step(budget)
    let mut node = root
    node.subtree_count += 1
    for seg in err.path {
      consume_inspect_step(budget)
      match node.children.get(seg) {
        Some(child) => node = child
        None => {
          trie_bytes = add_utf8_bytes_bounded(trie_bytes + 64L, seg, max_out)
          check_output_bytes_budget(trie_bytes, limits)
          let child = ErrorTrieNode::new()
          node.children[seg] = child
          node = child
        }
      }
      node.subtree_count += 1
    }
    node.exact.push(err)
  }
  let order : Array[ErrorTrieNode] = [root]
  let mut head = 0
  while head < order.length() {
    consume_inspect_step(budget)
    let node = order[head]
    head += 1
    if !node.exact.is_empty() {
      let deduped = @eval.dedup_sorted_errors(node.exact)
      node.exact.clear()
      for e in deduped {
        node.exact.push(e)
      }
    }
    for entry in node.children {
      consume_inspect_step(budget)
      order.push(entry.1)
    }
  }
  for i = order.length() - 1; i >= 0; i = i - 1 {
    let node = order[i]
    let mut total = node.exact.length()
    for entry in node.children {
      total += entry.1.subtree_count
    }
    node.subtree_count = total
  }
  { root, }
}

///|
fn ErrorPathIndex::find_node(
  self : ErrorPathIndex,
  path : Array[String],
  budget : @eval.EvalBudget,
) -> ErrorTrieNode? raise InspectFail {
  consume_inspect_step(budget)
  if self.root.subtree_count == 0 {
    return None
  }
  let mut cur = self.root
  for seg in path {
    consume_inspect_step(budget)
    match cur.children.get(seg) {
      Some(next) => cur = next
      None => return None
    }
  }
  Some(cur)
}

///|
fn ErrorPathIndex::exact_at(
  self : ErrorPathIndex,
  path : Array[String],
  budget : @eval.EvalBudget,
) -> Array[@eval.CueError] raise InspectFail {
  match self.find_node(path, budget) {
    Some(node) => node.exact
    None => []
  }
}

///|
fn ErrorPathIndex::has_descendant(
  self : ErrorPathIndex,
  path : Array[String],
  budget : @eval.EvalBudget,
) -> Bool raise InspectFail {
  match self.find_node(path, budget) {
    Some(node) => node.subtree_count > node.exact.length()
    None => false
  }
}

///|
fn ErrorPathIndex::add_child_names(
  self : ErrorPathIndex,
  path : Array[String],
  seen : Map[String, Bool],
  budget : @eval.EvalBudget,
) -> Unit raise InspectFail {
  match self.find_node(path, budget) {
    Some(node) =>
      for entry in node.children {
        consume_inspect_step(budget)
        seen[entry.0] = true
      }
    None => ()
  }
}

///|
fn classify_value_state(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  cfg : @eval.EvalConfig,
) -> String raise InspectFail {
  consume_inspect_step(budget)
  match budget.enter_depth() {
    Err(e) => raise InspectFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match val {
    Bottom(_) => "conflict"
    Top => "top"
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => "concrete"
    BoolKind | NumKind(_) | StringKind(_, _) | BytesKind(_) => "constraint"
    Disjunction(d) =>
      if d.items.is_empty() {
        "conflict"
      } else if d.items.length() == 1 {
        classify_value_state(d.items[0].value, budget, cfg)
      } else {
        "constraint"
      }
    Constrained(inner, cs) => {
      let inner_state = classify_value_state(inner, budget, cfg)
      if inner_state == "conflict" {
        "conflict"
      } else if inner_state == "top" || inner_state == "constraint" {
        "constraint"
      } else {
        match
          @eval.validate_matchn_value(
            inner,
            cs,
            budget,
            validator?=cfg.validator_resolver,
          ) {
          Ok(_) => "concrete"
          Err(errs) => {
            let mut has_hard_err = false
            for e in errs {
              if e.kind == ResourceLimit {
                raise InspectFail(e)
              }
              if e.kind != Incomplete && e.kind != MissingRequired {
                has_hard_err = true
              }
            }
            if has_hard_err {
              "conflict"
            } else {
              "constraint"
            }
          }
        }
      }
    }
    List(l) => {
      let mut non_concrete = l.tail is Some(_)
      for elem in l.elems {
        let st = classify_value_state(elem, budget, cfg)
        if st == "conflict" {
          return "conflict"
        }
        if st != "concrete" {
          non_concrete = true
        }
      }
      if non_concrete {
        "constraint"
      } else {
        "concrete"
      }
    }
    Struct(s) => {
      let mut non_concrete = s.allow_ellipsis || !s.patterns.is_empty()
      for f in s.fields {
        consume_inspect_step(budget)
        if f.kind != Regular {
          continue
        }
        match f.constraint {
          // An optional field whose value is Bottom (`x?: _|_`) merely forbids
          // `x`; the parent struct still allows `{}` and is NOT a conflict.
          Optional => non_concrete = true
          Required => {
            let st = classify_value_state(f.value, budget, cfg)
            if st == "conflict" {
              return "conflict"
            }
            non_concrete = true
          }
          Normal => {
            let st = classify_value_state(f.value, budget, cfg)
            if st == "conflict" {
              return "conflict"
            }
            if st != "concrete" {
              non_concrete = true
            }
          }
        }
      }
      if non_concrete {
        "constraint"
      } else {
        "concrete"
      }
    }
  }
}

///|
fn classify_field_view(
  view : FieldView?,
  budget : @eval.EvalBudget,
  cfg : @eval.EvalConfig,
) -> String raise InspectFail {
  match view {
    None => "absent"
    Some(fv) =>
      match fv.lookup {
        // An open list tail (`...1`, `...int`, `...{x: 1}`) constrains optional
        // trailing elements rather than asserting a concrete element exists.
        TailConstraint(_) => "constraint"
        Direct(val) =>
          match fv.constraint {
            Normal => classify_value_state(val, budget, cfg)
            Optional => "constraint"
            Required => {
              let inner_state = classify_value_state(val, budget, cfg)
              if inner_state == "conflict" {
                "conflict"
              } else {
                "constraint"
              }
            }
          }
      }
  }
}

///|
fn format_field_view(
  view : FieldView?,
  budget : @eval.EvalBudget,
) -> String raise InspectFail {
  match view {
    None => ""
    Some(fv) =>
      match @codec.format_value_with_budget(fv.value(), budget) {
        Ok(s) => s
        Err(errs) =>
          if errs.is_empty() {
            raise InspectFail(
              @eval.CueError::new(ResourceLimit, "failed to format value"),
            )
          } else {
            raise InspectFail(errs[0])
          }
      }
  }
}

///|
fn regular_field_map(
  view : FieldView?,
  budget : @eval.EvalBudget,
) -> Map[String, FieldView]? raise InspectFail {
  match view {
    Some(fv) =>
      match fv.value() {
        Struct(s) => {
          let from_tail = fv.lookup is TailConstraint(_)
          let m : Map[String, FieldView] = Map([])
          for f in s.fields {
            consume_inspect_step(budget)
            if f.kind == Regular {
              m[f.name] = if from_tail {
                FieldView::tail(f.value, constraint=f.constraint)
              } else {
                FieldView::direct(f.value, constraint=f.constraint)
              }
            }
          }
          Some(m)
        }
        _ => None
      }
    None => None
  }
}

///|
fn parse_nonneg_index(seg : String) -> Int32? {
  if seg.is_empty() {
    return None
  }
  let chars = seg.to_array()
  if chars.length() > 1 && chars[0] == '0' {
    return None
  }
  let mut acc : Int64 = 0L
  for ch in chars {
    let code = ch.to_int()
    if code < 48 || code > 57 {
      return None
    }
    acc = acc * 10L + (code - 48).to_int64()
    if acc > 2147483647L {
      return None
    }
  }
  Some(acc.to_int())
}

///|
fn unwrap_value_container(
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.Value raise InspectFail {
  let mut cur = val
  while true {
    consume_inspect_step(budget)
    match cur {
      Constrained(inner, _) => cur = inner
      Disjunction(d) if d.items.length() == 1 => cur = d.items[0].value
      _ => return cur
    }
  }
  cur
}

///|
fn lookup_child(
  view : FieldView?,
  map_opt : Map[String, FieldView]?,
  name : String,
  budget : @eval.EvalBudget,
) -> FieldView? raise InspectFail {
  match map_opt {
    Some(m) => return m.get(name)
    None => ()
  }
  match view {
    None => None
    Some(fv) => {
      let from_tail = fv.lookup is TailConstraint(_)
      match unwrap_value_container(fv.value(), budget) {
        Struct(s) => {
          for f in s.fields {
            consume_inspect_step(budget)
            if f.kind == Regular && f.name == name {
              return Some(
                if from_tail {
                  FieldView::tail(f.value, constraint=f.constraint)
                } else {
                  FieldView::direct(f.value, constraint=f.constraint)
                },
              )
            }
          }
          None
        }
        List(lv) =>
          match parse_nonneg_index(name) {
            None => None
            Some(idx) =>
              if idx < lv.elems.length() {
                Some(
                  if from_tail {
                    FieldView::tail(lv.elems[idx])
                  } else {
                    FieldView::direct(lv.elems[idx])
                  },
                )
              } else {
                match lv.tail {
                  Some(tail_val) => Some(FieldView::tail(tail_val))
                  None => None
                }
              }
          }
        _ => None
      }
    }
  }
}

///|
fn collect_union_field_names(
  left_map : Map[String, FieldView]?,
  right_map : Map[String, FieldView]?,
  unified_map : Map[String, FieldView]?,
  path : Array[String],
  left_index : ErrorPathIndex,
  right_index : ErrorPathIndex,
  unified_index : ErrorPathIndex,
  budget : @eval.EvalBudget,
) -> Array[String] raise InspectFail {
  let seen : Map[String, Bool] = Map([])
  match left_map {
    Some(m) =>
      for entry in m {
        consume_inspect_step(budget)
        seen[entry.0] = true
      }
    None => ()
  }
  match right_map {
    Some(m) =>
      for entry in m {
        consume_inspect_step(budget)
        seen[entry.0] = true
      }
    None => ()
  }
  match unified_map {
    Some(m) =>
      for entry in m {
        consume_inspect_step(budget)
        seen[entry.0] = true
      }
    None => ()
  }
  left_index.add_child_names(path, seen, budget)
  right_index.add_child_names(path, seen, budget)
  unified_index.add_child_names(path, seen, budget)
  let names : Array[String] = []
  for entry in seen {
    consume_inspect_step(budget)
    names.push(entry.0)
  }
  names.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
  names
}

///|
fn is_absent_or_struct(view : FieldView?) -> Bool {
  match view {
    None => true
    Some(fv) => fv.value() is Struct(_)
  }
}

///|
fn merge_field_constraints(
  a : @syntax.FieldConstraint,
  b : @syntax.FieldConstraint,
) -> @syntax.FieldConstraint {
  match (a, b) {
    (Normal, _) | (_, Normal) => Normal
    (Required, _) | (_, Required) => Required
    (Optional, Optional) => Optional
  }
}

///|
fn fallback_unify_views(
  left : FieldView?,
  right : FieldView?,
  budget : @eval.EvalBudget,
  cfg : @eval.EvalConfig,
) -> FieldView? {
  match (left, right) {
    (None, None) => None
    (Some(l), None) => Some(l)
    (None, Some(r)) => Some(r)
    (Some(l), Some(r)) => {
      let raw = @eval.unify(l.value(), r.value(), budget)
      let checked = @eval.validate_determined_constraints(
        raw,
        budget,
        validator?=cfg.validator_resolver,
      )
      let constraint = merge_field_constraints(l.constraint, r.constraint)
      let lookup = match (l.lookup, r.lookup) {
        (TailConstraint(_), TailConstraint(_)) => TailConstraint(checked)
        _ => Direct(checked)
      }
      Some({ lookup, constraint, })
    }
  }
}

///|
fn prefix_errors(
  path : Array[String],
  errs : Array[@eval.CueError],
) -> Array[@eval.CueError] {
  if path.is_empty() {
    return @eval.dedup_sorted_errors(errs)
  }
  let out : Array[@eval.CueError] = []
  for err in errs {
    let full = path.copy()
    for seg in err.path {
      full.push(seg)
    }
    out.push({ ..err, path: full, })
  }
  @eval.dedup_sorted_errors(out)
}

///|
fn collect_constrained_leaf_errors(
  path : Array[String],
  val : @eval.Value,
  budget : @eval.EvalBudget,
  cfg : @eval.EvalConfig,
) -> Array[@eval.CueError] raise InspectFail {
  match val {
    Constrained(inner, cs) =>
      match
        @eval.validate_matchn_value(
          inner,
          cs,
          budget,
          validator?=cfg.validator_resolver,
        ) {
        Ok(_) => []
        Err(errs) => {
          let hard : Array[@eval.CueError] = []
          for e in errs {
            consume_inspect_step(budget)
            if e.kind == ResourceLimit {
              raise InspectFail(e)
            }
            if e.kind != Incomplete && e.kind != MissingRequired {
              hard.push(e)
            }
          }
          prefix_errors(path, hard)
        }
      }
    _ => []
  }
}

///|
fn build_leaf_row(
  path : Array[String],
  left : FieldView?,
  right : FieldView?,
  unified : FieldView?,
  left_collapsed : Bool,
  right_collapsed : Bool,
  unified_collapsed : Bool,
  left_index : ErrorPathIndex,
  right_index : ErrorPathIndex,
  unified_index : ErrorPathIndex,
  budget : @eval.EvalBudget,
  cfg : @eval.EvalConfig,
  approx_bytes : Ref[Int64],
) -> LatticeRow raise InspectFail {
  consume_inspect_step(budget)
  let exact_l_errs = left_index.exact_at(path, budget)
  let exact_r_errs = right_index.exact_at(path, budget)
  let exact_u_errs = unified_index.exact_at(path, budget)
  let eff_left : FieldView? = match left {
    Some(_) => left
    None =>
      if !exact_l_errs.is_empty() {
        Some(FieldView::direct(@eval.Bottom(exact_l_errs)))
      } else {
        None
      }
  }
  let eff_right : FieldView? = match right {
    Some(_) => right
    None =>
      if !exact_r_errs.is_empty() {
        Some(FieldView::direct(@eval.Bottom(exact_r_errs)))
      } else {
        None
      }
  }
  let left_state = classify_field_view(eff_left, budget, cfg)
  let right_state = classify_field_view(eff_right, budget, cfg)
  let left_text = format_field_view(eff_left, budget)
  let right_text = format_field_view(eff_right, budget)

  let (unified_state, unified_text, row_errs) : (
    String,
    String,
    Array[@eval.CueError],
  ) = if !exact_u_errs.is_empty() {
    ("conflict", "_|_", exact_u_errs)
  } else {
    match unified {
      Some(u_fv) => {
        let st = classify_field_view(Some(u_fv), budget, cfg)
        let txt = format_field_view(Some(u_fv), budget)
        let errs = if st == "conflict" && u_fv.constraint != Optional {
          collect_constrained_leaf_errors(path, u_fv.value(), budget, cfg)
        } else {
          []
        }
        (st, txt, errs)
      }
      None =>
        if unified_collapsed {
          // Never synthesize merged conflict errors from single-side failures
          // when the unified root collapsed due to a sibling conflict.
          if left_collapsed ||
            right_collapsed ||
            left_state == "conflict" ||
            right_state == "conflict" {
            ("constraint", UNAVAILABLE_DUE_TO_CONFLICT, [])
          } else {
            match fallback_unify_views(eff_left, eff_right, budget, cfg) {
              None => ("absent", "", [])
              Some(fb) => {
                let fb_state = classify_field_view(Some(fb), budget, cfg)
                if fb_state == "conflict" {
                  ("constraint", UNAVAILABLE_DUE_TO_CONFLICT, [])
                } else {
                  (fb_state, format_field_view(Some(fb), budget), [])
                }
              }
            }
          }
        } else {
          ("absent", "", [])
        }
    }
  }

  let limits = budget.limits()
  let max_out = limits.max_output_bytes.to_int64()
  let mut bytes = approx_bytes.val + 128L
  check_output_bytes_budget(bytes, limits)
  for seg in path {
    consume_inspect_step(budget)
    bytes = add_utf8_bytes_bounded(bytes, seg, max_out) + 4L
    check_output_bytes_budget(bytes, limits)
  }
  bytes = add_utf8_bytes_bounded(bytes, left_text, max_out)
  check_output_bytes_budget(bytes, limits)
  bytes = add_utf8_bytes_bounded(bytes, right_text, max_out)
  check_output_bytes_budget(bytes, limits)
  bytes = add_utf8_bytes_bounded(bytes, unified_text, max_out)
  check_output_bytes_budget(bytes, limits)
  for e in row_errs {
    consume_inspect_step(budget)
    bytes += 64L
    check_output_bytes_budget(bytes, limits)
    for seg in e.path {
      consume_inspect_step(budget)
      bytes = add_utf8_bytes_bounded(bytes, seg, max_out) + 4L
      check_output_bytes_budget(bytes, limits)
    }
    bytes = add_utf8_bytes_bounded(bytes, e.message, max_out)
    check_output_bytes_budget(bytes, limits)
  }
  approx_bytes.val = bytes
  {
    path: path.copy(),
    left: left_text,
    right: right_text,
    unified: unified_text,
    left_state,
    right_state,
    unified_state,
    converged: unified_state == "concrete",
    errors: row_errs,
  }
}

///|
fn walk_lattice_rows(
  path : Array[String],
  left : FieldView?,
  right : FieldView?,
  unified : FieldView?,
  left_collapsed : Bool,
  right_collapsed : Bool,
  unified_collapsed : Bool,
  left_index : ErrorPathIndex,
  right_index : ErrorPathIndex,
  unified_index : ErrorPathIndex,
  rows : Array[LatticeRow],
  budget : @eval.EvalBudget,
  cfg : @eval.EvalConfig,
  approx_bytes : Ref[Int64],
) -> Unit raise InspectFail {
  consume_inspect_step(budget)
  match budget.enter_depth() {
    Err(e) => raise InspectFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  let left_map = regular_field_map(left, budget)
  let right_map = regular_field_map(right, budget)
  let unified_map = regular_field_map(unified, budget)
  let names = collect_union_field_names(
    left_map, right_map, unified_map, path, left_index, right_index, unified_index,
    budget,
  )
  let exact_u_errs = unified_index.exact_at(path, budget)
  let desc_u_err = unified_index.has_descendant(path, budget)
  let child_left_collapsed = left_collapsed ||
    (match left {
      Some({ lookup: Direct(Bottom(_)), constraint: Normal | Required, }) =>
        true
      _ => false
    })
  let child_right_collapsed = right_collapsed ||
    (match right {
      Some({ lookup: Direct(Bottom(_)), constraint: Normal | Required, }) =>
        true
      _ => false
    })
  let child_unified_collapsed = unified_collapsed ||
    (match unified {
      Some({ lookup: Direct(Bottom(_)), constraint: Normal | Required, }) =>
        true
      _ => false
    })
  if path.is_empty() {
    if !exact_u_errs.is_empty() {
      rows.push(
        build_leaf_row(
          path, left, right, unified, child_left_collapsed, child_right_collapsed,
          child_unified_collapsed, left_index, right_index, unified_index, budget,
          cfg, approx_bytes,
        ),
      )
      if names.is_empty() {
        return
      }
    }
    if names.is_empty() {
      let is_all_empty_struct = is_absent_or_struct(left) &&
        is_absent_or_struct(right) &&
        is_absent_or_struct(unified)
      if !is_all_empty_struct {
        rows.push(
          build_leaf_row(
            path, left, right, unified, child_left_collapsed, child_right_collapsed,
            child_unified_collapsed, left_index, right_index, unified_index, budget,
            cfg, approx_bytes,
          ),
        )
      }
      return
    }
    for name in names {
      path.push(name)
      walk_lattice_rows(
        path,
        lookup_child(left, left_map, name, budget),
        lookup_child(right, right_map, name, budget),
        lookup_child(unified, unified_map, name, budget),
        child_left_collapsed,
        child_right_collapsed,
        child_unified_collapsed,
        left_index,
        right_index,
        unified_index,
        rows,
        budget,
        cfg,
        approx_bytes,
      )
      let _ = path.pop()
    }
    return
  }
  let can_recurse = exact_u_errs.is_empty() &&
    !names.is_empty() &&
    (
      desc_u_err ||
      (
        is_absent_or_struct(left) &&
        is_absent_or_struct(right) &&
        is_absent_or_struct(unified)
      )
    )
  if can_recurse {
    for name in names {
      path.push(name)
      walk_lattice_rows(
        path,
        lookup_child(left, left_map, name, budget),
        lookup_child(right, right_map, name, budget),
        lookup_child(unified, unified_map, name, budget),
        child_left_collapsed,
        child_right_collapsed,
        child_unified_collapsed,
        left_index,
        right_index,
        unified_index,
        rows,
        budget,
        cfg,
        approx_bytes,
      )
      let _ = path.pop()
    }
  } else {
    rows.push(
      build_leaf_row(
        path, left, right, unified, child_left_collapsed, child_right_collapsed,
        child_unified_collapsed, left_index, right_index, unified_index, budget,
        cfg, approx_bytes,
      ),
    )
  }
}

///|
fn write_lattice_row(w : BoundedJsonWriter, row : LatticeRow) -> Unit {
  if w.exceeded {
    return
  }
  w.write_raw_string("{\"path\":")
  w.write_json_string_array(row.path)
  w.write_raw_string(",\"left\":")
  w.write_json_string(row.left)
  w.write_raw_string(",\"right\":")
  w.write_json_string(row.right)
  w.write_raw_string(",\"unified\":")
  w.write_json_string(row.unified)
  w.write_raw_string(",\"left_state\":")
  w.write_json_string(row.left_state)
  w.write_raw_string(",\"right_state\":")
  w.write_json_string(row.right_state)
  w.write_raw_string(",\"unified_state\":")
  w.write_json_string(row.unified_state)
  w.write_raw_string(",\"converged\":")
  w.write_raw_string(if row.converged { "true" } else { "false" })
  w.write_raw_string(",\"errors\":")
  write_json_errors(w, row.errors)
  w.write_raw_char('}')
}

///|
fn serialize_lattice_response(
  ok : Bool,
  unified_ok : Bool,
  unified_output : String,
  left_errors : Array[@eval.CueError],
  right_errors : Array[@eval.CueError],
  unified_errors : Array[@eval.CueError],
  rows : Array[LatticeRow],
  top_errors : Array[@eval.CueError]?,
  limits : @eval.EvalLimits,
) -> String {
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":")
  w.write_raw_string(if ok { "true" } else { "false" })
  w.write_raw_string(",\"unified_ok\":")
  w.write_raw_string(if unified_ok { "true" } else { "false" })
  w.write_raw_string(",\"unified_output\":")
  w.write_json_string(unified_output)
  w.write_raw_string(",\"left_errors\":")
  write_json_errors(w, left_errors)
  w.write_raw_string(",\"right_errors\":")
  write_json_errors(w, right_errors)
  w.write_raw_string(",\"unified_errors\":")
  write_json_errors(w, unified_errors)
  w.write_raw_string(",\"rows\":[")
  for i, row in rows {
    if w.exceeded {
      break
    }
    if i > 0 {
      w.write_raw_char(',')
    }
    write_lattice_row(w, row)
  }
  w.write_raw_char(']')
  match top_errors {
    Some(errs) => {
      w.write_raw_string(",\"errors\":")
      write_json_errors(w, errs)
    }
    None => ()
  }
  w.write_raw_char('}')
  w.finish()
}

///|
/// Inspects lattice convergence between two CUE files `left_cue` (`A`) and
/// `right_cue` (`B`), preserving independent file `import`s and `let` bindings.
///
/// Parses both files separately, evaluates `A` alone, `B` alone, and merged
/// `A & B` via multi-file `@eval.eval_files_with_config`, and walks the union
/// of all regular fields across `A`, `B`, and `A & B`.
#export_name("inspect_lattice")
pub fn inspect_lattice(left_cue : String, right_cue : String) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([left_cue, right_cue], limits) {
    Err(errs) =>
      return serialize_lattice_response(
        false,
        false,
        "",
        [],
        [],
        errs,
        [],
        Some(errs),
        limits,
      )
    Ok(_) => ()
  }
  let left_parse = @syntax.parse_file(left_cue)
  let right_parse = @syntax.parse_file(right_cue)
  let cfg = @builtins.default_eval_config(limits~)
  match (left_parse, right_parse) {
    (Ok(left_file), Ok(right_file)) => {
      let left_raw = @eval.eval_file_with_config(left_file, cfg)
      let left_val = @eval.validate_determined_constraints(
        left_raw,
        @eval.EvalBudget::new(limits),
        validator?=cfg.validator_resolver,
      )
      let left_errors = @eval.collect_errors(left_val)

      let right_raw = @eval.eval_file_with_config(right_file, cfg)
      let right_val = @eval.validate_determined_constraints(
        right_raw,
        @eval.EvalBudget::new(limits),
        validator?=cfg.validator_resolver,
      )
      let right_errors = @eval.collect_errors(right_val)

      let unified_raw = @eval.eval_files_with_config(
        [left_file, right_file],
        cfg,
      )
      let unified_val = @eval.validate_determined_constraints(
        unified_raw,
        @eval.EvalBudget::new(limits),
        validator?=cfg.validator_resolver,
      )
      let unified_errors = @eval.collect_errors(unified_val)
      let unified_ok = unified_errors.is_empty()

      let fmt_budget = @eval.EvalBudget::new(limits)
      let unified_output = match
        @codec.format_value_with_budget(
          unified_val,
          fmt_budget,
          include_imports=true,
        ) {
        Ok(text) => text
        Err(errs) =>
          return serialize_lattice_response(
            false,
            false,
            "",
            left_errors,
            right_errors,
            errs,
            [],
            Some(errs),
            limits,
          )
      }

      let walk_budget = @eval.EvalBudget::new(limits)
      let approx_bytes : Ref[Int64] = {
        val: add_utf8_bytes_bounded(
          0L,
          unified_output,
          limits.max_output_bytes.to_int64(),
        ),
      }
      let rows : Array[LatticeRow] = []
      let path : Array[String] = []
      let left_root = FieldView::direct(left_val)
      let right_root = FieldView::direct(right_val)
      let unified_root = FieldView::direct(unified_val)
      let walk_res : Result[Unit, @eval.CueError] = try {
        let left_index = ErrorPathIndex::build(left_errors, walk_budget)
        let right_index = ErrorPathIndex::build(right_errors, walk_budget)
        let unified_index = ErrorPathIndex::build(unified_errors, walk_budget)
        walk_lattice_rows(
          path,
          Some(left_root),
          Some(right_root),
          Some(unified_root),
          left_val.is_bottom(),
          right_val.is_bottom(),
          unified_val.is_bottom(),
          left_index,
          right_index,
          unified_index,
          rows,
          walk_budget,
          cfg,
          approx_bytes,
        )
        Ok(())
      } catch {
        InspectFail(err) => Err(err)
      }
      match walk_res {
        Err(err) =>
          return serialize_lattice_response(
            false,
            false,
            "",
            left_errors,
            right_errors,
            [err],
            [],
            Some([err]),
            limits,
          )
        Ok(_) => ()
      }
      serialize_lattice_response(
        true,
        unified_ok,
        unified_output,
        left_errors,
        right_errors,
        unified_errors,
        rows,
        None,
        limits,
      )
    }
    _ => {
      let left_errors : Array[@eval.CueError] = match left_parse {
        Err(err) => [syntax_err_to_cue(err)]
        Ok(left_file) => {
          let left_raw = @eval.eval_file_with_config(left_file, cfg)
          let left_val = @eval.validate_determined_constraints(
            left_raw,
            @eval.EvalBudget::new(limits),
            validator?=cfg.validator_resolver,
          )
          @eval.collect_errors(left_val)
        }
      }
      let right_errors : Array[@eval.CueError] = match right_parse {
        Err(err) => [syntax_err_to_cue(err)]
        Ok(right_file) => {
          let right_raw = @eval.eval_file_with_config(right_file, cfg)
          let right_val = @eval.validate_determined_constraints(
            right_raw,
            @eval.EvalBudget::new(limits),
            validator?=cfg.validator_resolver,
          )
          @eval.collect_errors(right_val)
        }
      }
      let unified_errors : Array[@eval.CueError] = []
      match left_parse {
        Err(err) => unified_errors.push(syntax_err_to_cue(err))
        Ok(_) => ()
      }
      match right_parse {
        Err(err) => unified_errors.push(syntax_err_to_cue(err))
        Ok(_) => ()
      }
      serialize_lattice_response(
        true,
        false,
        "",
        left_errors,
        right_errors,
        @eval.dedup_sorted_errors(unified_errors),
        [],
        None,
        limits,
      )
    }
  }
}

///|
/// Imports a JSON Schema (Draft-07 or Draft 2020-12) document into CUE source
/// defining `def_name` (defaults to `"#Schema"` when empty).
#export_name("import_json_schema_api")
pub fn import_json_schema_api(
  schema_json : String,
  def_name : String,
) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([schema_json, def_name], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let trimmed_def = trim_ws(def_name)
  let eff_def = if trimmed_def.is_empty() { "#Schema" } else { trimmed_def }
  match @cuesmith.import_json_schema(schema_json, def_name=eff_def, limits~) {
    Ok(cue_src) => json_ok_single_field("cue", cue_src, limits)
    Err(errs) => json_error_envelope(errs, limits)
  }
}

///|
/// Evaluates `cue_source` and exports a JSON Schema Draft 2020-12 document
/// (optionally targeting `def_name` when non-empty).
#export_name("export_json_schema_api")
pub fn export_json_schema_api(cue_source : String, def_name : String) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([cue_source, def_name], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let trimmed_def = trim_ws(def_name)
  let def_opt : String? = if trimmed_def.is_empty() {
    None
  } else {
    Some(trimmed_def)
  }
  match
    @cuesmith.export_json_schema(
      cue_source,
      def_name?=def_opt,
      limits~,
      indent=2,
    ) {
    Ok(schema_json) => json_ok_single_field("schema", schema_json, limits)
    Err(errs) => json_error_envelope(errs, limits)
  }
}

///|
fn repeat_string(chunk : String, count : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<count {
    buf.write_string(chunk)
  }
  buf.to_string()
}

///|
fn build_stress_source(preset : String) -> String? {
  match preset {
    "disjunction_bomb" => {
      let buf = StringBuilder()
      buf.write_string("bomb: ")
      for i in 0..<12 {
        if i > 0 {
          buf.write_string(" & ")
        }
        buf.write_string("({f\{i}: 1} | {f\{i}: 2})")
      }
      Some(buf.to_string())
    }
    "cycle_loop" =>
      Some(
        (
          #|a: b + 1
          #|b: a + 1
        ),
      )
    "deep_nesting" => {
      let buf = StringBuilder()
      for _ in 0..<256 {
        buf.write_string("{a:")
      }
      buf.write_char('1')
      for _ in 0..<256 {
        buf.write_char('}')
      }
      Some(buf.to_string())
    }
    "regex_redos" => {
      let payload = repeat_string("a", 80) + "c"
      Some("x: =~\"^(a+)+b$\" & \"\{payload}\"")
    }
    _ => None
  }
}

///|
fn is_deep_nesting_error(err : @eval.CueError) -> Bool {
  let lower = ascii_lower(err.message)
  match err.kind {
    ResourceLimit => lower.contains("depth")
    SyntaxError =>
      lower.contains("maximum nesting depth") ||
      (
        lower.contains("depth") &&
        (lower.contains("exceed") || lower.contains("limit"))
      )
    _ => false
  }
}

///|
/// Returns `true` only when `errs` contains the expected guardrail error kind
/// for `preset`.
pub fn preset_matches_expected_guardrail(
  preset : String,
  errs : Array[@eval.CueError],
) -> Bool {
  for err in errs {
    let matched = match preset {
      "disjunction_bomb" => err.kind == ResourceLimit
      "cycle_loop" => err.kind == CycleError
      "deep_nesting" => is_deep_nesting_error(err)
      "regex_redos" => err.kind == RegexConflict
      _ => false
    }
    if matched {
      return true
    }
  }
  false
}

///|
/// Runs one of the 4 built-in adversarial guardrail stress presets under
/// `EvalLimits::default()`:
/// - `"disjunction_bomb"`: 12-factor Cartesian disjunction explosion (`ResourceLimit`)
/// - `"cycle_loop"`: mutual arithmetic cycle (`CycleError`)
/// - `"deep_nesting"`: 256-deep nested structs (`SyntaxError` / `ResourceLimit`)
/// - `"regex_redos"`: catastrophic backtracking pattern against 80 `'a'`s (`RegexConflict`)
#export_name("stress_preset")
pub fn stress_preset(preset_name : String) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([preset_name], limits) {
    Err(errs) => {
      let w = BoundedJsonWriter::new(limits)
      w.write_raw_string(
        "{\"ok\":false,\"preset\":\"\",\"guardrail_triggered\":false,\"source\":\"\",\"errors\":",
      )
      write_json_errors(w, errs)
      w.write_raw_char('}')
      return w.finish()
    }
    Ok(_) => ()
  }
  let normalized = ascii_lower(trim_ws(preset_name))
  let source = match build_stress_source(normalized) {
    Some(s) => s
    None => {
      let preview = sanitize_short_arg(preset_name, MAX_DIAG_ARG_CHARS)
      let errs = [
        @eval.CueError::new(
          InvalidArg,
          "unknown stress preset `\{preview}` (expected \"disjunction_bomb\", \"cycle_loop\", \"deep_nesting\", or \"regex_redos\")",
        ),
      ]
      let w = BoundedJsonWriter::new(limits)
      w.write_raw_string(
        "{\"ok\":false,\"preset\":\"\",\"guardrail_triggered\":false,\"source\":\"\",\"errors\":",
      )
      write_json_errors(w, errs)
      w.write_raw_char('}')
      return w.finish()
    }
  }
  let cfg = @builtins.default_eval_config(limits~)
  let val = @eval.eval_source_with_config(source, cfg)
  let checked = @eval.validate_determined_constraints(
    val,
    @eval.EvalBudget::new(limits),
    validator?=cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(checked)
  let triggered = preset_matches_expected_guardrail(normalized, errs)
  let ok = errs.is_empty()
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":")
  w.write_raw_string(if ok { "true" } else { "false" })
  w.write_raw_string(",\"preset\":")
  w.write_json_string(normalized)
  w.write_raw_string(",\"guardrail_triggered\":")
  w.write_raw_string(if triggered { "true" } else { "false" })
  w.write_raw_string(",\"source\":")
  w.write_json_string(source)
  w.write_raw_string(",\"errors\":")
  write_json_errors(w, errs)
  w.write_raw_char('}')
  w.finish()
}

// ============================================================================
// Multi-File LSP, Workspace Trim, and Cross-Format Schema Diff APIs
// ============================================================================

///|
/// Maximum virtual workspace files accepted by `lsp_reset` and `trim_workspace`.
const MAX_STUDIO_FILES : Int32 = 64

///|
/// Stateful LSP server instance retained across `lsp_reset` and
/// `lsp_handle_message` calls within the Studio WASM/JS worker.
let studio_lsp_server : Ref[@lsp.LspServer?] = { val: None, }

///|
fn contains_nul(s : String) -> Bool {
  for ch in s {
    if ch == '\u{0000}' {
      return true
    }
  }
  false
}

///|
fn is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn normalize_ws_path(path : String) -> String {
  let slash_buf = StringBuilder()
  for ch in path {
    if ch == '\\' {
      slash_buf.write_char('/')
    } else {
      slash_buf.write_char(ch)
    }
  }
  let slash = slash_buf.to_string()
  if slash.is_empty() {
    return "."
  }
  let chars = slash.to_array()
  let (prefix, rest_start) = if chars.length() >= 2 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    (chars.length() == 2 || chars[2] == '/') {
    let p = StringBuilder()
    p.write_char(chars[0])
    p.write_string(":/")
    let start = if chars.length() >= 3 { 3 } else { 2 }
    (p.to_string(), start)
  } else if chars[0] == '/' {
    ("/", 1)
  } else {
    ("", 0)
  }
  let segs : Array[String] = []
  let seg_buf = StringBuilder()
  for i in rest_start..<chars.length() {
    if chars[i] == '/' {
      segs.push(seg_buf.to_string())
      seg_buf.reset()
    } else {
      seg_buf.write_char(chars[i])
    }
  }
  segs.push(seg_buf.to_string())
  let stack : Array[String] = []
  for seg in segs {
    if seg.is_empty() || seg == "." {
      continue
    }
    if seg == ".." {
      if !stack.is_empty() && stack[stack.length() - 1] != ".." {
        let _ = stack.pop()
      } else if prefix.is_empty() {
        stack.push("..")
      }
    } else {
      stack.push(seg)
    }
  }
  if prefix.is_empty() {
    if stack.is_empty() {
      "."
    } else {
      stack.join("/")
    }
  } else if stack.is_empty() {
    prefix
  } else {
    let joined = stack.join("/")
    "\{prefix}\{joined}"
  }
}

///|
fn parent_dir_of_norm(norm_path : String) -> String? {
  if norm_path == "." || norm_path == "/" {
    return None
  }
  let chars = norm_path.to_array()
  if chars.length() == 3 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    chars[2] == '/' {
    return None
  }
  let mut last_slash = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  if last_slash < 0 {
    return Some(".")
  }
  if last_slash == 0 {
    return Some("/")
  }
  if last_slash == 2 && is_ascii_alpha(chars[0]) && chars[1] == ':' {
    let buf = StringBuilder()
    buf.write_char(chars[0])
    buf.write_string(":/")
    return Some(buf.to_string())
  }
  let buf = StringBuilder()
  for i in 0..<last_slash {
    buf.write_char(chars[i])
  }
  Some(buf.to_string())
}

///|
fn join_ws_path(dir : String, child : String) -> String {
  if dir == "." {
    normalize_ws_path(child)
  } else if dir.has_suffix("/") {
    normalize_ws_path("\{dir}\{child}")
  } else {
    normalize_ws_path("\{dir}/\{child}")
  }
}

///|
fn validate_workspace_file_path(
  path : String,
) -> Result[Unit, Array[@eval.CueError]] {
  if trim_ws(path).is_empty() {
    return Err([
      @eval.CueError::new(InvalidArg, "workspace file path must not be empty"),
    ])
  }
  if contains_nul(path) {
    return Err([
      @eval.CueError::new(
        InvalidArg,
        "workspace file path must not contain NUL byte",
      ),
    ])
  }
  Ok(())
}

///|
fn parse_workspace_files(
  files_json : String,
  extra_sources : Array[String],
  limits : @eval.EvalLimits,
) -> Result[Array[(String, String)], Array[@eval.CueError]] {
  let parsed = match @lsp.JsonValue::parse(files_json) {
    Ok(v) => v
    Err(msg) =>
      return Err([@eval.CueError::new(InvalidArg, "invalid files_json: \{msg}")])
  }
  let entries : Array[(String, String)] = []
  match parsed {
    JArray(items) => {
      if items.length() > MAX_STUDIO_FILES {
        return Err([
          @eval.CueError::new(
            ResourceLimit,
            "workspace file count (\{items.length()}) exceeds limit (\{MAX_STUDIO_FILES})",
          ),
        ])
      }
      for item in items {
        match item {
          JObject(_) => {
            let path = match item.get("path") {
              Some(JString(p)) => p
              _ =>
                return Err([
                  @eval.CueError::new(
                    InvalidArg,
                    "each workspace file entry must have a string \"path\" field",
                  ),
                ])
            }
            let content = match item.get("content") {
              Some(JString(c)) => c
              _ =>
                return Err([
                  @eval.CueError::new(
                    InvalidArg,
                    "each workspace file entry must have a string \"content\" field",
                  ),
                ])
            }
            match validate_workspace_file_path(path) {
              Err(errs) => return Err(errs)
              Ok(_) => ()
            }
            entries.push((path, content))
          }
          _ =>
            return Err([
              @eval.CueError::new(
                InvalidArg,
                "each workspace file entry must be a JSON object with \"path\" and \"content\"",
              ),
            ])
        }
      }
    }
    JObject(pairs) => {
      if pairs.length() > MAX_STUDIO_FILES {
        return Err([
          @eval.CueError::new(
            ResourceLimit,
            "workspace file count (\{pairs.length()}) exceeds limit (\{MAX_STUDIO_FILES})",
          ),
        ])
      }
      for pair in pairs {
        let (path, val) = pair
        match validate_workspace_file_path(path) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
        match val {
          JString(content) => entries.push((path, content))
          _ => {
            let preview = sanitize_short_arg(path, MAX_DIAG_ARG_CHARS)
            return Err([
              @eval.CueError::new(
                InvalidArg,
                "workspace file content for `\{preview}` must be a string",
              ),
            ])
          }
        }
      }
    }
    _ =>
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "files_json must be a JSON array of {path, content} objects or a JSON {path: content} object",
        ),
      ])
  }
  let all_sources : Array[String] = []
  for s in extra_sources {
    all_sources.push(s)
  }
  for entry in entries {
    all_sources.push(entry.0)
    all_sources.push(entry.1)
  }
  match check_sources_bytes(all_sources, limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  Ok(entries)
}

///|
/// Resets the stateful Studio `LspServer` with a virtual `MemoryFs` workspace
/// parsed from `files_json` and `root_uri` (defaults to `"file:///workspace"`).
#export_name("lsp_reset")
pub fn lsp_reset(files_json : String, root_uri : String) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([files_json, root_uri], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  if contains_nul(root_uri) {
    return json_single_error(
      InvalidArg,
      "root_uri must not contain NUL byte",
      limits,
    )
  }
  let entries = match parse_workspace_files(files_json, [root_uri], limits) {
    Ok(e) => e
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let trimmed_root = trim_ws(root_uri)
  let eff_root = if trimmed_root.is_empty() {
    "file:///workspace"
  } else {
    trimmed_root
  }
  let mem = @modsys.MemoryFs::new()
  for entry in entries {
    mem.add_file(entry.0, entry.1)
  }
  studio_lsp_server.val = Some(
    @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri=eff_root, limits~),
  )
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":true,\"root_uri\":")
  w.write_json_string(eff_root)
  w.write_raw_string(",\"file_count\":")
  w.write_raw_string(entries.length().to_string())
  w.write_raw_char('}')
  w.finish()
}

///|
/// Dispatches a single JSON-RPC 2.0 message string to the active Studio
/// `LspServer` (lazily creating one if `lsp_reset` has not been called yet).
#export_name("lsp_handle_message")
pub fn lsp_handle_message(json_msg : String) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([json_msg], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let server = match studio_lsp_server.val {
    Some(s) => s
    None => {
      let s = @lsp.LspServer::new(limits~)
      studio_lsp_server.val = Some(s)
      s
    }
  }
  let msgs = server.handle_json(json_msg)
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":true,\"messages\":[")
  for i, msg in msgs {
    if w.exceeded {
      break
    }
    if i > 0 {
      w.write_raw_char(',')
    }
    w.write_raw_string(msg)
  }
  w.write_raw_string("],\"should_exit\":")
  w.write_raw_string(if server.should_exit() { "true" } else { "false" })
  w.write_raw_string(",\"exit_code\":")
  w.write_raw_string(server.exit_code().to_string())
  w.write_raw_char('}')
  w.finish()
}

///|
fn trim_err_to_cue(err : @trim.TrimError) -> @eval.CueError {
  let kind : @eval.CueErrorKind = match err.kind {
    SyntaxError => SyntaxError
    ResourceLimit => ResourceLimit
    EvalError | EquivalenceProofFailed => InvalidOp
    ModuleError => InvalidArg
  }
  @eval.CueError::new(kind, err.format(), span?=err.span)
}

///|
fn has_cue_mod_in_ancestors(fs : @modsys.ModuleFs, start_dir : String) -> Bool {
  let mut cur : String? = Some(start_dir)
  while cur is Some(dir) {
    let cue_mod = join_ws_path(dir, "cue.mod")
    match (fs.path_kind)(cue_mod) {
      Ok(Dir) => return true
      _ => ()
    }
    cur = parent_dir_of_norm(dir)
  }
  false
}

///|
fn dir_contains_files_in_map(
  file_map : Map[String, String],
  norm_dir : String,
) -> Bool {
  if file_map.is_empty() {
    return false
  }
  if norm_dir == "." {
    for p, _ in file_map {
      if !p.has_prefix("/") {
        return true
      }
    }
    return false
  }
  if norm_dir == "/" {
    for p, _ in file_map {
      if p.has_prefix("/") {
        return true
      }
    }
    return false
  }
  let prefix = if norm_dir.has_suffix("/") { norm_dir } else { "\{norm_dir}/" }
  for p, _ in file_map {
    if p.has_prefix(prefix) {
      return true
    }
  }
  false
}

///|
/// Trims redundant fields from a virtual workspace file or package directory
/// loaded from `files_json`, returning proof metadata and unified diffs.
#export_name("trim_workspace")
pub fn trim_workspace(files_json : String, target_path : String) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([files_json, target_path], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  if contains_nul(target_path) {
    return json_single_error(
      InvalidArg,
      "target_path must not contain NUL byte",
      limits,
    )
  }
  let trimmed_target = trim_ws(target_path)
  if trimmed_target.is_empty() {
    return json_single_error(
      InvalidArg,
      "target_path must not be empty",
      limits,
    )
  }
  let entries = match parse_workspace_files(files_json, [target_path], limits) {
    Ok(e) => e
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let mem = @modsys.MemoryFs::new()
  let file_map : Map[String, String] = Map([])
  for entry in entries {
    mem.add_file(entry.0, entry.1)
    file_map[normalize_ws_path(entry.0)] = entry.1
  }
  let norm_target = normalize_ws_path(trimmed_target)
  let fs = mem.to_module_fs()
  let options : @trim.TrimOptions = {
    max_probes: @trim.DEFAULT_MAX_TRIM_PROBES,
    limits,
  }
  let trim_res : Result[@trim.TrimResult, Array[@trim.TrimError]] = match
    file_map.get(norm_target) {
    Some(content) => {
      let parent = parent_dir_of_norm(norm_target).unwrap_or(".")
      let (has_pkg_clause, pkg_name_opt) : (Bool, String?) = match
        @syntax.parse_file(content) {
        Ok(ast) =>
          match ast.package_clause {
            Some(pc) => (true, Some(pc.name))
            None => (false, None)
          }
        Err(_) => (false, None)
      }
      let mut has_sibling_cue = false
      for p, _ in file_map {
        if p != norm_target &&
          p.has_suffix(".cue") &&
          parent_dir_of_norm(p).unwrap_or(".") == parent {
          has_sibling_cue = true
          break
        }
      }
      if has_pkg_clause ||
        has_sibling_cue ||
        has_cue_mod_in_ancestors(fs, parent) {
        @trim.trim_package(fs, parent, pkg_name?=pkg_name_opt, options~)
      } else {
        @trim.trim_sources([(norm_target, content)], options~)
      }
    }
    None =>
      match (fs.path_kind)(norm_target) {
        Ok(Dir) if dir_contains_files_in_map(file_map, norm_target) =>
          @trim.trim_package(fs, norm_target, options~)
        _ => {
          let preview = sanitize_short_arg(trimmed_target, MAX_DIAG_ARG_CHARS)
          return json_single_error(
            InvalidArg,
            "target_path `\{preview}` matches no file or directory in workspace",
            limits,
          )
        }
      }
  }
  let res = match trim_res {
    Ok(r) => r
    Err(errs) => return json_error_envelope(errs.map(trim_err_to_cue), limits)
  }
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":true,\"changed\":")
  w.write_raw_string(if res.changed { "true" } else { "false" })
  w.write_raw_string(",\"proof_verified\":")
  w.write_raw_string(if res.proof_verified { "true" } else { "false" })
  w.write_raw_string(",\"probes_used\":")
  w.write_raw_string(res.probes_used.to_string())
  w.write_raw_string(",\"files\":[")
  for i, f in res.files {
    if w.exceeded {
      break
    }
    if i > 0 {
      w.write_raw_char(',')
    }
    w.write_raw_string("{\"path\":")
    w.write_json_string(f.path)
    w.write_raw_string(",\"changed\":")
    w.write_raw_string(if f.changed { "true" } else { "false" })
    w.write_raw_string(",\"proof_verified\":")
    w.write_raw_string(if f.proof_verified { "true" } else { "false" })
    w.write_raw_string(",\"removed_paths\":")
    w.write_json_string_array(f.removed_paths)
    w.write_raw_string(",\"trimmed\":")
    w.write_json_string(f.trimmed)
    w.write_raw_string(",\"diff\":")
    w.write_json_string(@trim.unified_diff(f.path, f.original, f.trimmed))
    w.write_raw_char('}')
  }
  w.write_raw_string("]}")
  w.finish()
}

///|
fn parse_schema_format(
  raw : String,
  arg_name : String,
) -> Result[@compat.SchemaFormat, Array[@eval.CueError]] {
  let norm = ascii_lower(trim_ws(raw))
  match norm {
    "" | "auto" => Ok(Auto)
    "cue" => Ok(Cue)
    "json-schema" => Ok(JsonSchema)
    "openapi" => Ok(OpenApi)
    _ => {
      let preview = sanitize_short_arg(raw, MAX_DIAG_ARG_CHARS)
      Err([
        @eval.CueError::new(
          InvalidArg,
          "unsupported \{arg_name} `\{preview}` (expected \"auto\", \"cue\", \"json-schema\", or \"openapi\")",
        ),
      ])
    }
  }
}

///|
fn compat_severity_str(sev : @compat.ChangeSeverity) -> String {
  match sev {
    Breaking => "breaking"
    Compatible => "compatible"
    Info => "info"
  }
}

///|
fn compat_kind_name(kind : @compat.ChangeKind) -> String {
  match kind {
    RequiredFieldAdded => "RequiredFieldAdded"
    FieldRemoved => "FieldRemoved"
    FieldBecameRequired => "FieldBecameRequired"
    TypeNarrowed => "TypeNarrowed"
    EnumValueRemoved => "EnumValueRemoved"
    BoundsTightened => "BoundsTightened"
    RegexTightened => "RegexTightened"
    StructClosed => "StructClosed"
    ListLengthTightened => "ListLengthTightened"
    ConstraintAdded => "ConstraintAdded"
    ValueNarrowed => "ValueNarrowed"
    OptionalFieldAdded => "OptionalFieldAdded"
    FieldBecameOptional => "FieldBecameOptional"
    TypeWidened => "TypeWidened"
    EnumValueAdded => "EnumValueAdded"
    BoundsWidened => "BoundsWidened"
    RegexWidened => "RegexWidened"
    StructOpened => "StructOpened"
    ListWidened => "ListWidened"
    DefaultChanged => "DefaultChanged"
    ConstraintRelaxed => "ConstraintRelaxed"
    ValueWidened => "ValueWidened"
  }
}

///|
fn diff_schemas_api_with_limits(
  old_source : String,
  new_source : String,
  old_format : String,
  new_format : String,
  def_name : String,
  limits : @eval.EvalLimits,
) -> String {
  match
    check_sources_bytes(
      [old_source, new_source, old_format, new_format, def_name],
      limits,
    ) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  let ofmt = match parse_schema_format(old_format, "old_format") {
    Ok(f) => f
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let nfmt = match parse_schema_format(new_format, "new_format") {
    Ok(f) => f
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let trimmed_def = trim_ws(def_name)
  let trimmed_def_opt : String? = if trimmed_def.is_empty() {
    None
  } else {
    Some(trimmed_def)
  }
  let options : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    def_name: trimmed_def_opt,
    old_format: ofmt,
    new_format: nfmt,
    limits,
  }
  let report = match @compat.diff_schemas(old_source, new_source, options~) {
    Ok(r) => r
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let w = BoundedJsonWriter::new(limits)
  w.write_raw_string("{\"ok\":true,\"compatible\":")
  w.write_raw_string(if report.compatible { "true" } else { "false" })
  w.write_raw_string(",\"breaking_count\":")
  w.write_raw_string(report.breaking_count.to_string())
  w.write_raw_string(",\"compatible_count\":")
  w.write_raw_string(report.compatible_count.to_string())
  w.write_raw_string(",\"info_count\":")
  w.write_raw_string(report.info_count.to_string())
  w.write_raw_string(",\"changes\":[")
  for i, ch in report.changes {
    if w.exceeded {
      return w.finish()
    }
    if i > 0 {
      w.write_raw_char(',')
    }
    w.write_raw_string("{\"severity\":")
    w.write_json_string(compat_severity_str(ch.severity))
    w.write_raw_string(",\"kind\":")
    w.write_json_string(compat_kind_name(ch.kind))
    w.write_raw_string(",\"path\":")
    w.write_json_string_array(ch.path)
    w.write_raw_string(",\"old_repr\":")
    w.write_json_string(ch.old_summary)
    w.write_raw_string(",\"new_repr\":")
    w.write_json_string(ch.new_summary)
    w.write_raw_string(",\"message\":")
    w.write_json_string(ch.message)
    w.write_raw_char('}')
  }
  w.write_raw_string("],\"text\":")
  if w.exceeded {
    return w.finish()
  }
  let text = match
    @compat.format_text_bounded(report, w.remaining_bytes_i32()) {
    Ok(s) => s
    Err(err) => return json_single_error(ResourceLimit, err.message(), limits)
  }
  w.write_json_string(text)
  w.write_raw_string(",\"markdown\":")
  if w.exceeded {
    return w.finish()
  }
  let markdown = match
    @compat.format_markdown_bounded(report, w.remaining_bytes_i32()) {
    Ok(s) => s
    Err(err) => return json_single_error(ResourceLimit, err.message(), limits)
  }
  w.write_json_string(markdown)
  w.write_raw_string(",\"sarif\":")
  if w.exceeded {
    return w.finish()
  }
  let sarif = match
    @compat.format_sarif_bounded(report, w.remaining_bytes_i32(), indent=2) {
    Ok(s) => s
    Err(err) => return json_single_error(ResourceLimit, err.message(), limits)
  }
  w.write_json_string(sarif)
  w.write_raw_char('}')
  w.finish()
}

///|
/// Compares `old_source` and `new_source` across CUE, JSON Schema, or OpenAPI
/// 3.x formats and returns semantic breaking/compatible change diagnostics,
/// human-readable summary text, GitHub-Flavored Markdown PR summary, and a
/// SARIF 2.1.0 report.
#export_name("diff_schemas_api")
pub fn diff_schemas_api(
  old_source : String,
  new_source : String,
  old_format : String,
  new_format : String,
  def_name : String,
) -> String {
  diff_schemas_api_with_limits(
    old_source,
    new_source,
    old_format,
    new_format,
    def_name,
    @eval.EvalLimits::default(),
  )
}

///|
priv enum StudioGraphFormat {
  StudioGraphJson
  StudioGraphMermaid
  StudioGraphDot
}

///|
fn parse_studio_graph_format(
  raw : String,
) -> Result[StudioGraphFormat, Array[@eval.CueError]] {
  let norm = ascii_lower(trim_ws(raw))
  match norm {
    "" | "json" => Ok(StudioGraphJson)
    "mermaid" => Ok(StudioGraphMermaid)
    "dot" => Ok(StudioGraphDot)
    _ => {
      let preview = sanitize_short_arg(raw, MAX_DIAG_ARG_CHARS)
      Err([
        @eval.CueError::new(
          InvalidArg,
          "unsupported graph format `\{preview}` (expected \"json\", \"mermaid\", or \"dot\")",
        ),
      ])
    }
  }
}

///|
fn is_cue_mod_path(norm_path : String) -> Bool {
  norm_path == "cue.mod" ||
  norm_path.has_prefix("cue.mod/") ||
  norm_path.has_suffix("/cue.mod") ||
  norm_path.contains("/cue.mod/")
}

///|
fn studio_dep_node_id(dep : @eval.PackageUnit) -> String {
  if dep.import_path.is_empty() {
    return "<pkg>:" + dep.pkg_name
  }
  if dep.import_path.contains(":") || dep.pkg_name.is_empty() {
    return dep.import_path
  }
  let mut last_slash : Int32 = -1
  let chars = dep.import_path.to_array()
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  let tail_buf = StringBuilder()
  for i in (last_slash + 1)..<chars.length() {
    tail_buf.write_char(chars[i])
  }
  let tail = tail_buf.to_string()
  if dep.pkg_name == tail {
    dep.import_path
  } else {
    "\{dep.import_path}:\{dep.pkg_name}"
  }
}

///|
fn strip_import_qualifier(raw : String) -> String {
  let chars = raw.to_array()
  let buf = StringBuilder()
  for ch in chars {
    if ch == ':' {
      break
    }
    buf.write_char(ch)
  }
  buf.to_string()
}

///|
fn candidate_dep_dirs(
  manifest : @modsys.ModuleManifest?,
  dep_base : String,
) -> Array[String] {
  let dirs : Array[String] = []
  match manifest {
    Some(m) => {
      if !m.import_prefix.is_empty() {
        if dep_base == m.import_prefix {
          dirs.push(normalize_ws_path(m.root_dir))
        } else if dep_base.has_prefix("\{m.import_prefix}/") {
          let rel = dep_base.unsafe_substring(
            start=m.import_prefix.length() + 1,
            end=dep_base.length(),
          )
          dirs.push(join_ws_path(normalize_ws_path(m.root_dir), rel))
        }
      }
      let root = normalize_ws_path(m.root_dir)
      for bucket in ["pkg", "gen", "usr"] {
        dirs.push(join_ws_path(root, "cue.mod/\{bucket}/\{dep_base}"))
      }
    }
    None => ()
  }
  dirs
}

///|
fn basename_of_norm(norm_path : String) -> String {
  let chars = norm_path.to_array()
  let mut last_slash = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  if last_slash < 0 {
    return norm_path
  }
  let buf = StringBuilder()
  for i in (last_slash + 1)..<chars.length() {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn is_studio_loadable_cue_file(norm_path : String) -> Bool {
  let base = basename_of_norm(norm_path)
  !base.has_prefix(".") &&
  base.has_suffix(".cue") &&
  !base.has_suffix("_tool.cue")
}

///|
fn collect_verified_node_files(
  resolved : @modsys.ResolvedPackageGraph,
  dep_graph : @modsys.PackageDepGraph,
  file_map : Map[String, String],
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let sorted_paths : Array[String] = []
  for p, _ in file_map {
    sorted_paths.push(p)
  }
  sorted_paths.sort()

  // Root package -> earliest deterministic root source file in file_map
  let root_candidates : Array[String] = []
  for rf in resolved.root.files {
    let norm = normalize_ws_path(rf.path)
    if file_map.contains(norm) {
      root_candidates.push(norm)
    }
  }
  root_candidates.sort()
  if !root_candidates.is_empty() {
    out.push((dep_graph.root_id, root_candidates[0]))
  }

  // Dependency packages -> verified by @modsys directory precedence, loadable
  // entry rules (skipping hidden dot-files and *_tool.cue), and AST package_clause
  let seen_ids : Map[String, Bool] = Map([])
  seen_ids[dep_graph.root_id] = true
  for dep in resolved.deps {
    let nid = studio_dep_node_id(dep)
    if seen_ids.contains(nid) {
      continue
    }
    let dep_base = strip_import_qualifier(dep.import_path)
    let dirs = candidate_dep_dirs(resolved.manifest, dep_base)
    if dirs.is_empty() {
      continue
    }
    let mut matched : String? = None
    // Follow @modsys resolution precedence strictly (local -> cue.mod/pkg -> gen -> usr):
    // inspect the first directory in `dirs` that exists in `file_map`.
    for cand_dir in dirs {
      if !dir_contains_files_in_map(file_map, cand_dir) {
        continue
      }
      for p in sorted_paths {
        if !is_studio_loadable_cue_file(p) {
          continue
        }
        let pdir = parent_dir_of_norm(p).unwrap_or(".")
        if pdir != cand_dir {
          continue
        }
        match file_map.get(p) {
          Some(content) =>
            match @syntax.parse_file(content) {
              Ok(ast) => {
                let pkg = match ast.package_clause {
                  Some(pc) => pc.name
                  None => ""
                }
                if pkg == dep.pkg_name {
                  matched = Some(p)
                  break
                }
              }
              Err(_) => ()
            }
          None => ()
        }
      }
      break
    }
    match matched {
      Some(file_path) => {
        seen_ids[nid] = true
        out.push((nid, file_path))
      }
      None => ()
    }
  }
  out
}

///|
/// Resolves a CUE package dependency graph from `files_json` and returns
/// either canonical JSON graph + verified `node_files` map, Mermaid, or DOT.
#export_name("dep_graph_workspace")
pub fn dep_graph_workspace(
  files_json : String,
  target_path : String,
  include_stdlib : Bool,
  format : String,
) -> String {
  let limits = @eval.EvalLimits::default()
  match check_sources_bytes([files_json, target_path, format], limits) {
    Err(errs) => return json_error_envelope(errs, limits)
    Ok(_) => ()
  }
  if contains_nul(target_path) {
    return json_single_error(
      InvalidArg,
      "target_path must not contain NUL byte",
      limits,
    )
  }
  let trimmed_target = trim_ws(target_path)
  if trimmed_target.is_empty() {
    return json_single_error(
      InvalidArg,
      "target_path must not be empty",
      limits,
    )
  }
  let fmt = match parse_studio_graph_format(format) {
    Ok(f) => f
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let entries = match
    parse_workspace_files(files_json, [target_path, format], limits) {
    Ok(e) => e
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let mem = @modsys.MemoryFs::new()
  let file_map : Map[String, String] = Map([])
  for entry in entries {
    let norm_p = normalize_ws_path(entry.0)
    if file_map.contains(norm_p) {
      let preview = sanitize_short_arg(norm_p, MAX_DIAG_ARG_CHARS)
      return json_single_error(
        InvalidArg,
        "duplicate normalized workspace file path `\{preview}`",
        limits,
      )
    }
    mem.add_file(norm_p, entry.1)
    file_map[norm_p] = entry.1
  }
  let norm_target = normalize_ws_path(trimmed_target)
  if is_cue_mod_path(norm_target) {
    let preview = sanitize_short_arg(trimmed_target, MAX_DIAG_ARG_CHARS)
    return json_single_error(
      InvalidArg,
      "target_path `\{preview}` points inside cue.mod metadata; select a CUE source file or package directory",
      limits,
    )
  }
  let fs = mem.to_module_fs()
  let mod_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    eval_limits: limits,
  }
  let resolved_res : Result[@modsys.ResolvedPackageGraph, Array[@eval.CueError]] = match
    file_map.get(norm_target) {
    Some(content) =>
      match @syntax.parse_file(content) {
        Err(syn_err) =>
          Err([
            @eval.CueError::new(
              SyntaxError,
              syn_err.message(),
              span=syn_err.span(),
            ).with_prefix(norm_target),
          ])
        Ok(ast) => {
          let pkg_name_opt = match ast.package_clause {
            Some(pc) => Some(pc.name)
            None => None
          }
          let parent = parent_dir_of_norm(norm_target).unwrap_or(".")
          match
            @modsys.resolve_package(
              fs,
              parent,
              pkg_name?=pkg_name_opt,
              limits=mod_limits,
            ) {
            Ok(r) => Ok(r)
            Err(errs) => Err(errs.map(fn(e) { e.to_cue_error() }))
          }
        }
      }
    None =>
      match (fs.path_kind)(norm_target) {
        Ok(Dir) if dir_contains_files_in_map(file_map, norm_target) =>
          match @modsys.resolve_package(fs, norm_target, limits=mod_limits) {
            Ok(r) => Ok(r)
            Err(errs) => Err(errs.map(fn(e) { e.to_cue_error() }))
          }
        _ => {
          let preview = sanitize_short_arg(trimmed_target, MAX_DIAG_ARG_CHARS)
          Err([
            @eval.CueError::new(
              InvalidArg,
              "target_path `\{preview}` matches no file or directory in workspace",
            ),
          ])
        }
      }
  }
  let resolved = match resolved_res {
    Ok(r) => r
    Err(errs) => return json_error_envelope(errs, limits)
  }
  let dep_graph = @modsys.build_dep_graph(resolved, include_stdlib~)
  let w = BoundedJsonWriter::new(limits)
  match fmt {
    StudioGraphJson => {
      let graph_json = match
        @modsys.format_graph_json_bounded(
          dep_graph,
          limits.max_output_bytes,
          indent=0,
        ) {
        Ok(s) => s
        Err(limit_err) =>
          return json_single_error(ResourceLimit, limit_err.message(), limits)
      }
      let node_files = collect_verified_node_files(
        resolved, dep_graph, file_map,
      )
      w.write_raw_string("{\"ok\":true,\"format\":\"json\",\"graph\":")
      w.write_raw_string(graph_json)
      w.write_raw_string(",\"node_files\":{")
      for i, pair in node_files {
        if w.exceeded {
          break
        }
        if i > 0 {
          w.write_raw_char(',')
        }
        w.write_json_string(pair.0)
        w.write_raw_char(':')
        w.write_json_string(pair.1)
      }
      w.write_raw_string("}}")
    }
    StudioGraphMermaid => {
      let mmd = match
        @modsys.format_graph_mermaid_bounded(dep_graph, limits.max_output_bytes) {
        Ok(s) => s
        Err(limit_err) =>
          return json_single_error(ResourceLimit, limit_err.message(), limits)
      }
      w.write_raw_string("{\"ok\":true,\"format\":\"mermaid\",\"output\":")
      w.write_json_string(mmd)
      w.write_raw_char('}')
    }
    StudioGraphDot => {
      let dot = match
        @modsys.format_graph_dot_bounded(dep_graph, limits.max_output_bytes) {
        Ok(s) => s
        Err(limit_err) =>
          return json_single_error(ResourceLimit, limit_err.message(), limits)
      }
      w.write_raw_string("{\"ok\":true,\"format\":\"dot\",\"output\":")
      w.write_json_string(dot)
      w.write_raw_char('}')
    }
  }
  w.finish()
}

///|
test "whitebox format_cue_with_limits aborts on nested unindented short comments exceeding small max_output_bytes" {
  let small_sb = StringBuilder()
  for _ in 0..<20 {
    small_sb.write_string("a:{\n")
  }
  for _ in 0..<40 {
    small_sb.write_string("//\n")
  }
  for _ in 0..<20 {
    small_sb.write_string("}\n")
  }
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 256,
  }
  let res_tight = format_cue_with_limits(small_sb.to_string(), tight_limits)
  assert_true(res_tight.contains("\"ok\":false"))
  assert_true(res_tight.contains("\"kind\":\"ResourceLimit\""))
  assert_true(res_tight.contains("output size"))
}

///|
test "whitebox BoundedJsonWriter enforces tight and default max_output_bytes" {
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 128,
  }
  let long_err = @eval.CueError::new(InvalidArg, repeat_string("z", 500))
  assert_eq(
    json_error_envelope([long_err], tight_limits),
    OUTPUT_LIMIT_FALLBACK_JSON,
  )

  let nul_750k = repeat_string("\u{00}", 750_000)
  let huge_nul_err = @eval.CueError::new(InvalidArg, nul_750k)
  assert_eq(
    json_error_envelope([huge_nul_err], @eval.EvalLimits::default()),
    OUTPUT_LIMIT_FALLBACK_JSON,
  )
}

///|
test "whitebox ErrorPathIndex shares prefix trie, separates dotted keys, and enforces budgets" {
  let errs = [
    @eval.CueError::new(ValueConflict, "dotted").with_prefix("a.b"),
    @eval.CueError::new(TypeConflict, "nested")
    .with_prefix("b")
    .with_prefix("a"),
  ]
  let ok_budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let idx = ErrorPathIndex::build(errs, ok_budget)
  assert_true(ok_budget.steps_used() > 0)
  let steps_before_query = ok_budget.steps_used()
  assert_eq(idx.exact_at(["a.b"], ok_budget).length(), 1)
  assert_eq(idx.exact_at(["a.b"], ok_budget)[0].kind, ValueConflict)
  assert_eq(idx.exact_at(["a", "b"], ok_budget).length(), 1)
  assert_eq(idx.exact_at(["a", "b"], ok_budget)[0].kind, TypeConflict)
  assert_true(idx.has_descendant(["a"], ok_budget))
  assert_true(!idx.has_descendant(["a.b"], ok_budget))
  assert_true(ok_budget.steps_used() > steps_before_query)

  // Long shared prefix with 2,000 distinct leaf errors must store the prefix
  // once in the trie (well under a tight 512 KiB limit that full-key copying
  // would blow past at ~100 MiB).
  let long_prefix = repeat_string("p", 50_000)
  let fanout_errs : Array[@eval.CueError] = []
  for i in 0..<2_000 {
    fanout_errs.push(
      @eval.CueError::new(ValueConflict, "leaf \{i}")
      .with_prefix("f\{i}")
      .with_prefix(long_prefix),
    )
  }
  let shared_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 512 * 1024,
  }
  let shared_budget = @eval.EvalBudget::new(shared_limits)
  let shared_idx = ErrorPathIndex::build(fanout_errs, shared_budget)
  assert_eq(shared_idx.root.children.length(), 1)
  assert_eq(shared_idx.root.subtree_count, 2_000)
  match shared_idx.find_node([long_prefix], shared_budget) {
    Some(prefix_node) => {
      assert_eq(prefix_node.children.length(), 2_000)
      assert_eq(prefix_node.subtree_count, 2_000)
    }
    None => fail("expected shared prefix node in trie")
  }
  assert_true(shared_idx.has_descendant([long_prefix], shared_budget))
  let leaf_errs = shared_idx.exact_at([long_prefix, "f1999"], shared_budget)
  assert_eq(leaf_errs.length(), 1)
  assert_eq(leaf_errs[0].message, "leaf 1999")

  // Unique trie key storage still enforces max_output_bytes.
  let tiny_byte_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1_024,
  }
  let tiny_byte_budget = @eval.EvalBudget::new(tiny_byte_limits)
  let hit_byte_limit = try {
    let _ = ErrorPathIndex::build(fanout_errs, tiny_byte_budget)
    false
  } catch {
    InspectFail(err) => err.kind == ResourceLimit
  }
  assert_true(hit_byte_limit)

  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  }
  let tight_budget = @eval.EvalBudget::new(tight_limits)
  let hit_limit = try {
    let _ = ErrorPathIndex::build(errs, tight_budget)
    false
  } catch {
    InspectFail(err) => err.kind == ResourceLimit
  }
  assert_true(hit_limit)
}

///|
test "whitebox preset_matches_expected_guardrail requires matching CueErrorKind and depth diagnostics" {
  assert_true(
    preset_matches_expected_guardrail("disjunction_bomb", [
      @eval.CueError::new(ResourceLimit, "branches exceeded"),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("disjunction_bomb", [
      @eval.CueError::new(ValueConflict, "wrong kind"),
    ]),
  )
  assert_true(
    preset_matches_expected_guardrail("cycle_loop", [
      @eval.CueError::new(CycleError, "cycle"),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("cycle_loop", [
      @eval.CueError::new(SyntaxError, "wrong kind"),
    ]),
  )
  assert_true(
    preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(
        SyntaxError,
        "1:129: maximum nesting depth (128) exceeded",
      ),
    ]),
  )
  assert_true(
    preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(
        ResourceLimit,
        "maximum evaluation depth (129) exceeds limit (128)",
      ),
    ]),
  )
  // Unrelated SyntaxError or non-depth ResourceLimit must NOT trigger deep_nesting guardrail!
  assert_true(
    !preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(SyntaxError, "unexpected token maximum"),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(SyntaxError, "1:5: expected ':', found 'depth'"),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(SyntaxError, "1:5: expected ':', found '}'"),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(SyntaxError, "1:1: unexpected end of input"),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(
        ResourceLimit,
        "evaluation steps (200001) exceeds limit (200000)",
      ),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(RegexConflict, "wrong kind"),
    ]),
  )
  assert_true(
    preset_matches_expected_guardrail("regex_redos", [
      @eval.CueError::new(RegexConflict, "regex"),
    ]),
  )
  assert_true(
    !preset_matches_expected_guardrail("regex_redos", [
      @eval.CueError::new(CycleError, "wrong kind"),
    ]),
  )
}
