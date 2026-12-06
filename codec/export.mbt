///|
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
fn utf8_string_byte_len(s : String) -> Int32 {
  let mut n = 0
  for ch in s {
    n += utf8_char_byte_len(ch)
  }
  n
}

///|
fn error_kind_rank(kind : @eval.CueErrorKind) -> Int32 {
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
fn hash_mix(h : Int32, v : Int32) -> Int32 {
  (h ^ v) * 16777619
}

///|
const RESOURCE_SCAN_MAX_VISITS : Int32 = 10_000

///|
const RESOURCE_SCAN_MIN_DEPTH : Int32 = 128

///|
fn hash_string_fnv1a(h0 : Int32, s : String) -> Int32 {
  let len = s.length()
  let mut h = hash_mix(h0, len)
  for i in 0..<len {
    h = hash_mix(h, s.code_unit_at(i).to_int())
  }
  h
}

///|
fn cue_error_hash(err : @eval.CueError) -> Int32 {
  let mut h = hash_mix(-2128831035, error_kind_rank(err.kind))
  h = hash_mix(h, err.path.length())
  for seg in err.path {
    h = hash_string_fnv1a(h, seg)
  }
  h = hash_string_fnv1a(h, err.message)
  match err.span {
    None => hash_mix(h, 0)
    Some(sp) => {
      h = hash_mix(h, 1)
      h = hash_mix(h, sp.start.offset)
      h = hash_mix(h, sp.start.line)
      h = hash_mix(h, sp.start.column)
      h = hash_mix(h, sp.end.offset)
      h = hash_mix(h, sp.end.line)
      hash_mix(h, sp.end.column)
    }
  }
}

///|
fn dedup_errors(errs : Array[@eval.CueError]) -> Array[@eval.CueError] {
  let out : Array[@eval.CueError] = []
  let buckets : Map[Int32, Array[@eval.CueError]] = Map(
    [],
    capacity=errs.length(),
  )
  for err in errs {
    let h = cue_error_hash(err)
    match buckets.get(h) {
      Some(bucket) =>
        if !bucket.contains(err) {
          bucket.push(err)
          out.push(err)
        }
      None => {
        buckets[h] = [err]
        out.push(err)
      }
    }
  }
  out
}

///|
fn has_resource_limit_error(errs : Array[@eval.CueError]) -> Bool {
  for err in errs {
    if err.kind == ResourceLimit {
      return true
    }
  }
  false
}

///|
fn resource_scan_depth(budget : @eval.EvalBudget) -> Int32 {
  let d = budget.limits().max_depth
  if d > RESOURCE_SCAN_MIN_DEPTH {
    d
  } else {
    RESOURCE_SCAN_MIN_DEPTH
  }
}

///|
fn scan_for_resource_limit(
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Array[@eval.CueError]? {
  match
    @eval.scan_resource_limit(
      val,
      RESOURCE_SCAN_MAX_VISITS,
      resource_scan_depth(budget),
    ) {
    Clean => None
    Found(err) => Some([err])
    Exhausted =>
      Some([
        @eval.CueError::new(
          ResourceLimit,
          "resource limit scan exhausted while inspecting omitted value",
        ),
      ])
  }
}

///|
fn scan_constraints_for_resource_limit(
  cs : Array[@eval.ValidatorConstraint],
  budget : @eval.EvalBudget,
) -> Array[@eval.CueError]? {
  match
    @eval.scan_constraints_resource_limit(
      cs,
      RESOURCE_SCAN_MAX_VISITS,
      resource_scan_depth(budget),
    ) {
    Clean => None
    Found(err) => Some([err])
    Exhausted =>
      Some([
        @eval.CueError::new(
          ResourceLimit,
          "resource limit scan exhausted while inspecting validator constraints",
        ),
      ])
  }
}

///|
fn hex_lower(n : Int32) -> Char {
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
fn format_string_kind(
  sb : @eval.StringBounds,
  rc : @eval.RegexConstraints,
) -> String {
  let r = rc.format()
  if r.is_empty() {
    return sb.format()
  }
  let s = sb.format()
  if s == "string" {
    r
  } else {
    "\{s} & \{r}"
  }
}

///|
fn strip_validated_constraints_exact(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  match budget.consume_step() {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let res : Result[@eval.Value, Array[@eval.CueError]] = match val {
    Constrained(inner, cs) =>
      match strip_validated_constraints_exact(inner, budget, validator?) {
        Err(errs) => Err(errs)
        Ok(inner2) =>
          match @eval.is_deeply_concrete(inner2, budget) {
            Err(rl) => Err([rl])
            Ok(false) => Ok(@eval.Value::Constrained(inner2, cs))
            Ok(true) =>
              match
                @eval.validate_matchn_value(inner2, cs, budget, validator?) {
                Ok(_) => Ok(inner2)
                Err(errs) =>
                  if has_resource_limit_error(errs) {
                    Err(errs)
                  } else {
                    Ok(@eval.Value::Constrained(inner2, cs))
                  }
              }
          }
      }
    Struct(s) => {
      let new_fields : Array[@eval.StructField] = []
      let mut err_opt : Array[@eval.CueError]? = None
      for f in s.fields {
        match f.kind {
          Def | HiddenDef => new_fields.push(f)
          Regular | Hidden =>
            match f.constraint {
              Optional | Required => new_fields.push(f)
              Normal =>
                match
                  strip_validated_constraints_exact(f.value, budget, validator?) {
                  Err(errs) => {
                    err_opt = Some(errs)
                    break
                  }
                  Ok(sv) => new_fields.push({ ..f, value: sv, })
                }
            }
        }
      }
      match err_opt {
        Some(errs) => Err(errs)
        None => Ok(Struct({ ..s, fields: new_fields, }))
      }
    }
    List(l) => {
      let new_elems : Array[@eval.Value] = []
      let mut err_opt : Array[@eval.CueError]? = None
      for elem in l.elems {
        match strip_validated_constraints_exact(elem, budget, validator?) {
          Err(errs) => {
            err_opt = Some(errs)
            break
          }
          Ok(se) => new_elems.push(se)
        }
      }
      match err_opt {
        Some(errs) => Err(errs)
        None => Ok(List({ elems: new_elems, tail: l.tail, }))
      }
    }
    _ => Ok(val)
  }
  budget.leave_depth()
  res
}

///|
fn check_concrete_rec(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> (@eval.Value, Array[@eval.CueError]) {
  match budget.consume_step() {
    Err(e) => {
      let err = @eval.CueError::new(ResourceLimit, e.message())
      return (@eval.Bottom([err]), [err])
    }
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => {
      let err = @eval.CueError::new(ResourceLimit, e.message())
      return (@eval.Bottom([err]), [err])
    }
    Ok(_) => ()
  }
  let result : (@eval.Value, Array[@eval.CueError]) = match val {
    Bottom(errs) => (val, errs.copy())
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => (val, [])
    Top => {
      let err = @eval.CueError::new(Incomplete, "incomplete value: _ (top)")
      (val, [err])
    }
    BoolKind => {
      let err = @eval.CueError::new(Incomplete, "incomplete value: bool")
      (val, [err])
    }
    NumKind(nb) => {
      let err = @eval.CueError::new(
        Incomplete,
        "incomplete value: \{nb.format()}",
      )
      (val, [err])
    }
    StringKind(sb, rc) => {
      let err = @eval.CueError::new(
        Incomplete,
        "incomplete value: \{format_string_kind(sb, rc)}",
      )
      (val, [err])
    }
    BytesKind(bb) => {
      let err = @eval.CueError::new(
        Incomplete,
        "incomplete value: \{bb.format()}",
      )
      (val, [err])
    }
    Disjunction(d) => {
      for item in d.items {
        match scan_for_resource_limit(item.value, budget) {
          Some(rl_errs) => {
            budget.leave_depth()
            return (@eval.Bottom(rl_errs), rl_errs)
          }
          None => ()
        }
      }
      if d.items.length() == 1 {
        check_concrete_rec(d.items[0].value, budget, validator?)
      } else {
        let mut first_opt : @eval.Value? = None
        let mut all_equal = true
        for item in d.items {
          match
            strip_validated_constraints_exact(item.value, budget, validator?) {
            Err(errs) => {
              budget.leave_depth()
              return (@eval.Bottom(errs), errs)
            }
            Ok(Bottom(_)) => {
              all_equal = false
              break
            }
            Ok(sv) =>
              match first_opt {
                None => first_opt = Some(sv)
                Some(first) =>
                  if sv != first {
                    all_equal = false
                    break
                  }
              }
          }
        }
        match (all_equal, first_opt) {
          (true, Some(first)) => check_concrete_rec(first, budget, validator?)
          _ => {
            let err = @eval.CueError::new(
              Incomplete,
              "incomplete value: unresolved disjunction \{format_value(val)}",
            )
            (val, [err])
          }
        }
      }
    }
    Constrained(inner, cs) => {
      match scan_constraints_for_resource_limit(cs, budget) {
        Some(rl_errs) => {
          budget.leave_depth()
          return (@eval.Bottom(rl_errs), rl_errs)
        }
        None => ()
      }
      match inner {
        Top => {
          let err = @eval.CueError::new(
            Incomplete,
            "incomplete value: \{format_value(val)}",
          )
          (val, [err])
        }
        _ => {
          let (cv, sub_errs) = check_concrete_rec(inner, budget, validator?)
          if has_resource_limit_error(sub_errs) {
            budget.leave_depth()
            return (@eval.Bottom(sub_errs), sub_errs)
          }
          if !sub_errs.is_empty() {
            (val, sub_errs)
          } else {
            match @eval.validate_matchn_value(cv, cs, budget, validator?) {
              Ok(validated) => (validated, [])
              Err(val_errs) => (@eval.Bottom(val_errs), val_errs)
            }
          }
        }
      }
    }
    Struct(s) => {
      let sorted = s.fields.copy()
      sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.name, b.name) })
      let concrete_fields : Array[@eval.StructField] = []
      let errs : Array[@eval.CueError] = []
      for f in sorted {
        match f.kind {
          Def | Hidden | HiddenDef =>
            match scan_for_resource_limit(f.value, budget) {
              Some(rl_errs) => {
                budget.leave_depth()
                return (@eval.Bottom(rl_errs), rl_errs)
              }
              None => continue
            }
          Regular =>
            match f.constraint {
              Optional =>
                match scan_for_resource_limit(f.value, budget) {
                  Some(rl_errs) => {
                    budget.leave_depth()
                    return (@eval.Bottom(rl_errs), rl_errs)
                  }
                  None => continue
                }
              Required => {
                match scan_for_resource_limit(f.value, budget) {
                  Some(rl_errs) => {
                    budget.leave_depth()
                    return (@eval.Bottom(rl_errs), rl_errs)
                  }
                  None => ()
                }
                errs.push({
                  path: [f.name],
                  kind: MissingRequired,
                  message: "missing required field \"\{f.name}\"",
                  span: None,
                })
              }
              Normal => {
                let (cv, sub_errs) = check_concrete_rec(
                  f.value,
                  budget,
                  validator?,
                )
                if has_resource_limit_error(sub_errs) {
                  budget.leave_depth()
                  return (@eval.Bottom(sub_errs), sub_errs)
                }
                for e in sub_errs {
                  errs.push(e.with_prefix(f.name))
                }
                concrete_fields.push({ ..f, value: cv, })
              }
            }
        }
      }
      for p in s.patterns {
        match scan_for_resource_limit(p.key_constraint, budget) {
          Some(rl_errs) => {
            budget.leave_depth()
            return (@eval.Bottom(rl_errs), rl_errs)
          }
          None => ()
        }
        match scan_for_resource_limit(p.value_constraint, budget) {
          Some(rl_errs) => {
            budget.leave_depth()
            return (@eval.Bottom(rl_errs), rl_errs)
          }
          None => ()
        }
      }
      for r in s.closed_rules {
        for pat in r.patterns {
          match scan_for_resource_limit(pat, budget) {
            Some(rl_errs) => {
              budget.leave_depth()
              return (@eval.Bottom(rl_errs), rl_errs)
            }
            None => ()
          }
        }
      }
      let out = @eval.Value::Struct(
        @eval.StructValue::normalized(concrete_fields, [], [], false),
      )
      (out, errs)
    }
    List(l) => {
      let concrete_elems : Array[@eval.Value] = []
      let errs : Array[@eval.CueError] = []
      for i, elem in l.elems {
        let (ce, sub_errs) = check_concrete_rec(elem, budget, validator?)
        if has_resource_limit_error(sub_errs) {
          budget.leave_depth()
          return (@eval.Bottom(sub_errs), sub_errs)
        }
        let seg = i.to_string()
        for e in sub_errs {
          errs.push(e.with_prefix(seg))
        }
        concrete_elems.push(ce)
      }
      match l.tail {
        Some(tail) =>
          match scan_for_resource_limit(tail, budget) {
            Some(rl_errs) => {
              budget.leave_depth()
              return (@eval.Bottom(rl_errs), rl_errs)
            }
            None => ()
          }
        None => ()
      }
      (List({ elems: concrete_elems, tail: None, }), errs)
    }
  }
  budget.leave_depth()
  result
}

///|
/// Validates that a CUE value held by `session` is completely concrete after
/// resolving defaults and evaluating deferred constraints within `session`'s
/// `Evaluator` context.
pub fn check_concrete_session(
  session : @eval.SchemaSession,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let prepared = session.resolve_for_concrete()
  let (concrete, errs) = check_concrete_rec(prepared, session.budget())
  if errs.is_empty() {
    Ok(concrete)
  } else {
    Err(dedup_errors(errs))
  }
}

///|
/// Validates that a CUE value is completely concrete after resolving defaults,
/// sharing the caller's `EvalBudget` and optional builtin validator resolver.
pub fn check_concrete_with_budget(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let resolved = @eval.resolve_default(val, budget, validator?)
  let (concrete, errs) = check_concrete_rec(resolved, budget, validator?)
  if errs.is_empty() {
    Ok(concrete)
  } else {
    Err(dedup_errors(errs))
  }
}

///|
/// Validates that a CUE value is completely concrete after resolving defaults.
///
/// Collects all errors across the entire value tree (non-concrete types,
/// unresolved disjunctions, unsatisfied required `!` fields, and `Bottom`
/// errors) with full dot-paths. Optional `?`, definition `#`, and hidden `_`
/// fields are omitted from the concretized output, and open list tails are
/// dropped once all prefix elements are concrete.
pub fn check_concrete(
  val : @eval.Value,
  limits? : @eval.EvalLimits,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let eff_limits = match limits {
    Some(l) => l
    None => @eval.EvalLimits::default()
  }
  let budget = @eval.EvalBudget::new(eff_limits)
  check_concrete_with_budget(val, budget, validator?)
}

///|
priv suberror ExportFail {
  ExportFail(@eval.CueError)
}

///|
priv struct JsonWriter {
  buf : StringBuilder
  mut byte_len : Int64
  budget : @eval.EvalBudget
  indent : Int32
}

///|
fn JsonWriter::new(budget : @eval.EvalBudget, indent : Int32) -> JsonWriter {
  { buf: StringBuilder(), byte_len: 0L, budget, indent, }
}

///|
fn JsonWriter::check_additional_bytes(
  self : JsonWriter,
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
fn JsonWriter::reserve_bytes(
  self : JsonWriter,
  add : Int64,
) -> Unit raise ExportFail {
  if add <= 0L {
    return
  }
  self.check_additional_bytes(add)
  self.byte_len += add
}

///|
fn JsonWriter::write_ascii(
  self : JsonWriter,
  s : String,
) -> Unit raise ExportFail {
  self.reserve_bytes(s.length().to_int64())
  self.buf.write_string(s)
}

///|
fn JsonWriter::write_char(
  self : JsonWriter,
  ch : Char,
) -> Unit raise ExportFail {
  self.reserve_bytes(utf8_char_byte_len(ch).to_int64())
  self.buf.write_char(ch)
}

///|
fn JsonWriter::write_spaces(
  self : JsonWriter,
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
fn pow10_bigint(exp : Int32) -> BigInt {
  let mut result = 1N
  let mut base = 10N
  let mut e = exp
  while e > 0 {
    if (e & 1) != 0 {
      result = result * base
    }
    e = e >> 1
    if e > 0 {
      base = base * base
    }
  }
  result
}

///|
fn mul_log10_2_floor_lower(b : Int32) -> Int64 {
  if b <= 0 {
    return 0L
  }
  let bi = b.to_int64()
  (bi * 301029L + bi * 995663981L / 1000000000L) / 1000000L
}

///|
fn mul_log10_2_floor_upper(b : Int32) -> Int64 {
  if b <= 0 {
    return 0L
  }
  let bi = b.to_int64()
  (bi * 301029L + bi * 995663982L / 1000000000L) / 1000000L
}

///|
fn check_bigint_fits_remaining(n : BigInt, remaining : Int64) -> Int64? {
  if n.is_zero() {
    return if remaining < 1L { Some(1L) } else { None }
  }
  let sign_bytes : Int64 = if n < 0N { 1L } else { 0L }
  let abs_n = if n < 0N { -n } else { n }
  let bits = abs_n.bit_length()
  let min_digits = mul_log10_2_floor_lower(bits - 1) + 1L
  let max_digits = mul_log10_2_floor_upper(bits) + 1L
  let min_bytes = min_digits + sign_bytes
  if min_bytes > remaining {
    return Some(min_bytes)
  }
  let max_bytes_needed = max_digits + sign_bytes
  if max_bytes_needed > remaining {
    let digit_budget = remaining - sign_bytes
    if digit_budget <= 0L {
      return Some(remaining + 1L)
    }
    let threshold = pow10_bigint(digit_budget.to_int())
    if abs_n >= threshold {
      return Some(remaining + 1L)
    }
  }
  None
}

///|
fn JsonWriter::check_bigint_fits(
  self : JsonWriter,
  n : BigInt,
) -> Unit raise ExportFail {
  let max_bytes = self.budget.limits().max_output_bytes.to_int64()
  if max_bytes < 0L || self.byte_len >= max_bytes {
    self.check_additional_bytes(1L)
  }
  let remaining = max_bytes - self.byte_len
  match check_bigint_fits_remaining(n, remaining) {
    Some(needed) => self.check_additional_bytes(needed)
    None => ()
  }
}

///|
fn JsonWriter::write_json_string(
  self : JsonWriter,
  text : String,
) -> Unit raise ExportFail {
  self.write_char('"')
  for ch in text {
    match ch {
      '"' => self.write_ascii("\\\"")
      '\\' => self.write_ascii("\\\\")
      '\u{08}' => self.write_ascii("\\b")
      '\u{0c}' => self.write_ascii("\\f")
      '\n' => self.write_ascii("\\n")
      '\r' => self.write_ascii("\\r")
      '\t' => self.write_ascii("\\t")
      _ => {
        let code = ch.to_int()
        if code < 0x20 {
          self.write_ascii("\\u00")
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
fn base64_char(idx : Int32) -> Char {
  let i = idx & 0x3F
  if i < 26 {
    (65 + i).to_char().unwrap()
  } else if i < 52 {
    (97 + (i - 26)).to_char().unwrap()
  } else if i < 62 {
    (48 + (i - 52)).to_char().unwrap()
  } else if i == 62 {
    '+'
  } else {
    '/'
  }
}

///|
fn write_base64_into(buf : StringBuilder, data : Bytes) -> Unit {
  let len = data.length()
  if len == 0 {
    return
  }
  let mut i = 0
  while i + 3 <= len {
    let b0 = data[i].to_int()
    let b1 = data[i + 1].to_int()
    let b2 = data[i + 2].to_int()
    let triple = (b0 << 16) | (b1 << 8) | b2
    buf.write_char(base64_char(triple >> 18))
    buf.write_char(base64_char(triple >> 12))
    buf.write_char(base64_char(triple >> 6))
    buf.write_char(base64_char(triple))
    i += 3
  }
  let rem = len - i
  if rem == 1 {
    let b0 = data[i].to_int()
    buf.write_char(base64_char(b0 >> 2))
    buf.write_char(base64_char(b0 << 4))
    buf.write_char('=')
    buf.write_char('=')
  } else if rem == 2 {
    let b0 = data[i].to_int()
    let b1 = data[i + 1].to_int()
    let pair = (b0 << 8) | b1
    buf.write_char(base64_char(pair >> 10))
    buf.write_char(base64_char(pair >> 4))
    buf.write_char(base64_char(pair << 2))
    buf.write_char('=')
  }
}

///|
fn format_json_float(d : @eval.Decimal) -> Result[String, @eval.CueError] {
  Ok(d.format_json())
}

///|
fn JsonWriter::write_value(
  self : JsonWriter,
  val : @eval.Value,
  level : Int32,
) -> Unit raise ExportFail {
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
      match format_json_float(d) {
        Ok(s) => self.write_ascii(s)
        Err(e) => raise ExportFail(e)
      }
    String(s) => self.write_json_string(s)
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
      let regular : Array[@eval.StructField] = []
      for f in s.fields {
        if f.kind == Regular && f.constraint == Normal {
          regular.push(f)
        }
      }
      regular.sort_by(fn(a, b) { @eval.compare_cue_string(a.name, b.name) })
      if regular.is_empty() {
        self.write_ascii("{}")
      } else if self.indent <= 0 {
        self.write_char('{')
        for i, f in regular {
          if i > 0 {
            self.write_char(',')
          }
          self.write_json_string(f.name)
          self.write_char(':')
          self.write_value(f.value, level + 1)
        }
        self.write_char('}')
      } else {
        self.write_ascii("{\n")
        let child_indent = (level + 1).to_int64() * self.indent.to_int64()
        for i, f in regular {
          if i > 0 {
            self.write_ascii(",\n")
          }
          self.write_spaces(child_indent)
          self.write_json_string(f.name)
          self.write_ascii(": ")
          self.write_value(f.value, level + 1)
        }
        self.write_char('\n')
        self.write_spaces(level.to_int64() * self.indent.to_int64())
        self.write_char('}')
      }
    }
    List(l) =>
      if l.elems.is_empty() {
        self.write_ascii("[]")
      } else if self.indent <= 0 {
        self.write_char('[')
        for i, elem in l.elems {
          if i > 0 {
            self.write_char(',')
          }
          self.write_value(elem, level + 1)
        }
        self.write_char(']')
      } else {
        self.write_ascii("[\n")
        let child_indent = (level + 1).to_int64() * self.indent.to_int64()
        for i, elem in l.elems {
          if i > 0 {
            self.write_ascii(",\n")
          }
          self.write_spaces(child_indent)
          self.write_value(elem, level + 1)
        }
        self.write_char('\n')
        self.write_spaces(level.to_int64() * self.indent.to_int64())
        self.write_char(']')
      }
    _ =>
      raise ExportFail(
        @eval.CueError::new(
          Incomplete,
          "cannot export non-concrete value to JSON: \{format_value(val)}",
        ),
      )
  }
}

///|
/// Validates concreteness within a stateful `@eval.SchemaSession` and writes
/// deterministic RFC 8259 JSON text sharing `session.budget()`.
pub fn export_json_session(
  session : @eval.SchemaSession,
  indent? : Int32,
) -> Result[String, Array[@eval.CueError]] {
  let concrete = match check_concrete_session(session) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  let eff_indent = match indent {
    Some(n) if n > 0 => n
    _ => 0
  }
  let writer = JsonWriter::new(session.budget(), eff_indent)
  try {
    writer.write_value(concrete, 0)
    Ok(writer.buf.to_string())
  } catch {
    ExportFail(err) => Err([err])
  }
}

///|
/// Exports a concrete CUE value to deterministic RFC 8259 JSON text, sharing
/// the caller's `EvalBudget` and optional builtin validator resolver.
pub fn export_json_value_with_budget(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  indent? : Int32,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[String, Array[@eval.CueError]] {
  let concrete = match check_concrete_with_budget(val, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  let eff_indent = match indent {
    Some(n) if n > 0 => n
    _ => 0
  }
  let writer = JsonWriter::new(budget, eff_indent)
  try {
    writer.write_value(concrete, 0)
    Ok(writer.buf.to_string())
  } catch {
    ExportFail(err) => Err([err])
  }
}

///|
/// Exports a concrete CUE value to deterministic RFC 8259 JSON text.
///
/// Resolves defaults and verifies concreteness first; returns all collected
/// errors if the value is incomplete or contains `Bottom`. When `indent` is
/// `Some(n)` with `n > 0`, emits pretty-printed JSON indented by `n` spaces.
pub fn export_json_value(
  val : @eval.Value,
  limits? : @eval.EvalLimits,
  indent? : Int32,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[String, Array[@eval.CueError]] {
  let eff_limits = match limits {
    Some(l) => l
    None => @eval.EvalLimits::default()
  }
  let budget = @eval.EvalBudget::new(eff_limits)
  export_json_value_with_budget(val, budget, indent?, validator?)
}

///|
priv suberror JsonParseFail {
  JsonParseFail(@eval.CueError)
}

///|
priv struct StrictJsonParser {
  chars : Array[Char]
  mut idx : Int32
  mut offset : Int32
  mut line : Int32
  mut col : Int32
  budget : @eval.EvalBudget
  mut nodes : Int32
}

///|
fn StrictJsonParser::new(
  source : String,
  budget : @eval.EvalBudget,
) -> StrictJsonParser {
  let chars : Array[Char] = []
  for ch in source {
    chars.push(ch)
  }
  { chars, idx: 0, offset: 0, line: 1, col: 1, budget, nodes: 0, }
}

///|
fn StrictJsonParser::pos(self : StrictJsonParser) -> @syntax.Position {
  { offset: self.offset, line: self.line, column: self.col, }
}

///|
fn StrictJsonParser::peek(self : StrictJsonParser) -> Char? {
  if self.idx < self.chars.length() {
    Some(self.chars[self.idx])
  } else {
    None
  }
}

///|
fn StrictJsonParser::advance(self : StrictJsonParser) -> Char? {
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
fn StrictJsonParser::fail(
  self : StrictJsonParser,
  start : @syntax.Position,
  message : String,
) -> Unit raise JsonParseFail {
  let end = self.pos()
  let span : @syntax.Span = { start, end, }
  raise JsonParseFail(@eval.CueError::new(SyntaxError, message, span~))
}

///|
fn StrictJsonParser::count_node(
  self : StrictJsonParser,
) -> Unit raise JsonParseFail {
  let next = self.nodes + 1
  let max_nodes = self.budget.limits().max_ast_nodes
  if next > max_nodes {
    let msg = @eval.LimitError::AstNodesExceeded(next, max_nodes).message()
    raise JsonParseFail(@eval.CueError::new(ResourceLimit, msg))
  }
  self.nodes = next
}

///|
fn StrictJsonParser::skip_ws(self : StrictJsonParser) -> Unit {
  while self.peek() is Some(ch) {
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      let _ = self.advance()
    } else {
      break
    }
  }
}

///|
fn json_hex_val(ch : Char) -> Int32? {
  let code = ch.to_int()
  if code >= 48 && code <= 57 {
    Some(code - 48)
  } else if code >= 65 && code <= 70 {
    Some(code - 55)
  } else if code >= 97 && code <= 102 {
    Some(code - 87)
  } else {
    None
  }
}

///|
fn StrictJsonParser::parse_u4(
  self : StrictJsonParser,
  esc_start : @syntax.Position,
) -> Int32 raise JsonParseFail {
  let mut val = 0
  for _ in 0..<4 {
    match self.advance() {
      Some(ch) =>
        match json_hex_val(ch) {
          Some(d) => val = (val << 4) | d
          None => self.fail(esc_start, "invalid hex digit in JSON \\u escape")
        }
      None => self.fail(esc_start, "incomplete JSON \\u escape")
    }
  }
  val
}

///|
fn StrictJsonParser::parse_string_raw(
  self : StrictJsonParser,
) -> (String, @syntax.Span) raise JsonParseFail {
  let start = self.pos()
  match self.advance() {
    Some('"') => ()
    _ => self.fail(start, "expected JSON string starting with '\"'")
  }
  let buf = StringBuilder()
  while true {
    let ch_pos = self.pos()
    match self.advance() {
      None => self.fail(start, "unterminated JSON string literal")
      Some('"') => return (buf.to_string(), { start, end: self.pos(), })
      Some('\\') =>
        match self.advance() {
          None => self.fail(ch_pos, "unterminated JSON escape sequence")
          Some('"') => buf.write_char('"')
          Some('\\') => buf.write_char('\\')
          Some('/') => buf.write_char('/')
          Some('b') => buf.write_char('\u{08}')
          Some('f') => buf.write_char('\u{0c}')
          Some('n') => buf.write_char('\n')
          Some('r') => buf.write_char('\r')
          Some('t') => buf.write_char('\t')
          Some('u') => {
            let u1 = self.parse_u4(ch_pos)
            if u1 >= 0xD800 && u1 <= 0xDBFF {
              let low_pos = self.pos()
              if self.advance() != Some('\\') || self.advance() != Some('u') {
                self.fail(
                  ch_pos, "unpaired high UTF-16 surrogate in JSON string",
                )
              }
              let u2 = self.parse_u4(low_pos)
              if u2 < 0xDC00 || u2 > 0xDFFF {
                self.fail(ch_pos, "invalid low UTF-16 surrogate in JSON string")
              }
              let cp = 0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00)
              match cp.to_char() {
                Some(c) => buf.write_char(c)
                None => self.fail(ch_pos, "invalid Unicode scalar value")
              }
            } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
              self.fail(ch_pos, "unpaired low UTF-16 surrogate in JSON string")
            } else {
              match u1.to_char() {
                Some(c) => buf.write_char(c)
                None => self.fail(ch_pos, "invalid Unicode scalar value")
              }
            }
          }
          Some(other) =>
            self.fail(ch_pos, "invalid JSON escape sequence '\\\{other}'")
        }
      Some(ch) =>
        if ch.to_int() < 0x20 {
          self.fail(
            ch_pos, "unescaped control character in JSON string literal",
          )
        } else {
          buf.write_char(ch)
        }
    }
  }
  ("", { start, end: self.pos(), })
}

///|
fn is_json_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn StrictJsonParser::parse_number(
  self : StrictJsonParser,
) -> @syntax.Expr raise JsonParseFail {
  let start = self.pos()
  let negative = if self.peek() == Some('-') {
    let _ = self.advance()
    true
  } else {
    false
  }
  let num_start = self.pos()
  let buf = StringBuilder()
  match self.peek() {
    Some('0') => {
      let _ = self.advance()
      buf.write_char('0')
      if self.peek() is Some(next) && is_json_digit(next) {
        self.fail(start, "leading zeros are not allowed in JSON numbers")
      }
    }
    Some(ch) if ch >= '1' && ch <= '9' =>
      while self.peek() is Some(d) && is_json_digit(d) {
        let _ = self.advance()
        buf.write_char(d)
      }
    _ => self.fail(start, "invalid JSON number")
  }
  let mut is_float = false
  if self.peek() == Some('.') {
    is_float = true
    let _ = self.advance()
    buf.write_char('.')
    let mut frac_digits = 0
    while self.peek() is Some(d) && is_json_digit(d) {
      let _ = self.advance()
      buf.write_char(d)
      frac_digits += 1
    }
    if frac_digits == 0 {
      self.fail(start, "JSON number cannot end with trailing decimal point")
    }
  }
  if self.peek() == Some('e') || self.peek() == Some('E') {
    is_float = true
    let exp_ch = self.advance().unwrap()
    buf.write_char(exp_ch)
    if self.peek() == Some('+') || self.peek() == Some('-') {
      buf.write_char(self.advance().unwrap())
    }
    let mut exp_digits = 0
    while self.peek() is Some(d) && is_json_digit(d) {
      let _ = self.advance()
      buf.write_char(d)
      exp_digits += 1
    }
    if exp_digits == 0 {
      self.fail(start, "missing exponent digits in JSON number")
    }
  }
  let end = self.pos()
  let num_span : @syntax.Span = { start: num_start, end, }
  let raw = buf.to_string()
  self.count_node()
  let base_expr : @syntax.Expr = if is_float {
    @syntax.Expr::Float(raw, num_span)
  } else {
    @syntax.Expr::Int(raw, num_span)
  }
  if negative {
    self.count_node()
    @syntax.Expr::Unary(Minus, base_expr, { start, end, })
  } else {
    base_expr
  }
}

///|
fn StrictJsonParser::expect_keyword(
  self : StrictJsonParser,
  kw : String,
) -> @syntax.Span raise JsonParseFail {
  let start = self.pos()
  for expected in kw {
    match self.advance() {
      Some(ch) if ch == expected => ()
      _ => self.fail(start, "invalid JSON literal, expected '\{kw}'")
    }
  }
  { start, end: self.pos(), }
}

///|
fn StrictJsonParser::parse_value(
  self : StrictJsonParser,
) -> @syntax.Expr raise JsonParseFail {
  self.skip_ws()
  let start = self.pos()
  match self.peek() {
    None => {
      self.fail(start, "unexpected end of JSON input")
      @syntax.Expr::Null({ start, end: start, })
    }
    Some('{') => self.parse_object()
    Some('[') => self.parse_array()
    Some('"') => {
      let (text, span) = self.parse_string_raw()
      self.count_node()
      @syntax.Expr::String(text, span)
    }
    Some('t') => {
      let span = self.expect_keyword("true")
      self.count_node()
      @syntax.Expr::Bool(true, span)
    }
    Some('f') => {
      let span = self.expect_keyword("false")
      self.count_node()
      @syntax.Expr::Bool(false, span)
    }
    Some('n') => {
      let span = self.expect_keyword("null")
      self.count_node()
      @syntax.Expr::Null(span)
    }
    Some(ch) if ch == '-' || is_json_digit(ch) => self.parse_number()
    Some(ch) => {
      self.fail(start, "unexpected character '\{ch}' in strict JSON")
      @syntax.Expr::Null({ start, end: start, })
    }
  }
}

///|
fn StrictJsonParser::parse_object(
  self : StrictJsonParser,
) -> @syntax.Expr raise JsonParseFail {
  match self.budget.enter_depth() {
    Err(e) =>
      raise JsonParseFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  let start = self.pos()
  let _ = self.advance() // '{'
  self.count_node()
  self.skip_ws()
  let decls : Array[@syntax.Decl] = []
  if self.peek() == Some('}') {
    let _ = self.advance()
    return @syntax.Expr::Struct(decls, { start, end: self.pos(), })
  }
  while true {
    self.skip_ws()
    let key_start = self.pos()
    if self.peek() != Some('"') {
      self.fail(key_start, "JSON object key must be a double-quoted string")
    }
    let (key, key_span) = self.parse_string_raw()
    self.skip_ws()
    let colon_pos = self.pos()
    if self.peek() != Some(':') {
      self.fail(colon_pos, "expected ':' after JSON object key")
    }
    let _ = self.advance()
    let value = self.parse_value()
    let field_span : @syntax.Span = {
      start: key_span.start,
      end: value.span().end,
    }
    let field_label : @syntax.FieldLabel = {
      alias_name: None,
      label: @syntax.Label::StringLit(key, key_span),
      constraint: Normal,
      span: key_span,
    }
    self.count_node()
    decls.push(@syntax.Decl::Field([field_label], value, [], field_span))
    self.skip_ws()
    match self.peek() {
      Some(',') => {
        let comma_pos = self.pos()
        let _ = self.advance()
        self.skip_ws()
        if self.peek() == Some('}') {
          self.fail(comma_pos, "trailing comma is not allowed in strict JSON")
        }
      }
      Some('}') => {
        let _ = self.advance()
        break
      }
      _ => self.fail(self.pos(), "expected ',' or '}' in JSON object")
    }
  }
  @syntax.Expr::Struct(decls, { start, end: self.pos(), })
}

///|
fn StrictJsonParser::parse_array(
  self : StrictJsonParser,
) -> @syntax.Expr raise JsonParseFail {
  match self.budget.enter_depth() {
    Err(e) =>
      raise JsonParseFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  let start = self.pos()
  let _ = self.advance() // '['
  self.count_node()
  self.skip_ws()
  let elems : Array[@syntax.ListElem] = []
  if self.peek() == Some(']') {
    let _ = self.advance()
    return @syntax.Expr::List(elems, None, false, { start, end: self.pos(), })
  }
  while true {
    let val = self.parse_value()
    elems.push(@syntax.ListElem::Expr(val))
    self.skip_ws()
    match self.peek() {
      Some(',') => {
        let comma_pos = self.pos()
        let _ = self.advance()
        self.skip_ws()
        if self.peek() == Some(']') {
          self.fail(comma_pos, "trailing comma is not allowed in strict JSON")
        }
      }
      Some(']') => {
        let _ = self.advance()
        break
      }
      _ => self.fail(self.pos(), "expected ',' or ']' in JSON array")
    }
  }
  @syntax.Expr::List(elems, None, false, { start, end: self.pos(), })
}

///|
/// Validates that `source` is strict RFC 8259 JSON using an explicit
/// `EvalBudget` and returns its `@syntax.Expr` AST.
pub fn validate_strict_json_with_budget(
  source : String,
  budget : @eval.EvalBudget,
) -> Result[@syntax.Expr, Array[@eval.CueError]] {
  let byte_len = utf8_string_byte_len(source)
  match budget.check_source_bytes(byte_len) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let parser = StrictJsonParser::new(source, budget)
  try {
    let expr = parser.parse_value()
    parser.skip_ws()
    if parser.peek() is Some(ch) {
      let pos = parser.pos()
      let _ = parser.advance()
      parser.fail(pos, "unexpected trailing character '\{ch}' after JSON value")
    }
    Ok(expr)
  } catch {
    JsonParseFail(err) => Err([err])
  }
}

///|
/// Validates that `source` is strict RFC 8259 JSON and returns its `@syntax.Expr` AST.
///
/// Rejects CUE-only syntax including comments, unquoted keys, trailing commas,
/// single-quoted bytes, non-decimal/SI numbers, leading/trailing decimal points,
/// unary `+`, `NaN`/`Infinity`, non-JSON escapes, and unescaped control characters.
pub fn validate_strict_json(
  source : String,
  limits? : @eval.EvalLimits,
) -> Result[@syntax.Expr, Array[@eval.CueError]] {
  let eff_limits = match limits {
    Some(l) => l
    None => @eval.EvalLimits::default()
  }
  let budget = @eval.EvalBudget::new(eff_limits)
  validate_strict_json_with_budget(source, budget)
}

///|
priv struct JsonIndentWriter {
  buf : StringBuilder
  mut byte_len : Int64
  budget : @eval.EvalBudget
  prefix : String
  prefix_bytes : Int64
  indent : String
  indent_bytes : Int64
}

///|
fn JsonIndentWriter::new(
  budget : @eval.EvalBudget,
  prefix : String,
  indent : String,
) -> JsonIndentWriter {
  {
    buf: StringBuilder(),
    byte_len: 0L,
    budget,
    prefix,
    prefix_bytes: utf8_string_byte_len(prefix).to_int64(),
    indent,
    indent_bytes: utf8_string_byte_len(indent).to_int64(),
  }
}

///|
fn JsonIndentWriter::reserve_bytes(
  self : JsonIndentWriter,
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
  self.byte_len += add
}

///|
fn JsonIndentWriter::write_ascii(
  self : JsonIndentWriter,
  s : String,
) -> Unit raise ExportFail {
  self.reserve_bytes(s.length().to_int64())
  self.buf.write_string(s)
}

///|
fn JsonIndentWriter::write_char(
  self : JsonIndentWriter,
  ch : Char,
) -> Unit raise ExportFail {
  self.reserve_bytes(utf8_char_byte_len(ch).to_int64())
  self.buf.write_char(ch)
}

///|
fn JsonIndentWriter::write_newline_indent(
  self : JsonIndentWriter,
  level : Int32,
) -> Unit raise ExportFail {
  let lvl = if level > 0 { level.to_int64() } else { 0L }
  self.reserve_bytes(1L)
  self.buf.write_char('\n')
  if self.prefix_bytes > 0L {
    self.reserve_bytes(self.prefix_bytes)
    self.buf.write_string(self.prefix)
  }
  if lvl > 0L && self.indent_bytes > 0L {
    let max_bytes = self.budget.limits().max_output_bytes.to_int64()
    if max_bytes < 0L || self.byte_len > max_bytes {
      self.reserve_bytes(1L)
    }
    let remaining = max_bytes - self.byte_len
    if lvl > remaining / self.indent_bytes {
      self.reserve_bytes(remaining + 1L)
    }
    self.reserve_bytes(lvl * self.indent_bytes)
    for _ in 0..<level {
      self.buf.write_string(self.indent)
    }
  }
}

///|
fn is_json_ws(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'
}

///|
fn JsonIndentWriter::format_raw_json(
  self : JsonIndentWriter,
  source : String,
) -> Unit raise ExportFail {
  let chars = source.to_array()
  let len = chars.length()
  let mut i = 0
  while i < len && is_json_ws(chars[i]) {
    i += 1
  }
  let mut depth = 0
  let mut just_opened = false
  let mut done_root = false
  while i < len {
    match self.budget.consume_step() {
      Err(e) =>
        raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if done_root {
      self.write_char(chars[i])
      i += 1
      continue
    }
    let ch = chars[i]
    if is_json_ws(ch) {
      i += 1
      continue
    }
    if just_opened && ch != '}' && ch != ']' {
      just_opened = false
      self.write_newline_indent(depth)
    }
    match ch {
      '{' | '[' => {
        self.write_char(ch)
        depth += 1
        just_opened = true
        i += 1
      }
      '}' | ']' => {
        depth -= 1
        if just_opened {
          just_opened = false
        } else {
          self.write_newline_indent(depth)
        }
        self.write_char(ch)
        i += 1
        if depth == 0 {
          done_root = true
        }
      }
      ',' => {
        self.write_char(',')
        self.write_newline_indent(depth)
        i += 1
      }
      ':' => {
        self.write_ascii(": ")
        i += 1
      }
      '"' => {
        self.write_char('"')
        i += 1
        while i < len {
          match self.budget.consume_step() {
            Err(e) =>
              raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          let c = chars[i]
          self.write_char(c)
          i += 1
          if c == '\\' && i < len {
            match self.budget.consume_step() {
              Err(e) =>
                raise ExportFail(
                  @eval.CueError::new(ResourceLimit, e.message()),
                )
              Ok(_) => ()
            }
            self.write_char(chars[i])
            i += 1
          } else if c == '"' {
            break
          }
        }
        if depth == 0 {
          done_root = true
        }
      }
      _ => {
        while i < len {
          match self.budget.consume_step() {
            Err(e) =>
              raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          let c = chars[i]
          if is_json_ws(c) ||
            c == ',' ||
            c == '}' ||
            c == ']' ||
            c == ':' ||
            c == '{' ||
            c == '[' ||
            c == '"' {
            break
          }
          self.write_char(c)
          i += 1
        }
        if depth == 0 {
          done_root = true
        }
      }
    }
  }
}

///|
/// Validates strict RFC 8259 JSON and reformats it with the given line
/// `prefix` and per-level `indent` (matching Go `encoding/json.Indent`),
/// sharing the caller's `EvalBudget`.
pub fn indent_json_with_budget(
  source : String,
  prefix : String,
  indent : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  match validate_strict_json_with_budget(source, budget) {
    Ok(_) => ()
    Err(errs) => return Err(errs)
  }
  let writer = JsonIndentWriter::new(budget, prefix, indent)
  try {
    writer.format_raw_json(source)
    Ok(writer.buf.to_string())
  } catch {
    ExportFail(err) => Err([err])
  }
}

///|
fn zero_span() -> @syntax.Span {
  let pos : @syntax.Position = { offset: 0, line: 0, column: 0, }
  { start: pos, end: pos, }
}

///|
fn format_cue_string_val(text : String) -> String {
  @syntax.format_expr(@syntax.Expr::String(text, zero_span()))
}

///|
fn format_cue_bytes_val(data : Bytes) -> String {
  @syntax.format_expr(@syntax.Expr::Bytes(data, zero_span()))
}

///|
fn is_ascii_letter(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn is_plain_regular_ident(name : String) -> Bool {
  if name.is_empty() {
    return false
  }
  if name == "null" || name == "true" || name == "false" || name == "_" {
    return false
  }
  let mut first = true
  for ch in name {
    if first {
      first = false
      if !is_ascii_letter(ch) && ch != '$' {
        return false
      }
    } else if !is_ascii_letter(ch) &&
      !(ch >= '0' && ch <= '9') &&
      ch != '_' &&
      ch != '$' {
      return false
    }
  }
  true
}

///|
fn write_field_label(buf : StringBuilder, f : @eval.StructField) -> Unit {
  match f.kind {
    Regular =>
      if is_plain_regular_ident(f.name) {
        buf.write_string(f.name)
      } else {
        buf.write_string(format_cue_string_val(f.name))
      }
    Def =>
      if f.name.has_prefix("#") {
        buf.write_string(f.name)
      } else {
        buf.write_char('#')
        buf.write_string(f.name)
      }
    Hidden =>
      if f.name.has_prefix("_") {
        buf.write_string(f.name)
      } else {
        buf.write_char('_')
        buf.write_string(f.name)
      }
    HiddenDef =>
      if f.name.has_prefix("_#") {
        buf.write_string(f.name)
      } else if f.name.has_prefix("#") {
        buf.write_char('_')
        buf.write_string(f.name)
      } else {
        buf.write_string("_#")
        buf.write_string(f.name)
      }
  }
  match f.constraint {
    Normal => ()
    Optional => buf.write_char('?')
    Required => buf.write_char('!')
  }
}

///|
fn write_cue_indent(buf : StringBuilder, level : Int32) -> Unit {
  for _ in 0..<level {
    buf.write_string("  ")
  }
}

///|
fn write_allowed_set(
  buf : StringBuilder,
  rule : @eval.AllowedSet,
  level : Int32,
) -> Unit {
  if rule.allow_all {
    buf.write_string("{...}")
    return
  }
  buf.write_string("close(")
  if rule.fields.is_empty() && rule.patterns.is_empty() {
    buf.write_string("{}")
  } else {
    buf.write_string("{\n")
    for fname in rule.fields {
      write_cue_indent(buf, level + 1)
      if is_plain_regular_ident(fname) {
        buf.write_string(fname)
      } else {
        buf.write_string(format_cue_string_val(fname))
      }
      buf.write_string("?: _\n")
    }
    for pat in rule.patterns {
      write_cue_indent(buf, level + 1)
      buf.write_char('[')
      write_formatted_value(buf, pat, level + 1)
      buf.write_string("]: _\n")
    }
    write_cue_indent(buf, level)
    buf.write_char('}')
  }
  buf.write_char(')')
}

///|
fn write_struct_body(
  buf : StringBuilder,
  s : @eval.StructValue,
  level : Int32,
) -> Unit {
  let has_entries = !s.fields.is_empty() ||
    !s.patterns.is_empty() ||
    s.allow_ellipsis
  if !has_entries {
    buf.write_string("{}")
  } else {
    buf.write_string("{\n")
    for f in s.fields {
      write_cue_indent(buf, level + 1)
      write_field_label(buf, f)
      buf.write_string(": ")
      write_formatted_value(buf, f.value, level + 1)
      buf.write_char('\n')
    }
    for p in s.patterns {
      write_cue_indent(buf, level + 1)
      buf.write_char('[')
      let key_buf = StringBuilder()
      write_formatted_value(key_buf, p.key_constraint, level + 1)
      let key_str = key_buf.to_string()
      match p.alias_name {
        Some(a) => {
          buf.write_string(a)
          buf.write_char('=')
          if key_str.has_prefix("=") {
            buf.write_char(' ')
          }
        }
        None => ()
      }
      buf.write_string(key_str)
      buf.write_string("]: ")
      write_formatted_value(buf, p.value_constraint, level + 1)
      buf.write_char('\n')
    }
    if s.allow_ellipsis {
      write_cue_indent(buf, level + 1)
      buf.write_string("...\n")
    }
    write_cue_indent(buf, level)
    buf.write_char('}')
  }
}

///|
fn short_pkg_name(pkg : String) -> String {
  let mut cur = StringBuilder()
  for ch in pkg {
    if ch == '/' {
      cur = StringBuilder()
    } else {
      cur.write_char(ch)
    }
  }
  let out = cur.to_string()
  if out.is_empty() {
    pkg
  } else {
    out
  }
}

///|
fn write_validator_constraint(
  buf : StringBuilder,
  c : @eval.ValidatorConstraint,
  level : Int32,
) -> Unit {
  match c {
    MatchN(count_c, pats) => {
      buf.write_string("matchN(")
      write_formatted_value(buf, count_c, level)
      buf.write_string(", [")
      for i, pat in pats {
        if i > 0 {
          buf.write_string(", ")
        }
        write_formatted_value(buf, pat, level)
      }
      buf.write_string("])")
    }
    Builtin(pkg, name, args) => {
      let short_pkg = short_pkg_name(pkg)
      buf.write_string(short_pkg)
      buf.write_char('.')
      buf.write_string(name)
      if args.is_empty() {
        if short_pkg == "list" && name == "UniqueItems" {
          buf.write_string("()")
        }
      } else {
        buf.write_char('(')
        for i, arg in args {
          if i > 0 {
            buf.write_string(", ")
          }
          write_formatted_value(buf, arg, level)
        }
        buf.write_char(')')
      }
    }
  }
}

///|
fn detect_list_comparator(s : @eval.StructValue) -> String? {
  if s.fields.length() != 1 ||
    !s.patterns.is_empty() ||
    !s.closed_rules.is_empty() ||
    s.allow_ellipsis {
    return None
  }
  let f = s.fields[0]
  if f.kind != @syntax.IdentKind::Hidden ||
    f.constraint != @syntax.FieldConstraint::Normal ||
    f.value != @eval.Value::Null {
    return None
  }
  if f.name == "_list.Ascending" {
    Some("Ascending")
  } else if f.name == "_list.Descending" {
    Some("Descending")
  } else {
    None
  }
}

///|
fn write_formatted_value(
  buf : StringBuilder,
  val : @eval.Value,
  level : Int32,
) -> Unit {
  match val {
    Top => buf.write_char('_')
    Bottom(_) => buf.write_string("_|_")
    Null => buf.write_string("null")
    BoolKind => buf.write_string("bool")
    Bool(true) => buf.write_string("true")
    Bool(false) => buf.write_string("false")
    NumKind(nb) => buf.write_string(nb.format())
    Int(n) => buf.write_string(n.to_string())
    Float(d) => buf.write_string(@eval.NumValue::Float(d).format())
    StringKind(sb, rc) => buf.write_string(format_string_kind(sb, rc))
    String(s) => buf.write_string(format_cue_string_val(s))
    BytesKind(bb) => buf.write_string(bb.format())
    Bytes(bs) => buf.write_string(format_cue_bytes_val(bs))
    Struct(s) =>
      match detect_list_comparator(s) {
        Some(cmp_name) => {
          buf.write_string("list.")
          buf.write_string(cmp_name)
        }
        None =>
          if s.closed_rules.length() > 1 && !s.allow_ellipsis {
            let has_entries = !s.fields.is_empty() || !s.patterns.is_empty()
            let mut need_amp = false
            if has_entries {
              write_struct_body(buf, s, level)
              need_amp = true
            }
            for rule in s.closed_rules {
              if rule.allow_all {
                continue
              }
              if need_amp {
                buf.write_string(" & ")
              }
              write_allowed_set(buf, rule, level)
              need_amp = true
            }
            if !need_amp {
              buf.write_string("{}")
            }
          } else {
            let is_closed = !s.closed_rules.is_empty() && !s.allow_ellipsis
            if is_closed {
              buf.write_string("close(")
            }
            write_struct_body(buf, s, level)
            if is_closed {
              buf.write_char(')')
            }
          }
      }
    List(l) => {
      buf.write_char('[')
      for i, elem in l.elems {
        if i > 0 {
          buf.write_string(", ")
        }
        write_formatted_value(buf, elem, level)
      }
      match l.tail {
        Some(t) => {
          if !l.elems.is_empty() {
            buf.write_string(", ")
          }
          buf.write_string("...")
          if t != Top {
            write_formatted_value(buf, t, level)
          }
        }
        None => ()
      }
      buf.write_char(']')
    }
    Disjunction(d) =>
      for i, item in d.items {
        if i > 0 {
          buf.write_string(" | ")
        }
        if item.is_default {
          buf.write_char('*')
        }
        match item.value {
          Disjunction(_) => {
            buf.write_char('(')
            write_formatted_value(buf, item.value, level)
            buf.write_char(')')
          }
          NumKind(_)
          | StringKind(_, _)
          | BytesKind(_)
          | Struct(_)
          | Constrained(_, _) if item.is_default => {
            let sub_buf = StringBuilder()
            write_formatted_value(sub_buf, item.value, level)
            let sub = sub_buf.to_string()
            if sub.contains(" & ") {
              buf.write_char('(')
              buf.write_string(sub)
              buf.write_char(')')
            } else {
              buf.write_string(sub)
            }
          }
          _ => write_formatted_value(buf, item.value, level)
        }
      }
    Constrained(inner, cs) =>
      if inner == Top {
        if cs.is_empty() {
          buf.write_char('_')
        } else {
          for i, c in cs {
            if i > 0 {
              buf.write_string(" & ")
            }
            write_validator_constraint(buf, c, level)
          }
        }
      } else {
        match inner {
          Disjunction(_) => {
            buf.write_char('(')
            write_formatted_value(buf, inner, level)
            buf.write_char(')')
          }
          _ => write_formatted_value(buf, inner, level)
        }
        for c in cs {
          buf.write_string(" & ")
          write_validator_constraint(buf, c, level)
        }
      }
  }
}

///|
/// Formats any `@eval.Value` (concrete or incomplete, including bounds,
/// regexes, defaults, disjunctions, open/closed structs and lists, hidden/def
/// fields, and `_|_`) into canonical CUE text.
pub fn format_value(val : @eval.Value) -> String {
  let buf = StringBuilder()
  write_formatted_value(buf, val, 0)
  buf.to_string()
}

///|
priv struct CueFormatWriter {
  buf : StringBuilder
  mut byte_len : Int64
  budget : @eval.EvalBudget
  pkg_aliases : Map[String, String]
}

///|
fn CueFormatWriter::new(
  budget : @eval.EvalBudget,
  pkg_aliases : Map[String, String],
) -> CueFormatWriter {
  { buf: StringBuilder(), byte_len: 0L, budget, pkg_aliases, }
}

///|
fn CueFormatWriter::check_additional_bytes(
  self : CueFormatWriter,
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
fn CueFormatWriter::reserve_bytes(
  self : CueFormatWriter,
  add : Int64,
) -> Unit raise ExportFail {
  if add <= 0L {
    return
  }
  self.check_additional_bytes(add)
  self.byte_len += add
}

///|
fn CueFormatWriter::write_ascii(
  self : CueFormatWriter,
  s : String,
) -> Unit raise ExportFail {
  self.reserve_bytes(s.length().to_int64())
  self.buf.write_string(s)
}

///|
fn CueFormatWriter::write_char(
  self : CueFormatWriter,
  ch : Char,
) -> Unit raise ExportFail {
  self.reserve_bytes(utf8_char_byte_len(ch).to_int64())
  self.buf.write_char(ch)
}

///|
fn CueFormatWriter::write_utf8(
  self : CueFormatWriter,
  s : String,
) -> Unit raise ExportFail {
  self.reserve_bytes(utf8_string_byte_len(s).to_int64())
  self.buf.write_string(s)
}

///|
fn CueFormatWriter::write_indent(
  self : CueFormatWriter,
  level : Int32,
) -> Unit raise ExportFail {
  if level <= 0 {
    return
  }
  let count = level.to_int64() * 2L
  self.reserve_bytes(count)
  for _ in 0..<level {
    self.buf.write_string("  ")
  }
}

///|
fn CueFormatWriter::check_bigint_fits(
  self : CueFormatWriter,
  n : BigInt,
) -> Unit raise ExportFail {
  let max_bytes = self.budget.limits().max_output_bytes.to_int64()
  if max_bytes < 0L || self.byte_len >= max_bytes {
    self.check_additional_bytes(1L)
  }
  let remaining = max_bytes - self.byte_len
  match check_bigint_fits_remaining(n, remaining) {
    Some(needed) => self.check_additional_bytes(needed)
    None => ()
  }
}

///|
fn CueFormatWriter::write_num_value(
  self : CueFormatWriter,
  v : @eval.NumValue,
) -> Unit raise ExportFail {
  match v {
    Int(n) => {
      self.check_bigint_fits(n)
      self.write_ascii(n.to_string())
    }
    Float(d) => self.write_utf8(@eval.NumValue::Float(d).format())
  }
}

///|
fn CueFormatWriter::write_num_bounds(
  self : CueFormatWriter,
  nb : @eval.NumBounds,
) -> Unit raise ExportFail {
  let mut need_amp = false
  match nb.kind {
    Int => {
      self.write_ascii("int")
      need_amp = true
    }
    Float => {
      self.write_ascii("float")
      need_amp = true
    }
    Number =>
      if nb.lower is None && nb.upper is None && nb.excluded.is_empty() {
        self.write_ascii("number")
        need_amp = true
      }
  }
  match nb.lower {
    Some((v, inc)) => {
      if need_amp {
        self.write_ascii(" & ")
      }
      self.write_ascii(if inc { ">=" } else { ">" })
      self.write_num_value(v)
      need_amp = true
    }
    None => ()
  }
  match nb.upper {
    Some((v, inc)) => {
      if need_amp {
        self.write_ascii(" & ")
      }
      self.write_ascii(if inc { "<=" } else { "<" })
      self.write_num_value(v)
      need_amp = true
    }
    None => ()
  }
  for e in nb.excluded {
    match self.budget.consume_step() {
      Err(err) =>
        raise ExportFail(@eval.CueError::new(ResourceLimit, err.message()))
      Ok(_) => ()
    }
    if need_amp {
      self.write_ascii(" & ")
    }
    self.write_ascii("!=")
    self.write_num_value(e)
    need_amp = true
  }
}

///|
fn CueFormatWriter::write_cue_string_budgeted(
  self : CueFormatWriter,
  text : String,
) -> Unit raise ExportFail {
  self.write_char('"')
  for ch in text {
    match self.budget.consume_step() {
      Err(e) =>
        raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match ch {
      '"' => self.write_ascii("\\\"")
      '\\' => self.write_ascii("\\\\")
      '\n' => self.write_ascii("\\n")
      '\r' => self.write_ascii("\\r")
      '\t' => self.write_ascii("\\t")
      '\u{07}' => self.write_ascii("\\a")
      '\u{08}' => self.write_ascii("\\b")
      '\u{0c}' => self.write_ascii("\\f")
      '\u{0b}' => self.write_ascii("\\v")
      _ => {
        let code = ch.to_int()
        if code < 0x20 || code == 0x7f || (code >= 0x80 && code <= 0x9f) {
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
fn CueFormatWriter::write_cue_bytes_budgeted(
  self : CueFormatWriter,
  data : Bytes,
) -> Unit raise ExportFail {
  self.write_char('\'')
  for byte in data {
    match self.budget.consume_step() {
      Err(e) =>
        raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let b = byte.to_int()
    match b {
      0x27 => self.write_ascii("\\'")
      0x5c => self.write_ascii("\\\\")
      0x0a => self.write_ascii("\\n")
      0x0d => self.write_ascii("\\r")
      0x09 => self.write_ascii("\\t")
      0x07 => self.write_ascii("\\a")
      0x08 => self.write_ascii("\\b")
      0x0c => self.write_ascii("\\f")
      0x0b => self.write_ascii("\\v")
      _ if b >= 0x20 && b <= 0x7e =>
        match b.to_char() {
          Some(ch) => self.write_char(ch)
          None => {
            self.write_ascii("\\x")
            self.write_char(hex_lower(b >> 4))
            self.write_char(hex_lower(b))
          }
        }
      _ => {
        self.write_ascii("\\x")
        self.write_char(hex_lower(b >> 4))
        self.write_char(hex_lower(b))
      }
    }
  }
  self.write_char('\'')
}

///|
fn CueFormatWriter::write_cue_string(
  self : CueFormatWriter,
  text : String,
) -> Unit raise ExportFail {
  self.write_cue_string_budgeted(text)
}

///|
fn CueFormatWriter::write_field_label(
  self : CueFormatWriter,
  f : @eval.StructField,
) -> Unit raise ExportFail {
  match f.kind {
    Regular =>
      if is_plain_regular_ident(f.name) {
        self.write_ascii(f.name)
      } else {
        self.write_cue_string(f.name)
      }
    Def =>
      if f.name.has_prefix("#") {
        self.write_utf8(f.name)
      } else {
        self.write_char('#')
        self.write_utf8(f.name)
      }
    Hidden =>
      if f.name.has_prefix("_") {
        self.write_utf8(f.name)
      } else {
        self.write_char('_')
        self.write_utf8(f.name)
      }
    HiddenDef =>
      if f.name.has_prefix("_#") {
        self.write_utf8(f.name)
      } else if f.name.has_prefix("#") {
        self.write_char('_')
        self.write_utf8(f.name)
      } else {
        self.write_ascii("_#")
        self.write_utf8(f.name)
      }
  }
  match f.constraint {
    Normal => ()
    Optional => self.write_char('?')
    Required => self.write_char('!')
  }
}

///|
fn CueFormatWriter::write_allowed_set(
  self : CueFormatWriter,
  rule : @eval.AllowedSet,
  level : Int32,
) -> Unit raise ExportFail {
  if rule.allow_all {
    self.write_ascii("{...}")
    return
  }
  self.write_ascii("close(")
  if rule.fields.is_empty() && rule.patterns.is_empty() {
    self.write_ascii("{}")
  } else {
    self.write_ascii("{\n")
    for fname in rule.fields {
      self.write_indent(level + 1)
      if is_plain_regular_ident(fname) {
        self.write_ascii(fname)
      } else {
        self.write_cue_string(fname)
      }
      self.write_ascii("?: _\n")
    }
    for pat in rule.patterns {
      self.write_indent(level + 1)
      self.write_char('[')
      self.write_value(pat, level + 1)
      self.write_ascii("]: _\n")
    }
    self.write_indent(level)
    self.write_char('}')
  }
  self.write_char(')')
}

///|
fn CueFormatWriter::write_struct_body(
  self : CueFormatWriter,
  s : @eval.StructValue,
  level : Int32,
) -> Unit raise ExportFail {
  let has_entries = !s.fields.is_empty() ||
    !s.patterns.is_empty() ||
    s.allow_ellipsis
  if !has_entries {
    self.write_ascii("{}")
  } else {
    self.write_ascii("{\n")
    for f in s.fields {
      self.write_indent(level + 1)
      self.write_field_label(f)
      self.write_ascii(": ")
      self.write_value(f.value, level + 1)
      self.write_char('\n')
    }
    for p in s.patterns {
      self.write_indent(level + 1)
      self.write_char('[')
      let sub_writer = CueFormatWriter::new(self.budget, self.pkg_aliases)
      sub_writer.byte_len = self.byte_len
      sub_writer.write_value(p.key_constraint, level + 1)
      let key_str = sub_writer.buf.to_string()
      match p.alias_name {
        Some(a) => {
          self.write_utf8(a)
          self.write_char('=')
          if key_str.has_prefix("=") {
            self.write_char(' ')
          }
        }
        None => ()
      }
      self.write_utf8(key_str)
      self.write_ascii("]: ")
      self.write_value(p.value_constraint, level + 1)
      self.write_char('\n')
    }
    if s.allow_ellipsis {
      self.write_indent(level + 1)
      self.write_ascii("...\n")
    }
    self.write_indent(level)
    self.write_char('}')
  }
}

///|
fn CueFormatWriter::write_validator_constraint(
  self : CueFormatWriter,
  c : @eval.ValidatorConstraint,
  level : Int32,
) -> Unit raise ExportFail {
  match self.budget.consume_step() {
    Err(e) => raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match c {
    MatchN(count_c, pats) => {
      self.write_ascii("matchN(")
      self.write_value(count_c, level)
      self.write_ascii(", [")
      for i, pat in pats {
        if i > 0 {
          self.write_ascii(", ")
        }
        self.write_value(pat, level)
      }
      self.write_ascii("])")
    }
    Builtin(pkg, name, args) => {
      let alias_name = match self.pkg_aliases.get(pkg) {
        Some(a) => a
        None => short_pkg_name(pkg)
      }
      self.write_utf8(alias_name)
      self.write_char('.')
      self.write_utf8(name)
      if args.is_empty() {
        if pkg == "list" && name == "UniqueItems" {
          self.write_ascii("()")
        }
      } else {
        self.write_char('(')
        for i, arg in args {
          if i > 0 {
            self.write_ascii(", ")
          }
          self.write_value(arg, level)
        }
        self.write_char(')')
      }
    }
  }
}

///|
fn CueFormatWriter::write_value(
  self : CueFormatWriter,
  val : @eval.Value,
  level : Int32,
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
    Top => self.write_char('_')
    Bottom(_) => self.write_ascii("_|_")
    Null => self.write_ascii("null")
    BoolKind => self.write_ascii("bool")
    Bool(true) => self.write_ascii("true")
    Bool(false) => self.write_ascii("false")
    NumKind(nb) => self.write_num_bounds(nb)
    Int(n) => {
      self.check_bigint_fits(n)
      self.write_ascii(n.to_string())
    }
    Float(d) => self.write_utf8(@eval.NumValue::Float(d).format())
    StringKind(sb, rc) => self.write_utf8(format_string_kind(sb, rc))
    String(s) => self.write_cue_string_budgeted(s)
    BytesKind(bb) => self.write_utf8(bb.format())
    Bytes(bs) => self.write_cue_bytes_budgeted(bs)
    Struct(s) =>
      match detect_list_comparator(s) {
        Some(cmp_name) => {
          let alias_name = match self.pkg_aliases.get("list") {
            Some(a) => a
            None => "list"
          }
          self.write_utf8(alias_name)
          self.write_char('.')
          self.write_ascii(cmp_name)
        }
        None =>
          if s.closed_rules.length() > 1 && !s.allow_ellipsis {
            let has_entries = !s.fields.is_empty() || !s.patterns.is_empty()
            let mut need_amp = false
            if has_entries {
              self.write_struct_body(s, level)
              need_amp = true
            }
            for rule in s.closed_rules {
              if rule.allow_all {
                continue
              }
              if need_amp {
                self.write_ascii(" & ")
              }
              self.write_allowed_set(rule, level)
              need_amp = true
            }
            if !need_amp {
              self.write_ascii("{}")
            }
          } else {
            let is_closed = !s.closed_rules.is_empty() && !s.allow_ellipsis
            if is_closed {
              self.write_ascii("close(")
            }
            self.write_struct_body(s, level)
            if is_closed {
              self.write_char(')')
            }
          }
      }
    List(l) => {
      self.write_char('[')
      for i, elem in l.elems {
        if i > 0 {
          self.write_ascii(", ")
        }
        self.write_value(elem, level)
      }
      match l.tail {
        Some(t) => {
          if !l.elems.is_empty() {
            self.write_ascii(", ")
          }
          self.write_ascii("...")
          if t != Top {
            self.write_value(t, level)
          }
        }
        None => ()
      }
      self.write_char(']')
    }
    Disjunction(d) =>
      for i, item in d.items {
        if i > 0 {
          self.write_ascii(" | ")
        }
        if item.is_default {
          self.write_char('*')
        }
        match item.value {
          Disjunction(_) => {
            self.write_char('(')
            self.write_value(item.value, level)
            self.write_char(')')
          }
          NumKind(_)
          | StringKind(_, _)
          | BytesKind(_)
          | Struct(_)
          | Constrained(_, _) if item.is_default => {
            let sub_writer = CueFormatWriter::new(self.budget, self.pkg_aliases)
            sub_writer.byte_len = self.byte_len
            sub_writer.write_value(item.value, level)
            let sub = sub_writer.buf.to_string()
            if sub.contains(" & ") {
              self.write_char('(')
              self.write_utf8(sub)
              self.write_char(')')
            } else {
              self.write_utf8(sub)
            }
          }
          _ => self.write_value(item.value, level)
        }
      }
    Constrained(inner, cs) =>
      if inner == Top {
        if cs.is_empty() {
          self.write_char('_')
        } else {
          for i, c in cs {
            if i > 0 {
              self.write_ascii(" & ")
            }
            self.write_validator_constraint(c, level)
          }
        }
      } else {
        match inner {
          Disjunction(_) => {
            self.write_char('(')
            self.write_value(inner, level)
            self.write_char(')')
          }
          _ => self.write_value(inner, level)
        }
        for c in cs {
          self.write_ascii(" & ")
          self.write_validator_constraint(c, level)
        }
      }
  }
}

///|
fn scan_imports_and_names(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  pkgs : Map[String, Bool],
  used_names : Map[String, Bool],
) -> Unit raise ExportFail {
  match budget.consume_step() {
    Err(e) => raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match val {
    Top
    | Bottom(_)
    | Null
    | BoolKind
    | Bool(_)
    | NumKind(_)
    | Int(_)
    | Float(_)
    | StringKind(_, _)
    | String(_)
    | BytesKind(_)
    | Bytes(_) => ()
    Struct(s) =>
      match detect_list_comparator(s) {
        Some(_) => pkgs["list"] = true
        None => {
          for f in s.fields {
            used_names[f.name] = true
            scan_imports_and_names(f.value, budget, pkgs, used_names)
          }
          for p in s.patterns {
            match p.alias_name {
              Some(a) => used_names[a] = true
              None => ()
            }
            scan_imports_and_names(p.key_constraint, budget, pkgs, used_names)
            scan_imports_and_names(p.value_constraint, budget, pkgs, used_names)
          }
          for rule in s.closed_rules {
            for fname in rule.fields {
              used_names[fname] = true
            }
            for pat in rule.patterns {
              scan_imports_and_names(pat, budget, pkgs, used_names)
            }
          }
        }
      }
    List(l) => {
      for elem in l.elems {
        scan_imports_and_names(elem, budget, pkgs, used_names)
      }
      match l.tail {
        Some(t) => scan_imports_and_names(t, budget, pkgs, used_names)
        None => ()
      }
    }
    Disjunction(d) =>
      for item in d.items {
        scan_imports_and_names(item.value, budget, pkgs, used_names)
      }
    Constrained(inner, cs) => {
      scan_imports_and_names(inner, budget, pkgs, used_names)
      for c in cs {
        match budget.consume_step() {
          Err(e) =>
            raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match c {
          MatchN(count_c, pats) => {
            scan_imports_and_names(count_c, budget, pkgs, used_names)
            for pat in pats {
              scan_imports_and_names(pat, budget, pkgs, used_names)
            }
          }
          Builtin(pkg, _, args) => {
            pkgs[pkg] = true
            for arg in args {
              scan_imports_and_names(arg, budget, pkgs, used_names)
            }
          }
        }
      }
    }
  }
}

///|
fn build_import_aliases(
  pkgs : Map[String, Bool],
  used_names : Map[String, Bool],
) -> (Array[String], Map[String, String]) {
  let sorted_pkgs : Array[String] = []
  for entry in pkgs {
    sorted_pkgs.push(entry.0)
  }
  sorted_pkgs.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
  let reserved : Map[String, Bool] = Map([])
  for entry in used_names {
    reserved[entry.0] = true
  }
  for
    kw in [
      "null", "true", "false", "bool", "int", "float", "string", "bytes", "number",
      "len", "close", "and", "or", "div", "mod", "quo", "rem", "matchN",
    ] {
    reserved[kw] = true
  }
  let aliases : Map[String, String] = Map([])
  for pkg in sorted_pkgs {
    let raw_base = short_pkg_name(pkg)
    let base = if is_plain_regular_ident(raw_base) { raw_base } else { "pkg" }
    let chosen = if !reserved.contains(base) {
      base
    } else {
      let mut n = 1
      let mut cand = "\{base}_\{n}"
      while reserved.contains(cand) {
        n += 1
        cand = "\{base}_\{n}"
      }
      cand
    }
    reserved[chosen] = true
    aliases[pkg] = chosen
  }
  (sorted_pkgs, aliases)
}

///|
fn CueFormatWriter::write_imports_header(
  self : CueFormatWriter,
  sorted_pkgs : Array[String],
) -> Unit raise ExportFail {
  if sorted_pkgs.is_empty() {
    return
  }
  if sorted_pkgs.length() == 1 {
    let pkg = sorted_pkgs[0]
    let alias_name = self.pkg_aliases.get(pkg).unwrap_or(short_pkg_name(pkg))
    self.write_ascii("import ")
    if alias_name != short_pkg_name(pkg) {
      self.write_utf8(alias_name)
      self.write_char(' ')
    }
    self.write_cue_string(pkg)
    self.write_ascii("\n\n")
  } else {
    self.write_ascii("import (\n")
    for pkg in sorted_pkgs {
      let alias_name = self.pkg_aliases.get(pkg).unwrap_or(short_pkg_name(pkg))
      self.write_indent(1)
      if alias_name != short_pkg_name(pkg) {
        self.write_utf8(alias_name)
        self.write_char(' ')
      }
      self.write_cue_string(pkg)
      self.write_char('\n')
    }
    self.write_ascii(")\n\n")
  }
}

///|
/// Formats any `@eval.Value` into canonical CUE text while enforcing the
/// caller's `EvalBudget` (`max_eval_steps`, `max_depth`, and `max_output_bytes`).
///
/// When `include_imports` is `true`, emits a deterministic conflict-free
/// `import` header for all stdlib packages referenced by deferred
/// `ValidatorConstraint::Builtin` constraints so the output is self-contained
/// CUE source.
pub fn format_value_with_budget(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  include_imports~ : Bool = false,
) -> Result[String, Array[@eval.CueError]] {
  try {
    let (sorted_pkgs, pkg_aliases) = if include_imports {
      let pkgs : Map[String, Bool] = Map([])
      let used_names : Map[String, Bool] = Map([])
      scan_imports_and_names(val, budget, pkgs, used_names)
      build_import_aliases(pkgs, used_names)
    } else {
      ([], Map([]))
    }
    let writer = CueFormatWriter::new(budget, pkg_aliases)
    if include_imports {
      writer.write_imports_header(sorted_pkgs)
    }
    writer.write_value(val, 0)
    Ok(writer.buf.to_string())
  } catch {
    ExportFail(err) => Err([err])
  }
}
