///|
fn scv_unwrap_constrained(val : @eval.Value) -> @eval.Value {
  let mut cur = val
  while true {
    match cur {
      Constrained(inner, _) => cur = inner
      _ => return cur
    }
  }
  cur
}

///|
fn scv_resolve_arg(arg : @eval.Value, budget : @eval.EvalBudget) -> @eval.Value {
  let resolved = @eval.resolve_default(arg, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Bottom([rl])
        None => Bottom(errs)
      }
    _ => scv_unwrap_constrained(resolved)
  }
}

///|
fn scv_expect_arity(
  fn_name : String,
  args : Array[@eval.Value],
  expected : Int32,
) -> @eval.Value? {
  if args.length() != expected {
    Some(
      @eval.bottom_err(
        InvalidArg,
        "strconv.\{fn_name}: expected \{expected} argument(s), got \{args.length()}",
      ),
    )
  } else {
    None
  }
}

///|
fn scv_expect_string(
  val : @eval.Value,
  fn_name : String,
  label : String,
) -> Result[String, @eval.Value] {
  match val {
    String(s) => Ok(s)
    Bottom(errs) => Err(Bottom(errs))
    Top | StringKind(_, _) | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "strconv.\{fn_name}: incomplete \{label} argument",
        ),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: \{label} must be a string",
        ),
      )
  }
}

///|
fn scv_expect_int(
  val : @eval.Value,
  fn_name : String,
  label : String,
) -> Result[BigInt, @eval.Value] {
  match val {
    Int(n) => Ok(n)
    Bottom(errs) => Err(Bottom(errs))
    Top | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "strconv.\{fn_name}: incomplete \{label} argument",
        ),
      )
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err(
            @eval.bottom_err(
              InvalidArg,
              "strconv.\{fn_name}: \{label} must be an integer",
            ),
          )
        Int | Number =>
          Err(
            @eval.bottom_err(
              Incomplete,
              "strconv.\{fn_name}: incomplete \{label} argument",
            ),
          )
      }
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: \{label} must be an integer",
        ),
      )
  }
}

///|
fn scv_expect_codepoint(
  val : @eval.Value,
  fn_name : String,
  label : String,
) -> Result[BigInt, @eval.Value] {
  match val {
    Int(n) => Ok(n)
    Bytes(bs) =>
      match enc_decode_utf8(bs) {
        Ok(s) => {
          let chars = s.to_array()
          if chars.length() == 1 {
            Ok(BigInt::from_int(chars[0].to_int()))
          } else {
            Err(
              @eval.bottom_err(
                InvalidArg,
                "strconv.\{fn_name}: \{label} bytes literal must be a single rune",
              ),
            )
          }
        }
        Err(_) =>
          if bs.length() == 1 {
            Ok(BigInt::from_int(bs[0].to_int()))
          } else {
            Err(
              @eval.bottom_err(
                InvalidArg,
                "strconv.\{fn_name}: \{label} must be an integer or single character",
              ),
            )
          }
      }
    Bottom(errs) => Err(Bottom(errs))
    Top | BytesKind(_) | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "strconv.\{fn_name}: incomplete \{label} argument",
        ),
      )
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err(
            @eval.bottom_err(
              InvalidArg,
              "strconv.\{fn_name}: \{label} must be an integer",
            ),
          )
        Int | Number =>
          Err(
            @eval.bottom_err(
              Incomplete,
              "strconv.\{fn_name}: incomplete \{label} argument",
            ),
          )
      }
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: \{label} must be an integer",
        ),
      )
  }
}

///|
fn scv_expect_bool(
  val : @eval.Value,
  fn_name : String,
  label : String,
) -> Result[Bool, @eval.Value] {
  match val {
    Bool(b) => Ok(b)
    Bottom(errs) => Err(Bottom(errs))
    Top | BoolKind | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "strconv.\{fn_name}: incomplete \{label} argument",
        ),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: \{label} must be a bool",
        ),
      )
  }
}

///|
fn scv_digit_value(ch : Char) -> Int32? {
  let c = ch.to_int()
  if c >= '0'.to_int() && c <= '9'.to_int() {
    Some(c - '0'.to_int())
  } else if c >= 'a'.to_int() && c <= 'z'.to_int() {
    Some(c - 'a'.to_int() + 10)
  } else if c >= 'A'.to_int() && c <= 'Z'.to_int() {
    Some(c - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn scv_digit_char(d : Int32) -> Char {
  if d < 10 {
    Int32::unsafe_to_char('0'.to_int() + d)
  } else {
    Int32::unsafe_to_char('a'.to_int() + (d - 10))
  }
}

///|
fn scv_bigint_to_i32_checked(n : BigInt) -> Int32? {
  let lo = BigInt::from_int(-2147483648)
  let hi = BigInt::from_int(2147483647)
  if n < lo || n > hi {
    None
  } else {
    Some(n.to_int())
  }
}

///|
fn scv_check_bit_range(
  val : BigInt,
  bit_size : Int32,
  signed : Bool,
  fn_name : String,
) -> Result[BigInt, @eval.Value] {
  if bit_size == 0 {
    return Ok(val)
  }
  if bit_size != 8 && bit_size != 16 && bit_size != 32 && bit_size != 64 {
    return Err(
      @eval.bottom_err(
        InvalidArg,
        "strconv.\{fn_name}: invalid bitSize \{bit_size} (expected 0, 8, 16, 32, or 64)",
      ),
    )
  }
  let one = BigInt::from_int(1)
  if signed {
    let shift = bit_size - 1
    let bound = one << shift
    let min_v = -bound
    let max_v = bound - one
    if val < min_v || val > max_v {
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: value \{val} out of range for \{bit_size}-bit signed integer",
        ),
      )
    }
  } else {
    let zero = BigInt::from_int(0)
    let max_v = (one << bit_size) - one
    if val < zero || val > max_v {
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: value \{val} out of range for \{bit_size}-bit unsigned integer",
        ),
      )
    }
  }
  Ok(val)
}

// Compatibility Note: `scv_parse_int_impl`, `scv_format_float`,
// `scv_write_escaped_rune`, and `scv_unquote` in this file are independent
// CueSmith implementations verified against CUE v0.12.1 / Go 1.23.4 `strconv`
// behavior (arbitrary-precision `BigInt`/`Decimal` parsing, half-to-even decimal
// rounding, and budgeted rune quoting/unquoting); Unicode classification uses
// `scv_cat_c_ranges` and `scv_is_non_ascii_zs` derived from UCD 16.0.0 below.

///|
fn scv_parse_int_impl(
  raw : String,
  base_bi : BigInt,
  bits_bi : BigInt,
  signed : Bool,
  allow_underscores : Bool,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let base = match scv_bigint_to_i32_checked(base_bi) {
    Some(b) if b == 0 || (b >= 2 && b <= 36) => b
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strconv.\{fn_name}: invalid base \{base_bi} (expected 0 or 2..36)",
      )
  }
  let bits = match scv_bigint_to_i32_checked(bits_bi) {
    Some(b) if b == 0 || b == 8 || b == 16 || b == 32 || b == 64 => b
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strconv.\{fn_name}: invalid bitSize \{bits_bi} (expected 0, 8, 16, 32, or 64)",
      )
  }
  if raw.is_empty() {
    return @eval.bottom_err(
      InvalidArg,
      "strconv.\{fn_name}: empty input string",
    )
  }
  let chars = raw.to_array()
  let mut idx = 0
  let mut neg = false
  if chars[0] == '+' {
    if !signed {
      return @eval.bottom_err(
        InvalidArg,
        "strconv.\{fn_name}: invalid syntax '\{raw}'",
      )
    }
    idx = 1
  } else if chars[0] == '-' {
    if !signed {
      return @eval.bottom_err(
        InvalidArg,
        "strconv.\{fn_name}: invalid negative syntax '\{raw}'",
      )
    }
    neg = true
    idx = 1
  }
  if idx >= chars.length() {
    return @eval.bottom_err(
      InvalidArg,
      "strconv.\{fn_name}: invalid syntax '\{raw}'",
    )
  }
  let mut eff_base = base
  let mut permit_sep = allow_underscores && base == 0
  if base == 0 {
    if chars[idx] == '0' {
      if idx + 1 < chars.length() {
        let p = chars[idx + 1]
        if p == 'x' || p == 'X' {
          eff_base = 16
          idx += 2
          permit_sep = true
        } else if p == 'b' || p == 'B' {
          eff_base = 2
          idx += 2
          permit_sep = true
        } else if p == 'o' || p == 'O' {
          eff_base = 8
          idx += 2
          permit_sep = true
        } else {
          eff_base = 8
          permit_sep = true
        }
      } else {
        eff_base = 10
      }
    } else {
      eff_base = 10
      permit_sep = true
    }
  }
  if idx >= chars.length() {
    return @eval.bottom_err(
      InvalidArg,
      "strconv.\{fn_name}: invalid syntax '\{raw}'",
    )
  }
  let max_digits = budget.limits().max_output_bytes
  if chars.length() - idx > max_digits {
    return @eval.bottom_err(
      ResourceLimit,
      "strconv.\{fn_name}: integer literal exceeds size limit (\{max_digits})",
    )
  }
  let radix_bi = BigInt::from_int(eff_base)
  let mut acc = BigInt::from_int(0)
  let mut saw_digit = false
  let mut prev_underscore = false
  if permit_sep && chars[idx] == '_' && !(base == 0 && idx > 0) {
    return @eval.bottom_err(
      InvalidArg,
      "strconv.\{fn_name}: invalid syntax '\{raw}'",
    )
  }
  for i in idx..<chars.length() {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let ch = chars[i]
    if ch == '_' {
      if !permit_sep || prev_underscore || i == chars.length() - 1 {
        return @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: invalid underscore in '\{raw}'",
        )
      }
      prev_underscore = true
      continue
    }
    prev_underscore = false
    match scv_digit_value(ch) {
      Some(d) if d < eff_base => {
        saw_digit = true
        acc = acc * radix_bi + BigInt::from_int(d)
      }
      _ =>
        return @eval.bottom_err(
          InvalidArg,
          "strconv.\{fn_name}: invalid digit '\{ch}' in '\{raw}'",
        )
    }
  }
  if !saw_digit {
    return @eval.bottom_err(
      InvalidArg,
      "strconv.\{fn_name}: invalid syntax '\{raw}'",
    )
  }
  let signed_val = if neg { -acc } else { acc }
  match scv_check_bit_range(signed_val, bits, signed, fn_name) {
    Ok(v) => @eval.Value::Int(v)
    Err(err) => err
  }
}

