///|
fn bi(n : Int32) -> BigInt {
  BigInt::from_int(n)
}

///|
fn bi_str(s : String) -> BigInt {
  try! @string.parse_bigint(s, radix=10)
}

///|
fn nv_i(n : Int32) -> @eval.NumValue {
  @eval.NumValue::Int(bi(n))
}

///|
fn nv_bi(n : BigInt) -> @eval.NumValue {
  @eval.NumValue::Int(n)
}

///|
fn nv_f(d : Double) -> @eval.NumValue raise {
  match @eval.NumValue::float(d) {
    Ok(v) => v
    Err(msg) => fail("unexpected float construction error: \{msg}")
  }
}

///|
fn must_bound(
  op : @eval.BoundOp,
  val : @eval.NumValue,
) -> @eval.NumBounds raise {
  match @eval.NumBounds::from_bound(op, val) {
    Ok(b) => b
    Err(msg) => fail("unexpected from_bound error: \{msg}")
  }
}

///|
fn must_unify(
  a : @eval.NumBounds,
  b : @eval.NumBounds,
) -> @eval.NumBounds raise {
  match a.unify(b) {
    Ok(res) => res
    Err(msg) => fail("unexpected NumBounds::unify error: \{msg}")
  }
}

///|
test "parse_int_literal supports decimal, bases, underscores, and SI/IEC multipliers" {
  assert_eq(@eval.parse_int_literal("0"), Ok(bi(0)))
  assert_eq(@eval.parse_int_literal("42"), Ok(bi(42)))
  assert_eq(@eval.parse_int_literal("1_000_000"), Ok(bi(1_000_000)))
  assert_eq(@eval.parse_int_literal("0xFF_01"), Ok(bi(0xFF01)))
  assert_eq(@eval.parse_int_literal("0Xdead_beef"), Ok(bi_str("3735928559")))
  assert_eq(@eval.parse_int_literal("0o755"), Ok(bi(493)))
  assert_eq(@eval.parse_int_literal("0O1_2_3"), Ok(bi(83)))
  assert_eq(@eval.parse_int_literal("0b1010_0101"), Ok(bi(165)))
  assert_eq(@eval.parse_int_literal("0B1111"), Ok(bi(15)))

  // SI multipliers
  assert_eq(@eval.parse_int_literal("1K"), Ok(bi(1_000)))
  assert_eq(@eval.parse_int_literal("1M"), Ok(bi(1_000_000)))
  assert_eq(@eval.parse_int_literal("1G"), Ok(bi_str("1000000000")))
  assert_eq(@eval.parse_int_literal("1T"), Ok(bi_str("1000000000000")))
  assert_eq(@eval.parse_int_literal("1P"), Ok(bi_str("1000000000000000")))

  // IEC multipliers
  assert_eq(@eval.parse_int_literal("1Ki"), Ok(bi(1_024)))
  assert_eq(@eval.parse_int_literal("256Mi"), Ok(bi_str("268435456")))
  assert_eq(@eval.parse_int_literal("1Gi"), Ok(bi(1) << 30))
  assert_eq(@eval.parse_int_literal("1Ti"), Ok(bi(1) << 40))
  assert_eq(@eval.parse_int_literal("1Pi"), Ok(bi(1) << 50))

  // Fractional decimal-dot SI/IEC (exact BigInt math, zero Double rounding)
  assert_eq(@eval.parse_int_literal("1.5K"), Ok(bi(1_500)))
  assert_eq(@eval.parse_int_literal("1.5Ki"), Ok(bi(1_536)))
  assert_eq(@eval.parse_int_literal(".5K"), Ok(bi(500)))
  assert_eq(@eval.parse_int_literal(".5Ki"), Ok(bi(512)))
  assert_eq(@eval.parse_int_literal("0.0K"), Ok(bi(0)))
  assert_eq(@eval.parse_int_literal(".0K"), Ok(bi(0)))
  assert_eq(@eval.parse_int_literal("0.001K"), Ok(bi(1)))
  assert_eq(@eval.parse_int_literal("0.000_976_562_5Ki"), Ok(bi(1)))
  assert_eq(@eval.parse_int_literal("1.25_0K"), Ok(bi(1_250)))

  // Huge BigInt beyond 64 bits and 53-bit Double precision
  let huge = "1234567890123456789012345678901234567890"
  assert_eq(@eval.parse_int_literal(huge), Ok(bi_str(huge)))
  assert_eq(
    @eval.parse_int_literal("1000000000000000000000000000000.5K"),
    Ok(bi_str("1000000000000000000000000000000500")),
  )
}

///|
test "parse_int_literal rejects invalid literals and non-integer fractional SI/IEC" {
  assert_true(@eval.parse_int_literal("") is Err(_))
  assert_true(@eval.parse_int_literal("00") is Err(_))
  assert_true(@eval.parse_int_literal("01") is Err(_))
  assert_true(@eval.parse_int_literal("1__0") is Err(_))
  assert_true(@eval.parse_int_literal("_1") is Err(_))
  assert_true(@eval.parse_int_literal("1_") is Err(_))
  assert_true(@eval.parse_int_literal("0x") is Err(_))
  assert_true(@eval.parse_int_literal("0x_1") is Err(_))
  assert_true(@eval.parse_int_literal("0x1K") is Err(_))
  assert_true(@eval.parse_int_literal("0o8") is Err(_))
  assert_true(@eval.parse_int_literal("0b2") is Err(_))
  assert_true(@eval.parse_int_literal("1.5") is Err(_))
  assert_true(@eval.parse_int_literal(".5") is Err(_))
  assert_true(@eval.parse_int_literal("1.K") is Err(_))
  assert_true(@eval.parse_int_literal("1.1Ki") is Err(_))
  assert_true(@eval.parse_int_literal("1.0001K") is Err(_))
  assert_true(@eval.parse_int_literal("1.00000000000000000001Pi") is Err(_))
  assert_true(@eval.parse_int_literal("1KiB") is Err(_))
  assert_true(@eval.parse_int_literal("-42") is Err(_))
}

