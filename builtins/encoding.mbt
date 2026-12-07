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
fn enc_expect_int(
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
) -> Result[BigInt, Array[@eval.CueError]] {
  let resolved = match enc_resolve_scalar(val, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    Int(n) => Ok(n)
    Bottom(errs) => Err(errs)
    Top | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete integer argument",
        ),
      ])
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err([
            @eval.CueError::new(
              InvalidArg,
              "\{fn_label}: expected integer argument",
            ),
          ])
        Int | Number =>
          Err([
            @eval.CueError::new(
              Incomplete,
              "\{fn_label}: incomplete integer argument",
            ),
          ])
      }
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "\{fn_label}: expected integer argument",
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
fn enc_validate_yaml_partial_text(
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
  let unified = @eval.unify(schema, parsed, budget, validator?)
  let checked = @eval.validate_determined_constraints(
    unified,
    budget,
    validator?,
  )
  let errs = @eval.collect_errors(checked)
  if errs.is_empty() {
    Ok(())
  } else {
    match @eval.first_resource_limit_error(errs) {
      Some(rl) => Err([rl])
      None => Err(errs)
    }
  }
}

///|
fn enc_json_valid_arg(
  arg : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> @eval.Value {
  let resolved = match enc_resolve_scalar(arg, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Bottom(errs)
  }
  match resolved {
    String(s) =>
      match @codec.validate_strict_json_with_budget(s, budget) {
        Ok(_) => Bool(true)
        Err(errs) =>
          match @eval.first_resource_limit_error(errs) {
            Some(rl) => Bottom([rl])
            None => Bool(false)
          }
      }
    Bytes(bs) => {
      match budget.check_source_bytes(bs.length()) {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      match enc_decode_utf8(bs) {
        Err(_) => Bool(false)
        Ok(s) =>
          match @codec.validate_strict_json_with_budget(s, budget) {
            Ok(_) => Bool(true)
            Err(errs) =>
              match @eval.first_resource_limit_error(errs) {
                Some(rl) => Bottom([rl])
                None => Bool(false)
              }
          }
      }
    }
    Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
      @eval.bottom_err(
        Incomplete,
        "encoding/json.Valid: incomplete string or bytes argument",
      )
    _ =>
      @eval.bottom_err(
        InvalidArg,
        "encoding/json.Valid: expected string or bytes argument",
      )
  }
}

///|
fn enc_json_compact(
  src : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  match @codec.validate_strict_json_with_budget(src, budget) {
    Ok(_) => ()
    Err(errs) => return Err(errs)
  }
  let buf = StringBuilder()
  let mut out_bytes = 0L
  let mut in_string = false
  let mut escaped = false
  let mut idx = 0
  for ch in src {
    if idx % 64 == 0 {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
    }
    idx += 1
    if in_string {
      out_bytes += enc_utf8_char_byte_len(ch).to_int64()
      match enc_check_output_len_i64(out_bytes, budget) {
        Err(errs) => return Err(errs)
        Ok(_) => ()
      }
      buf.write_char(ch)
      if escaped {
        escaped = false
      } else if ch == '\\' {
        escaped = true
      } else if ch == '"' {
        in_string = false
      }
    } else if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      continue
    } else {
      out_bytes += enc_utf8_char_byte_len(ch).to_int64()
      match enc_check_output_len_i64(out_bytes, budget) {
        Err(errs) => return Err(errs)
        Ok(_) => ()
      }
      buf.write_char(ch)
      if ch == '"' {
        in_string = true
      }
    }
  }
  Ok(buf.to_string())
}

///|
fn enc_json_html_escape(
  src : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let buf = StringBuilder()
  let mut out_bytes = 0L
  let mut idx = 0
  for ch in src {
    if idx % 64 == 0 {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
    }
    idx += 1
    let esc : String? = match ch {
      '<' => Some("\\u003c")
      '>' => Some("\\u003e")
      '&' => Some("\\u0026")
      '\u{2028}' => Some("\\u2028")
      '\u{2029}' => Some("\\u2029")
      _ => None
    }
    match esc {
      Some(rep) => {
        out_bytes += 6L
        match enc_check_output_len_i64(out_bytes, budget) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
        buf.write_string(rep)
      }
      None => {
        out_bytes += enc_utf8_char_byte_len(ch).to_int64()
        match enc_check_output_len_i64(out_bytes, budget) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
        buf.write_char(ch)
      }
    }
  }
  Ok(buf.to_string())
}

///|
fn enc_chars_slice(chars : Array[Char], start : Int32, end : Int32) -> String {
  let sb = StringBuilder()
  let mut i = start
  while i < end {
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
fn enc_chars_match_word(
  chars : Array[Char],
  start : Int32,
  word : String,
) -> Bool {
  let wchars = word.to_array()
  let wlen = wchars.length()
  if start + wlen > chars.length() {
    return false
  }
  for k in 0..<wlen {
    if chars[start + k] != wchars[k] {
      return false
    }
  }
  true
}

///|
fn enc_is_json_ws_char(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r'
}

///|
fn enc_is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn enc_unmarshal_json_stream(
  text : String,
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let chars = text.to_array()
  let len = chars.length()
  let values : Array[@eval.Value] = []
  let mut i = 0
  while i < len {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    while i < len && enc_is_json_ws_char(chars[i]) {
      i += 1
    }
    if i >= len {
      break
    }
    let start = i
    let ch = chars[i]
    if ch == '{' || ch == '[' {
      let mut depth = 0
      let mut in_str = false
      let mut esc = false
      while i < len {
        if (i - start) % 64 == 0 && i > start {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
        }
        let c = chars[i]
        i += 1
        if in_str {
          if esc {
            esc = false
          } else if c == '\\' {
            esc = true
          } else if c == '"' {
            in_str = false
          }
        } else if c == '"' {
          in_str = true
        } else if c == '{' || c == '[' {
          depth += 1
        } else if c == '}' || c == ']' {
          depth -= 1
          if depth == 0 {
            break
          }
        }
      }
    } else if ch == '"' {
      i += 1
      let mut esc = false
      while i < len {
        if (i - start) % 64 == 0 {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
        }
        let c = chars[i]
        i += 1
        if esc {
          esc = false
        } else if c == '\\' {
          esc = true
        } else if c == '"' {
          break
        }
      }
    } else if enc_chars_match_word(chars, i, "true") {
      i += 4
    } else if enc_chars_match_word(chars, i, "false") {
      i += 5
    } else if enc_chars_match_word(chars, i, "null") {
      i += 4
    } else if ch == '-' || enc_is_ascii_digit(ch) {
      if chars[i] == '-' {
        i += 1
      }
      if i < len && chars[i] == '0' {
        i += 1
      } else if i < len && chars[i] >= '1' && chars[i] <= '9' {
        while i < len && enc_is_ascii_digit(chars[i]) {
          i += 1
        }
      }
      if i < len && chars[i] == '.' {
        i += 1
        while i < len && enc_is_ascii_digit(chars[i]) {
          i += 1
        }
      }
      if i < len && (chars[i] == 'e' || chars[i] == 'E') {
        i += 1
        if i < len && (chars[i] == '+' || chars[i] == '-') {
          i += 1
        }
        while i < len && enc_is_ascii_digit(chars[i]) {
          i += 1
        }
      }
    } else {
      while i < len && !enc_is_json_ws_char(chars[i]) {
        i += 1
      }
    }
    let chunk = enc_chars_slice(chars, start, i)
    let expr = match @codec.validate_strict_json_with_budget(chunk, budget) {
      Ok(e) => e
      Err(errs) => return Err(errs)
    }
    let val = enc_json_expr_to_value(expr, budget)
    match val {
      Bottom(errs) => return Err(@eval.normalize_bottom_errors(errs))
      _ => values.push(val)
    }
  }
  Ok(List({ elems: values, tail: None, }))
}

///|
fn enc_is_yaml_doc_marker_line(
  chars : Array[Char],
  start : Int32,
  content_end : Int32,
  marker : Char,
) -> Bool {
  if content_end - start < 3 {
    return false
  }
  if chars[start] != marker ||
    chars[start + 1] != marker ||
    chars[start + 2] != marker {
    return false
  }
  if content_end - start == 3 {
    true
  } else {
    let next = chars[start + 3]
    next == ' ' || next == '\t'
  }
}

///|
fn enc_is_yaml_blank_or_comment_line(
  chars : Array[Char],
  start : Int32,
  content_end : Int32,
) -> Bool {
  let mut i = start
  while i < content_end && (chars[i] == ' ' || chars[i] == '\t') {
    i += 1
  }
  i >= content_end || chars[i] == '#'
}

///|
fn enc_line_starts_yaml_block_scalar(
  chars : Array[Char],
  start : Int32,
  content_end : Int32,
) -> (Bool, Int32) {
  let mut indent = 0
  let mut i = start
  while i < content_end && chars[i] == ' ' {
    indent += 1
    i += 1
  }
  let mut in_sq = false
  let mut in_dq = false
  let mut dq_esc = false
  let mut last_non_ws : Char? = None
  let mut prev_ch : Char? = None
  while i < content_end {
    let ch = chars[i]
    if in_sq {
      if ch == '\'' {
        if i + 1 < content_end && chars[i + 1] == '\'' {
          i += 2
          continue
        }
        in_sq = false
      }
      prev_ch = Some(ch)
      i += 1
      continue
    }
    if in_dq {
      if dq_esc {
        dq_esc = false
      } else if ch == '\\' {
        dq_esc = true
      } else if ch == '"' {
        in_dq = false
      }
      prev_ch = Some(ch)
      i += 1
      continue
    }
    if ch == '#' {
      match prev_ch {
        None | Some(' ') | Some('\t') => break
        _ => ()
      }
    }
    if ch == '\'' {
      in_sq = true
      last_non_ws = Some(ch)
    } else if ch == '"' {
      in_dq = true
      last_non_ws = Some(ch)
    } else if ch == '|' || ch == '>' {
      let at_token_boundary = match prev_ch {
        None | Some(' ') | Some('\t') | Some(':') | Some('-') => true
        _ => false
      }
      if at_token_boundary {
        // Check if remaining non-comment chars on the line are only valid block header modifiers
        let mut j = i + 1
        let mut valid_hdr = true
        while j < content_end {
          let hc = chars[j]
          if hc == ' ' || hc == '\t' {
            j += 1
          } else if hc == '#' {
            break
          } else if hc == '+' || hc == '-' || (hc >= '1' && hc <= '9') {
            j += 1
          } else {
            valid_hdr = false
            break
          }
        }
        if valid_hdr {
          return (true, indent)
        }
      }
      last_non_ws = Some(ch)
    } else if ch != ' ' && ch != '\t' {
      last_non_ws = Some(ch)
    }
    prev_ch = Some(ch)
    i += 1
  }
  ignore(last_non_ws)
  (false, indent)
}

///|
fn enc_update_yaml_quote_state(
  chars : Array[Char],
  start : Int32,
  content_end : Int32,
  quote_state : Char?,
) -> Char? {
  let mut q = quote_state
  let mut i = start
  let mut dq_esc = false
  let mut prev_ch : Char? = None
  while i < content_end {
    let ch = chars[i]
    match q {
      Some('\'') =>
        if ch == '\'' {
          if i + 1 < content_end && chars[i + 1] == '\'' {
            i += 2
            prev_ch = Some('\'')
            continue
          } else {
            q = None
          }
        }
      Some('"') =>
        if dq_esc {
          dq_esc = false
        } else if ch == '\\' {
          dq_esc = true
        } else if ch == '"' {
          q = None
        }
      _ => {
        if ch == '#' {
          match prev_ch {
            None | Some(' ') | Some('\t') => break
            _ => ()
          }
        }
        if ch == '\'' {
          q = Some('\'')
        } else if ch == '"' {
          q = Some('"')
        }
      }
    }
    prev_ch = Some(ch)
    i += 1
  }
  q
}

///|
fn enc_split_yaml_stream(
  text : String,
  budget : @eval.EvalBudget,
) -> Result[Array[String], Array[@eval.CueError]] {
  let chars : Array[Char] = []
  let mut first = true
  for ch in text {
    if first && ch == '\u{FEFF}' {
      first = false
      continue
    }
    first = false
    chars.push(ch)
  }
  let len = chars.length()
  let docs : Array[String] = []
  let cur_doc = StringBuilder()
  let mut doc_started = false
  let mut after_doc_end = false
  let mut quote_state : Char? = None
  let mut in_block = false
  let mut block_parent_indent = 0
  let mut block_content_indent : Int32? = None
  let mut idx = 0
  while idx < len {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let line_start = idx
    while idx < len && chars[idx] != '\n' && chars[idx] != '\r' {
      idx += 1
    }
    let content_end = idx
    if idx < len && chars[idx] == '\r' {
      idx += 1
    }
    if idx < len && chars[idx] == '\n' {
      idx += 1
    }
    let line_end = idx
    let line_str = enc_chars_slice(chars, line_start, line_end)
    let is_doc_start = enc_is_yaml_doc_marker_line(
      chars, line_start, content_end, '-',
    )
    let is_doc_end = enc_is_yaml_doc_marker_line(
      chars, line_start, content_end, '.',
    )
    if in_block {
      if is_doc_start || is_doc_end {
        in_block = false
        block_content_indent = None
      } else {
        let mut spaces = 0
        let mut j = line_start
        while j < content_end && chars[j] == ' ' {
          spaces += 1
          j += 1
        }
        if j >= content_end {
          cur_doc.write_string(line_str)
          continue
        }
        match block_content_indent {
          None =>
            if spaces > block_parent_indent {
              block_content_indent = Some(spaces)
              cur_doc.write_string(line_str)
              continue
            } else {
              in_block = false
              block_content_indent = None
            }
          Some(bci) =>
            if spaces >= bci {
              cur_doc.write_string(line_str)
              continue
            } else {
              in_block = false
              block_content_indent = None
            }
        }
      }
    }
    if quote_state is None && is_doc_start {
      if after_doc_end {
        after_doc_end = false
        doc_started = true
        cur_doc.reset()
        cur_doc.write_string(line_str)
      } else if doc_started {
        docs.push(cur_doc.to_string())
        cur_doc.reset()
        doc_started = true
        cur_doc.write_string(line_str)
      } else {
        doc_started = true
        cur_doc.write_string(line_str)
      }
      // Check if inline block scalar starts after `---`
      let (starts_blk, p_ind) = enc_line_starts_yaml_block_scalar(
        chars,
        line_start + 3,
        content_end,
      )
      if starts_blk {
        in_block = true
        block_parent_indent = p_ind
        block_content_indent = None
      } else {
        quote_state = enc_update_yaml_quote_state(
          chars,
          line_start + 3,
          content_end,
          quote_state,
        )
      }
    } else if quote_state is None && is_doc_end {
      if after_doc_end || !doc_started {
        return Err([
          @eval.CueError::new(
            SyntaxError,
            "encoding/yaml.UnmarshalStream: did not find expected node content",
          ),
        ])
      }
      cur_doc.write_string(line_str)
      docs.push(cur_doc.to_string())
      cur_doc.reset()
      doc_started = false
      after_doc_end = true
    } else if quote_state is None &&
      enc_is_yaml_blank_or_comment_line(chars, line_start, content_end) {
      if !after_doc_end {
        cur_doc.write_string(line_str)
      }
    } else {
      if after_doc_end {
        return Err([
          @eval.CueError::new(
            SyntaxError,
            "encoding/yaml.UnmarshalStream: did not find expected <document start>",
          ),
        ])
      }
      doc_started = true
      cur_doc.write_string(line_str)
      if quote_state is None {
        let (starts_blk, p_ind) = enc_line_starts_yaml_block_scalar(
          chars, line_start, content_end,
        )
        if starts_blk {
          in_block = true
          block_parent_indent = p_ind
          block_content_indent = None
        } else {
          quote_state = enc_update_yaml_quote_state(
            chars, line_start, content_end, quote_state,
          )
        }
      } else {
        quote_state = enc_update_yaml_quote_state(
          chars, line_start, content_end, quote_state,
        )
      }
    }
  }
  if doc_started || docs.is_empty() {
    docs.push(cur_doc.to_string())
  }
  Ok(docs)
}

///|
fn enc_unmarshal_yaml_stream(
  text : String,
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  match budget.check_source_bytes(enc_utf8_string_byte_len(text)) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let docs = match enc_split_yaml_stream(text, budget) {
    Ok(ds) => ds
    Err(errs) => return Err(errs)
  }
  let values : Array[@eval.Value] = []
  for doc in docs {
    match @codec.parse_yaml_value_with_budget(doc, budget) {
      Ok(v) => values.push(v)
      Err(errs) => return Err(errs)
    }
  }
  Ok(List({ elems: values, tail: None, }))
}

///|
fn enc_hex_dump_bytes(
  data : Array[Byte],
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let len = data.length()
  if len == 0 {
    return Ok("")
  }
  let buf = StringBuilder()
  let mut out_bytes = 0L
  let mut off = 0
  while off < len {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let rem = len - off
    let chunk = if rem < 16 { rem } else { 16 }
    // 8 hex digits offset + 2 spaces + 50 hex columns + '|' + chunk + "|\n"
    let line_bytes = (63 + chunk).to_int64()
    out_bytes += line_bytes
    match enc_check_output_len_i64(out_bytes, budget) {
      Err(errs) => return Err(errs)
      Ok(_) => ()
    }
    for shift_i in 0..<8 {
      let shift = (7 - shift_i) * 4
      buf.write_char(enc_hex_digit_char((off >> shift) & 0x0F))
    }
    buf.write_string("  ")
    for j in 0..<16 {
      if j < chunk {
        let v = data[off + j].to_int()
        buf.write_char(enc_hex_digit_char((v >> 4) & 0x0F))
        buf.write_char(enc_hex_digit_char(v & 0x0F))
        buf.write_char(' ')
      } else {
        buf.write_string("   ")
      }
      if j == 7 {
        buf.write_char(' ')
      }
    }
    buf.write_string(" |")
    for j in 0..<chunk {
      let v = data[off + j].to_int()
      if v >= 0x20 && v <= 0x7E {
        buf.write_char(Int32::unsafe_to_char(v))
      } else {
        buf.write_char('.')
      }
    }
    buf.write_string("|\n")
    off += 16
  }
  Ok(buf.to_string())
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
    "Valid" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.Valid expects 1 argument, got \{args.length()}",
          ),
        )
      }
      Some(enc_json_valid_arg(args[0], budget, validator?))
    }
    "Compact" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.Compact expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let src = match
        enc_expect_text("encoding/json.Compact", args[0], budget, validator?) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match enc_json_compact(src, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "HTMLEscape" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.HTMLEscape expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let src = match
        enc_expect_text("encoding/json.HTMLEscape", args[0], budget, validator?) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match enc_json_html_escape(src, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "MarshalStream" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.MarshalStream expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let resolved = match enc_resolve_scalar(args[0], budget, validator?) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match resolved {
        List(l) => {
          match l.tail {
            Some(Bottom(errs)) =>
              return Some(Bottom(@eval.normalize_bottom_errors(errs)))
            _ => ()
          }
          let buf = StringBuilder()
          let mut out_bytes = 0L
          for elem in l.elems {
            let chunk = match
              @codec.export_json_value_with_budget(elem, budget, validator?) {
              Ok(s) => s
              Err(errs) => return Some(Bottom(errs))
            }
            out_bytes += enc_utf8_string_byte_len(chunk).to_int64() + 1L
            match enc_check_output_len_i64(out_bytes, budget) {
              Err(errs) => return Some(Bottom(errs))
              Ok(_) => ()
            }
            buf.write_string(chunk)
            buf.write_char('\n')
          }
          Some(String(buf.to_string()))
        }
        Top | Disjunction(_) =>
          Some(
            @eval.bottom_err(
              Incomplete,
              "encoding/json.MarshalStream: incomplete list argument",
            ),
          )
        _ =>
          Some(
            @eval.bottom_err(
              InvalidArg,
              "encoding/json.MarshalStream: expected list argument",
            ),
          )
      }
    }
    "UnmarshalStream" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/json.UnmarshalStream expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let text = match
        enc_expect_text(
          "encoding/json.UnmarshalStream",
          args[0],
          budget,
          validator?,
        ) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match enc_unmarshal_json_stream(text, budget) {
        Ok(v) => Some(v)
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
    "ValidatePartial" =>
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
            [Builtin("encoding/yaml", "ValidatePartial", [args[0]])],
            budget,
          ),
        )
      } else if args.length() == 2 {
        let text = match
          enc_expect_text(
            "encoding/yaml.ValidatePartial",
            args[0],
            budget,
            validator?,
          ) {
          Ok(s) => s
          Err(errs) => return Some(Bottom(errs))
        }
        match
          enc_validate_yaml_partial_text(text, args[1], budget, validator?) {
          Ok(_) => Some(Bool(true))
          Err(errs) => Some(Bottom(errs))
        }
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/yaml.ValidatePartial expects 1 or 2 arguments, got \{args.length()}",
          ),
        )
      }
    "MarshalStream" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/yaml.MarshalStream expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let resolved = match enc_resolve_scalar(args[0], budget, validator?) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match resolved {
        List(l) => {
          match l.tail {
            Some(Bottom(errs)) =>
              return Some(Bottom(@eval.normalize_bottom_errors(errs)))
            _ => ()
          }
          let buf = StringBuilder()
          let mut out_bytes = 0L
          for i, elem in l.elems {
            if i > 0 {
              out_bytes += 4L
              match enc_check_output_len_i64(out_bytes, budget) {
                Err(errs) => return Some(Bottom(errs))
                Ok(_) => ()
              }
              buf.write_string("---\n")
            }
            let chunk = match
              @codec.export_yaml_value_with_budget(elem, budget, validator?) {
              Ok(s) => s
              Err(errs) => return Some(Bottom(errs))
            }
            let trailing_nl = if chunk.has_suffix("\n") { 0L } else { 1L }
            out_bytes += enc_utf8_string_byte_len(chunk).to_int64() +
              trailing_nl
            match enc_check_output_len_i64(out_bytes, budget) {
              Err(errs) => return Some(Bottom(errs))
              Ok(_) => ()
            }
            buf.write_string(chunk)
            if trailing_nl > 0L {
              buf.write_char('\n')
            }
          }
          Some(String(buf.to_string()))
        }
        Top | Disjunction(_) =>
          Some(
            @eval.bottom_err(
              Incomplete,
              "encoding/yaml.MarshalStream: incomplete list argument",
            ),
          )
        _ =>
          Some(
            @eval.bottom_err(
              InvalidArg,
              "encoding/yaml.MarshalStream: expected list argument",
            ),
          )
      }
    }
    "UnmarshalStream" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/yaml.UnmarshalStream expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let text = match
        enc_expect_text(
          "encoding/yaml.UnmarshalStream",
          args[0],
          budget,
          validator?,
        ) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match enc_unmarshal_yaml_stream(text, budget) {
        Ok(v) => Some(v)
        Err(errs) => Some(Bottom(errs))
      }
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
        "EncodedLen" => {
          if args.length() != 2 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/base64.EncodedLen expects 2 arguments, got \{args.length()}",
              ),
            )
          }
          match
            enc_expect_null_encoding(
              "encoding/base64.EncodedLen",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Err(errs) => return Some(Bottom(errs))
            Ok(_) => ()
          }
          let n = match
            enc_expect_int(
              "encoding/base64.EncodedLen",
              args[1],
              budget,
              validator=eff_validator,
            ) {
            Ok(v) => v
            Err(errs) => return Some(Bottom(errs))
          }
          let out = (n + 2N) / 3N * 4N
          match mth_check_bigint_output_bytes(out, budget) {
            Some(err) => Some(err)
            None => Some(@eval.Value::Int(out))
          }
        }
        "DecodedLen" => {
          if args.length() != 2 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/base64.DecodedLen expects 2 arguments, got \{args.length()}",
              ),
            )
          }
          match
            enc_expect_null_encoding(
              "encoding/base64.DecodedLen",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Err(errs) => return Some(Bottom(errs))
            Ok(_) => ()
          }
          let n = match
            enc_expect_int(
              "encoding/base64.DecodedLen",
              args[1],
              budget,
              validator=eff_validator,
            ) {
            Ok(v) => v
            Err(errs) => return Some(Bottom(errs))
          }
          let out = n / 4N * 3N
          match mth_check_bigint_output_bytes(out, budget) {
            Some(err) => Some(err)
            None => Some(@eval.Value::Int(out))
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
        "EncodedLen" => {
          if args.length() != 1 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/hex.EncodedLen expects 1 argument, got \{args.length()}",
              ),
            )
          }
          let n = match
            enc_expect_int(
              "encoding/hex.EncodedLen",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Ok(v) => v
            Err(errs) => return Some(Bottom(errs))
          }
          let out = n * 2N
          match mth_check_bigint_output_bytes(out, budget) {
            Some(err) => Some(err)
            None => Some(@eval.Value::Int(out))
          }
        }
        "DecodedLen" => {
          if args.length() != 1 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/hex.DecodedLen expects 1 argument, got \{args.length()}",
              ),
            )
          }
          let n = match
            enc_expect_int(
              "encoding/hex.DecodedLen",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Ok(v) => v
            Err(errs) => return Some(Bottom(errs))
          }
          let out = n / 2N
          match mth_check_bigint_output_bytes(out, budget) {
            Some(err) => Some(err)
            None => Some(@eval.Value::Int(out))
          }
        }
        "Dump" => {
          if args.length() != 1 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "encoding/hex.Dump expects 1 argument, got \{args.length()}",
              ),
            )
          }
          let (resolved, byte_len) = match
            enc_expect_bytes_input_len(
              "encoding/hex.Dump",
              args[0],
              budget,
              validator=eff_validator,
            ) {
            Ok(pair) => pair
            Err(errs) => return Some(Bottom(errs))
          }
          match budget.check_source_bytes(byte_len) {
            Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          match enc_hex_dump_bytes(enc_resolved_to_bytes(resolved), budget) {
            Ok(out) => Some(String(out))
            Err(errs) => Some(Bottom(errs))
          }
        }
        _ => None
      }
    _ => None
  }
}

