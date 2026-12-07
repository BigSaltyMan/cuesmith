///|
fn w11_eval_ok(src : String, limits? : @eval.EvalLimits) -> String raise {
  let cfg = @builtins.default_eval_config(limits?)
  match @codec.export_json_with_config([src], cfg) {
    Ok(out) => out
    Err(errs) =>
      fail("unexpected evaluation error: \{errs[0].format()} in:\n\{src}")
  }
}

///|
fn w11_eval_err(
  src : String,
  limits? : @eval.EvalLimits,
) -> Array[@eval.CueError] {
  let cfg = @builtins.default_eval_config(limits?)
  match @codec.export_json_with_config([src], cfg) {
    Ok(_) => []
    Err(errs) => errs
  }
}

///|
fn w11_budget(
  max_steps~ : Int32 = 200_000,
  max_output_bytes~ : Int32 = 4_194_304,
) -> @eval.EvalBudget {
  let base = @eval.EvalLimits::default()
  @eval.EvalBudget::new({ ..base, max_eval_steps: max_steps, max_output_bytes, })
}

///|
test "encoding/json Valid, Compact, HTMLEscape, MarshalStream, UnmarshalStream" {
  let out = w11_eval_ok(
    (
      #|import "encoding/json"
      #|v_ok_str: json.Valid("{}")
      #|v_ok_bytes: json.Valid('{}')
      #|v_bad_str: json.Valid("bad")
      #|v_bad_empty: json.Valid("")
      #|v_bad_multi: json.Valid("1 2")
      #|v_bad_utf8: json.Valid('\xff')
      #|c1: json.Compact(" { \"a\" : 1 , \"b\" : [ 2 , 3 ] } ")
      #|c2: json.Compact(' { "a" : "x y" } ')
      #|c3: json.Compact("{\"a\": \"<b>&\\u2028\"}")
      #|h1: json.HTMLEscape("<a>&b</a>")
      #|h2: json.HTMLEscape('<a>&b</a>')
      #|h3: json.HTMLEscape("\u2028\u2029")
      #|h4: json.HTMLEscape("not json\nline2")
      #|ms0: json.MarshalStream([])
      #|ms1: json.MarshalStream([1, "two", {a: 3}])
      #|ms_open: json.MarshalStream([1, ...])
      #|us0: json.UnmarshalStream("")
      #|us_ws: json.UnmarshalStream("  \n\t ")
      #|us1: json.UnmarshalStream("1")
      #|us2: json.UnmarshalStream("1 2\n{\"a\":3}")
      #|us3: json.UnmarshalStream('{}{}')
      #|us4: json.UnmarshalStream("123[1]123\"a\"123true")
      #|us5: json.UnmarshalStream("01")
      #|us6: json.UnmarshalStream("truefalse")
    ),
  )
  assert_true(out.contains("\"v_ok_str\":true"))
  assert_true(out.contains("\"v_ok_bytes\":true"))
  assert_true(out.contains("\"v_bad_str\":false"))
  assert_true(out.contains("\"v_bad_empty\":false"))
  assert_true(out.contains("\"v_bad_multi\":false"))
  assert_true(out.contains("\"v_bad_utf8\":false"))
  assert_true(out.contains("\"c1\":\"{\\\"a\\\":1,\\\"b\\\":[2,3]}\""))
  assert_true(out.contains("\"c2\":\"{\\\"a\\\":\\\"x y\\\"}\""))
  assert_true(out.contains("\"c3\":\"{\\\"a\\\":\\\"<b>&\\\\u2028\\\"}\""))
  assert_true(
    out.contains("\"h1\":\"\\\\u003ca\\\\u003e\\\\u0026b\\\\u003c/a\\\\u003e\""),
  )
  assert_true(
    out.contains("\"h2\":\"\\\\u003ca\\\\u003e\\\\u0026b\\\\u003c/a\\\\u003e\""),
  )
  assert_true(out.contains("\"h3\":\"\\\\u2028\\\\u2029\""))
  assert_true(out.contains("\"h4\":\"not json\\nline2\""))
  assert_true(out.contains("\"ms0\":\"\""))
  assert_true(out.contains("\"ms1\":\"1\\n\\\"two\\\"\\n{\\\"a\\\":3}\\n\""))
  assert_true(out.contains("\"ms_open\":\"1\\n\""))
  assert_true(out.contains("\"us0\":[]"))
  assert_true(out.contains("\"us_ws\":[]"))
  assert_true(out.contains("\"us1\":[1]"))
  assert_true(out.contains("\"us2\":[1,2,{\"a\":3}]"))
  assert_true(out.contains("\"us3\":[{},{}]"))
  assert_true(out.contains("\"us4\":[123,[1],123,\"a\",123,true]"))
  assert_true(out.contains("\"us5\":[0,1]"))
  assert_true(out.contains("\"us6\":[true,false]"))

  // Error cases
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/json"
        #|x: json.Valid(123)
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/json"
        #|x: json.Compact("1 2")
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/json"
        #|x: json.Compact("")
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/json"
        #|x: json.UnmarshalStream("1 bad")
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/json"
        #|x: json.UnmarshalStream("1, 2")
      ),
    ).length() >
    0,
  )

  // Deferred 0-arg validator behavior for encoding/json.Valid
  let b = w11_budget()
  assert_eq(
    @builtins.validate_builtin("encoding/json", "Valid", [], String("{}"), b),
    Pass,
  )
  assert_eq(
    @builtins.validate_builtin(
      "encoding/json",
      "Valid",
      [],
      Bytes(Bytes::from_array([b'[', b'1', b']'])),
      b,
    ),
    Pass,
  )
  assert_true(
    @builtins.validate_builtin("encoding/json", "Valid", [], String("bad"), b)
    is Fail(_),
  )
  assert_true(
    @builtins.validate_builtin(
      "encoding/json",
      "Valid",
      [],
      Bytes(Bytes::from_array([b'\xff'])),
      b,
    )
    is Fail(_),
  )
  assert_eq(
    @builtins.validate_builtin(
      "encoding/json",
      "Valid",
      [],
      StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
      b,
    ),
    Pending,
  )
  assert_true(
    @builtins.validate_builtin(
      "encoding/json",
      "Valid",
      [],
      @eval.Value::Int(123N),
      b,
    )
    is Fail(_),
  )
}

