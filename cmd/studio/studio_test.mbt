///|
test "eval_cue handles basic eval, -e expr, concrete check, and syntax error" {
  let ok_basic = @studio.eval_cue("a: 1\nb: a + 2\n", "", false)
  assert_true(ok_basic.contains("\"ok\":true"))
  assert_true(ok_basic.contains("b: 3"))

  let ok_expr = @studio.eval_cue("a: 10\nb: 32\n", "a + b", true)
  assert_true(ok_expr.contains("\"ok\":true"))
  assert_true(ok_expr.contains("\"output\":\"42\""))

  let fail_concrete = @studio.eval_cue("port: int\n", "", true)
  assert_true(fail_concrete.contains("\"ok\":false"))
  assert_true(fail_concrete.contains("\"kind\":\"Incomplete\""))
  assert_true(fail_concrete.contains("\"path\":[\"port\"]"))

  let fail_syntax = @studio.eval_cue("a: [1, 2\n", "", false)
  assert_true(fail_syntax.contains("\"ok\":false"))
  assert_true(fail_syntax.contains("\"kind\":\"SyntaxError\""))
  assert_true(fail_syntax.contains("\"line\":"))
}

///|
test "vet_data supports json, yaml, cue, def_name, and rejects invalid formats" {
  let schema =
    #|#Server: {
    #|  host: string
    #|  port: int & >=1 & <=65535
    #|}
    #|server: #Server
  let ok_json = @studio.vet_data(
    schema, "{\"server\":{\"host\":\"127.0.0.1\",\"port\":8080}}", "json", "",
  )
  assert_true(ok_json.contains("\"ok\":true"))
  assert_true(ok_json.contains("\"cue\":"))
  assert_true(ok_json.contains("\"json\":"))

  let fail_json = @studio.vet_data(
    schema, "{\"server\":{\"host\":\"127.0.0.1\",\"port\":99999}}", "JSON", "",
  )
  assert_true(fail_json.contains("\"ok\":false"))
  assert_true(fail_json.contains("\"path\":[\"server\",\"port\"]"))
  assert_true(fail_json.contains("\"kind\":\"BoundsConflict\""))

  let ok_yaml = @studio.vet_data(
    schema, "server:\n  host: api.internal\n  port: 443\n", "yaml", "",
  )
  assert_true(ok_yaml.contains("\"ok\":true"))

  let ok_def = @studio.vet_data(
    schema, "{\"host\":\"localhost\",\"port\":3000}", "json", "#Server",
  )
  assert_true(ok_def.contains("\"ok\":true"))

  let ok_cue = @studio.vet_data(
    schema, "server: { host: \"cue.local\", port: 8443 }", "cue", "",
  )
  assert_true(ok_cue.contains("\"ok\":true"))

  let bad_fmt = @studio.vet_data(schema, "{}", "toml", "")
  assert_true(bad_fmt.contains("\"ok\":false"))
  assert_true(bad_fmt.contains("\"kind\":\"InvalidArg\""))
}

///|
test "export_cue exports json, yaml, cue and validates format/indent" {
  let src = "env: \"prod\"\nreplicas: int | *3\n"
  let j = @studio.export_cue(src, "json", 2)
  assert_true(j.contains("\"ok\":true"))
  assert_true(j.contains("replicas"))
  assert_true(j.contains("3"))

  let y = @studio.export_cue(src, "yaml", 2)
  assert_true(y.contains("\"ok\":true"))
  assert_true(y.contains("env: prod"))

  let c = @studio.export_cue(src, "cue", 0)
  assert_true(c.contains("\"ok\":true"))
  assert_true(c.contains("replicas: 3"))

  let bad_fmt = @studio.export_cue(src, "xml", 2)
  assert_true(bad_fmt.contains("\"ok\":false"))
  assert_true(bad_fmt.contains("\"kind\":\"InvalidArg\""))

  let bad_indent = @studio.export_cue(src, "json", -1)
  assert_true(bad_indent.contains("\"ok\":false"))
  assert_true(bad_indent.contains("\"kind\":\"InvalidArg\""))
}

