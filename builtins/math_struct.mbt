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
  let approx_digits = abs_n.bit_length() / 3 + 1
  let pre_steps = approx_digits / 64 + 1
  for _ in 0..<pre_steps {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
  }
  let s = abs_n.to_string()
  let mut end = s.length()
  while end > 0 && s.code_unit_at(end - 1) == '0' {
    end -= 1
  }
  let tz = s.length() - end
  let sb = StringBuilder()
  for i in 0..<end {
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

// Third-Party Implementation Notice (Natural Log & Exponential Range Reduction):
// `mth_ln` and `mth_exp` below reuse IEEE-754 range-reduction constants
// (`ln2_hi`, `ln2_lo`, `inv_ln2`, subnormal `2^54` scaling, and exp
// overflow/underflow thresholds) from the Go standard library `src/math/log.go`
// and `src/math/exp.go` (Go 1.23.4; Copyright 2009 The Go Authors,
// `SPDX-License-Identifier: BSD-3-Clause`, see `LICENSES/Go-BSD-3-Clause.txt`
// and `NOTICE`), which derive from FreeBSD/Sun fdlibm `e_log.c` (1993) and
// `e_exp.c` (2004) (see `LICENSES/fdlibm-Sun.txt`, `LICENSES/fdlibm-Sun-2004.txt`,
// and `NOTICE`). The reduced-argument series loops in both functions are
// CueSmith's own Apache-2.0 implementations.
//
// Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
// Developed at SunPro, a Sun Microsystems, Inc. business.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.
//
// Copyright (C) 2004 by Sun Microsystems, Inc. All rights reserved.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.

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
fn mth_expect_int(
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
          "math.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err(
            @eval.bottom_err(
              InvalidArg,
              "math.\{fn_name}: \{arg_label} must be an integer",
            ),
          )
        Int | Number =>
          Err(
            @eval.bottom_err(
              Incomplete,
              "math.\{fn_name}: incomplete \{arg_label} argument",
            ),
          )
      }
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "math.\{fn_name}: \{arg_label} must be an integer",
        ),
      )
  }
}

///|
fn mth_dec_const(raw : String) -> @eval.Value {
  match @eval.parse_decimal_literal(raw) {
    Ok(d) => @eval.Value::decimal(d)
    Err(msg) => @eval.bottom_err(InvalidOp, "math constant: \{msg}")
  }
}

///|
fn mth_double_result(fn_name : String, val : Double) -> @eval.Value {
  if val.is_nan() || val.is_inf() {
    @eval.bottom_err(
      InvalidOp,
      "math.\{fn_name}: result is not a finite number",
    )
  } else {
    @eval.Value::float(val)
  }
}

///|
fn mth_unary_double(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
  f : (Double) -> Double,
) -> @eval.Value {
  match mth_expect_arity("math", fn_name, args, 1) {
    Some(err) => return err
    None => ()
  }
  let nx = match
    mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "x") {
    Ok(v) => v
    Err(b) => return b
  }
  let x = match mth_num_to_double(nx, fn_name) {
    Ok(d) => d
    Err(b) => return b
  }
  mth_double_result(fn_name, f(x))
}

///|
fn mth_binary_double(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
  x_label : String,
  y_label : String,
  f : (Double, Double) -> Double,
) -> @eval.Value {
  match mth_expect_arity("math", fn_name, args, 2) {
    Some(err) => return err
    None => ()
  }
  let nx = match
    mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, x_label) {
    Ok(v) => v
    Err(b) => return b
  }
  let ny = match
    mth_expect_number(mth_resolve_arg(args[1], budget), fn_name, y_label) {
    Ok(v) => v
    Err(b) => return b
  }
  let x = match mth_num_to_double(nx, fn_name) {
    Ok(d) => d
    Err(b) => return b
  }
  let y = match mth_num_to_double(ny, fn_name) {
    Ok(d) => d
    Err(b) => return b
  }
  mth_double_result(fn_name, f(x, y))
}

///|
fn mth_round_to_even_num(
  num : @eval.NumValue,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let out : BigInt = match num {
    Int(n) => n
    Float(d) =>
      if d.is_zero() {
        BigInt::from_int(0)
      } else {
        let q = match d.trunc() {
          Ok(v) => v
          Err(msg) =>
            return @eval.bottom_err(InvalidOp, "math.RoundToEven: \{msg}")
        }
        if d.exp() >= 0 {
          q
        } else {
          let frac_digits = -d.exp()
          let neg = d.is_negative()
          let abs_c = if neg { -d.coeff() } else { d.coeff() }
          let digits = abs_c.to_string()
          let len = digits.length()
          if frac_digits > len {
            BigInt::from_int(0)
          } else {
            let split_at = len - frac_digits
            let d0 = digits.code_unit_at(split_at)
            if d0 < '5' {
              q
            } else if d0 > '5' {
              if neg {
                q - BigInt::from_int(1)
              } else {
                q + BigInt::from_int(1)
              }
            } else {
              let mut exact_half = true
              for i in (split_at + 1)..<len {
                if digits.code_unit_at(i) != '0' {
                  exact_half = false
                  break
                }
              }
              if !exact_half {
                if neg {
                  q - BigInt::from_int(1)
                } else {
                  q + BigInt::from_int(1)
                }
              } else if !(q & BigInt::from_int(1)).is_zero() {
                if neg {
                  q - BigInt::from_int(1)
                } else {
                  q + BigInt::from_int(1)
                }
              } else {
                q
              }
            }
          }
        }
      }
  }
  match mth_check_bigint_output_bytes(out, budget) {
    Some(err) => err
    None => @eval.Value::Int(out)
  }
}

// Third-Party Implementation Notice (Jacobi / IEEE-754 helpers / Mod / Remainder):
// `mth_jacobi`, `mth_frexp`, `mth_ilogb_int`, `mth_mod`, and `mth_remainder`
// below follow algorithms from the Go standard library (`src/math/big/int.go`,
// `src/math/frexp.go`, `src/math/logb.go`, `src/math/mod.go`,
// `src/math/remainder.go`; Go 1.23.4, BSD-3-Clause, see
// `LICENSES/Go-BSD-3-Clause.txt` and `NOTICE`), with `mth_remainder` also
// preserving the FreeBSD/Sun fdlibm `e_remainder.c` notice (see
// `LICENSES/fdlibm-Sun.txt` and `NOTICE`):
//
// Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
// Developed at SunPro, a Sun Microsystems, Inc. business.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.
//
// Source-file copyrights:
// Copyright 2009 The Go Authors. All rights reserved. (`int.go`, `frexp.go`)
// Copyright 2009-2010 The Go Authors. All rights reserved. (`mod.go`)
// Copyright 2010 The Go Authors. All rights reserved. (`logb.go`, `remainder.go`)