///|
test "encoding/yaml MarshalStream, UnmarshalStream, ValidatePartial" {
  let out = w11_eval_ok(
    (
      #|import (
      #|  "encoding/yaml"
      #|  "net"
      #|)
      #|#Schema: {
      #|  a: int
      #|  b: string
      #|  host?: net.IPv4
      #|}
      #|ms0: yaml.MarshalStream([])
      #|ms1: yaml.MarshalStream([{a: 1}])
      #|ms2: yaml.MarshalStream([{a: 1}, {b: "x"}])
      #|ms3: yaml.MarshalStream([1, "two", {a: 3}])
      #|ms_null: yaml.MarshalStream([null])
      #|us0: yaml.UnmarshalStream("")
      #|us_ws: yaml.UnmarshalStream("  \n# comment\n")
      #|us_doc0: yaml.UnmarshalStream("---\n")
      #|us_empty2: yaml.UnmarshalStream("---\n---")
      #|us_end_start: yaml.UnmarshalStream("---\n...\n---")
      #|us_end: yaml.UnmarshalStream("a: 1\n...\n  \n")
      #|us_multi: yaml.UnmarshalStream("a: 1\n... # comment\n---\nb: 2")
      #|us_comment: yaml.UnmarshalStream("# leading\n---\na: 1\n---\n# only comment\n---\n1")
      #|us_quotes_blk: yaml.UnmarshalStream("a: \"---\"\nb: |\n  ---\n  x: 1\n---\nc: 2\n")
      #|us_quoted_docs: yaml.UnmarshalStream("---\n'---'\n---\n\"---\"")
      #|us_bytes: yaml.UnmarshalStream('a: 1\n---\nb: 2')
      #|vp2_ok: yaml.ValidatePartial("a: 1", #Schema)
      #|vp2_bytes: yaml.ValidatePartial('a: 1\nhost: "10.0.0.1"', #Schema)
      #|vp1_ok: yaml.ValidatePartial(#Schema) & "a: 1"
      #|vp1_bytes: yaml.ValidatePartial(#Schema) & 'a: 1'
    ),
  )
  assert_true(out.contains("\"ms0\":\"\""))
  assert_true(out.contains("\"ms1\":\"a: 1\\n\""))
  assert_true(out.contains("\"ms2\":\"a: 1\\n---\\nb: x\\n\""))
  assert_true(out.contains("\"ms3\":\"1\\n---\\ntwo\\n---\\na: 3\\n\""))
  assert_true(out.contains("\"ms_null\":\"null\\n\""))
  assert_true(out.contains("\"us0\":[null]"))
  assert_true(out.contains("\"us_ws\":[null]"))
  assert_true(out.contains("\"us_doc0\":[null]"))
  assert_true(out.contains("\"us_empty2\":[null,null]"))
  assert_true(out.contains("\"us_end_start\":[null,null]"))
  assert_true(out.contains("\"us_end\":[{\"a\":1}]"))
  assert_true(out.contains("\"us_multi\":[{\"a\":1},{\"b\":2}]"))
  assert_true(out.contains("\"us_comment\":[{\"a\":1},null,1]"))
  assert_true(
    out.contains(
      "\"us_quotes_blk\":[{\"a\":\"---\",\"b\":\"---\\nx: 1\\n\"},{\"c\":2}]",
    ),
  )
  assert_true(out.contains("\"us_quoted_docs\":[\"---\",\"---\"]"))
  assert_true(out.contains("\"us_bytes\":[{\"a\":1},{\"b\":2}]"))
  assert_true(out.contains("\"vp2_ok\":true"))
  assert_true(out.contains("\"vp2_bytes\":true"))
  assert_true(out.contains("\"vp1_ok\":\"a: 1\""))

  // Error cases for UnmarshalStream and ValidatePartial
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/yaml"
        #|x: yaml.UnmarshalStream("a: 1\n...\nb: 2")
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/yaml"
        #|x: yaml.UnmarshalStream("...\n---\na: 1")
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/yaml"
        #|x: yaml.ValidatePartial("a: \"bad\"", {a: int, b: string})
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/yaml"
        #|x: yaml.ValidatePartial({a: int, b: string}) & "a: \"bad\""
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/yaml"
        #|#S: {a: int, b: string}
        #|x: yaml.ValidatePartial("a: 1\nextra: 2", #S)
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import (
        #|  "encoding/yaml"
        #|  "net"
        #|)
        #|x: yaml.ValidatePartial("host: \"999.0.0.1\"", {host: net.IPv4, port: int})
      ),
    ).length() >
    0,
  )
}

