///|
test "wave 15: encoding/yaml non-string scalar keys & explicit complex keys" {
  let out = w13_eval_ok(
    (
      #|import "encoding/yaml"
      #|
      #|u_scalars: yaml.Unmarshal("123: a\n+5: b\n0x10: c\n1.00: d\nTrue: true\n~: null\n-5: neg\n")
      #|u_explicit: yaml.Unmarshal("? explicit_k\n: 1\n? omitted\n?\n: empty\n")
      #|u_flow_seq: yaml.Unmarshal("[a: 1, ? 2: two, \"b\":3, c:4]")
      #|u_anchor: yaml.Unmarshal("&k 123: *k\n")
      #|u_merge: yaml.Unmarshal("base: &b\n  123: inherited\nout:\n  \"123\": explicit\n  ? <<\n  : *b\n")
      #|u_stream: yaml.UnmarshalStream("&k 42: *k\n---\n? 100\n: *k\n")
      #|v_ok: yaml.Validate("123: 7\ntrue: \"yes\"\n? k\n", {"123": int, "true": string, k: null})
      #|vp_ok: yaml.ValidatePartial("123: 7\n", {"123": int, s: string})
    ),
  )
  assert_eq(
    out, "{\"u_anchor\":{\"123\":123},\"u_explicit\":{\"explicit_k\":1,\"null\":\"empty\",\"omitted\":null},\"u_flow_seq\":[{\"a\":1},{\"2\":\"two\"},{\"b\":3},\"c:4\"],\"u_merge\":{\"base\":{\"123\":\"inherited\"},\"out\":{\"123\":\"inherited\"}},\"u_scalars\":{\"+5\":\"b\",\"-5\":\"neg\",\"0x10\":\"c\",\"1.00\":\"d\",\"123\":\"a\",\"null\":null,\"true\":true},\"u_stream\":[{\"42\":42},{\"100\":42}],\"v_ok\":true,\"vp_ok\":true}",
  )

  for
    bad_expr in [
      "yaml.Unmarshal(\"? [1]\\n: 2\\n\")", "yaml.Unmarshal(\"? {a: 1}\\n: 2\\n\")",
      "yaml.Unmarshal(\"k: &k 123\\n*k: 1\\n\")", "yaml.Unmarshal(\"123: 1\\n\\\"123\\\": 2\\n\")",
      "yaml.Validate(\"123: \\\"bad\\\"\\n\", {\"123\": int})",
    ] {
    assert_false(
      w13_eval_err("import \"encoding/yaml\"\nx: \{bad_expr}\n").is_empty(),
    )
  }
}