///|
test "format_cue preserves comments and enforces source size limit" {
  let raw = "// header\na:1 // inline\nb:   2\n"
  let formatted = @studio.format_cue(raw)
  assert_true(formatted.contains("\"ok\":true"))
  assert_true(formatted.contains("// header"))
  assert_true(formatted.contains("// inline"))
  assert_true(formatted.contains("a: 1"))

  let bad = @studio.format_cue("a: {")
  assert_true(bad.contains("\"ok\":false"))
  assert_true(bad.contains("\"kind\":\"SyntaxError\""))

  let sb = StringBuilder()
  sb.write_string("a: \"")
  for _ in 0..<1_050_000 {
    sb.write_char('x')
  }
  sb.write_char('"')
  let too_big = @studio.format_cue(sb.to_string())
  assert_true(too_big.contains("\"ok\":false"))
  assert_true(too_big.contains("\"kind\":\"ResourceLimit\""))
}

///|
test "inspect_lattice covers all 5 states, conflicts, independent imports/lets, and cross-file refs" {
  // 1. All 5 states: absent, top, constraint, concrete, conflict
  let left1 =
    #|import "strings"
    #|let localVal = "from-left"
    #|onlyLeft: localVal
    #|anyField: _
    #|server: {
    #|  host: string & strings.MinRunes(3)
    #|  port: int & >=1 & <=65535
    #|  mode: "http" | "https"
    #|  conflictField: 80
    #|}
  let right1 =
    #|let localVal = "from-right"
    #|onlyRight: localVal
    #|anyField: 42
    #|server: {
    #|  host: "api.local"
    #|  port: 8080
    #|  conflictField: 443
    #|}
  let res1 = @studio.inspect_lattice(left1, right1)
  assert_true(res1.contains("\"ok\":true"))
  assert_true(res1.contains("\"unified_ok\":false"))
  assert_true(res1.contains("\"left_state\":\"absent\""))
  assert_true(res1.contains("\"right_state\":\"absent\""))
  assert_true(res1.contains("\"left_state\":\"top\""))
  assert_true(res1.contains("\"left_state\":\"constraint\""))
  assert_true(res1.contains("\"unified_state\":\"concrete\""))
  assert_true(res1.contains("\"unified_state\":\"conflict\""))
  assert_true(res1.contains("\"path\":[\"server\",\"conflictField\"]"))
  assert_true(res1.contains("from-left"))
  assert_true(res1.contains("from-right"))

  // 2. Cross-file reference: right fails alone (UndefinedRef), merged A & B succeeds!
  let left2 =
    #|basePort: 8000
    #|server: port: int & >=1 & <=65535
  let right2 =
    #|server: port: basePort + 80
  let res2 = @studio.inspect_lattice(left2, right2)
  assert_true(res2.contains("\"ok\":true"))
  assert_true(res2.contains("\"unified_ok\":true"))
  assert_true(res2.contains("\"kind\":\"UndefinedRef\""))
  assert_true(res2.contains("\"path\":[\"server\",\"port\"]"))
  assert_true(res2.contains("\"unified\":\"8080\""))
  assert_true(res2.contains("\"converged\":true"))
}

///|
test "import_json_schema_api and export_json_schema_api round-trip and fail-closed" {
  let schema_json =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["name", "port"],
    #|  "properties": {
    #|    "name": { "type": "string", "minLength": 2 },
    #|    "port": { "type": "integer", "minimum": 1, "maximum": 65535 }
    #|  }
    #|}
  let imported = @studio.import_json_schema_api(schema_json, "#App")
  assert_true(imported.contains("\"ok\":true"))
  assert_true(imported.contains("#App:"))

  let cue_def =
    #|#App: {
    #|  name: string
    #|  port: int & >=1 & <=65535
    #|}
  let exported = @studio.export_json_schema_api(cue_def, "#App")
  assert_true(exported.contains("\"ok\":true"))
  assert_true(exported.contains("2020-12"))

  let fail_bytes = @studio.export_json_schema_api(
    "#Raw: { data: bytes }", "#Raw",
  )
  assert_true(fail_bytes.contains("\"ok\":false"))
}