///|
fn scv_format_int_radix(
  n : BigInt,
  base : Int32,
  budget : @eval.EvalBudget,
) -> Result[String, @eval.Value] {
  if base < 2 || base > 36 {
    return Err(
      @eval.bottom_err(
        InvalidArg,
        "strconv: invalid base \{base} (expected 2..36)",
      ),
    )
  }
  let zero = BigInt::from_int(0)
  if n == zero {
    return Ok("0")
  }
  let neg = n < zero
  let mut cur = if neg { -n } else { n }
  let base_bi = BigInt::from_int(base)
  let rev_digits : Array[Char] = []
  while cur > zero {
    match budget.consume_step() {
      Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let rem = (cur % base_bi).to_int()
    rev_digits.push(scv_digit_char(rem))
    cur = cur / base_bi
  }
  let out_len = rev_digits.length() + (if neg { 1 } else { 0 })
  match budget.check_output_bytes(out_len) {
    Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let sb = StringBuilder()
  if neg {
    sb.write_char('-')
  }
  let mut i = rev_digits.length() - 1
  while i >= 0 {
    sb.write_char(rev_digits[i])
    i -= 1
  }
  Ok(sb.to_string())
}

///|
fn scv_parse_float(
  raw : String,
  bits_bi : BigInt,
) -> Result[@eval.Decimal, @eval.Value] {
  let bits = match scv_bigint_to_i32_checked(bits_bi) {
    Some(b) if b == 32 || b == 64 => b
    _ =>
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.ParseFloat: invalid bitSize \{bits_bi} (expected 32 or 64)",
        ),
      )
  }
  if raw.is_empty() {
    return Err(
      @eval.bottom_err(InvalidArg, "strconv.ParseFloat: empty input string"),
    )
  }
  for ch in raw {
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '_' {
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.ParseFloat: invalid float syntax '\{raw}'",
        ),
      )
    }
  }
  let normalized = if raw.has_prefix("+") {
    raw.clamped_view(start=1).to_owned()
  } else {
    raw
  }
  let dec = match @eval.Decimal::parse(normalized) {
    Ok(d) => d
    Err(msg) =>
      return Err(@eval.bottom_err(InvalidArg, "strconv.ParseFloat: \{msg}"))
  }
  if bits == 32 {
    let f32_max = @eval.Decimal::parse("3.4028234663852886e+38").unwrap()
    if dec.abs().compare(f32_max) > 0 {
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.ParseFloat: value '\{raw}' overflows 32-bit float",
        ),
      )
    }
  }
  Ok(dec)
}

///|
fn scv_parse_number(raw : String) -> @eval.Value {
  if raw.is_empty() {
    return @eval.bottom_err(
      InvalidArg,
      "strconv.ParseNumber: empty input string",
    )
  }
  let (neg, body) = if raw.has_prefix("+") {
    (false, raw.clamped_view(start=1).to_owned())
  } else if raw.has_prefix("-") {
    (true, raw.clamped_view(start=1).to_owned())
  } else {
    (false, raw)
  }
  if body.is_empty() || body.has_prefix("+") || body.has_prefix("-") {
    return @eval.bottom_err(
      InvalidArg,
      "strconv.ParseNumber: invalid CUE number '\{raw}'",
    )
  }
  // Base-prefixed or integer-SI CUE literals evaluate via @eval.parse_int_literal.
  if !body.contains(".") && !body.contains("e") && !body.contains("E") {
    match @eval.parse_int_literal(body) {
      Ok(n) => return @eval.Value::Int(if neg { -n } else { n })
      Err(msg) =>
        return @eval.bottom_err(InvalidArg, "strconv.ParseNumber: \{msg}")
    }
  }
  // Check for CUE SI/IEC multipliers with fractional mantissa (e.g. "1.5K", "2.5Ki")
  match @eval.parse_int_literal(body) {
    Ok(n) => return @eval.Value::Int(if neg { -n } else { n })
    Err(_) => ()
  }
  // Strip underscores only if valid in CUE float syntax, then parse Decimal
  let dec_body = if body.contains("_") {
    match @eval.Decimal::parse(body) {
      Ok(d) => Ok(d)
      Err(msg) => Err(msg)
    }
  } else {
    @eval.parse_decimal_literal(body)
  }
  match dec_body {
    Ok(d) => @eval.Value::decimal(if neg { d.neg() } else { d })
    Err(msg) => @eval.bottom_err(InvalidArg, "strconv.ParseNumber: \{msg}")
  }
}

