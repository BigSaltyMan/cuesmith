///|
fn count_total_scope_entries(scopes : Array[LocalDefScope]) -> Int32 {
  let mut total = 0
  for sc in scopes {
    total += sc.shadowed_defs.length() +
      sc.enclosing_locals.length() +
      sc.defs.length()
  }
  total
}

///|
test "wide struct exporter scope arena stays strictly O(N) without parent map copies" {
  // 1. N=400 empty child structs (`f0: {}` .. `f399: {}`):
  //    child scopes have zero new bindings so they reuse parent_scope directly!
  let n_empty = 400
  let buf1 = StringBuilder()
  buf1.write_string("#R: {\n")
  for i in 0..<n_empty {
    buf1.write_string("  f\{i}: {}\n")
  }
  buf1.write_string("}\n")
  let file1 = match @syntax.parse_file(buf1.to_string()) {
    Ok(f) => f
    Err(e) => fail("unexpected parse error for #R: \{e.message()}")
  }
  let files1 = [file1]
  let cfg : @eval.EvalConfig = {
    ..@eval.EvalConfig::default(),
    limits: { ..@eval.EvalLimits::default(), max_output_bytes: 256 * 1024, },
  }
  let root_val1 = @eval.eval_files_with_config(files1, cfg)
  let top_info1 = collect_top_level_ast_info(files1)
  let budget1 = @eval.EvalBudget::new(cfg.limits)
  let exporter1 = SchemaExporter::new(
    files1, cfg, budget1, root_val1, top_info1,
  )
  let r_val1 = exporter1.root_defs_val.get("#R").unwrap()
  let r_ast1 = top_info1.defs.get("#R").unwrap()[0]
  let _ = match r_val1 {
    Struct(s) =>
      exporter1.export_struct(s, Some(r_ast1), [], exporter1.scopes[0])
    _ => fail("expected Struct for #R")
  }
  let total_entries1 = count_total_scope_entries(exporter1.scopes)
  // Under O(N^2) copying, 400 empty children would hold >= 160,000 entries.
  // With parent-linked delta scopes, only the root `#R` scope records its 400 locals.
  assert_true(exporter1.scopes.length() <= 4)
  assert_true(total_entries1 <= 3 * n_empty)

  // 2. N=300 non-empty child structs (`f0: { #L: int, v: #L }` .. `f299: ...`):
  //    each child scope stores ONLY its own local `#L` & `v` delta entries, never its
  //    parent's 300 sibling field names.
  let n_local = 300
  let buf2 = StringBuilder()
  buf2.write_string("#W: {\n")
  for i in 0..<n_local {
    buf2.write_string("  f\{i}: { #L: int, v: #L }\n")
  }
  buf2.write_string("}\n")
  let file2 = match @syntax.parse_file(buf2.to_string()) {
    Ok(f) => f
    Err(e) => fail("unexpected parse error for #W: \{e.message()}")
  }
  let files2 = [file2]
  let root_val2 = @eval.eval_files_with_config(files2, cfg)
  let top_info2 = collect_top_level_ast_info(files2)
  let budget2 = @eval.EvalBudget::new(cfg.limits)
  let exporter2 = SchemaExporter::new(
    files2, cfg, budget2, root_val2, top_info2,
  )
  let w_val2 = exporter2.root_defs_val.get("#W").unwrap()
  let w_ast2 = top_info2.defs.get("#W").unwrap()[0]
  let _ = match w_val2 {
    Struct(s) =>
      exporter2.export_struct(s, Some(w_ast2), [], exporter2.scopes[0])
    _ => fail("expected Struct for #W")
  }
  let total_entries2 = count_total_scope_entries(exporter2.scopes)
  // Under O(N^2) copying, 300 children x 300 parent names = >= 90,000 entries.
  // With parent-linked delta scopes, total entries stay strictly linear (~10 * N).
  assert_true(total_entries2 <= 12 * n_local)
}

