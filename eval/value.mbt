///|
/// Category of evaluation error in the CUE value lattice.
pub(all) enum CueErrorKind {
  SyntaxError
  TypeConflict
  ValueConflict
  BoundsConflict
  RegexConflict
  FieldNotAllowed
  MissingRequired
  Incomplete
  AmbiguousDefault
  CycleError
  UndefinedRef
  InvalidOp
  ResourceLimit
  InvalidArg
} derive(Eq, Debug)

///|
/// A structured CUE evaluation diagnostic carrying its field path and optional span.
pub(all) struct CueError {
  path : Array[String]
  kind : CueErrorKind
  message : String
  span : @syntax.Span?
} derive(Eq, Debug)

///|
/// Creates a `CueError` with an empty path and optional source span.
pub fn CueError::new(
  kind : CueErrorKind,
  message : String,
  span? : @syntax.Span,
) -> CueError {
  { path: [], kind, message, span, }
}

///|
/// Formats the error's field path as dot-separated segments.
pub fn CueError::format_path(self : CueError) -> String {
  if self.path.is_empty() {
    return ""
  }
  let buf = StringBuilder()
  for i, seg in self.path {
    if i > 0 {
      buf.write_char('.')
    }
    buf.write_string(seg)
  }
  buf.to_string()
}

///|
/// Formats the error including its path (if non-empty) and message.
pub fn CueError::format(self : CueError) -> String {
  let p = self.format_path()
  let base = if p.is_empty() { self.message } else { "\{p}: \{self.message}" }
  match self.span {
    Some(sp) => "\{base} (line \{sp.start.line}, col \{sp.start.column})"
    None => base
  }
}

///|
/// Returns a copy of this error with `seg` prepended to `path`.
pub fn CueError::with_prefix(self : CueError, seg : String) -> CueError {
  let path : Array[String] = [seg]
  for item in self.path {
    path.push(item)
  }
  { path, kind: self.kind, message: self.message, span: self.span, }
}

///|
/// One OR-clause in CUE's AND-of-ORs struct closedness model.
pub(all) struct AllowedSet {
  fields : Array[String]
  patterns : Array[Value]
  allow_all : Bool
} derive(Eq, Debug)

///|
/// A pattern constraint `[key_constraint]: value_constraint` on a struct.
pub(all) struct PatternConstraint {
  key_constraint : Value
  value_constraint : Value
  alias_name : String?
} derive(Eq, Debug)

///|
/// A single field entry inside a `StructValue`.
pub(all) struct StructField {
  name : String
  kind : @syntax.IdentKind
  constraint : @syntax.FieldConstraint
  value : Value
} derive(Eq, Debug)

///|
/// Canonical CUE struct value with fields, pattern constraints, and closedness rules.
pub(all) struct StructValue {
  fields : Array[StructField]
  patterns : Array[PatternConstraint]
  closed_rules : Array[AllowedSet]
  allow_ellipsis : Bool
  deferred_ids : Array[Int]
} derive(Eq, Debug)

///|
/// A CUE list value: fixed prefix elements plus optional open tail element constraint.
pub(all) struct ListValue {
  elems : Array[Value]
  tail : Value?
} derive(Eq, Debug)

///|
/// One branch of a CUE disjunction, optionally marked as default (`*`).
pub(all) struct Disjunct {
  value : Value
  is_default : Bool
} derive(Eq, Debug)

///|
/// Canonical CUE disjunction value with branch list and default-elimination tracking.
pub(all) struct DisjunctionValue {
  items : Array[Disjunct]
  default_eliminated : Bool
} derive(Eq, Debug)

///|
/// Constructs a `DisjunctionValue` with `default_eliminated` defaulting to `false`.
pub fn DisjunctionValue::new(
  items : Array[Disjunct],
  default_eliminated? : Bool = false,
) -> DisjunctionValue {
  { items, default_eliminated, }
}