///|
fn scv_format_float(
  num_val : @eval.Value,
  fmt_bi : BigInt,
  prec_bi : BigInt,
  bits_bi : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let dec : @eval.Decimal = match num_val {
    Int(n) =>
      match @eval.Decimal::from_bigint(n) {
        Ok(d) => d
        Err(msg) =>
          return @eval.bottom_err(InvalidArg, "strconv.FormatFloat: \{msg}")
      }
    Float(d) => d
    Bottom(errs) => return Bottom(errs)
    Top | NumKind(_) | Disjunction(_) =>
      return @eval.bottom_err(
        Incomplete,
        "strconv.FormatFloat: incomplete number argument",
      )
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strconv.FormatFloat: first argument must be a number",
      )
  }
  let fmt_cp = match scv_bigint_to_i32_checked(fmt_bi) {
    Some(cp) if cp == 'f'.to_int() ||
      cp == 'e'.to_int() ||
      cp == 'E'.to_int() ||
      cp == 'g'.to_int() ||
      cp == 'G'.to_int() => cp
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strconv.FormatFloat: unsupported format code \{fmt_bi} (expected 'f', 'e', 'E', 'g', or 'G')",
      )
  }
  let prec = match scv_bigint_to_i32_checked(prec_bi) {
    Some(p) if p >= -1 && p <= 100 => p
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strconv.FormatFloat: prec must be between -1 and 100, got \{prec_bi}",
      )
  }
  let _bits = match scv_bigint_to_i32_checked(bits_bi) {
    Some(b) if b == 32 || b == 64 => b
    _ =>
      return @eval.bottom_err(
        InvalidArg,
        "strconv.FormatFloat: invalid bitSize \{bits_bi} (expected 32 or 64)",
      )
  }
  if prec == -1 && (fmt_cp == 'g'.to_int() || fmt_cp == 'G'.to_int()) {
    let raw = if dec.is_zero() { "0" } else { dec.format_cue() }
    let trimmed = if raw.has_suffix(".0") && !raw.contains("e") {
      raw.clamped_view(end=raw.length() - 2).to_owned()
    } else {
      raw
    }
    return @eval.Value::String(
      if fmt_cp == 'G'.to_int() {
        trimmed.replace(old="e", new="E")
      } else {
        trimmed
      },
    )
  }
  // Extract absolute integer digits and base-10 exponent from Decimal
  let abs_coeff = if dec.coeff() < BigInt::from_int(0) {
    -dec.coeff()
  } else {
    dec.coeff()
  }
  let neg = dec.is_negative()
  let digits = if dec.is_zero() { "0" } else { abs_coeff.to_string() }
  let sig_len = digits.length()
  let exp = if dec.is_zero() { 0 } else { dec.exp() }
  let adj_exp = if dec.is_zero() { 0 } else { exp + sig_len - 1 }
  // Helper: round significant digit array `digits` to `target_len` total digits (half-to-even)
  fn round_digits(
    src : String,
    target_len : Int32,
    cur_adj_exp : Int32,
  ) -> (String, Int32) {
    if target_len <= 0 {
      if src.is_empty() {
        return ("0", cur_adj_exp)
      }
      let d0 = src.code_unit_at(0).to_int() - '0'.to_int()
      let round_up = d0 > 5 || (d0 == 5 && src.length() > 1)
      if round_up {
        return ("1", cur_adj_exp + 1)
      }
      return ("", cur_adj_exp)
    }
    if target_len >= src.length() {
      let sb = StringBuilder()
      sb.write_string(src)
      for _ in 0..<(target_len - src.length()) {
        sb.write_char('0')
      }
      return (sb.to_string(), cur_adj_exp)
    }
    let out : Array[Int32] = []
    for i in 0..<target_len {
      out.push(src.code_unit_at(i).to_int() - '0'.to_int())
    }
    let next_d = src.code_unit_at(target_len).to_int() - '0'.to_int()
    let mut round_up = false
    if next_d > 5 {
      round_up = true
    } else if next_d == 5 {
      let mut more = false
      for j in (target_len + 1)..<src.length() {
        if src.code_unit_at(j) != '0' {
          more = true
          break
        }
      }
      if more || (out[target_len - 1] & 1) == 1 {
        round_up = true
      }
    }
    let mut next_adj = cur_adj_exp
    if round_up {
      let mut k = target_len - 1
      let mut carry = 1
      while k >= 0 && carry > 0 {
        let s = out[k] + carry
        out[k] = s % 10
        carry = s / 10
        k -= 1
      }
      if carry > 0 {
        let shifted = StringBuilder()
        shifted.write_char('1')
        for _ in 1..<target_len {
          shifted.write_char('0')
        }
        next_adj += 1
        return (shifted.to_string(), next_adj)
      }
    }
    let sb = StringBuilder()
    for d in out {
      sb.write_char(Int32::unsafe_to_char('0'.to_int() + d))
    }
    (sb.to_string(), next_adj)
  }
  let use_sci = if fmt_cp == 'e'.to_int() || fmt_cp == 'E'.to_int() {
    true
  } else if fmt_cp == 'g'.to_int() || fmt_cp == 'G'.to_int() {
    let g_prec = if prec == 0 { 1 } else { prec }
    adj_exp < -4 || adj_exp >= g_prec
  } else {
    false
  }
  let exp_char = if fmt_cp == 'E'.to_int() || fmt_cp == 'G'.to_int() {
    'E'
  } else {
    'e'
  }
  if use_sci {
    let frac_prec = if fmt_cp == 'e'.to_int() || fmt_cp == 'E'.to_int() {
      if prec < 0 {
        sig_len - 1
      } else {
        prec
      }
    } else {
      let g_prec = if prec == 0 { 1 } else { prec }
      g_prec - 1
    }
    let (rd, r_adj) = round_digits(digits, frac_prec + 1, adj_exp)
    let sb = StringBuilder()
    if neg {
      sb.write_char('-')
    }
    sb.write_char(Int32::unsafe_to_char(rd.code_unit_at(0).to_int()))
    if rd.length() > 1 {
      let mut end_idx = rd.length()
      if fmt_cp == 'g'.to_int() || fmt_cp == 'G'.to_int() {
        while end_idx > 1 && rd.code_unit_at(end_idx - 1) == '0' {
          end_idx -= 1
        }
      }
      if end_idx > 1 {
        sb.write_char('.')
        for i in 1..<end_idx {
          sb.write_char(Int32::unsafe_to_char(rd.code_unit_at(i).to_int()))
        }
      }
    }
    sb.write_char(exp_char)
    if r_adj >= 0 {
      sb.write_char('+')
    } else {
      sb.write_char('-')
    }
    let abs_e = if r_adj < 0 { -r_adj } else { r_adj }
    if abs_e < 10 {
      sb.write_char('0')
    }
    sb.write_string(abs_e.to_string())
    return @eval.Value::String(sb.to_string())
  }
  // Fixed point ('f' or 'g'/'G' inside non-scientific range)
  let fixed_prec = if fmt_cp == 'f'.to_int() {
    if prec < 0 {
      if exp < 0 {
        -exp
      } else {
        0
      }
    } else {
      prec
    }
  } else {
    let g_prec = if prec == 0 { 1 } else { prec }
    let fp = g_prec - (adj_exp + 1)
    if fp < 0 {
      0
    } else {
      fp
    }
  }
  if adj_exp.abs() > 4096 || fixed_prec > 4096 {
    return @eval.bottom_err(
      ResourceLimit,
      "strconv.FormatFloat: fixed-point output exceeds size limit",
    )
  }
  match budget.check_output_bytes(adj_exp.abs() + fixed_prec + 16) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  if dec.is_zero() {
    let sb = StringBuilder()
    sb.write_char('0')
    if fixed_prec > 0 && fmt_cp == 'f'.to_int() {
      sb.write_char('.')
      for _ in 0..<fixed_prec {
        sb.write_char('0')
      }
    }
    return @eval.Value::String(sb.to_string())
  }
  let target_sig = adj_exp + 1 + fixed_prec
  let (rd, r_adj) = if target_sig <= 0 {
    // Result is 0.00...0 or 0.00...1
    let sb = StringBuilder()
    if neg {
      sb.write_char('-')
    }
    if target_sig == 0 && digits.code_unit_at(0) >= '5' {
      sb.write_string("0.")
      for _ in 1..<fixed_prec {
        sb.write_char('0')
      }
      if fixed_prec > 0 {
        sb.write_char('1')
      }
      return @eval.Value::String(sb.to_string())
    }
    sb.write_char('0')
    if fixed_prec > 0 && fmt_cp == 'f'.to_int() {
      sb.write_char('.')
      for _ in 0..<fixed_prec {
        sb.write_char('0')
      }
    }
    return @eval.Value::String(sb.to_string())
  } else {
    round_digits(digits, target_sig, adj_exp)
  }
  let int_len = r_adj + 1
  let sb = StringBuilder()
  if neg {
    sb.write_char('-')
  }
  if int_len <= 0 {
    sb.write_string("0.")
    for _ in 0..<-int_len {
      sb.write_char('0')
    }
    sb.write_string(rd)
  } else if int_len >= rd.length() {
    sb.write_string(rd)
    for _ in 0..<(int_len - rd.length()) {
      sb.write_char('0')
    }
    if fixed_prec > 0 && fmt_cp == 'f'.to_int() {
      sb.write_char('.')
      for _ in 0..<fixed_prec {
        sb.write_char('0')
      }
    }
  } else {
    for i in 0..<int_len {
      sb.write_char(Int32::unsafe_to_char(rd.code_unit_at(i).to_int()))
    }
    let mut frac_end = rd.length()
    if fmt_cp == 'g'.to_int() || fmt_cp == 'G'.to_int() {
      while frac_end > int_len && rd.code_unit_at(frac_end - 1) == '0' {
        frac_end -= 1
      }
    }
    if frac_end > int_len {
      sb.write_char('.')
      for i in int_len..<frac_end {
        sb.write_char(Int32::unsafe_to_char(rd.code_unit_at(i).to_int()))
      }
    }
  }
  @eval.Value::String(sb.to_string())
}

