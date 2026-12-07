///|
fn dec_eval(src : String) -> @eval.Value {
  @eval.eval_source(src)
}

///|
fn dec_field(v : @eval.Value, name : String) -> @eval.Value? {
  match v {
    Struct(s) =>
      for f in s.fields {
        if f.name == name && f.kind == Regular && f.constraint == Normal {
          return Some(f.value)
        }
      }
    _ => ()
  }
  None
}

///|
test "decimal: lossless high-precision conflicts and arithmetic" {
  // High-precision conflict that IEEE-754 Double silently lost (rounded both to 1.0)
  let conflict_small = dec_eval("a: 1.00000000000000001 & 1.00000000000000002")
  assert_true(conflict_small.is_bottom())
  assert_eq(conflict_small.errors()[0].kind, ValueConflict)

  // Float conflict beyond 2^53 (IEEE-754 Double rounded 9007199254740993.0 to 9007199254740992.0)
  let conflict_gt53 = dec_eval("b: 9007199254740993.0 & 9007199254740992.0")
  assert_true(conflict_gt53.is_bottom())
  assert_eq(conflict_gt53.errors()[0].kind, ValueConflict)

  // Identical high-precision values unify cleanly without precision loss
  let exact_src =
    #|ok_hi: 1.00000000000000001 & 1.00000000000000001
    #|add_exact: 0.1 + 0.2
    #|sum_eq: (0.1 + 0.2) == 0.3
    #|sub_exact: 0.3 - 0.1
    #|mul_exact: 0.1 * 0.2
    #|div_1_3: 1 / 3
    #|div_2_3: 2 / 3
    #|int_gt_dec: 9007199254740993 > 9007199254740992.0
    #|int_eq_dec: 9007199254740993 == 9007199254740993.0
    #|prec_gt: 1.00000000000000002 > 1.00000000000000001
    #|
  let v = dec_eval(exact_src)
  assert_false(v.is_bottom())
  assert_eq(
    dec_field(v, "ok_hi"),
    Some(
      @eval.Value::decimal(@eval.Decimal::parse("1.00000000000000001").unwrap()),
    ),
  )
  assert_eq(
    dec_field(v, "add_exact"),
    Some(@eval.Value::decimal(@eval.Decimal::parse("0.3").unwrap())),
  )
  assert_eq(dec_field(v, "sum_eq"), Some(Bool(true)))
  assert_eq(
    dec_field(v, "sub_exact"),
    Some(@eval.Value::decimal(@eval.Decimal::parse("0.2").unwrap())),
  )
  assert_eq(
    dec_field(v, "mul_exact"),
    Some(@eval.Value::decimal(@eval.Decimal::parse("0.02").unwrap())),
  )
  // 34 significant digits half-away-from-zero (aligned with Go CUE)
  assert_eq(
    dec_field(v, "div_1_3"),
    Some(
      @eval.Value::decimal(
        @eval.Decimal::parse("0.3333333333333333333333333333333333").unwrap(),
      ),
    ),
  )
  assert_eq(
    dec_field(v, "div_2_3"),
    Some(
      @eval.Value::decimal(
        @eval.Decimal::parse("0.6666666666666666666666666666666667").unwrap(),
      ),
    ),
  )
  assert_eq(dec_field(v, "int_gt_dec"), Some(Bool(true)))
  assert_eq(dec_field(v, "int_eq_dec"), Some(Bool(true)))
  assert_eq(dec_field(v, "prec_gt"), Some(Bool(true)))
}