///|
test "encoding/base64 and encoding/hex EncodedLen, DecodedLen, Dump" {
  let out = w11_eval_ok(
    (
      #|import (
      #|  "encoding/base64"
      #|  "encoding/hex"
      #|)
      #|b64_enc: [
      #|  base64.EncodedLen(null, 0),
      #|  base64.EncodedLen(null, 1),
      #|  base64.EncodedLen(null, 2),
      #|  base64.EncodedLen(null, 3),
      #|  base64.EncodedLen(null, 5),
      #|  base64.EncodedLen(null, -1),
      #|  base64.EncodedLen(null, -4),
      #|  base64.EncodedLen(null, -5),
      #|]
      #|b64_dec: [
      #|  base64.DecodedLen(null, 0),
      #|  base64.DecodedLen(null, 1),
      #|  base64.DecodedLen(null, 4),
      #|  base64.DecodedLen(null, 5),
      #|  base64.DecodedLen(null, 6),
      #|  base64.DecodedLen(null, 8),
      #|  base64.DecodedLen(null, -1),
      #|  base64.DecodedLen(null, -4),
      #|  base64.DecodedLen(null, -5),
      #|]
      #|hex_enc: [
      #|  hex.EncodedLen(0),
      #|  hex.EncodedLen(5),
      #|  hex.EncodedLen(-1),
      #|  hex.EncodedLen(-3),
      #|]
      #|hex_dec: [
      #|  hex.DecodedLen(0),
      #|  hex.DecodedLen(1),
      #|  hex.DecodedLen(2),
      #|  hex.DecodedLen(5),
      #|  hex.DecodedLen(-1),
      #|  hex.DecodedLen(-2),
      #|  hex.DecodedLen(-3),
      #|]
      #|dump_empty: hex.Dump("")
      #|dump_hello: hex.Dump("hello")
      #|dump_multi: hex.Dump("0123456789abcdef01")
      #|dump_bin: hex.Dump('hello\x00\xff')
    ),
  )
  assert_true(out.contains("\"b64_enc\":[0,4,4,4,8,0,0,-4]"))
  assert_true(out.contains("\"b64_dec\":[0,0,3,3,3,6,0,-3,-3]"))
  assert_true(out.contains("\"hex_enc\":[0,10,-2,-6]"))
  assert_true(out.contains("\"hex_dec\":[0,0,1,2,0,-1,-1]"))
  assert_true(out.contains("\"dump_empty\":\"\""))
  assert_true(
    out.contains(
      "\"dump_hello\":\"00000000  68 65 6c 6c 6f                                    |hello|\\n\"",
    ),
  )
  assert_true(
    out.contains(
      "\"dump_multi\":\"00000000  30 31 32 33 34 35 36 37  38 39 61 62 63 64 65 66  |0123456789abcdef|\\n00000010  30 31                                             |01|\\n\"",
    ),
  )
  assert_true(
    out.contains(
      "\"dump_bin\":\"00000000  68 65 6c 6c 6f 00 ff                              |hello..|\\n\"",
    ),
  )

  // Error cases
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/base64"
        #|x: base64.EncodedLen("std", 5)
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/base64"
        #|x: base64.DecodedLen(null, 1.5)
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/hex"
        #|x: hex.EncodedLen(1.5)
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "encoding/hex"
        #|x: hex.Dump(123)
      ),
    ).length() >
    0,
  )
}

