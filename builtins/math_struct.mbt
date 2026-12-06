///|
fn mth_unwrap_constrained(val : @eval.Value) -> @eval.Value {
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
fn mth_resolve_arg(arg : @eval.Value, budget : @eval.EvalBudget) -> @eval.Value {
  let resolved = @eval.resolve_default(arg, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Bottom([rl])
        None => Bottom(errs)
      }
    _ => mth_unwrap_constrained(resolved)
  }
}

///|
fn mth_expect_arity(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  expected : Int32,
) -> @eval.Value? {
  if args.length() != expected {
    Some(
      @eval.bottom_err(
        InvalidArg,
        "\{pkg}.\{fn_name}: expected \{expected} argument(s), got \{args.length()}",
      ),
    )
  } else {
    None
  }
}

///|
fn mth_expect_number(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
) -> Result[@eval.NumValue, @eval.Value] {
  match val {
    Int(n) => Ok(@eval.NumValue::Int(n))
    Float(d) => Ok(@eval.NumValue::Float(d))
    Bottom(errs) => Err(Bottom(errs))
    Top | NumKind(_) | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "math.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "math.\{fn_name}: \{arg_label} must be a number",
        ),
      )
  }
}

///|
fn mth_bigint_to_finite_double(n : BigInt) -> Result[Double, String] {
  if n.is_zero() {
    return Ok(0.0)
  }
  let zero = BigInt::from_int(0)
  let neg = n < zero
  let abs_n = if neg { -n } else { n }
  if abs_n.bit_length() > 1024 {
    return Err("integer magnitude overflows finite IEEE-754 float")
  }
  let abs_str = abs_n.to_string()
  if abs_str.length() > 350 {
    return Err("integer magnitude overflows finite IEEE-754 float")
  }
  match @eval.parse_decimal_literal(abs_str) {
    Ok(d) =>
      match d.to_double() {
        Ok(v) => Ok(if neg { -v } else { v })
        Err(msg) => Err(msg)
      }
    Err(msg) => Err(msg)
  }
}

///|
fn mth_num_to_double(
  num : @eval.NumValue,
  fn_name : String,
) -> Result[Double, @eval.Value] {
  match num {
    Float(d) =>
      match d.to_double() {
        Ok(v) => Ok(v)
        Err(msg) => Err(@eval.bottom_err(InvalidOp, "math.\{fn_name}: \{msg}"))
      }
    Int(n) =>
      match mth_bigint_to_finite_double(n) {
        Ok(d) => Ok(d)
        Err(msg) => Err(@eval.bottom_err(InvalidOp, "math.\{fn_name}: \{msg}"))
      }
  }
}

///|
fn mth_check_bigint_output_bytes(
  n : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  let limit = budget.limits().max_output_bytes
  if n.is_zero() {
    return match budget.check_output_bytes(1) {
      Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => None
    }
  }
  let zero = BigInt::from_int(0)
  let neg = n < zero
  let sign_bytes = if neg { 1 } else { 0 }
  if limit <= sign_bytes {
    return Some(
      @eval.bottom_err(
        ResourceLimit,
        "output size exceeds limit (\{limit} bytes)",
      ),
    )
  }
  let abs_n = if neg { -n } else { n }
  let avail_digits = limit - sign_bytes
  let bits = abs_n.bit_length()
  let min_digits = (bits - 1).to_int64() * 30102L / 100000L + 1L
  if min_digits > avail_digits.to_int64() {
    return Some(
      @eval.bottom_err(
        ResourceLimit,
        "output size exceeds limit (\{limit} bytes)",
      ),
    )
  }
  let max_digits = bits.to_int64() * 30103L / 100000L + 1L
  if max_digits <= avail_digits.to_int64() {
    return None
  }
  if abs_n >= mth_pow10(avail_digits) {
    Some(
      @eval.bottom_err(
        ResourceLimit,
        "output size exceeds limit (\{limit} bytes)",
      ),
    )
  } else {
    None
  }
}

