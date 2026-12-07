///|
fn w10_eval_ok(src : String, limits? : @eval.EvalLimits) -> String raise {
  let cfg = @builtins.default_eval_config(limits?)
  match @codec.export_json_with_config([src], cfg) {
    Ok(out) => out
    Err(errs) =>
      fail("unexpected evaluation error: \{errs[0].format()} in:\n\{src}")
  }
}

///|
fn w10_eval_err(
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
test "crypto/md5, sha1, sha256, sha512 constants and digests" {
  let out = w10_eval_ok(
    (
      #|import (
      #|  "crypto/md5"
      #|  "crypto/sha1"
      #|  "crypto/sha256"
      #|  "crypto/sha512"
      #|)
      #|c_md5: [md5.Size, md5.BlockSize, md5.Sum(""), md5.Sum("abc"), md5.Sum('abc')]
      #|c_sha1: [sha1.Size, sha1.BlockSize, sha1.Sum("abc")]
      #|c_sha256: [sha256.Size, sha256.Size224, sha256.BlockSize, sha256.Sum256("abc"), sha256.Sum224("abc")]
      #|c_sha512: [sha512.Size, sha512.Size224, sha512.Size256, sha512.Size384, sha512.BlockSize, sha512.Sum512("abc"), sha512.Sum384("abc"), sha512.Sum512_224("abc"), sha512.Sum512_256("abc")]
    ),
  )
  assert_true(
    out.contains(
      "\"c_md5\":[16,64,\"1B2M2Y8AsgTpgAmY7PhCfg==\",\"kAFQmDzST7DWlj99KOF/cg==\",\"kAFQmDzST7DWlj99KOF/cg==\"]",
    ),
  )
  assert_true(
    out.contains("\"c_sha1\":[20,64,\"qZk+NkcGgWq6PiVxeFDCbJzQ2J0=\"]"),
  )
  assert_true(
    out.contains(
      "\"c_sha256\":[32,28,64,\"ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=\",\"Iwl9IjQF2CKGQqR3vaJVsyqtvOS9oLP342ydpw==\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"c_sha512\":[64,28,32,48,128,\"3a81oZNherrMQXNJriBBMRLm+k6JqX6iCp7u5ktV05ohkpkqJ0/BqDa6PCOj/uu9RU1EI2Q86A4qmslPpUyknw==\",\"ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP/W+2AhgcroefMI1i67KE0yCWn\",\"RjQnD3B7alTarnUwRghC4g437SZc7umkPokkqg==\",\"UwSOJoGUHvmbLim3a0x9q+TC0MY0/G1G4OLxMQfnryM=\"]",
    ),
  )
}

///|
test "crypto multi-block digests and crypto/hmac Sign" {
  let out = w10_eval_ok(
    (
      #|import (
      #|  "crypto/md5"
      #|  "crypto/sha1"
      #|  "crypto/sha256"
      #|  "crypto/sha512"
      #|  "crypto/hmac"
      #|)
      #|_long_msg: "abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij"
      #|_long_key: "kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk"
      #|m_long: md5.Sum(_long_msg)
      #|s1_long: sha1.Sum(_long_msg)
      #|s256_long: sha256.Sum256(_long_msg)
      #|s512_long: sha512.Sum512(_long_msg)
      #|h_all: [
      #|  hmac.Sign("MD5", "msg", "key"),
      #|  hmac.Sign("SHA1", "msg", "key"),
      #|  hmac.Sign("SHA224", "msg", "key"),
      #|  hmac.Sign("SHA256", "msg", "key"),
      #|  hmac.Sign("SHA384", "msg", "key"),
      #|  hmac.Sign("SHA512", "msg", "key"),
      #|  hmac.Sign("SHA512_224", "msg", "key"),
      #|  hmac.Sign("SHA512_256", "msg", "key"),
      #|]
      #|h_bytes: hmac.Sign("SHA256", 'msg', 'key')
      #|h_rfc4231: hmac.Sign("SHA256", '\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b\x0b', "Hi There")
      #|h_sha256_lk: hmac.Sign("SHA256", _long_msg, _long_key)
      #|h_sha512_lk: hmac.Sign("SHA512", _long_msg, _long_key)
    ),
  )
  assert_true(out.contains("\"m_long\":\"qUaEyfaqepzTBPjvIpYvXQ==\""))
  assert_true(out.contains("\"s1_long\":\"EOBPmjEgb5VeBuAr/6/UYd0hY/Q=\""))
  assert_true(
    out.contains(
      "\"s256_long\":\"DU4bvRCwqgNd9LrHPSWUN4rZmt4jhHXaAFGkI4ieBVU=\"",
    ),
  )
  assert_true(
    out.contains(
      "\"s512_long\":\"VBRTerTuXK+E+qNcOICRWOO0bHHO81YpQXxVckb9xWgb+dU8gWxBg5M7mhpK5kgLWPjWcshC4H8uNZAESObBRg==\"",
    ),
  )
  assert_true(
    out.contains(
      "\"h_all\":[\"IXG2mtdCyy8WmPgiIsLyFQ==\",\"YtYCfmYfmyLqG7b0MRKTPSFf/0s=\",\"G7K0iBcvC999h6+3U/2Cfzx+bwBdpSC7/A2YVg==\",\"EIwqtK3FJ+p0eOlzEHdiGOZ037K7Z65pVM5oT346HEU=\",\"wi+npiwYj/PNhIX+B1OhvOWrjcob4AOXsKNEicJ/F8FhfegITUD/anSTNxwVPoO0\",\"a+sd/2Pf8urGFxHfo8Zk3nLBugci+X2NoPjIj8hpcNstyN663/1Sj+aIJKEE7VpS/hJPFnG/hCIFh/d2SXtvWA==\",\"eybJgzVVtEDPvt3gdoAGZY9QE+jPjyOngBvpIg==\",\"+ji7H5TGVxHaUIRJQyQrRGaR3mSyyzsBLYDISv46SbM=\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"h_rfc4231\":\"sDRMYdjbOFNcqK/OrwvxK4gdwgDJgz2nJuk3bC4yz/c=\"",
    ),
  )
  assert_true(
    out.contains("\"h_bytes\":\"EIwqtK3FJ+p0eOlzEHdiGOZ037K7Z65pVM5oT346HEU=\""),
  )
  assert_true(
    out.contains(
      "\"h_sha256_lk\":\"CSB4FQMrU/9GJLT/5/7PQby5MgS5oFgeL1FBb296IWc=\"",
    ),
  )
  assert_true(
    out.contains(
      "\"h_sha512_lk\":\"gYQTT08Z7qkrJzx0TpqUHNBj2PBlKZrTYWrsbyeg12xD2RC78RIh+qXXruhfshDYq0I8mvEomB1BtDtiTu18dQ==\"",
    ),
  )

  // Strict uppercase hash name check
  let lower_errs = w10_eval_err(
    (
      #|import "crypto/hmac"
      #|x: hmac.Sign("sha256", "a", "b")
    ),
  )
  assert_true(
    lower_errs.length() > 0 &&
    lower_errs[0].message.contains("unsupported hash function"),
  )
  assert_true(
    w10_eval_err(
      (
        #|import "crypto/hmac"
        #|x: hmac.Sign("SHA3", "a", "b")
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "crypto/sha256"
        #|x: sha256.Sum256(123)
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "crypto/md5"
        #|x: md5.Sum("a", "b")
      ),
    ).length() >
    0,
  )
}

///|
test "uuid stdlib Valid, Parse, URN, Variant, Version, ToInt, FromInt, SHA1, MD5" {
  let out = w10_eval_ok(
    (
      #|import "uuid"
      #|v1: uuid.Valid & "550e8400-e29b-41d4-a716-446655440000"
      #|v2: uuid.Valid & "550e8400e29b41d4a716446655440000"
      #|v3: uuid.Valid & "{550E8400-E29B-41D4-A716-446655440000}"
      #|v4: uuid.Valid & "URN:UUID:550e8400-e29b-41d4-a716-446655440000"
      #|v_prune: (*"bad" | "550e8400-e29b-41d4-a716-446655440000") & uuid.Valid
      #|p1: uuid.Parse("{550E8400-E29B-41D4-A716-446655440000}")
      #|p2: uuid.Parse("550e8400e29b41d4a716446655440000")
      #|p3: uuid.Parse("UrN:uUiD:550e8400-e29b-41d4-a716-446655440000")
      #|u1: uuid.URN("550e8400e29b41d4a716446655440000")
      #|vars: [
      #|  uuid.Variant("550e8400-e29b-41d4-8716-446655440000"),
      #|  uuid.Variant("550e8400-e29b-41d4-0716-446655440000"),
      #|  uuid.Variant("550e8400-e29b-41d4-c716-446655440000"),
      #|  uuid.Variant("550e8400-e29b-41d4-e716-446655440000"),
      #|]
      #|ver: uuid.Version("550e8400-e29b-41d4-a716-446655440000")
      #|ti_std: uuid.ToInt("550e8400-e29b-41d4-a716-446655440000")
      #|ti_bad: uuid.ToInt("bad")
      #|ti_empty: uuid.ToInt("")
      #|fi_zero: uuid.FromInt(0)
      #|fi_neg: uuid.FromInt(-1)
      #|fi_max: uuid.FromInt(340282366920938463463374607431768211455)
      #|fi_val: uuid.FromInt(0x550e8400e29b41d4a716446655440000)
      #|u_sha1_str: uuid.SHA1("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "www.example.com")
      #|u_sha1_bytes: uuid.SHA1("6ba7b810-9dad-11d1-80b4-00c04fd430c8", 'abc')
      #|u_md5_str: uuid.MD5("6ba7b810-9dad-11d1-80b4-00c04fd430c8", "www.example.com")
      #|u_md5_bytes: uuid.MD5("6ba7b810-9dad-11d1-80b4-00c04fd430c8", 'abc')
    ),
  )
  assert_true(out.contains("\"v1\":\"550e8400-e29b-41d4-a716-446655440000\""))
  assert_true(out.contains("\"v2\":\"550e8400e29b41d4a716446655440000\""))
  assert_true(
    out.contains("\"v_prune\":\"550e8400-e29b-41d4-a716-446655440000\""),
  )
  assert_true(out.contains("\"p1\":\"550e8400-e29b-41d4-a716-446655440000\""))
  assert_true(out.contains("\"p2\":\"550e8400-e29b-41d4-a716-446655440000\""))
  assert_true(out.contains("\"p3\":\"550e8400-e29b-41d4-a716-446655440000\""))
  assert_true(
    out.contains("\"u1\":\"urn:uuid:550e8400-e29b-41d4-a716-446655440000\""),
  )
  assert_true(out.contains("\"vars\":[1,2,3,4]"))
  assert_true(out.contains("\"ver\":4"))
  assert_true(
    out.contains(
      "\"ti_std\":103365079030672537991504541057075551188173135446240353774714494172155673199122591002672",
    ),
  )
  assert_true(out.contains("\"ti_bad\":6447460"))
  assert_true(out.contains("\"ti_empty\":0"))
  assert_true(
    out.contains("\"fi_zero\":\"00000000-0000-0000-0000-000000000000\""),
  )
  assert_true(
    out.contains("\"fi_neg\":\"00000000-0000-0000-0000-000000000001\""),
  )
  assert_true(
    out.contains("\"fi_max\":\"ffffffff-ffff-ffff-ffff-ffffffffffff\""),
  )
  assert_true(
    out.contains("\"fi_val\":\"550e8400-e29b-41d4-a716-446655440000\""),
  )
  assert_true(
    out.contains("\"u_sha1_str\":\"2ed6657d-e927-568b-95e1-2665a8aea6a2\""),
  )
  assert_true(
    out.contains("\"u_sha1_bytes\":\"6cb8e707-0fc5-5f55-88d4-d4fed43e64a8\""),
  )
  assert_true(
    out.contains("\"u_md5_str\":\"5df41881-3aed-3515-88a7-2f4a814cf09e\""),
  )
  assert_true(
    out.contains("\"u_md5_bytes\":\"5bd670ce-29c8-3369-a8a1-10ce44c7259e\""),
  )

  // Error & boundary cases
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.Valid & "not-a-uuid"
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.Valid & 123
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.Valid("550e8400-e29b-41d4-a716-446655440000")
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.DNS
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.Parse("{550e8400e29b41d4a716446655440000}")
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.Parse("urn:uuid:550e8400e29b41d4a716446655440000")
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.Variant("bad")
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.Version("bad")
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.FromInt(340282366920938463463374607431768211456)
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "uuid"
        #|x: uuid.SHA1("bad", "x")
      ),
    ).length() >
    0,
  )
}

