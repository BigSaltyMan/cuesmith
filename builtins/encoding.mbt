///|
fn enc_utf8_char_byte_len(ch : Char) -> Int32 {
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
fn enc_utf8_string_byte_len(s : String) -> Int32 {
  let mut total = 0
  for ch in s {
    total += enc_utf8_char_byte_len(ch)
  }
  total
}

///|
fn enc_string_to_utf8_bytes(s : String) -> Array[Byte] {
  let out : Array[Byte] = []
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7F {
      out.push(code.to_byte())
    } else if code <= 0x7FF {
      out.push((0xC0 | (code >> 6)).to_byte())
      out.push((0x80 | (code & 0x3F)).to_byte())
    } else if code <= 0xFFFF {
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
  out
}

///|
fn enc_decode_utf8(data : Bytes) -> Result[String, String] {
  let len = data.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < len {
    let b0 = data[i].to_int()
    if b0 <= 0x7F {
      buf.write_char(Int32::unsafe_to_char(b0))
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= len {
        return Err("invalid UTF-8: truncated 2-byte sequence")
      }
      let b1 = data[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        return Err("invalid UTF-8: bad continuation byte")
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      buf.write_char(Int32::unsafe_to_char(cp))
      i += 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= len {
        return Err("invalid UTF-8: truncated 3-byte sequence")
      }
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return Err("invalid UTF-8: bad continuation byte")
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      if cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF) {
        return Err("invalid UTF-8: overlong or surrogate code point")
      }
      buf.write_char(Int32::unsafe_to_char(cp))
      i += 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= len {
        return Err("invalid UTF-8: truncated 4-byte sequence")
      }
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      let b3 = data[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return Err("invalid UTF-8: bad continuation byte")
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      if cp < 0x10000 || cp > 0x10FFFF {
        return Err("invalid UTF-8: overlong or out-of-range code point")
      }
      buf.write_char(Int32::unsafe_to_char(cp))
      i += 4
    } else {
      return Err("invalid UTF-8: illegal leading byte")
    }
  }
  Ok(buf.to_string())
}

///|
fn enc_resolve_scalar(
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
  let eff_validator = validator.unwrap_or(validate_builtin)
  let resolved = @eval.resolve_default(val, budget, validator=eff_validator)
  match resolved {
    Bottom(errs) => Err(@eval.normalize_bottom_errors(errs))
    Constrained(inner, cs) =>
      match inner {
        Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) =>
          match
            @eval.validate_constraints_value(
              inner,
              cs,
              budget,
              validator=eff_validator,
            ) {
            Ok(v) => Ok(v)
            Err(errs) => Err(errs)
          }
        _ => Ok(inner)
      }
    other => Ok(other)
  }
}

///|
fn enc_expect_text(
  fn_label : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[String, Array[@eval.CueError]] {
  let resolved = match enc_resolve_scalar(val, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    String(s) => Ok(s)
    Bytes(bs) => {
      match budget.check_source_bytes(bs.length()) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      match enc_decode_utf8(bs) {
        Ok(s) => Ok(s)
        Err(msg) =>
          Err([@eval.CueError::new(InvalidArg, "\{fn_label}: \{msg}")])
      }
    }
    Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete string or bytes argument",
        ),
      ])
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "\{fn_label}: expected string or bytes argument",
        ),
      ])
  }
}

///|
fn enc_expect_string(
  fn_label : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[String, Array[@eval.CueError]] {
  let resolved = match enc_resolve_scalar(val, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    String(s) => Ok(s)
    Top | StringKind(_, _) | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete string argument",
        ),
      ])
    _ =>
      Err([
        @eval.CueError::new(InvalidArg, "\{fn_label}: expected string argument"),
      ])
  }
}

///|
fn enc_resolved_to_bytes(val : @eval.Value) -> Array[Byte] {
  match val {
    String(s) => enc_string_to_utf8_bytes(s)
    Bytes(bs) => {
      let out : Array[Byte] = []
      for i in 0..<bs.length() {
        out.push(bs[i])
      }
      out
    }
    _ => []
  }
}