///|
fn mth_int_rounding(
  fn_name : String,
  num : @eval.NumValue,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let out : BigInt = match num {
    Int(n) => n
    Float(d) =>
      match fn_name {
        "Ceil" =>
          match d.ceil() {
            Ok(v) => v
            Err(msg) =>
              return @eval.bottom_err(InvalidOp, "math.\{fn_name}: \{msg}")
          }
        "Floor" =>
          match d.floor() {
            Ok(v) => v
            Err(msg) =>
              return @eval.bottom_err(InvalidOp, "math.\{fn_name}: \{msg}")
          }
        "Trunc" =>
          match d.trunc() {
            Ok(v) => v
            Err(msg) =>
              return @eval.bottom_err(InvalidOp, "math.\{fn_name}: \{msg}")
          }
        _ =>
          match d.round() {
            Ok(v) => v
            Err(msg) =>
              return @eval.bottom_err(InvalidOp, "math.\{fn_name}: \{msg}")
          }
      }
  }
  match mth_check_bigint_output_bytes(out, budget) {
    Some(err) => err
    None => @eval.Value::Int(out)
  }
}

///|
fn mth_pow10(exp : Int32) -> BigInt {
  let mut result = BigInt::from_int(1)
  let mut base = BigInt::from_int(10)
  let mut e = exp
  while e > 0 {
    if (e & 1) == 1 {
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
fn mth_normalize_abs_bigint(
  n : BigInt,
  budget : @eval.EvalBudget,
) -> Result[(BigInt, Int64), @eval.CueError] {
  let abs_n = if n < BigInt::from_int(0) { -n } else { n }
  if abs_n.is_zero() {
    return Ok((abs_n, 0L))
  }
  let ten = BigInt::from_int(10)
  if !(abs_n % ten).is_zero() {
    return Ok((abs_n, 0L))
  }
  match budget.consume_step() {
    Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let s = abs_n.to_string()
  let mut end = s.length()
  let mut scanned = 0
  while end > 0 && s.code_unit_at(end - 1) == '0' {
    scanned += 1
    if (scanned & 63) == 0 {
      match budget.consume_step() {
        Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
    }
    end -= 1
  }
  let tz = s.length() - end
  let sb = StringBuilder()
  for i in 0..<end {
    if (i & 63) == 0 {
      match budget.consume_step() {
        Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
    }
    sb.write_char(s.code_unit_at(i).to_int().unsafe_to_char())
  }
  match @eval.parse_int_literal(sb.to_string()) {
    Ok(coeff) => Ok((coeff, tz.to_int64()))
    Err(msg) => Err(@eval.CueError::new(InvalidOp, msg))
  }
}

///|
fn mth_bigint_gcd(
  a0 : BigInt,
  b0 : BigInt,
  budget : @eval.EvalBudget,
) -> Result[BigInt, @eval.CueError] {
  let mut a = a0
  let mut b = b0
  while !b.is_zero() {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let rem = a % b
    a = b
    b = rem
  }
  Ok(a)
}

///|
fn mth_is_multiple_of(
  cand : @eval.NumValue,
  mult : @eval.NumValue,
  budget : @eval.EvalBudget,
) -> Result[Bool, @eval.CueError] {
  match (cand, mult) {
    (Int(x), Int(m)) => {
      if m.is_zero() {
        return Err(
          @eval.CueError::new(
            InvalidArg,
            "math.MultipleOf: multiplier must be non-zero",
          ),
        )
      }
      Ok((x % m).is_zero())
    }
    _ => {
      let mult_is_zero = match mult {
        Int(m) => m.is_zero()
        Float(d) => d.is_zero()
      }
      if mult_is_zero {
        return Err(
          @eval.CueError::new(
            InvalidArg,
            "math.MultipleOf: multiplier must be non-zero",
          ),
        )
      }
      let cand_is_zero = match cand {
        Int(x) => x.is_zero()
        Float(d) => d.is_zero()
      }
      if cand_is_zero {
        return Ok(true)
      }
      let (ax, ex) = match cand {
        Float(d) => {
          let c = d.coeff()
          let abs_c = if c < BigInt::from_int(0) { -c } else { c }
          (abs_c, d.exp().to_int64())
        }
        Int(x) =>
          match mth_normalize_abs_bigint(x, budget) {
            Ok(pair) => pair
            Err(e) => return Err(e)
          }
      }
      let (am, em) = match mult {
        Float(d) => {
          let c = d.coeff()
          let abs_c = if c < BigInt::from_int(0) { -c } else { c }
          (abs_c, d.exp().to_int64())
        }
        Int(m) =>
          match mth_normalize_abs_bigint(m, budget) {
            Ok(pair) => pair
            Err(e) => return Err(e)
          }
      }
      let delta = ex - em
      if delta < 0L {
        return Ok(false)
      }
      let g = match mth_bigint_gcd(ax, am, budget) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      let mut den = am / g
      let two = BigInt::from_int(2)
      let mut c2 = 0L
      while (den % two).is_zero() {
        match budget.consume_step() {
          Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        den = den / two
        c2 += 1L
        if c2 > delta {
          return Ok(false)
        }
      }
      let five = BigInt::from_int(5)
      let mut c5 = 0L
      while (den % five).is_zero() {
        match budget.consume_step() {
          Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        den = den / five
        c5 += 1L
        if c5 > delta {
          return Ok(false)
        }
      }
      Ok(den == BigInt::from_int(1))
    }
  }
}

///|
fn mth_ldexp(x : Double, exp2 : Int32) -> Double {
  if x == 0.0 || x.is_nan() || x.is_inf() {
    return x
  }
  let mut v = x
  let mut e = exp2
  while e > 1023 {
    v = v * 0x7FE0_0000_0000_0000UL.reinterpret_as_double()
    e -= 1023
    if v.is_inf() {
      return v
    }
  }
  while e < -1022 {
    v = v * 0x0010_0000_0000_0000UL.reinterpret_as_double()
    e += 1022
    if v == 0.0 {
      return v
    }
  }
  let scale_bits = (e + 1023).to_uint64() << 52
  v * scale_bits.reinterpret_as_double()
}

///|
fn mth_ln(x : Double) -> Double {
  let ln2_hi = 0.6931471803691238
  let ln2_lo = 1.9082149292705877e-10
  let mut v = x
  let mut k = 0
  let bits0 = v.reinterpret_as_uint64()
  if ((bits0 >> 52) & 0x7FFUL) == 0UL {
    v = v * 18014398509481984.0 // 2^54 for subnormal normalization
    k -= 54
  }
  let bits = v.reinterpret_as_uint64()
  let exp_bits = ((bits >> 52) & 0x7FFUL).to_int()
  k += exp_bits - 1023
  let mant_bits = (bits & 0x000F_FFFF_FFFF_FFFFUL) | 0x3FF0_0000_0000_0000UL
  let mut m = mant_bits.reinterpret_as_double()
  if m > 1.4142135623730951 {
    m = m * 0.5
    k += 1
  }
  let t = (m - 1.0) / (m + 1.0)
  let t2 = t * t
  let mut term = t
  let mut sum = t
  let mut denom = 3.0
  for _ in 0..<12 {
    term = term * t2
    sum = sum + term / denom
    denom = denom + 2.0
  }
  let kd = k.to_double()
  kd * ln2_hi + (kd * ln2_lo + 2.0 * sum)
}

///|
fn mth_exp(z : Double) -> Double {
  if z > 709.782712893384 {
    return 1.0 / 0.0
  }
  if z < -745.1332191019412 {
    return 0.0
  }
  let inv_ln2 = 1.4426950408889634
  let ln2_hi = 0.6931471803691238
  let ln2_lo = 1.9082149292705877e-10
  let n_bi = match @eval.Decimal::from_double(z * inv_ln2) {
    Ok(zd) =>
      match zd.round() {
        Ok(r) => r
        Err(_) => BigInt::from_int(0)
      }
    Err(_) => BigInt::from_int(0)
  }
  let n = n_bi.to_int()
  let nd = n.to_double()
  let r = z - nd * ln2_hi - nd * ln2_lo
  let mut term = 1.0
  let mut sum = 1.0
  for i in 1..<=16 {
    term = term * r / i.to_double()
    sum = sum + term
  }
  mth_ldexp(sum, n)
}

///|
fn mth_pow_uint(base : Double, exp : Int32) -> Double {
  let mut res = 1.0
  let mut b = base
  let mut e = exp
  while e > 0 {
    if (e & 1) == 1 {
      res = res * b
    }
    e = e >> 1
    if e > 0 {
      b = b * b
    }
  }
  res
}

///|
fn mth_try_exact_decimal_pow(
  nx : @eval.NumValue,
  ny : @eval.NumValue,
  budget : @eval.EvalBudget,
) -> Result[@eval.Decimal?, @eval.CueError] {
  let zero = BigInt::from_int(0)
  let max_exp = BigInt::from_int(256)
  let exp_bi : BigInt? = match ny {
    Int(e) => if e >= zero && e <= max_exp { Some(e) } else { None }
    Float(d) =>
      if d.is_exact_int() {
        match d.trunc() {
          Ok(e) => if e >= zero && e <= max_exp { Some(e) } else { None }
          Err(_) => None
        }
      } else {
        None
      }
  }
  let exp_n = match exp_bi {
    Some(e) => e.to_int()
    None => return Ok(None)
  }
  let base_dec = match nx {
    Int(n) =>
      match @eval.Decimal::from_bigint(n) {
        Ok(d) => d
        Err(_) => return Ok(None)
      }
    Float(d) => d
  }
  let one = match @eval.Decimal::from_bigint(BigInt::from_int(1)) {
    Ok(d) => d
    Err(_) => return Ok(None)
  }
  if exp_n == 0 {
    return Ok(Some(one))
  }
  if base_dec.is_zero() {
    return Ok(Some(@eval.Decimal::zero()))
  }
  if base_dec == one {
    return Ok(Some(one))
  }
  let mut acc = one
  let mut power = base_dec
  let mut e = exp_n
  while e > 0 {
    match budget.consume_step() {
      Err(rl) => return Err(@eval.CueError::new(ResourceLimit, rl.message()))
      Ok(_) => ()
    }
    if (e & 1) == 1 {
      match acc.mul(power) {
        Ok(next) => acc = next
        Err(_) => return Ok(None)
      }
    }
    e = e >> 1
    if e > 0 {
      match power.mul(power) {
        Ok(next) => power = next
        Err(_) => return Ok(None)
      }
    }
  }
  Ok(Some(acc))
}

///|
fn mth_num_to_decimal(nx : @eval.NumValue) -> Result[@eval.Decimal, String] {
  match nx {
    Int(n) => @eval.Decimal::from_bigint(n)
    Float(d) => Ok(d)
  }
}

///|
fn mth_dec_log10_bounds(d : @eval.Decimal) -> (Int64, Int64) {
  let raw = d.coeff().to_string()
  let digits_len = if d.is_negative() && raw.length() > 0 {
    raw.length() - 1
  } else {
    raw.length()
  }
  let eff_len = if digits_len > 0 { digits_len } else { 1 }
  let exp64 = d.exp().to_int64()
  (exp64 + (eff_len - 1).to_int64(), exp64 + eff_len.to_int64())
}

///|
fn mth_pow_near_one(
  nx_dec : @eval.Decimal,
  ny_dec : @eval.Decimal,
  is_neg_base : Bool,
  y_is_int : Bool,
  y_is_odd : Bool,
) -> Result[Double, String] {
  if is_neg_base && !y_is_int {
    return Ok(0.0 / 0.0)
  }
  let one = @eval.Decimal::from_bigint(BigInt::from_int(1)).unwrap()
  let abs_nx = nx_dec.abs()
  let diff = match abs_nx.sub(one) {
    Ok(d) => d
    Err(msg) => return Err(msg)
  }
  let sign = if is_neg_base && y_is_odd { -1.0 } else { 1.0 }
  let (lo_d, hi_d) = mth_dec_log10_bounds(diff)
  let (lo_y, hi_y) = mth_dec_log10_bounds(ny_dec)
  let prod_lo = lo_d + lo_y
  let prod_hi = hi_d + hi_y
  let prod_is_neg = diff.is_negative() != ny_dec.is_negative()
  if prod_hi <= -20L {
    // |(|base|-1) * exp| < 10^-20: exp((|base|-1) * exp) rounds cleanly to 1.0 in IEEE-754 Double.
    return Ok(sign * 1.0)
  }
  if prod_lo >= 5L {
    // |(|base|-1) * exp| >= 10^5: guaranteed overflow/underflow in Double.
    return Ok(if prod_is_neg { 0.0 } else { sign * (1.0 / 0.0) })
  }
  match diff.mul(ny_dec) {
    Ok(prod) =>
      match prod.to_double() {
        Ok(p) => Ok(sign * mth_exp(p))
        Err(msg) => Err(msg)
      }
    Err(msg) => Err(msg)
  }
}

///|
fn mth_pow_exact_num(
  nx : @eval.NumValue,
  ny : @eval.NumValue,
  fn_name : String,
) -> Result[Double, String] {
  let nx_dec = match mth_num_to_decimal(nx) {
    Ok(d) => d
    Err(msg) => return Err(msg)
  }
  let ny_dec = match mth_num_to_decimal(ny) {
    Ok(d) => d
    Err(msg) => return Err(msg)
  }
  if ny_dec.is_zero() {
    return Ok(1.0)
  }
  let one = @eval.Decimal::from_bigint(BigInt::from_int(1)).unwrap()
  let neg_one = @eval.Decimal::from_bigint(BigInt::from_int(-1)).unwrap()
  if nx_dec == one {
    return Ok(1.0)
  }
  if nx_dec.is_zero() {
    if ny_dec.is_negative() {
      return Ok(1.0 / 0.0)
    }
    return Ok(0.0)
  }
  let y_is_int = ny_dec.is_exact_int()
  let y_is_odd = if !y_is_int || ny_dec.exp() > 0 {
    false
  } else {
    !(ny_dec.coeff() & BigInt::from_int(1)).is_zero()
  }
  if nx_dec == neg_one {
    if !y_is_int {
      return Ok(0.0 / 0.0)
    }
    return Ok(if y_is_odd { -1.0 } else { 1.0 })
  }
  if ny_dec == one {
    return match nx_dec.to_double() {
      Ok(d) => Ok(d)
      Err(_) => Err("\{fn_name}: value overflows finite 64-bit float")
    }
  }
  let x = match nx_dec.to_double() {
    Ok(d) => d
    Err(_) => return Err("\{fn_name}: value overflows finite 64-bit float")
  }
  let is_neg_base = nx_dec.is_negative()
  if x == 1.0 || x == -1.0 {
    // Exact nx_dec != ±1 rounded to ±1.0 in Double: evaluate via exact delta |nx|-1.
    return mth_pow_near_one(nx_dec, ny_dec, is_neg_base, y_is_int, y_is_odd)
  }
  if x == 0.0 {
    // Tiny non-zero |nx| underflowed Double: resolve extreme exponents cleanly or fail closed if indeterminate.
    if is_neg_base && !y_is_int {
      return Ok(0.0 / 0.0)
    }
    let sign = if is_neg_base && y_is_odd { -1.0 } else { 1.0 }
    let (lo_y, hi_y) = mth_dec_log10_bounds(ny_dec)
    if hi_y <= -25L {
      return Ok(sign * 1.0)
    }
    if lo_y >= 1L {
      return Ok(if ny_dec.is_negative() { sign * (1.0 / 0.0) } else { 0.0 })
    }
    return Err("exponentiation underflow/indeterminate for sub-double base")
  }
  if y_is_int {
    match ny_dec.trunc() {
      Ok(exp_big) => {
        let sign = if x < 0.0 && y_is_odd { -1.0 } else { 1.0 }
        let ax = x.abs()
        let is_neg_exp = exp_big < BigInt::from_int(0)
        let abs_exp = if is_neg_exp { -exp_big } else { exp_big }
        if abs_exp <= BigInt::from_int(2048) {
          let mag = mth_pow_uint(ax, abs_exp.to_int())
          if !mag.is_inf() && mag != 0.0 {
            return Ok(if is_neg_exp { sign / mag } else { sign * mag })
          }
        }
        match mth_bigint_to_finite_double(exp_big) {
          Ok(y) => return Ok(sign * mth_exp(y * mth_ln(ax)))
          Err(_) =>
            return Ok(
              if ax > 1.0 {
                if is_neg_exp {
                  0.0
                } else {
                  sign * (1.0 / 0.0)
                }
              } else if is_neg_exp {
                sign * (1.0 / 0.0)
              } else {
                0.0
              },
            )
        }
      }
      Err(_) => {
        let sign = if x < 0.0 && y_is_odd { -1.0 } else { 1.0 }
        let ax = x.abs()
        let is_neg_exp = ny_dec.is_negative()
        return Ok(
          if ax > 1.0 {
            if is_neg_exp {
              0.0
            } else {
              sign * (1.0 / 0.0)
            }
          } else if is_neg_exp {
            sign * (1.0 / 0.0)
          } else {
            0.0
          },
        )
      }
    }
  }
  let y = match ny_dec.to_double() {
    Ok(v) => v
    Err(msg) => return Err(msg)
  }
  if y == 0.5 && x >= 0.0 {
    return Ok(x.sqrt())
  }
  if y == -0.5 && x > 0.0 {
    return Ok(1.0 / x.sqrt())
  }
  if x < 0.0 {
    return Ok(0.0 / 0.0)
  }
  Ok(mth_exp(y * mth_ln(x)))
}

///|
/// Evaluates a non-call constant/member access on the CUE `math` standard library package.
pub fn eval_math_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match member_name {
    "Pi" => Some(@eval.Value::float(3.141592653589793))
    "E" => Some(@eval.Value::float(2.718281828459045))
    "Phi" => Some(@eval.Value::float(1.618033988749895))
    "Sqrt2" => Some(@eval.Value::float(1.4142135623730951))
    "Ln2" => Some(@eval.Value::float(0.6931471805599453))
    "Ln10" => Some(@eval.Value::float(2.302585092994046))
    "Log2E" => Some(@eval.Value::float(1.4426950408889634))
    "Log10E" => Some(@eval.Value::float(0.4342944819032518))
    _ => None
  }
}

///|
fn mth_scan_args_limit(args : Array[@eval.Value]) -> @eval.Value? {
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
  None
}

///|
/// Evaluates a call to a CUE `math` standard library function.
pub fn eval_math_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match mth_scan_args_limit(args) {
    Some(rl) => return Some(rl)
    None => ()
  }
  match fn_name {
    "Abs" => {
      match mth_expect_arity("math", fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let num = match
        mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match num {
        Int(n) => {
          let zero = BigInt::from_int(0)
          Some(@eval.Value::Int(if n < zero { -n } else { n }))
        }
        Float(d) => Some(@eval.Value::decimal(d.abs()))
      }
    }
    "Ceil" | "Floor" | "Round" => {
      match mth_expect_arity("math", fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let num = match
        mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(mth_int_rounding(fn_name, num, budget))
    }
    "Pow" => {
      match mth_expect_arity("math", fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let nx = match
        mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let ny = match
        mth_expect_number(mth_resolve_arg(args[1], budget), fn_name, "y") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match mth_try_exact_decimal_pow(nx, ny, budget) {
        Ok(Some(dec_res)) => return Some(@eval.Value::decimal(dec_res))
        Err(rl_err) => return Some(Bottom([rl_err]))
        Ok(None) => ()
      }
      match mth_pow_exact_num(nx, ny, fn_name) {
        Ok(v) => Some(@eval.Value::float(v))
        Err(msg) => Some(@eval.bottom_err(InvalidOp, "math.Pow: \{msg}"))
      }
    }
    "Sqrt" => {
      match mth_expect_arity("math", fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let nx = match
        mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let x = match mth_num_to_double(nx, fn_name) {
        Ok(d) => d
        Err(b) => return Some(b)
      }
      if x < 0.0 {
        return Some(
          @eval.bottom_err(
            InvalidOp,
            "math.Sqrt: cannot take square root of negative number",
          ),
        )
      }
      Some(@eval.Value::float(x.sqrt()))
    }
    "MultipleOf" => {
      match mth_expect_arity("math", fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let mult = match
        mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "m") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let stored : @eval.Value = match mult {
        Int(n) =>
          if n.is_zero() {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "math.MultipleOf: multiplier must be non-zero",
              ),
            )
          } else {
            @eval.Value::Int(n)
          }
        Float(d) =>
          if d.is_zero() {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "math.MultipleOf: multiplier must be non-zero",
              ),
            )
          } else {
            @eval.Value::decimal(d)
          }
      }
      Some(
        @eval.make_constrained(
          @eval.Value::NumKind(@eval.NumBounds::of_kind(@eval.NumKind::Number)),
          [@eval.ValidatorConstraint::Builtin("math", "MultipleOf", [stored])],
          budget,
        ),
      )
    }
    _ => None
  }
}

///|
/// Validates a `math` standard library validator constraint against `candidate`.
pub fn validate_math_builtin(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match fn_name {
    "MultipleOf" => {
      if args.length() != 1 {
        return Fail([
          @eval.CueError::new(
            InvalidArg,
            "math.MultipleOf: expected 1 argument, got \{args.length()}",
          ),
        ])
      }
      let mult : @eval.NumValue = match mth_unwrap_constrained(args[0]) {
        Int(n) => @eval.NumValue::Int(n)
        Float(d) => @eval.NumValue::Float(d)
        _ =>
          return Fail([
            @eval.CueError::new(
              InvalidArg,
              "math.MultipleOf: multiplier must be a concrete number",
            ),
          ])
      }
      let cand = mth_unwrap_constrained(candidate)
      match cand {
        Int(x) =>
          match mth_is_multiple_of(@eval.NumValue::Int(x), mult, budget) {
            Ok(true) => Pass
            Ok(false) =>
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "math.MultipleOf: \{x} is not a multiple of \{mult.format()}",
                ),
              ])
            Err(err) => Fail([err])
          }
        Float(d) =>
          match mth_is_multiple_of(@eval.NumValue::Float(d), mult, budget) {
            Ok(true) => Pass
            Ok(false) =>
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "math.MultipleOf: \{d.format_cue()} is not a multiple of \{mult.format()}",
                ),
              ])
            Err(err) => Fail([err])
          }
        Top | NumKind(_) | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "math.MultipleOf: candidate must be a number",
            ),
          ])
      }
    }
    _ => Unknown
  }
}

