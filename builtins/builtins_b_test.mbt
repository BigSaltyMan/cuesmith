///|
fn enc_test_budget(
  max_steps~ : Int32 = 200_000,
  max_depth~ : Int32 = 128,
  max_output_bytes~ : Int32 = 4_194_304,
) -> @eval.EvalBudget {
  let base = @eval.EvalLimits::default()
  @eval.EvalBudget::new({
    ..base,
    max_eval_steps: max_steps,
    max_depth,
    max_output_bytes,
  })
}

///|
fn enc_test_validator_dispatch(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match
    @builtins.validate_encoding_builtin(
      pkg,
      fn_name,
      args,
      candidate,
      budget,
      validator=enc_test_validator_dispatch,
    ) {
    Unknown =>
      @builtins.validate_net_time_regexp_builtin(
        pkg, fn_name, args, candidate, budget,
      )
    res => res
  }
}

///|
fn enc_test_struct_fields(pairs : Array[(String, @eval.Value)]) -> @eval.Value {
  let fields : Array[@eval.StructField] = []
  for pair in pairs {
    let (name, value) = pair
    fields.push({ name, kind: Regular, constraint: Normal, value, })
  }
  Struct(@eval.StructValue::normalized(fields, [], [], false))
}

///|
test "encoding/json Marshal, Unmarshal, Indent" {
  let b = enc_test_budget()
  let obj = enc_test_struct_fields([
    ("b", Int(2N)),
    ("a", String("hi")),
    ("ok", Bool(true)),
  ])
  let marshaled = @builtins.eval_encoding_call(
    "encoding/json",
    "Marshal",
    [obj],
    b,
    validator=enc_test_validator_dispatch,
  )
  assert_eq(marshaled, Some(String("{\"a\":\"hi\",\"b\":2,\"ok\":true}")))
  let unmarshaled = @builtins.eval_encoding_call(
    "encoding/json",
    "Unmarshal",
    [String("{\"a\":\"hi\",\"b\":-42,\"f\":1.5,\"arr\":[null,true]}")],
    b,
  )
  let expected = enc_test_struct_fields([
    ("a", String("hi")),
    ("arr", List({ elems: [Null, Bool(true)], tail: None, })),
    ("b", Int(-42N)),
    ("f", @eval.Value::float(1.5)),
  ])
  assert_eq(unmarshaled, Some(expected))
  // UTF-8 Bytes accepted by Unmarshal
  let from_bytes = @builtins.eval_encoding_call(
    "encoding/json",
    "Unmarshal",
    [Bytes(Bytes::from_array([b'[', b'1', b',', b'2', b']']))],
    b,
  )
  assert_eq(from_bytes, Some(List({ elems: [Int(1N), Int(2N)], tail: None, })))
  // Duplicate keys unify
  let dup_ok = @builtins.eval_encoding_call(
    "encoding/json",
    "Unmarshal",
    [String("{\"x\":1,\"x\":1}")],
    b,
  )
  assert_eq(dup_ok, Some(enc_test_struct_fields([("x", Int(1N))])))
  // Indent
  let indented = @builtins.eval_encoding_call(
    "encoding/json",
    "Indent",
    [String("{\"a\":1}"), String(">"), String("  ")],
    b,
  )
  assert_eq(indented, Some(String("{\n>  \"a\": 1\n>}")))
  // Strict JSON rejects comments/trailing comma
  match
    @builtins.eval_encoding_call(
      "encoding/json",
      "Unmarshal",
      [String("{\"a\":1,}")],
      b,
    ) {
    Some(Bottom(errs)) => assert_true(errs.length() > 0)
    _ => fail("expected Bottom for trailing comma")
  }
}