///|
fn enc_expect_bytes_input_len(
  fn_label : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[(@eval.Value, Int32), Array[@eval.CueError]] {
  let resolved = match enc_resolve_scalar(val, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    String(s) => Ok((resolved, enc_utf8_string_byte_len(s)))
    Bytes(bs) => Ok((resolved, bs.length()))
    Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete string or bytes argument",
        ),
      ])
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "\{fn_label}: expected string or bytes argument",
        ),
      ])
  }
}

///|
fn enc_expect_null_encoding(
  fn_label : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[Unit, Array[@eval.CueError]] {
  let resolved = match enc_resolve_scalar(val, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    Null => Ok(())
    Top | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete encoding argument",
        ),
      ])
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "only null (standard base64) encoding is supported",
        ),
      ])
  }
}

///|
fn enc_string_or_bytes_domain(budget : @eval.EvalBudget) -> @eval.Value {
  @eval.make_disjunction(
    [
      {
        value: StringKind(
          @eval.StringBounds::any(),
          @eval.RegexConstraints::empty(),
        ),
        is_default: false,
      },
      { value: BytesKind(@eval.BytesBounds::any()), is_default: false, },
    ],
    budget,
  )
}

///|
fn enc_json_expr_to_value(
  expr : @syntax.Expr,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  match budget.consume_step() {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res : @eval.Value = match expr {
    Null(_) => Null
    Bool(b, _) => Bool(b)
    String(s, _) => String(s)
    Int(raw, _) =>
      match @eval.parse_int_literal(raw) {
        Ok(n) => Int(n)
        Err(msg) => @eval.bottom_err(InvalidOp, msg)
      }
    Float(raw, _) =>
      match @eval.parse_decimal_literal(raw) {
        Ok(d) => @eval.Value::decimal(d)
        Err(msg) => @eval.bottom_err(InvalidOp, msg)
      }
    Unary(Minus, inner, _) =>
      match inner {
        Int(raw, _) =>
          match @eval.parse_int_literal(raw) {
            Ok(n) => Int(-n)
            Err(msg) => @eval.bottom_err(InvalidOp, msg)
          }
        Float(raw, _) =>
          match @eval.parse_decimal_literal(raw) {
            Ok(d) => @eval.Value::decimal(d.neg())
            Err(msg) => @eval.bottom_err(InvalidOp, msg)
          }
        _ =>
          @eval.bottom_err(SyntaxError, "unexpected unary expression in JSON")
      }
    List(elems, _, _, _) => {
      let values : Array[@eval.Value] = []
      for elem in elems {
        match elem {
          Expr(e) => {
            let v = enc_json_expr_to_value(e, budget)
            match v {
              Bottom(errs) =>
                match @eval.first_resource_limit_error(errs) {
                  Some(rl) => {
                    budget.leave_depth()
                    return Bottom([rl])
                  }
                  None => ()
                }
              _ => ()
            }
            values.push(v)
          }
          _ => {
            budget.leave_depth()
            return @eval.bottom_err(
              SyntaxError,
              "unexpected list element in JSON",
            )
          }
        }
      }
      List({ elems: values, tail: None, })
    }
    Struct(decls, _) => {
      let fields : Array[@eval.StructField] = []
      let index_by_key : Map[String, Int32] = Map([])
      for decl in decls {
        match decl {
          Field(labels, val_expr, _, _) if labels.length() == 1 => {
            let key = match labels[0].label {
              StringLit(k, _) => k
              _ => {
                budget.leave_depth()
                return @eval.bottom_err(
                  SyntaxError,
                  "unexpected object key in JSON",
                )
              }
            }
            let v = enc_json_expr_to_value(val_expr, budget)
            match v {
              Bottom(errs) =>
                match @eval.first_resource_limit_error(errs) {
                  Some(rl) => {
                    budget.leave_depth()
                    return Bottom([rl])
                  }
                  None => ()
                }
              _ => ()
            }
            match index_by_key.get(key) {
              Some(idx) => {
                let unified = @eval.unify(fields[idx].value, v, budget)
                match unified {
                  Bottom(errs) =>
                    match @eval.first_resource_limit_error(errs) {
                      Some(rl) => {
                        budget.leave_depth()
                        return Bottom([rl])
                      }
                      None => ()
                    }
                  _ => ()
                }
                fields[idx] = { ..fields[idx], value: unified, }
              }
              None => {
                index_by_key[key] = fields.length()
                fields.push({
                  name: key,
                  kind: Regular,
                  constraint: Normal,
                  value: v,
                })
              }
            }
          }
          _ => {
            budget.leave_depth()
            return @eval.bottom_err(
              SyntaxError,
              "unexpected declaration in JSON object",
            )
          }
        }
      }
      Struct(@eval.StructValue::normalized(fields, [], [], false))
    }
    _ => @eval.bottom_err(SyntaxError, "unexpected expression in JSON")
  }
  budget.leave_depth()
  res
}

///|
fn enc_check_output_len_i64(
  out_len : Int64,
  budget : @eval.EvalBudget,
) -> Result[Unit, Array[@eval.CueError]] {
  let limit = budget.limits().max_output_bytes
  if out_len > limit.to_int64() {
    Err([
      @eval.CueError::new(
        ResourceLimit,
        "output byte length \{out_len} exceeds max_output_bytes (\{limit})",
      ),
    ])
  } else {
    Ok(())
  }
}

///|
fn enc_b64_char(v : Int32) -> Char {
  if v < 26 {
    Int32::unsafe_to_char(65 + v)
  } else if v < 52 {
    Int32::unsafe_to_char(97 + (v - 26))
  } else if v < 62 {
    Int32::unsafe_to_char(48 + (v - 52))
  } else if v == 62 {
    '+'
  } else {
    '/'
  }
}

///|
fn enc_b64_val(code : Int32) -> Int32 {
  if code >= 65 && code <= 90 {
    code - 65
  } else if code >= 97 && code <= 122 {
    code - 97 + 26
  } else if code >= 48 && code <= 57 {
    code - 48 + 52
  } else if code == 43 {
    62
  } else if code == 47 {
    63
  } else {
    -1
  }
}

///|
fn enc_base64_encode_bytes(
  data : Array[Byte],
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let n = data.length()
  let out_len = (n.to_int64() + 2L) / 3L * 4L
  match enc_check_output_len_i64(out_len, budget) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let buf = StringBuilder()
  let mut i = 0
  while i < n {
    let b0 = data[i].to_int()
    let rem = n - i
    if rem >= 3 {
      let b1 = data[i + 1].to_int()
      let b2 = data[i + 2].to_int()
      buf.write_char(enc_b64_char(b0 >> 2))
      buf.write_char(enc_b64_char(((b0 & 0x03) << 4) | (b1 >> 4)))
      buf.write_char(enc_b64_char(((b1 & 0x0F) << 2) | (b2 >> 6)))
      buf.write_char(enc_b64_char(b2 & 0x3F))
      i += 3
    } else if rem == 2 {
      let b1 = data[i + 1].to_int()
      buf.write_char(enc_b64_char(b0 >> 2))
      buf.write_char(enc_b64_char(((b0 & 0x03) << 4) | (b1 >> 4)))
      buf.write_char(enc_b64_char((b1 & 0x0F) << 2))
      buf.write_char('=')
      i += 2
    } else {
      buf.write_char(enc_b64_char(b0 >> 2))
      buf.write_char(enc_b64_char((b0 & 0x03) << 4))
      buf.write_char('=')
      buf.write_char('=')
      i += 1
    }
  }
  Ok(buf.to_string())
}

///|
fn enc_base64_decode_string(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Bytes, Array[@eval.CueError]] {
  let len = s.length()
  if len == 0 {
    return Ok(Bytes::from_array([]))
  }
  if len % 4 != 0 {
    return Err([
      @eval.CueError::new(
        InvalidArg,
        "encoding/base64.Decode: invalid base64 length",
      ),
    ])
  }
  let last = s.code_unit_at(len - 1).to_int()
  let prev = s.code_unit_at(len - 2).to_int()
  let pad = if last == 61 { if prev == 61 { 2 } else { 1 } } else { 0 }
  let out_len = len.to_int64() / 4L * 3L - pad.to_int64()
  match enc_check_output_len_i64(out_len, budget) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < len {
    let is_last = i + 4 == len
    let c0 = s.code_unit_at(i).to_int()
    let c1 = s.code_unit_at(i + 1).to_int()
    let c2 = s.code_unit_at(i + 2).to_int()
    let c3 = s.code_unit_at(i + 3).to_int()
    let v0 = enc_b64_val(c0)
    let v1 = enc_b64_val(c1)
    if v0 < 0 || v1 < 0 {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "encoding/base64.Decode: invalid base64 character",
        ),
      ])
    }
    if is_last && pad == 2 {
      if (v1 & 0x0F) != 0 {
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "encoding/base64.Decode: non-zero unused padding bits",
          ),
        ])
      }
      out.push(((v0 << 2) | (v1 >> 4)).to_byte())
    } else if is_last && pad == 1 {
      let v2 = enc_b64_val(c2)
      if v2 < 0 {
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "encoding/base64.Decode: invalid base64 character",
          ),
        ])
      }
      if (v2 & 0x03) != 0 {
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "encoding/base64.Decode: non-zero unused padding bits",
          ),
        ])
      }
      out.push(((v0 << 2) | (v1 >> 4)).to_byte())
      out.push((((v1 & 0x0F) << 4) | (v2 >> 2)).to_byte())
    } else {
      let v2 = enc_b64_val(c2)
      let v3 = enc_b64_val(c3)
      if v2 < 0 || v3 < 0 {
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "encoding/base64.Decode: invalid base64 character",
          ),
        ])
      }
      out.push(((v0 << 2) | (v1 >> 4)).to_byte())
      out.push((((v1 & 0x0F) << 4) | (v2 >> 2)).to_byte())
      out.push((((v2 & 0x03) << 6) | v3).to_byte())
    }
    i += 4
  }
  Ok(Bytes::from_array(out))
}

