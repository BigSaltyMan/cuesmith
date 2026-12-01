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
