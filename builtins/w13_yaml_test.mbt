///|
fn w13_eval_ok(cue_src : String) -> String {
  let file = match @syntax.parse_file(cue_src) {
    Ok(f) => f
    Err(err) => abort("parse failed: \{err.message()}")
  }
  let cfg = @builtins.default_eval_config()
  let session = @eval.SchemaSession::from_file(file, cfg)
  match @codec.export_json_session(session) {
    Ok(s) => s
    Err(errs) =>
      abort("export failed: " + errs.map(fn(e) { e.format() }).join("; "))
  }
}

///|
fn w13_eval_err(
  cue_src : String,
  limits? : @eval.EvalLimits,
) -> Array[@eval.CueError] {
  let file = match @syntax.parse_file(cue_src) {
    Ok(f) => f
    Err(err) => abort("parse failed: \{err.message()}")
  }
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let cfg = @builtins.default_eval_config(limits=eff_limits)
  let val = @eval.eval_file_with_config(file, cfg)
  let errs = @eval.collect_errors(val)
  if !errs.is_empty() {
    return errs
  }
  match @codec.export_json_with_config([cue_src], cfg) {
    Ok(_) => []
    Err(es) => es
  }
}

///|
test "wave 13: encoding/yaml anchors, aliases, merge keys, and multi-doc stream" {
  let out = w13_eval_ok(
    (
      #|import "encoding/yaml"
      #|
      #|u1: yaml.Unmarshal("base: &b\n  x: 1\n  y: 2\nchild:\n  <<: *b\n  y: 9\n")
      #|u2: yaml.Unmarshal("b1: &b1\n  a: 1\n  b: 2\nb2: &b2\n  b: 20\n  c: 30\nout:\n  <<: [*b1, *b2]\n")
      #|us: yaml.UnmarshalStream("a: &x 1\n---\n<<: {b: *x}\n")
      #|v_ok: yaml.Validate("a: &x 1\n---\n<<: {b: *x}\na: 2\n", {a: int, b?: int})
      #|vp_ok: yaml.ValidatePartial("a: &x 1\n---\n<<: {a: *x}\n", {a: int, s: string})
    ),
  )
  assert_eq(
    out, "{\"u1\":{\"base\":{\"x\":1,\"y\":2},\"child\":{\"x\":1,\"y\":9}},\"u2\":{\"b1\":{\"a\":1,\"b\":2},\"b2\":{\"b\":20,\"c\":30},\"out\":{\"a\":1,\"b\":2,\"c\":30}},\"us\":[{\"a\":1},{\"b\":1}],\"v_ok\":true,\"vp_ok\":true}",
  )

  for
    bad_expr in [
      "yaml.Unmarshal(\"a: *missing\\n\")", "yaml.Unmarshal(\"a: &x\\n  b: *x\\n\")",
      "yaml.Unmarshal(\"<<: 123\\n\")", "yaml.Validate(\"a: 1\\n---\\na: \\\"bad\\\"\\n\", {a: int})",
      "yaml.ValidatePartial(\"a: 1\\n---\\na: \\\"bad\\\"\\n\", {a: int, s: string})",
    ] {
    assert_false(
      w13_eval_err("import \"encoding/yaml\"\nx: \{bad_expr}\n").is_empty(),
    )
  }
}
