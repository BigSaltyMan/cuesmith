///|
/// Category of evaluation error in the CUE value lattice.
#derive(Eq, Debug)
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
}

///|
/// A structured CUE evaluation diagnostic carrying its field path and optional span.
#derive(Eq, Debug)
pub(all) struct CueError {
  path : Array[String]
  kind : CueErrorKind
  message : String
  span : @syntax.Span?
}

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
#derive(Eq, Debug)
pub(all) struct AllowedSet {
  fields : Array[String]
  patterns : Array[Value]
  allow_all : Bool
}

///|
/// A pattern constraint `[key_constraint]: value_constraint` on a struct.
#derive(Eq, Debug)
pub(all) struct PatternConstraint {
  key_constraint : Value
  value_constraint : Value
  alias_name : String?
}

///|
/// A single field entry inside a `StructValue`.
#derive(Eq, Debug)
pub(all) struct StructField {
  name : String
  kind : @syntax.IdentKind
  constraint : @syntax.FieldConstraint
  value : Value
}

///|
/// Canonical CUE struct value with fields, pattern constraints, and closedness rules.
#derive(Eq, Debug)
pub(all) struct StructValue {
  fields : Array[StructField]
  patterns : Array[PatternConstraint]
  closed_rules : Array[AllowedSet]
  allow_ellipsis : Bool
  deferred_ids : Array[Int32]
}

///|
/// A CUE list value: fixed prefix elements plus optional open tail element constraint.
#derive(Eq, Debug)
pub(all) struct ListValue {
  elems : Array[Value]
  tail : Value?
}

///|
/// One branch of a CUE disjunction, optionally marked as default (`*`).
#derive(Eq, Debug)
pub(all) struct Disjunct {
  value : Value
  is_default : Bool
}

///|
/// Canonical CUE disjunction value with branch list and default-elimination tracking.
#derive(Eq, Debug)
pub(all) struct DisjunctionValue {
  items : Array[Disjunct]
  default_eliminated : Bool
}

///|
/// Constructs a `DisjunctionValue` with `default_eliminated` defaulting to `false`.
pub fn DisjunctionValue::new(
  items : Array[Disjunct],
  default_eliminated~ : Bool = false,
) -> DisjunctionValue {
  { items, default_eliminated, }
}

///|
/// A deferred validator constraint attached to a `Value` (such as `matchN` or stdlib validators).
#derive(Eq, Debug)
pub(all) enum ValidatorConstraint {
  MatchN(Value, Array[Value])
  Builtin(String, String, Array[Value])
}

///|
/// Outcome of evaluating a stdlib builtin validator constraint against a value.
#derive(Eq, Debug)
pub(all) enum BuiltinValidationResult {
  Pass
  Fail(Array[CueError])
  Pending
  Unknown
}

///|
/// Outcome of scanning a `Value` subtree for embedded `ResourceLimit` errors.
#derive(Eq, Debug)
pub(all) enum ResourceScanResult {
  Found(CueError)
  Clean
  Exhausted
}

///|
/// Core CUE value lattice representation.
#derive(Eq, Debug)
pub(all) enum Value {
  Top
  Bottom(Array[CueError])
  Null
  BoolKind
  Bool(Bool)
  NumKind(NumBounds)
  Int(BigInt)
  Float(Decimal)
  StringKind(StringBounds, RegexConstraints)
  String(String)
  BytesKind(BytesBounds)
  Bytes(Bytes)
  Struct(StructValue)
  List(ListValue)
  Disjunction(DisjunctionValue)
  Constrained(Value, Array[ValidatorConstraint])
}

///|
/// Constructs a `Value::Float` directly from a normalized arbitrary-precision `Decimal`.
pub fn Value::decimal(d : Decimal) -> Value {
  Float(d)
}

