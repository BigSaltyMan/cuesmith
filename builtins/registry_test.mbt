///|
fn reg_eval(
  src : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let cfg = @builtins.default_eval_config(limits?)
  let raw = @eval.eval_source_with_config(src, cfg)
  let budget = @eval.EvalBudget::new(cfg.limits)
  let checked = @eval.validate_determined_constraints(
    raw,
    budget,
    validator?=cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(checked)
  if errs.is_empty() {
    Ok(checked)
  } else {
    Err(errs)
  }
}

///|
test "registry dispatches all 10 stdlib packages simultaneously" {
  let src =
    #|import (
    #|  "strings"
    #|  "list"
    #|  "math"
    #|  "struct"
    #|  "regexp"
    #|  "encoding/json"
    #|  "encoding/yaml"
    #|  "encoding/base64"
    #|  "encoding/hex"
    #|  "net"
    #|  "time"
    #|)
    #|
    #|name: strings.ToUpper("cuesmith") & strings.MinRunes(5)
    #|items: list.Sort([3, 1, 2], list.Ascending) & list.MinItems(3) & list.UniqueItems
    #|radius: math.Ceil(math.Pi) & math.MultipleOf(2)
    #|cfg: struct.MinFields(2) & {
    #|  host: "10.0.0.1" & net.IPv4
    #|  cidr: "10.0.0.0/24" & net.IPCIDR
    #|}
    #|rx_ok: regexp.Match("^moon[0-9]+$", "moon42")
    #|rx_valid: "^[a-z]+$" & regexp.Valid
    #|b64: base64.Encode(null, "hi")
    #|hx: hex.Encode("hi")
    #|ts: "2026-11-27T12:34:56Z" & time.Time
    #|dur: "1h30m" & time.Duration
    #|j: json.Marshal({a: 1, b: "ok"})
    #|y: yaml.Marshal({a: 1, b: "ok"})
  match @codec.export_json_with_config([src], @builtins.default_eval_config()) {
    Ok(out) => {
      assert_true(out.contains("\"name\":\"CUESMITH\""))
      assert_true(out.contains("\"items\":[1,2,3]"))
      assert_true(out.contains("\"radius\":4"))
      assert_true(out.contains("\"host\":\"10.0.0.1\""))
      assert_true(out.contains("\"rx_ok\":true"))
      assert_true(out.contains("\"b64\":\"aGk=\""))
      assert_true(out.contains("\"hx\":\"6869\""))
      assert_true(out.contains("\"ts\":\"2026-11-27T12:34:56Z\""))
      assert_true(out.contains("\"dur\":\"1h30m\""))
    }
    Err(errs) => fail("unexpected errors: \{errs.length()}")
  }
}

///|
test "registry cross-package constrained args prune defaults accurately" {
  let src =
    #|import (
    #|  "strings"
    #|  "net"
    #|  "list"
    #|  "math"
    #|  "encoding/hex"
    #|)
    #|a: strings.ToUpper((*"bad" | "1.2.3.4") & net.IPv4)
    #|b: net.IPv4((*"ab" | "127.0.0.1") & strings.MinRunes(5))
    #|c: hex.Encode((*"x" | "10.0.0.1") & net.IPv4)
    #|d: list.SortStrings((*[1] | ["b", "a"]) & list.MinItems(2))
    #|e: math.Abs((*-3 | -4) & math.MultipleOf(2))
  match @codec.export_json_with_config([src], @builtins.default_eval_config()) {
    Ok(out) =>
      assert_eq(
        out, "{\"a\":\"1.2.3.4\",\"b\":true,\"c\":\"31302e302e302e31\",\"d\":[\"a\",\"b\"],\"e\":4}",
      )
    Err(errs) => fail("unexpected errors: \{errs.length()}")
  }
}

///|
test "registry json.Validate and yaml.Validate enforce nested cross-pkg validators and shared budget" {
  let ok_src =
    #|import (
    #|  "encoding/json"
    #|  "encoding/yaml"
    #|  "net"
    #|  "strings"
    #|)
    #|#Node: {
    #|  host: net.IPv4
    #|  label: strings.MinRunes(3)
    #|}
    #|j_ok: "{\"host\":\"192.168.1.1\",\"label\":\"web\"}" & json.Validate(#Node)
    #|y_ok: "host: 10.0.0.2\nlabel: api\n" & yaml.Validate(#Node)
  match
    @codec.export_json_with_config([ok_src], @builtins.default_eval_config()) {
    Ok(out) => {
      assert_true(out.contains("\"j_ok\""))
      assert_true(out.contains("\"y_ok\""))
    }
    Err(errs) => fail("unexpected errors: \{errs.length()}")
  }

  let bad_json_src =
    #|import (
    #|  "encoding/json"
    #|  "net"
    #|  "strings"
    #|)
    #|#Node: {
    #|  host: net.IPv4
    #|  label: strings.MinRunes(3)
    #|}
    #|j_bad: "{\"host\":\"not-an-ip\",\"label\":\"web\"}" & json.Validate(#Node)
  match reg_eval(bad_json_src) {
    Ok(_) => fail("expected json.Validate failure on invalid IPv4")
    Err(errs) => {
      assert_true(errs.length() >= 1)
      assert_eq(errs[0].format_path(), "j_bad.host")
    }
  }

  let bad_yaml_src =
    #|import (
    #|  "encoding/yaml"
    #|  "strings"
    #|)
    #|#Node: {
    #|  label: strings.MinRunes(4)
    #|}
    #|y_bad: "label: ab\n" & yaml.Validate(#Node)
  match reg_eval(bad_yaml_src) {
    Ok(_) => fail("expected yaml.Validate failure on short label")
    Err(errs) => {
      assert_true(errs.length() >= 1)
      assert_eq(errs[0].format_path(), "y_bad.label")
    }
  }

  // Shared budget exhaustion during nested Validate
  let tight : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 25,
  }
  match
    @codec.export_json_with_config(
      [ok_src],
      @builtins.default_eval_config(limits=tight),
    ) {
    Ok(_) => fail("expected ResourceLimit under tight budget")
    Err(errs) => assert_true(errs.any(fn(e) { e.kind == ResourceLimit }))
  }
}