///|
test "stress_preset triggers guardrails for all 4 presets and rejects unknown" {
  let p1 = @studio.stress_preset("disjunction_bomb")
  assert_true(p1.contains("\"ok\":false"))
  assert_true(p1.contains("\"guardrail_triggered\":true"))
  assert_true(p1.contains("\"kind\":\"ResourceLimit\""))

  let p2 = @studio.stress_preset("cycle_loop")
  assert_true(p2.contains("\"ok\":false"))
  assert_true(p2.contains("\"guardrail_triggered\":true"))
  assert_true(p2.contains("\"kind\":\"CycleError\""))

  let p3 = @studio.stress_preset("deep_nesting")
  assert_true(p3.contains("\"ok\":false"))
  assert_true(p3.contains("\"guardrail_triggered\":true"))
  assert_true(
    p3.contains("\"kind\":\"SyntaxError\"") ||
    p3.contains("\"kind\":\"ResourceLimit\""),
  )

  let p4 = @studio.stress_preset("regex_redos")
  assert_true(p4.contains("\"ok\":false"))
  assert_true(p4.contains("\"guardrail_triggered\":true"))
  assert_true(p4.contains("\"kind\":\"RegexConflict\""))

  let unknown = @studio.stress_preset("nonexistent")
  assert_true(unknown.contains("\"ok\":false"))
  assert_true(unknown.contains("\"guardrail_triggered\":false"))
  assert_true(unknown.contains("\"kind\":\"InvalidArg\""))

  // Follow-up valid eval succeeds cleanly after stress tests
  let follow_up = @studio.eval_cue("ok: true", "", true)
  assert_true(follow_up.contains("\"ok\":true"))
}

///|
test "max_source_bytes enforced upfront across all raw input parameters" {
  let sb_a = StringBuilder()
  sb_a.write_char('#')
  for _ in 0..<1_050_000 {
    sb_a.write_char('a')
  }
  let huge_def = sb_a.to_string()

  let sb_ws = StringBuilder()
  sb_ws.write_char('a')
  for _ in 0..<1_050_000 {
    sb_ws.write_char(' ')
  }
  let huge_expr = sb_ws.to_string()

  let r_eval = @studio.eval_cue("a: 1", huge_expr, true)
  assert_true(r_eval.contains("\"ok\":false"))
  assert_true(r_eval.contains("\"kind\":\"ResourceLimit\""))

  let r_imp = @studio.import_json_schema_api("{\"type\":\"integer\"}", huge_def)
  assert_true(r_imp.contains("\"ok\":false"))
  assert_true(r_imp.contains("\"kind\":\"ResourceLimit\""))

  let r_exp_schema = @studio.export_json_schema_api("#A: { a: int }", huge_def)
  assert_true(r_exp_schema.contains("\"ok\":false"))
  assert_true(r_exp_schema.contains("\"kind\":\"ResourceLimit\""))

  let r_vet_def = @studio.vet_data("a: 1", "{}", "json", huge_def)
  assert_true(r_vet_def.contains("\"ok\":false"))
  assert_true(r_vet_def.contains("\"kind\":\"ResourceLimit\""))

  let r_vet_fmt = @studio.vet_data("a: 1", "{}", huge_def, "")
  assert_true(r_vet_fmt.contains("\"ok\":false"))
  assert_true(r_vet_fmt.contains("\"kind\":\"ResourceLimit\""))

  let r_exp_fmt = @studio.export_cue("a: 1", huge_def, 2)
  assert_true(r_exp_fmt.contains("\"ok\":false"))
  assert_true(r_exp_fmt.contains("\"kind\":\"ResourceLimit\""))

  let r_stress = @studio.stress_preset(huge_def)
  assert_true(r_stress.contains("\"ok\":false"))
  assert_true(r_stress.contains("\"guardrail_triggered\":false"))
  assert_true(r_stress.contains("\"kind\":\"ResourceLimit\""))
  assert_true(r_stress.length() < 4096)
}