///|
/// Constructs a validated finite `Value::Float` from a `Double`, rejecting
/// `NaN`/`±Inf` and normalizing `-0.0` to `0.0`.
pub fn Value::float(d : Double) -> Value {
  match Decimal::from_double(d) {
    Ok(dec) => Float(dec)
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
fn error_kind_rank(kind : CueErrorKind) -> Int32 {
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
fn compare_string_array(a : Array[String], b : Array[String]) -> Int32 {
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
fn compare_position(a : @syntax.Position, b : @syntax.Position) -> Int32 {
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
fn compare_opt_span(a : @syntax.Span?, b : @syntax.Span?) -> Int32 {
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
fn compare_cue_error(a : CueError, b : CueError) -> Int32 {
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
fn scan_resource_limit_stack(
  stack : Array[(Value, Int32)],
  max_visits : Int32,
  max_depth : Int32,
) -> ResourceScanResult {
  if max_visits <= 0 || max_depth <= 0 {
    return if stack.is_empty() { Clean } else { Exhausted }
  }
  let mut visits = 0
  while !stack.is_empty() {
    let (cur, depth) = stack.pop().unwrap()
    if depth >= max_depth || visits >= max_visits {
      return Exhausted
    }
    visits += 1
    let next_depth = depth + 1
    match cur {
      Bottom(errs) =>
        match first_resource_limit_error(errs) {
          Some(err) => return Found(err)
          None => ()
        }
      Struct(s) => {
        for i = s.closed_rules.length() - 1; i >= 0; i = i - 1 {
          let pats = s.closed_rules[i].patterns
          for j = pats.length() - 1; j >= 0; j = j - 1 {
            stack.push((pats[j], next_depth))
          }
        }
        for i = s.patterns.length() - 1; i >= 0; i = i - 1 {
          let p = s.patterns[i]
          stack.push((p.value_constraint, next_depth))
          stack.push((p.key_constraint, next_depth))
        }
        for i = s.fields.length() - 1; i >= 0; i = i - 1 {
          stack.push((s.fields[i].value, next_depth))
        }
      }
      List(l) => {
        match l.tail {
          Some(t) => stack.push((t, next_depth))
          None => ()
        }
        for i = l.elems.length() - 1; i >= 0; i = i - 1 {
          stack.push((l.elems[i], next_depth))
        }
      }
      Disjunction(d) =>
        for i = d.items.length() - 1; i >= 0; i = i - 1 {
          stack.push((d.items[i].value, next_depth))
        }
      Constrained(inner, cs) => {
        for i = cs.length() - 1; i >= 0; i = i - 1 {
          match cs[i] {
            MatchN(count_c, pats) => {
              for j = pats.length() - 1; j >= 0; j = j - 1 {
                stack.push((pats[j], next_depth))
              }
              stack.push((count_c, next_depth))
            }
            Builtin(_, _, args) =>
              for j = args.length() - 1; j >= 0; j = j - 1 {
                stack.push((args[j], next_depth))
              }
          }
        }
        stack.push((inner, next_depth))
      }
      _ => ()
    }
  }
  Clean
}

///|
/// Iteratively scans `val` for any embedded `ResourceLimit` diagnostic using an
/// explicit stack, stopping cleanly with `Exhausted` if `max_visits` or
/// `max_depth` is reached.
pub fn scan_resource_limit(
  val : Value,
  max_visits : Int32,
  max_depth : Int32,
) -> ResourceScanResult {
  scan_resource_limit_stack([(val, 0)], max_visits, max_depth)
}

///|
priv enum CollectFrame {
  Visit(Value)
  PushSeg(String)
  PopSeg
}

///|
/// Iteratively collects all `Bottom` errors across structs, lists,
/// single-branch disjunctions, and constrained values with full dot-paths,
/// canonically sorted and deduplicated.
pub fn collect_errors(val : Value) -> Array[CueError] {
  let out : Array[CueError] = []
  let path : Array[String] = []
  let stack : Array[CollectFrame] = [Visit(val)]
  while !stack.is_empty() {
    match stack.pop().unwrap() {
      PushSeg(seg) => path.push(seg)
      PopSeg => {
        let _ = path.pop()
      }
      Visit(cur) =>
        match cur {
          Bottom(errs) =>
            for err in normalize_bottom_errors(errs) {
              if path.is_empty() {
                out.push(err)
              } else {
                let full_path = path.copy()
                for seg in err.path {
                  full_path.push(seg)
                }
                out.push({ ..err, path: full_path, })
              }
            }
          Struct(s) =>
            for i = s.fields.length() - 1; i >= 0; i = i - 1 {
              let f = s.fields[i]
              if f.constraint == Optional {
                continue
              }
              stack.push(PopSeg)
              stack.push(Visit(f.value))
              stack.push(PushSeg(f.name))
            }
          List(l) =>
            for i = l.elems.length() - 1; i >= 0; i = i - 1 {
              stack.push(PopSeg)
              stack.push(Visit(l.elems[i]))
              stack.push(PushSeg(i.to_string()))
            }
          Disjunction(d) =>
            if d.items.length() == 1 {
              stack.push(Visit(d.items[0].value))
            }
          Constrained(inner, _) => stack.push(Visit(inner))
          _ => ()
        }
    }
  }
  dedup_sorted_errors(out)
}

///|
fn ident_kind_rank(kind : @syntax.IdentKind) -> Int32 {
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
    Constrained(inner, cs) => {
      buf.write_string("F:(")
      write_value_key(inner, buf)
      buf.write_string(";v=[")
      for i, c in cs {
        if i > 0 {
          buf.write_char(',')
        }
        write_validator_constraint_key(c, buf)
      }
      buf.write_string("])")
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
    Constrained(inner, cs) => {
      buf.write_string("F:(")
      let mut err_opt : CueError? = match
        write_value_key_checked(inner, buf, budget) {
        Err(e) => Some(e)
        Ok(_) => None
      }
      if err_opt is None {
        buf.write_string(";v=[")
        for i, c in cs {
          if i > 0 {
            buf.write_char(',')
          }
          match write_validator_constraint_key_checked(c, buf, budget) {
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
          buf.write_string("])")
          Ok(())
        }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn write_validator_constraint_key(
  c : ValidatorConstraint,
  buf : StringBuilder,
) -> Unit {
  match c {
    MatchN(count_c, pats) => {
      buf.write_string("M(")
      write_value_key(count_c, buf)
      buf.write_string(";[")
      for i, pat in pats {
        if i > 0 {
          buf.write_char(',')
        }
        write_value_key(pat, buf)
      }
      buf.write_string("])")
    }
    Builtin(pkg, name, args) => {
      buf.write_string("B:")
      buf.write_string(format_cue_string_lit(pkg))
      buf.write_char(':')
      buf.write_string(format_cue_string_lit(name))
      buf.write_string(":[")
      for i, arg in args {
        if i > 0 {
          buf.write_char(',')
        }
        write_value_key(arg, buf)
      }
      buf.write_char(']')
    }
  }
}

///|
fn write_validator_constraint_key_checked(
  c : ValidatorConstraint,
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
  let res : Result[Unit, CueError] = match c {
    MatchN(count_c, pats) => {
      buf.write_string("M(")
      let mut err_opt : CueError? = match
        write_value_key_checked(count_c, buf, budget) {
        Err(e) => Some(e)
        Ok(_) => None
      }
      if err_opt is None {
        buf.write_string(";[")
        for i, pat in pats {
          if i > 0 {
            buf.write_char(',')
          }
          match write_value_key_checked(pat, buf, budget) {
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
          buf.write_string("])")
          Ok(())
        }
      }
    }
    Builtin(pkg, name, args) => {
      buf.write_string("B:")
      buf.write_string(format_cue_string_lit(pkg))
      buf.write_char(':')
      buf.write_string(format_cue_string_lit(name))
      buf.write_string(":[")
      let mut err_opt : CueError? = None
      for i, arg in args {
        if i > 0 {
          buf.write_char(',')
        }
        match write_value_key_checked(arg, buf, budget) {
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
          buf.write_char(']')
          Ok(())
        }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn validator_constraint_sort_key_checked(
  c : ValidatorConstraint,
  budget : EvalBudget,
) -> Result[String, CueError] {
  let buf = StringBuilder()
  match write_validator_constraint_key_checked(c, buf, budget) {
    Err(e) => Err(e)
    Ok(_) => Ok(buf.to_string())
  }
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
  deferred_ids~ : Array[Int32] = [],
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
  let norm_deferred : Array[Int32] = []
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
    Constrained(inner, cs) => {
      let closed_inner = close_value(inner, budget)
      match closed_inner {
        Bottom(errs) if has_resource_limit_error(errs) => {
          budget.leave_depth()
          return Bottom(errs)
        }
        _ => make_constrained(closed_inner, cs, budget)
      }
    }
    _ => val
  }
  budget.leave_depth()
  res
}

///|
/// Scans an array of `ValidatorConstraint` for any embedded `ResourceLimit`
/// diagnostic using a single shared iterative stack and `max_visits` budget.
pub fn scan_constraints_resource_limit(
  constraints : Array[ValidatorConstraint],
  max_visits : Int32,
  max_depth : Int32,
) -> ResourceScanResult {
  let stack : Array[(Value, Int32)] = []
  for i = constraints.length() - 1; i >= 0; i = i - 1 {
    match constraints[i] {
      MatchN(count_c, pats) => {
        for j = pats.length() - 1; j >= 0; j = j - 1 {
          stack.push((pats[j], 0))
        }
        stack.push((count_c, 0))
      }
      Builtin(_, _, args) =>
        for j = args.length() - 1; j >= 0; j = j - 1 {
          stack.push((args[j], 0))
        }
    }
  }
  scan_resource_limit_stack(stack, max_visits, max_depth)
}

///|
/// Attaches validator `constraints` (such as `matchN`) onto `base` in canonical form.
///
/// Flattens nested `Constrained` wrappers, distributes across `Disjunction`
/// branches (preserving `is_default` and `default_eliminated`), narrows `matchN`
/// counts to the `int` domain, and canonically sorts & deduplicates constraints.
/// Does NOT evaluate or strip constraints early, preserving `&` associativity.
pub fn make_constrained(
  base : Value,
  constraints : Array[ValidatorConstraint],
  budget : EvalBudget,
) -> Value {
  if constraints.is_empty() {
    return base
  }
  match budget.consume_step() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res : Value = match base {
    Bottom(errs) => Bottom(normalize_bottom_errors(errs))
    Constrained(inner, existing) => {
      let combined : Array[ValidatorConstraint] = []
      for c in existing {
        combined.push(c)
      }
      for c in constraints {
        combined.push(c)
      }
      make_constrained(inner, combined, budget)
    }
    Disjunction(d) => {
      let new_items : Array[Disjunct] = []
      let mut limit_opt : CueError? = None
      for item in d.items {
        let cv = make_constrained(item.value, constraints, budget)
        match cv {
          Bottom(errs) =>
            match first_resource_limit_error(errs) {
              Some(rl) => {
                limit_opt = Some(rl)
                break
              }
              None => ()
            }
          _ => ()
        }
        new_items.push({ value: cv, is_default: item.is_default, })
      }
      match limit_opt {
        Some(rl) => Bottom([rl])
        None =>
          make_disjunction_with_flag(
            new_items,
            d.default_eliminated || has_any_default(d.items),
            budget,
          )
      }
    }
    _ => {
      let int_domain : Value = NumKind(NumBounds::of_kind(Int))
      let keyed : Array[(String, ValidatorConstraint)] = []
      let seen : Map[String, Unit] = Map([])
      let mut limit_opt : CueError? = None
      for c in constraints {
        let norm_c = match c {
          MatchN(count_c, pats) => {
            let narrowed = unify(count_c, int_domain, budget)
            match narrowed {
              Bottom(errs) =>
                match first_resource_limit_error(errs) {
                  Some(rl) => {
                    limit_opt = Some(rl)
                    break
                  }
                  None => ()
                }
              _ => ()
            }
            ValidatorConstraint::MatchN(narrowed, pats)
          }
          Builtin(pkg, name, args) => {
            let scan_depth = resource_scan_depth(budget)
            for arg in args {
              match
                check_resource_scan(
                  scan_resource_limit(arg, RESOURCE_SCAN_MAX_VISITS, scan_depth),
                  "resource limit scan exhausted while inspecting validator argument",
                ) {
                Some(rl) => {
                  limit_opt = Some(rl)
                  break
                }
                None => ()
              }
            }
            if limit_opt is Some(_) {
              break
            }
            ValidatorConstraint::Builtin(pkg, name, args)
          }
        }
        match validator_constraint_sort_key_checked(norm_c, budget) {
          Err(rl) => {
            limit_opt = Some(rl)
            break
          }
          Ok(key) =>
            if !seen.contains(key) {
              seen.set(key, ())
              keyed.push((key, norm_c))
            }
        }
      }
      match limit_opt {
        Some(rl) => Bottom([rl])
        None => {
          keyed.sort_by(fn(a, b) { a.0.compare(b.0) })
          let sorted_cs : Array[ValidatorConstraint] = []
          for pair in keyed {
            sorted_cs.push(pair.1)
          }
          Constrained(base, sorted_cs)
        }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn is_deeply_concrete_impl(
  val : Value,
  allow_constrained : Bool,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Bool, CueError] = match val {
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => Ok(true)
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(false)
      }
    Constrained(inner, _) =>
      if allow_constrained {
        is_deeply_concrete_impl(inner, true, budget)
      } else {
        Ok(false)
      }
    Top
    | BoolKind
    | NumKind(_)
    | StringKind(_, _)
    | BytesKind(_)
    | Disjunction(_) => Ok(false)
    Struct(s) => {
      let mut out : Result[Bool, CueError] = Ok(true)
      for f in s.fields {
        if f.kind != Regular {
          continue
        }
        match f.constraint {
          Optional => continue
          Required => {
            out = Ok(false)
            break
          }
          Normal =>
            match is_deeply_concrete_impl(f.value, allow_constrained, budget) {
              Err(e) => {
                out = Err(e)
                break
              }
              Ok(false) => {
                out = Ok(false)
                break
              }
              Ok(true) => ()
            }
        }
      }
      out
    }
    List(l) => {
      let mut out : Result[Bool, CueError] = Ok(true)
      for elem in l.elems {
        match is_deeply_concrete_impl(elem, allow_constrained, budget) {
          Err(e) => {
            out = Err(e)
            break
          }
          Ok(false) => {
            out = Ok(false)
            break
          }
          Ok(true) => ()
        }
      }
      out
    }
  }
  budget.leave_depth()
  res
}

///|
/// Returns `Ok(true)` iff `val` is deeply concrete: finite concrete scalars,
/// structs with all `Regular && Normal` fields deeply concrete and zero
/// `Required` fields, and lists with all prefix elements deeply concrete.
/// Returns `Ok(false)` for `Top`, kinds, `Disjunction`, `Constrained`, and
/// non-limit `Bottom`; propagates `ResourceLimit` as `Err`.
pub fn is_deeply_concrete(
  val : Value,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  is_deeply_concrete_impl(val, false, budget)
}

///|
fn is_resolved_deeply_concrete(
  val : Value,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  is_deeply_concrete_impl(val, true, budget)
}

///|
fn find_regular_normal_field(
  fields : Array[StructField],
  name : String,
) -> StructField? {
  for f in fields {
    if f.kind == Regular && f.constraint == Normal && f.name == name {
      return Some(f)
    }
  }
  None
}

///|
fn check_match_result(
  candidate : Value,
  unified : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let cand = match candidate {
    Constrained(inner, _) => inner
    _ => candidate
  }
  let res : Result[Bool, CueError] = match unified {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(false)
      }
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => Ok(true)
    Top | BoolKind | NumKind(_) | StringKind(_, _) | BytesKind(_) => Ok(false)
    Disjunction(d) =>
      if d.items.length() == 1 {
        check_match_result(cand, d.items[0].value, budget, validator?)
      } else {
        Ok(false)
      }
    Constrained(inner, cs) =>
      match check_match_result(cand, inner, budget, validator?) {
        Err(e) => Err(e)
        Ok(false) => Ok(false)
        Ok(true) =>
          match validate_matchn_value(inner, cs, budget, validator?) {
            Ok(_) => Ok(true)
            Err(errs) =>
              match first_resource_limit_error(errs) {
                Some(rl) => Err(rl)
                None => Ok(false)
              }
          }
      }
    Struct(us) =>
      match cand {
        Struct(cs) => {
          let mut out : Result[Bool, CueError] = Ok(true)
          for uf in us.fields {
            if uf.kind != Regular {
              continue
            }
            match uf.constraint {
              Optional => continue
              Required => {
                out = Ok(false)
                break
              }
              Normal =>
                match find_regular_normal_field(cs.fields, uf.name) {
                  None => {
                    out = Ok(false)
                    break
                  }
                  Some(cf) =>
                    match
                      check_match_result(cf.value, uf.value, budget, validator?) {
                      Err(e) => {
                        out = Err(e)
                        break
                      }
                      Ok(false) => {
                        out = Ok(false)
                        break
                      }
                      Ok(true) => ()
                    }
                }
            }
          }
          out
        }
        _ => Ok(false)
      }
    List(ul) =>
      match cand {
        List(cl) =>
          if ul.elems.length() != cl.elems.length() {
            Ok(false)
          } else {
            let mut out : Result[Bool, CueError] = Ok(true)
            for i in 0..<ul.elems.length() {
              match
                check_match_result(cl.elems[i], ul.elems[i], budget, validator?) {
                Err(e) => {
                  out = Err(e)
                  break
                }
                Ok(false) => {
                  out = Ok(false)
                  break
                }
                Ok(true) => ()
              }
            }
            out
          }
        _ => Ok(false)
      }
  }
  budget.leave_depth()
  res
}

///|
fn pattern_matches_concrete(
  candidate : Value,
  pat : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  let u = unify(candidate, pat, budget, validator?)
  match u {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => return Err(rl)
        None => return Ok(false)
      }
    _ => ()
  }
  let u_res = resolve_default(u, budget, validator?)
  match u_res {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => return Err(rl)
        None => return Ok(false)
      }
    _ => ()
  }
  check_match_result(candidate, u_res, budget, validator?)
}

///|
fn format_count_constraint(v : Value) -> String {
  match v {
    Int(n) => n.to_string()
    NumKind(nb) => nb.format()
    Disjunction(d) => {
      let buf = StringBuilder()
      for i, item in d.items {
        if i > 0 {
          buf.write_string(" | ")
        }
        buf.write_string(format_count_constraint(item.value))
      }
      buf.to_string()
    }
    _ => value_kind_name(v)
  }
}

///|
/// Validates a concrete `candidate` against all attached validator `constraints`
/// (`matchN` and stdlib `Builtin` validators).
pub fn validate_matchn_value(
  candidate : Value,
  constraints : Array[ValidatorConstraint],
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Value, Array[CueError]] {
  let int_domain : Value = NumKind(NumBounds::of_kind(Int))
  let raw_errs : Array[CueError] = []
  for c in constraints {
    match c {
      MatchN(count_constraint, patterns) => {
        let eff_count = unify(count_constraint, int_domain, budget, validator?)
        match eff_count {
          Bottom(errs) => {
            match first_resource_limit_error(errs) {
              Some(rl) => return Err([rl])
              None => ()
            }
            for e in normalize_bottom_errors(errs) {
              raw_errs.push(e)
            }
            continue
          }
          _ => ()
        }
        let mut matched = 0
        for pat in patterns {
          match pattern_matches_concrete(candidate, pat, budget, validator?) {
            Err(rl) => return Err([rl])
            Ok(true) => matched += 1
            Ok(false) => ()
          }
        }
        let count_check = resolve_default(
          unify(Int(BigInt::from_int(matched)), eff_count, budget, validator?),
          budget,
          validator?,
        )
        match count_check {
          Bottom(errs) => {
            match first_resource_limit_error(errs) {
              Some(rl) => return Err([rl])
              None => ()
            }
            let expected = format_count_constraint(eff_count)
            raw_errs.push(
              CueError::new(
                ValueConflict,
                "matchN: matched \{matched} pattern(s), expected \{expected}",
              ),
            )
          }
          _ => ()
        }
      }
      Builtin(pkg, name, args) =>
        match validator {
          Some(vf) =>
            match vf(pkg, name, args, candidate, budget) {
              Pass => ()
              Fail(errs) => {
                match first_resource_limit_error(errs) {
                  Some(rl) => return Err([rl])
                  None => ()
                }
                for e in normalize_bottom_errors(errs) {
                  raw_errs.push(e)
                }
              }
              Pending =>
                raw_errs.push(
                  CueError::new(
                    Incomplete,
                    "incomplete value for validator `\{pkg}.\{name}`",
                  ),
                )
              Unknown =>
                raw_errs.push(
                  CueError::new(InvalidOp, "unknown validator `\{pkg}.\{name}`"),
                )
            }
          None =>
            raw_errs.push(
              CueError::new(
                InvalidOp,
                "stdlib validator `\{pkg}.\{name}` requires a validator resolver",
              ),
            )
        }
    }
  }
  if raw_errs.is_empty() {
    Ok(candidate)
  } else {
    Err(dedup_sorted_errors(raw_errs))
  }
}

///|
/// Alias for `validate_matchn_value` validating all attached `ValidatorConstraint`s.
pub fn validate_constraints_value(
  candidate : Value,
  constraints : Array[ValidatorConstraint],
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Value, Array[CueError]] {
  validate_matchn_value(candidate, constraints, budget, validator?)
}

///|
/// Validates determined builtin constraints across `val` without resolving
/// defaults or requiring full concreteness.
///
/// Leaves incomplete/open schemas and multi-branch disjunctions intact while
/// turning determined `Fail`/`Unknown` builtin constraints into `Bottom` at
/// their exact field/element location so `collect_errors` reports full paths.
pub fn validate_determined_constraints(
  val : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Value {
  match budget.consume_step() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res : Value = match val {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Bottom([rl])
        None => val
      }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.fields {
        if (f.kind == Regular || f.kind == Hidden) && f.constraint == Normal {
          let fv = validate_determined_constraints(f.value, budget, validator?)
          match fv {
            Bottom(errs) =>
              match first_resource_limit_error(errs) {
                Some(rl) => {
                  budget.leave_depth()
                  return Bottom([rl])
                }
                None => ()
              }
            _ => ()
          }
          new_fields.push({ ..f, value: fv, })
        } else {
          new_fields.push(f)
        }
      }
      let out_s : StructValue = { ..s, fields: new_fields, }
      if !out_s.closed_rules.is_empty() && !out_s.allow_ellipsis {
        match check_struct_closedness(out_s, budget, validator?) {
          Bottom(cerrs) => {
            match first_resource_limit_error(cerrs) {
              Some(rl) => {
                budget.leave_depth()
                return Bottom([rl])
              }
              None => ()
            }
            let combined_errs = merge_errors(
              collect_errors(Struct(out_s)),
              cerrs,
            )
            Bottom(dedup_sorted_errors(combined_errs))
          }
          _ => Struct(out_s)
        }
      } else {
        Struct(out_s)
      }
    }
    List(l) => {
      let new_elems : Array[Value] = []
      for elem in l.elems {
        let ev = validate_determined_constraints(elem, budget, validator?)
        match ev {
          Bottom(errs) =>
            match first_resource_limit_error(errs) {
              Some(rl) => {
                budget.leave_depth()
                return Bottom([rl])
              }
              None => ()
            }
          _ => ()
        }
        new_elems.push(ev)
      }
      List({ elems: new_elems, tail: l.tail, })
    }
    Disjunction(d) =>
      if d.items.length() == 1 {
        let only = d.items[0]
        let v = validate_determined_constraints(only.value, budget, validator?)
        match v {
          Bottom(errs) =>
            match first_resource_limit_error(errs) {
              Some(rl) => Bottom([rl])
              None => Disjunction({ ..d, items: [{ ..only, value: v, }], })
            }
          _ => Disjunction({ ..d, items: [{ ..only, value: v, }], })
        }
      } else {
        val
      }
    Constrained(inner, cs) => {
      let scan_depth = resource_scan_depth(budget)
      match
        check_resource_scan(
          scan_constraints_resource_limit(
            cs,
            RESOURCE_SCAN_MAX_VISITS,
            scan_depth,
          ),
          "resource limit scan exhausted while inspecting validator constraints",
        ) {
        Some(rl) => {
          budget.leave_depth()
          return Bottom([rl])
        }
        None => ()
      }
      let inner_v = validate_determined_constraints(inner, budget, validator?)
      match inner_v {
        Bottom(errs) => Bottom(normalize_bottom_errors(errs))
        _ => {
          let raw_errs : Array[CueError] = []
          match validator {
            Some(vf) =>
              for c in cs {
                match c {
                  Builtin(pkg, name, args) =>
                    match vf(pkg, name, args, inner_v, budget) {
                      Pass | Pending => ()
                      Fail(errs) => {
                        match first_resource_limit_error(errs) {
                          Some(rl) => {
                            budget.leave_depth()
                            return Bottom([rl])
                          }
                          None => ()
                        }
                        for e in normalize_bottom_errors(errs) {
                          raw_errs.push(e)
                        }
                      }
                      Unknown =>
                        raw_errs.push(
                          CueError::new(
                            InvalidOp,
                            "unknown validator `\{pkg}.\{name}`",
                          ),
                        )
                    }
                  MatchN(_, _) => ()
                }
              }
            None => ()
          }
          if raw_errs.is_empty() {
            Constrained(inner_v, cs)
          } else {
            let inner_errs = collect_errors(inner_v)
            for e in inner_errs {
              raw_errs.push(e)
            }
            Bottom(dedup_sorted_errors(raw_errs))
          }
        }
      }
    }
    _ => val
  }
  budget.leave_depth()
  res
}