///|
fn mth_jacobi(
  a0 : BigInt,
  b0 : BigInt,
  budget : @eval.EvalBudget,
) -> Result[Int32, @eval.CueError] {
  let zero = BigInt::from_int(0)
  let one = BigInt::from_int(1)
  let three = BigInt::from_int(3)
  let seven = BigInt::from_int(7)
  let mask30 = BigInt::from_int(0x3FFF_FFFF)
  if (b0 & one).is_zero() {
    return Err(
      @eval.CueError::new(
        InvalidArg,
        "math.Jacobi: invalid 2nd argument: need odd integer",
      ),
    )
  }
  let mut a = a0
  let mut b = b0
  let mut j = 1
  if b < zero {
    if a < zero {
      j = -j
    }
    b = -b
  }
  while true {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if b == one {
      return Ok(j)
    }
    if a.is_zero() {
      return Ok(0)
    }
    a = a % b
    if a < zero {
      a = a + b
    }
    if a.is_zero() {
      return Ok(0)
    }
    let mut s = 0
    while (a & mask30).is_zero() {
      match budget.consume_step() {
        Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      a = a >> 30
      s += 30
    }
    while (a & one).is_zero() {
      a = a >> 1
      s += 1
    }
    let b_mod8 = (b & seven).to_int()
    if (s & 1) != 0 && (b_mod8 == 3 || b_mod8 == 5) {
      j = -j
    }
    if (a & three).to_int() == 3 && (b & three).to_int() == 3 {
      j = -j
    }
    let tmp = b
    b = a
    a = tmp
  }
  Ok(j)
}

///|
fn mth_frexp(x : Double) -> (Double, Int32) {
  if x == 0.0 {
    return (x, 0)
  }
  let mut v = x.abs()
  let mut exp = 0
  let bits0 = v.reinterpret_as_uint64()
  if ((bits0 >> 52) & 0x7FFUL) == 0UL {
    v = v * 18014398509481984.0 // 2^54
    exp -= 54
  }
  let bits = v.reinterpret_as_uint64()
  exp += ((bits >> 52) & 0x7FFUL).to_int() - 1022
  let frac_bits = (bits & 0x800F_FFFF_FFFF_FFFFUL) | 0x3FE0_0000_0000_0000UL
  let frac = frac_bits.reinterpret_as_double()
  (if x < 0.0 { -frac } else { frac }, exp)
}

///|
fn mth_ilogb_int(x : Double) -> Int32 {
  if x == 0.0 {
    return -2147483648
  }
  let mut v = x.abs()
  let mut exp = 0
  let bits0 = v.reinterpret_as_uint64()
  if ((bits0 >> 52) & 0x7FFUL) == 0UL {
    v = v * 18014398509481984.0
    exp -= 54
  }
  let bits = v.reinterpret_as_uint64()
  exp + ((bits >> 52) & 0x7FFUL).to_int() - 1023
}

///|
fn mth_copysign(x : Double, y : Double) -> Double {
  let mag = x.reinterpret_as_uint64() & 0x7FFF_FFFF_FFFF_FFFFUL
  let sign = y.reinterpret_as_uint64() & 0x8000_0000_0000_0000UL
  (mag | sign).reinterpret_as_double()
}

///|
fn mth_dim(x : Double, y : Double) -> Double {
  let d = x - y
  if d > 0.0 {
    d
  } else {
    0.0
  }
}

///|
fn mth_mod(
  x : Double,
  y : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if y == 0.0 || x.is_inf() || x.is_nan() || y.is_nan() {
    return Ok(0.0 / 0.0)
  }
  if y.is_inf() {
    return Ok(x)
  }
  let x_abs = x.abs()
  let y_abs = y.abs()
  if x_abs < y_abs {
    return Ok(x)
  }
  if x_abs == y_abs {
    return Ok(0.0)
  }
  let (y_fr, y_exp) = mth_frexp(y_abs)
  let mut r = x_abs
  while r >= y_abs {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let (r_fr, r_exp) = mth_frexp(r)
    let mut d = r_exp - y_exp
    if r_fr < y_fr {
      d -= 1
    }
    r = r - @math.scalbn(y_abs, d)
  }
  Ok(if x < 0.0 { -r } else { r })
}

///|
fn mth_remainder(
  x : Double,
  y : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if y == 0.0 || x.is_inf() || x.is_nan() || y.is_nan() {
    return Ok(0.0 / 0.0)
  }
  if y.is_inf() {
    return Ok(x)
  }
  let sign = x < 0.0
  let mut x_abs = x.abs()
  let y_abs = y.abs()
  if x_abs == y_abs {
    return Ok(0.0)
  }
  let tiny = 4.45014771701440276618e-308 // 2^-1021
  let half_max = 8.98846567431157953864e+307 // DBL_MAX / 2
  if y_abs <= half_max {
    x_abs = match mth_mod(x_abs, y_abs + y_abs, budget) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
  }
  if y_abs < tiny {
    if x_abs + x_abs > y_abs {
      x_abs -= y_abs
      if x_abs + x_abs >= y_abs {
        x_abs -= y_abs
      }
    }
  } else {
    let y_half = 0.5 * y_abs
    if x_abs > y_half {
      x_abs -= y_abs
      if x_abs >= y_half {
        x_abs -= y_abs
      }
    }
  }
  Ok(if sign { -x_abs } else { x_abs })
}

// Third-Party Implementation Notice (Erf / Erfc):
// `mth_erfcx_large`, `mth_erf_small_p_over_q`, `mth_erf_mid_p_over_q`,
// `mth_erfc_large_tail`, `mth_erf`, and `mth_erfc` below are adapted from the
// Go standard library `src/math/erf.go` (Go 1.23.4; Copyright 2010 The Go
// Authors, BSD-3-Clause, see `LICENSES/Go-BSD-3-Clause.txt`), which is in turn
// derived from FreeBSD/Sun fdlibm `s_erf.c` (see `LICENSES/fdlibm-Sun.txt` and
// `NOTICE`):
//
// Copyright (C) 1993 by Sun Microsystems, Inc. All rights reserved.
// Developed at SunPro, a Sun Microsystems, Inc. business.
// Permission to use, copy, modify, and distribute this
// software is freely granted, provided that this notice
// is preserved.

///|
fn mth_erfcx_large(abs_x : Double) -> Double {
  // Valid for abs_x >= 1.25: returns exp(abs_x^2) * erfc(abs_x).
  let s = 1.0 / (abs_x * abs_x)
  let (r, ss) = if abs_x < 2.857142857142857 {
    let r = -9.86494403484714822705e-03 +
      s *
      (
        -6.93858572707181764372e-01 +
        s *
        (
          -1.05586262253232909814e+01 +
          s *
          (
            -6.23753324503260060396e+01 +
            s *
            (
              -1.62396669462573470355e+02 +
              s *
              (
                -1.84605092906711035994e+02 +
                s *
                (-8.12874355063065934246e+01 + s * -9.81432934416914548592e+00)
              )
            )
          )
        )
      )
    let ss = 1.0 +
      s *
      (
        1.96512716674392571292e+01 +
        s *
        (
          1.37657754143519042600e+02 +
          s *
          (
            4.34565877475229228821e+02 +
            s *
            (
              6.45387271733267880336e+02 +
              s *
              (
                4.29008140027567833386e+02 +
                s *
                (
                  1.08635005541779435134e+02 +
                  s *
                  (6.57024977031928170135e+00 + s * -6.04244152148580987438e-02)
                )
              )
            )
          )
        )
      )
    (r, ss)
  } else {
    let r = -9.86494292470009928597e-03 +
      s *
      (
        -7.99283237680523006574e-01 +
        s *
        (
          -1.77579549177547519889e+01 +
          s *
          (
            -1.60636384855821916062e+02 +
            s *
            (
              -6.37566443368389627722e+02 +
              s *
              (-1.02509513161107724954e+03 + s * -4.83519191608651397019e+02)
            )
          )
        )
      )
    let ss = 1.0 +
      s *
      (
        3.03380607434824582924e+01 +
        s *
        (
          3.25792512996573918826e+02 +
          s *
          (
            1.53672958608443695994e+03 +
            s *
            (
              3.19985821950859553908e+03 +
              s *
              (
                2.55305040643316442583e+03 +
                s *
                (4.74528541206955367215e+02 + s * -2.24409524465858183362e+01)
              )
            )
          )
        )
      )
    (r, ss)
  }
  @math.exp(-0.5625 + r / ss) / abs_x
}

///|
fn mth_erf_small_p_over_q(x2 : Double) -> Double {
  let p = 1.28379167095512558561e-01 +
    x2 *
    (
      -3.25042107247001499370e-01 +
      x2 *
      (
        -2.84817495755985104766e-02 +
        x2 * (-5.77027029648944159157e-03 + x2 * -2.37630166566501626084e-05)
      )
    )
  let q = 1.0 +
    x2 *
    (
      3.97917223959155352819e-01 +
      x2 *
      (
        6.50222499887672944485e-02 +
        x2 *
        (
          5.08130628187576562776e-03 +
          x2 * (1.32494738004321644526e-04 + x2 * -3.96022827877536812320e-06)
        )
      )
    )
  p / q
}

///|
fn mth_erf_mid_p_over_q(s : Double) -> Double {
  let p = -2.36211856075265944077e-03 +
    s *
    (
      4.14856118683748331666e-01 +
      s *
      (
        -3.72207876035701323847e-01 +
        s *
        (
          3.18346619901161753674e-01 +
          s *
          (
            -1.10894694282396677476e-01 +
            s * (3.54783043256182359371e-02 + s * -2.16637559486879084300e-03)
          )
        )
      )
    )
  let q = 1.0 +
    s *
    (
      1.06420880400844228286e-01 +
      s *
      (
        5.40397917702171048935e-01 +
        s *
        (
          7.18286544141962662868e-02 +
          s *
          (
            1.26171219808761642112e-01 +
            s * (1.36370839120290507362e-02 + s * 1.19844998467991074170e-02)
          )
        )
      )
    )
  p / q
}

///|
fn mth_erfc_large_tail(abs_x : Double) -> Double {
  let s = 1.0 / (abs_x * abs_x)
  let (r, ss) = if abs_x < 2.857142857142857 {
    let r = -9.86494403484714822705e-03 +
      s *
      (
        -6.93858572707181764372e-01 +
        s *
        (
          -1.05586262253232909814e+01 +
          s *
          (
            -6.23753324503260060396e+01 +
            s *
            (
              -1.62396669462573470355e+02 +
              s *
              (
                -1.84605092906711035994e+02 +
                s *
                (-8.12874355063065934246e+01 + s * -9.81432934416914548592e+00)
              )
            )
          )
        )
      )
    let ss = 1.0 +
      s *
      (
        1.96512716674392571292e+01 +
        s *
        (
          1.37657754143519042600e+02 +
          s *
          (
            4.34565877475229228821e+02 +
            s *
            (
              6.45387271733267880336e+02 +
              s *
              (
                4.29008140027567833386e+02 +
                s *
                (
                  1.08635005541779435134e+02 +
                  s *
                  (6.57024977031928170135e+00 + s * -6.04244152148580987438e-02)
                )
              )
            )
          )
        )
      )
    (r, ss)
  } else {
    let r = -9.86494292470009928597e-03 +
      s *
      (
        -7.99283237680523006574e-01 +
        s *
        (
          -1.77579549177547519889e+01 +
          s *
          (
            -1.60636384855821916062e+02 +
            s *
            (
              -6.37566443368389627722e+02 +
              s *
              (-1.02509513161107724954e+03 + s * -4.83519191608651397019e+02)
            )
          )
        )
      )
    let ss = 1.0 +
      s *
      (
        3.03380607434824582924e+01 +
        s *
        (
          3.25792512996573918826e+02 +
          s *
          (
            1.53672958608443695994e+03 +
            s *
            (
              3.19985821950859553908e+03 +
              s *
              (
                2.55305040643316442583e+03 +
                s *
                (4.74528541206955367215e+02 + s * -2.24409524465858183362e+01)
              )
            )
          )
        )
      )
    (r, ss)
  }
  let z = (abs_x.reinterpret_as_uint64() & 0xFFFFFFFF_00000000UL).reinterpret_as_double()
  @math.exp(-z * z - 0.5625) *
  @math.exp((z - abs_x) * (z + abs_x) + r / ss) /
  abs_x
}

///|
fn mth_erf(x : Double) -> Double {
  let tiny = 3.725290298461914e-09 // 2^-28
  let efx = 1.28379167095512586316e-01
  let efx8 = 1.02703333676410069053e+00
  let erx = 8.45062911510467529297e-01
  let sign = x < 0.0
  let ax = x.abs()
  if ax < 0.84375 {
    if ax < tiny {
      if ax < 0x1.0p-55 {
        return 0.125 * (8.0 * x + efx8 * x)
      }
      return x + efx * x
    }
    let z = x * x
    return x + x * mth_erf_small_p_over_q(z)
  }
  if ax < 1.25 {
    let s = ax - 1.0
    let y = erx + mth_erf_mid_p_over_q(s)
    return if sign { -y } else { y }
  }
  if ax >= 6.0 {
    return if sign { -1.0 } else { 1.0 }
  }
  let r = mth_erfc_large_tail(ax)
  if sign {
    r - 1.0
  } else {
    1.0 - r
  }
}

///|
fn mth_erfc(x : Double) -> Double {
  let tiny = 3.725290298461914e-09
  let erx = 8.45062911510467529297e-01
  let sign = x < 0.0
  let ax = x.abs()
  if ax < 0.84375 {
    if ax < tiny {
      return 1.0 - (x + 1.28379167095512586316e-01 * x)
    }
    let z = x * x
    let r = x + x * mth_erf_small_p_over_q(z)
    return 1.0 - r
  }
  if ax < 1.25 {
    let s = ax - 1.0
    let r = mth_erf_mid_p_over_q(s)
    if sign {
      let z = erx + r
      return 1.0 + z
    }
    return 1.0 - erx - r
  }
  if ax >= 28.0 {
    return if sign { 2.0 } else { 0.0 }
  }
  let r = mth_erfc_large_tail(ax)
  if sign {
    2.0 - r
  } else {
    r
  }
}

///|
/// Inverse error function `erfinv(x)` computed via textbook initial estimate
/// (`x * sqrt(pi) / 2` for `|x| <= 0.75`, delegating tail `|x| > 0.75` to
/// `mth_erfcinv`) refined by Halley's method on `erf(y) - x = 0`.
fn mth_erfinv(
  x : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if x.is_nan() || x < -1.0 || x > 1.0 {
    return Ok(0.0 / 0.0)
  }
  if x == 1.0 {
    return Ok(1.0 / 0.0)
  }
  if x == -1.0 {
    return Ok(-1.0 / 0.0)
  }
  if x == 0.0 {
    return Ok(0.0)
  }
  let ax = x.abs()
  if ax > 0.75 {
    return match mth_erfcinv(1.0 - ax, budget) {
      Ok(v) => Ok(if x < 0.0 { -v } else { v })
      Err(e) => Err(e)
    }
  }
  let sqrt_pi_half = 0.88622692545275801365
  let mut y = x * sqrt_pi_half
  for _ in 0..<6 {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let u = (x - mth_erf(y)) * sqrt_pi_half * @math.exp(y * y)
    let delta = u / (1.0 - y * u)
    y = y + delta
    if delta.abs() <= 1.0e-16 * y.abs() {
      break
    }
  }
  Ok(y)
}

///|
/// Inverse complementary error function `erfcinv(x)` computed via asymptotic
/// initial estimate `sqrt(s - 0.5 * ln(s))` where `s = -ln(x) - 0.5 * ln(pi)`
/// (from `erfc(y) ~ exp(-y^2) / (y * sqrt(pi))`) refined by Halley's method.
fn mth_erfcinv(
  x : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if x.is_nan() || x < 0.0 || x > 2.0 {
    return Ok(0.0 / 0.0)
  }
  if x == 0.0 {
    return Ok(1.0 / 0.0)
  }
  if x == 2.0 {
    return Ok(-1.0 / 0.0)
  }
  if x == 1.0 {
    return Ok(0.0)
  }
  if x > 1.0 {
    return match mth_erfcinv(2.0 - x, budget) {
      Ok(v) => Ok(-v)
      Err(e) => Err(e)
    }
  }
  if x >= 0.25 {
    return mth_erfinv(1.0 - x, budget)
  }
  let lnx = @math.ln(x)
  let half_ln_pi = 0.57236494292470008707
  let s = -lnx - half_ln_pi
  let init_arg = s - 0.5 * @math.ln(s)
  let mut y = if init_arg > 0.5 { init_arg.sqrt() } else { 0.7071067811865476 }
  let sqrt_pi_half = 0.88622692545275801365
  for _ in 0..<7 {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let u = if y < 1.25 {
      (mth_erfc(y) - x) * sqrt_pi_half * @math.exp(y * y)
    } else {
      (mth_erfcx_large(y) - @math.exp(lnx + y * y)) * sqrt_pi_half
    }
    let delta = u / (1.0 - y * u)
    y = y + delta
    if delta.abs() <= 1.0e-16 * y.abs() {
      break
    }
  }
  Ok(y)
}

// Third-Party Implementation Notice (Gamma):
// `mth_gamma_stirling`, `mth_gamma_pos`, and `mth_gamma` below are adapted
// from the Go standard library `src/math/gamma.go` (Go 1.23.4; Copyright 2010
// The Go Authors, BSD-3-Clause, see `LICENSES/Go-BSD-3-Clause.txt`), which is
// derived from Cephes Math Library Release 2.8 `gamma.c` (see
// `LICENSES/Cephes-Moshier.txt` and `NOTICE`):
//
// Cephes Math Library Release 2.8:  June, 2000
// Copyright 1984, 1987, 1989, 1992, 2000 by Stephen L. Moshier
// What you see here may be used freely but it comes with no support or
// guarantee.

///|
fn mth_gamma_stirling(x : Double) -> Double {
  let w = 1.0 / x
  let s = 8.33333333333482257126e-02 +
    w *
    (
      3.47222221605458667310e-03 +
      w *
      (
        -2.68132617805781232825e-03 +
        w * (-2.29549961613378126380e-04 + w * 7.87311395793093628397e-04)
      )
    )
  let mut z = 1.0 + w * s
  let mut y = @math.exp(x)
  if x > 143.01608 {
    let v = @math.pow(x, 0.5 * x - 0.25)
    z = v * (z / y)
    y = v
  } else {
    y = @math.pow(x, x - 0.5) / y
  }
  2.50662827463100050242e+00 * y * z
}

///|
fn mth_gamma_pos(
  x0 : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if x0 >= 171.62437695630272 {
    return Ok(1.0 / 0.0)
  }
  if x0 >= 33.0 {
    return Ok(mth_gamma_stirling(x0))
  }
  let mut x = x0
  let mut z = 1.0
  while x >= 3.0 {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    x -= 1.0
    z *= x
  }
  while x < 2.0 {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if x < 1.0e-16 {
      return Ok(z / x)
    }
    z /= x
    x += 1.0
  }
  let t = x - 2.0
  let p = 9.99999999999999996796e-01 +
    t *
    (
      4.94214826801497100753e-01 +
      t *
      (
        2.07448227648435975150e-01 +
        t *
        (
          4.76367800457137231464e-02 +
          t *
          (
            1.04213797561761569935e-02 +
            t * (1.19135147006586384913e-03 + t * 1.60119522476751861407e-04)
          )
        )
      )
    )
  let q = 1.00000000000000000320e+00 +
    t *
    (
      7.14304917030273074085e-02 +
      t *
      (
        -2.34591795718243348568e-01 +
        t *
        (
          3.58236398605498653373e-02 +
          t *
          (
            1.18139785222060435552e-02 +
            t *
            (
              -4.45641913851797240494e-03 +
              t * (5.39605580493303397842e-04 + t * -2.31581873324120129819e-05)
            )
          )
        )
      )
    )
  Ok(z * p / q)
}

///|
fn mth_gamma(
  x : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if x.is_nan() {
    return Ok(0.0 / 0.0)
  }
  if x == 0.0 {
    return Ok(1.0 / 0.0)
  }
  if x > 0.0 {
    return mth_gamma_pos(x, budget)
  }
  let q = -x
  let mut p = @math.floor(q)
  if p == q {
    return Ok(0.0 / 0.0)
  }
  if x < -170.5674972726612 {
    return Ok(0.0)
  }
  let mut z = q - p
  if z > 0.5 {
    p += 1.0
    z = q - p
  }
  z = q * @math.sin(@math.PI * z)
  if z == 0.0 {
    return Ok(0.0 / 0.0)
  }
  if p.to_int64() % 2L == 0L {
    z = -z
  }
  let g = match mth_gamma_pos(q, budget) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let denom = z * g
  if denom.is_inf() {
    return Ok(0.0)
  }
  Ok(@math.PI / denom)
}

///|
fn mth_gl16(f : (Double) -> Double, a : Double, b : Double) -> Double {
  let nodes : FixedArray[Double] = [
    0.09501250983763744, 0.2816035507792589, 0.4580167776572274, 0.6178762444026438,
    0.755404408355003, 0.8656312023878318, 0.9445750230732326, 0.9894009349916499,
  ]
  let weights : FixedArray[Double] = [
    0.1894506104550685, 0.18260341504492358, 0.16915651939500254, 0.14959598881657673,
    0.12462897125553387, 0.09515851168249278, 0.06225352393864789, 0.027152459411754095,
  ]
  let mid = 0.5 * (a + b)
  let half = 0.5 * (b - a)
  let mut s = 0.0
  for i in 0..<8 {
    let u = nodes[i]
    let w = weights[i]
    s += w * (f(mid + half * u) + f(mid - half * u))
  }
  half * s
}

///|
fn mth_gl_split(
  f : (Double) -> Double,
  a : Double,
  b : Double,
  k : Int32,
) -> Double {
  let h = (b - a) / k.to_double()
  let mut s = 0.0
  for i in 0..<k {
    let lo = a + i.to_double() * h
    let hi = lo + h
    s += mth_gl16(f, lo, hi)
  }
  s
}

///|
fn mth_hankel_pq(nu : Double, x : Double) -> (Double, Double) {
  let mu = 4.0 * nu * nu
  let x8 = 8.0 * x
  let mut p = 1.0
  let mut q = 0.0
  let mut term = 1.0
  let mut k = 1
  while k <= 24 {
    let f = 2 * k - 1
    term = term * (mu - (f * f).to_double()) / (k.to_double() * x8)
    if (k & 1) == 1 {
      let sign = if ((k - 1) & 2) == 0 { 1.0 } else { -1.0 }
      q += sign * term
    } else {
      let sign = if (k & 2) == 0 { 1.0 } else { -1.0 }
      p += sign * term
    }
    if term.abs() < 1.0e-17 {
      break
    }
    k += 1
  }
  (p, q)
}

///|
fn mth_j0(x : Double) -> Double {
  let ax = x.abs()
  if ax < 4.0 {
    let z = -0.25 * ax * ax
    let mut term = 1.0
    let mut sum = 1.0
    for k in 1..<=24 {
      let kd = k.to_double()
      term = term * z / (kd * kd)
      sum += term
      if term.abs() < 1.0e-17 * sum.abs() {
        break
      }
    }
    return sum
  }
  if ax <= 20.0 {
    let k = if ax > 10.0 { 8 } else { 4 }
    return mth_gl_split(
        fn(t) { @math.cos(ax * @math.sin(t)) },
        0.0,
        @math.PI,
        k,
      ) /
      @math.PI
  }
  let (p, q) = mth_hankel_pq(0.0, ax)
  let s = @math.sin(ax)
  let c = @math.cos(ax)
  let inv_sqrt_pi_x = 1.0 / (@math.PI * ax).sqrt()
  inv_sqrt_pi_x * (p * (c + s) - q * (s - c))
}

///|
fn mth_j1(x : Double) -> Double {
  let ax = x.abs()
  let res = if ax < 4.0 {
    if ax < 0x1.0p-1020 {
      0.5 * ax
    } else {
      let z = -0.25 * ax * ax
      let mut term = 0.5 * ax
      let mut sum = term
      for k in 1..<=24 {
        let kd = k.to_double()
        term = term * z / (kd * (kd + 1.0))
        sum += term
        if term.abs() < 1.0e-17 * sum.abs() {
          break
        }
      }
      sum
    }
  } else if ax <= 20.0 {
    let k = if ax > 10.0 { 8 } else { 4 }
    mth_gl_split(fn(t) { @math.cos(t - ax * @math.sin(t)) }, 0.0, @math.PI, k) /
    @math.PI
  } else {
    let (p, q) = mth_hankel_pq(1.0, ax)
    let s = @math.sin(ax)
    let c = @math.cos(ax)
    let inv_sqrt_pi_x = 1.0 / (@math.PI * ax).sqrt()
    inv_sqrt_pi_x * (p * (s - c) + q * (c + s))
  }
  if x < 0.0 {
    -res
  } else {
    res
  }
}

///|
fn mth_y0(x : Double) -> Double {
  if x < 0.0 || x.is_nan() {
    return 0.0 / 0.0
  }
  if x == 0.0 {
    return -1.0 / 0.0
  }
  let two_over_pi = 0.63661977236758134308
  let euler_gamma = 0.57721566490153286061
  if x < 4.0 {
    let z = -0.25 * x * x
    let mut term = 1.0
    let mut j0 = 1.0
    let mut h = 0.0
    let mut sum_h = 0.0
    for k in 1..<=24 {
      let kd = k.to_double()
      h += 1.0 / kd
      term = term * z / (kd * kd)
      j0 += term
      sum_h += term * h
      if term.abs() * h < 1.0e-17 {
        break
      }
    }
    return two_over_pi * ((@math.ln(0.5 * x) + euler_gamma) * j0 - sum_h)
  }
  if x <= 20.0 {
    let k = if x > 10.0 { 8 } else { 4 }
    let i1 = mth_gl_split(
      fn(t) { @math.sin(x * @math.sin(t)) },
      0.0,
      @math.PI,
      k,
    )
    let i2 = mth_gl_split(
      fn(t) { 2.0 * @math.exp(-x * @math.sinh(t)) },
      0.0,
      4.0,
      8,
    )
    return (i1 - i2) / @math.PI
  }
  let (p, q) = mth_hankel_pq(0.0, x)
  let s = @math.sin(x)
  let c = @math.cos(x)
  let inv_sqrt_pi_x = 1.0 / (@math.PI * x).sqrt()
  inv_sqrt_pi_x * (p * (s - c) + q * (c + s))
}

///|
fn mth_y1(x : Double) -> Double {
  if x < 0.0 || x.is_nan() {
    return 0.0 / 0.0
  }
  if x == 0.0 {
    return -1.0 / 0.0
  }
  let two_over_pi = 0.63661977236758134308
  let euler_gamma = 0.57721566490153286061
  if x < 4.0 {
    let z = -0.25 * x * x
    let mut term = 0.5 * x
    let mut j1 = term
    let mut h_k = 0.0
    let mut h_k1 = 1.0
    let mut sum_h = term * (h_k + h_k1)
    for k in 1..<=24 {
      let kd = k.to_double()
      h_k = h_k1
      h_k1 += 1.0 / (kd + 1.0)
      term = term * z / (kd * (kd + 1.0))
      j1 += term
      sum_h += term * (h_k + h_k1)
      if term.abs() * h_k1 < 1.0e-17 {
        break
      }
    }
    return two_over_pi * (@math.ln(0.5 * x) + euler_gamma) * j1 -
      two_over_pi / x -
      sum_h / @math.PI
  }
  if x <= 20.0 {
    let k = if x > 10.0 { 8 } else { 4 }
    let i1 = mth_gl_split(
      fn(t) { @math.sin(x * @math.sin(t) - t) },
      0.0,
      @math.PI,
      k,
    )
    let f2 = fn(t : Double) {
      (@math.exp(t) - @math.exp(-t)) * @math.exp(-x * @math.sinh(t))
    }
    let i2 = mth_gl_split(f2, 0.0, 4.0, 8)
    return (i1 - i2) / @math.PI
  }
  let (p, q) = mth_hankel_pq(1.0, x)
  let s = @math.sin(x)
  let c = @math.cos(x)
  let inv_sqrt_pi_x = 1.0 / (@math.PI * x).sqrt()
  inv_sqrt_pi_x * (-p * (c + s) + q * (s - c))
}

///|
fn mth_jn(
  n_bi : BigInt,
  x0 : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if x0.is_nan() {
    return Ok(0.0 / 0.0)
  }
  let zero_bi = BigInt::from_int(0)
  if n_bi.is_zero() {
    return Ok(mth_j0(x0))
  }
  if n_bi == BigInt::from_int(1) {
    return Ok(mth_j1(x0))
  }
  if n_bi == BigInt::from_int(-1) {
    return Ok(-mth_j1(x0))
  }
  let neg_n = n_bi < zero_bi
  let abs_n_bi = if neg_n { -n_bi } else { n_bi }
  let n_is_odd = !(abs_n_bi & BigInt::from_int(1)).is_zero()
  let mut sign = 1.0
  if neg_n && n_is_odd {
    sign = -sign
  }
  if x0 == 0.0 {
    return Ok(0.0)
  }
  let x = if x0 < 0.0 {
    if n_is_odd {
      sign = -sign
    }
    -x0
  } else {
    x0
  }
  if abs_n_bi > BigInt::from_int(1_000_000) && x < 1000.0 {
    return Ok(0.0)
  }
  let n = abs_n_bi.to_int()
  if n.to_double() <= x {
    if x >= 1.0e9 {
      let s = @math.sin(x)
      let c = @math.cos(x)
      let (cs, sn) = match n & 3 {
        0 => (c + s, s - c)
        1 => (s - c, -c - s)
        2 => (-c - s, c - s)
        _ => (c - s, c + s)
      }
      let _ = sn
      return Ok(sign * cs / (@math.PI * x).sqrt())
    }
    let mut a = mth_j0(x)
    let mut b = mth_j1(x)
    for i in 1..<n {
      match budget.consume_step() {
        Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let tmp = b
      b = b * ((2 * i).to_double() / x) - a
      a = tmp
    }
    return Ok(sign * b)
  }
  // n > x: backward Miller recurrence
  if x <= 0x1.0p-29 {
    if n > 200 {
      return Ok(0.0)
    }
    let mut term = 1.0
    let half_x = 0.5 * x
    for i in 1..<=n {
      term = term * half_x / i.to_double()
      if term == 0.0 {
        return Ok(0.0)
      }
    }
    return Ok(sign * term)
  }
  let k_pad = (53.0 * n.to_double()).sqrt().to_int() + 16
  let m = 2 * ((n + k_pad) / 2)
  let mut a = 0.0
  let mut b = 1.0
  let mut saved = 0.0
  let mut j1_acc = 0.0
  let mut i = m - 1
  while i >= 1 {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let tmp = b * ((2 * i).to_double() / x) - a
    a = b
    b = tmp
    if i == n {
      saved = a
    }
    if i == 1 {
      j1_acc = a
    }
    if b.abs() > 1.0e100 {
      a *= 1.0e-100
      b *= 1.0e-100
      saved *= 1.0e-100
      j1_acc *= 1.0e-100
    }
    i -= 1
  }
  let j0_acc = b
  let j0_true = mth_j0(x)
  let j1_true = mth_j1(x)
  let raw = if j0_true.abs() >= j1_true.abs() {
    saved * (j0_true / j0_acc)
  } else {
    saved * (j1_true / j1_acc)
  }
  Ok(sign * raw)
}

///|
fn mth_yn(
  n_bi : BigInt,
  x : Double,
  budget : @eval.EvalBudget,
) -> Result[Double, @eval.CueError] {
  if x < 0.0 || x.is_nan() {
    return Ok(0.0 / 0.0)
  }
  let zero_bi = BigInt::from_int(0)
  if n_bi.is_zero() {
    return Ok(mth_y0(x))
  }
  let neg_n = n_bi < zero_bi
  let abs_n_bi = if neg_n { -n_bi } else { n_bi }
  let n_is_odd = !(abs_n_bi & BigInt::from_int(1)).is_zero()
  let sign = if neg_n && n_is_odd { -1.0 } else { 1.0 }
  if x == 0.0 {
    return Ok(sign * (-1.0 / 0.0))
  }
  if abs_n_bi == BigInt::from_int(1) {
    return Ok(sign * mth_y1(x))
  }
  if abs_n_bi > BigInt::from_int(1_000_000) && x < 1000.0 {
    return Ok(sign * (-1.0 / 0.0))
  }
  let n = abs_n_bi.to_int()
  let mut a = mth_y0(x)
  let mut b = mth_y1(x)
  for i in 1..<n {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let tmp = b
    b = b * ((2 * i).to_double() / x) - a
    a = tmp
    if b.is_inf() {
      break
    }
  }
  Ok(sign * b)
}

///|
fn mth_signbit_validator(budget : @eval.EvalBudget) -> @eval.Value {
  @eval.make_constrained(
    @eval.Value::NumKind(@eval.NumBounds::of_kind(@eval.NumKind::Number)),
    [@eval.ValidatorConstraint::Builtin("math", "Signbit", [])],
    budget,
  )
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
    "E" =>
      Some(
        mth_dec_const(
          "2.71828182845904523536028747135266249775724709369995957496696763",
        ),
      )
    "Pi" =>
      Some(
        mth_dec_const(
          "3.14159265358979323846264338327950288419716939937510582097494459",
        ),
      )
    "Phi" =>
      Some(
        mth_dec_const(
          "1.61803398874989484820458683436563811772030917980576286213544861",
        ),
      )
    "Sqrt2" =>
      Some(
        mth_dec_const(
          "1.41421356237309504880168872420969807856967187537694807317667974",
        ),
      )
    "SqrtE" =>
      Some(
        mth_dec_const(
          "1.64872127070012814684865078781416357165377610071014801157507931",
        ),
      )
    "SqrtPi" =>
      Some(
        mth_dec_const(
          "1.77245385090551602729816748334114518279754945612238712821380779",
        ),
      )
    "SqrtPhi" =>
      Some(
        mth_dec_const(
          "1.27201964951406896425242246173749149171560804184009624861664038",
        ),
      )
    "Ln2" =>
      Some(
        mth_dec_const(
          "0.693147180559945309417232121458176568075500134360255254120680009",
        ),
      )
    "Log2E" =>
      Some(
        mth_dec_const(
          "1.442695040888963407359924681001892137426645954152985934135449408",
        ),
      )
    "Ln10" =>
      Some(
        mth_dec_const(
          "2.3025850929940456840179914546843642076011014886287729760333278",
        ),
      )
    "Log10E" =>
      Some(
        mth_dec_const(
          "0.43429448190325182765112891891660508229439700580366656611445378",
        ),
      )
    "MaxExp" => Some(@eval.Value::Int(BigInt::from_int(2147483647)))
    "MinExp" => Some(@eval.Value::Int(BigInt::from_int(-2147483648)))
    "MaxPrec" => Some(@eval.Value::Int(BigInt::from_int64(4294967295L)))
    "ToNearestEven" => Some(@eval.Value::Int(BigInt::from_int(0)))
    "ToNearestAway" => Some(@eval.Value::Int(BigInt::from_int(1)))
    "ToZero" => Some(@eval.Value::Int(BigInt::from_int(2)))
    "AwayFromZero" => Some(@eval.Value::Int(BigInt::from_int(3)))
    "ToNegativeInf" => Some(@eval.Value::Int(BigInt::from_int(4)))
    "ToPositiveInf" => Some(@eval.Value::Int(BigInt::from_int(5)))
    "Below" => Some(@eval.Value::Int(BigInt::from_int(-1)))
    "Exact" => Some(@eval.Value::Int(BigInt::from_int(0)))
    "Above" => Some(@eval.Value::Int(BigInt::from_int(1)))
    "MaxBase" => Some(@eval.Value::Int(BigInt::from_int(62)))
    "Signbit" => Some(mth_signbit_validator(budget))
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
    "Ceil" | "Floor" | "Round" | "Trunc" => {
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
    "RoundToEven" => {
      match mth_expect_arity("math", fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let num = match
        mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(mth_round_to_even_num(num, budget))
    }
    "Signbit" => {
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
        Int(n) => Some(@eval.Value::Bool(n < BigInt::from_int(0)))
        Float(d) => Some(@eval.Value::Bool(d.is_negative()))
      }
    }
    "Jacobi" => {
      match mth_expect_arity("math", fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let a = match
        mth_expect_int(mth_resolve_arg(args[0], budget), fn_name, "a") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let b = match
        mth_expect_int(mth_resolve_arg(args[1], budget), fn_name, "b") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      match mth_jacobi(a, b, budget) {
        Ok(res) => Some(@eval.Value::Int(BigInt::from_int(res)))
        Err(err) => Some(Bottom([err]))
      }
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
    "Pow10" => {
      match mth_expect_arity("math", fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let n_bi = match
        mth_expect_int(mth_resolve_arg(args[0], budget), fn_name, "n") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let zero = BigInt::from_int(0)
      if n_bi >= zero {
        let limit = budget.limits().max_output_bytes
        if n_bi >= BigInt::from_int(limit) {
          return Some(
            @eval.bottom_err(
              ResourceLimit,
              "output size exceeds limit (\{limit} bytes)",
            ),
          )
        }
        let out = mth_pow10(n_bi.to_int())
        match mth_check_bigint_output_bytes(out, budget) {
          Some(err) => Some(err)
          None => Some(@eval.Value::Int(out))
        }
      } else {
        if n_bi < BigInt::from_int(@eval.DECIMAL_MIN_EXP) {
          return Some(
            @eval.bottom_err(
              InvalidOp,
              "math.Pow10: decimal exponent underflow",
            ),
          )
        }
        match @eval.Decimal::from_parts(BigInt::from_int(1), n_bi.to_int()) {
          Ok(d) => Some(@eval.Value::decimal(d))
          Err(msg) => Some(@eval.bottom_err(InvalidOp, "math.Pow10: \{msg}"))
        }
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
    "Acos" => Some(mth_unary_double(fn_name, args, budget, @math.acos))
    "Acosh" => Some(mth_unary_double(fn_name, args, budget, @math.acosh))
    "Asin" => Some(mth_unary_double(fn_name, args, budget, @math.asin))
    "Asinh" => Some(mth_unary_double(fn_name, args, budget, @math.asinh))
    "Atan" => Some(mth_unary_double(fn_name, args, budget, @math.atan))
    "Atanh" => Some(mth_unary_double(fn_name, args, budget, @math.atanh))
    "Cbrt" => Some(mth_unary_double(fn_name, args, budget, @math.cbrt))
    "Cos" => Some(mth_unary_double(fn_name, args, budget, @math.cos))
    "Cosh" => Some(mth_unary_double(fn_name, args, budget, @math.cosh))
    "Exp" => Some(mth_unary_double(fn_name, args, budget, @math.exp))
    "Exp2" =>
      Some(mth_unary_double(fn_name, args, budget, fn(x) { @math.pow(2.0, x) }))
    "Expm1" => Some(mth_unary_double(fn_name, args, budget, @math.expm1))
    "Log" => Some(mth_unary_double(fn_name, args, budget, @math.ln))
    "Log10" => Some(mth_unary_double(fn_name, args, budget, @math.log10))
    "Log1p" => Some(mth_unary_double(fn_name, args, budget, @math.ln_1p))
    "Log2" => Some(mth_unary_double(fn_name, args, budget, @math.log2))
    "Sin" => Some(mth_unary_double(fn_name, args, budget, @math.sin))
    "Sinh" => Some(mth_unary_double(fn_name, args, budget, @math.sinh))
    "Tan" => Some(mth_unary_double(fn_name, args, budget, @math.tan))
    "Tanh" => Some(mth_unary_double(fn_name, args, budget, @math.tanh))
    "Atan2" =>
      Some(mth_binary_double(fn_name, args, budget, "y", "x", @math.atan2))
    "Hypot" =>
      Some(mth_binary_double(fn_name, args, budget, "p", "q", @math.hypot))
    "Copysign" =>
      Some(mth_binary_double(fn_name, args, budget, "f", "sign", mth_copysign))
    "Dim" => Some(mth_binary_double(fn_name, args, budget, "x", "y", mth_dim))
    "Ldexp" => {
      match mth_expect_arity("math", fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let nfrac = match
        mth_expect_number(mth_resolve_arg(args[0], budget), fn_name, "frac") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let exp_bi = match
        mth_expect_int(mth_resolve_arg(args[1], budget), fn_name, "exp") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let frac = match mth_num_to_double(nfrac, fn_name) {
        Ok(d) => d
        Err(b) => return Some(b)
      }
      let exp_i = if exp_bi > BigInt::from_int(4096) {
        4096
      } else if exp_bi < BigInt::from_int(-4096) {
        -4096
      } else {
        exp_bi.to_int()
      }
      Some(mth_double_result(fn_name, @math.scalbn(frac, exp_i)))
    }
    "Ilogb" => {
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
      Some(@eval.Value::Int(BigInt::from_int(mth_ilogb_int(x))))
    }
    "Logb" => {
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
      if x == 0.0 {
        return Some(
          @eval.bottom_err(
            InvalidOp,
            "math.Logb: result is not a finite number",
          ),
        )
      }
      Some(@eval.Value::float(mth_ilogb_int(x).to_double()))
    }
    "Mod" | "Remainder" => {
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
      let x = match mth_num_to_double(nx, fn_name) {
        Ok(d) => d
        Err(b) => return Some(b)
      }
      let y = match mth_num_to_double(ny, fn_name) {
        Ok(d) => d
        Err(b) => return Some(b)
      }
      let res = if fn_name == "Mod" {
        mth_mod(x, y, budget)
      } else {
        mth_remainder(x, y, budget)
      }
      match res {
        Ok(v) => Some(mth_double_result(fn_name, v))
        Err(err) => Some(Bottom([err]))
      }
    }
    "Erf" => Some(mth_unary_double(fn_name, args, budget, mth_erf))
    "Erfc" => Some(mth_unary_double(fn_name, args, budget, mth_erfc))
    "Erfinv" | "Erfcinv" | "Gamma" => {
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
      let res = match fn_name {
        "Erfinv" => mth_erfinv(x, budget)
        "Erfcinv" => mth_erfcinv(x, budget)
        _ => mth_gamma(x, budget)
      }
      match res {
        Ok(v) => Some(mth_double_result(fn_name, v))
        Err(err) => Some(Bottom([err]))
      }
    }
    "J0" => Some(mth_unary_double(fn_name, args, budget, mth_j0))
    "Y0" => Some(mth_unary_double(fn_name, args, budget, mth_y0))
    "J1" => Some(mth_unary_double(fn_name, args, budget, mth_j1))
    "Y1" => Some(mth_unary_double(fn_name, args, budget, mth_y1))
    "Jn" | "Yn" => {
      match mth_expect_arity("math", fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let n_bi = match
        mth_expect_int(mth_resolve_arg(args[0], budget), fn_name, "n") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let nx = match
        mth_expect_number(mth_resolve_arg(args[1], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let x = match mth_num_to_double(nx, fn_name) {
        Ok(d) => d
        Err(b) => return Some(b)
      }
      let res = if fn_name == "Jn" {
        mth_jn(n_bi, x, budget)
      } else {
        mth_yn(n_bi, x, budget)
      }
      match res {
        Ok(v) => Some(mth_double_result(fn_name, v))
        Err(err) => Some(Bottom([err]))
      }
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
    "Signbit" => {
      if !args.is_empty() {
        return Fail([
          @eval.CueError::new(
            InvalidArg,
            "math.Signbit: expected 0 argument(s), got \{args.length()}",
          ),
        ])
      }
      let cand = mth_unwrap_constrained(candidate)
      match cand {
        Int(x) =>
          if x < BigInt::from_int(0) {
            Pass
          } else {
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "math.Signbit: \{x} does not satisfy math.Signbit",
              ),
            ])
          }
        Float(d) =>
          if d.is_negative() {
            Pass
          } else {
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "math.Signbit: \{d.format_cue()} does not satisfy math.Signbit",
              ),
            ])
          }
        Top | NumKind(_) | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "math.Signbit: candidate must be a number",
            ),
          ])
      }
    }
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