///|
fn st_expect_int(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
) -> Result[BigInt, @eval.Value] {
  match val {
    Int(n) => Ok(n)
    Bottom(errs) => Err(Bottom(errs))
    Top | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "struct.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err(
            @eval.bottom_err(
              InvalidArg,
              "struct.\{fn_name}: \{arg_label} must be an integer",
            ),
          )
        Int | Number =>
          Err(
            @eval.bottom_err(
              Incomplete,
              "struct.\{fn_name}: incomplete \{arg_label} argument",
            ),
          )
      }
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "struct.\{fn_name}: \{arg_label} must be an integer",
        ),
      )
  }
}

///|
fn st_count_regular_normal_fields(s : @eval.StructValue) -> Int32 {
  let mut count = 0
  for f in s.fields {
    if f.kind == @syntax.IdentKind::Regular &&
      f.constraint == @syntax.FieldConstraint::Normal {
      count += 1
    }
  }
  count
}

///|
fn st_max_possible_regular_fields(s : @eval.StructValue) -> Int32? {
  if s.closed_rules.is_empty() || s.allow_ellipsis {
    return None
  }
  let mut allowed : Array[String]? = None
  for rule in s.closed_rules {
    if !rule.allow_all && rule.patterns.is_empty() {
      match allowed {
        None => {
          let uniq : Array[String] = []
          for name in rule.fields {
            if !uniq.contains(name) {
              uniq.push(name)
            }
          }
          allowed = Some(uniq)
        }
        Some(prev) => {
          let next : Array[String] = []
          for name in prev {
            if rule.fields.contains(name) {
              next.push(name)
            }
          }
          allowed = Some(next)
        }
      }
    }
  }
  match allowed {
    Some(names) => Some(names.length())
    None => None
  }
}

