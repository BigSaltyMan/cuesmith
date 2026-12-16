///|
fn wb_utf8_byte_len(s : String) -> Int64 {
  let mut total = 0L
  for ch in s {
    total += utf8_char_byte_len(ch).to_int64()
  }
  total
}

///|
test "studio v0.3.4 Batch 1C: diff_schemas_api_with_limits bounds every stage including Unicode/escape expansion" {
  let old_src =
    #|#Config: {
    #|  "服务\"路径\\配置": string
    #|  port: int
    #|  timeout: int
    #|  retries: int
    #|  region: string
    #|}
  let new_src =
    #|#Config: {
    #|  "服务\"路径\\配置": int
    #|  port: string
    #|  timeout: string
    #|  retries: string
    #|  region: string
    #|  extra_required: int
    #|}
  // 1. Default limits succeed and match exact @compat report structure & UTF-8 escaping
  let full_res = diff_schemas_api_with_limits(
    old_src,
    new_src,
    "cue",
    "cue",
    "#Config",
    @eval.EvalLimits::default(),
  )
  assert_true(full_res.contains("\"ok\":true"))
  assert_true(full_res.contains("\"breaking_count\":5"))
  assert_true(full_res.contains("服务\\\"路径\\\\配置"))
  assert_true(full_res.contains("\"text\":"))
  assert_true(full_res.contains("\"markdown\":"))
  assert_true(full_res.contains("\"sarif\":"))

  // Compute exact byte sizes of the full envelope and verify exact vs exact-1 boundary
  let full_bytes = wb_utf8_byte_len(full_res)
  let exact_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: full_bytes.to_int(),
  }
  assert_eq(
    diff_schemas_api_with_limits(
      old_src, new_src, "cue", "cue", "#Config", exact_limits,
    ),
    full_res,
  )

  // 2. Exact full_bytes - 1 fails closed at final stage with ResourceLimit
  let minus_one : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: (full_bytes - 1L).to_int(),
  }
  let res_minus_one = diff_schemas_api_with_limits(
    old_src, new_src, "cue", "cue", "#Config", minus_one,
  )
  assert_true(res_minus_one.contains("\"ok\":false"))
  assert_true(res_minus_one.contains("\"kind\":\"ResourceLimit\""))

  // 3. Stage-specific caps: changes overflow, text overflow, markdown overflow, sarif overflow
  let report = @compat.diff_schemas(old_src, new_src, options={
    ..@compat.DiffOptions::default(),
    def_name: Some("#Config"),
    old_format: Cue,
    new_format: Cue,
  }).unwrap()
  let text_len = wb_utf8_byte_len(@compat.format_text(report)).to_int()
  let md_len = wb_utf8_byte_len(@compat.format_markdown(report)).to_int()
  let sarif_len = wb_utf8_byte_len(@compat.format_sarif(report, indent=2)).to_int()

  // Measure the prefix written before each formatted field in `full_res`
  let idx_text = match full_res.find(",\"text\":") {
    Some(i) => i
    None => fail("missing text field")
  }
  let idx_md = match full_res.find(",\"markdown\":") {
    Some(i) => i
    None => fail("missing markdown field")
  }
  let idx_sarif = match full_res.find(",\"sarif\":") {
    Some(i) => i
    None => fail("missing sarif field")
  }
  let changes_prefix_bytes = wb_utf8_byte_len(
    full_res.clamped_view(start=0, end=idx_text).to_owned(),
  ).to_int()
  let before_md_bytes = wb_utf8_byte_len(
    full_res.clamped_view(start=0, end=idx_md).to_owned(),
  ).to_int()
  let before_sarif_bytes = wb_utf8_byte_len(
    full_res.clamped_view(start=0, end=idx_sarif).to_owned(),
  ).to_int()
  assert_true(text_len > 10 && md_len > 10 && sarif_len > 10)

  // Stage A: fail inside `changes` loop (returns OUTPUT_LIMIT_FALLBACK_JSON)
  let cap_changes = changes_prefix_bytes / 2
  let res_changes = diff_schemas_api_with_limits(
    old_src,
    new_src,
    "cue",
    "cue",
    "#Config",
    { ..@eval.EvalLimits::default(), max_output_bytes: cap_changes, },
  )
  assert_eq(res_changes, OUTPUT_LIMIT_FALLBACK_JSON)

  // Stage B: pass `changes`, fail inside `format_text_bounded` (rem < text_len)
  let cap_text = changes_prefix_bytes + 8 + text_len - 1
  // Stage C: pass `changes` + `text`, fail inside `format_markdown_bounded` (rem < md_len)
  let cap_md = before_md_bytes + 12 + md_len - 1
  // Stage D: pass `changes` + `text` + `markdown`, fail inside `format_sarif_bounded` (rem < sarif_len)
  let cap_sarif = before_sarif_bytes + 9 + sarif_len - 1

  for cap in [cap_text, cap_md, cap_sarif] {
    assert_true(cap < full_bytes.to_int())
    let tight : @eval.EvalLimits = {
      ..@eval.EvalLimits::default(),
      max_output_bytes: cap,
    }
    let res = diff_schemas_api_with_limits(
      old_src, new_src, "cue", "cue", "#Config", tight,
    )
    assert_true(res.contains("\"ok\":false"))
    assert_true(res.contains("\"kind\":\"ResourceLimit\""))
    assert_true(res.contains("exceeds limit"))
    assert_true(wb_utf8_byte_len(res) <= cap.to_int64())
  }
}