///|
test "parse_float_literal handles CUE forms, exact rounding, and overflow" {
  assert_eq(@eval.parse_float_literal("0."), Ok(0.0))
  assert_eq(@eval.parse_float_literal("1."), Ok(1.0))
  assert_eq(@eval.parse_float_literal(".5"), Ok(0.5))
  assert_eq(@eval.parse_float_literal("3.14"), Ok(3.14))
  assert_eq(@eval.parse_float_literal("1e5"), Ok(100_000.0))
  assert_eq(@eval.parse_float_literal("1.e5"), Ok(100_000.0))
  assert_eq(@eval.parse_float_literal("2.5e-3"), Ok(0.0025))
  assert_eq(@eval.parse_float_literal("1_000.25_0e+1_0"), Ok(1_000.25e10))
  assert_eq(@eval.parse_float_literal("0e999999999"), Ok(0.0))

  // Subnormals and IEEE-754 boundary rounding
  let min_subnormal = 1UL.reinterpret_as_double()
  let max_subnormal = 0x000F_FFFF_FFFFFFFFUL.reinterpret_as_double()
  let min_normal = (1UL << 52).reinterpret_as_double()
  let max_double = 0x7FEFFFFF_FFFFFFFFUL.reinterpret_as_double()
  assert_eq(@eval.parse_float_literal("5e-324"), Ok(min_subnormal))
  assert_eq(@eval.parse_float_literal("3e-324"), Ok(min_subnormal))
  assert_eq(@eval.parse_float_literal("2e-324"), Ok(0.0))
  assert_eq(@eval.parse_float_literal("1e-400"), Ok(0.0))
  assert_eq(
    @eval.parse_float_literal("2.225073858507201e-308"),
    Ok(max_subnormal),
  )
  assert_eq(
    @eval.parse_float_literal("2.2250738585072012e-308"),
    Ok(min_normal),
  )
  assert_eq(
    @eval.parse_float_literal("2.2250738585072014e-308"),
    Ok(min_normal),
  )
  assert_eq(
    @eval.parse_float_literal("1.7976931348623157e+308"),
    Ok(max_double),
  )
  // Round-to-nearest-even at 2^53 (ULP = 2): 2^53+1 -> 2^53 (even), 2^53+3 -> 2^53+4 (even)
  assert_eq(
    @eval.parse_float_literal("9007199254740993.0"),
    Ok(9007199254740992.0),
  )
  assert_eq(
    @eval.parse_float_literal("9007199254740995.0"),
    Ok(9007199254740996.0),
  )

  // Overflow and malformed inputs
  assert_true(@eval.parse_float_literal("1.7976931348623159e+308") is Err(_))
  assert_true(@eval.parse_float_literal("1e400") is Err(_))
  assert_true(@eval.parse_float_literal("1e999999999") is Err(_))
  assert_true(@eval.parse_float_literal("") is Err(_))
  assert_true(@eval.parse_float_literal(".") is Err(_))
  assert_true(@eval.parse_float_literal(".e5") is Err(_))
  assert_true(@eval.parse_float_literal("1e") is Err(_))
  assert_true(@eval.parse_float_literal("1e+") is Err(_))
  assert_true(@eval.parse_float_literal("1__0.5") is Err(_))
  assert_true(@eval.parse_float_literal("1._5") is Err(_))
  assert_true(@eval.parse_float_literal("NaN") is Err(_))
  assert_true(@eval.parse_float_literal("Infinity") is Err(_))
  assert_true(@eval.parse_float_literal("-1.5") is Err(_))
}

///|
test "NumValue type distinction, -0.0 normalization, and NaN/Inf rejection" {
  let one_i = nv_i(1)
  let one_f = nv_f(1.0)
  assert_true(one_i != one_f)
  assert_eq(@eval.compare_num(one_i, one_f), 0)

  let neg_zero = nv_f(-0.0)
  let pos_zero = nv_f(0.0)
  assert_eq(neg_zero, pos_zero)
  assert_eq(neg_zero.format(), "0.0")
  assert_eq(one_f.format(), "1.0")
  assert_eq(@eval.compare_num(nv_i(0), neg_zero), 0)
  assert_eq(@eval.compare_num(nv_f(-0.0), nv_f(0.0)), 0)

  let nan = 0.0 / 0.0
  let pos_inf = 1.0 / 0.0
  let neg_inf = -1.0 / 0.0
  assert_true(@eval.NumValue::float(nan) is Err(_))
  assert_true(@eval.NumValue::float(pos_inf) is Err(_))
  assert_true(@eval.NumValue::float(neg_inf) is Err(_))
}

///|
test "exact BigInt vs Double comparison, floor_to_bigint, and ceil_to_bigint" {
  // Around 2^53 (where Double precision is 1 and 2^53 + 1 cannot be represented as Double)
  let pow53 = bi(1) << 53
  let pow53_d = 9007199254740992.0
  assert_eq(@eval.compare_num(nv_bi(pow53), nv_f(pow53_d)), 0)
  assert_eq(@eval.compare_num(nv_bi(pow53 + bi(1)), nv_f(pow53_d)), 1)
  assert_eq(@eval.compare_num(nv_bi(pow53 - bi(1)), nv_f(pow53_d)), -1)
  assert_eq(@eval.compare_num(nv_f(pow53_d), nv_bi(pow53 + bi(1))), -1)

  // Negative 2^53 - 1 vs -2^53
  assert_eq(@eval.compare_num(nv_bi(-pow53), nv_f(-pow53_d)), 0)
  assert_eq(@eval.compare_num(nv_bi(-pow53 - bi(1)), nv_f(-pow53_d)), -1)
  assert_eq(@eval.compare_num(nv_bi(-pow53 + bi(1)), nv_f(-pow53_d)), 1)

  // Around 2^63 (exact Decimal representation vs Int)
  let pow63 = bi(1) << 63
  let pow63_dec = @eval.NumValue::decimal(
    @eval.Decimal::parse("9223372036854775808.0").unwrap(),
  )
  assert_eq(@eval.compare_num(nv_bi(pow63), pow63_dec), 0)
  assert_eq(@eval.compare_num(nv_bi(pow63 - bi(1)), pow63_dec), -1)
  assert_eq(@eval.compare_num(nv_bi(pow63 + bi(1)), pow63_dec), 1)

  // Huge double (DBL_MAX = (2^53 - 1) * 2^971)
  let dbl_max = 0x7FEFFFFF_FFFFFFFFUL.reinterpret_as_double()
  let dbl_max_bi = ((bi(1) << 53) - bi(1)) << 971
  let dbl_max_dec = @eval.NumValue::decimal(
    @eval.Decimal::from_bigint(dbl_max_bi).unwrap(),
  )
  assert_eq(@eval.floor_to_bigint(dbl_max), dbl_max_bi)
  assert_eq(@eval.ceil_to_bigint(dbl_max), dbl_max_bi)
  assert_eq(@eval.compare_num(nv_bi(dbl_max_bi), dbl_max_dec), 0)
  assert_eq(@eval.compare_num(nv_bi(dbl_max_bi + bi(1)), dbl_max_dec), 1)
  assert_eq(
    @eval.compare_num(
      nv_bi(-dbl_max_bi - bi(1)),
      @eval.NumValue::decimal(@eval.Decimal::from_bigint(-dbl_max_bi).unwrap()),
    ),
    -1,
  )

  // Subnormals (0 < 5e-324 < 1, -1 < -5e-324 < 0)
  let min_sub = 1UL.reinterpret_as_double()
  assert_eq(@eval.floor_to_bigint(min_sub), bi(0))
  assert_eq(@eval.ceil_to_bigint(min_sub), bi(1))
  assert_eq(@eval.compare_num(nv_i(0), nv_f(min_sub)), -1)
  assert_eq(@eval.compare_num(nv_i(1), nv_f(min_sub)), 1)

  assert_eq(@eval.floor_to_bigint(-min_sub), bi(-1))
  assert_eq(@eval.ceil_to_bigint(-min_sub), bi(0))
  assert_eq(@eval.compare_num(nv_i(-1), nv_f(-min_sub)), -1)
  assert_eq(@eval.compare_num(nv_i(0), nv_f(-min_sub)), 1)

  // Fractional positive & negative numbers and exact integers
  assert_eq(@eval.floor_to_bigint(1.5), bi(1))
  assert_eq(@eval.ceil_to_bigint(1.5), bi(2))
  assert_eq(@eval.floor_to_bigint(-1.5), bi(-2))
  assert_eq(@eval.ceil_to_bigint(-1.5), bi(-1))
  assert_eq(@eval.floor_to_bigint(-2.0), bi(-2))
  assert_eq(@eval.ceil_to_bigint(-2.0), bi(-2))
  assert_eq(@eval.floor_to_bigint(0.9999999999999999), bi(0))
  assert_eq(@eval.ceil_to_bigint(0.9999999999999999), bi(1))
  assert_eq(@eval.floor_to_bigint(-0.0), bi(0))
  assert_eq(@eval.ceil_to_bigint(-0.0), bi(0))
}