///|
/// Unicode 16.0.0 General_Category=C (`Cc | Cf | Cn | Co | Cs`) disjoint ranges.
///
/// Third-Party Data Notice (`Unicode-3.0`): ONLY the `scv_cat_c_ranges` lookup table
/// below is derived from Unicode Character Database (UCD) 16.0.0 (`UnicodeData.txt`,
/// Copyright © 1991-2026 Unicode, Inc., `SPDX-License-Identifier: Unicode-3.0`).
/// See `NOTICE` and `LICENSES/Unicode-3.0.txt` for the full verbatim Unicode License v3 text.
/// The surrounding MoonBit code in `builtins/strconv.mbt` remains under Apache-2.0.
let scv_cat_c_ranges : FixedArray[(Int32, Int32)] = [
  (0x0000, 0x001F),
  (0x007F, 0x009F),
  (0x00AD, 0x00AD),
  (0x0378, 0x0379),
  (0x0380, 0x0383),
  (0x038B, 0x038B),
  (0x038D, 0x038D),
  (0x03A2, 0x03A2),
  (0x0530, 0x0530),
  (0x0557, 0x0558),
  (0x058B, 0x058C),
  (0x0590, 0x0590),
  (0x05C8, 0x05CF),
  (0x05EB, 0x05EE),
  (0x05F5, 0x0605),
  (0x061C, 0x061C),
  (0x06DD, 0x06DD),
  (0x070E, 0x070F),
  (0x074B, 0x074C),
  (0x07B2, 0x07BF),
  (0x07FB, 0x07FC),
  (0x082E, 0x082F),
  (0x083F, 0x083F),
  (0x085C, 0x085D),
  (0x085F, 0x085F),
  (0x086B, 0x086F),
  (0x088F, 0x0896),
  (0x08E2, 0x08E2),
  (0x0984, 0x0984),
  (0x098D, 0x098E),
  (0x0991, 0x0992),
  (0x09A9, 0x09A9),
  (0x09B1, 0x09B1),
  (0x09B3, 0x09B5),
  (0x09BA, 0x09BB),
  (0x09C5, 0x09C6),
  (0x09C9, 0x09CA),
  (0x09CF, 0x09D6),
  (0x09D8, 0x09DB),
  (0x09DE, 0x09DE),
  (0x09E4, 0x09E5),
  (0x09FF, 0x0A00),
  (0x0A04, 0x0A04),
  (0x0A0B, 0x0A0E),
  (0x0A11, 0x0A12),
  (0x0A29, 0x0A29),
  (0x0A31, 0x0A31),
  (0x0A34, 0x0A34),
  (0x0A37, 0x0A37),
  (0x0A3A, 0x0A3B),
  (0x0A3D, 0x0A3D),
  (0x0A43, 0x0A46),
  (0x0A49, 0x0A4A),
  (0x0A4E, 0x0A50),
  (0x0A52, 0x0A58),
  (0x0A5D, 0x0A5D),
  (0x0A5F, 0x0A65),
  (0x0A77, 0x0A80),
  (0x0A84, 0x0A84),
  (0x0A8E, 0x0A8E),
  (0x0A92, 0x0A92),
  (0x0AA9, 0x0AA9),
  (0x0AB1, 0x0AB1),
  (0x0AB4, 0x0AB4),
  (0x0ABA, 0x0ABB),
  (0x0AC6, 0x0AC6),
  (0x0ACA, 0x0ACA),
  (0x0ACE, 0x0ACF),
  (0x0AD1, 0x0ADF),
  (0x0AE4, 0x0AE5),
  (0x0AF2, 0x0AF8),
  (0x0B00, 0x0B00),
  (0x0B04, 0x0B04),
  (0x0B0D, 0x0B0E),
  (0x0B11, 0x0B12),
  (0x0B29, 0x0B29),
  (0x0B31, 0x0B31),
  (0x0B34, 0x0B34),
  (0x0B3A, 0x0B3B),
  (0x0B45, 0x0B46),
  (0x0B49, 0x0B4A),
  (0x0B4E, 0x0B54),
  (0x0B58, 0x0B5B),
  (0x0B5E, 0x0B5E),
  (0x0B64, 0x0B65),
  (0x0B78, 0x0B81),
  (0x0B84, 0x0B84),
  (0x0B8B, 0x0B8D),
  (0x0B91, 0x0B91),
  (0x0B96, 0x0B98),
  (0x0B9B, 0x0B9B),
  (0x0B9D, 0x0B9D),
  (0x0BA0, 0x0BA2),
  (0x0BA5, 0x0BA7),
  (0x0BAB, 0x0BAD),
  (0x0BBA, 0x0BBD),
  (0x0BC3, 0x0BC5),
  (0x0BC9, 0x0BC9),
  (0x0BCE, 0x0BCF),
  (0x0BD1, 0x0BD6),
  (0x0BD8, 0x0BE5),
  (0x0BFB, 0x0BFF),
  (0x0C0D, 0x0C0D),
  (0x0C11, 0x0C11),
  (0x0C29, 0x0C29),
  (0x0C3A, 0x0C3B),
  (0x0C45, 0x0C45),
  (0x0C49, 0x0C49),
  (0x0C4E, 0x0C54),
  (0x0C57, 0x0C57),
  (0x0C5B, 0x0C5C),
  (0x0C5E, 0x0C5F),
  (0x0C64, 0x0C65),
  (0x0C70, 0x0C76),
  (0x0C8D, 0x0C8D),
  (0x0C91, 0x0C91),
  (0x0CA9, 0x0CA9),
  (0x0CB4, 0x0CB4),
  (0x0CBA, 0x0CBB),
  (0x0CC5, 0x0CC5),
  (0x0CC9, 0x0CC9),
  (0x0CCE, 0x0CD4),
  (0x0CD7, 0x0CDC),
  (0x0CDF, 0x0CDF),
  (0x0CE4, 0x0CE5),
  (0x0CF0, 0x0CF0),
  (0x0CF4, 0x0CFF),
  (0x0D0D, 0x0D0D),
  (0x0D11, 0x0D11),
  (0x0D45, 0x0D45),
  (0x0D49, 0x0D49),
  (0x0D50, 0x0D53),
  (0x0D64, 0x0D65),
  (0x0D80, 0x0D80),
  (0x0D84, 0x0D84),
  (0x0D97, 0x0D99),
  (0x0DB2, 0x0DB2),
  (0x0DBC, 0x0DBC),
  (0x0DBE, 0x0DBF),
  (0x0DC7, 0x0DC9),
  (0x0DCB, 0x0DCE),
  (0x0DD5, 0x0DD5),
  (0x0DD7, 0x0DD7),
  (0x0DE0, 0x0DE5),
  (0x0DF0, 0x0DF1),
  (0x0DF5, 0x0E00),
  (0x0E3B, 0x0E3E),
  (0x0E5C, 0x0E80),
  (0x0E83, 0x0E83),
  (0x0E85, 0x0E85),
  (0x0E8B, 0x0E8B),
  (0x0EA4, 0x0EA4),
  (0x0EA6, 0x0EA6),
  (0x0EBE, 0x0EBF),
  (0x0EC5, 0x0EC5),
  (0x0EC7, 0x0EC7),
  (0x0ECF, 0x0ECF),
  (0x0EDA, 0x0EDB),
  (0x0EE0, 0x0EFF),
  (0x0F48, 0x0F48),
  (0x0F6D, 0x0F70),
  (0x0F98, 0x0F98),
  (0x0FBD, 0x0FBD),
  (0x0FCD, 0x0FCD),
  (0x0FDB, 0x0FFF),
  (0x10C6, 0x10C6),
  (0x10C8, 0x10CC),
  (0x10CE, 0x10CF),
  (0x1249, 0x1249),
  (0x124E, 0x124F),
  (0x1257, 0x1257),
  (0x1259, 0x1259),
  (0x125E, 0x125F),
  (0x1289, 0x1289),
  (0x128E, 0x128F),
  (0x12B1, 0x12B1),
  (0x12B6, 0x12B7),
  (0x12BF, 0x12BF),
  (0x12C1, 0x12C1),
  (0x12C6, 0x12C7),
  (0x12D7, 0x12D7),
  (0x1311, 0x1311),
  (0x1316, 0x1317),
  (0x135B, 0x135C),
  (0x137D, 0x137F),
  (0x139A, 0x139F),
  (0x13F6, 0x13F7),
  (0x13FE, 0x13FF),
  (0x169D, 0x169F),
  (0x16F9, 0x16FF),
  (0x1716, 0x171E),
  (0x1737, 0x173F),
  (0x1754, 0x175F),
  (0x176D, 0x176D),
  (0x1771, 0x1771),
  (0x1774, 0x177F),
  (0x17DE, 0x17DF),
  (0x17EA, 0x17EF),
  (0x17FA, 0x17FF),
  (0x180E, 0x180E),
  (0x181A, 0x181F),
  (0x1879, 0x187F),
  (0x18AB, 0x18AF),
  (0x18F6, 0x18FF),
  (0x191F, 0x191F),
  (0x192C, 0x192F),
  (0x193C, 0x193F),
  (0x1941, 0x1943),
  (0x196E, 0x196F),
  (0x1975, 0x197F),
  (0x19AC, 0x19AF),
  (0x19CA, 0x19CF),
  (0x19DB, 0x19DD),
  (0x1A1C, 0x1A1D),
  (0x1A5F, 0x1A5F),
  (0x1A7D, 0x1A7E),
  (0x1A8A, 0x1A8F),
  (0x1A9A, 0x1A9F),
  (0x1AAE, 0x1AAF),
  (0x1ACF, 0x1AFF),
  (0x1B4D, 0x1B4D),
  (0x1BF4, 0x1BFB),
  (0x1C38, 0x1C3A),
  (0x1C4A, 0x1C4C),
  (0x1C8B, 0x1C8F),
  (0x1CBB, 0x1CBC),
  (0x1CC8, 0x1CCF),
  (0x1CFB, 0x1CFF),
  (0x1F16, 0x1F17),
  (0x1F1E, 0x1F1F),
  (0x1F46, 0x1F47),
  (0x1F4E, 0x1F4F),
  (0x1F58, 0x1F58),
  (0x1F5A, 0x1F5A),
  (0x1F5C, 0x1F5C),
  (0x1F5E, 0x1F5E),
  (0x1F7E, 0x1F7F),
  (0x1FB5, 0x1FB5),
  (0x1FC5, 0x1FC5),
  (0x1FD4, 0x1FD5),
  (0x1FDC, 0x1FDC),
  (0x1FF0, 0x1FF1),
  (0x1FF5, 0x1FF5),
  (0x1FFF, 0x1FFF),
  (0x200B, 0x200F),
  (0x202A, 0x202E),
  (0x2060, 0x206F),
  (0x2072, 0x2073),
  (0x208F, 0x208F),
  (0x209D, 0x209F),
  (0x20C1, 0x20CF),
  (0x20F1, 0x20FF),
  (0x218C, 0x218F),
  (0x242A, 0x243F),
  (0x244B, 0x245F),
  (0x2B74, 0x2B75),
  (0x2B96, 0x2B96),
  (0x2CF4, 0x2CF8),
  (0x2D26, 0x2D26),
  (0x2D28, 0x2D2C),
  (0x2D2E, 0x2D2F),
  (0x2D68, 0x2D6E),
  (0x2D71, 0x2D7E),
  (0x2D97, 0x2D9F),
  (0x2DA7, 0x2DA7),
  (0x2DAF, 0x2DAF),
  (0x2DB7, 0x2DB7),
  (0x2DBF, 0x2DBF),
  (0x2DC7, 0x2DC7),
  (0x2DCF, 0x2DCF),
  (0x2DD7, 0x2DD7),
  (0x2DDF, 0x2DDF),
  (0x2E5E, 0x2E7F),
  (0x2E9A, 0x2E9A),
  (0x2EF4, 0x2EFF),
  (0x2FD6, 0x2FEF),
  (0x3040, 0x3040),
  (0x3097, 0x3098),
  (0x3100, 0x3104),
  (0x3130, 0x3130),
  (0x318F, 0x318F),
  (0x31E6, 0x31EE),
  (0x321F, 0x321F),
  (0xA48D, 0xA48F),
  (0xA4C7, 0xA4CF),
  (0xA62C, 0xA63F),
  (0xA6F8, 0xA6FF),
  (0xA7CE, 0xA7CF),
  (0xA7D2, 0xA7D2),
  (0xA7D4, 0xA7D4),
  (0xA7DD, 0xA7F1),
  (0xA82D, 0xA82F),
  (0xA83A, 0xA83F),
  (0xA878, 0xA87F),
  (0xA8C6, 0xA8CD),
  (0xA8DA, 0xA8DF),
  (0xA954, 0xA95E),
  (0xA97D, 0xA97F),
  (0xA9CE, 0xA9CE),
  (0xA9DA, 0xA9DD),
  (0xA9FF, 0xA9FF),
  (0xAA37, 0xAA3F),
  (0xAA4E, 0xAA4F),
  (0xAA5A, 0xAA5B),
  (0xAAC3, 0xAADA),
  (0xAAF7, 0xAB00),
  (0xAB07, 0xAB08),
  (0xAB0F, 0xAB10),
  (0xAB17, 0xAB1F),
  (0xAB27, 0xAB27),
  (0xAB2F, 0xAB2F),
  (0xAB6C, 0xAB6F),
  (0xABEE, 0xABEF),
  (0xABFA, 0xABFF),
  (0xD7A4, 0xD7AF),
  (0xD7C7, 0xD7CA),
  (0xD7FC, 0xF8FF),
  (0xFA6E, 0xFA6F),
  (0xFADA, 0xFAFF),
  (0xFB07, 0xFB12),
  (0xFB18, 0xFB1C),
  (0xFB37, 0xFB37),
  (0xFB3D, 0xFB3D),
  (0xFB3F, 0xFB3F),
  (0xFB42, 0xFB42),
  (0xFB45, 0xFB45),
  (0xFBC3, 0xFBD2),
  (0xFD90, 0xFD91),
  (0xFDC8, 0xFDCE),
  (0xFDD0, 0xFDEF),
  (0xFE1A, 0xFE1F),
  (0xFE53, 0xFE53),
  (0xFE67, 0xFE67),
  (0xFE6C, 0xFE6F),
  (0xFE75, 0xFE75),
  (0xFEFD, 0xFF00),
  (0xFFBF, 0xFFC1),
  (0xFFC8, 0xFFC9),
  (0xFFD0, 0xFFD1),
  (0xFFD8, 0xFFD9),
  (0xFFDD, 0xFFDF),
  (0xFFE7, 0xFFE7),
  (0xFFEF, 0xFFFB),
  (0xFFFE, 0xFFFF),
  (0x1000C, 0x1000C),
  (0x10027, 0x10027),
  (0x1003B, 0x1003B),
  (0x1003E, 0x1003E),
  (0x1004E, 0x1004F),
  (0x1005E, 0x1007F),
  (0x100FB, 0x100FF),
  (0x10103, 0x10106),
  (0x10134, 0x10136),
  (0x1018F, 0x1018F),
  (0x1019D, 0x1019F),
  (0x101A1, 0x101CF),
  (0x101FE, 0x1027F),
  (0x1029D, 0x1029F),
  (0x102D1, 0x102DF),
  (0x102FC, 0x102FF),
  (0x10324, 0x1032C),
  (0x1034B, 0x1034F),
  (0x1037B, 0x1037F),
  (0x1039E, 0x1039E),
  (0x103C4, 0x103C7),
  (0x103D6, 0x103FF),
  (0x1049E, 0x1049F),
  (0x104AA, 0x104AF),
  (0x104D4, 0x104D7),
  (0x104FC, 0x104FF),
  (0x10528, 0x1052F),
  (0x10564, 0x1056E),
  (0x1057B, 0x1057B),
  (0x1058B, 0x1058B),
  (0x10593, 0x10593),
  (0x10596, 0x10596),
  (0x105A2, 0x105A2),
  (0x105B2, 0x105B2),
  (0x105BA, 0x105BA),
  (0x105BD, 0x105BF),
  (0x105F4, 0x105FF),
  (0x10737, 0x1073F),
  (0x10756, 0x1075F),
  (0x10768, 0x1077F),
  (0x10786, 0x10786),
  (0x107B1, 0x107B1),
  (0x107BB, 0x107FF),
  (0x10806, 0x10807),
  (0x10809, 0x10809),
  (0x10836, 0x10836),
  (0x10839, 0x1083B),
  (0x1083D, 0x1083E),
  (0x10856, 0x10856),
  (0x1089F, 0x108A6),
  (0x108B0, 0x108DF),
  (0x108F3, 0x108F3),
  (0x108F6, 0x108FA),
  (0x1091C, 0x1091E),
  (0x1093A, 0x1093E),
  (0x10940, 0x1097F),
  (0x109B8, 0x109BB),
  (0x109D0, 0x109D1),
  (0x10A04, 0x10A04),
  (0x10A07, 0x10A0B),
  (0x10A14, 0x10A14),
  (0x10A18, 0x10A18),
  (0x10A36, 0x10A37),
  (0x10A3B, 0x10A3E),
  (0x10A49, 0x10A4F),
  (0x10A59, 0x10A5F),
  (0x10AA0, 0x10ABF),
  (0x10AE7, 0x10AEA),
  (0x10AF7, 0x10AFF),
  (0x10B36, 0x10B38),
  (0x10B56, 0x10B57),
  (0x10B73, 0x10B77),
  (0x10B92, 0x10B98),
  (0x10B9D, 0x10BA8),
  (0x10BB0, 0x10BFF),
  (0x10C49, 0x10C7F),
  (0x10CB3, 0x10CBF),
  (0x10CF3, 0x10CF9),
  (0x10D28, 0x10D2F),
  (0x10D3A, 0x10D3F),
  (0x10D66, 0x10D68),
  (0x10D86, 0x10D8D),
  (0x10D90, 0x10E5F),
  (0x10E7F, 0x10E7F),
  (0x10EAA, 0x10EAA),
  (0x10EAE, 0x10EAF),
  (0x10EB2, 0x10EC1),
  (0x10EC5, 0x10EFB),
  (0x10F28, 0x10F2F),
  (0x10F5A, 0x10F6F),
  (0x10F8A, 0x10FAF),
  (0x10FCC, 0x10FDF),
  (0x10FF7, 0x10FFF),
  (0x1104E, 0x11051),
  (0x11076, 0x1107E),
  (0x110BD, 0x110BD),
  (0x110C3, 0x110CF),
  (0x110E9, 0x110EF),
  (0x110FA, 0x110FF),
  (0x11135, 0x11135),
  (0x11148, 0x1114F),
  (0x11177, 0x1117F),
  (0x111E0, 0x111E0),
  (0x111F5, 0x111FF),
  (0x11212, 0x11212),
  (0x11242, 0x1127F),
  (0x11287, 0x11287),
  (0x11289, 0x11289),
  (0x1128E, 0x1128E),
  (0x1129E, 0x1129E),
  (0x112AA, 0x112AF),
  (0x112EB, 0x112EF),
  (0x112FA, 0x112FF),
  (0x11304, 0x11304),
  (0x1130D, 0x1130E),
  (0x11311, 0x11312),
  (0x11329, 0x11329),
  (0x11331, 0x11331),
  (0x11334, 0x11334),
  (0x1133A, 0x1133A),
  (0x11345, 0x11346),
  (0x11349, 0x1134A),
  (0x1134E, 0x1134F),
  (0x11351, 0x11356),
  (0x11358, 0x1135C),
  (0x11364, 0x11365),
  (0x1136D, 0x1136F),
  (0x11375, 0x1137F),
  (0x1138A, 0x1138A),
  (0x1138C, 0x1138D),
  (0x1138F, 0x1138F),
  (0x113B6, 0x113B6),
  (0x113C1, 0x113C1),
  (0x113C3, 0x113C4),
  (0x113C6, 0x113C6),
  (0x113CB, 0x113CB),
  (0x113D6, 0x113D6),
  (0x113D9, 0x113E0),
  (0x113E3, 0x113FF),
  (0x1145C, 0x1145C),
  (0x11462, 0x1147F),
  (0x114C8, 0x114CF),
  (0x114DA, 0x1157F),
  (0x115B6, 0x115B7),
  (0x115DE, 0x115FF),
  (0x11645, 0x1164F),
  (0x1165A, 0x1165F),
  (0x1166D, 0x1167F),
  (0x116BA, 0x116BF),
  (0x116CA, 0x116CF),
  (0x116E4, 0x116FF),
  (0x1171B, 0x1171C),
  (0x1172C, 0x1172F),
  (0x11747, 0x117FF),
  (0x1183C, 0x1189F),
  (0x118F3, 0x118FE),
  (0x11907, 0x11908),
  (0x1190A, 0x1190B),
  (0x11914, 0x11914),
  (0x11917, 0x11917),
  (0x11936, 0x11936),
  (0x11939, 0x1193A),
  (0x11947, 0x1194F),
  (0x1195A, 0x1199F),
  (0x119A8, 0x119A9),
  (0x119D8, 0x119D9),
  (0x119E5, 0x119FF),
  (0x11A48, 0x11A4F),
  (0x11AA3, 0x11AAF),
  (0x11AF9, 0x11AFF),
  (0x11B0A, 0x11BBF),
  (0x11BE2, 0x11BEF),
  (0x11BFA, 0x11BFF),
  (0x11C09, 0x11C09),
  (0x11C37, 0x11C37),
  (0x11C46, 0x11C4F),
  (0x11C6D, 0x11C6F),
  (0x11C90, 0x11C91),
  (0x11CA8, 0x11CA8),
  (0x11CB7, 0x11CFF),
  (0x11D07, 0x11D07),
  (0x11D0A, 0x11D0A),
  (0x11D37, 0x11D39),
  (0x11D3B, 0x11D3B),
  (0x11D3E, 0x11D3E),
  (0x11D48, 0x11D4F),
  (0x11D5A, 0x11D5F),
  (0x11D66, 0x11D66),
  (0x11D69, 0x11D69),
  (0x11D8F, 0x11D8F),
  (0x11D92, 0x11D92),
  (0x11D99, 0x11D9F),
  (0x11DAA, 0x11EDF),
  (0x11EF9, 0x11EFF),
  (0x11F11, 0x11F11),
  (0x11F3B, 0x11F3D),
  (0x11F5B, 0x11FAF),
  (0x11FB1, 0x11FBF),
  (0x11FF2, 0x11FFE),
  (0x1239A, 0x123FF),
  (0x1246F, 0x1246F),
  (0x12475, 0x1247F),
  (0x12544, 0x12F8F),
  (0x12FF3, 0x12FFF),
  (0x13430, 0x1343F),
  (0x13456, 0x1345F),
  (0x143FB, 0x143FF),
  (0x14647, 0x160FF),
  (0x1613A, 0x167FF),
  (0x16A39, 0x16A3F),
  (0x16A5F, 0x16A5F),
  (0x16A6A, 0x16A6D),
  (0x16ABF, 0x16ABF),
  (0x16ACA, 0x16ACF),
  (0x16AEE, 0x16AEF),
  (0x16AF6, 0x16AFF),
  (0x16B46, 0x16B4F),
  (0x16B5A, 0x16B5A),
  (0x16B62, 0x16B62),
  (0x16B78, 0x16B7C),
  (0x16B90, 0x16D3F),
  (0x16D7A, 0x16E3F),
  (0x16E9B, 0x16EFF),
  (0x16F4B, 0x16F4E),
  (0x16F88, 0x16F8E),
  (0x16FA0, 0x16FDF),
  (0x16FE5, 0x16FEF),
  (0x16FF2, 0x16FFF),
  (0x187F8, 0x187FF),
  (0x18CD6, 0x18CFE),
  (0x18D09, 0x1AFEF),
  (0x1AFF4, 0x1AFF4),
  (0x1AFFC, 0x1AFFC),
  (0x1AFFF, 0x1AFFF),
  (0x1B123, 0x1B131),
  (0x1B133, 0x1B14F),
  (0x1B153, 0x1B154),
  (0x1B156, 0x1B163),
  (0x1B168, 0x1B16F),
  (0x1B2FC, 0x1BBFF),
  (0x1BC6B, 0x1BC6F),
  (0x1BC7D, 0x1BC7F),
  (0x1BC89, 0x1BC8F),
  (0x1BC9A, 0x1BC9B),
  (0x1BCA0, 0x1CBFF),
  (0x1CCFA, 0x1CCFF),
  (0x1CEB4, 0x1CEFF),
  (0x1CF2E, 0x1CF2F),
  (0x1CF47, 0x1CF4F),
  (0x1CFC4, 0x1CFFF),
  (0x1D0F6, 0x1D0FF),
  (0x1D127, 0x1D128),
  (0x1D173, 0x1D17A),
  (0x1D1EB, 0x1D1FF),
  (0x1D246, 0x1D2BF),
  (0x1D2D4, 0x1D2DF),
  (0x1D2F4, 0x1D2FF),
  (0x1D357, 0x1D35F),
  (0x1D379, 0x1D3FF),
  (0x1D455, 0x1D455),
  (0x1D49D, 0x1D49D),
  (0x1D4A0, 0x1D4A1),
  (0x1D4A3, 0x1D4A4),
  (0x1D4A7, 0x1D4A8),
  (0x1D4AD, 0x1D4AD),
  (0x1D4BA, 0x1D4BA),
  (0x1D4BC, 0x1D4BC),
  (0x1D4C4, 0x1D4C4),
  (0x1D506, 0x1D506),
  (0x1D50B, 0x1D50C),
  (0x1D515, 0x1D515),
  (0x1D51D, 0x1D51D),
  (0x1D53A, 0x1D53A),
  (0x1D53F, 0x1D53F),
  (0x1D545, 0x1D545),
  (0x1D547, 0x1D549),
  (0x1D551, 0x1D551),
  (0x1D6A6, 0x1D6A7),
  (0x1D7CC, 0x1D7CD),
  (0x1DA8C, 0x1DA9A),
  (0x1DAA0, 0x1DAA0),
  (0x1DAB0, 0x1DEFF),
  (0x1DF1F, 0x1DF24),
  (0x1DF2B, 0x1DFFF),
  (0x1E007, 0x1E007),
  (0x1E019, 0x1E01A),
  (0x1E022, 0x1E022),
  (0x1E025, 0x1E025),
  (0x1E02B, 0x1E02F),
  (0x1E06E, 0x1E08E),
  (0x1E090, 0x1E0FF),
  (0x1E12D, 0x1E12F),
  (0x1E13E, 0x1E13F),
  (0x1E14A, 0x1E14D),
  (0x1E150, 0x1E28F),
  (0x1E2AF, 0x1E2BF),
  (0x1E2FA, 0x1E2FE),
  (0x1E300, 0x1E4CF),
  (0x1E4FA, 0x1E5CF),
  (0x1E5FB, 0x1E5FE),
  (0x1E600, 0x1E7DF),
  (0x1E7E7, 0x1E7E7),
  (0x1E7EC, 0x1E7EC),
  (0x1E7EF, 0x1E7EF),
  (0x1E7FF, 0x1E7FF),
  (0x1E8C5, 0x1E8C6),
  (0x1E8D7, 0x1E8FF),
  (0x1E94C, 0x1E94F),
  (0x1E95A, 0x1E95D),
  (0x1E960, 0x1EC70),
  (0x1ECB5, 0x1ED00),
  (0x1ED3E, 0x1EDFF),
  (0x1EE04, 0x1EE04),
  (0x1EE20, 0x1EE20),
  (0x1EE23, 0x1EE23),
  (0x1EE25, 0x1EE26),
  (0x1EE28, 0x1EE28),
  (0x1EE33, 0x1EE33),
  (0x1EE38, 0x1EE38),
  (0x1EE3A, 0x1EE3A),
  (0x1EE3C, 0x1EE41),
  (0x1EE43, 0x1EE46),
  (0x1EE48, 0x1EE48),
  (0x1EE4A, 0x1EE4A),
  (0x1EE4C, 0x1EE4C),
  (0x1EE50, 0x1EE50),
  (0x1EE53, 0x1EE53),
  (0x1EE55, 0x1EE56),
  (0x1EE58, 0x1EE58),
  (0x1EE5A, 0x1EE5A),
  (0x1EE5C, 0x1EE5C),
  (0x1EE5E, 0x1EE5E),
  (0x1EE60, 0x1EE60),
  (0x1EE63, 0x1EE63),
  (0x1EE65, 0x1EE66),
  (0x1EE6B, 0x1EE6B),
  (0x1EE73, 0x1EE73),
  (0x1EE78, 0x1EE78),
  (0x1EE7D, 0x1EE7D),
  (0x1EE7F, 0x1EE7F),
  (0x1EE8A, 0x1EE8A),
  (0x1EE9C, 0x1EEA0),
  (0x1EEA4, 0x1EEA4),
  (0x1EEAA, 0x1EEAA),
  (0x1EEBC, 0x1EEEF),
  (0x1EEF2, 0x1EFFF),
  (0x1F02C, 0x1F02F),
  (0x1F094, 0x1F09F),
  (0x1F0AF, 0x1F0B0),
  (0x1F0C0, 0x1F0C0),
  (0x1F0D0, 0x1F0D0),
  (0x1F0F6, 0x1F0FF),
  (0x1F1AE, 0x1F1E5),
  (0x1F203, 0x1F20F),
  (0x1F23C, 0x1F23F),
  (0x1F249, 0x1F24F),
  (0x1F252, 0x1F25F),
  (0x1F266, 0x1F2FF),
  (0x1F6D8, 0x1F6DB),
  (0x1F6ED, 0x1F6EF),
  (0x1F6FD, 0x1F6FF),
  (0x1F777, 0x1F77A),
  (0x1F7DA, 0x1F7DF),
  (0x1F7EC, 0x1F7EF),
  (0x1F7F1, 0x1F7FF),
  (0x1F80C, 0x1F80F),
  (0x1F848, 0x1F84F),
  (0x1F85A, 0x1F85F),
  (0x1F888, 0x1F88F),
  (0x1F8AE, 0x1F8AF),
  (0x1F8BC, 0x1F8BF),
  (0x1F8C2, 0x1F8FF),
  (0x1FA54, 0x1FA5F),
  (0x1FA6E, 0x1FA6F),
  (0x1FA7D, 0x1FA7F),
  (0x1FA8A, 0x1FA8E),
  (0x1FAC7, 0x1FACD),
  (0x1FADD, 0x1FADE),
  (0x1FAEA, 0x1FAEF),
  (0x1FAF9, 0x1FAFF),
  (0x1FB93, 0x1FB93),
  (0x1FBFA, 0x1FFFF),
  (0x2A6E0, 0x2A6FF),
  (0x2B73A, 0x2B73F),
  (0x2B81E, 0x2B81F),
  (0x2CEA2, 0x2CEAF),
  (0x2EBE1, 0x2EBEF),
  (0x2EE5E, 0x2F7FF),
  (0x2FA1E, 0x2FFFF),
  (0x3134B, 0x3134F),
  (0x323B0, 0xE00FF),
  (0xE01F0, 0x10FFFF),
]

