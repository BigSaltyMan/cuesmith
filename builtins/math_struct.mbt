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
    Float(d) =>
      if d.is_nan() || d.is_inf() {
        Err(
          @eval.bottom_err(
            InvalidOp,
            "math.\{fn_name}: non-finite float \{arg_label}",
          ),
        )
      } else {
        Ok(@eval.NumValue::Float(d))
      }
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
  match @eval.parse_float_literal(abs_str) {
    Ok(d) => Ok(if neg { -d } else { d })
    Err(msg) => Err(msg)
  }
}

///|
fn mth_num_to_double(
  num : @eval.NumValue,
  fn_name : String,
) -> Result[Double, @eval.Value] {
  match num {
    Float(d) => Ok(d)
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
fn mth_round_to_bigint(d : Double) -> BigInt {
  if d == 0.0 {
    return BigInt::from_int(0)
  }
  if d < 0.0 {
    return -mth_round_to_bigint(-d)
  }
  let fl = @eval.floor_to_bigint(d)
  let ce = @eval.ceil_to_bigint(d)
  if fl == ce {
    return fl
  }
  // Since fl != ce, 0 < d < 2^52, so fl fits exactly in Double and d - fl_d is exact.
  let fl_d = fl.to_int64().to_double()
  let frac = d - fl_d
  if frac >= 0.5 {
    ce
  } else {
    fl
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
    Float(d) => {
      if d.is_nan() || d.is_inf() {
        return @eval.bottom_err(
          InvalidOp,
          "math.\{fn_name}: non-finite float argument",
        )
      }
      match fn_name {
        "Ceil" => @eval.ceil_to_bigint(d)
        "Floor" => @eval.floor_to_bigint(d)
        _ => mth_round_to_bigint(d)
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
/// Parses a finite `Double`'s decimal representation (`Double::to_string()`) into
/// exact `(mantissa, exp10)` such that `value = mantissa * 10^exp10`.
/// Note: `Float(Double)` inputs have IEEE-754 `Double` precision.
fn mth_double_to_decimal(d : Double) -> Result[(BigInt, Int32), String] {
  if d.is_nan() || d.is_inf() {
    return Err("non-finite float")
  }
  if d == 0.0 {
    return Ok((BigInt::from_int(0), 0))
  }
  let s = d.to_string()
  let len = s.length()
  let mut idx = 0
  let mut neg = false
  if idx < len && s.code_unit_at(idx) == '-' {
    neg = true
    idx += 1
  } else if idx < len && s.code_unit_at(idx) == '+' {
    idx += 1
  }
  let digits = StringBuilder()
  let mut frac_digits = 0
  let mut saw_dot = false
  while idx < len {
    let cu = s.code_unit_at(idx)
    if cu == 'e' || cu == 'E' {
      idx += 1
      break
    } else if cu == '.' {
      saw_dot = true
      idx += 1
    } else if cu >= '0' && cu <= '9' {
      digits.write_char(Int32::unsafe_to_char(cu.to_int()))
      if saw_dot {
        frac_digits += 1
      }
      idx += 1
    } else {
      return Err("unexpected character in float decimal string: \{s}")
    }
  }
  let mut exp_val = 0
  if idx < len {
    let mut exp_neg = false
    if s.code_unit_at(idx) == '-' {
      exp_neg = true
      idx += 1
    } else if s.code_unit_at(idx) == '+' {
      idx += 1
    }
    while idx < len {
      let cu = s.code_unit_at(idx)
      if cu >= '0' && cu <= '9' {
        exp_val = exp_val * 10 + (cu.to_int() - '0'.to_int())
        idx += 1
      } else {
        return Err(
          "unexpected exponent character in float decimal string: \{s}",
        )
      }
    }
    if exp_neg {
      exp_val = -exp_val
    }
  }
  let raw_digits = digits.to_string()
  if raw_digits.is_empty() {
    return Ok((BigInt::from_int(0), 0))
  }
  let mag = @string.parse_bigint(raw_digits, radix=10) catch {
    _ => return Err("invalid decimal digits in float string: \{s}")
  }
  let signed = if neg { -mag } else { mag }
  Ok((signed, exp_val - frac_digits))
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
      let (nx, ex) = match cand {
        Int(x) => (x, 0)
        Float(d) =>
          match mth_double_to_decimal(d) {
            Ok(p) => p
            Err(msg) => return Err(@eval.CueError::new(InvalidOp, msg))
          }
      }
      let (nm, em) = match mult {
        Int(m) => (m, 0)
        Float(d) =>
          match mth_double_to_decimal(d) {
            Ok(p) => p
            Err(msg) => return Err(@eval.CueError::new(InvalidOp, msg))
          }
      }
      if nm.is_zero() {
        return Err(
          @eval.CueError::new(
            InvalidArg,
            "math.MultipleOf: multiplier must be non-zero",
          ),
        )
      }
      if nx.is_zero() {
        return Ok(true)
      }
      let diff = ex - em
      let abs_diff = if diff < 0 { -diff } else { diff }
      let max_scale = if budget.limits().max_output_bytes < 4096 {
        budget.limits().max_output_bytes
      } else {
        4096
      }
      if abs_diff > max_scale {
        return Err(
          @eval.CueError::new(
            ResourceLimit,
            "math.MultipleOf: decimal scale difference (\{abs_diff}) exceeds limit (\{max_scale})",
          ),
        )
      }
      match budget.check_output_bytes(abs_diff) {
        Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      if diff >= 0 {
        let scaled_x = nx * mth_pow10(diff)
        Ok((scaled_x % nm).is_zero())
      } else {
        let scaled_m = nm * mth_pow10(-diff)
        Ok((nx % scaled_m).is_zero())
      }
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
  let n_bi = mth_round_to_bigint(z * inv_ln2)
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
fn mth_pow_int_exp(x : Double, exp_big : BigInt) -> Double {
  let is_zero_exp = exp_big.is_zero()
  if is_zero_exp || x == 1.0 {
    return 1.0
  }
  let one = BigInt::from_int(1)
  if exp_big == one {
    return x
  }
  let is_odd = !(exp_big & one).is_zero()
  let is_neg_exp = exp_big < BigInt::from_int(0)
  if x == 0.0 {
    return if is_neg_exp { 1.0 / 0.0 } else { 0.0 }
  }
  if x == -1.0 {
    return if is_odd { -1.0 } else { 1.0 }
  }
  let sign = if x < 0.0 && is_odd { -1.0 } else { 1.0 }
  let ax = x.abs()
  let abs_exp = if is_neg_exp { -exp_big } else { exp_big }
  if abs_exp <= BigInt::from_int(2048) {
    let n = abs_exp.to_int()
    let mag = mth_pow_uint(ax, n)
    if !mag.is_inf() && mag != 0.0 {
      return if is_neg_exp { sign / mag } else { sign * mag }
    }
  }
  match mth_bigint_to_finite_double(exp_big) {
    Ok(y) => sign * mth_exp(y * mth_ln(ax))
    Err(_) =>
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
      }
  }
}

///|
fn mth_pow(x : Double, y : Double) -> Double {
  if y == 0.0 || x == 1.0 {
    return 1.0
  }
  if y == 1.0 {
    return x
  }
  if y == 0.5 && x >= 0.0 {
    return x.sqrt()
  }
  if y == -0.5 && x > 0.0 {
    return 1.0 / x.sqrt()
  }
  let fl = @eval.floor_to_bigint(y)
  let ce = @eval.ceil_to_bigint(y)
  let y_is_int = fl == ce
  let y_is_odd = y_is_int && !(fl % BigInt::from_int(2)).is_zero()
  if x == 0.0 {
    if y < 0.0 {
      return 1.0 / 0.0
    }
    return 0.0
  }
  if x == -1.0 && y_is_int {
    return if y_is_odd { -1.0 } else { 1.0 }
  }
  if x < 0.0 && !y_is_int {
    return 0.0 / 0.0
  }
  let sign = if x < 0.0 && y_is_odd { -1.0 } else { 1.0 }
  let ax = x.abs()
  if y_is_int {
    let ay = y.abs()
    if ay <= 2048.0 {
      let n = ay.to_int()
      let mag = mth_pow_uint(ax, n)
      if !mag.is_inf() && mag != 0.0 {
        return if y < 0.0 { sign / mag } else { sign * mag }
      }
    }
  }
  sign * mth_exp(y * mth_ln(ax))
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
        Float(d) => Some(@eval.Value::float(d.abs()))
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
      let x = match mth_num_to_double(nx, fn_name) {
        Ok(d) => d
        Err(b) => return Some(b)
      }
      match ny {
        Int(exp_big) => Some(@eval.Value::float(mth_pow_int_exp(x, exp_big)))
        Float(y) => Some(@eval.Value::float(mth_pow(x, y)))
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
          if d == 0.0 {
            return Some(
              @eval.bottom_err(
                InvalidArg,
                "math.MultipleOf: multiplier must be non-zero",
              ),
            )
          } else {
            @eval.Value::float(d)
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
        Float(d) =>
          if d.is_nan() || d.is_inf() {
            return Fail([
              @eval.CueError::new(
                InvalidArg,
                "math.MultipleOf: non-finite multiplier",
              ),
            ])
          } else {
            @eval.NumValue::Float(d)
          }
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
          if d.is_nan() || d.is_inf() {
            Fail([
              @eval.CueError::new(
                InvalidOp,
                "math.MultipleOf: non-finite candidate float",
              ),
            ])
          } else {
            match mth_is_multiple_of(@eval.NumValue::Float(d), mult, budget) {
              Ok(true) => Pass
              Ok(false) =>
                Fail([
                  @eval.CueError::new(
                    ValueConflict,
                    "math.MultipleOf: \{d} is not a multiple of \{mult.format()}",
                  ),
                ])
              Err(err) => Fail([err])
            }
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
