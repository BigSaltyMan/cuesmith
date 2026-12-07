///|
fn bits_expect_int(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
  budget : @eval.EvalBudget,
) -> Result[BigInt, Array[@eval.CueError]] {
  let resolved = mth_resolve_arg(val, budget)
  match resolved {
    Int(n) => Ok(n)
    Bottom(errs) => Err(errs)
    Top | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "math/bits.\{fn_name}: incomplete \{arg_label} argument",
        ),
      ])
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err([
            @eval.CueError::new(
              InvalidArg,
              "math/bits.\{fn_name}: \{arg_label} must be an integer",
            ),
          ])
        Int | Number =>
          Err([
            @eval.CueError::new(
              Incomplete,
              "math/bits.\{fn_name}: incomplete \{arg_label} argument",
            ),
          ])
      }
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "math/bits.\{fn_name}: \{arg_label} must be an integer",
        ),
      ])
  }
}

///|
fn bits_check_shift_target_bits(
  target_bits : BigInt,
  budget : @eval.EvalBudget,
) -> Result[Int32, Array[@eval.CueError]] {
  let limit = budget.limits().max_output_bytes.to_int64()
  // Minimum decimal digits of a positive integer with `target_bits` bits.
  let max_safe_bits = BigInt::from_int64(limit * 100000L / 30102L + 64L)
  if target_bits > max_safe_bits || target_bits > BigInt::from_int(2147483647) {
    return Err([
      @eval.CueError::new(
        ResourceLimit,
        "output size exceeds limit (\{limit} bytes)",
      ),
    ])
  }
  Ok(target_bits.to_int())
}

///|
fn bits_at(x : BigInt, i : BigInt) -> BigInt {
  let abs_bits = BigInt::from_int(x.abs().bit_length())
  if i >= abs_bits {
    if x < BigInt::from_int(0) {
      BigInt::from_int(1)
    } else {
      BigInt::from_int(0)
    }
  } else {
    (x >> i.to_int()) & BigInt::from_int(1)
  }
}

///|
fn bits_set(
  x : BigInt,
  i : BigInt,
  bit : BigInt,
  budget : @eval.EvalBudget,
) -> Result[BigInt, Array[@eval.CueError]] {
  if bits_at(x, i) == bit {
    return match mth_check_bigint_output_bytes(x, budget) {
      Some(Bottom(errs)) => Err(errs)
      _ => Ok(x)
    }
  }
  let target_bits = i + BigInt::from_int(1)
  match bits_check_shift_target_bits(target_bits, budget) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let mask = BigInt::from_int(1) << i.to_int()
  let out = if bit.is_zero() {
    x & (-mask - BigInt::from_int(1))
  } else {
    x | mask
  }
  match mth_check_bigint_output_bytes(out, budget) {
    Some(Bottom(errs)) => Err(errs)
    _ => Ok(out)
  }
}

///|
fn bits_return_bigint(val : BigInt, budget : @eval.EvalBudget) -> @eval.Value {
  match mth_check_bigint_output_bytes(val, budget) {
    Some(err) => err
    None => @eval.Value::Int(val)
  }
}

///|
/// Evaluates a call to a CUE `math/bits` standard library function.
fn eval_bits_call(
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
  let zero = BigInt::from_int(0)
  let one = BigInt::from_int(1)
  match fn_name {
    "And" | "Or" | "Xor" | "Clear" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "math/bits.\{fn_name} expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let a = match bits_expect_int(args[0], fn_name, "a", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let b = match bits_expect_int(args[1], fn_name, "b", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let out = match fn_name {
        "And" => a & b
        "Or" => a | b
        "Xor" => a ^ b
        _ => a & (-b - one)
      }
      Some(bits_return_bigint(out, budget))
    }
    "Lsh" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "math/bits.Lsh expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let x = match bits_expect_int(args[0], "Lsh", "x", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let n = match bits_expect_int(args[1], "Lsh", "n", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      if n < zero {
        return Some(
          @eval.bottom_err(InvalidArg, "math/bits.Lsh: negative shift count"),
        )
      }
      if x.is_zero() || n.is_zero() {
        return Some(bits_return_bigint(x, budget))
      }
      let target_bits = BigInt::from_int(x.abs().bit_length()) + n
      match bits_check_shift_target_bits(target_bits, budget) {
        Err(errs) => return Some(Bottom(errs))
        Ok(_) => ()
      }
      Some(bits_return_bigint(x << n.to_int(), budget))
    }
    "Rsh" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "math/bits.Rsh expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let x = match bits_expect_int(args[0], "Rsh", "x", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let n = match bits_expect_int(args[1], "Rsh", "n", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      if n < zero {
        return Some(
          @eval.bottom_err(InvalidArg, "math/bits.Rsh: negative shift count"),
        )
      }
      let abs_bits = BigInt::from_int(x.abs().bit_length())
      let out = if n >= abs_bits {
        if x < zero {
          -one
        } else {
          zero
        }
      } else {
        x >> n.to_int()
      }
      Some(bits_return_bigint(out, budget))
    }
    "At" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "math/bits.At expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let x = match bits_expect_int(args[0], "At", "x", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let i = match bits_expect_int(args[1], "At", "i", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      if i < zero {
        return Some(
          @eval.bottom_err(InvalidArg, "math/bits.At: negative bit index"),
        )
      }
      Some(@eval.Value::Int(bits_at(x, i)))
    }
    "Len" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "math/bits.Len expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let x = match bits_expect_int(args[0], "Len", "x", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      Some(@eval.Value::Int(BigInt::from_int(x.abs().bit_length())))
    }
    "OnesCount" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "math/bits.OnesCount expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let x = match bits_expect_int(args[0], "OnesCount", "x", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let abs_x = x.abs()
      if abs_x.is_zero() {
        return Some(@eval.Value::Int(zero))
      }
      let bit_len = abs_x.bit_length()
      let octets = abs_x.to_octets(length=(bit_len + 7) / 8)
      let mut count = 0
      for i in 0..<octets.length() {
        if i % 64 == 0 {
          match budget.consume_step() {
            Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
            Ok(_) => ()
          }
        }
        let mut v = octets[i].to_int()
        v = v - ((v >> 1) & 0x55)
        v = (v & 0x33) + ((v >> 2) & 0x33)
        count += (v + (v >> 4)) & 0x0F
      }
      Some(bits_return_bigint(BigInt::from_int(count), budget))
    }
    "Set" => {
      if args.length() != 3 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "math/bits.Set expects 3 arguments, got \{args.length()}",
          ),
        )
      }
      let x = match bits_expect_int(args[0], "Set", "x", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let i = match bits_expect_int(args[1], "Set", "i", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let bit = match bits_expect_int(args[2], "Set", "bit", budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      if i < zero {
        return Some(
          @eval.bottom_err(InvalidArg, "math/bits.Set: negative bit index"),
        )
      }
      if bit != zero && bit != one {
        return Some(
          @eval.bottom_err(InvalidArg, "math/bits.Set: set bit is not 0 or 1"),
        )
      }
      match bits_set(x, i, bit, budget) {
        Ok(out) => Some(@eval.Value::Int(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    _ => None
  }
}