///|
fn scv_in_ranges(cp : Int32, ranges : FixedArray[(Int32, Int32)]) -> Bool {
  let mut lo = 0
  let mut hi = ranges.length() - 1
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    let (start, end) = ranges[mid]
    if cp < start {
      hi = mid - 1
    } else if cp > end {
      lo = mid + 1
    } else {
      return true
    }
  }
  false
}

///|
fn scv_is_graphic(cp : Int32) -> Bool {
  if cp < 0 || cp > 0x10FFFF || cp == 0x2028 || cp == 0x2029 {
    false
  } else {
    !scv_in_ranges(cp, scv_cat_c_ranges)
  }
}

///|
/// Non-ASCII Unicode 16.0.0 `General_Category=Zs` space separators (16 code
/// points from UCD 16.0.0 `UnicodeData.txt`, Copyright © 1991-2026 Unicode,
/// Inc., `SPDX-License-Identifier: Unicode-3.0`; see `NOTICE` and
/// `LICENSES/Unicode-3.0.txt`).
fn scv_is_non_ascii_zs(cp : Int32) -> Bool {
  cp == 0x00A0 ||
  cp == 0x1680 ||
  (cp >= 0x2000 && cp <= 0x200A) ||
  cp == 0x202F ||
  cp == 0x205F ||
  cp == 0x3000
}