///|
test "html Escape and Unescape match Go html / cue v0.12.1 edge cases" {
  let out = w10_eval_ok(
    (
      #|import "html"
      #|esc: html.Escape("<a href=\"x\" & 'y'>中")
      #|u_named: [
      #|  html.Unescape("&copy&copy;"),
      #|  html.Unescape("&copy123"),
      #|  html.Unescape("&copya"),
      #|  html.Unescape("&AElig&AElig;"),
      #|  html.Unescape("&NotEqualTilde;"),
      #|  html.Unescape("&NotEqualTilde"),
      #|  html.Unescape("&ampamp;"),
      #|  html.Unescape("&notit;"),
      #|  html.Unescape("&notin;"),
      #|  html.Unescape("&nGt;"),
      #|  html.Unescape("&nLt;"),
      #|  html.Unescape("&LT;"),
      #|  html.Unescape("&lt"),
      #|  html.Unescape("&unknown;&"),
      #|]
      #|u_num: [
      #|  html.Unescape("&#0"),
      #|  html.Unescape("&#00"),
      #|  html.Unescape("&#0a"),
      #|  html.Unescape("&#0;"),
      #|  html.Unescape("&#1a"),
      #|  html.Unescape("&#12"),
      #|  html.Unescape("&#;"),
      #|  html.Unescape("&#x;"),
      #|  html.Unescape("&#xg;"),
      #|  html.Unescape("&#x0"),
      #|  html.Unescape("&#x1g"),
      #|  html.Unescape("&#128;"),
      #|  html.Unescape("&#129;"),
      #|  html.Unescape("&#130;"),
      #|  html.Unescape("&#159;"),
      #|  html.Unescape("&#xD800;&#xDFFF;&#x110000;"),
      #|  html.Unescape("&#x10FFFF;"),
      #|  html.Unescape("&#4294967361;"),
      #|  html.Unescape("&#x100000041;"),
      #|]
    ),
  )
  assert_true(
    out.contains("\"esc\":\"&lt;a href=&#34;x&#34; &amp; &#39;y&#39;&gt;中\""),
  )
  assert_true(
    out.contains(
      "\"u_named\":[\"©©\",\"©123\",\"©a\",\"ÆÆ\",\"≂̸\",\"&NotEqualTilde\",\"&amp;\",\"¬it;\",\"∉\",\"&nGt;\",\"&nLt;\",\"<\",\"<\",\"&unknown;&\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"u_num\":[\"&#0\",\"\u{FFFD}\",\"&#0a\",\"\u{FFFD}\",\"&#1a\",\"\\f\",\"&#;\",\"\u{FFFD}\",\"&#xg;\",\"\u{FFFD}\",\"\\u0001g\",\"€\",\"\u{0081}\",\"‚\",\"Ÿ\",\"\u{FFFD}\u{FFFD}\u{FFFD}\",\"\u{10FFFF}\",\"A\",\"A\"]",
    ),
  )
}

