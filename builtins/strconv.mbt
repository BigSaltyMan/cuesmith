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
fn scv_is_print(cp : Int32) -> Bool {
  if cp < 0x20 || (cp >= 0x7F && cp <= 0x9F) {
    false
  } else if cp >= 0xD800 && cp <= 0xDFFF {
    false
  } else {
    cp <= 0x10FFFF
  }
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
fn scv_quote(
  s : String,
  ascii_only : Bool,
  budget : @eval.EvalBudget,
) -> Result[String, @eval.Value] {
  let sb = StringBuilder()
  sb.write_char('"')
  for ch in s {
    match budget.consume_step() {
      Err(e) => return Err(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let code = ch.to_int()
    if ch == '"' {
      sb.write_string("\\\"")
    } else if ch == '\\' {
      sb.write_string("\\\\")
    } else if code == 0x07 {
      sb.write_string("\\a")
    } else if code == 0x08 {
      sb.write_string("\\b")
    } else if code == 0x0C {
      sb.write_string("\\f")
    } else if ch == '\n' {
      sb.write_string("\\n")
    } else if ch == '\r' {
      sb.write_string("\\r")
    } else if ch == '\t' {
      sb.write_string("\\t")
    } else if code == 0x0B {
      sb.write_string("\\v")
    } else if code < 0x20 || code == 0x7F {
      sb.write_string("\\x")
      scv_write_hex(sb, code, 2)
    } else if ascii_only && code >= 0x80 {
      if code <= 0xFFFF {
        sb.write_string("\\u")
        scv_write_hex(sb, code, 4)
      } else {
        sb.write_string("\\U")
        scv_write_hex(sb, code, 8)
      }
    } else {
      sb.write_char(ch)
    }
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
    "Quote" | "QuoteToASCII" => {
      match scv_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let s = match
        scv_expect_string(scv_resolve_arg(args[0], budget), fn_name, "s") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match scv_quote(s, fn_name == "QuoteToASCII", budget) {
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
        Some(cp) => Some(@eval.Value::Bool(scv_is_print(cp)))
        None => Some(@eval.Value::Bool(false))
      }
    }
    _ => None
  }
}
