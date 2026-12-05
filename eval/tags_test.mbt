///|
test "@tag deterministic injection supports string, int, number, bool, and shorthand forms" {
  let src =
    #|env: string @tag(env,short=prod|staging)
    #|port: int & >0 @tag(port,type=int)
    #|rate: number @tag(rate,type=number)
    #|debug: *false | bool @tag(debug,type=bool)
    #|nested: {
    #|  region: *"us-east" | string @tag(region)
    #|}
  let cfg = @eval.EvalConfig::default().with_tags(
    Map::from_array([
      ("prod", None),
      ("port", Some("8080")),
      ("rate", Some("0.125")),
      ("debug", None),
      ("region", Some("eu-west")),
    ]),
  )
  let raw_val = @eval.eval_source_with_config(src, cfg)
  assert_eq(raw_val.errors(), [])
  let val = @eval.resolve_default(
    raw_val,
    @eval.EvalBudget::new(@eval.EvalLimits::default()),
  )
  assert_eq(lookup_regular_field(val, "env"), Some(String("prod")))
  assert_eq(
    lookup_regular_field(val, "port"),
    Some(Int(BigInt::from_int(8080))),
  )
  assert_eq(
    lookup_regular_field(val, "rate"),
    Some(Float(@eval.Decimal::parse("0.125").unwrap())),
  )
  assert_eq(lookup_regular_field(val, "debug"), Some(Bool(true)))
  let nested = lookup_regular_field(val, "nested").unwrap()
  assert_eq(lookup_regular_field(nested, "region"), Some(String("eu-west")))

  // Invalid type value fails closed with InvalidArg
  let bad_int = @eval.eval_source_with_config(
    "port: int @tag(port,type=int)",
    @eval.EvalConfig::default().with_tags(
      Map::from_array([("port", Some("not_an_int"))]),
    ),
  )
  assert_true(bad_int.is_bottom())
  assert_eq(bad_int.errors()[0].kind, InvalidArg)

  // Missing required value for non-bool tag fails closed with InvalidArg
  let missing_val = @eval.eval_source_with_config(
    "env: string @tag(env)",
    @eval.EvalConfig::default().with_tags(Map::from_array([("env", None)])),
  )
  assert_true(missing_val.is_bottom())
  assert_eq(missing_val.errors()[0].kind, InvalidArg)

  // Conflicting shorthand injections produce ValueConflict
  let conflict = @eval.eval_source_with_config(
    "env: string @tag(env,short=prod|staging)",
    @eval.EvalConfig::default().with_tags(
      Map::from_array([("prod", None), ("staging", None)]),
    ),
  )
  assert_true(conflict.is_bottom())
  assert_eq(conflict.errors()[0].kind, ValueConflict)

  // Invalid @tag option fails closed when tags are supplied
  let bad_attr = @eval.eval_source_with_config(
    "x: int @tag(x,bogus=1)",
    @eval.EvalConfig::default().with_tags(
      Map::from_array([("x", Some("1"))]),
    ),
  )
  assert_true(bad_attr.is_bottom())
  assert_eq(bad_attr.errors()[0].kind, InvalidArg)
}
