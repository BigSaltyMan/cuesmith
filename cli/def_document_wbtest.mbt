///|
fn def_test_file(source : String) -> @syntax.File {
  match @syntax.parse_file(source) {
    Ok(file) => file
    Err(e) => abort(e.message())
  }
}

///|
fn def_test_render(
  source : String,
  limits : @eval.EvalLimits,
) -> (Result[String, Array[@eval.CueError]], Int32) {
  let file = def_test_file(source)
  let session = @eval.SchemaSession::from_file(
    file,
    @builtins.default_eval_config(limits~),
  )
  let result = match session.validate_schema() {
    Err(errs) => Err(errs)
    Ok(checked) =>
      render_definition_document(
        { files: [file], deps: [], tags: Map([]), },
        checked,
      )
  }
  (result, session.budget().current_depth())
}

///|
test "document declaration intent ends at the lexical root; value-expression output is independent" {
  let text = "#T: {inside: {n: int}}\n"
  let file = def_test_file(text)
  let session = @eval.SchemaSession::from_file(
    file,
    @builtins.default_eval_config(),
  )
  let checked = session.validate_schema().unwrap()
  let d = render_definition_document(
    { files: [file], deps: [], tags: Map([]), },
    checked,
  ).unwrap()
  assert_true(d.has_prefix("#T: {"))
  assert_true(d.contains("inside: {"))
  let expr = @codec.format_value_with_budget(checked.value(), checked.budget()).unwrap()
  assert_true(expr.has_prefix("{"))
  let embedded = def_test_render("{#T: int}\n", @eval.EvalLimits::default()).0.unwrap()
  assert_true(embedded.has_prefix("{"))
}

///|
test "document output is capped in UTF-8 bytes including LF, with no leaked depth" {
  let text = "\"街\": \"雪\"\n"
  let limits = @eval.EvalLimits::default()
  let result = def_test_render(text, limits).0.unwrap()
  assert_eq(result, text)
  let n = 13 // UTF-8 bytes, including quotes and LF
  assert_eq(
    def_test_render(text, { ..limits, max_output_bytes: n, }).0.unwrap(),
    text,
  )
  let (too_small, depth) = def_test_render(text, {
    ..limits,
    max_output_bytes: n - 1,
  })
  assert_true(too_small is Err(_))
  assert_eq(depth, 0)
  assert_eq(def_test_render(text, limits).0.unwrap(), text)
}

///|
test "failed traversal unwinds the shared rendering budget before next render" {
  let shared = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_depth: 3,
  })
  let cfg = @builtins.default_eval_config()
  let baseline = def_test_file("x: 1")
  let checked = @eval.SchemaSession::from_file(baseline, cfg, budget=shared)
  let deep = def_test_file("x: {a: {b: {c: {d: 1}}}}")
  let fail = render_definition_document(
    { files: [deep], deps: [], tags: Map([]), },
    checked,
  )
  assert_true(fail is Err(_))
  assert_eq(shared.current_depth(), 0)
  let ok = render_definition_document(
    { files: [baseline], deps: [], tags: Map([]), },
    checked,
  )
  assert_eq(ok.unwrap(), "x: 1\n")
  assert_eq(shared.current_depth(), 0)
}

///|
test "absolute predeclared registry distinguishes values, callees and unimplemented names" {
  let names = [
    "string", "bytes", "bool", "number", "int", "float", "uint", "rune", "int8",
    "int16", "int32", "int64", "int128", "uint8", "uint16", "uint32", "uint64", "uint128",
    "float32", "float64",
  ]
  for n in names {
    assert_true(@eval.definition_document_predeclared(n, callee=false))
    assert_false(@eval.definition_document_predeclared(n, callee=true))
  }
  for n in ["close", "len", "and", "or", "div", "mod", "quo", "rem", "matchN"] {
    assert_true(@eval.definition_document_predeclared(n, callee=true))
    assert_false(@eval.definition_document_predeclared(n, callee=false))
  }
  for n in ["_", "null", "true", "false", "zero", "__int", "__unknown"] {
    assert_false(@eval.definition_document_predeclared(n, callee=false))
    assert_false(@eval.definition_document_predeclared(n, callee=true))
  }
}

///|
test "absolute spellings survive another def without sealing original root free name" {
  let text = "string: 5\n#T: {a: __string, b: string}\n"
  let output = def_test_render(text, @eval.EvalLimits::default()).0.unwrap()
  assert_true(output.contains("a: __string"))
  assert_true(output.contains("b: string"))
  assert_eq(
    def_test_render(output, @eval.EvalLimits::default()).0.unwrap(),
    output,
  )
}