///|
/// Core CUE value lattice representation.
pub(all) enum Value {
  Top
  Bottom(Array[CueError])
  Null
  BoolKind
  Bool(Bool)
  NumKind(NumBounds)
  Int(BigInt)
  Float(Double)
  StringKind(StringBounds, RegexConstraints)
  String(String)
  BytesKind(BytesBounds)
  Bytes(Bytes)
  Struct(StructValue)
  List(ListValue)
  Disjunction(DisjunctionValue)
} derive(Eq, Debug)

///|
/// Constructs a validated finite `Value::Float`, rejecting `NaN`/`±Inf` and normalizing `-0.0` to `0.0`.
pub fn Value::float(d : Double) -> Value {
  match NumValue::float(d) {
    Ok(Float(clean)) => Float(clean)
    Ok(Int(_)) =>
      bottom_err(InvalidOp, "unexpected integer from float constructor")
    Err(msg) => bottom_err(InvalidOp, msg)
  }
}

///|
/// Returns `true` if `self` is `Bottom`.
pub fn Value::is_bottom(self : Value) -> Bool {
  match self {
    Bottom(_) => true
    _ => false
  }
}

///|
/// Returns `true` if `self` is `Top`.
pub fn Value::is_top(self : Value) -> Bool {
  match self {
    Top => true
    _ => false
  }
}

///|
/// Returns the error list if `self` is `Bottom`, or an empty array otherwise.
pub fn Value::errors(self : Value) -> Array[CueError] {
  match self {
    Bottom(errs) => errs
    _ => []
  }
}

///|
/// Constructs a `Bottom` value containing a single `CueError`.
pub fn bottom_err(
  kind : CueErrorKind,
  message : String,
  span? : @syntax.Span,
) -> Value {
  Bottom([CueError::new(kind, message, span?)])
}

///|
fn error_kind_rank(kind : CueErrorKind) -> Int {
  match kind {
    SyntaxError => 0
    TypeConflict => 1
    ValueConflict => 2
    BoundsConflict => 3
    RegexConflict => 4
    FieldNotAllowed => 5
    MissingRequired => 6
    Incomplete => 7
    AmbiguousDefault => 8
    CycleError => 9
    UndefinedRef => 10
    InvalidOp => 11
    ResourceLimit => 12
    InvalidArg => 13
  }
}

///|
fn compare_string_array(a : Array[String], b : Array[String]) -> Int {
  let min_len = if a.length() <= b.length() { a.length() } else { b.length() }
  for i in 0..<min_len {
    let cmp = a[i].compare(b[i])
    if cmp != 0 {
      return cmp
    }
  }
  a.length().compare(b.length())
}

///|
fn compare_position(a : @syntax.Position, b : @syntax.Position) -> Int {
  let c1 = a.offset.compare(b.offset)
  if c1 != 0 {
    return c1
  }
  let c2 = a.line.compare(b.line)
  if c2 != 0 {
    return c2
  }
  a.column.compare(b.column)
}

///|
fn compare_opt_span(a : @syntax.Span?, b : @syntax.Span?) -> Int {
  match (a, b) {
    (None, None) => 0
    (None, Some(_)) => -1
    (Some(_), None) => 1
    (Some(sa), Some(sb)) => {
      let c = compare_position(sa.start, sb.start)
      if c != 0 {
        c
      } else {
        compare_position(sa.end, sb.end)
      }
    }
  }
}

///|
fn compare_cue_error(a : CueError, b : CueError) -> Int {
  let c_path = compare_string_array(a.path, b.path)
  if c_path != 0 {
    return c_path
  }
  let c_kind = error_kind_rank(a.kind).compare(error_kind_rank(b.kind))
  if c_kind != 0 {
    return c_kind
  }
  let c_msg = a.message.compare(b.message)
  if c_msg != 0 {
    return c_msg
  }
  compare_opt_span(a.span, b.span)
}