///|
test "RFC 3986 URI parsing, resolution, and plain-name anchor validators" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let dummy_span : @syntax.Span = {
    start: @syntax.Position::{ offset: 0, line: 1, column: 1, },
    end: @syntax.Position::{ offset: 0, line: 1, column: 1, },
  }
  fn resolve_str(base_str : String, rel : String) -> String raise SchemaError {
    let base = parse_uri_ref(base_str, [], dummy_span, budget)
    let resolved = resolve_uri_reference(base, rel, [], dummy_span, budget)
    let no_frag = recompose_uri_without_fragment(resolved)
    match resolved.fragment {
      Some(f) => "\{no_frag}#\{f}"
      None => no_frag
    }
  }

  assert_eq(
    resolve_str("http://localhost:1234/draft2020-12/root", "nested.json#foo"),
    "http://localhost:1234/draft2020-12/nested.json#foo",
  )
  assert_eq(
    resolve_str("https://example.com/a/b/c.json", "./../d.json#/$defs/x"),
    "https://example.com/a/d.json#/$defs/x",
  )
  assert_eq(
    resolve_str("http://example.com/ref/absref.json", "/absref/foobar.json"),
    "http://example.com/absref/foobar.json",
  )
  assert_eq(
    resolve_str("http://example.com", "child.json"),
    "http://example.com/child.json",
  )
  assert_eq(
    resolve_str("urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed", "#something"),
    "urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed#something",
  )
  assert_eq(
    resolve_str("urn:example:foo?+CCResolve:cc=uk", "#/$defs/bar"),
    "urn:example:foo?+CCResolve:cc=uk#/$defs/bar",
  )
  assert_eq(
    resolve_str("file:///c:/folder/file.json", "#/$defs/foo"),
    "file:///c:/folder/file.json#/$defs/foo",
  )
  assert_eq(resolve_str("", "sub.json#a"), "sub.json#a")

  // Plain-name anchor validators
  assert_true(is_valid_2020_plain_anchor("_foo.bar-1"))
  assert_false(is_valid_2020_plain_anchor(""))
  assert_false(is_valid_2020_plain_anchor("1abc"))
  assert_false(is_valid_2020_plain_anchor("foo:bar"))
  assert_false(is_valid_2020_plain_anchor("foo/bar"))

  assert_true(is_valid_draft07_plain_anchor("foo:bar.baz-1_2"))
  assert_false(is_valid_draft07_plain_anchor(""))
  assert_false(is_valid_draft07_plain_anchor("_foo"))
  assert_false(is_valid_draft07_plain_anchor("1abc"))
  assert_false(is_valid_draft07_plain_anchor("foo/bar"))
}

///|
test "direct JSON Schema evaluator numeric comparison, multipleOf, and annotation merging" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  fn jnum(raw : String) -> JsonNumber {
    match parse_decimal_string_norm(raw) {
      Ok((negative, sig_digits, exp10)) => { raw, negative, sig_digits, exp10, }
      Err(_) => { raw, negative: false, sig_digits: "", exp10: 0, }
    }
  }

  // Exact bignum / high-precision decimal comparisons
  assert_eq(compare_json_numbers(jnum("0"), jnum("-0.0")), 0)
  assert_eq(compare_json_numbers(jnum("1.5"), jnum("1.50")), 0)
  assert_true(compare_json_numbers(jnum("1.49"), jnum("1.5")) < 0)
  assert_true(
    compare_json_numbers(
      jnum("972783798187987123879878123.18878137"),
      jnum("972783798187987123879878123.188781371"),
    ) <
    0,
  )
  assert_true(
    compare_json_numbers(
      jnum("-972783798187987123879878123.188781371"),
      jnum("-972783798187987123879878123.18878137"),
    ) <
    0,
  )

  // Exact decimal multipleOf including 1e308
  assert_true(is_json_number_multiple_of(jnum("1e308"), jnum("0.5"), budget))
  assert_true(
    is_json_number_multiple_of(jnum("0.0075"), jnum("0.0001"), budget),
  )
  assert_false(is_json_number_multiple_of(jnum("0.35"), jnum("0.1"), budget))

  // Annotation merge semantics
  let a = EvalAnnotations::empty()
  a.eval_props["foo"] = true
  a.eval_items[0] = true
  let b = EvalAnnotations::empty()
  b.eval_props["bar"] = true
  b.all_items = true
  a.merge(b)
  assert_true(a.eval_props.contains("foo"))
  assert_true(a.eval_props.contains("bar"))
  assert_false(a.all_props)
  assert_true(a.eval_items.contains(0))
  assert_true(a.all_items)
}
