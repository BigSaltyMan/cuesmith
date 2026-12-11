///|
fn w11_assert_float_close(
  val : @eval.Value?,
  expected : Double,
  tol~ : Double = 1.0e-12,
) -> Unit raise {
  match val {
    Some(Float(d)) =>
      match d.to_double() {
        Ok(got) => {
          let diff = (got - expected).abs()
          let scale = if expected.abs() > 1.0 { expected.abs() } else { 1.0 }
          if !(diff <= tol * scale) {
            fail(
              "float mismatch: got=\{got}, expected=\{expected}, diff=\{diff}",
            )
          }
        }
        Err(msg) => fail("unexpected decimal->double failure: \{msg}")
      }
    _ => fail("expected Some(Float(_))")
  }
}

///|
fn w11_dec(raw : String) -> @eval.Value {
  @eval.Value::decimal(@eval.parse_decimal_literal(raw).unwrap())
}

///|
test "wave 11 math integer and high-precision decimal constants" {
  let b = ta_budget()
  assert_eq(
    @builtins.eval_math_value("MaxExp", b),
    Some(@eval.Value::Int(BigInt::from_int(2147483647))),
  )
  assert_eq(
    @builtins.eval_math_value("MinExp", b),
    Some(@eval.Value::Int(BigInt::from_int(-2147483648))),
  )
  assert_eq(
    @builtins.eval_math_value("MaxPrec", b),
    Some(@eval.Value::Int(BigInt::from_int64(4294967295L))),
  )
  assert_eq(@builtins.eval_math_value("ToNearestEven", b), Some(ta_int(0)))
  assert_eq(@builtins.eval_math_value("ToNearestAway", b), Some(ta_int(1)))
  assert_eq(@builtins.eval_math_value("ToZero", b), Some(ta_int(2)))
  assert_eq(@builtins.eval_math_value("AwayFromZero", b), Some(ta_int(3)))
  assert_eq(@builtins.eval_math_value("ToNegativeInf", b), Some(ta_int(4)))
  assert_eq(@builtins.eval_math_value("ToPositiveInf", b), Some(ta_int(5)))
  assert_eq(@builtins.eval_math_value("Below", b), Some(ta_int(-1)))
  assert_eq(@builtins.eval_math_value("Exact", b), Some(ta_int(0)))
  assert_eq(@builtins.eval_math_value("Above", b), Some(ta_int(1)))
  assert_eq(@builtins.eval_math_value("MaxBase", b), Some(ta_int(62)))

  // New SqrtE, SqrtPi, SqrtPhi exact 63-digit decimals
  assert_eq(
    @builtins.eval_math_value("SqrtE", b),
    Some(
      w11_dec(
        "1.64872127070012814684865078781416357165377610071014801157507931",
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("SqrtPi", b),
    Some(
      w11_dec(
        "1.77245385090551602729816748334114518279754945612238712821380779",
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("SqrtPhi", b),
    Some(
      w11_dec(
        "1.27201964951406896425242246173749149171560804184009624861664038",
      ),
    ),
  )
}

///|
test "wave 11 math Trunc RoundToEven Signbit Jacobi" {
  let b = ta_budget()
  // Trunc
  assert_eq(
    @builtins.eval_math_call("Trunc", [@eval.Value::float(1.9)], b),
    Some(ta_int(1)),
  )
  assert_eq(
    @builtins.eval_math_call("Trunc", [@eval.Value::float(-1.9)], b),
    Some(ta_int(-1)),
  )
  assert_eq(
    @builtins.eval_math_call("Trunc", [ta_int(-42)], b),
    Some(ta_int(-42)),
  )

  // RoundToEven (banker's rounding)
  assert_eq(
    @builtins.eval_math_call("RoundToEven", [@eval.Value::float(0.5)], b),
    Some(ta_int(0)),
  )
  assert_eq(
    @builtins.eval_math_call("RoundToEven", [@eval.Value::float(1.5)], b),
    Some(ta_int(2)),
  )
  assert_eq(
    @builtins.eval_math_call("RoundToEven", [@eval.Value::float(2.5)], b),
    Some(ta_int(2)),
  )
  assert_eq(
    @builtins.eval_math_call("RoundToEven", [@eval.Value::float(-0.5)], b),
    Some(ta_int(0)),
  )
  assert_eq(
    @builtins.eval_math_call("RoundToEven", [@eval.Value::float(-1.5)], b),
    Some(ta_int(-2)),
  )
  assert_eq(
    @builtins.eval_math_call("RoundToEven", [@eval.Value::float(-2.5)], b),
    Some(ta_int(-2)),
  )
  assert_eq(
    @builtins.eval_math_call(
      "RoundToEven",
      [w11_dec("2.5000000000000000000000000000001")],
      b,
    ),
    Some(ta_int(3)),
  )
  assert_eq(
    @builtins.eval_math_call("RoundToEven", [ta_int(5)], b),
    Some(ta_int(5)),
  )

  // Signbit 1-arg function + 0-arg validator
  assert_eq(
    @builtins.eval_math_call("Signbit", [ta_int(-1)], b),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_math_call("Signbit", [ta_int(0)], b),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_math_call("Signbit", [@eval.Value::float(-0.0)], b),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_math_call("Signbit", [@eval.Value::float(-0.5)], b),
    Some(Bool(true)),
  )
  let sb_ok = ta_eval(
    (
      #|import "math"
      #|ok1: math.Signbit & -1
      #|ok2: math.Signbit & -0.5
      #|pick: (*1 | -2) & math.Signbit
    ),
  )
  assert_false(sb_ok.is_bottom())
  assert_eq(
    @codec.export_json_with_config(
      [
        (
          #|import "math"
          #|ok1: math.Signbit & -1
          #|ok2: math.Signbit & -0.5
          #|pick: (*1 | -2) & math.Signbit
        ),
      ],
      ta_config(),
    ),
    Ok("{\"ok1\":-1,\"ok2\":-0.5,\"pick\":-2}"),
  )
  for
    bad_cue in [
      "import \"math\"\nx: math.Signbit & 0", "import \"math\"\nx: math.Signbit & -0.0",
      "import \"math\"\nx: math.Signbit & 1",
    ] {
    assert_true(ta_has_err_kind(ta_eval(bad_cue), ValueConflict))
  }
  assert_true(
    ta_has_err_kind(
      ta_eval("import \"math\"\nx: math.Signbit & \"a\""),
      TypeConflict,
    ),
  )

  // Jacobi
  assert_eq(
    @builtins.eval_math_call("Jacobi", [ta_int(1001), ta_int(9907)], b),
    Some(ta_int(-1)),
  )
  assert_eq(
    @builtins.eval_math_call("Jacobi", [ta_int(-5), ta_int(7)], b),
    Some(ta_int(1)),
  )
  assert_eq(
    @builtins.eval_math_call("Jacobi", [ta_int(0), ta_int(1)], b),
    Some(ta_int(1)),
  )
  assert_eq(
    @builtins.eval_math_call("Jacobi", [ta_int(6), ta_int(9)], b),
    Some(ta_int(0)),
  )
  assert_eq(
    @builtins.eval_math_call("Jacobi", [ta_int(2), ta_int(-3)], b),
    Some(ta_int(-1)),
  )
  assert_eq(
    @builtins.eval_math_call("Jacobi", [ta_int(-1), ta_int(-3)], b),
    Some(ta_int(1)),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Jacobi", [ta_int(2), ta_int(2)], b).unwrap(),
      InvalidArg,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Jacobi", [ta_int(2), ta_int(0)], b).unwrap(),
      InvalidArg,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call(
        "Jacobi",
        [@eval.Value::float(2.0), ta_int(3)],
        b,
      ).unwrap(),
      InvalidArg,
    ),
  )
}

///|
test "wave 11 math elementary and IEEE-754 functions" {
  let b = ta_budget()
  w11_assert_float_close(@builtins.eval_math_call("Acos", [ta_int(1)], b), 0.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Acos", [ta_int(0)], b),
    1.5707963267948966,
  )
  w11_assert_float_close(@builtins.eval_math_call("Acosh", [ta_int(1)], b), 0.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Acosh", [ta_int(2)], b),
    1.3169578969248166,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Asin", [@eval.Value::float(0.5)], b),
    0.5235987755982989,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Asinh", [ta_int(1)], b),
    0.881373587019543,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Atan", [ta_int(1)], b),
    0.7853981633974483,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Atan2", [ta_int(1), ta_int(0)], b),
    1.5707963267948966,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Atanh", [@eval.Value::float(0.5)], b),
    0.5493061443340548,
  )
  w11_assert_float_close(@builtins.eval_math_call("Cbrt", [ta_int(27)], b), 3.0)
  w11_assert_float_close(@builtins.eval_math_call("Cos", [ta_int(0)], b), 1.0)
  w11_assert_float_close(@builtins.eval_math_call("Cosh", [ta_int(0)], b), 1.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Exp", [ta_int(1)], b),
    2.718281828459045,
  )
  w11_assert_float_close(@builtins.eval_math_call("Exp2", [ta_int(3)], b), 8.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Exp2", [@eval.Value::float(2.5)], b),
    5.656854249492381,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Expm1", [@eval.Value::float(1.0e-12)], b),
    1.0e-12,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Hypot", [ta_int(3), ta_int(4)], b),
    5.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Ldexp", [@eval.Value::float(1.5), ta_int(2)], b),
    6.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Ldexp",
      [@eval.Value::float(1.0), ta_int(-2000)],
      b,
    ),
    0.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Log", [ta_int(10)], b),
    2.302585092994046,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Log10", [ta_int(100)], b),
    2.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Log1p", [@eval.Value::float(1.0e-12)], b),
    1.0e-12,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Log2", [ta_int(1024)], b),
    10.0,
  )
  w11_assert_float_close(@builtins.eval_math_call("Sin", [ta_int(0)], b), 0.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Sinh", [ta_int(1)], b),
    1.1752011936438014,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Tan", [ta_int(1)], b),
    1.5574077246549023,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Tanh", [ta_int(1)], b),
    0.7615941559557649,
  )

  // IEEE-754 bit/arithmetic ops
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Copysign",
      [@eval.Value::float(3.5), ta_int(-1)],
      b,
    ),
    -3.5,
  )
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Copysign",
      [@eval.Value::float(-3.5), ta_int(0)],
      b,
    ),
    3.5,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Dim", [ta_int(4), ta_int(1)], b),
    3.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Dim", [ta_int(1), ta_int(4)], b),
    0.0,
  )
  assert_eq(@builtins.eval_math_call("Ilogb", [ta_int(8)], b), Some(ta_int(3)))
  assert_eq(
    @builtins.eval_math_call("Ilogb", [@eval.Value::float(-0.25)], b),
    Some(ta_int(-2)),
  )
  assert_eq(
    @builtins.eval_math_call("Ilogb", [ta_int(0)], b),
    Some(ta_int(-2147483648)),
  )
  assert_eq(
    @builtins.eval_math_call("Ilogb", [@eval.Value::float(1.0e-315)], b),
    Some(ta_int(-1047)),
  )
  w11_assert_float_close(@builtins.eval_math_call("Logb", [ta_int(8)], b), 3.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Logb", [@eval.Value::float(-0.25)], b),
    -2.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Mod", [@eval.Value::float(5.5), ta_int(2)], b),
    1.5,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Mod", [@eval.Value::float(-5.5), ta_int(2)], b),
    -1.5,
  )
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Mod",
      [w11_dec("100000000000000000000"), ta_int(3)],
      b,
    ),
    1.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Remainder",
      [@eval.Value::float(5.5), ta_int(2)],
      b,
    ),
    -0.5,
  )
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Remainder",
      [@eval.Value::float(3.0), ta_int(2)],
      b,
    ),
    -1.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Remainder",
      [@eval.Value::float(5.0), ta_int(2)],
      b,
    ),
    1.0,
  )

  // Pow10 exact Int and exact Decimal
  assert_eq(@builtins.eval_math_call("Pow10", [ta_int(0)], b), Some(ta_int(1)))
  assert_eq(
    @builtins.eval_math_call("Pow10", [ta_int(3)], b),
    Some(ta_int(1000)),
  )
  assert_eq(
    @builtins.eval_math_call("Pow10", [ta_int(-2)], b),
    Some(w11_dec("0.01")),
  )
  assert_eq(
    @builtins.eval_math_call("Pow10", [ta_int(-400)], b),
    Some(w11_dec("1e-400")),
  )
  assert_eq(
    @builtins.eval_math_call("Pow10", [ta_int(400)], b),
    Some(
      @eval.Value::Int(
        @eval.Decimal::from_parts(BigInt::from_int(1), 400)
        .unwrap()
        .trunc()
        .unwrap(),
      ),
    ),
  )

  // Fail-closed domain errors -> InvalidOp / InvalidArg / ResourceLimit
  for
    bad in [
      @builtins.eval_math_call("Acos", [ta_int(2)], b).unwrap(),
      @builtins.eval_math_call("Log", [ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Logb", [ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Mod", [ta_int(1), ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Remainder", [ta_int(1), ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Ldexp", [ta_int(1), ta_int(2000)], b).unwrap(),
    ] {
    assert_true(ta_has_err_kind(bad, InvalidOp))
  }
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Pow10", [ta_int(5_000_000)], b).unwrap(),
      ResourceLimit,
    ),
  )
}