///|
test "NumKind::unify follows lattice rules" {
  assert_eq(@eval.NumKind::Number.unify(Int), Some(@eval.NumKind::Int))
  assert_eq(@eval.NumKind::Int.unify(Number), Some(@eval.NumKind::Int))
  assert_eq(@eval.NumKind::Number.unify(Float), Some(@eval.NumKind::Float))
  assert_eq(@eval.NumKind::Float.unify(Number), Some(@eval.NumKind::Float))
  assert_eq(@eval.NumKind::Int.unify(Int), Some(@eval.NumKind::Int))
  assert_eq(@eval.NumKind::Float.unify(Float), Some(@eval.NumKind::Float))
  assert_eq(@eval.NumKind::Number.unify(Number), Some(@eval.NumKind::Number))
  assert_eq(@eval.NumKind::Int.unify(Float), None)
  assert_eq(@eval.NumKind::Float.unify(Int), None)
}

///|
test "NumBounds integer convergence, negative rounding, and endpoint tightening" {
  let int_ty = @eval.NumBounds::of_kind(Int)

  // int & >=1.5 & <4.2 == int & >=2 & <=4
  let b1 = must_unify(
    must_unify(int_ty, must_bound(Ge, nv_f(1.5))),
    must_bound(Lt, nv_f(4.2)),
  )
  let b1_expected = must_unify(
    must_unify(int_ty, must_bound(Ge, nv_i(2))),
    must_bound(Le, nv_i(4)),
  )
  assert_eq(b1, b1_expected)
  assert_eq(b1.format(), "int & >=2 & <=4")
  assert_true(b1.matches(nv_i(1)) is Err(_))
  assert_eq(b1.matches(nv_i(2)), Ok(()))
  assert_eq(b1.matches(nv_i(4)), Ok(()))
  assert_true(b1.matches(nv_i(5)) is Err(_))
  assert_true(b1.matches(nv_f(2.0)) is Err(_))

  // Negative fractional & exact bounds
  let neg_gt = must_unify(int_ty, must_bound(Gt, nv_f(-1.5)))
  assert_eq(neg_gt, must_unify(int_ty, must_bound(Ge, nv_i(-1))))
  let neg_lt = must_unify(int_ty, must_bound(Lt, nv_f(-1.5)))
  assert_eq(neg_lt, must_unify(int_ty, must_bound(Le, nv_i(-2))))
  let neg_gt_exact = must_unify(int_ty, must_bound(Gt, nv_f(-2.0)))
  assert_eq(neg_gt_exact, must_unify(int_ty, must_bound(Ge, nv_i(-1))))
  let neg_lt_exact = must_unify(int_ty, must_bound(Lt, nv_f(-2.0)))
  assert_eq(neg_lt_exact, must_unify(int_ty, must_bound(Le, nv_i(-3))))
  let neg_le_exact = must_unify(int_ty, must_bound(Le, nv_f(-2.0)))
  assert_eq(neg_le_exact, must_unify(int_ty, must_bound(Le, nv_i(-2))))

  // int & >1 & <2 -> Err (no integer strictly between 1 and 2)
  let gt1 = must_unify(int_ty, must_bound(Gt, nv_i(1)))
  assert_true(gt1.unify(must_bound(Lt, nv_i(2))) is Err(_))

  // int & >=1.5 & <=1.5 -> Err (no integer equals 1.5)
  let ge15 = must_unify(int_ty, must_bound(Ge, nv_f(1.5)))
  assert_true(ge15.unify(must_bound(Le, nv_f(1.5))) is Err(_))

  // Non-integral != dropped for int; integral != 3.0 normalizes to != Int(3)
  let drop_frac_neq = must_unify(int_ty, must_bound(Neq, nv_f(1.5)))
  assert_eq(drop_frac_neq, int_ty)
  let int_neq_3f = must_unify(int_ty, must_bound(Neq, nv_f(3.0)))
  let int_neq_3i = must_unify(int_ty, must_bound(Neq, nv_i(3)))
  assert_eq(int_neq_3f, int_neq_3i)
  assert_eq(int_neq_3f.format(), "int & !=3")

  // Endpoint tightening: int & >=1 & !=1 == int & >=2
  let tighten_lo = must_unify(
    must_unify(int_ty, must_bound(Ge, nv_i(1))),
    must_bound(Neq, nv_i(1)),
  )
  assert_eq(tighten_lo, must_unify(int_ty, must_bound(Ge, nv_i(2))))

  // Endpoint tightening: int & <=5 & !=5 == int & <=4
  let tighten_hi = must_unify(
    must_unify(int_ty, must_bound(Le, nv_i(5))),
    must_bound(Neq, nv_i(5)),
  )
  assert_eq(tighten_hi, must_unify(int_ty, must_bound(Le, nv_i(4))))

  // Full exhaustion via exclusions: int & >=1 & <=3 & !=1 & !=2 & !=3 -> Err
  let one_to_three = must_unify(
    must_unify(int_ty, must_bound(Ge, nv_i(1))),
    must_bound(Le, nv_i(3)),
  )
  let without_1_3 = must_unify(
    must_unify(one_to_three, must_bound(Neq, nv_i(1))),
    must_bound(Neq, nv_i(3)),
  )
  assert_eq(without_1_3.format(), "int & >=2 & <=2")
  assert_true(without_1_3.unify(must_bound(Neq, nv_i(2))) is Err(_))

  // int & >=1 & <=2 & !=1 & !=2 -> Err
  let one_to_two = must_unify(
    must_unify(int_ty, must_bound(Ge, nv_i(1))),
    must_bound(Le, nv_i(2)),
  )
  let without_1 = must_unify(one_to_two, must_bound(Neq, nv_i(1)))
  assert_true(without_1.unify(must_bound(Neq, nv_i(2))) is Err(_))
}