///|
fn enc_hex_digit_char(n : Int32) -> Char {
  if n < 10 {
    Int32::unsafe_to_char(48 + n)
  } else {
    Int32::unsafe_to_char(97 + (n - 10))
  }
}

///|
fn enc_hex_digit_val(code : Int32) -> Int32 {
  if code >= 48 && code <= 57 {
    code - 48
  } else if code >= 97 && code <= 102 {
    code - 97 + 10
  } else if code >= 65 && code <= 70 {
    code - 65 + 10
  } else {
    -1
  }
}

///|
fn enc_hex_encode_bytes(
  data : Array[Byte],
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let n = data.length()
  match enc_check_output_len_i64(n.to_int64() * 2L, budget) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let buf = StringBuilder()
  for b in data {
    let v = b.to_int()
    buf.write_char(enc_hex_digit_char((v >> 4) & 0x0F))
    buf.write_char(enc_hex_digit_char(v & 0x0F))
  }
  Ok(buf.to_string())
}

///|
fn enc_hex_decode_string(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Bytes, Array[@eval.CueError]] {
  let len = s.length()
  if len % 2 != 0 {
    return Err([
      @eval.CueError::new(
        InvalidArg,
        "encoding/hex.Decode: odd length hex string",
      ),
    ])
  }
  match enc_check_output_len_i64((len / 2).to_int64(), budget) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let out : Array[Byte] = []
  let mut i = 0
  while i < len {
    let hi = enc_hex_digit_val(s.code_unit_at(i).to_int())
    let lo = enc_hex_digit_val(s.code_unit_at(i + 1).to_int())
    if hi < 0 || lo < 0 {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "encoding/hex.Decode: invalid hex character",
        ),
      ])
    }
    out.push(((hi << 4) | lo).to_byte())
    i += 2
  }
  Ok(Bytes::from_array(out))
}