///|
fn scv_is_print(cp : Int32) -> Bool {
  scv_is_graphic(cp) && !scv_is_non_ascii_zs(cp)
}

///|
fn scv_write_hex(sb : StringBuilder, val : Int32, width : Int32) -> Unit {
  let mut shift = (width - 1) * 4
  while shift >= 0 {
    let nib = (val >> shift) & 0xF
    sb.write_char(scv_digit_char(nib))
    shift -= 4
  }
}

///|
fn scv_write_escaped_rune(
  sb : StringBuilder,
  code : Int32,
  quote_char : Char,
  ascii_only : Bool,
  graphic_only : Bool,
) -> Unit {
  if code == quote_char.to_int() {
    sb.write_char('\\')
    sb.write_char(quote_char)
  } else if code == '\\'.to_int() {
    sb.write_string("\\\\")
  } else if code == 0x07 {
    sb.write_string("\\a")
  } else if code == 0x08 {
    sb.write_string("\\b")
  } else if code == 0x0C {
    sb.write_string("\\f")
  } else if code == '\n'.to_int() {
    sb.write_string("\\n")
  } else if code == '\r'.to_int() {
    sb.write_string("\\r")
  } else if code == '\t'.to_int() {
    sb.write_string("\\t")
  } else if code == 0x0B {
    sb.write_string("\\v")
  } else {
    let is_ok = if ascii_only {
      code >= 0x20 && code < 0x7F
    } else if graphic_only {
      scv_is_graphic(code)
    } else {
      scv_is_print(code)
    }
    if is_ok {
      sb.write_char(Int32::unsafe_to_char(code))
    } else if code < 0x80 {
      sb.write_string("\\x")
      scv_write_hex(sb, code, 2)
    } else if code <= 0xFFFF {
      sb.write_string("\\u")
      scv_write_hex(sb, code, 4)
    } else {
      sb.write_string("\\U")
      scv_write_hex(sb, code, 8)
    }
  }
}