///|
test "NumBounds float/number bounds, non-concretization of >=5 & <=5, and contradictions" {
  // >=5 & <=5 is valid and remains a non-concrete bound (matches both 5 and 5.0)
  let eq5 = must_unify(must_bound(Ge, nv_i(5)), must_bound(Le, nv_i(5)))
  assert_eq(eq5.format(), ">=5 & <=5")
  assert_eq(eq5.matches(nv_i(5)), Ok(()))
  assert_eq(eq5.matches(nv_f(5.0)), Ok(()))
  assert_true(eq5.matches(nv_i(4)) is Err(_))
  assert_true(eq5.matches(nv_f(5.1)) is Err(_))

  // >=5 & <=5 & !=5 -> Err; >=5 & <=5 & !=5.0 -> Err
  assert_true(eq5.unify(must_bound(Neq, nv_i(5))) is Err(_))
  assert_true(eq5.unify(must_bound(Neq, nv_f(5.0))) is Err(_))

  // Strict point contradictions
  assert_true(must_bound(Ge, nv_i(5)).unify(must_bound(Lt, nv_i(5))) is Err(_))
  assert_true(must_bound(Gt, nv_i(5)).unify(must_bound(Le, nv_i(5))) is Err(_))
  assert_true(must_bound(Ge, nv_i(6)).unify(must_bound(Le, nv_i(5))) is Err(_))

  // Float bounds preserve float type and reject int concrete values
  let flt = must_unify(
    must_unify(@eval.NumBounds::of_kind(Float), must_bound(Gt, nv_f(0.5))),
    must_bound(Le, nv_f(2.5)),
  )
  assert_eq(flt.format(), "float & >0.5 & <=2.5")
  assert_eq(flt.matches(nv_f(1.5)), Ok(()))
  assert_eq(flt.matches(nv_f(2.5)), Ok(()))
  assert_true(flt.matches(nv_f(0.5)) is Err(_))
  assert_true(flt.matches(nv_i(2)) is Err(_))

  // Conflicting kinds int & float -> Err
  assert_true(
    @eval.NumBounds::of_kind(Int).unify(@eval.NumBounds::of_kind(Float))
    is Err(_),
  )

  // Unconstrained kind formatting
  assert_eq(@eval.NumBounds::of_kind(Number).format(), "number")
  assert_eq(@eval.NumBounds::of_kind(Int).format(), "int")
  assert_eq(@eval.NumBounds::of_kind(Float).format(), "float")

  // NaN / Inf rejected in NumValue::float (Decimal is always finite)
  let nan = 0.0 / 0.0
  let inf = 1.0 / 0.0
  assert_true(@eval.NumValue::float(nan) is Err(_))
  assert_true(@eval.NumValue::float(inf) is Err(_))
  assert_true(@eval.Decimal::from_double(nan) is Err(_))
  assert_true(@eval.Decimal::from_double(inf) is Err(_))
}