///|
test "encoding/json Validate 1-arg, 2-arg, nested validator, shared budget" {
  let b = enc_test_budget()
  let schema = enc_test_struct_fields([
    ("host", @builtins.eval_net_time_regexp_value("net", "IPv4", b).unwrap()),
    ("port", NumKind(@eval.NumBounds::of_kind(Int))),
  ])
  // 2-arg Validate succeeds with nested net.IPv4 validator
  let ok2 = @builtins.eval_encoding_call(
    "encoding/json",
    "Validate",
    [String("{\"host\":\"127.0.0.1\",\"port\":8080}"), schema],
    b,
    validator=enc_test_validator_dispatch,
  )
  assert_eq(ok2, Some(Bool(true)))
  // 2-arg Validate fails nested net.IPv4 validator
  match
    @builtins.eval_encoding_call(
      "encoding/json",
      "Validate",
      [String("{\"host\":\"999.0.0.1\",\"port\":8080}"), schema],
      b,
      validator=enc_test_validator_dispatch,
    ) {
    Some(Bottom(errs)) => assert_true(errs.length() > 0)
    _ => fail("expected Bottom for bad IPv4 in JSON")
  }
  // 1-arg Validate returns Constrained validator on string | bytes
  let v1 = @builtins.eval_encoding_call(
    "encoding/json",
    "Validate",
    [schema],
    b,
  ).unwrap()
  let unified_ok = @eval.unify(
    v1,
    String("{\"host\":\"10.0.0.1\",\"port\":80}"),
    b,
  )
  assert_true(
    @codec.check_concrete_with_budget(
      unified_ok,
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  let unified_bad = @eval.unify(v1, String("{\"host\":\"bad\",\"port\":80}"), b)
  assert_true(
    @codec.check_concrete_with_budget(
      unified_bad,
      b,
      validator=enc_test_validator_dispatch,
    )
    is Err(_),
  )
  // Pending on non-concrete StringKind
  assert_eq(
    @builtins.validate_encoding_builtin(
      "encoding/json",
      "Validate",
      [schema],
      StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
      b,
      validator=enc_test_validator_dispatch,
    ),
    Pending,
  )
  // Shared budget exhaustion propagates ResourceLimit immediately
  let tiny = enc_test_budget(max_steps=3)
  match
    @builtins.eval_encoding_call(
      "encoding/json",
      "Validate",
      [String("{\"host\":\"127.0.0.1\",\"port\":8080}"), schema],
      tiny,
      validator=enc_test_validator_dispatch,
    ) {
    Some(Bottom(errs)) =>
      assert_true(@eval.first_resource_limit_error(errs) is Some(_))
    _ => fail("expected ResourceLimit Bottom")
  }
}

///|
test "encoding/yaml Marshal, Unmarshal, Validate 1-arg & 2-arg, shared budget" {
  let b = enc_test_budget()
  let obj = enc_test_struct_fields([
    ("name", String("app")),
    ("port", Int(8080N)),
  ])
  let yaml_out = match
    @builtins.eval_encoding_call(
      "encoding/yaml",
      "Marshal",
      [obj],
      b,
      validator=enc_test_validator_dispatch,
    ) {
    Some(String(s)) => s
    _ => fail("expected YAML string")
  }
  assert_true(yaml_out.has_suffix("\n"))
  assert_true(yaml_out.contains("name: app"))
  assert_true(yaml_out.contains("port: 8080"))
  let scalar_yaml = @builtins.eval_encoding_call(
    "encoding/yaml",
    "Marshal",
    [Int(42N)],
    b,
    validator=enc_test_validator_dispatch,
  )
  assert_eq(scalar_yaml, Some(String("42\n")))
  let unmarshaled = @builtins.eval_encoding_call(
    "encoding/yaml",
    "Unmarshal",
    [String("name: app\nport: 8080\n")],
    b,
  )
  assert_eq(unmarshaled, Some(obj))
  let schema = enc_test_struct_fields([
    (
      "name",
      StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
    ),
    ("port", NumKind(@eval.NumBounds::of_kind(Int))),
  ])
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/yaml",
      "Validate",
      [String("name: app\nport: 8080\n"), schema],
      b,
      validator=enc_test_validator_dispatch,
    ),
    Some(Bool(true)),
  )
  match
    @builtins.eval_encoding_call(
      "encoding/yaml",
      "Validate",
      [String("name: app\nport: not-an-int\n"), schema],
      b,
      validator=enc_test_validator_dispatch,
    ) {
    Some(Bottom(errs)) => assert_true(errs.length() > 0)
    _ => fail("expected Bottom for bad YAML type")
  }
  // 1-arg validator on string | bytes
  let v1 = @builtins.eval_encoding_call(
    "encoding/yaml",
    "Validate",
    [schema],
    b,
  ).unwrap()
  let u_ok = @eval.unify(
    v1,
    Bytes(
      Bytes::from_array([
        b'n', b'a', b'm', b'e', b':', b' ', b'x', b'\n', b'p', b'o', b'r', b't',
        b':', b' ', b'1',
      ]),
    ),
    b,
  )
  assert_true(
    @codec.check_concrete_with_budget(
      u_ok,
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  // Shared budget exhaustion
  let tiny = enc_test_budget(max_steps=2)
  match
    @builtins.eval_encoding_call(
      "encoding/yaml",
      "Validate",
      [String("name: app\nport: 8080\n"), schema],
      tiny,
      validator=enc_test_validator_dispatch,
    ) {
    Some(Bottom(errs)) =>
      assert_true(@eval.first_resource_limit_error(errs) is Some(_))
    _ => fail("expected ResourceLimit Bottom")
  }
}

///|
test "encoding/base64 Encode and Decode" {
  let b = enc_test_budget()
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Null, String("hello")],
      b,
    ),
    Some(String("aGVsbG8=")),
  )
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Null, Bytes(Bytes::from_array([0x00, 0xFF, 0x10]))],
      b,
    ),
    Some(String("AP8Q")),
  )
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Decode",
      [Null, String("aGVsbG8=")],
      b,
    ),
    Some(Bytes(Bytes::from_array([b'h', b'e', b'l', b'l', b'o']))),
  )
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Decode",
      [Null, String("")],
      b,
    ),
    Some(Bytes(Bytes::from_array([]))),
  )
  // Non-null encoding rejected
  match
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [String("raw"), String("hi")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for non-null encoding")
  }
  // Bad length, bad char, non-zero trailing padding bits rejected
  for bad in ["abc", "aGVsbG!", "aGVsbG9=", "AB=="] {
    match
      @builtins.eval_encoding_call(
        "encoding/base64",
        "Decode",
        [Null, String(bad)],
        b,
      ) {
      Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
      _ => fail("expected InvalidArg for base64 '\{bad}'")
    }
  }
  // Output byte budget enforced before allocation
  let tiny_out = enc_test_budget(max_output_bytes=4)
  match
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Null, String("hello")],
      tiny_out,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for base64 output")
  }
}

///|
test "encoding/hex Encode and Decode" {
  let b = enc_test_budget()
  assert_eq(
    @builtins.eval_encoding_call("encoding/hex", "Encode", [String("Hi!")], b),
    Some(String("486921")),
  )
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/hex",
      "Encode",
      [Bytes(Bytes::from_array([0xde, 0xad, 0xbe, 0xef]))],
      b,
    ),
    Some(String("deadbeef")),
  )
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/hex",
      "Decode",
      [String("DeAdBeEf")],
      b,
    ),
    Some(Bytes(Bytes::from_array([0xde, 0xad, 0xbe, 0xef]))),
  )
  // Odd length and invalid hex char rejected
  for bad in ["abc", "zzzz"] {
    match
      @builtins.eval_encoding_call("encoding/hex", "Decode", [String(bad)], b) {
      Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
      _ => fail("expected InvalidArg for hex '\{bad}'")
    }
  }
  // Output limit enforced
  let tiny_out = enc_test_budget(max_output_bytes=3)
  match
    @builtins.eval_encoding_call(
      "encoding/hex",
      "Encode",
      [String("ab")],
      tiny_out,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for hex output")
  }
}