///|
test "BoundedJsonWriter enforces max_output_bytes on error responses and 750k NUL stress_preset" {
  // 1. 750,000 NUL bytes (< max_source_bytes) passed to stress_preset must NOT
  //    expand into a 9 MB JSON error response.
  let sb_nul = StringBuilder()
  for _ in 0..<750_000 {
    sb_nul.write_char('\u{00}')
  }
  let nul_750k = sb_nul.to_string()
  let r_nul_stress = @studio.stress_preset(nul_750k)
  assert_true(r_nul_stress.contains("\"ok\":false"))
  assert_true(r_nul_stress.length() < 4096)
  assert_true(
    r_nul_stress.contains("\"kind\":\"InvalidArg\"") ||
    r_nul_stress.contains("\"kind\":\"ResourceLimit\""),
  )

  // 2. Same for unknown data_format / out_format with 750,000 NUL bytes.
  let r_nul_vet = @studio.vet_data("a: 1", "{}", nul_750k, "")
  assert_true(r_nul_vet.contains("\"ok\":false"))
  assert_true(r_nul_vet.length() < 4096)

  let r_nul_exp = @studio.export_cue("a: 1", nul_750k, 2)
  assert_true(r_nul_exp.contains("\"ok\":false"))
  assert_true(r_nul_exp.length() < 4096)

  // 3. End-to-end error envelope exceeding default 4 MiB max_output_bytes must
  //    short-circuit and return the exact fixed ResourceLimit fallback JSON.
  let big_lit = StringBuilder()
  for _ in 0..<20_000 {
    big_lit.write_char('a')
  }
  let big_str = big_lit.to_string()
  let src = StringBuilder()
  src.write_string("s: \"")
  src.write_string(big_str)
  src.write_string("\"\n")
  for i in 0..<260 {
    src.write_string("f\{i}: s & \"x\{i}\"\n")
  }
  let r_err_overflow = @studio.eval_cue(src.to_string(), "", false)
  assert_eq(
    r_err_overflow, "{\"ok\":false,\"errors\":[{\"path\":[],\"kind\":\"ResourceLimit\",\"message\":\"output size exceeds limit\"}]}",
  )
}

///|
test "inspect_lattice collapsed unified struct does not inherit single-side UndefinedRef or duplicate paths" {
  let left = "x: y\nbad: 1\n"
  let right = "y: 2\nbad: 3\n"
  let res = @studio.inspect_lattice(left, right)
  assert_true(res.contains("\"ok\":true"))
  assert_true(res.contains("\"unified_ok\":false"))
  // Merged conflict is ONLY on ["bad"], never duplicated as ["x","x"].
  assert_true(!res.contains("[\"x\",\"x\"]"))
  assert_true(res.contains("\"path\":[\"bad\"]"))
  assert_true(res.contains("\"kind\":\"ValueConflict\""))
  // Row for ["x"] must NOT be marked unified_state:"conflict" or carry UndefinedRef.
  assert_true(
    res.contains(
      "{\"path\":[\"x\"],\"left\":\"_|_\",\"right\":\"\",\"unified\":\"(unavailable due to conflict)\",\"left_state\":\"conflict\",\"right_state\":\"absent\",\"unified_state\":\"constraint\",\"converged\":false,\"errors\":[]}",
    ),
  )
  // Top-level unified_errors only blames ["bad"], not ["x"].
  assert_true(
    res.contains(
      "\"unified_errors\":[{\"path\":[\"bad\"],\"kind\":\"ValueConflict\"",
    ),
  )
}