///|
test "predeclared_num_bounds covers all CUE numeric predeclared types" {
  let uint_b = @eval.predeclared_num_bounds("uint").unwrap()
  assert_eq(uint_b.format(), "int & >=0")
  assert_eq(uint_b.matches(nv_i(0)), Ok(()))
  assert_true(uint_b.matches(nv_i(-1)) is Err(_))
  assert_true(uint_b.matches(nv_f(0.0)) is Err(_))

  let u8 = @eval.predeclared_num_bounds("uint8").unwrap()
  assert_eq(u8.matches(nv_i(0)), Ok(()))
  assert_eq(u8.matches(nv_i(255)), Ok(()))
  assert_true(u8.matches(nv_i(256)) is Err(_))
  assert_true(u8.matches(nv_i(-1)) is Err(_))

  let i8 = @eval.predeclared_num_bounds("int8").unwrap()
  assert_eq(i8.matches(nv_i(-128)), Ok(()))
  assert_eq(i8.matches(nv_i(127)), Ok(()))
  assert_true(i8.matches(nv_i(-129)) is Err(_))
  assert_true(i8.matches(nv_i(128)) is Err(_))

  let u16 = @eval.predeclared_num_bounds("uint16").unwrap()
  assert_eq(u16.format(), "int & >=0 & <=65535")
  let i16 = @eval.predeclared_num_bounds("int16").unwrap()
  assert_eq(i16.format(), "int & >=-32768 & <=32767")

  let rune_b = @eval.predeclared_num_bounds("rune").unwrap()
  assert_eq(rune_b.matches(nv_i(0)), Ok(()))
  assert_eq(rune_b.matches(nv_i(0x10FFFF)), Ok(()))
  assert_true(rune_b.matches(nv_i(0x110000)) is Err(_))
  assert_true(rune_b.matches(nv_i(-1)) is Err(_))

  let u32 = @eval.predeclared_num_bounds("uint32").unwrap()
  assert_eq(u32.matches(nv_bi((bi(1) << 32) - bi(1))), Ok(()))
  assert_true(u32.matches(nv_bi(bi(1) << 32)) is Err(_))

  let i32 = @eval.predeclared_num_bounds("int32").unwrap()
  assert_eq(i32.matches(nv_bi(-(bi(1) << 31))), Ok(()))
  assert_eq(i32.matches(nv_bi((bi(1) << 31) - bi(1))), Ok(()))
  assert_true(i32.matches(nv_bi(bi(1) << 31)) is Err(_))

  let u64 = @eval.predeclared_num_bounds("uint64").unwrap()
  assert_eq(u64.matches(nv_bi((bi(1) << 64) - bi(1))), Ok(()))
  assert_true(u64.matches(nv_bi(bi(1) << 64)) is Err(_))

  let i64 = @eval.predeclared_num_bounds("int64").unwrap()
  assert_eq(i64.matches(nv_bi(-(bi(1) << 63))), Ok(()))
  assert_eq(i64.matches(nv_bi((bi(1) << 63) - bi(1))), Ok(()))
  assert_true(i64.matches(nv_bi(bi(1) << 63)) is Err(_))

  let u128 = @eval.predeclared_num_bounds("uint128").unwrap()
  assert_eq(u128.matches(nv_bi((bi(1) << 128) - bi(1))), Ok(()))
  assert_true(u128.matches(nv_bi(bi(1) << 128)) is Err(_))

  let i128 = @eval.predeclared_num_bounds("int128").unwrap()
  assert_eq(i128.matches(nv_bi(-(bi(1) << 127))), Ok(()))
  assert_eq(i128.matches(nv_bi((bi(1) << 127) - bi(1))), Ok(()))
  assert_true(i128.matches(nv_bi(bi(1) << 127)) is Err(_))

  // float32 / float64 accept both int and float within IEEE-754 range
  let f32 = @eval.predeclared_num_bounds("float32").unwrap()
  assert_eq(f32.matches(nv_i(42)), Ok(()))
  assert_eq(f32.matches(nv_f(3.4e38)), Ok(()))
  assert_true(f32.matches(nv_f(3.5e38)) is Err(_))

  let f64 = @eval.predeclared_num_bounds("float64").unwrap()
  assert_eq(f64.matches(nv_i(42)), Ok(()))
  assert_eq(f64.matches(nv_f(1.7976931348623157e+308)), Ok(()))
  assert_true(f64.matches(nv_bi(bi(1) << 1024)) is Err(_))

  assert_eq(
    @eval.predeclared_num_bounds("number"),
    Some(@eval.NumBounds::of_kind(Number)),
  )
  assert_eq(
    @eval.predeclared_num_bounds("int"),
    Some(@eval.NumBounds::of_kind(Int)),
  )
  assert_eq(
    @eval.predeclared_num_bounds("float"),
    Some(@eval.NumBounds::of_kind(Float)),
  )
  assert_eq(@eval.predeclared_num_bounds("string"), None)
}

///|
test "NumBounds satisfies lattice commutativity, associativity, and idempotence" {
  let samples : Array[@eval.NumBounds] = [
    @eval.NumBounds::of_kind(Number),
    @eval.NumBounds::of_kind(Int),
    @eval.NumBounds::of_kind(Float),
    must_bound(Ge, nv_i(1)),
    must_bound(Ge, nv_f(1.0)),
    must_bound(Gt, nv_f(1.0)),
    must_bound(Ge, nv_f(1.5)),
    must_bound(Le, nv_i(5)),
    must_bound(Lt, nv_f(5.0)),
    must_bound(Lt, nv_f(4.2)),
    must_bound(Neq, nv_i(1)),
    must_bound(Neq, nv_f(1.0)),
    must_bound(Neq, nv_i(2)),
    must_bound(Neq, nv_f(2.5)),
    must_bound(Neq, nv_i(5)),
  ]
  // Idempotence & Commutativity over all pairs
  for i in 0..<samples.length() {
    let a = samples[i]
    assert_eq(a.unify(a), Ok(a))
    for j in 0..<samples.length() {
      let b = samples[j]
      let ab = a.unify(b)
      let ba = b.unify(a)
      match (ab, ba) {
        (Ok(x), Ok(y)) => assert_eq(x, y)
        (Err(_), Err(_)) => ()
        _ => fail("commutativity mismatch at (\{i}, \{j})")
      }
    }
  }
  // Associativity over all triples (including tricky Int/Float/exclusion combos!)
  for i in 0..<samples.length() {
    for j in 0..<samples.length() {
      for k in 0..<samples.length() {
        let a = samples[i]
        let b = samples[j]
        let c = samples[k]
        let lhs = match a.unify(b) {
          Ok(ab) => ab.unify(c)
          Err(e) => Err(e)
        }
        let rhs = match b.unify(c) {
          Ok(bc) => a.unify(bc)
          Err(e) => Err(e)
        }
        match (lhs, rhs) {
          (Ok(x), Ok(y)) => assert_eq(x, y)
          (Err(_), Err(_)) => ()
          _ => fail("associativity mismatch at (\{i}, \{j}, \{k})")
        }
      }
    }
  }
}