///|
test "regexp Match, Find (greedy vs lazy, empty vs no-match), Valid" {
  let b = enc_test_budget()
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Match",
      [String("^[a-z]+$"), String("hello")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Match",
      [String("^[a-z]+$"), String("Hello")],
      b,
    ),
    Some(Bool(false)),
  )
  // Invalid pattern -> RegexConflict
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Match",
      [String("[unclosed"), String("abc")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, RegexConflict)
    _ => fail("expected RegexConflict")
  }
  // Find: greedy vs lazy
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String("a.*b"), String("axbxb")],
      b,
    ),
    Some(String("axbxb")),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String("a.*?b"), String("axbxb")],
      b,
    ),
    Some(String("axb")),
  )
  // Empty match vs no match
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String("a*"), String("bbb")],
      b,
    ),
    Some(String("")),
  )
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String("z+"), String("abc")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for no match")
  }
  // Valid direct call -> Bool(true) or Bottom(RegexConflict)
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Valid",
      [String("^[0-9]+$")],
      b,
    ),
    Some(Bool(true)),
  )
  match
    @builtins.eval_net_time_regexp_call("regexp", "Valid", [String("(")], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, RegexConflict)
    _ => fail("expected RegexConflict for regexp.Valid")
  }
  // Valid as bare validator
  let v = @builtins.eval_net_time_regexp_value("regexp", "Valid", b).unwrap()
  let u_ok = @eval.unify(v, String("foo|bar"), b)
  assert_true(
    @codec.check_concrete_with_budget(
      u_ok,
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  let u_bad = @eval.unify(v, String("["), b)
  assert_true(
    @codec.check_concrete_with_budget(
      u_bad,
      b,
      validator=enc_test_validator_dispatch,
    )
    is Err(_),
  )
  assert_eq(
    @builtins.validate_net_time_regexp_builtin(
      "regexp",
      "Valid",
      [],
      StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
      b,
    ),
    Pending,
  )
}

///|
test "net IP, IPv4, IPv6, IPCIDR, FQDN direct calls and validators" {
  let b = enc_test_budget()
  // Direct calls: IP/IPv4/IPv6/FQDN return Bool(false) on invalid values!
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPv4",
      [String("192.168.0.1")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IPv4", [String("01.2.3.4")], b),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IPv4", [String("::1")], b),
    Some(Bool(false)),
  )
  // Bytes and octet list
  let b_ip : @eval.Value = Bytes(
    Bytes::from_array([b'1', b'2', b'7', b'.', b'0', b'.', b'0', b'.', b'1']),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IP", [b_ip], b),
    Some(Bool(true)),
  )
  let oct4 : @eval.Value = List({
    elems: [Int(10N), Int(0N), Int(0N), Int(1N)],
    tail: None,
  })
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IPv4", [oct4], b),
    Some(Bool(true)),
  )
  let bad_oct : @eval.Value = List({
    elems: [Int(256N), Int(0N), Int(0N), Int(1N)],
    tail: None,
  })
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IPv4", [bad_oct], b),
    Some(Bool(false)),
  )
  let oct16_elems : Array[@eval.Value] = []
  for _ in 0..<15 {
    oct16_elems.push(Int(0N))
  }
  oct16_elems.push(Int(1N))
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPv6",
      [List({ elems: oct16_elems, tail: None, })],
      b,
    ),
    Some(Bool(true)),
  )
  // IPv6 text forms
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IPv6", [String("::1")], b),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPv6",
      [String("::ffff:192.0.2.128")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPv6",
      [String("fe80::1%eth0")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IPv6", [String("1::2::3")], b),
    Some(Bool(false)),
  )
  // IPCIDR direct call returns Bottom(InvalidArg) on malformed CIDR!
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPCIDR",
      [String("10.0.0.0/8")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPCIDR",
      [String("2001:db8::/32")],
      b,
    ),
    Some(Bool(true)),
  )
  match
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPCIDR",
      [String("10.0.0.0/33")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for bad IPCIDR")
  }
  // FQDN direct call returns Bool(false) on invalid
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "FQDN",
      [String("example.com")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "FQDN",
      [String("a.b.example.com.")],
      b,
    ),
    Some(Bool(true)),
  )
  for bad in ["localhost", "", ".", "-a.com", "a-.com", "a..b.com", "1.2"] {
    assert_eq(
      @builtins.eval_net_time_regexp_call("net", "FQDN", [String(bad)], b),
      Some(Bool(false)),
    )
  }
  // Validators turn both false and _|_ into Fail(ValueConflict), Pending on open list
  let v_ipv4 = @builtins.eval_net_time_regexp_value("net", "IPv4", b).unwrap()
  assert_true(
    @codec.check_concrete_with_budget(
      @eval.unify(v_ipv4, String("127.0.0.1"), b),
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  assert_true(
    @codec.check_concrete_with_budget(
      @eval.unify(v_ipv4, String("bad"), b),
      b,
      validator=enc_test_validator_dispatch,
    )
    is Err(_),
  )
  let open_list : @eval.Value = List({
    elems: [Int(127N), Int(0N)],
    tail: Some(NumKind(@eval.NumBounds::of_kind(Int))),
  })
  assert_eq(
    @builtins.validate_net_time_regexp_builtin("net", "IPv4", [], open_list, b),
    Pending,
  )
}

///|
test "time Time, Duration, Format 1-arg vs 2-arg, and constants" {
  let b = enc_test_budget()
  // Constants
  assert_eq(
    @builtins.eval_net_time_regexp_value("time", "RFC3339", b),
    Some(String("2006-01-02T15:04:05Z07:00")),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_value("time", "RFC3339Nano", b),
    Some(String("2006-01-02T15:04:05.999999999Z07:00")),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_value("time", "DateOnly", b),
    Some(String("2006-01-02")),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_value("time", "Kitchen", b),
    Some(String("3:04PM")),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_value("time", "StampNano", b),
    Some(String("Jan _2 15:04:05.000000000")),
  )
  // time.Time leap years & bounds
  for
    good in [
      "2024-02-29T23:59:59Z", "2000-02-29T00:00:00+05:30", "2024-06-30t12:00:00.123456789z",
      "2024-01-01T00:00:00.1234567890Z",
    ] {
    assert_eq(
      @builtins.eval_net_time_regexp_call("time", "Time", [String(good)], b),
      Some(Bool(true)),
    )
  }
  for
    bad in [
      "2023-02-29T00:00:00Z", "1900-02-29T00:00:00Z", "2024-04-31T00:00:00Z", "2024-01-01T24:00:00Z",
      "2024-01-01T00:00:00", "2024-02-29T00:00:00.Z",
    ] {
    match
      @builtins.eval_net_time_regexp_call("time", "Time", [String(bad)], b) {
      Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
      _ => fail("expected InvalidArg for time '\{bad}'")
    }
  }
  // time.Duration units, signs, and Int64 overflow
  for
    good in [
      "0", "+0", "-0", "1h30m45s", "2.5ms", ".5s", "5.s", "10us", "10µs", "10μs",
      "-2562047h47m16s854ms775us808ns", "2562047h47m16s854ms775us807ns",
    ] {
    assert_eq(
      @builtins.eval_net_time_regexp_call("time", "Duration", [String(good)], b),
      Some(Bool(true)),
    )
  }
  for
    bad in [
      "", "1", "1d", "2562047h47m16s854ms775us808ns", "-2562047h47m16s854ms775us809ns",
      ".s",
    ] {
    match
      @builtins.eval_net_time_regexp_call("time", "Duration", [String(bad)], b) {
      Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
      _ => fail("expected InvalidArg for duration '\{bad}'")
    }
  }
  // time.Format: 2-arg full direct call Format(value, layout)
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String("2024-02-29"), String("2006-01-02")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [
        String("Mon Jan  2 15:04:05 MST 2006"),
        String("Mon Jan _2 15:04:05 MST 2006"),
      ],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String("3:04PM"), String("3:04PM")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [
        String("2024-02-29T12:34:56.789Z"),
        String("2006-01-02T15:04:05.999999999Z07:00"),
      ],
      b,
    ),
    Some(Bool(true)),
  )
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String("2023-02-29"), String("2006-01-02")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for 2023-02-29")
  }
  // time.Format: 1-arg partial validator Format(layout)
  let fmt_v = @builtins.eval_net_time_regexp_call(
    "time",
    "Format",
    [String("2006-01-02")],
    b,
  ).unwrap()
  assert_true(
    @codec.check_concrete_with_budget(
      @eval.unify(fmt_v, String("2024-12-31"), b),
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  assert_true(
    @codec.check_concrete_with_budget(
      @eval.unify(fmt_v, String("2024-13-01"), b),
      b,
      validator=enc_test_validator_dispatch,
    )
    is Err(_),
  )
  // time.Time & time.Duration validators
  let tv = @builtins.eval_net_time_regexp_value("time", "Time", b).unwrap()
  assert_true(
    @codec.check_concrete_with_budget(
      @eval.unify(tv, String("2024-01-01T00:00:00Z"), b),
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  let dv = @builtins.eval_net_time_regexp_value("time", "Duration", b).unwrap()
  assert_true(
    @codec.check_concrete_with_budget(
      @eval.unify(dv, String("5m"), b),
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  assert_eq(
    @builtins.validate_net_time_regexp_builtin(
      "time",
      "Duration",
      [],
      StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
      b,
    ),
    Pending,
  )
}

///|
test "time all constants and layout formats" {
  let b = enc_test_budget()
  let samples : Array[(String, String, String)] = [
    ("RFC3339", "2006-01-02T15:04:05Z07:00", "2024-03-15T10:20:30+02:00"),
    (
      "RFC3339Nano", "2006-01-02T15:04:05.999999999Z07:00", "2024-03-15T10:20:30Z",
    ),
    ("DateOnly", "2006-01-02", "2024-03-15"),
    ("TimeOnly", "15:04:05", "09:05:59"),
    ("DateTime", "2006-01-02 15:04:05", "2024-03-15 09:05:59"),
    ("RFC822", "02 Jan 06 15:04 MST", "15 Mar 24 09:05 UTC"),
    ("RFC822Z", "02 Jan 06 15:04 -0700", "15 Mar 24 09:05 -0500"),
    (
      "RFC850", "Monday, 02-Jan-06 15:04:05 MST", "Friday, 15-Mar-24 09:05:00 CEST",
    ),
    (
      "RFC1123", "Mon, 02 Jan 2006 15:04:05 MST", "Fri, 15 Mar 2024 09:05:00 GMT",
    ),
    (
      "RFC1123Z", "Mon, 02 Jan 2006 15:04:05 -0700", "Fri, 15 Mar 2024 09:05:00 +0900",
    ),
    ("ANSIC", "Mon Jan _2 15:04:05 2006", "Fri Mar  5 09:05:00 2024"),
    ("UnixDate", "Mon Jan _2 15:04:05 MST 2006", "Fri Mar 15 09:05:00 UTC 2024"),
    (
      "RubyDate", "Mon Jan 02 15:04:05 -0700 2006", "Fri Mar 15 09:05:00 -0700 2024",
    ),
    ("Kitchen", "3:04PM", "12:30AM"),
    ("Stamp", "Jan _2 15:04:05", "Mar  5 09:05:00"),
    ("StampMilli", "Jan _2 15:04:05.000", "Mar 15 09:05:00.123"),
    ("StampMicro", "Jan _2 15:04:05.000000", "Mar 15 09:05:00.123456"),
    ("StampNano", "Jan _2 15:04:05.000000000", "Mar 15 09:05:00.123456789"),
  ]
  for item in samples {
    let (name, expected_layout, sample) = item
    assert_eq(
      @builtins.eval_net_time_regexp_value("time", name, b),
      Some(String(expected_layout)),
    )
    assert_eq(
      @builtins.eval_net_time_regexp_call(
        "time",
        "Format",
        [String(sample), String(expected_layout)],
        b,
      ),
      Some(Bool(true)),
    )
  }
}

///|
test "edge cases: invalid UTF-8, wrong types, incomplete args, duplicate conflict" {
  let b = enc_test_budget()
  let bad_utf8 : @eval.Value = Bytes(Bytes::from_array([0xFF, 0xFE]))
  // Invalid UTF-8 rejected by json.Unmarshal and yaml.Unmarshal
  match
    @builtins.eval_encoding_call("encoding/json", "Unmarshal", [bad_utf8], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for bad UTF-8 in json.Unmarshal")
  }
  match
    @builtins.eval_encoding_call("encoding/yaml", "Unmarshal", [bad_utf8], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for bad UTF-8 in yaml.Unmarshal")
  }
  // Duplicate conflicting JSON keys fail Validate
  match
    @builtins.eval_encoding_call(
      "encoding/json",
      "Validate",
      [String("{\"a\":1,\"a\":2}"), Top],
      b,
    ) {
    Some(Bottom(errs)) => assert_true(errs.length() > 0)
    _ => fail("expected Bottom for conflicting duplicate JSON keys")
  }
  // Base64 non-concrete encoding -> Incomplete
  match
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Top, String("a")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, Incomplete)
    _ => fail("expected Incomplete for non-concrete base64 encoding")
  }
  // Base64 Decode non-null encoding -> InvalidArg
  match
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Decode",
      [Int(1N), String("YQ==")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for non-null base64.Decode encoding")
  }
  // net wrong type -> InvalidArg; incomplete -> Incomplete; IPCIDR validator -> ValueConflict
  match @builtins.eval_net_time_regexp_call("net", "IPv4", [Int(42N)], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for net.IPv4(42)")
  }
  match
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPv4",
      [StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty())],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, Incomplete)
    _ => fail("expected Incomplete for net.IPv4(string)")
  }
  match
    @builtins.validate_net_time_regexp_builtin(
      "net",
      "IPCIDR",
      [],
      String("bad/cidr"),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for net.IPCIDR validator")
  }
  // IPCIDR with UTF-8 bytes
  let cidr_bytes : @eval.Value = Bytes(
    Bytes::from_array([
      b'1', b'0', b'.', b'0', b'.', b'0', b'.', b'0', b'/', b'8',
    ]),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "IPCIDR", [cidr_bytes], b),
    Some(Bool(true)),
  )
  // Unknown package / member returns None / Unknown
  assert_eq(@builtins.eval_encoding_call("other", "Foo", [], b), None)
  assert_eq(@builtins.eval_net_time_regexp_call("other", "Foo", [], b), None)
  assert_eq(@builtins.eval_net_time_regexp_value("other", "Foo", b), None)
  assert_eq(
    @builtins.validate_encoding_builtin("other", "Foo", [], Null, b),
    Unknown,
  )
  assert_eq(
    @builtins.validate_net_time_regexp_builtin("other", "Foo", [], Null, b),
    Unknown,
  )
}