///|
/// Returns the first `ResourceLimit` diagnostic in `errs`, if any.
pub fn first_resource_limit_error(errs : Array[CueError]) -> CueError? {
  for err in errs {
    if err.kind == ResourceLimit {
      return Some(err)
    }
  }
  None
}

///|
/// Ensures a `Bottom` error list is never empty.
pub fn normalize_bottom_errors(errs : Array[CueError]) -> Array[CueError] {
  if errs.is_empty() {
    [CueError::new(ValueConflict, "bottom value")]
  } else {
    errs
  }
}

///|
/// Returns a canonically sorted, deduplicated copy of `errs` in O(n log n) time.
pub fn dedup_sorted_errors(errs : Array[CueError]) -> Array[CueError] {
  if errs.length() <= 1 {
    return errs.copy()
  }
  let sorted = errs.copy()
  sorted.sort_by(compare_cue_error)
  let out : Array[CueError] = [sorted[0]]
  for i in 1..<sorted.length() {
    if sorted[i] != sorted[i - 1] {
      out.push(sorted[i])
    }
  }
  out
}

///|
/// Merges two error lists, preserving canonical sorted unique order in O(n log n) time.
pub fn merge_errors(
  a : Array[CueError],
  b : Array[CueError],
) -> Array[CueError] {
  let combined : Array[CueError] = []
  for err in a {
    combined.push(err)
  }
  for err in b {
    combined.push(err)
  }
  if combined.length() <= 1 {
    return combined
  }
  combined.sort_by(compare_cue_error)
  let out : Array[CueError] = [combined[0]]
  for i in 1..<combined.length() {
    if combined[i] != combined[i - 1] {
      out.push(combined[i])
    }
  }
  out
}

///|
fn collect_errors_rec(val : Value, out : Array[CueError]) -> Unit {
  match val {
    Bottom(errs) =>
      for err in normalize_bottom_errors(errs) {
        out.push(err)
      }
    Struct(s) =>
      for f in s.fields {
        if f.constraint == Optional {
          continue
        }
        let sub : Array[CueError] = []
        collect_errors_rec(f.value, sub)
        for err in sub {
          out.push(err.with_prefix(f.name))
        }
      }
    List(l) =>
      for i, elem in l.elems {
        let sub : Array[CueError] = []
        collect_errors_rec(elem, sub)
        let seg = i.to_string()
        for err in sub {
          out.push(err.with_prefix(seg))
        }
      }
    _ => ()
  }
}

///|
/// Recursively collects all `Bottom` errors across structs and lists with full dot-paths, deduplicated.
pub fn collect_errors(val : Value) -> Array[CueError] {
  let out : Array[CueError] = []
  collect_errors_rec(val, out)
  dedup_sorted_errors(out)
}

///|
fn ident_kind_rank(kind : @syntax.IdentKind) -> Int {
  match kind {
    Regular => 0
    Def => 1
    Hidden => 2
    HiddenDef => 3
  }
}

///|
fn write_error_key(e : CueError, buf : StringBuilder) -> Unit {
  buf.write_char('(')
  buf.write_string(error_kind_rank(e.kind).to_string())
  buf.write_char(':')
  buf.write_char('[')
  for i, seg in e.path {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(format_cue_string_lit(seg))
  }
  buf.write_string("]:")
  buf.write_string(format_cue_string_lit(e.message))
  match e.span {
    Some(sp) =>
      buf.write_string(
        ":\{sp.start.offset},\{sp.start.line},\{sp.start.column}-\{sp.end.offset},\{sp.end.line},\{sp.end.column}",
      )
    None => ()
  }
  buf.write_char(')')
}