///|
test "StringBounds ordering, Unicode UTF-8 order, contradictions, and lattice laws" {
  // Lexicographical (NOT shortlex!) and Unicode scalar / UTF-8 order (NOT UTF-16!)
  assert_eq(@eval.compare_cue_string("b", "aa"), 1)
  assert_eq(@eval.compare_cue_string("ab", "abc"), -1)
  assert_eq(@eval.compare_cue_string("😀", "\u{FFFD}"), 1)

  let ge_a = @eval.StringBounds::from_bound(Ge, "a")
  let le_z = @eval.StringBounds::from_bound(Le, "z")
  let neq_m = @eval.StringBounds::from_bound(Neq, "m")
  let combined = match ge_a.unify(le_z) {
    Ok(r) =>
      match r.unify(neq_m) {
        Ok(r2) => r2
        Err(msg) => fail("unexpected error: \{msg}")
      }
    Err(msg) => fail("unexpected error: \{msg}")
  }
  assert_eq(combined.format(), ">=\"a\" & <=\"z\" & !=\"m\"")
  assert_eq(combined.matches("a"), Ok(()))
  assert_eq(combined.matches("b"), Ok(()))
  assert_eq(combined.matches("z"), Ok(()))
  assert_true(combined.matches("m") is Err(_))
  assert_true(combined.matches("A") is Err(_))
  assert_true(combined.matches("za") is Err(_))
  assert_eq(@eval.StringBounds::any().format(), "string")

  // Endpoint tightening: >="a" & !="a" == >"a"
  let tightened = ge_a.unify(@eval.StringBounds::from_bound(Neq, "a"))
  assert_eq(tightened, Ok(@eval.StringBounds::from_bound(Gt, "a")))

  // Contradictions: >="z" & <"a", and >="a" & <="a" & !="a"
  assert_true(
    @eval.StringBounds::from_bound(Ge, "z").unify(
      @eval.StringBounds::from_bound(Lt, "a"),
    )
    is Err(_),
  )
  let eq_a = match ge_a.unify(@eval.StringBounds::from_bound(Le, "a")) {
    Ok(r) => r
    Err(msg) => fail("unexpected error: \{msg}")
  }
  assert_eq(eq_a.matches("a"), Ok(()))
  assert_true(eq_a.unify(@eval.StringBounds::from_bound(Neq, "a")) is Err(_))

  // Algebraic laws: commutativity, associativity, idempotence
  let samples : Array[@eval.StringBounds] = [
    @eval.StringBounds::any(),
    @eval.StringBounds::from_bound(Ge, "a"),
    @eval.StringBounds::from_bound(Gt, "a"),
    @eval.StringBounds::from_bound(Le, "m"),
    @eval.StringBounds::from_bound(Lt, "z"),
    @eval.StringBounds::from_bound(Neq, "a"),
    @eval.StringBounds::from_bound(Neq, "f"),
    @eval.StringBounds::from_bound(Neq, "m"),
  ]
  for i in 0..<samples.length() {
    let a = samples[i]
    assert_eq(a.unify(a), Ok(a))
    for j in 0..<samples.length() {
      let b = samples[j]
      match (a.unify(b), b.unify(a)) {
        (Ok(x), Ok(y)) => assert_eq(x, y)
        (Err(_), Err(_)) => ()
        _ => fail("StringBounds commutativity mismatch")
      }
      for k in 0..<samples.length() {
        let c = samples[k]
        let lhs = match a.unify(b) {
          Ok(ab) => ab.unify(c)
          Err(e) => Err(e)
        }
        let rhs = match b.unify(c) {
          Ok(bc) => a.unify(bc)
          Err(e) => Err(e)
        }
        match (lhs, rhs) {
          (Ok(x), Ok(y)) => assert_eq(x, y)
          (Err(_), Err(_)) => ()
          _ => fail("StringBounds associativity mismatch")
        }
      }
    }
  }
}

///|
test "BytesBounds ordering, contradictions, formatting, and lattice laws" {
  // Unsigned byte lexicographical order (NOT shortlex!)
  assert_eq(@eval.compare_cue_bytes(b"\x02", b"\x01\x00"), 1)
  assert_eq(@eval.compare_cue_bytes(b"\xff", b"\x00"), 1)
  assert_eq(@eval.compare_cue_bytes(b"ab", b"abc"), -1)

  let ge_a = @eval.BytesBounds::from_bound(Ge, b"a")
  let lt_z = @eval.BytesBounds::from_bound(Lt, b"z")
  let neq_m = @eval.BytesBounds::from_bound(Neq, b"m")
  let combined = match ge_a.unify(lt_z) {
    Ok(r) =>
      match r.unify(neq_m) {
        Ok(r2) => r2
        Err(msg) => fail("unexpected error: \{msg}")
      }
    Err(msg) => fail("unexpected error: \{msg}")
  }
  assert_eq(combined.format(), ">='a' & <'z' & !='m'")
  assert_eq(combined.matches(b"a"), Ok(()))
  assert_eq(combined.matches(b"b"), Ok(()))
  assert_true(combined.matches(b"m") is Err(_))
  assert_true(combined.matches(b"z") is Err(_))
  assert_eq(@eval.BytesBounds::any().format(), "bytes")

  // Contradictions
  assert_true(
    @eval.BytesBounds::from_bound(Ge, b"\xff").unify(
      @eval.BytesBounds::from_bound(Lt, b"\x01"),
    )
    is Err(_),
  )
  let eq_x = match ge_a.unify(@eval.BytesBounds::from_bound(Le, b"a")) {
    Ok(r) => r
    Err(msg) => fail("unexpected error: \{msg}")
  }
  assert_true(eq_x.unify(@eval.BytesBounds::from_bound(Neq, b"a")) is Err(_))

  // Algebraic laws: commutativity, associativity, idempotence
  let samples : Array[@eval.BytesBounds] = [
    @eval.BytesBounds::any(),
    @eval.BytesBounds::from_bound(Ge, b"\x01"),
    @eval.BytesBounds::from_bound(Gt, b"\x01"),
    @eval.BytesBounds::from_bound(Le, b"\x10"),
    @eval.BytesBounds::from_bound(Lt, b"\xff"),
    @eval.BytesBounds::from_bound(Neq, b"\x01"),
    @eval.BytesBounds::from_bound(Neq, b"\x08"),
    @eval.BytesBounds::from_bound(Neq, b"\x10"),
  ]
  for i in 0..<samples.length() {
    let a = samples[i]
    assert_eq(a.unify(a), Ok(a))
    for j in 0..<samples.length() {
      let b = samples[j]
      match (a.unify(b), b.unify(a)) {
        (Ok(x), Ok(y)) => assert_eq(x, y)
        (Err(_), Err(_)) => ()
        _ => fail("BytesBounds commutativity mismatch")
      }
      for k in 0..<samples.length() {
        let c = samples[k]
        let lhs = match a.unify(b) {
          Ok(ab) => ab.unify(c)
          Err(e) => Err(e)
        }
        let rhs = match b.unify(c) {
          Ok(bc) => a.unify(bc)
          Err(e) => Err(e)
        }
        match (lhs, rhs) {
          (Ok(x), Ok(y)) => assert_eq(x, y)
          (Err(_), Err(_)) => ()
          _ => fail("BytesBounds associativity mismatch")
        }
      }
    }
  }
}