///|
test "batch4 regressions: time.Duration exact fractional nanoseconds" {
  let b = enc_test_budget()
  // Positive overflow caused by exact 1ns contribution from tiny fractional hour
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [String("9223372036854775807ns0.0000000000002777778h")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected overflow InvalidArg for positive duration")
  }
  // Repeating 7s past 64 fractional digits followed by 8 still contributes 1ns
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [
        String(
          "9223372036854775807ns0.0000000000002777777777777777777777777777777777777777777777777777777777777777777778h",
        ),
      ],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected overflow InvalidArg for >64-digit repeating fraction")
  }
  // Exact Int64::MIN boundary accepted
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [String("-9223372036854775808ns")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [String("-9223372036854775807ns0.0000000000002777778h")],
      b,
    ),
    Some(Bool(true)),
  )
  // 1ns below Int64::MIN rejected
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [String("-9223372036854775808ns0.0000000000002777778h")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected overflow InvalidArg for negative duration")
  }
  // Slightly below 1ns contributes 0ns and stays at Int64::MAX
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [String("9223372036854775807ns0.0000000000002777777h")],
      b,
    ),
    Some(Bool(true)),
  )
}

///|
test "batch4 regressions: time.Format day-of-year and comma fractional seconds" {
  let b = enc_test_budget()
  let valid_pairs : Array[(String, String)] = [
    ("2024-060", "2006-002"),
    ("2024-366", "2006-002"),
    ("2024- 60", "2006-__2"),
    ("2024-  5", "2006-__2"),
    ("2024-02-29 060", "2006-01-02 002"),
    ("12:00:00,123", "15:04:05,000"),
    ("12:00:00,12", "15:04:05,999"),
    ("12:00:00", "15:04:05,999"),
  ]
  for pair in valid_pairs {
    let (value, layout) = pair
    // 2-arg direct call
    assert_eq(
      @builtins.eval_net_time_regexp_call(
        "time",
        "Format",
        [String(value), String(layout)],
        b,
      ),
      Some(Bool(true)),
    )
    // 1-arg validator
    let fmt_v = @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(layout)],
      b,
    ).unwrap()
    assert_true(
      @codec.check_concrete_with_budget(
        @eval.unify(fmt_v, String(value), b),
        b,
        validator=enc_test_validator_dispatch,
      )
      is Ok(_),
    )
  }
  let invalid_pairs : Array[(String, String)] = [
    ("2023-366", "2006-002"),
    ("2024-000", "2006-002"),
    ("2024-367", "2006-002"),
    ("2024-02-29 061", "2006-01-02 002"),
    ("12:00:00.12", "15:04:05,000"),
    ("12:00:00,12", "15:04:05,000"),
    ("12:00:00,", "15:04:05,999"),
  ]
  for pair in invalid_pairs {
    let (value, layout) = pair
    // 2-arg direct call
    match
      @builtins.eval_net_time_regexp_call(
        "time",
        "Format",
        [String(value), String(layout)],
        b,
      ) {
      Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
      _ => fail("expected InvalidArg for Format(\{value}, \{layout})")
    }
    // 1-arg validator
    let fmt_v = @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(layout)],
      b,
    ).unwrap()
    assert_true(
      @codec.check_concrete_with_budget(
        @eval.unify(fmt_v, String(value), b),
        b,
        validator=enc_test_validator_dispatch,
      )
      is Err(_),
    )
  }
}