///|
fn enc_validate_json_text(
  text : String,
  schema : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[Unit, Array[@eval.CueError]] {
  let expr = match @codec.validate_strict_json_with_budget(text, budget) {
    Ok(e) => e
    Err(errs) => return Err(errs)
  }
  let parsed = enc_json_expr_to_value(expr, budget)
  match parsed {
    Bottom(errs) => return Err(@eval.normalize_bottom_errors(errs))
    _ => ()
  }
  let unified = @eval.unify(schema, parsed, budget)
  match @codec.check_concrete_with_budget(unified, budget, validator?) {
    Ok(_) => Ok(())
    Err(errs) => Err(errs)
  }
}

///|
fn enc_validate_yaml_text(
  text : String,
  schema : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[Unit, Array[@eval.CueError]] {
  let parsed = match @codec.parse_yaml_value_with_budget(text, budget) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  let unified = @eval.unify(schema, parsed, budget)
  match @codec.check_concrete_with_budget(unified, budget, validator?) {
    Ok(_) => Ok(())
    Err(errs) => Err(errs)
  }
}

///|
fn enc_eval_json_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> @eval.Value? {
  match fn_name {
    "Marshal" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.Marshal expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match @codec.export_json_value_with_budget(args[0], budget, validator?) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Unmarshal" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.Unmarshal expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let text = match
        enc_expect_text("encoding/json.Unmarshal", args[0], budget, validator?) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @codec.validate_strict_json_with_budget(text, budget) {
        Ok(expr) => Some(enc_json_expr_to_value(expr, budget))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Validate" =>
      if args.length() == 1 {
        match args[0] {
          Bottom(errs) =>
            match @eval.first_resource_limit_error(errs) {
              Some(rl) => return Some(Bottom([rl]))
              None => ()
            }
          _ => ()
        }
        Some(
          @eval.make_constrained(
            enc_string_or_bytes_domain(budget),
            [Builtin("encoding/json", "Validate", [args[0]])],
            budget,
          ),
        )
      } else if args.length() == 2 {
        let text = match
          enc_expect_text("encoding/json.Validate", args[0], budget, validator?) {
          Ok(s) => s
          Err(errs) => return Some(Bottom(errs))
        }
        match enc_validate_json_text(text, args[1], budget, validator?) {
          Ok(_) => Some(Bool(true))
          Err(errs) => Some(Bottom(errs))
        }
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.Validate expects 1 or 2 arguments, got \{args.length()}",
          ),
        )
      }
    "Indent" => {
      if args.length() != 3 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.Indent expects 3 arguments, got \{args.length()}",
          ),
        )
      }
      let src = match
        enc_expect_text("encoding/json.Indent", args[0], budget, validator?) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let prefix = match
        enc_expect_string("encoding/json.Indent", args[1], budget, validator?) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let indent = match
        enc_expect_string("encoding/json.Indent", args[2], budget, validator?) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @codec.indent_json_with_budget(src, prefix, indent, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    _ => None
  }
}