///|
test "EvalLimits defaults and EvalBudget enforces all resource guardrails" {
  let def = @eval.EvalLimits::default()
  assert_eq(def.max_source_bytes, 1_048_576)
  assert_eq(def.max_ast_nodes, 100_000)
  assert_eq(def.max_eval_steps, 200_000)
  assert_eq(def.max_depth, 128)
  assert_eq(def.max_disjunction_branches, 256)
  assert_eq(def.max_output_bytes, 4_194_304)

  let limits : @eval.EvalLimits = {
    max_source_bytes: 16,
    max_ast_nodes: 10,
    max_eval_steps: 3,
    max_depth: 2,
    max_disjunction_branches: 4,
    max_output_bytes: 32,
  }
  let budget = @eval.EvalBudget::new(limits)
  assert_eq(budget.limits(), limits)
  assert_eq(budget.steps_used(), 0)
  assert_eq(budget.current_depth(), 0)

  // Source bytes
  assert_eq(budget.check_source_bytes(16), Ok(()))
  assert_eq(
    budget.check_source_bytes(17),
    Err(@eval.LimitError::SourceBytesExceeded(17, 16)),
  )

  // Steps
  assert_eq(budget.consume_step(), Ok(()))
  assert_eq(budget.consume_step(), Ok(()))
  assert_eq(budget.consume_step(), Ok(()))
  assert_eq(budget.steps_used(), 3)
  assert_eq(
    budget.consume_step(),
    Err(@eval.LimitError::EvalStepsExceeded(4, 3)),
  )
  assert_eq(budget.steps_used(), 3)

  // Depth
  assert_eq(budget.enter_depth(), Ok(()))
  assert_eq(budget.enter_depth(), Ok(()))
  assert_eq(budget.current_depth(), 2)
  assert_eq(budget.enter_depth(), Err(@eval.LimitError::MaxDepthExceeded(3, 2)))
  // Depth does not increment on error
  assert_eq(budget.current_depth(), 2)
  budget.leave_depth()
  assert_eq(budget.current_depth(), 1)
  budget.leave_depth()
  budget.leave_depth() // saturates at 0
  assert_eq(budget.current_depth(), 0)

  // Disjunction branches & output bytes
  assert_eq(budget.check_branches(4), Ok(()))
  assert_eq(
    budget.check_branches(5),
    Err(@eval.LimitError::DisjunctionBranchesExceeded(5, 4)),
  )
  assert_eq(budget.check_output_bytes(32), Ok(()))
  assert_eq(
    budget.check_output_bytes(33),
    Err(@eval.LimitError::OutputBytesExceeded(33, 32)),
  )

  // LimitError::message() produces clear diagnostics
  assert_true(
    @eval.LimitError::SourceBytesExceeded(17, 16).message().contains("17"),
  )
  assert_true(
    @eval.LimitError::AstNodesExceeded(11, 10).message().contains("10"),
  )
  assert_true(@eval.LimitError::EvalStepsExceeded(4, 3).message().contains("4"))
  assert_true(@eval.LimitError::MaxDepthExceeded(3, 2).message().contains("2"))
  assert_true(
    @eval.LimitError::DisjunctionBranchesExceeded(5, 4).message().contains("5"),
  )
  assert_true(
    @eval.LimitError::OutputBytesExceeded(33, 32).message().contains("33"),
  )
}

///|
test "count_file_ast_nodes and count_expr_ast_nodes count accurately and short-circuit" {
  let src =
    #|package app
    #|import "strings"
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|  items: [for x in [1, 2] if x > 0 { x }]
    #|}
  let file = match @syntax.parse_file(src) {
    Ok(f) => f
    Err(err) => fail("unexpected parse error: \{err.message()}")
  }
  let total = match @eval.count_file_ast_nodes(file, 10_000) {
    Ok(n) => n
    Err(err) => fail("unexpected limit error: \{err.message()}")
  }
  assert_true(total > 10)
  // Exact boundary succeeds, total - 1 short-circuits immediately
  assert_eq(@eval.count_file_ast_nodes(file, total), Ok(total))
  assert_eq(
    @eval.count_file_ast_nodes(file, total - 1),
    Err(@eval.LimitError::AstNodesExceeded(total, total - 1)),
  )
  assert_eq(
    @eval.count_file_ast_nodes(file, 0),
    Err(@eval.LimitError::AstNodesExceeded(1, 0)),
  )

  // Deeply nested expression tests iterative stack-safety + short-circuiting
  let pos : @syntax.Position = { offset: 0, line: 1, column: 1, }
  let sp : @syntax.Span = { start: pos, end: pos, }
  let mut deep : @syntax.Expr = @syntax.Expr::Int("1", sp)
  for _ in 0..<2_000 {
    deep = @syntax.Expr::Paren(deep, sp)
  }
  assert_eq(@eval.count_expr_ast_nodes(deep, 2_001), Ok(2_001))
  assert_eq(
    @eval.count_expr_ast_nodes(deep, 50),
    Err(@eval.LimitError::AstNodesExceeded(51, 50)),
  )
}

///|
test "parse_float_literal handles extreme exponents offset by mantissa/fraction digits" {
  // 1 followed by 1,000,005 zeros with e-1000005 equals exact 1.0 (beats old 1_000_000 saturation)
  let big_int_sb = StringBuilder()
  big_int_sb.write_char('1')
  for _ in 0..<1_000_005 {
    big_int_sb.write_char('0')
  }
  big_int_sb.write_string("e-1000005")
  assert_eq(@eval.parse_float_literal(big_int_sb.to_string()), Ok(1.0))

  // 0. followed by 1,000,005 zeros and '1' with e+1000006 equals exact 1.0
  let big_frac_sb = StringBuilder()
  big_frac_sb.write_string("0.")
  for _ in 0..<1_000_005 {
    big_frac_sb.write_char('0')
  }
  big_frac_sb.write_string("1e+1000006")
  assert_eq(@eval.parse_float_literal(big_frac_sb.to_string()), Ok(1.0))

  // Truly overflowing and underflowing huge exponents still overflow/underflow cleanly
  assert_true(@eval.parse_float_literal("1e+999999999999") is Err(_))
  assert_eq(@eval.parse_float_literal("1e-999999999999"), Ok(0.0))

  // Intentionally preserve CUE arbitrary-precision float open interval (>2^53 & <2^53+2)
  let pow53 = 9007199254740992.0
  let pow53_plus_2 = 9007199254740994.0
  let float_open = must_unify(
    must_unify(@eval.NumBounds::of_kind(Float), must_bound(Gt, nv_f(pow53))),
    must_bound(Lt, nv_f(pow53_plus_2)),
  )
  assert_eq(float_open.kind, @eval.NumKind::Float)
}