///|
#warnings("-unused_value")
fn eval_encoding_value(
  pkg : String,
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match (pkg, member_name) {
    ("encoding/json", "Valid") =>
      Some(
        @eval.make_constrained(
          enc_string_or_bytes_domain(budget),
          [Builtin("encoding/json", "Valid", [])],
          budget,
        ),
      )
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
  let is_json_valid = pkg == "encoding/json" &&
    fn_name == "Valid" &&
    args.is_empty()
  let is_json_validate = pkg == "encoding/json" &&
    fn_name == "Validate" &&
    args.length() == 1
  let is_yaml_validate = pkg == "encoding/yaml" &&
    (fn_name == "Validate" || fn_name == "ValidatePartial") &&
    args.length() == 1
  if !is_json_valid && !is_json_validate && !is_yaml_validate {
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
          if is_json_valid {
            return Fail([
              @eval.CueError::new(
                ValueConflict,
                "invalid value (does not satisfy encoding/json.Valid): \{msg}",
              ),
            ])
          } else {
            return Fail([
              @eval.CueError::new(InvalidArg, "\{pkg}.\{fn_name}: \{msg}"),
            ])
          }
      }
    }
    Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) => return Pending
    _ =>
      return Fail([
        @eval.CueError::new(
          TypeConflict,
          "\{pkg}.\{fn_name} expects string or bytes candidate",
        ),
      ])
  }
  if is_json_valid {
    match @codec.validate_strict_json_with_budget(text, budget) {
      Ok(_) => Pass
      Err(errs) =>
        match @eval.first_resource_limit_error(errs) {
          Some(rl) => Fail([rl])
          None =>
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "invalid value \"\{text}\" (does not satisfy encoding/json.Valid)",
              ),
            ])
        }
    }
  } else {
    let check_res = if pkg == "encoding/json" {
      enc_validate_json_text(text, args[0], budget, validator=eff_validator)
    } else if fn_name == "Validate" {
      enc_validate_yaml_text(text, args[0], budget, validator=eff_validator)
    } else {
      enc_validate_yaml_partial_text(
        text,
        args[0],
        budget,
        validator=eff_validator,
      )
    }
    match check_res {
      Ok(_) => Pass
      Err(errs) => Fail(errs)
    }
  }
}