///|
fn write_value_key(val : Value, buf : StringBuilder) -> Unit {
  match val {
    Top => buf.write_string("0:_")
    Bottom(errs) => {
      buf.write_string("1:[")
      for i, e in errs {
        if i > 0 {
          buf.write_char(',')
        }
        write_error_key(e, buf)
      }
      buf.write_char(']')
    }
    Null => buf.write_string("2:null")
    BoolKind => buf.write_string("3:bool")
    Bool(b) => buf.write_string(if b { "4:true" } else { "4:false" })
    NumKind(nb) => {
      buf.write_string("5:")
      buf.write_string(nb.format())
    }
    Int(n) => {
      buf.write_string("6:")
      buf.write_string(n.to_string())
    }
    Float(d) => {
      buf.write_string("7:")
      buf.write_string(NumValue::Float(d).format())
    }
    StringKind(sb, rc) => {
      buf.write_string("8:")
      buf.write_string(sb.format())
      buf.write_char('|')
      buf.write_string(rc.format())
    }
    String(s) => {
      buf.write_string("9:")
      buf.write_string(format_cue_string_lit(s))
    }
    BytesKind(bb) => {
      buf.write_string("A:")
      buf.write_string(bb.format())
    }
    Bytes(bs) => {
      buf.write_string("B:")
      buf.write_string(format_cue_bytes_lit(bs))
    }
    Struct(s) => {
      buf.write_string("C:{")
      for i, f in s.fields {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(ident_kind_rank(f.kind).to_string())
        buf.write_char(':')
        buf.write_string(format_cue_string_lit(f.name))
        buf.write_char(':')
        buf.write_string(
          match f.constraint {
            Normal => "n"
            Optional => "o"
            Required => "r"
          },
        )
        buf.write_char('=')
        write_value_key(f.value, buf)
      }
      buf.write_string(";p=[")
      for i, p in s.patterns {
        if i > 0 {
          buf.write_char(',')
        }
        write_pattern_key(p, buf)
      }
      buf.write_string("];c=[")
      for i, r in s.closed_rules {
        if i > 0 {
          buf.write_char(',')
        }
        write_allowed_set_key(r, buf)
      }
      buf.write_string("];e=")
      buf.write_string(if s.allow_ellipsis { "1" } else { "0" })
      if !s.deferred_ids.is_empty() {
        buf.write_string(";d=[")
        for i, id in s.deferred_ids {
          if i > 0 {
            buf.write_char(',')
          }
          buf.write_string(id.to_string())
        }
        buf.write_char(']')
      }
      buf.write_char('}')
    }
    List(l) => {
      buf.write_string("D:[")
      for i, e in l.elems {
        if i > 0 {
          buf.write_char(',')
        }
        write_value_key(e, buf)
      }
      match l.tail {
        Some(t) => {
          buf.write_string(";...")
          write_value_key(t, buf)
        }
        None => ()
      }
      buf.write_char(']')
    }
    Disjunction(d) => {
      buf.write_string(if d.default_eliminated { "E:1:(" } else { "E:0:(" })
      for i, item in d.items {
        if i > 0 {
          buf.write_char('|')
        }
        if item.is_default {
          buf.write_char('*')
        }
        write_value_key(item.value, buf)
      }
      buf.write_char(')')
    }
  }
}