///|
test "StringBounds and BytesBounds detect empty adjacent open intervals" {
  // StringBounds: >"a" & <"a\u{00}" is empty
  assert_true(
    @eval.StringBounds::from_bound(Gt, "a").unify(
      @eval.StringBounds::from_bound(Lt, "a\u{00}"),
    )
    is Err(_),
  )
  // >"" & <"\u{00}" is empty
  assert_true(
    @eval.StringBounds::from_bound(Gt, "").unify(
      @eval.StringBounds::from_bound(Lt, "\u{00}"),
    )
    is Err(_),
  )
  // >="a" & !="a" & <"a\u{00}" reduces to >"a" & <"a\u{00}" -> Err
  let ge_a_lt_a0 = match
    @eval.StringBounds::from_bound(Ge, "a").unify(
      @eval.StringBounds::from_bound(Lt, "a\u{00}"),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_true(
    ge_a_lt_a0.unify(@eval.StringBounds::from_bound(Neq, "a")) is Err(_),
  )
  // >"a" & <="a\u{00}" is valid (matches "a\u{00}"), but excluding "a\u{00}" makes it empty
  let gt_a_le_a0 = match
    @eval.StringBounds::from_bound(Gt, "a").unify(
      @eval.StringBounds::from_bound(Le, "a\u{00}"),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(gt_a_le_a0.matches("a\u{00}"), Ok(()))
  assert_true(
    gt_a_le_a0.unify(@eval.StringBounds::from_bound(Neq, "a\u{00}")) is Err(_),
  )
  // Chain of null-byte exclusions: >"a" & !="a\u{00}" & <"a\u{00}\u{00}" -> Err
  let gt_a_neq_a0 = match
    @eval.StringBounds::from_bound(Gt, "a").unify(
      @eval.StringBounds::from_bound(Neq, "a\u{00}"),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_true(
    gt_a_neq_a0.unify(@eval.StringBounds::from_bound(Lt, "a\u{00}\u{00}"))
    is Err(_),
  )

  // BytesBounds: >b"a" & <b"a\x00" is empty
  assert_true(
    @eval.BytesBounds::from_bound(Gt, b"a").unify(
      @eval.BytesBounds::from_bound(Lt, b"a\x00"),
    )
    is Err(_),
  )
  // >b"" & <b"\x00" is empty
  assert_true(
    @eval.BytesBounds::from_bound(Gt, b"").unify(
      @eval.BytesBounds::from_bound(Lt, b"\x00"),
    )
    is Err(_),
  )
  // >=b"a" & !=b"a" & <b"a\x00" -> Err
  let b_ge_lt = match
    @eval.BytesBounds::from_bound(Ge, b"a").unify(
      @eval.BytesBounds::from_bound(Lt, b"a\x00"),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_true(b_ge_lt.unify(@eval.BytesBounds::from_bound(Neq, b"a")) is Err(_))
  // >b"a" & <=b"a\x00" is valid (matches b"a\x00"), excluding b"a\x00" -> Err
  let b_gt_le = match
    @eval.BytesBounds::from_bound(Gt, b"a").unify(
      @eval.BytesBounds::from_bound(Le, b"a\x00"),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(b_gt_le.matches(b"a\x00"), Ok(()))
  assert_true(
    b_gt_le.unify(@eval.BytesBounds::from_bound(Neq, b"a\x00")) is Err(_),
  )
  // Chain: >b"a" & !=b"a\x00" & <b"a\x00\x00" -> Err
  let b_gt_neq = match
    @eval.BytesBounds::from_bound(Gt, b"a").unify(
      @eval.BytesBounds::from_bound(Neq, b"a\x00"),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_true(
    b_gt_neq.unify(@eval.BytesBounds::from_bound(Lt, b"a\x00\x00")) is Err(_),
  )
}

///|
test "StringBounds and BytesBounds detect empty upper bounds when lower is None" {
  // StringBounds: <"" is unsatisfiable
  assert_true(
    @eval.StringBounds::any().unify(@eval.StringBounds::from_bound(Lt, ""))
    is Err(_),
  )
  // <="" is satisfiable (witness ""), but <="" & !="" is unsatisfiable
  let s_le_empty = match
    @eval.StringBounds::any().unify(@eval.StringBounds::from_bound(Le, "")) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(s_le_empty.matches(""), Ok(()))
  assert_true(
    s_le_empty.unify(@eval.StringBounds::from_bound(Neq, "")) is Err(_),
  )
  // <="\u{00}" & !="" is satisfiable (witness "\u{00}"), excluding "\u{00}" makes it empty
  let s_le_zero_neq_empty = match
    @eval.StringBounds::from_bound(Le, "\u{00}").unify(
      @eval.StringBounds::from_bound(Neq, ""),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(s_le_zero_neq_empty.matches("\u{00}"), Ok(()))
  assert_true(
    s_le_zero_neq_empty.unify(@eval.StringBounds::from_bound(Neq, "\u{00}"))
    is Err(_),
  )
  // <"\u{00}" & !="" is unsatisfiable
  assert_true(
    @eval.StringBounds::from_bound(Lt, "\u{00}").unify(
      @eval.StringBounds::from_bound(Neq, ""),
    )
    is Err(_),
  )
  // <"\u{00}" alone is satisfiable (witness "")
  let s_lt_zero = match
    @eval.StringBounds::any().unify(
      @eval.StringBounds::from_bound(Lt, "\u{00}"),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(s_lt_zero.matches(""), Ok(()))

  // BytesBounds: <'' is unsatisfiable
  assert_true(
    @eval.BytesBounds::any().unify(@eval.BytesBounds::from_bound(Lt, b""))
    is Err(_),
  )
  // <='' is satisfiable (witness b""), but <='' & !='' is unsatisfiable
  let b_le_empty = match
    @eval.BytesBounds::any().unify(@eval.BytesBounds::from_bound(Le, b"")) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(b_le_empty.matches(b""), Ok(()))
  assert_true(
    b_le_empty.unify(@eval.BytesBounds::from_bound(Neq, b"")) is Err(_),
  )
  // <=b"\x00" & !=b"" is satisfiable (witness b"\x00"), excluding b"\x00" makes it empty
  let b_le_zero_neq_empty = match
    @eval.BytesBounds::from_bound(Le, b"\x00").unify(
      @eval.BytesBounds::from_bound(Neq, b""),
    ) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(b_le_zero_neq_empty.matches(b"\x00"), Ok(()))
  assert_true(
    b_le_zero_neq_empty.unify(@eval.BytesBounds::from_bound(Neq, b"\x00"))
    is Err(_),
  )
  // <b"\x00" & !=b"" is unsatisfiable
  assert_true(
    @eval.BytesBounds::from_bound(Lt, b"\x00").unify(
      @eval.BytesBounds::from_bound(Neq, b""),
    )
    is Err(_),
  )
  // <b"\x00" alone is satisfiable (witness b"")
  let b_lt_zero = match
    @eval.BytesBounds::any().unify(@eval.BytesBounds::from_bound(Lt, b"\x00")) {
    Ok(b) => b
    Err(e) => fail("unexpected error: \{e}")
  }
  assert_eq(b_lt_zero.matches(b""), Ok(()))
}