///|
test "math/bits two's complement BigInt operations and edge cases" {
  let out = w10_eval_ok(
    (
      #|import "math/bits"
      #|ops: [
      #|  bits.And(6, 3),
      #|  bits.And(-5, 3),
      #|  bits.Or(-5, 3),
      #|  bits.Xor(-5, 3),
      #|  bits.Clear(7, 2),
      #|  bits.Clear(-5, 3),
      #|  bits.Lsh(3, 4),
      #|  bits.Lsh(-3, 4),
      #|  bits.Lsh(0, 1000000000),
      #|  bits.Rsh(12, 2),
      #|  bits.Rsh(-5, 1),
      #|  bits.Rsh(-5, 2),
      #|  bits.Rsh(-5, 3),
      #|  bits.Rsh(5, 1000000000),
      #|  bits.Rsh(-5, 1000000000),
      #|  bits.At(5, 0),
      #|  bits.At(5, 1),
      #|  bits.At(-5, 0),
      #|  bits.At(-5, 1),
      #|  bits.At(-5, 2),
      #|  bits.At(-5, 10),
      #|  bits.At(5, 1000000000),
      #|  bits.At(-5, 1000000000),
      #|  bits.Len(0),
      #|  bits.Len(5),
      #|  bits.Len(-1),
      #|  bits.Len(-4),
      #|  bits.Len(-5),
      #|  bits.Len(-16),
      #|  bits.Set(5, 1, 1),
      #|  bits.Set(-5, 1, 1),
      #|  bits.Set(-5, 0, 0),
      #|  bits.Set(-1, 5, 0),
      #|  bits.Set(5, 1000000000, 0),
      #|]
      #|big_lsh: bits.Lsh(1, 100)
      #|big_rsh: bits.Rsh(big_lsh, 99)
      #|big_at: bits.At(big_lsh, 100)
      #|big_len: bits.Len(big_lsh)
    ),
  )
  assert_true(
    out.contains(
      "\"ops\":[2,3,-5,-8,5,-8,48,-48,0,3,-3,-2,-1,0,-1,1,0,1,1,0,1,0,1,0,3,1,3,3,5,7,-5,-6,-33,5]",
    ),
  )
  assert_true(out.contains("\"big_lsh\":1267650600228229401496703205376"))
  assert_true(out.contains("\"big_rsh\":2"))
  assert_true(out.contains("\"big_at\":1"))
  assert_true(out.contains("\"big_len\":101"))

  // Error cases
  assert_true(
    w10_eval_err(
      (
        #|import "math/bits"
        #|x: bits.Lsh(1, -1)
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "math/bits"
        #|x: bits.Rsh(1, -1)
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "math/bits"
        #|x: bits.At(1, -1)
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "math/bits"
        #|x: bits.Set(1, -1, 0)
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "math/bits"
        #|x: bits.Set(1, 0, 2)
      ),
    ).length() >
    0,
  )
  assert_true(
    w10_eval_err(
      (
        #|import "math/bits"
        #|x: bits.And(1.5, 1)
      ),
    ).length() >
    0,
  )
}