///|
test "inspect_lattice indexes fixed and open list elements on element conflicts" {
  // Fixed list conflict: [1, 2] vs [1, 3] at ["x", "1"]
  let res_fixed = @studio.inspect_lattice("x: [1, 2]\n", "x: [1, 3]\n")
  assert_true(res_fixed.contains("\"ok\":true"))
  assert_true(res_fixed.contains("\"unified_ok\":false"))
  assert_true(
    res_fixed.contains(
      "{\"path\":[\"x\",\"1\"],\"left\":\"2\",\"right\":\"3\",\"unified\":\"_|_\",\"left_state\":\"concrete\",\"right_state\":\"concrete\",\"unified_state\":\"conflict\",\"converged\":false,\"errors\":[",
    ),
  )

  // Open list tail conflict: [...int] vs [1, "bad"] at ["x", "1"]
  let res_open = @studio.inspect_lattice("x: [...int]\n", "x: [1, \"bad\"]\n")
  assert_true(res_open.contains("\"ok\":true"))
  assert_true(res_open.contains("\"unified_ok\":false"))
  assert_true(
    res_open.contains(
      "{\"path\":[\"x\",\"1\"],\"left\":\"int\",\"right\":\"\\\"bad\\\"\",\"unified\":\"_|_\",\"left_state\":\"constraint\",\"right_state\":\"concrete\",\"unified_state\":\"conflict\",\"converged\":false,\"errors\":[",
    ),
  )
}

///|
test "inspect_lattice does not classify optional Bottom field as parent struct conflict" {
  let res = @studio.inspect_lattice("a: { x?: _|_ }\n", "a: 42\n")
  assert_true(res.contains("\"ok\":true"))
  assert_true(res.contains("\"unified_ok\":false"))
  assert_true(res.contains("\"path\":[\"a\"]"))
  assert_true(res.contains("\"left_state\":\"constraint\""))
  assert_true(!res.contains("\"left_state\":\"conflict\""))
  assert_true(res.contains("\"right_state\":\"concrete\""))
  assert_true(res.contains("\"unified_state\":\"conflict\""))
}

///|
test "format_cue rejects deeply nested parens and long binary chains cleanly" {
  // Deeply nested parens: a: (((...1...)))
  let sb_parens = StringBuilder()
  sb_parens.write_string("a: ")
  for _ in 0..<200 {
    sb_parens.write_char('(')
  }
  sb_parens.write_char('1')
  for _ in 0..<200 {
    sb_parens.write_char(')')
  }
  let res_parens = @studio.format_cue(sb_parens.to_string())
  assert_true(res_parens.contains("\"ok\":false"))
  assert_true(
    res_parens.contains("\"kind\":\"SyntaxError\"") ||
    res_parens.contains("\"kind\":\"ResourceLimit\""),
  )

  // Long 300-term binary '+' chain: a: 1 + 1 + ... + 1
  let sb_chain = StringBuilder()
  sb_chain.write_string("a: 1")
  for _ in 0..<300 {
    sb_chain.write_string(" + 1")
  }
  let res_chain = @studio.format_cue(sb_chain.to_string())
  assert_true(res_chain.contains("\"ok\":false"))
  assert_true(
    res_chain.contains("\"kind\":\"SyntaxError\"") ||
    res_chain.contains("\"kind\":\"ResourceLimit\""),
  )
}

///|
test "format_cue aborts immediately on nested unindented short comments exceeding max_output_bytes" {
  // Default 4 MiB max_output_bytes: 50 nested structs (AST depth ~102 <= 128) +
  // 100,000 unindented `//\n` comments (~300 KB source < 1 MiB, ~5.3 MiB indented).
  let big_sb = StringBuilder()
  for _ in 0..<50 {
    big_sb.write_string("a:{\n")
  }
  for _ in 0..<100_000 {
    big_sb.write_string("//\n")
  }
  for _ in 0..<50 {
    big_sb.write_string("}\n")
  }
  let res_big = @studio.format_cue(big_sb.to_string())
  assert_true(res_big.contains("\"ok\":false"))
  assert_true(res_big.contains("\"kind\":\"ResourceLimit\""))
  assert_true(res_big.contains("output size"))
}