///|
/// Evaluates a call to a CUE `struct` standard library function.
pub fn eval_struct_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match mth_scan_args_limit(args) {
    Some(rl) => return Some(rl)
    None => ()
  }
  match fn_name {
    "MinFields" | "MaxFields" => {
      match mth_expect_arity("struct", fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let n = match
        st_expect_int(mth_resolve_arg(args[0], budget), fn_name, "limit") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      if n < BigInt::from_int(0) {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "struct.\{fn_name}: negative field limit \{n}",
          ),
        )
      }
      Some(
        @eval.make_constrained(
          @eval.Value::Struct(@eval.StructValue::normalized([], [], [], true)),
          [
            @eval.ValidatorConstraint::Builtin("struct", fn_name, [
              @eval.Value::Int(n),
            ]),
          ],
          budget,
        ),
      )
    }
    _ => None
  }
}

///|
/// Validates a `struct` standard library validator constraint against `candidate`.
pub fn validate_struct_builtin(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match fn_name {
    "MinFields" | "MaxFields" => {
      if args.length() != 1 {
        return Fail([
          @eval.CueError::new(
            InvalidArg,
            "struct.\{fn_name}: expected 1 argument, got \{args.length()}",
          ),
        ])
      }
      let limit = match mth_unwrap_constrained(args[0]) {
        Int(n) =>
          if n < BigInt::from_int(0) {
            return Fail([
              @eval.CueError::new(
                InvalidArg,
                "struct.\{fn_name}: negative field limit \{n}",
              ),
            ])
          } else {
            n
          }
        _ =>
          return Fail([
            @eval.CueError::new(
              InvalidArg,
              "struct.\{fn_name}: limit must be a non-negative integer",
            ),
          ])
      }
      let cand = mth_unwrap_constrained(candidate)
      match cand {
        Struct(s) => {
          let count = st_count_regular_normal_fields(s)
          let count_bi = BigInt::from_int(count)
          if fn_name == "MinFields" {
            if count_bi >= limit {
              Pass
            } else {
              match st_max_possible_regular_fields(s) {
                Some(max_f) =>
                  if BigInt::from_int(max_f) < limit {
                    Fail([
                      @eval.CueError::new(
                        ValueConflict,
                        "struct.MinFields(\{limit}): closed struct has \{count} field(s) and can have at most \{max_f}",
                      ),
                    ])
                  } else {
                    Pending
                  }
                None => Pending
              }
            }
          } else if count_bi > limit {
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "struct.MaxFields(\{limit}): struct has \{count} field(s)",
              ),
            ])
          } else {
            Pass
          }
        }
        Top | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "struct.\{fn_name}: candidate must be a struct",
            ),
          ])
      }
    }
    _ => Unknown
  }
}