///|
test "wave 11 math special functions vs cue v0.12.1 reference" {
  let b = ta_budget()
  // Erf & Erfc
  w11_assert_float_close(@builtins.eval_math_call("Erf", [ta_int(0)], b), 0.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Erf", [@eval.Value::float(0.5)], b),
    0.5204998778130465,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erf", [ta_int(1)], b),
    0.8427007929497149,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erf", [ta_int(-2)], b),
    -0.9953222650189527,
  )
  w11_assert_float_close(@builtins.eval_math_call("Erf", [ta_int(10)], b), 1.0)
  w11_assert_float_close(@builtins.eval_math_call("Erfc", [ta_int(0)], b), 1.0)
  w11_assert_float_close(
    @builtins.eval_math_call("Erfc", [ta_int(1)], b),
    0.15729920705028513,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfc", [ta_int(-1)], b),
    1.8427007929497148,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfc", [ta_int(5)], b),
    1.5374597944280351e-12,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfc", [ta_int(20)], b),
    5.3958656116079005e-176,
  )

  // Erfinv & Erfcinv
  w11_assert_float_close(
    @builtins.eval_math_call("Erfinv", [ta_int(0)], b),
    0.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfinv", [@eval.Value::float(0.5)], b),
    0.4769362762044699,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfinv", [@eval.Value::float(-0.9)], b),
    -1.1630871536766738,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfinv", [@eval.Value::float(0.999999)], b),
    3.4589107372754984,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfcinv", [ta_int(1)], b),
    0.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfcinv", [@eval.Value::float(0.5)], b),
    0.4769362762044699,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Erfcinv", [@eval.Value::float(1.5)], b),
    -0.4769362762044699,
  )

  // Gamma
  w11_assert_float_close(
    @builtins.eval_math_call("Gamma", [@eval.Value::float(0.5)], b),
    1.7724538509055159,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Gamma", [ta_int(5)], b),
    24.0,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Gamma", [@eval.Value::float(-0.5)], b),
    -3.5449077018110318,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Gamma", [@eval.Value::float(-1.5)], b),
    2.363271801207355,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Gamma", [ta_int(100)], b),
    9.332621544394423e155,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Gamma", [@eval.Value::float(150.5)], b),
    4.661072627097374e261,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Gamma", [@eval.Value::float(-150.5)], b),
    -4.478447658150645e-264,
  )

  // Bessel J0, Y0, J1, Y1, Jn, Yn
  w11_assert_float_close(
    @builtins.eval_math_call("J0", [@eval.Value::float(0.1)], b),
    0.99750156206604,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("J0", [@eval.Value::float(2.0)], b),
    0.22389077914123567,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("J0", [@eval.Value::float(12.0)], b),
    0.047689310796833535,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("J0", [@eval.Value::float(1.0e10)], b),
    0.0000021755917502468914,
    tol=1.0e-8,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Y0", [@eval.Value::float(0.1)], b),
    -1.5342386513503667,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Y0", [@eval.Value::float(2.0)], b),
    0.5103756726497451,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Y0", [@eval.Value::float(12.0)], b),
    -0.22523731263436145,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("J1", [@eval.Value::float(1.5)], b),
    0.5579365079100996,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("J1", [ta_int(-3)], b),
    -0.33905895852593637,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Y1", [@eval.Value::float(1.5)], b),
    -0.4123086269739113,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Y1", [@eval.Value::float(12.0)], b),
    -0.05709921826089652,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Jn", [ta_int(3), ta_int(2)], b),
    0.12894324947440208,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Jn", [ta_int(-3), ta_int(2)], b),
    -0.12894324947440208,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Jn", [ta_int(10), ta_int(2)], b),
    2.515386282716737e-7,
  )
  w11_assert_float_close(
    @builtins.eval_math_call(
      "Jn",
      [ta_int(2), @eval.Value::float(2.404825557695773)],
      b,
    ),
    0.4317548070196803,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Yn", [ta_int(3), ta_int(2)], b),
    -1.127783776840428,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Yn", [ta_int(-3), ta_int(2)], b),
    1.127783776840428,
  )
  w11_assert_float_close(
    @builtins.eval_math_call("Yn", [ta_int(10), ta_int(2)], b),
    -129184.54220803932,
  )

  // Singularities / domain errors -> InvalidOp
  for
    bad in [
      @builtins.eval_math_call("Erfinv", [ta_int(1)], b).unwrap(),
      @builtins.eval_math_call("Erfcinv", [ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Erfcinv", [ta_int(2)], b).unwrap(),
      @builtins.eval_math_call("Gamma", [ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Gamma", [ta_int(-1)], b).unwrap(),
      @builtins.eval_math_call("Gamma", [ta_int(172)], b).unwrap(),
      @builtins.eval_math_call("Y0", [ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Y0", [ta_int(-1)], b).unwrap(),
      @builtins.eval_math_call("Y1", [ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Yn", [ta_int(2), ta_int(0)], b).unwrap(),
      @builtins.eval_math_call("Yn", [ta_int(2), ta_int(-1)], b).unwrap(),
    ] {
    assert_true(ta_has_err_kind(bad, InvalidOp))
  }

  // Budget exhaustion on iterative special functions
  let tight = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  })
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Jn", [ta_int(50), ta_int(2)], tight).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Jacobi", [ta_int(1001), ta_int(9907)], tight).unwrap(),
      ResourceLimit,
    ),
  )
}

///|
test "wave 11 math end-to-end CUE evaluation" {
  let src =
    #|import "math"
    #|maxExp: math.MaxExp
    #|minExp: math.MinExp
    #|maxPrec: math.MaxPrec
    #|base: math.MaxBase
    #|truncPos: math.Trunc(3.9)
    #|truncNeg: math.Trunc(-3.9)
    #|rteEven: math.RoundToEven(2.5)
    #|rteOdd: math.RoundToEven(3.5)
    #|sbTrue: math.Signbit(-0.25)
    #|sbFalse: math.Signbit(0)
    #|jac: math.Jacobi(1001, 9907)
    #|p10Pos: math.Pow10(3)
    #|p10Neg: math.Pow10(-2)
    #|ilog: math.Ilogb(8)
    #|negOnly: math.Signbit & -5
  let res = ta_eval(src)
  match res {
    Struct(s) => {
      let mut found = 0
      for f in s.fields {
        match f.name {
          "maxExp" => {
            assert_eq(f.value, ta_int(2147483647))
            found += 1
          }
          "minExp" => {
            assert_eq(f.value, ta_int(-2147483648))
            found += 1
          }
          "maxPrec" => {
            assert_eq(
              f.value,
              @eval.Value::Int(BigInt::from_int64(4294967295L)),
            )
            found += 1
          }
          "base" => {
            assert_eq(f.value, ta_int(62))
            found += 1
          }
          "truncPos" => {
            assert_eq(f.value, ta_int(3))
            found += 1
          }
          "truncNeg" => {
            assert_eq(f.value, ta_int(-3))
            found += 1
          }
          "rteEven" => {
            assert_eq(f.value, ta_int(2))
            found += 1
          }
          "rteOdd" => {
            assert_eq(f.value, ta_int(4))
            found += 1
          }
          "sbTrue" => {
            assert_eq(f.value, Bool(true))
            found += 1
          }
          "sbFalse" => {
            assert_eq(f.value, Bool(false))
            found += 1
          }
          "jac" => {
            assert_eq(f.value, ta_int(-1))
            found += 1
          }
          "p10Pos" => {
            assert_eq(f.value, ta_int(1000))
            found += 1
          }
          "p10Neg" => {
            assert_eq(f.value, w11_dec("0.01"))
            found += 1
          }
          "ilog" => {
            assert_eq(f.value, ta_int(3))
            found += 1
          }
          "negOnly" => {
            match f.value {
              Constrained(inner, _) => assert_eq(inner, ta_int(-5))
              other => assert_eq(other, ta_int(-5))
            }
            found += 1
          }
          _ => ()
        }
      }
      assert_eq(found, 15)
    }
    _ => fail("expected struct")
  }
}

///|
test "wave 11 math Erfinv and Erfcinv boundaries and tails" {
  let b = ta_budget()
  let erfinv_cases : Array[(Double, Double)] = [
    (0.0, 0.0),
    (0.25, 0.2253120550121781),
    (0.5, 0.47693627620446977),
    (0.74999, 0.8134026728398619),
    (0.75, 0.81341984759761854),
    (0.75001, 0.81343702283526131),
    (-0.75, -0.81341984759761854),
    (0.999999, 3.4589107372754988),
    (-0.999999, -3.4589107372754988),
  ]
  for pair in erfinv_cases {
    let (x, expected) = pair
    w11_assert_float_close(
      @builtins.eval_math_call("Erfinv", [@eval.Value::float(x)], b),
      expected,
      tol=1.0e-12,
    )
  }
  let erfcinv_cases : Array[(Double, Double)] = [
    (1.0, 0.0),
    (0.5, 0.47693627620446977),
    (0.25, 0.81341984759761854),
    (0.24999, 0.81343702283526143),
    (0.07, 1.2812143237490625),
    (0.01, 1.8213863677184496),
    (1.0e-6, 3.4589107372795),
    (1.0e-15, 5.6758463474676466),
    (1.0e-100, 15.065574702592645),
    (1.5, -0.47693627620446977),
  ]
  for pair in erfcinv_cases {
    let (x, expected) = pair
    w11_assert_float_close(
      @builtins.eval_math_call("Erfcinv", [@eval.Value::float(x)], b),
      expected,
      tol=1.0e-12,
    )
  }
}