///|
test "batch4 regressions: time.Time >9 frac digits, net IPv6 zones & FQDN" {
  let b = enc_test_budget()
  // time.Time >9 fractional digits accepted, 0 digits after '.' rejected
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "time",
      "Time",
      [String("2024-02-29T00:00:00.1234567890Z")],
      b,
    ),
    Some(Bool(true)),
  )
  let tv = @builtins.eval_net_time_regexp_value("time", "Time", b).unwrap()
  assert_true(
    @codec.check_concrete_with_budget(
      @eval.unify(tv, String("2024-02-29T00:00:00.1234567890Z"), b),
      b,
      validator=enc_test_validator_dispatch,
    )
    is Ok(_),
  )
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Time",
      [String("2024-02-29T00:00:00.Z")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for empty fractional seconds")
  }
  // net.IPv6 & net.IP zone IDs
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPv6",
      [String("fe80::1%eth0")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "net",
      "IP",
      [String("fe80::1%eth0")],
      b,
    ),
    Some(Bool(true)),
  )
  for bad_v6 in ["fe80::1%", "fe80::1%a%b", "fe80::1%eth 0", "127.0.0.1%eth0"] {
    assert_eq(
      @builtins.eval_net_time_regexp_call("net", "IPv6", [String(bad_v6)], b),
      Some(Bool(false)),
    )
  }
  // net.IPCIDR strictly rejects zone IDs
  match
    @builtins.eval_net_time_regexp_call(
      "net",
      "IPCIDR",
      [String("fe80::1%eth0/64")],
      b,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected InvalidArg for IPCIDR with zone ID")
  }
  // net.FQDN single-label absolute domain
  assert_eq(
    @builtins.eval_net_time_regexp_call("net", "FQDN", [String("com.")], b),
    Some(Bool(true)),
  )
  for bad_fqdn in ["localhost", ".", "..", "123."] {
    assert_eq(
      @builtins.eval_net_time_regexp_call("net", "FQDN", [String(bad_fqdn)], b),
      Some(Bool(false)),
    )
  }
}