///|
test "wave 10 EvalBudget limits prevent oversized shifts, outputs, and step exhaustion" {
  // Oversized Lsh and Set guarded by max_output_bytes before allocation
  let lsh_errs = w10_eval_err(
    (
      #|import "math/bits"
      #|x: bits.Lsh(1, 1000000000)
    ),
  )
  assert_true(
    lsh_errs.length() > 0 &&
    lsh_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )

  let set_errs = w10_eval_err(
    (
      #|import "math/bits"
      #|x: bits.Set(0, 1000000000, 1)
    ),
  )
  assert_true(
    set_errs.length() > 0 &&
    set_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )

  // Output byte limit on html.Escape and uuid.FromInt
  let tight_out_limits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 10,
  }
  let esc_errs = w10_eval_err(
    (
      #|import "html"
      #|x: html.Escape("<<<")
    ),
    limits=tight_out_limits,
  )
  assert_true(
    esc_errs.length() > 0 &&
    esc_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )

  let uuid_out_errs = w10_eval_err(
    (
      #|import "uuid"
      #|x: uuid.FromInt(1)
    ),
    limits=tight_out_limits,
  )
  assert_true(
    uuid_out_errs.length() > 0 &&
    uuid_out_errs[0].kind == @eval.CueErrorKind::ResourceLimit,
  )

  // Step budget exhaustion on multi-block crypto hash (direct builtin call)
  let tight_step_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 5,
  })
  let big_input = @eval.Value::String(
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" +
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  )
  let crypto_step_res = @builtins.resolve_call(
    "crypto/sha512",
    "Sum512",
    [big_input],
    tight_step_budget,
  )
  match crypto_step_res {
    Some(Bottom(errs)) =>
      assert_true(
        errs.length() > 0 && errs[0].kind == @eval.CueErrorKind::ResourceLimit,
      )
    _ => fail("expected ResourceLimit error on tight step budget")
  }
}