///|
fn scv_quote(
  s : String,
  ascii_only : Bool,
  graphic_only : Bool,
  budget : @eval.EvalBudget,
) -> Result[String, @eval.Value] {
  let sb = StringBuilder()
  sb.write_char('"')
  for ch in s {
    match budget.consume_step() {
      Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    scv_write_escaped_rune(sb, ch.to_int(), '"', ascii_only, graphic_only)
  }
  sb.write_char('"')
  let out = sb.to_string()
  match budget.check_output_bytes(out.length()) {
    Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  Ok(out)
}

///|
fn scv_quote_rune(
  r_bi : BigInt,
  ascii_only : Bool,
  graphic_only : Bool,
  budget : @eval.EvalBudget,
) -> Result[String, @eval.Value] {
  let cp = match scv_bigint_to_i32_checked(r_bi) {
    Some(c) if c >= 0 && c <= 0x10FFFF && (c < 0xD800 || c > 0xDFFF) => c
    _ => 0xFFFD
  }
  let sb = StringBuilder()
  sb.write_char('\'')
  scv_write_escaped_rune(sb, cp, '\'', ascii_only, graphic_only)
  sb.write_char('\'')
  let out = sb.to_string()
  match budget.check_output_bytes(out.length()) {
    Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  Ok(out)
}

///|
fn scv_unquote(
  raw : String,
  budget : @eval.EvalBudget,
) -> Result[String, @eval.Value] {
  let chars = raw.to_array()
  let n = chars.length()
  if n < 2 {
    return Err(
      @eval.bottom_err(InvalidArg, "strconv.Unquote: invalid quoted string"),
    )
  }
  let q = chars[0]
  if q != chars[n - 1] {
    return Err(
      @eval.bottom_err(
        InvalidArg,
        "strconv.Unquote: mismatched quote delimiter",
      ),
    )
  }
  if q == '`' {
    for i in 1..<(n - 1) {
      if chars[i] == '`' {
        return Err(
          @eval.bottom_err(
            InvalidArg,
            "strconv.Unquote: unescaped backtick inside raw literal",
          ),
        )
      }
    }
    let sb = StringBuilder()
    for i in 1..<(n - 1) {
      if chars[i] != '\r' {
        sb.write_char(chars[i])
      }
    }
    return Ok(sb.to_string())
  }
  if q != '"' && q != '\'' {
    return Err(
      @eval.bottom_err(InvalidArg, "strconv.Unquote: invalid quote delimiter"),
    )
  }
  let sb = StringBuilder()
  let mut i = 1
  while i < n - 1 {
    match budget.consume_step() {
      Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let ch = chars[i]
    if ch == '\n' {
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.Unquote: unescaped newline inside string literal",
        ),
      )
    }
    if ch == q {
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.Unquote: unescaped quote inside string literal",
        ),
      )
    }
    if ch != '\\' {
      sb.write_char(ch)
      i += 1
      continue
    }
    if i + 1 >= n - 1 {
      return Err(
        @eval.bottom_err(InvalidArg, "strconv.Unquote: trailing backslash"),
      )
    }
    let esc = chars[i + 1]
    match esc {
      'a' => {
        sb.write_char(Int32::unsafe_to_char(0x07))
        i += 2
      }
      'b' => {
        sb.write_char(Int32::unsafe_to_char(0x08))
        i += 2
      }
      'f' => {
        sb.write_char(Int32::unsafe_to_char(0x0C))
        i += 2
      }
      'n' => {
        sb.write_char('\n')
        i += 2
      }
      'r' => {
        sb.write_char('\r')
        i += 2
      }
      't' => {
        sb.write_char('\t')
        i += 2
      }
      'v' => {
        sb.write_char(Int32::unsafe_to_char(0x0B))
        i += 2
      }
      '\\' => {
        sb.write_char('\\')
        i += 2
      }
      '"' if q == '"' => {
        sb.write_char('"')
        i += 2
      }
      '\'' if q == '\'' => {
        sb.write_char('\'')
        i += 2
      }
      'x' | 'u' | 'U' => {
        let hex_len = if esc == 'x' { 2 } else if esc == 'u' { 4 } else { 8 }
        if i + 2 + hex_len > n - 1 {
          return Err(
            @eval.bottom_err(
              InvalidArg,
              "strconv.Unquote: truncated hex escape",
            ),
          )
        }
        let mut cp = 0
        for j in 0..<hex_len {
          match scv_digit_value(chars[i + 2 + j]) {
            Some(d) if d < 16 => cp = (cp << 4) | d
            _ =>
              return Err(
                @eval.bottom_err(
                  InvalidArg,
                  "strconv.Unquote: invalid hex escape",
                ),
              )
          }
        }
        if (esc == 'u' || esc == 'U') &&
          ((cp >= 0xD800 && cp <= 0xDFFF) || cp > 0x10FFFF) {
          return Err(
            @eval.bottom_err(
              InvalidArg,
              "strconv.Unquote: invalid unicode code point",
            ),
          )
        }
        sb.write_char(Int32::unsafe_to_char(cp))
        i += 2 + hex_len
      }
      _ =>
        if esc >= '0' && esc <= '7' {
          if i + 4 > n - 1 {
            return Err(
              @eval.bottom_err(
                InvalidArg,
                "strconv.Unquote: truncated octal escape",
              ),
            )
          }
          let mut val = 0
          for j in 0..<3 {
            let oc = chars[i + 1 + j]
            if oc < '0' || oc > '7' {
              return Err(
                @eval.bottom_err(
                  InvalidArg,
                  "strconv.Unquote: invalid octal escape",
                ),
              )
            }
            val = (val << 3) | (oc.to_int() - '0'.to_int())
          }
          if val > 255 {
            return Err(
              @eval.bottom_err(
                InvalidArg,
                "strconv.Unquote: octal escape > 255",
              ),
            )
          }
          sb.write_char(Int32::unsafe_to_char(val))
          i += 4
        } else {
          return Err(
            @eval.bottom_err(
              InvalidArg,
              "strconv.Unquote: unknown escape sequence '\\\{esc}'",
            ),
          )
        }
    }
  }
  let out = sb.to_string()
  if q == '\'' {
    let mut cnt = 0
    for _ in out {
      cnt += 1
    }
    if cnt != 1 {
      return Err(
        @eval.bottom_err(
          InvalidArg,
          "strconv.Unquote: single-quoted literal must decode to 1 rune",
        ),
      )
    }
  }
  Ok(out)
}