///|
test "inspect_lattice classifies open list tail literal as constraint rather than concrete" {
  // Left `a: [...1]` allows `[]`, so element 0 is a tail constraint, NEVER concrete!
  let res = @studio.inspect_lattice("a: [...1]\n", "a: [2]\n")
  assert_true(res.contains("\"ok\":true"))
  assert_true(res.contains("\"unified_ok\":false"))
  assert_true(
    res.contains(
      "{\"path\":[\"a\",\"0\"],\"left\":\"1\",\"right\":\"2\",\"unified\":\"_|_\",\"left_state\":\"constraint\",\"right_state\":\"concrete\",\"unified_state\":\"conflict\",\"converged\":false,\"errors\":[",
    ),
  )
  assert_true(!res.contains("\"left_state\":\"concrete\""))

  // Nested struct inside open list tail also remains a tail constraint
  let res_nested = @studio.inspect_lattice("a: [...{x: 1}]\n", "a: [{x: 2}]\n")
  assert_true(res_nested.contains("\"ok\":true"))
  assert_true(res_nested.contains("\"unified_ok\":false"))
  assert_true(
    res_nested.contains(
      "{\"path\":[\"a\",\"0\",\"x\"],\"left\":\"1\",\"right\":\"2\",\"unified\":\"_|_\",\"left_state\":\"constraint\",\"right_state\":\"concrete\",\"unified_state\":\"conflict\",\"converged\":false,\"errors\":[",
    ),
  )
}

///|
test "inspect_lattice handles long common prefix with many leaf errors cleanly" {
  let key_sb = StringBuilder()
  for _ in 0..<10_000 {
    key_sb.write_char('k')
  }
  let long_key = key_sb.to_string()

  // 1. Within output byte budget: 30 leaf conflicts under one 10 KB shared prefix
  let left_ok = StringBuilder()
  let right_ok = StringBuilder()
  left_ok.write_string("\"" + long_key + "\": {\n")
  right_ok.write_string("\"" + long_key + "\": {\n")
  for i in 0..<30 {
    left_ok.write_string("  f\{i}: 1\n")
    right_ok.write_string("  f\{i}: 2\n")
  }
  left_ok.write_string("}\n")
  right_ok.write_string("}\n")
  let res_ok = @studio.inspect_lattice(
    left_ok.to_string(),
    right_ok.to_string(),
  )
  assert_true(res_ok.contains("\"ok\":true"))
  assert_true(res_ok.contains("\"unified_ok\":false"))
  assert_true(res_ok.contains("\"f29\"]"))

  // 2. Exceeding 4 MiB output byte budget: 150 leaf conflicts under 30 KB prefix
  //    aborts incrementally during row building with ResourceLimit without
  //    prefix-copying blowup inside ErrorPathIndex.
  let big_key_sb = StringBuilder()
  for _ in 0..<30_000 {
    big_key_sb.write_char('p')
  }
  let big_key = big_key_sb.to_string()
  let left_big = StringBuilder()
  let right_big = StringBuilder()
  left_big.write_string("\"" + big_key + "\": {\n")
  right_big.write_string("\"" + big_key + "\": {\n")
  for i in 0..<150 {
    left_big.write_string("  f\{i}: 1\n")
    right_big.write_string("  f\{i}: 2\n")
  }
  left_big.write_string("}\n")
  right_big.write_string("}\n")
  let res_big = @studio.inspect_lattice(
    left_big.to_string(),
    right_big.to_string(),
  )
  assert_true(res_big.contains("\"ok\":false"))
  assert_true(res_big.contains("\"kind\":\"ResourceLimit\""))
}

///|
test "preset_matches_expected_guardrail rejects non-depth SyntaxError containing maximum or depth" {
  assert_true(
    !@studio.preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(SyntaxError, "unexpected token maximum"),
    ]),
  )
  assert_true(
    !@studio.preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(SyntaxError, "1:5: expected ':', found 'depth'"),
    ]),
  )
  assert_true(
    @studio.preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(
        SyntaxError,
        "1:129: maximum nesting depth (128) exceeded",
      ),
    ]),
  )
  assert_true(
    @studio.preset_matches_expected_guardrail("deep_nesting", [
      @eval.CueError::new(
        ResourceLimit,
        "maximum evaluation depth (129) exceeds limit (128)",
      ),
    ]),
  )
}