///|
fn enc_eval_yaml_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> @eval.Value? {
  match fn_name {
    "Marshal" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/yaml.Marshal expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match @codec.export_yaml_value_with_budget(args[0], budget, validator?) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Unmarshal" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/yaml.Unmarshal expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let text = match
        enc_expect_text("encoding/yaml.Unmarshal", args[0], budget, validator?) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @codec.parse_yaml_value_with_budget(text, budget) {
        Ok(v) => Some(v)
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Validate" =>
      if args.length() == 1 {
        match args[0] {
          Bottom(errs) =>
            match @eval.first_resource_limit_error(errs) {
              Some(rl) => return Some(Bottom([rl]))
              None => ()
            }
          _ => ()
        }
        Some(
          @eval.make_constrained(
            enc_string_or_bytes_domain(budget),
            [Builtin("encoding/yaml", "Validate", [args[0]])],
            budget,
          ),
        )
      } else if args.length() == 2 {
        let text = match
          enc_expect_text("encoding/yaml.Validate", args[0], budget, validator?) {
          Ok(s) => s
          Err(errs) => return Some(Bottom(errs))
        }
        match enc_validate_yaml_text(text, args[1], budget, validator?) {
          Ok(_) => Some(Bool(true))
          Err(errs) => Some(Bottom(errs))
        }
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/yaml.Validate expects 1 or 2 arguments, got \{args.length()}",
          ),
        )
      }
    _ => None
  }
}