///|
test "registry time.Format handles literal dot after seconds and huge duration exits early" {
  let ok_src =
    #|import "time"
    #|a: time.Format("12:34:56.txt", "15:04:05.txt")
    #|b: "12:34:56.txt" & time.Format("15:04:05.txt")
    #|c: "12:34:56.123" & time.Format("15:04:05")
  match
    @codec.export_json_with_config([ok_src], @builtins.default_eval_config()) {
    Ok(out) =>
      assert_eq(
        out, "{\"a\":true,\"b\":\"12:34:56.txt\",\"c\":\"12:34:56.123\"}",
      )
    Err(errs) => fail("unexpected errors: \{errs.length()}")
  }

  // Trailing bare dot with no literal dot in layout must still fail
  let bad_dot_src =
    #|import "time"
    #|bad: "12:34:56." & time.Format("15:04:05")
  match reg_eval(bad_dot_src) {
    Ok(_) => fail("expected failure for trailing dot without digits")
    Err(errs) => assert_eq(errs[0].format_path(), "bad")
  }

  // Huge digit string duration early-exits cleanly without oversized BigInt allocation
  let digits = StringBuilder()
  for _ in 0..<5000 {
    digits.write_char('9')
  }
  digits.write_string("ns")
  let huge_dur = digits.to_string()
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  match
    @builtins.validate_builtin(
      "time",
      "Duration",
      [],
      @eval.Value::String(huge_dur),
      budget,
    ) {
    Fail(_) => ()
    _ => fail("expected Fail for oversized duration string")
  }
}