///|
test "batch4 regressions: regexp.Find output limit, Bytes source limit, Int64 output check" {
  // regexp.Find UTF-8 byte output limit check ("é" is 2 UTF-8 bytes)
  let b_out1 = enc_test_budget(max_output_bytes=1)
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String(".+"), String("é")],
      b_out1,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ =>
      fail("expected ResourceLimit for regexp.Find exceeding max_output_bytes")
  }
  let b_out2 = enc_test_budget(max_output_bytes=2)
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String(".+"), String("é")],
      b_out2,
    ),
    Some(String("é")),
  )
  // Bytes max_source_bytes pre-check before UTF-8 decode
  let src1_limits = { ..@eval.EvalLimits::default(), max_source_bytes: 1, }
  let b_src1 = @eval.EvalBudget::new(src1_limits)
  let arr_bytes : @eval.Value = Bytes(Bytes::from_array([b'[', b']']))
  let bad_utf8_2b : @eval.Value = Bytes(Bytes::from_array([0xFF, 0xFE]))
  match
    @builtins.eval_encoding_call(
      "encoding/json",
      "Unmarshal",
      [arr_bytes],
      b_src1,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for json.Unmarshal(b\"[]\")")
  }
  // Invalid UTF-8 bytes over max_source_bytes must fail ResourceLimit, not InvalidArg
  match
    @builtins.eval_encoding_call(
      "encoding/json",
      "Unmarshal",
      [bad_utf8_2b],
      b_src1,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit before UTF-8 decode in json.Unmarshal")
  }
  match
    @builtins.eval_encoding_call(
      "encoding/yaml",
      "Validate",
      [arr_bytes, Top],
      b_src1,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for 2-arg yaml.Validate(b\"[]\", _)")
  }
  match
    @builtins.validate_encoding_builtin(
      "encoding/yaml",
      "Validate",
      [Top],
      arr_bytes,
      b_src1,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for 1-arg yaml.Validate validator")
  }
  match
    @builtins.validate_encoding_builtin(
      "encoding/yaml",
      "Validate",
      [Top],
      bad_utf8_2b,
      b_src1,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ =>
      fail("expected ResourceLimit before UTF-8 decode in Validate validator")
  }
  // Exact boundary checks for base64 & hex encode/decode (including 0-byte limit)
  let b0 = enc_test_budget(max_output_bytes=0)
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Null, String("")],
      b0,
    ),
    Some(String("")),
  )
  match
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Null, String("a")],
      b0,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for base64.Encode 4 > 0")
  }
  assert_eq(
    @builtins.eval_encoding_call("encoding/hex", "Encode", [String("")], b0),
    Some(String("")),
  )
  match
    @builtins.eval_encoding_call("encoding/hex", "Encode", [String("a")], b0) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for hex.Encode 2 > 0")
  }
  let b3 = enc_test_budget(max_output_bytes=3)
  let b4 = enc_test_budget(max_output_bytes=4)
  match
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Null, String("ab")],
      b3,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for base64.Encode 4 > 3")
  }
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Encode",
      [Null, String("ab")],
      b4,
    ),
    Some(String("YWI=")),
  )
  match
    @builtins.eval_encoding_call("encoding/hex", "Encode", [String("ab")], b3) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for hex.Encode 4 > 3")
  }
  assert_eq(
    @builtins.eval_encoding_call("encoding/hex", "Encode", [String("ab")], b4),
    Some(String("6162")),
  )
  let b1 = enc_test_budget(max_output_bytes=1)
  let b2 = enc_test_budget(max_output_bytes=2)
  match
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Decode",
      [Null, String("YWI=")],
      b1,
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for base64.Decode 2 > 1")
  }
  assert_eq(
    @builtins.eval_encoding_call(
      "encoding/base64",
      "Decode",
      [Null, String("YWI=")],
      b2,
    ),
    Some(Bytes(Bytes::from_array([b'a', b'b']))),
  )
  match
    @builtins.eval_encoding_call("encoding/hex", "Decode", [String("6162")], b1) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for hex.Decode 2 > 1")
  }
  assert_eq(
    @builtins.eval_encoding_call("encoding/hex", "Decode", [String("6162")], b2),
    Some(Bytes(Bytes::from_array([b'a', b'b']))),
  )
}