///|
/// Evaluates a call to a builtin function in `encoding/json`, `encoding/yaml`,
/// `encoding/base64`, or `encoding/hex`.
pub fn eval_encoding_call(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let eff_validator = validator.unwrap_or(validate_builtin)
  match pkg {
    "encoding/json" =>
      enc_eval_json_call(fn_name, args, budget, validator=eff_validator)
    "encoding/yaml" =>
      enc_eval_yaml_call(fn_name, args, budget, validator=eff_validator)
    "encoding/base64" =>
      match fn_name {
        "Encode" => {
          if args.length() != 2 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/base64.Encode expects 2 arguments, got \{args.length()}",
              ),
            )
          }
          match
            enc_expect_null_encoding(
              "encoding/base64.Encode",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Err(errs) => return Some(Bottom(errs))
            Ok(_) => ()
          }
          let (resolved, byte_len) = match
            enc_expect_bytes_input_len(
              "encoding/base64.Encode",
              args[1],
              budget,
              validator=eff_validator,
            ) {
            Ok(pair) => pair
            Err(errs) => return Some(Bottom(errs))
          }
          let out_len = (byte_len.to_int64() + 2L) / 3L * 4L
          match enc_check_output_len_i64(out_len, budget) {
            Err(errs) => return Some(Bottom(errs))
            Ok(_) => ()
          }
          match
            enc_base64_encode_bytes(enc_resolved_to_bytes(resolved), budget) {
            Ok(out) => Some(String(out))
            Err(errs) => Some(Bottom(errs))
          }
        }
        "Decode" => {
          if args.length() != 2 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/base64.Decode expects 2 arguments, got \{args.length()}",
              ),
            )
          }
          match
            enc_expect_null_encoding(
              "encoding/base64.Decode",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Err(errs) => return Some(Bottom(errs))
            Ok(_) => ()
          }
          let text = match
            enc_expect_string(
              "encoding/base64.Decode",
              args[1],
              budget,
              validator=eff_validator,
            ) {
            Ok(s) => s
            Err(errs) => return Some(Bottom(errs))
          }
          match enc_base64_decode_string(text, budget) {
            Ok(bs) => Some(Bytes(bs))
            Err(errs) => Some(Bottom(errs))
          }
        }
        _ => None
      }
    "encoding/hex" =>
      match fn_name {
        "Encode" => {
          if args.length() != 1 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/hex.Encode expects 1 argument, got \{args.length()}",
              ),
            )
          }
          let (resolved, byte_len) = match
            enc_expect_bytes_input_len(
              "encoding/hex.Encode",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Ok(pair) => pair
            Err(errs) => return Some(Bottom(errs))
          }
          match enc_check_output_len_i64(byte_len.to_int64() * 2L, budget) {
            Err(errs) => return Some(Bottom(errs))
            Ok(_) => ()
          }
          match enc_hex_encode_bytes(enc_resolved_to_bytes(resolved), budget) {
            Ok(out) => Some(String(out))
            Err(errs) => Some(Bottom(errs))
          }
        }
        "Decode" => {
          if args.length() != 1 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/hex.Decode expects 1 argument, got \{args.length()}",
              ),
            )
          }
          let text = match
            enc_expect_string(
              "encoding/hex.Decode",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Ok(s) => s
            Err(errs) => return Some(Bottom(errs))
          }
          match enc_hex_decode_string(text, budget) {
            Ok(bs) => Some(Bytes(bs))
            Err(errs) => Some(Bottom(errs))
          }
        }
        _ => None
      }
    _ => None
  }
}

///|
/// Validates a candidate value against a builtin validator from `encoding/json`
/// or `encoding/yaml`.
pub fn validate_encoding_builtin(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> @eval.BuiltinValidationResult {
  if fn_name != "Validate" || args.length() != 1 {
    return Unknown
  }
  if pkg != "encoding/json" && pkg != "encoding/yaml" {
    return Unknown
  }
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let eff_validator = validator.unwrap_or(validate_builtin)
  let resolved = match
    enc_resolve_scalar(candidate, budget, validator=eff_validator) {
    Ok(v) => v
    Err(errs) => return Fail(errs)
  }
  let text = match resolved {
    String(s) => s
    Bytes(bs) => {
      match budget.check_source_bytes(bs.length()) {
        Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      match enc_decode_utf8(bs) {
        Ok(s) => s
        Err(msg) =>
          return Fail([
            @eval.CueError::new(InvalidArg, "\{pkg}.Validate: \{msg}"),
          ])
      }
    }
    Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) => return Pending
    _ =>
      return Fail([
        @eval.CueError::new(
          TypeConflict,
          "\{pkg}.Validate expects string or bytes candidate",
        ),
      ])
  }
  let check_res = if pkg == "encoding/json" {
    enc_validate_json_text(text, args[0], budget, validator=eff_validator)
  } else {
    enc_validate_yaml_text(text, args[0], budget, validator=eff_validator)
  }
  match check_res {
    Ok(_) => Pass
    Err(errs) => Fail(errs)
  }
}