///|
fn write_value_key_checked(
  val : Value,
  buf : StringBuilder,
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Unit, CueError] = match val {
    Top => {
      buf.write_string("0:_")
      Ok(())
    }
    Bottom(errs) => {
      buf.write_string("1:[")
      for i, e in errs {
        if i > 0 {
          buf.write_char(',')
        }
        write_error_key(e, buf)
      }
      buf.write_char(']')
      Ok(())
    }
    Null => {
      buf.write_string("2:null")
      Ok(())
    }
    BoolKind => {
      buf.write_string("3:bool")
      Ok(())
    }
    Bool(b) => {
      buf.write_string(if b { "4:true" } else { "4:false" })
      Ok(())
    }
    NumKind(nb) => {
      buf.write_string("5:")
      buf.write_string(nb.format())
      Ok(())
    }
    Int(n) => {
      buf.write_string("6:")
      buf.write_string(n.to_string())
      Ok(())
    }
    Float(d) => {
      buf.write_string("7:")
      buf.write_string(NumValue::Float(d).format())
      Ok(())
    }
    StringKind(sb, rc) => {
      buf.write_string("8:")
      buf.write_string(sb.format())
      buf.write_char('|')
      buf.write_string(rc.format())
      Ok(())
    }
    String(s) => {
      buf.write_string("9:")
      buf.write_string(format_cue_string_lit(s))
      Ok(())
    }
    BytesKind(bb) => {
      buf.write_string("A:")
      buf.write_string(bb.format())
      Ok(())
    }
    Bytes(bs) => {
      buf.write_string("B:")
      buf.write_string(format_cue_bytes_lit(bs))
      Ok(())
    }
    Struct(s) => {
      buf.write_string("C:{")
      let mut err_opt : CueError? = None
      for i, f in s.fields {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(ident_kind_rank(f.kind).to_string())
        buf.write_char(':')
        buf.write_string(format_cue_string_lit(f.name))
        buf.write_char(':')
        buf.write_string(
          match f.constraint {
            Normal => "n"
            Optional => "o"
            Required => "r"
          },
        )
        buf.write_char('=')
        match write_value_key_checked(f.value, buf, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(_) => ()
        }
      }
      if err_opt is None {
        buf.write_string(";p=[")
        for i, p in s.patterns {
          if i > 0 {
            buf.write_char(',')
          }
          match write_pattern_key_checked(p, buf, budget) {
            Err(e) => {
              err_opt = Some(e)
              break
            }
            Ok(_) => ()
          }
        }
      }
      if err_opt is None {
        buf.write_string("];c=[")
        for i, r in s.closed_rules {
          if i > 0 {
            buf.write_char(',')
          }
          match write_allowed_set_key_checked(r, buf, budget) {
            Err(e) => {
              err_opt = Some(e)
              break
            }
            Ok(_) => ()
          }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_string("];e=")
          buf.write_string(if s.allow_ellipsis { "1" } else { "0" })
          if !s.deferred_ids.is_empty() {
            buf.write_string(";d=[")
            for i, id in s.deferred_ids {
              match budget.consume_step() {
                Err(e) => {
                  err_opt = Some(CueError::new(ResourceLimit, e.message()))
                  break
                }
                Ok(_) => ()
              }
              if i > 0 {
                buf.write_char(',')
              }
              buf.write_string(id.to_string())
            }
            buf.write_char(']')
          }
          match err_opt {
            Some(e) => Err(e)
            None => {
              buf.write_char('}')
              Ok(())
            }
          }
        }
      }
    }
    List(l) => {
      buf.write_string("D:[")
      let mut err_opt : CueError? = None
      for i, e in l.elems {
        if i > 0 {
          buf.write_char(',')
        }
        match write_value_key_checked(e, buf, budget) {
          Err(err) => {
            err_opt = Some(err)
            break
          }
          Ok(_) => ()
        }
      }
      if err_opt is None {
        match l.tail {
          Some(t) => {
            buf.write_string(";...")
            match write_value_key_checked(t, buf, budget) {
              Err(err) => err_opt = Some(err)
              Ok(_) => ()
            }
          }
          None => ()
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_char(']')
          Ok(())
        }
      }
    }
    Disjunction(d) => {
      buf.write_string(if d.default_eliminated { "E:1:(" } else { "E:0:(" })
      let mut err_opt : CueError? = None
      for i, item in d.items {
        if i > 0 {
          buf.write_char('|')
        }
        if item.is_default {
          buf.write_char('*')
        }
        match write_value_key_checked(item.value, buf, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(_) => ()
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_char(')')
          Ok(())
        }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn write_pattern_key_checked(
  p : PatternConstraint,
  buf : StringBuilder,
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match write_value_key_checked(p.key_constraint, buf, budget) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  buf.write_string("=>")
  match write_value_key_checked(p.value_constraint, buf, budget) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  match p.alias_name {
    Some(a) => {
      buf.write_char('@')
      buf.write_string(format_cue_string_lit(a))
    }
    None => ()
  }
  Ok(())
}

///|
fn write_allowed_set_key_checked(
  r : AllowedSet,
  buf : StringBuilder,
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  buf.write_string(if r.allow_all { "1:" } else { "0:" })
  for i, f in r.fields {
    match budget.consume_step() {
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(format_cue_string_lit(f))
  }
  buf.write_char('|')
  for i, p in r.patterns {
    match budget.consume_step() {
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if i > 0 {
      buf.write_char(',')
    }
    match write_value_key_checked(p, buf, budget) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn value_sort_key_checked(
  val : Value,
  budget : EvalBudget,
) -> Result[String, CueError] {
  let buf = StringBuilder()
  match write_value_key_checked(val, buf, budget) {
    Err(e) => Err(e)
    Ok(_) => Ok(buf.to_string())
  }
}

///|
fn write_pattern_key(p : PatternConstraint, buf : StringBuilder) -> Unit {
  write_value_key(p.key_constraint, buf)
  buf.write_string("=>")
  write_value_key(p.value_constraint, buf)
  match p.alias_name {
    Some(a) => {
      buf.write_char('@')
      buf.write_string(format_cue_string_lit(a))
    }
    None => ()
  }
}

///|
fn write_allowed_set_key(r : AllowedSet, buf : StringBuilder) -> Unit {
  buf.write_string(if r.allow_all { "1:" } else { "0:" })
  for i, f in r.fields {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(format_cue_string_lit(f))
  }
  buf.write_char('|')
  for i, p in r.patterns {
    if i > 0 {
      buf.write_char(',')
    }
    write_value_key(p, buf)
  }
}

///|
fn value_sort_key(val : Value) -> String {
  let buf = StringBuilder()
  write_value_key(val, buf)
  buf.to_string()
}

///|
fn pattern_sort_key(p : PatternConstraint) -> String {
  let buf = StringBuilder()
  write_pattern_key(p, buf)
  buf.to_string()
}

///|
fn allowed_set_sort_key(r : AllowedSet) -> String {
  let buf = StringBuilder()
  write_allowed_set_key(r, buf)
  buf.to_string()
}

///|
fn normalize_allowed_set(set : AllowedSet) -> AllowedSet {
  let sorted_fields = set.fields.copy()
  sorted_fields.sort()
  let fields : Array[String] = []
  for f in sorted_fields {
    if fields.is_empty() || fields[fields.length() - 1] != f {
      fields.push(f)
    }
  }
  let sorted_pats = set.patterns.copy()
  sorted_pats.sort_by(fn(a, b) { value_sort_key(a).compare(value_sort_key(b)) })
  let patterns : Array[Value] = []
  for p in sorted_pats {
    if !patterns.contains(p) {
      patterns.push(p)
    }
  }
  { fields, patterns, allow_all: set.allow_all, }
}

///|
/// Constructs a canonically normalized `StructValue`.
pub fn StructValue::normalized(
  fields : Array[StructField],
  patterns : Array[PatternConstraint],
  closed_rules : Array[AllowedSet],
  allow_ellipsis : Bool,
  deferred_ids? : Array[Int] = [],
) -> StructValue {
  let norm_fields = fields.copy()
  norm_fields.sort_by(fn(a, b) {
    let r = ident_kind_rank(a.kind).compare(ident_kind_rank(b.kind))
    if r != 0 {
      r
    } else {
      a.name.compare(b.name)
    }
  })
  let sorted_pats = patterns.copy()
  sorted_pats.sort_by(fn(a, b) {
    pattern_sort_key(a).compare(pattern_sort_key(b))
  })
  let norm_pats : Array[PatternConstraint] = []
  for p in sorted_pats {
    if !norm_pats.contains(p) {
      norm_pats.push(p)
    }
  }
  let raw_rules : Array[AllowedSet] = []
  for rule in closed_rules {
    if !rule.allow_all {
      raw_rules.push(normalize_allowed_set(rule))
    }
  }
  raw_rules.sort_by(fn(a, b) {
    allowed_set_sort_key(a).compare(allowed_set_sort_key(b))
  })
  let norm_rules : Array[AllowedSet] = []
  for rule in raw_rules {
    if !norm_rules.contains(rule) {
      norm_rules.push(rule)
    }
  }
  let norm_deferred : Array[Int] = []
  if !deferred_ids.is_empty() {
    let sorted_ids = deferred_ids.copy()
    sorted_ids.sort()
    for id in sorted_ids {
      if norm_deferred.is_empty() ||
        norm_deferred[norm_deferred.length() - 1] != id {
        norm_deferred.push(id)
      }
    }
  }
  {
    fields: norm_fields,
    patterns: norm_pats,
    closed_rules: norm_rules,
    allow_ellipsis,
    deferred_ids: norm_deferred,
  }
}

///|
/// Builds an `AllowedSet` representing the fields and pattern constraints declared on `self`.
pub fn StructValue::allowed_set_from_literal(self : StructValue) -> AllowedSet {
  let fields : Array[String] = []
  for f in self.fields {
    if f.kind == Regular {
      fields.push(f.name)
    }
  }
  let patterns : Array[Value] = []
  for p in self.patterns {
    patterns.push(p.key_constraint)
  }
  normalize_allowed_set({ fields, patterns, allow_all: self.allow_ellipsis, })
}

///|
/// Recursively closes structs inside `val`, honoring `budget` nesting limits.
pub fn close_value(val : Value, budget : EvalBudget) -> Value {
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res = match val {
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.fields {
        let closed_v = match f.kind {
          Regular => close_value(f.value, budget)
          Def | Hidden | HiddenDef => f.value
        }
        match closed_v {
          Bottom(errs) if has_resource_limit_error(errs) => {
            budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_fields.push({ ..f, value: closed_v, })
      }
      let new_patterns : Array[PatternConstraint] = []
      for p in s.patterns {
        let closed_vc = close_value(p.value_constraint, budget)
        match closed_vc {
          Bottom(errs) if has_resource_limit_error(errs) => {
            budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_patterns.push({ ..p, value_constraint: closed_vc, })
      }
      let rules = s.closed_rules.copy()
      if !s.allow_ellipsis {
        rules.push(s.allowed_set_from_literal())
      }
      Struct(
        StructValue::normalized(
          new_fields,
          new_patterns,
          rules,
          s.allow_ellipsis,
          deferred_ids=s.deferred_ids,
        ),
      )
    }
    List(l) => {
      let new_elems : Array[Value] = []
      for elem in l.elems {
        let closed_e = close_value(elem, budget)
        match closed_e {
          Bottom(errs) if has_resource_limit_error(errs) => {
            budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_elems.push(closed_e)
      }
      let new_tail = match l.tail {
        Some(t) => {
          let closed_t = close_value(t, budget)
          match closed_t {
            Bottom(errs) if has_resource_limit_error(errs) => {
              budget.leave_depth()
              return Bottom(errs)
            }
            _ => Some(closed_t)
          }
        }
        None => None
      }
      List({ elems: new_elems, tail: new_tail, })
    }
    Disjunction(d) => {
      let new_items : Array[Disjunct] = []
      for item in d.items {
        new_items.push({ ..item, value: close_value(item.value, budget), })
      }
      make_disjunction_with_flag(
        new_items,
        d.default_eliminated || has_any_default(d.items),
        budget,
      )
    }
    _ => val
  }
  budget.leave_depth()
  res
}