///|
test "batch4 regressions: regexp Match/Find/Valid enforce max_eval_steps during compile and match" {
  // Compile exhaustion: simple pattern fits inside 10 steps, complex pattern exhausts during compilation
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Valid",
      [String("a")],
      enc_test_budget(max_steps=10),
    ),
    Some(Bool(true)),
  )
  let complex_pat = "(a|b|c|d|e)+f+g+h+i+j+k+"
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Valid",
      [String(complex_pat)],
      enc_test_budget(max_steps=10),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit during regexp.Valid compile")
  }
  match
    @builtins.validate_net_time_regexp_builtin(
      "regexp",
      "Valid",
      [],
      String(complex_pat),
      enc_test_budget(max_steps=10),
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit during regexp.Valid validator compile")
  }
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Match",
      [String(complex_pat), String("a")],
      enc_test_budget(max_steps=10),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit during regexp.Match compile")
  }
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String(complex_pat), String("a")],
      enc_test_budget(max_steps=10),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit during regexp.Find compile")
  }
  // Match exhaustion: compiling "a+b" fits inside 25 steps, matching long input exhausts budget
  assert_eq(
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Valid",
      [String("a+b")],
      enc_test_budget(max_steps=25),
    ),
    Some(Bool(true)),
  )
  let long_input = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaab"
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Match",
      [String("a+b"), String(long_input)],
      enc_test_budget(max_steps=25),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit during regexp.Match execution")
  }
  match
    @builtins.eval_net_time_regexp_call(
      "regexp",
      "Find",
      [String("a+b"), String(long_input)],
      enc_test_budget(max_steps=25),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit during regexp.Find execution")
  }
}