///|
fn scv_is_valid_bool_str(s : String) -> Bool {
  match s {
    "1" | "t" | "T" | "TRUE" | "true" | "True" => true
    "0" | "f" | "F" | "FALSE" | "false" | "False" => true
    _ => false
  }
}

///|
/// Evaluates a non-call constant or 0-arg validator member lookup on the CUE `strconv` package.
#warnings("-unused_value")
fn eval_strconv_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match member_name {
    "IntSize" => Some(@eval.Value::Int(BigInt::from_int(64)))
    "ParseBool" => Some(re_string_validator("strconv", "ParseBool", [], budget))
    "IsPrint" | "IsGraphic" =>
      Some(
        @eval.make_constrained(
          @eval.Value::NumKind(@eval.NumBounds::of_kind(@eval.NumKind::Int)),
          [@eval.ValidatorConstraint::Builtin("strconv", member_name, [])],
          budget,
        ),
      )
    _ => None
  }
}

///|
/// Validates a `strconv` standard library 0-arg validator constraint against `candidate`.
#warnings("-unused_value")
fn validate_strconv_builtin(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  if !args.is_empty() {
    return Fail([
      @eval.CueError::new(
        InvalidArg,
        "strconv.\{fn_name}: validator takes 0 arguments, got \{args.length()}",
      ),
    ])
  }
  let cand = scv_unwrap_constrained(candidate)
  match fn_name {
    "ParseBool" =>
      match cand {
        String(s) =>
          if scv_is_valid_bool_str(s) {
            Pass
          } else {
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "invalid value \"\{s}\" (does not satisfy strconv.ParseBool)",
              ),
            ])
          }
        Top | StringKind(_, _) | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "strconv.ParseBool: candidate must be a string",
            ),
          ])
      }
    "IsPrint" | "IsGraphic" =>
      match cand {
        Int(n) => {
          let ok = match scv_bigint_to_i32_checked(n) {
            Some(cp) =>
              if fn_name == "IsPrint" {
                scv_is_print(cp)
              } else {
                scv_is_graphic(cp)
              }
            None => false
          }
          if ok {
            Pass
          } else {
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "invalid value \{n} (does not satisfy strconv.\{fn_name})",
              ),
            ])
          }
        }
        Top | NumKind(_) | Disjunction(_) =>
          match cand {
            NumKind({ kind: Float, .. }) =>
              Fail([
                @eval.CueError::new(
                  TypeConflict,
                  "strconv.\{fn_name}: candidate must be an int",
                ),
              ])
            _ => Pending
          }
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "strconv.\{fn_name}: candidate must be an int",
            ),
          ])
      }
    _ => Unknown
  }
}

///|
/// Evaluates a call to a CUE `strconv` standard library function.
pub fn eval_strconv_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  for arg in args {
    match arg {
      Bottom(errs) =>
        match @eval.first_resource_limit_error(errs) {
          Some(rl) => return Some(Bottom([rl]))
          None => ()
        }
      _ => ()
    }
  }
  match fn_name {
    "Atoi" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(
        scv_parse_int_impl(
          s,
          BigInt::from_int(10),
          BigInt::from_int(0),
          true,
          false,
          fn_name,
          budget,
        ),
      )
    }
    "ParseInt" | "ParseUint" => {
      match scv_expect_arity(fn_name, args, 3) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let base = match
        scv_expect_int(scv_resolve_arg(args[1], budget), fn_name, "base") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let bits = match
        scv_expect_int(scv_resolve_arg(args[2], budget), fn_name, "bitSize") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(
        scv_parse_int_impl(
          s,
          base,
          bits,
          fn_name == "ParseInt",
          true,
          fn_name,
          budget,
        ),
      )
    }
    "ParseFloat" => {
      match scv_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let bits = match
        scv_expect_int(scv_resolve_arg(args[1], budget), fn_name, "bitSize") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match scv_parse_float(s, bits) {
        Ok(d) => Some(@eval.Value::decimal(d))
        Err(b) => Some(b)
      }
    }
    "ParseBool" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "str") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match s {
        "1" | "t" | "T" | "TRUE" | "true" | "True" =>
          Some(@eval.Value::Bool(true))
        "0" | "f" | "F" | "FALSE" | "false" | "False" =>
          Some(@eval.Value::Bool(false))
        _ =>
          Some(
            @eval.bottom_err(
              InvalidArg,
              "strconv.ParseBool: invalid boolean syntax '\{s}'",
            ),
          )
      }
    }
    "ParseNumber" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(scv_parse_number(s))
    }
    "FormatBool" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let b = match
        scv_expect_bool(scv_resolve_arg(args[0], budget), fn_name, "b") {
        Ok(v) => v
        Err(e) => return Some(e)
      }
      Some(@eval.Value::String(if b { "true" } else { "false" }))
    }
    "FormatInt" | "FormatUint" => {
      match scv_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let i = match
        scv_expect_int(scv_resolve_arg(args[0], budget), fn_name, "i") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      if fn_name == "FormatUint" && i < BigInt::from_int(0) {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "strconv.FormatUint: cannot format negative integer \{i}",
          ),
        )
      }
      let base_bi = match
        scv_expect_int(scv_resolve_arg(args[1], budget), fn_name, "base") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let base = match scv_bigint_to_i32_checked(base_bi) {
        Some(b) if b >= 2 && b <= 36 => b
        _ =>
          return Some(
            @eval.bottom_err(
              InvalidArg,
              "strconv.\{fn_name}: invalid base \{base_bi} (expected 2..36)",
            ),
          )
      }
      match scv_format_int_radix(i, base, budget) {
        Ok(s) => Some(@eval.Value::String(s))
        Err(b) => Some(b)
      }
    }
    "FormatFloat" => {
      match scv_expect_arity(fn_name, args, 4) {
        Some(err) => return Some(err)
        None => ()
      }
      let f_val = scv_resolve_arg(args[0], budget)
      let fmt_bi = match
        scv_expect_codepoint(scv_resolve_arg(args[1], budget), fn_name, "fmt") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let prec_bi = match
        scv_expect_int(scv_resolve_arg(args[2], budget), fn_name, "prec") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let bits_bi = match
        scv_expect_int(scv_resolve_arg(args[3], budget), fn_name, "bitSize") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(scv_format_float(f_val, fmt_bi, prec_bi, bits_bi, budget))
    }
    "Quote" | "QuoteToASCII" | "QuoteToGraphic" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match
        scv_quote(
          s,
          fn_name == "QuoteToASCII",
          fn_name == "QuoteToGraphic",
          budget,
        ) {
        Ok(q) => Some(@eval.Value::String(q))
        Err(b) => Some(b)
      }
    }
    "QuoteRune" | "QuoteRuneToASCII" | "QuoteRuneToGraphic" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let r = match
        scv_expect_int(scv_resolve_arg(args[0], budget), fn_name, "i") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match
        scv_quote_rune(
          r,
          fn_name == "QuoteRuneToASCII",
          fn_name == "QuoteRuneToGraphic",
          budget,
        ) {
        Ok(q) => Some(@eval.Value::String(q))
        Err(b) => Some(b)
      }
    }
    "Unquote" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match scv_unquote(s, budget) {
        Ok(u) => Some(@eval.Value::String(u))
        Err(b) => Some(b)
      }
    }
    "IsPrint" | "IsGraphic" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let r = match
        scv_expect_codepoint(scv_resolve_arg(args[0], budget), fn_name, "r") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match scv_bigint_to_i32_checked(r) {
        Some(cp) =>
          Some(
            @eval.Value::Bool(
              if fn_name == "IsPrint" {
                scv_is_print(cp)
              } else {
                scv_is_graphic(cp)
              },
            ),
          )
        None => Some(@eval.Value::Bool(false))
      }
    }
    _ => None
  }
}