///|
test "registry ValidatorConstraint::Builtin lattice laws" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let c1 = match
    @builtins.resolve_call(
      "strings",
      "MinRunes",
      [@eval.Value::Int(4N)],
      budget,
    ) {
    Some(v) => v
    None => fail("missing strings.MinRunes")
  }
  let c2 = match
    @builtins.resolve_call(
      "strings",
      "MaxRunes",
      [@eval.Value::Int(20N)],
      budget,
    ) {
    Some(v) => v
    None => fail("missing strings.MaxRunes")
  }
  let c3 = match @builtins.resolve_value("net", "IPv4", budget) {
    Some(v) => v
    None => fail("missing net.IPv4")
  }

  // Idempotence: a & a == a
  let aa = @eval.unify(c1, c1, budget)
  assert_eq(@codec.format_value(aa), @codec.format_value(c1))

  // Commutativity: a & b == b & a
  let ab = @eval.unify(c1, c3, budget)
  let ba = @eval.unify(c3, c1, budget)
  assert_eq(@codec.format_value(ab), @codec.format_value(ba))

  // Associativity: (a & b) & c == a & (b & c)
  let left = @eval.unify(@eval.unify(c1, c2, budget), c3, budget)
  let right = @eval.unify(c1, @eval.unify(c2, c3, budget), budget)
  assert_eq(@codec.format_value(left), @codec.format_value(right))

  // Combined constraint validates candidates accurately
  let good = @eval.unify(left, @eval.Value::String("10.0.0.1"), budget)
  let checked_good = @eval.validate_determined_constraints(
    good,
    budget,
    validator=@builtins.validate_builtin,
  )
  assert_true(@eval.collect_errors(checked_good).is_empty())

  let bad = @eval.unify(left, @eval.Value::String("abcd"), budget)
  let checked_bad = @eval.validate_determined_constraints(
    bad,
    budget,
    validator=@builtins.validate_builtin,
  )
  assert_true(!@eval.collect_errors(checked_bad).is_empty())
}

///|
test "registry comprehensions with stdlib validator pruning and open schemas" {
  let src =
    #|import (
    #|  "strings"
    #|  "list"
    #|  "struct"
    #|  "net"
    #|)
    #|raw: ["10.0.0.1", "bad", "192.168.0.5"]
    #|ips: [for x in raw if strings.Contains(x, ".") { x & net.IPv4 }]
    #|by_name: {
    #|  for i, x in ips {
    #|    "n\(i)": strings.ToUpper(x)
    #|  }
    #|}
    #|open_list: list.MinItems(2)
    #|open_struct: struct.MinFields(2) & {a: 1}
  match reg_eval(src) {
    Ok(val) => {
      let formatted = @codec.format_value(val)
      assert_true(formatted.contains("\"10.0.0.1\""))
      assert_true(formatted.contains("\"192.168.0.5\""))
      assert_true(formatted.contains("n0: \"10.0.0.1\""))
      assert_true(formatted.contains("n1: \"192.168.0.5\""))
    }
    Err(errs) =>
      fail(
        "expected open schemas + valid comprehensions to succeed, got \{errs.length()} errs",
      )
  }

  // Concrete violation on a field reports exact path
  let fail_src =
    #|import "strings"
    #|a: strings.MinRunes(3) & "ab"
  match reg_eval(fail_src) {
    Ok(_) => fail("expected concrete builtin validation failure")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].format_path(), "a")
    }
  }
}

///|
test "registry returns None and Unknown for unsupported packages and members" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@builtins.resolve_call("unknown/pkg", "Foo", [], budget) is None)
  assert_true(@builtins.resolve_value("unknown/pkg", "Bar", budget) is None)
  assert_true(@builtins.resolve_value("strings", "MinRunes", budget) is None)
  assert_true(
    @builtins.validate_builtin(
      "unknown/pkg",
      "Foo",
      [],
      @eval.Value::String("x"),
      budget,
    )
    is Unknown,
  )
}