///|
test "round3 regressions: time.Format day-of-year derivation, 999 digit run, and streaming time.Duration" {
  let b = enc_test_budget()
  // 3a. Day-of-year derivation consistency with explicit day / month / leap-year
  let valid_pairs : Array[(String, String)] = [
    ("2024-060 29", "2006-002 02"),
    ("2024-060 02-29", "2006-002 01-02"),
    ("2023-060 03-01", "2006-002 01-02"),
    ("060 02-29", "002 01-02"),
    ("12:00:00,1234", "15:04:05,999"),
    ("12:00:00.1234567890", "15:04:05.999"),
  ]
  for pair in valid_pairs {
    let (value, layout) = pair
    assert_eq(
      @builtins.eval_net_time_regexp_call(
        "time",
        "Format",
        [String(value), String(layout)],
        b,
      ),
      Some(Bool(true)),
    )
    let fmt_v = @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(layout)],
      b,
    ).unwrap()
    assert_true(
      @codec.check_concrete_with_budget(
        @eval.unify(fmt_v, String(value), b),
        b,
        validator=enc_test_validator_dispatch,
      )
      is Ok(_),
    )
  }
  let invalid_pairs : Array[(String, String)] = [
    ("2024-060 01", "2006-002 02"),
    ("2023-060 02-29", "2006-002 01-02"),
    ("2023-060 29", "2006-002 02"),
    ("12:00:00,1234", "15:04:05,000"),
  ]
  for pair in invalid_pairs {
    let (value, layout) = pair
    match
      @builtins.eval_net_time_regexp_call(
        "time",
        "Format",
        [String(value), String(layout)],
        b,
      ) {
      Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
      _ => fail("expected InvalidArg for Format(\{value}, \{layout})")
    }
    let fmt_v = @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(layout)],
      b,
    ).unwrap()
    assert_true(
      @codec.check_concrete_with_budget(
        @eval.unify(fmt_v, String(value), b),
        b,
        validator=enc_test_validator_dispatch,
      )
      is Err(_),
    )
  }
  // 3b. Fractional 999 digit run enforces step budget
  let long_frac_buf = StringBuilder()
  long_frac_buf.write_string("12:00:00.")
  for _ in 0..<200 {
    long_frac_buf.write_char('1')
  }
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(long_frac_buf.to_string()), String("15:04:05.999")],
      enc_test_budget(max_steps=20),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long 999 fractional digit run")
  }
  // 4a. Streaming time.Duration rejects "1" + "h"*10000 in O(1) steps without ResourceLimit
  let bad_unit_buf = StringBuilder()
  bad_unit_buf.write_char('1')
  for _ in 0..<10000 {
    bad_unit_buf.write_char('h')
  }
  let bad_unit_dur = bad_unit_buf.to_string()
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [String(bad_unit_dur)],
      enc_test_budget(max_steps=10),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
    _ => fail("expected immediate O(1) InvalidArg for 1hhhh...")
  }
  match
    @builtins.validate_net_time_regexp_builtin(
      "time",
      "Duration",
      [],
      String(bad_unit_dur),
      enc_test_budget(max_steps=10),
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected immediate O(1) ValueConflict for 1hhhh... validator")
  }
  // 4b. Low max_eval_steps on long digit duration returns ResourceLimit
  let long_dur_buf = StringBuilder()
  long_dur_buf.write_string("0.")
  for _ in 0..<1000 {
    long_dur_buf.write_char('0')
  }
  long_dur_buf.write_string("1s")
  let long_dur = long_dur_buf.to_string()
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Duration",
      [String(long_dur)],
      enc_test_budget(max_steps=20),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long digit duration")
  }
  match
    @builtins.validate_net_time_regexp_builtin(
      "time",
      "Duration",
      [],
      String(long_dur),
      enc_test_budget(max_steps=20),
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long digit duration validator")
  }
}

///|
test "round4 regressions: time.Format cross-separator fractions and budgeted char scans" {
  let b = enc_test_budget()
  // Go time.Parse accepts both '.' and ',' for fractional seconds regardless of layout separator
  let valid_pairs : Array[(String, String)] = [
    ("12:00:00.1234", "15:04:05,999"),
    ("12:00:00,1234", "15:04:05.999"),
    ("12:00:00.123", "15:04:05,000"),
    ("12:00:00,123", "15:04:05.000"),
    ("12:00:00,txt", "15:04:05.999,txt"),
    ("12:00:00.txt", "15:04:05,999.txt"),
    ("12:00:00,123", "15:04:05"),
    ("12:00:00,txt", "15:04:05,txt"),
  ]
  for pair in valid_pairs {
    let (value, layout) = pair
    assert_eq(
      @builtins.eval_net_time_regexp_call(
        "time",
        "Format",
        [String(value), String(layout)],
        b,
      ),
      Some(Bool(true)),
    )
    let fmt_v = @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(layout)],
      b,
    ).unwrap()
    assert_true(
      @codec.check_concrete_with_budget(
        @eval.unify(fmt_v, String(value), b),
        b,
        validator=enc_test_validator_dispatch,
      )
      is Ok(_),
    )
  }
  let invalid_pairs : Array[(String, String)] = [
    ("12:00:00.12", "15:04:05,000"),
    ("12:00:00,12", "15:04:05.000"),
    ("12:00:00.", "15:04:05,999"),
    ("12:00:00,", "15:04:05.999"),
  ]
  for pair in invalid_pairs {
    let (value, layout) = pair
    match
      @builtins.eval_net_time_regexp_call(
        "time",
        "Format",
        [String(value), String(layout)],
        b,
      ) {
      Some(Bottom(errs)) => assert_eq(errs[0].kind, InvalidArg)
      _ => fail("expected InvalidArg for Format(\{value}, \{layout})")
    }
    let fmt_v = @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(layout)],
      b,
    ).unwrap()
    assert_true(
      @codec.check_concrete_with_budget(
        @eval.unify(fmt_v, String(value), b),
        b,
        validator=enc_test_validator_dispatch,
      )
      is Err(_),
    )
  }
  // Low max_eval_steps on long time.Format value/layout and time.Time stops via ResourceLimit before full scan
  let long_str = String::make(5000, 'a')
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String(long_str), String("15:04:05")],
      enc_test_budget(max_steps=20),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long time.Format value")
  }
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Format",
      [String("12:00:00"), String(long_str)],
      enc_test_budget(max_steps=20),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long time.Format layout")
  }
  match
    @builtins.validate_net_time_regexp_builtin(
      "time",
      "Format",
      [String("15:04:05")],
      String(long_str),
      enc_test_budget(max_steps=20),
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long time.Format validator value")
  }
  match
    @builtins.validate_net_time_regexp_builtin(
      "time",
      "Format",
      [String(long_str)],
      String("12:00:00"),
      enc_test_budget(max_steps=20),
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long time.Format validator layout")
  }
  match
    @builtins.eval_net_time_regexp_call(
      "time",
      "Time",
      [String(long_str)],
      enc_test_budget(max_steps=20),
    ) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long time.Time input")
  }
  match
    @builtins.validate_net_time_regexp_builtin(
      "time",
      "Time",
      [],
      String(long_str),
      enc_test_budget(max_steps=20),
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit on long time.Time validator input")
  }
}