///|
test "decimal: extreme exponents, rounding, and float32/float64 bounds" {
  // Extreme exponent comparison executes in O(1) without pow10 allocation DoS
  let big_pos = @eval.Decimal::parse("1e99999").unwrap()
  let tiny_pos = @eval.Decimal::parse("1e-99999").unwrap()
  let big_neg = @eval.Decimal::parse("-1e99999").unwrap()
  assert_eq(big_pos.compare(tiny_pos), 1)
  assert_eq(tiny_pos.compare(big_pos), -1)
  assert_eq(big_neg.compare(big_pos), -1)
  assert_eq(big_pos.compare(big_pos), 0)

  // Exponent out of [-100_000, 100_000] fails cleanly
  assert_true(@eval.Decimal::parse("1e100001") is Err(_))
  assert_true(@eval.Decimal::parse("1e-100001") is Err(_))
  let lit_ovf = dec_eval("x: 1e100001")
  assert_true(lit_ovf.is_bottom())
  assert_eq(lit_ovf.errors()[0].kind, SyntaxError)
  let op_ovf = dec_eval("x: 1e100000 * 10")
  assert_true(op_ovf.is_bottom())
  assert_eq(op_ovf.errors()[0].kind, InvalidOp)

  // Rounding methods on Decimal (floor, ceil, round half-away-from-zero, trunc)
  for
    tc in [
      ("1.5", 1, 2, 2, 1),
      ("-1.5", -2, -1, -2, -1),
      ("1.49999999999999999", 1, 2, 1, 1),
      ("-1.49999999999999999", -2, -1, -1, -1),
      ("0.00000000000000001", 0, 1, 0, 0),
      ("-0.00000000000000001", -1, 0, 0, 0),
      ("-2.0", -2, -2, -2, -2),
    ] {
    let (s, e_fl, e_ce, e_rd, e_tr) = tc
    let d = @eval.Decimal::parse(s).unwrap()
    assert_eq(d.floor(), Ok(BigInt::from_int(e_fl)))
    assert_eq(d.ceil(), Ok(BigInt::from_int(e_ce)))
    assert_eq(d.round(), Ok(BigInt::from_int(e_rd)))
    assert_eq(d.trunc(), Ok(BigInt::from_int(e_tr)))
  }

  // Integer range pruning with high-precision fractional decimals
  let int_ok = dec_eval(
    "x: int & >1.00000000000000001 & <=2.00000000000000001 & 2",
  )
  assert_false(int_ok.is_bottom())
  let int_bad = dec_eval("x: int & >1.00000000000000001 & <1.99999999999999999")
  assert_true(int_bad.is_bottom())
  assert_eq(int_bad.errors()[0].kind, BoundsConflict)

  // Predeclared float32 / float64 bounds accept representable extremes and reject beyond max
  assert_false(dec_eval("x: float32 & 3.4e38").is_bottom())
  assert_true(dec_eval("x: float32 & 3.5e38").is_bottom())
  assert_false(dec_eval("x: float64 & 1.7976931348623157e308").is_bottom())
  assert_true(dec_eval("x: float64 & 1e309").is_bottom())

  // Bounded Decimal::parse & Decimal::div reject > DECIMAL_MAX_SCALE_OP (4096) digit operands without OOM
  let huge_digits_sb = StringBuilder()
  for _ in 0..<4100 {
    huge_digits_sb.write_char('9')
  }
  let huge_digits = huge_digits_sb.to_string()
  assert_true(@eval.Decimal::parse(huge_digits + ".0") is Err(_))
  let huge_dec = @eval.Decimal::from_bigint(
    @string.parse_bigint(huge_digits, radix=10),
  ).unwrap()
  let one_dec = @eval.Decimal::parse("1.0").unwrap()
  assert_true(one_dec.div(huge_dec) is Err(_))
  assert_true(huge_dec.div(one_dec) is Err(_))
  // Moderate high-precision literal succeeds losslessly
  let ok_sig = "3." + "1415926535".repeat(10)
  match @eval.Decimal::parse(ok_sig) {
    Ok(d) => assert_eq(d.format_cue(), ok_sig)
    Err(msg) => fail("unexpected error: \{msg}")
  }
}

///|
test "decimal: 34-digit half-away-from-zero division and formatting parity" {
  let src =
    #|d_third: 1 / 3
    #|d_pos_tie: 2000000000000000000000000000000001 / 2
    #|d_neg_tie: -2000000000000000000000000000000001 / 2
    #|d_pos_odd: 2000000000000000000000000000000003 / 2
    #|d_neg_odd: -2000000000000000000000000000000003 / 2
    #|
  let v = dec_eval(src)
  assert_false(v.is_bottom())

  let d_third = match dec_field(v, "d_third") {
    Some(Float(d)) => d
    _ => fail("expected Float for d_third")
  }
  assert_eq(d_third.format_cue(), "0.3333333333333333333333333333333333")
  assert_eq(d_third.format_json(), "0.3333333333333333333333333333333333")

  let d_pos_tie = match dec_field(v, "d_pos_tie") {
    Some(Float(d)) => d
    _ => fail("expected Float for d_pos_tie")
  }
  assert_eq(
    d_pos_tie,
    @eval.Decimal::parse("1000000000000000000000000000000001").unwrap(),
  )
  assert_eq(d_pos_tie.format_cue(), "1000000000000000000000000000000001.0")
  assert_eq(d_pos_tie.format_json(), "1000000000000000000000000000000001.0")

  let d_neg_tie = match dec_field(v, "d_neg_tie") {
    Some(Float(d)) => d
    _ => fail("expected Float for d_neg_tie")
  }
  assert_eq(
    d_neg_tie,
    @eval.Decimal::parse("-1000000000000000000000000000000001").unwrap(),
  )
  assert_eq(d_neg_tie.format_cue(), "-1000000000000000000000000000000001.0")
  assert_eq(d_neg_tie.format_json(), "-1000000000000000000000000000000001.0")

  assert_eq(
    dec_field(v, "d_pos_odd"),
    Some(
      @eval.Value::decimal(
        @eval.Decimal::parse("1000000000000000000000000000000002").unwrap(),
      ),
    ),
  )
  assert_eq(
    dec_field(v, "d_neg_odd"),
    Some(
      @eval.Value::decimal(
        @eval.Decimal::parse("-1000000000000000000000000000000002").unwrap(),
      ),
    ),
  )

  let big_frac = @eval.Decimal::parse("123456789012345678901234567890123.5").unwrap()
  assert_eq(big_frac.format_cue(), "123456789012345678901234567890123.5")
}