///|
test "uuid ToString, ns, variants and math/bits OnesCount" {
  let out = w11_eval_ok(
    (
      #|import (
      #|  "uuid"
      #|  "math/bits"
      #|)
      #|u_str: uuid.ToString("6BA7B810-9DAD-11D1-80B4-00C04FD430C8")
      #|u_ns_str: uuid.ToString(uuid.ns.DNS)
      #|u_arbitrary: uuid.ToString("not-a-uuid")
      #|u_empty: uuid.ToString("")
      #|ns_all: uuid.ns
      #|vars_all: uuid.variants
      #|ones: [
      #|  bits.OnesCount(0),
      #|  bits.OnesCount(7),
      #|  bits.OnesCount(-1),
      #|  bits.OnesCount(-7),
      #|  bits.OnesCount(bits.Lsh(1, 100)),
      #|  bits.OnesCount(bits.Lsh(1, 100) - 1),
      #|]
    ),
  )
  assert_true(
    out.contains("\"u_str\":\"6BA7B810-9DAD-11D1-80B4-00C04FD430C8\""),
  )
  assert_true(
    out.contains("\"u_ns_str\":\"6ba7b810-9dad-11d1-80b4-00c04fd430c8\""),
  )
  assert_true(out.contains("\"u_arbitrary\":\"not-a-uuid\""))
  assert_true(out.contains("\"u_empty\":\"\""))
  assert_true(
    out.contains(
      "\"ns_all\":{\"DNS\":\"6ba7b810-9dad-11d1-80b4-00c04fd430c8\",\"Nil\":\"00000000-0000-0000-0000-000000000000\",\"OID\":\"6ba7b812-9dad-11d1-80b4-00c04fd430c8\",\"URL\":\"6ba7b811-9dad-11d1-80b4-00c04fd430c8\",\"X500\":\"6ba7b814-9dad-11d1-80b4-00c04fd430c8\"}",
    ),
  )
  assert_true(
    out.contains(
      "\"vars_all\":{\"Future\":4,\"Invalid\":0,\"Microsoft\":3,\"RFC4122\":1,\"Reserved\":2}",
    ),
  )
  assert_true(out.contains("\"ones\":[0,3,1,3,1,100]"))

  // uuid.ns is closed
  assert_true(
    w11_eval_err(
      (
        #|import "uuid"
        #|x: uuid.ns & {extra: "x"}
      ),
    ).length() >
    0,
  )
  // uuid.ToString rejects int and bytes
  assert_true(
    w11_eval_err(
      (
        #|import "uuid"
        #|x: uuid.ToString(123)
      ),
    ).length() >
    0,
  )
  assert_true(
    w11_eval_err(
      (
        #|import "uuid"
        #|x: uuid.ToString('6ba7b810-9dad-11d1-80b4-00c04fd430c8')
      ),
    ).length() >
    0,
  )
  // math/bits.OnesCount rejects float
  assert_true(
    w11_eval_err(
      (
        #|import "math/bits"
        #|x: bits.OnesCount(1.5)
      ),
    ).length() >
    0,
  )
}

///|
test "wave 11 budget limits on Compact, HTMLEscape, Dump, MarshalStream" {
  let tight_out : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 8,
  }
  let html_errs = w11_eval_err(
    (
      #|import "encoding/json"
      #|x: json.HTMLEscape("<<")
    ),
    limits=tight_out,
  )
  assert_true(
    html_errs.length() > 0 &&
    html_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )

  let dump_errs = w11_eval_err(
    (
      #|import "encoding/hex"
      #|x: hex.Dump("a")
    ),
    limits=tight_out,
  )
  assert_true(
    dump_errs.length() > 0 &&
    dump_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )

  let compact_errs = w11_eval_err(
    (
      #|import "encoding/json"
      #|x: json.Compact("{\"aaaaaaaa\":1}")
    ),
    limits=tight_out,
  )
  assert_true(
    compact_errs.length() > 0 &&
    compact_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )

  let yaml_ms_errs = w11_eval_err(
    (
      #|import "encoding/yaml"
      #|x: yaml.MarshalStream([{a: 1}, {b: 2}])
    ),
    limits=tight_out,
  )
  assert_true(
    yaml_ms_errs.length() > 0 &&
    yaml_ms_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )
}
