///|
/// Independent legacy linear-scan reference implementation of risk attachment,
/// kept solely inside white-box tests to prove bit-for-bit semantic equivalence
/// of the indexed `attach_binding_risks` implementation across edge cases and
/// large synthetic graphs.
fn legacy_attach_binding_risks_ref(idx : BindingIndex) -> Unit {
  for bi in 0..<idx.bindings.length() {
    let b = idx.bindings[bi]
    if idx.canonical_bid(bi) != bi || b.unsafe_reason is Some(_) {
      continue
    }
    if b.kind == BPackageField || b.kind == BStructField {
      let fam = collect_scope_inheritance_family(idx, b.scope_id)
      let mut tainted = false
      for fam_sc_id in fam {
        let fsc = idx.scopes[fam_sc_id]
        if fsc.string_fields.contains(b.name) {
          idx.mark_unsafe(
            bi,
            "cannot safely rename field '\{b.name}' merged with quoted string label",
          )
          tainted = true
          break
        }
        if fsc.has_dynamic_label {
          idx.mark_unsafe(
            bi,
            "cannot safely rename field '\{b.name}' in struct with dynamic field labels",
          )
          tainted = true
          break
        }
      }
      if tainted {
        continue
      }
      for risk in idx.risks {
        let name_matches = match risk.target_field_name {
          Some(tn) => tn == b.name
          None => true
        }
        let scope_matches = match risk.target_scope {
          Some(ts) => fam.contains(ts)
          None => true
        }
        if name_matches && scope_matches {
          idx.mark_unsafe(bi, risk.unsafe_reason)
          break
        }
      }
    }
  }
}

///|
fn assert_risk_attachment_matches_legacy(
  build : () -> BindingIndex,
) -> BindingIndex raise {
  let idx_opt = build()
  let idx_ref = build()
  attach_binding_risks(idx_opt)
  legacy_attach_binding_risks_ref(idx_ref)
  assert_eq(idx_opt.bindings.length(), idx_ref.bindings.length())
  for bi in 0..<idx_opt.bindings.length() {
    assert_eq(
      idx_opt.bindings[bi].unsafe_reason,
      idx_ref.bindings[bi].unsafe_reason,
    )
  }
  idx_opt
}

///|
test "wb: attach_binding_risks matches legacy on string/dynamic priority, 4 buckets, redirects, and pre-existing reasons" {
  let idx = assert_risk_attachment_matches_legacy(fn() {
    let idx = BindingIndex::new()
    // Scope topology:
    // sc_anc (0) <- sc_mid (1) <- sc_child (2)
    // sc_sibling (3) is also a child of sc_anc (0), testing sibling isolation.
    // sc_same (4) has BOTH string_fields["both"] and has_dynamic_label = true.
    // sc_dyn_before_str_root (5) -> anc sc_dyn_before_str_anc (6):
    //   pos 0 (sc 5) has dynamic label, pos 1 (sc 6) has string_fields["late_str"].
    // sc_str_before_dyn_root (7) -> anc sc_str_before_dyn_anc (8):
    //   pos 0 (sc 7) has string_fields["early_str"], pos 1 (sc 8) has dynamic label.
    // sc_clean (9) has no dynamic/string taint.
    let sc_anc = idx.add_scope(None, None)
    let sc_mid = idx.add_scope(None, None)
    let sc_child = idx.add_scope(None, None)
    let sc_sibling = idx.add_scope(None, None)
    let sc_same = idx.add_scope(None, None)
    let sc_dyn_first = idx.add_scope(None, None)
    let sc_str_second = idx.add_scope(None, None)
    let sc_str_first = idx.add_scope(None, None)
    let sc_dyn_second = idx.add_scope(None, None)
    let sc_clean = idx.add_scope(None, None)

    idx.scopes[sc_mid].anc_scopes.push(sc_anc)
    idx.scopes[sc_anc].child_scopes.push(sc_mid)
    idx.scopes[sc_child].anc_scopes.push(sc_mid)
    idx.scopes[sc_mid].child_scopes.push(sc_child)
    idx.scopes[sc_sibling].anc_scopes.push(sc_anc)
    idx.scopes[sc_anc].child_scopes.push(sc_sibling)

    // pos_str == pos_dyn
    idx.scopes[sc_same].string_fields.set("both", true)
    idx.scopes[sc_same].has_dynamic_label = true

    // pos_dyn < pos_str
    idx.scopes[sc_dyn_first].anc_scopes.push(sc_str_second)
    idx.scopes[sc_str_second].child_scopes.push(sc_dyn_first)
    idx.scopes[sc_dyn_first].has_dynamic_label = true
    idx.scopes[sc_str_second].string_fields.set("late_str", true)

    // pos_str < pos_dyn
    idx.scopes[sc_str_first].anc_scopes.push(sc_dyn_second)
    idx.scopes[sc_dyn_second].child_scopes.push(sc_str_first)
    idx.scopes[sc_str_first].string_fields.set("early_str", true)
    idx.scopes[sc_dyn_second].has_dynamic_label = true

    // Bindings:
    // 0: canonical field on sc_mid (matches sc_anc / sc_mid / sc_child risks, NOT sc_sibling)
    let (b_mid_port, _) = idx.add_binding(
      "port",
      Regular,
      BStructField,
      sc_mid,
      false,
      "file:///ws/a.cue",
    )
    // 1: redirected non-canonical binding pointing to b_mid_port (must NOT receive its own unsafe_reason)
    let (b_redir, _) = idx.add_binding(
      "port",
      Regular,
      BStructField,
      sc_clean,
      false,
      "file:///ws/a.cue",
    )
    idx.binding_redirect[b_redir] = b_mid_port

    // 2: binding with pre-existing unsafe_reason (must preserve original reason even with earlier risks)
    let (b_pre, _) = idx.add_binding(
      "port",
      Regular,
      BStructField,
      sc_clean,
      false,
      "file:///ws/a.cue",
    )
    idx.mark_unsafe(b_pre, "pre-existing reason must win")

    // 3: non-field binding kind (BLet) must be ignored
    let (_, _) = idx.add_binding(
      "port",
      Regular,
      BLet,
      sc_same,
      false,
      "file:///ws/a.cue",
    )

    // 4 & 5: pos_str == pos_dyn ("both" -> string label reason; "other" -> dynamic label reason)
    let (_, _) = idx.add_binding(
      "both",
      Regular,
      BStructField,
      sc_same,
      false,
      "file:///ws/a.cue",
    )
    let (_, _) = idx.add_binding(
      "other",
      Regular,
      BStructField,
      sc_same,
      false,
      "file:///ws/a.cue",
    )

    // 6: pos_dyn < pos_str ("late_str" -> dynamic label reason must win!)
    let (_, _) = idx.add_binding(
      "late_str",
      Regular,
      BStructField,
      sc_dyn_first,
      false,
      "file:///ws/a.cue",
    )

    // 7 & 8: pos_str < pos_dyn ("early_str" -> string label wins; "other2" -> dynamic label wins)
    let (_, _) = idx.add_binding(
      "early_str",
      Regular,
      BStructField,
      sc_str_first,
      false,
      "file:///ws/a.cue",
    )
    let (_, _) = idx.add_binding(
      "other2",
      Regular,
      BStructField,
      sc_str_first,
      false,
      "file:///ws/a.cue",
    )

    // 9..13: test exact earliest-ri precedence across all 4 buckets and duplicate keys
    let (_, _) = idx.add_binding(
      "host",
      Regular,
      BPackageField,
      sc_mid,
      false,
      "file:///ws/a.cue",
    )
    let (_, _) = idx.add_binding(
      "sib_only",
      Regular,
      BStructField,
      sc_mid,
      false,
      "file:///ws/a.cue",
    )
    let (_, _) = idx.add_binding(
      "sib_only",
      Regular,
      BStructField,
      sc_sibling,
      false,
      "file:///ws/a.cue",
    )
    let (_, _) = idx.add_binding(
      "dup_key",
      Regular,
      BStructField,
      sc_clean,
      false,
      "file:///ws/a.cue",
    )
    let (_, _) = idx.add_binding(
      "safe_field",
      Regular,
      BStructField,
      sc_clean,
      false,
      "file:///ws/a.cue",
    )

    // Risks with deliberate ordering & duplicates:
    // ri 0: (Some(sc_sibling), Some("sib_only")) -> only affects sc_sibling (NOT sc_mid)
    idx.risks.push({
      unsafe_reason: "r0: sibling exact",
      target_scope: Some(sc_sibling),
      target_field_name: Some("sib_only"),
    })
    // ri 1: (Some(sc_child), Some("port")) -> in sc_mid family (downward)
    idx.risks.push({
      unsafe_reason: "r1: child exact port",
      target_scope: Some(sc_child),
      target_field_name: Some("port"),
    })
    // ri 2: (Some(sc_anc), None) -> scope-any on sc_anc (hits sc_mid & sc_sibling)
    idx.risks.push({
      unsafe_reason: "r2: anc scope any",
      target_scope: Some(sc_anc),
      target_field_name: None,
    })
    // ri 3: (None, Some("dup_key")) -> first duplicate wins over ri 4
    idx.risks.push({
      unsafe_reason: "r3: dup_key first",
      target_scope: None,
      target_field_name: Some("dup_key"),
    })
    // ri 4: duplicate of (None, Some("dup_key")) -> must NOT override r3
    idx.risks.push({
      unsafe_reason: "r4: dup_key second",
      target_scope: None,
      target_field_name: Some("dup_key"),
    })
    // ri 5: (Some(sc_mid), Some("host")) -> later than r2, so r2 must win for host on sc_mid
    idx.risks.push({
      unsafe_reason: "r5: mid exact host (loses to r2)",
      target_scope: Some(sc_mid),
      target_field_name: Some("host"),
    })
    // ri 6: (Some(sc_clean), Some("dup_key")) -> later than r3, so r3 must win for dup_key
    idx.risks.push({
      unsafe_reason: "r6: clean exact dup_key (loses to r3)",
      target_scope: Some(sc_clean),
      target_field_name: Some("dup_key"),
    })
    // ri 7: duplicate (Some(sc_child), Some("port")) -> loses to r1
    idx.risks.push({
      unsafe_reason: "r7: dup child exact port",
      target_scope: Some(sc_child),
      target_field_name: Some("port"),
    })

    idx
  })

  // Spot-check key invariants explicitly beyond legacy equivalence
  assert_eq(idx.bindings[0].unsafe_reason, Some("r1: child exact port"))
  assert_eq(idx.bindings[1].unsafe_reason, None)
  assert_eq(idx.bindings[2].unsafe_reason, Some("pre-existing reason must win"))
  assert_eq(idx.bindings[3].unsafe_reason, None)
  assert_eq(
    idx.bindings[4].unsafe_reason,
    Some("cannot safely rename field 'both' merged with quoted string label"),
  )
  assert_eq(
    idx.bindings[5].unsafe_reason,
    Some(
      "cannot safely rename field 'other' in struct with dynamic field labels",
    ),
  )
  assert_eq(
    idx.bindings[6].unsafe_reason,
    Some(
      "cannot safely rename field 'late_str' in struct with dynamic field labels",
    ),
  )
  assert_eq(
    idx.bindings[7].unsafe_reason,
    Some(
      "cannot safely rename field 'early_str' merged with quoted string label",
    ),
  )
  assert_eq(
    idx.bindings[8].unsafe_reason,
    Some(
      "cannot safely rename field 'other2' in struct with dynamic field labels",
    ),
  )
  assert_eq(idx.bindings[9].unsafe_reason, Some("r2: anc scope any"))
  assert_eq(idx.bindings[10].unsafe_reason, Some("r2: anc scope any"))
  assert_eq(idx.bindings[11].unsafe_reason, Some("r0: sibling exact"))
  assert_eq(idx.bindings[12].unsafe_reason, Some("r3: dup_key first"))
  assert_eq(idx.bindings[13].unsafe_reason, None)
}

///|
test "wb: attach_binding_risks handles empty risks, singleton scopes, and global wildcard precedence" {
  // 1. Empty risks array & singleton scopes
  let idx_empty = assert_risk_attachment_matches_legacy(fn() {
    let idx = BindingIndex::new()
    let sc = idx.add_scope(None, None)
    let (_, _) = idx.add_binding(
      "a",
      Regular,
      BPackageField,
      sc,
      false,
      "file:///ws/empty.cue",
    )
    idx
  })
  assert_eq(idx_empty.bindings[0].unsafe_reason, None)

  // 2. Global wildcard (None, None) only & duplicate global wildcard precedence
  let idx_global = assert_risk_attachment_matches_legacy(fn() {
    let idx = BindingIndex::new()
    let sc0 = idx.add_scope(None, None)
    let sc1 = idx.add_scope(None, None)
    let (_, _) = idx.add_binding(
      "x",
      Regular,
      BStructField,
      sc0,
      false,
      "file:///ws/g.cue",
    )
    let (_, _) = idx.add_binding(
      "y",
      Regular,
      BPackageField,
      sc1,
      false,
      "file:///ws/g.cue",
    )
    idx.risks.push({
      unsafe_reason: "global-first",
      target_scope: None,
      target_field_name: None,
    })
    idx.risks.push({
      unsafe_reason: "global-second",
      target_scope: None,
      target_field_name: None,
    })
    idx.risks.push({
      unsafe_reason: "specific-later",
      target_scope: Some(sc0),
      target_field_name: Some("x"),
    })
    idx
  })
  assert_eq(idx_global.bindings[0].unsafe_reason, Some("global-first"))
  assert_eq(idx_global.bindings[1].unsafe_reason, Some("global-first"))
}

///|
test "wb: attach_binding_risks matches legacy on deterministic 120x120 multi-scope scale graph" {
  let idx = assert_risk_attachment_matches_legacy(fn() {
    let idx = BindingIndex::new()
    let num_scopes = 40
    for _ in 0..<num_scopes {
      ignore(idx.add_scope(None, None))
    }
    // Build 10 inheritance chains of depth 4 (0<-1<-2<-3, 4<-5<-6<-7, ...)
    for g in 0..<10 {
      let base = g * 4
      for d in 1..<4 {
        idx.scopes[base + d].anc_scopes.push(base + d - 1)
        idx.scopes[base + d - 1].child_scopes.push(base + d)
      }
    }
    // Sprinkle string_fields and has_dynamic_label on a subset of scopes
    idx.scopes[5].string_fields.set("f_1", true)
    idx.scopes[6].has_dynamic_label = true
    idx.scopes[13].has_dynamic_label = true
    idx.scopes[14].string_fields.set("f_2", true)

    // 120 bindings across the 40 scopes (3 bindings per scope)
    for i in 0..<120 {
      let sc = i % num_scopes
      let fname = "f_\{i % 24}"
      let bkind = if i % 2 == 0 { BStructField } else { BPackageField }
      let (bid, _) = idx.add_binding(
        fname,
        Regular,
        bkind,
        sc,
        false,
        "file:///ws/scale.cue",
      )
      if i % 19 == 0 {
        idx.mark_unsafe(bid, "preset_\{i}")
      }
    }

    // 120 risks covering all 4 buckets (intentionally leaving global_any near the end
    // only on a second run; here test 3 non-global buckets so many bindings remain safe)
    for r in 0..<120 {
      let bucket = r % 3
      if bucket == 0 {
        idx.risks.push({
          unsafe_reason: "exact_\{r}",
          target_scope: Some(r * 7 % num_scopes),
          target_field_name: Some("f_\{r % 24}"),
        })
      } else if bucket == 1 {
        idx.risks.push({
          unsafe_reason: "scope_any_\{r}",
          target_scope: Some(r * 11 % 20), // upper half scopes stay mostly safe
          target_field_name: None,
        })
      } else {
        idx.risks.push({
          unsafe_reason: "name_any_\{r}",
          target_scope: None,
          target_field_name: Some("f_\{r % 12}"), // f_12..f_23 stay unaffected by name_any
        })
      }
    }
    idx
  })

  // Ensure both unsafe and safe outcomes occurred in the 120-binding graph
  let mut safe_count = 0
  let mut unsafe_count = 0
  for b in idx.bindings {
    match b.unsafe_reason {
      Some(_) => unsafe_count += 1
      None => safe_count += 1
    }
  }
  assert_true(safe_count > 0)
  assert_true(unsafe_count > 0)
  // Verify normal 120-binding graph stays far below cumulative request work budget
  assert_true(idx.work_budget.used > 0 && idx.work_budget.used < 5000)
  assert_false(idx.work_budget.exhausted)
  assert_false(idx.unification_truncated)
}

///|
test "wb: build_indexed_doc_unit_bounded matches separate lex/parse and BindingIndex work budget fails closed" {
  // 1. Single-lex build_indexed_doc_unit_bounded matches TokenIndex::from_tokens + build_parsed_doc_unit
  let src = "package demo\n// doc comment\n#Svc: {\n\tport: int | *8080\n}\n"
  let parse_budget = WorkspaceScanBudget::new(@eval.EvalLimits::default())
  let (tok_idx, unit, raw_tok_count, ast_count) = match
    build_indexed_doc_unit_bounded(
      "file:///ws/a.cue", "/ws/a.cue", src, parse_budget,
    ) {
    Ok(quad) => quad
    Err(Syntax(msg)) | Err(SingleFileBudget(msg)) | Err(WorkspaceBudget(msg)) =>
      fail("build_indexed_doc_unit_bounded failed: \{msg}")
  }
  let separate_unit = match
    build_parsed_doc_unit("file:///ws/a.cue", "/ws/a.cue", src) {
    Ok(u) => u
    Err(e) => fail("build_parsed_doc_unit failed: \{e.message()}")
  }
  assert_true(tok_idx.tokens.length() > 5)
  assert_true(raw_tok_count > tok_idx.tokens.length())
  assert_true(ast_count > 5)
  assert_eq(parse_budget.token_count, raw_tok_count.to_int64())
  assert_eq(parse_budget.ast_nodes, ast_count.to_int64())
  assert_eq(unit.comments.length(), separate_unit.comments.length())
  assert_eq(unit.code_lines.length(), separate_unit.code_lines.length())
  assert_eq(unit.imports.length(), separate_unit.imports.length())

  // 2. Request-level cumulative work budget fails closed without Int32 overflow
  let budget = BindingWorkBudget::new()
  let idx = BindingIndex::new(work_budget=budget)
  let sc0 = idx.add_scope(None, None)
  let sc1 = idx.add_scope(None, None)
  idx.scopes[sc1].anc_scopes.push(sc0)
  idx.scopes[sc0].child_scopes.push(sc1)
  budget.used = ADV_MAX_BINDING_WORK_STEPS
  assert_false(idx.consume_work(1))
  assert_true(budget.exhausted)
  assert_true(idx.unification_truncated)
  let fam = collect_scope_inheritance_family(idx, sc1)
  assert_eq(fam, [sc1])
  assert_true(idx.unification_truncated)

  // 2b. Shared BindingWorkBudget accumulates across multiple build_binding_index phases
  let shared = BindingWorkBudget::new()
  let mem_s = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/share\"\n"),
    ("/ws/app/a.cue", "package app\nport: 80\nx: port\n"),
  ])
  let doc_s : OpenDoc = {
    uri: "file:///ws/app/a.cue",
    path: "/ws/app/a.cue",
    norm_path: "/ws/app/a.cue",
    version: 1,
    text: "package app\nport: 80\nx: port\n",
    line_index: LineIndex::new("package app\nport: 80\nx: port\n"),
  }
  let snap_s = build_workspace_snapshot(
    [doc_s],
    Some(mem_s.to_module_fs()),
    ["/ws"],
    @eval.EvalLimits::default(),
  )
  let idx_before = build_binding_index(snap_s, work_budget=shared)
  let used_after_first = shared.used
  assert_true(used_after_first > 0)
  let idx_after = build_binding_index(snap_s, work_budget=shared)
  assert_true(shared.used > used_after_first)
  assert_false(idx_before.work_budget.exhausted)
  assert_false(idx_after.work_budget.exhausted)

  // 2c. Real list-unification work-budget exhaustion (NOT synthetic counter pre-set):
  // Small control succeeds; ~300 open-lists x 7,000-element fixed list (~2.1M slots > 2M budget) fails closed!
  let build_list_src = fn(open_count : Int32, fixed_len : Int32) -> String {
    let buf = StringBuilder()
    buf.write_string("package app\nport: 8080\n")
    for _ in 0..<open_count {
      buf.write_string("a: [...int]\n")
    }
    buf.write_string("a: [")
    for i in 0..<fixed_len {
      if i > 0 {
        buf.write_char(',')
      }
      buf.write_char('1')
    }
    buf.write_string("]\n")
    buf.to_string()
  }
  let small_src = build_list_src(4, 10)
  let small_doc : OpenDoc = {
    uri: "file:///ws/app/list_small.cue",
    path: "/ws/app/list_small.cue",
    norm_path: "/ws/app/list_small.cue",
    version: 1,
    text: small_src,
    line_index: LineIndex::new(small_src),
  }
  let small_prep = prepare_rename_at_position(
    small_doc,
    [small_doc],
    None,
    ["/ws"],
    { line: 1, character: 0, },
    @eval.EvalLimits::default(),
  )
  assert_true(small_prep is Some(_))
  let small_ren = rename_at_position(
    small_doc,
    [small_doc],
    None,
    ["/ws"],
    { line: 1, character: 0, },
    "listen",
    @eval.EvalLimits::default(),
  )
  assert_true(small_ren is Ok(_))

  let heavy_src = build_list_src(300, 7000)
  assert_true(heavy_src.length() < 1048576)
  let heavy_doc : OpenDoc = {
    uri: "file:///ws/app/list_heavy.cue",
    path: "/ws/app/list_heavy.cue",
    norm_path: "/ws/app/list_heavy.cue",
    version: 1,
    text: heavy_src,
    line_index: LineIndex::new(heavy_src),
  }
  let heavy_prep = prepare_rename_at_position(
    heavy_doc,
    [heavy_doc],
    None,
    ["/ws"],
    { line: 1, character: 0, },
    @eval.EvalLimits::default(),
  )
  assert_eq(heavy_prep, None)
  match
    rename_at_position(
      heavy_doc,
      [heavy_doc],
      None,
      ["/ws"],
      { line: 1, character: 0, },
      "listen",
      @eval.EvalLimits::default(),
    ) {
    Ok(_) =>
      fail("expected list unification work budget exhaustion to reject rename")
    Err(err) => {
      assert_eq(err.kind, RequestFailed)
      assert_true(err.message.contains("rename analysis work budget exceeded"))
    }
  }

  // 3. Direct zero and negative max_source_bytes budgets reject non-empty rename fail-closed
  for bad_max in [0, -1] {
    let bad_limits : @eval.EvalLimits = {
      ..@eval.EvalLimits::default(),
      max_source_bytes: bad_max,
    }
    assert_eq(adv_effective_total_budget(bad_limits), 0L)
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/zero\"\n"),
      ("/ws/app/a.cue", "package app\nport: 80\n"),
    ])
    let doc : OpenDoc = {
      uri: "file:///ws/app/a.cue",
      path: "/ws/app/a.cue",
      norm_path: "/ws/app/a.cue",
      version: 1,
      text: "package app\nport: 80\n",
      line_index: LineIndex::new("package app\nport: 80\n"),
    }
    assert_eq(
      prepare_rename_at_position(
        doc,
        [doc],
        Some(mem.to_module_fs()),
        ["/ws"],
        { line: 1, character: 0, },
        bad_limits,
      ),
      None,
    )
    assert_true(
      rename_at_position(
        doc,
        [doc],
        Some(mem.to_module_fs()),
        ["/ws"],
        { line: 1, character: 0, },
        "listen",
        bad_limits,
      )
      is Err(_),
    )
  }
}

///|
test "wb: repeated string-label unification scales linearly without O(N^2) dedup and preserves R43 rejection" {
  let make_str_repeat_src = fn(repeats : Int32) -> String {
    let buf = StringBuilder()
    buf.write_string("package app\nport: 8080\n")
    for _ in 0..<repeats {
      buf.write_string("\"cfg\": 1\n")
    }
    buf.to_string()
  }

  // 1. Small repeated `"cfg": 1` -> unrelated `port` renames cleanly
  let small_src = make_str_repeat_src(4)
  let small_doc : OpenDoc = {
    uri: "file:///ws/app/str_small.cue",
    path: "/ws/app/str_small.cue",
    norm_path: "/ws/app/str_small.cue",
    version: 1,
    text: small_src,
    line_index: LineIndex::new(small_src),
  }
  assert_true(
    prepare_rename_at_position(
      small_doc,
      [small_doc],
      None,
      ["/ws"],
      { line: 1, character: 0, },
      @eval.EvalLimits::default(),
    )
    is Some(_),
  )
  assert_true(
    rename_at_position(
      small_doc,
      [small_doc],
      None,
      ["/ws"],
      { line: 1, character: 0, },
      "listen",
      @eval.EvalLimits::default(),
    )
    is Ok(_),
  )

  // 2. Large repeated `"cfg": 1` (500 vs 2000): work_budget scales linearly and `port` renames cleanly
  let measure_work = fn(n : Int32) -> (Int32, Bool) {
    let src = make_str_repeat_src(n)
    let doc : OpenDoc = {
      uri: "file:///ws/app/str_n.cue",
      path: "/ws/app/str_n.cue",
      norm_path: "/ws/app/str_n.cue",
      version: 1,
      text: src,
      line_index: LineIndex::new(src),
    }
    let snap = build_workspace_snapshot(
      [doc],
      None,
      ["/ws"],
      @eval.EvalLimits::default(),
    )
    let wb = BindingWorkBudget::new()
    let idx = build_binding_index(snap, work_budget=wb)
    (wb.used, idx.unification_truncated)
  }
  let (used_500, trunc_500) = measure_work(500)
  let (used_2000, trunc_2000) = measure_work(2000)
  assert_false(trunc_500)
  assert_false(trunc_2000)
  assert_true(used_500 > 0 && used_2000 > used_500)
  // 4x input size must scale ~linearly (well below 6x, whereas quadratic would be ~16x)
  assert_true(used_2000 < used_500 * 6)

  // 3. Mixed regular + quoted string label unification preserves R43 rejection reason
  let mixed_src = "package app\ncfg: { port: 80 }\n\"cfg\": { host: \"x\" }\n"
  let mixed_doc : OpenDoc = {
    uri: "file:///ws/app/mixed.cue",
    path: "/ws/app/mixed.cue",
    norm_path: "/ws/app/mixed.cue",
    version: 1,
    text: mixed_src,
    line_index: LineIndex::new(mixed_src),
  }
  assert_eq(
    prepare_rename_at_position(
      mixed_doc,
      [mixed_doc],
      None,
      ["/ws"],
      { line: 1, character: 0, },
      @eval.EvalLimits::default(),
    ),
    None,
  )
  match
    rename_at_position(
      mixed_doc,
      [mixed_doc],
      None,
      ["/ws"],
      { line: 1, character: 0, },
      "config",
      @eval.EvalLimits::default(),
    ) {
    Ok(_) => fail("expected mixed regular+string label rename to be rejected")
    Err(err) => {
      assert_eq(err.kind, RequestFailed)
      assert_true(
        err.message.contains(
          "cannot safely rename field 'cfg' merged with quoted string label",
        ),
      )
    }
  }
}

///|
test "wb: Batch 1A DocCommentIndex memoizes same-line declarations (1 extraction for 200 same-line fields)" {
  let buf = StringBuilder()
  buf.write_string("package same_line\n")
  for i in 0..<2000 {
    buf.write_string("// doc line \{i}\n")
  }
  for i in 0..<200 {
    if i > 0 {
      buf.write_string(", ")
    }
    buf.write_string("f\{i}: \{i}")
  }
  buf.write_string("\n")
  let src = buf.to_string()
  let unit = build_parsed_doc_unit(
    "file:///same_line.cue", "/same_line.cue", src,
  ).unwrap()
  let doc_comments = DocCommentIndex::new(unit.comments, unit.code_lines)
  let out : Array[AstDeclInfo] = []
  collect_decls_in_list(unit, doc_comments, [], unit.ast.decls, out)
  assert_eq(out.length(), 200)
  // All 200 fields share the exact same physical start line -> computed strictly ONCE!
  assert_eq(doc_comments.compute_count, 1)
  assert_true(out[0].doc_comment.contains("doc line 0"))
  assert_true(out[0].doc_comment.contains("doc line 1999"))
  assert_eq(out[199].doc_comment, out[0].doc_comment)

  // Also verify empty-result lines are memoized once (line 2 is preceded by code line 1 `package same_line`)
  let no_doc_line : Int32 = 2
  assert_eq(doc_comments.leading_for_line(no_doc_line), "")
  let before = doc_comments.compute_count
  assert_eq(doc_comments.leading_for_line(no_doc_line), "")
  assert_eq(doc_comments.compute_count, before)
}

///|
test "wb: Batch 1A RefRequestBudget exhausts during analyze_document before references scan and blocks further disk reads" {
  let pad = StringBuilder()
  for _ in 0..<400 {
    pad.write_char('x')
  }
  let dep_src = "package dep\n// " + pad.to_string() + "\n#T: int\n"
  let app_src = "package app\nimport \"example.com/tiny/dep\"\nv: dep.#T\n"
  let mem = @modsys.MemoryFs::from_files([
    ("/tiny/cue.mod/module.cue", "module: \"example.com/tiny\"\n"),
    ("/tiny/dep/d.cue", dep_src),
    ("/tiny/app/main.cue", app_src),
  ])
  let base_fs = mem.to_module_fs()
  let disk_reads : Ref[Int32] = { val: 0, }
  let counting_fs : @modsys.ModuleFs = {
    read_file: fn(p, max_b) {
      disk_reads.val += 1
      (base_fs.read_file)(p, max_b)
    },
    list_dir: base_fs.list_dir,
    path_kind: base_fs.path_kind,
  }
  // Custom small budget (200 bytes) that exhausts inside analyze_document while reading dep/d.cue (~425 bytes)
  let small_budget : RefRequestBudget = {
    total_budget: 200L,
    per_file_max: 1048576,
    read_work_bytes: 0L,
    accepted_bytes: 0L,
    accepted_paths: Map([]),
    exhausted: false,
  }
  let doc : OpenDoc = {
    uri: "file:///tiny/app/main.cue",
    path: "/tiny/app/main.cue",
    norm_path: "/tiny/app/main.cue",
    version: 1,
    text: app_src,
    line_index: LineIndex::new(app_src),
  }
  let wrapped = wrap_backing_fs_for_refs(
    Some(counting_fs),
    ["/tiny"],
    doc.norm_path,
    small_budget,
  )
  let analyzed = analyze_document(
    doc,
    [doc],
    wrapped,
    @eval.EvalLimits::default(),
  )
  // Sticky exhaustion MUST trigger inside analyze_document BEFORE references_at_position_checked runs!
  assert_true(small_budget.exhausted)
  let reads_after_analyze = disk_reads.val
  // Any subsequent read via wrapped FS is rejected immediately with zero additional underlying disk reads
  match (wrapped.unwrap().read_file)("/tiny/dep/d.cue", 1024) {
    Err(TooLarge(_, _)) => ()
    _ => fail("expected TooLarge after RefRequestBudget exhaustion")
  }
  assert_eq(disk_reads.val, reads_after_analyze)
  // And references_at_position_checked immediately fails closed with RequestFailed (-32803)
  match
    references_at_position_checked(
      doc,
      [doc],
      wrapped,
      analyzed,
      { line: 2, character: 8, },
      true,
      ["/tiny"],
      @eval.EvalLimits::default(),
      small_budget,
    ) {
    Err(err) => assert_eq(err.kind, RequestFailed)
    Ok(_) =>
      fail("expected RequestFailed after analyze_document budget exhaustion")
  }
  assert_eq(disk_reads.val, reads_after_analyze)
}

///|
fn wb_make_exact_cue_file(pkg : String, exact_bytes : Int32) -> String {
  let header = "package \{pkg}\n// "
  let body_len = exact_bytes - header.length() - 1
  let buf = StringBuilder()
  buf.write_string(header)
  for _ in 0..<body_len {
    buf.write_char('x')
  }
  buf.write_char('\n')
  buf.to_string()
}

///|
test "wb: Batch 1B WorkspaceScanBudget stops early on >16 MiB, handles exact-at-limit + empty file, bounds consecutive unreadable reads, and enforces token/AST/dir caps" {
  let default_limits = @eval.EvalLimits::default()

  // 1. 40 x 1 MiB disk files: stops immediately on 17th file instead of reading all 40
  {
    let one_mb = wb_make_exact_cue_file("app", 1048576)
    assert_eq(one_mb.length(), 1048576)
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/stop\"\n"),
    ]
    for i in 0..<40 {
      let tag = if i < 10 { "0\{i}" } else { "\{i}" }
      files.push(("/ws/app/f_\{tag}.cue", one_mb))
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let read_calls : Ref[Int32] = { val: 0, }
    let last_limit : Ref[Int32] = { val: -1, }
    let spy_fs : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        read_calls.val += 1
        if p.has_prefix("/ws/app/") {
          last_limit.val = lim
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap = build_workspace_snapshot(
      [],
      Some(spy_fs),
      ["/ws"],
      default_limits,
    )
    assert_true(snap.scan_truncated)
    assert_false(snap.complete)
    assert_eq(snap.total_bytes, ADV_MAX_TOTAL_SOURCE_BYTES)
    assert_eq(snap.files.length(), 16)
    // 1 manifest read + 16 full reads + 1 zero-rem probe = 18 total reads (NOT 41!)
    assert_eq(read_calls.val, 18)
    assert_eq(last_limit.val, 0)
  }

  // 2. Exact 16 MiB (16 x 1 MiB) succeeds; adding 0-byte empty file at rem == 0 ALSO succeeds;
  //    replacing empty file with 1-byte file fails closed with cumulative workspace bytes error.
  {
    let one_mb = wb_make_exact_cue_file("app", 1048576)
    let files_exact : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/exact\"\n"),
    ]
    for i in 0..<16 {
      let tag = if i < 10 { "0\{i}" } else { "\{i}" }
      files_exact.push(("/ws/app/f_\{tag}.cue", one_mb))
    }
    let mem_exact = @modsys.MemoryFs::from_files(files_exact)
    let snap_exact = build_workspace_snapshot(
      [],
      Some(mem_exact.to_module_fs()),
      ["/ws"],
      default_limits,
    )
    assert_true(snap_exact.complete)
    assert_false(snap_exact.scan_truncated)
    assert_eq(snap_exact.total_bytes, ADV_MAX_TOTAL_SOURCE_BYTES)
    assert_eq(snap_exact.files.length(), 16)

    // + 0-byte empty file at rem == 0 -> accepted!
    let files_empty = files_exact.copy()
    files_empty.push(("/ws/app/z_empty.cue", ""))
    let mem_empty = @modsys.MemoryFs::from_files(files_empty)
    let snap_empty = build_workspace_snapshot(
      [],
      Some(mem_empty.to_module_fs()),
      ["/ws"],
      default_limits,
    )
    assert_true(snap_empty.complete)
    assert_false(snap_empty.scan_truncated)
    assert_eq(snap_empty.total_bytes, ADV_MAX_TOTAL_SOURCE_BYTES)
    assert_eq(snap_empty.files.length(), 17)

    // + 1-byte file at rem == 0 -> rejected fail-closed!
    let files_one = files_exact.copy()
    files_one.push(("/ws/app/z_one.cue", "\n"))
    let mem_one = @modsys.MemoryFs::from_files(files_one)
    let snap_one = build_workspace_snapshot(
      [],
      Some(mem_one.to_module_fs()),
      ["/ws"],
      default_limits,
    )
    assert_false(snap_one.complete)
    assert_true(snap_one.scan_truncated)
    assert_true(
      snap_one.file_errors
      .iter()
      .any(fn(e) { e.1.contains("cumulative workspace bytes limit exceeded") }),
    )
  }

  // 3. Edge case: rem == per_file_max - 1 (15 x 1 MiB + 1 byte -> rem = 1,048,575)
  //    Followed by a valid 1 MiB file -> read_limit is 1,048,575 (< per_file_max), unambiguously cumulative overflow.
  {
    let one_mb = wb_make_exact_cue_file("app", 1048576)
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/remedge\"\n"),
    ]
    for i in 0..<15 {
      let tag = if i < 10 { "0\{i}" } else { "\{i}" }
      files.push(("/ws/app/a_\{tag}.cue", one_mb))
    }
    files.push(("/ws/app/b_one.cue", "\n")) // 1 byte -> rem == 1,048,575 == per_file_max - 1
    files.push(("/ws/app/c_over.cue", one_mb)) // 1,048,576 bytes -> 1 byte over cumulative!
    files.push(("/ws/app/d_never.cue", "package app\nx: 1\n"))
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let read_paths : Array[String] = []
    let seen_limit_for_c : Ref[Int32] = { val: -1, }
    let spy_fs : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        if p.has_prefix("/ws/app/") {
          read_paths.push(p)
        }
        if p == "/ws/app/c_over.cue" {
          seen_limit_for_c.val = lim
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap = build_workspace_snapshot(
      [],
      Some(spy_fs),
      ["/ws"],
      default_limits,
    )
    assert_eq(seen_limit_for_c.val, 1048575)
    assert_true(snap.scan_truncated)
    assert_false(read_paths.contains("/ws/app/d_never.cue"))
    assert_true(
      snap.file_errors
      .iter()
      .any(fn(e) {
        e.0 == "/ws/app/c_over.cue" &&
        e.1.contains("cumulative workspace bytes limit exceeded")
      }),
    )
  }

  // 4. Consecutive oversized (40 x 1.05 MiB) and consecutive InvalidUtf8 disk files
  //    stop via read_work_bytes (<= 17 reads, NOT 40 reads / 512 MiB!).
  {
    let over_1m = wb_make_exact_cue_file("app", 1050000)
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/oversized\"\n"),
    ]
    for i in 0..<40 {
      let tag = if i < 10 { "0\{i}" } else { "\{i}" }
      files.push(("/ws/app/o_\{tag}.cue", over_1m))
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let reads_over : Ref[Int32] = { val: 0, }
    let spy_over : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        if p.has_prefix("/ws/app/") {
          reads_over.val += 1
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap_over = build_workspace_snapshot(
      [],
      Some(spy_over),
      ["/ws"],
      default_limits,
    )
    assert_true(snap_over.scan_truncated)
    assert_false(snap_over.complete)
    assert_true(reads_over.val <= 17)

    // InvalidUtf8 consecutive failures
    let reads_utf8 : Ref[Int32] = { val: 0, }
    let spy_utf8 : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        if p.has_prefix("/ws/app/") {
          reads_utf8.val += 1
          return Err(InvalidUtf8("bad utf8"))
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap_utf8 = build_workspace_snapshot(
      [],
      Some(spy_utf8),
      ["/ws"],
      default_limits,
    )
    assert_true(snap_utf8.scan_truncated)
    assert_false(snap_utf8.complete)
    assert_true(reads_utf8.val <= 17)
  }

  // 5. Two-layer token & AST workspace budget (single-file token, single-file AST,
  //    cumulative workspace AST stop, and zero max_ast_nodes fail-closed).
  {
    let small_ast_limits : @eval.EvalLimits = {
      ..default_limits,
      max_ast_nodes: 120, // per-file AST=120, ws AST=1920, per-file tok=480, ws tok=3840
    }
    // 5a. Single file > 480 tokens -> caught at Layer 1 (pre-parse token cap)
    let tok_bomb = StringBuilder()
    tok_bomb.write_string("package app\n")
    for i in 0..<200 {
      tok_bomb.write_string("f\{i}: 1\n")
    }
    let b_tok = WorkspaceScanBudget::new(small_ast_limits)
    match
      build_indexed_doc_unit_bounded(
        "file:///ws/a.cue",
        "/ws/a.cue",
        tok_bomb.to_string(),
        b_tok,
      ) {
      Err(SingleFileBudget(msg)) => assert_true(msg.contains("token"))
      _ => fail("expected Layer 1 single-file token budget rejection")
    }

    // 5b. Single file ~160 tokens (< 480) but > 120 AST nodes -> caught at Layer 2 (AST cap)
    let ast_bomb = StringBuilder()
    ast_bomb.write_string("package app\n")
    for i in 0..<50 {
      ast_bomb.write_string("f\{i}: 1\n")
    }
    let b_ast = WorkspaceScanBudget::new(small_ast_limits)
    match
      build_indexed_doc_unit_bounded(
        "file:///ws/a.cue",
        "/ws/a.cue",
        ast_bomb.to_string(),
        b_ast,
      ) {
      Err(SingleFileBudget(msg)) => assert_true(msg.contains("AST node"))
      _ => fail("expected Layer 2 single-file AST budget rejection")
    }

    // 5c. 30 valid small files (~90 AST nodes each < 120; cumulative ~2700 > 1920) -> stops early!
    let small_unit = StringBuilder()
    small_unit.write_string("package app\n")
    for i in 0..<28 {
      small_unit.write_string("k\{i}: 1\n")
    }
    let small_src = small_unit.to_string()
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/astcap\"\n"),
    ]
    for i in 0..<30 {
      let tag = if i < 10 { "0\{i}" } else { "\{i}" }
      files.push(("/ws/app/u_\{tag}.cue", small_src))
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let reads_ast : Ref[Int32] = { val: 0, }
    let spy_fs : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        if p.has_prefix("/ws/app/") {
          reads_ast.val += 1
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap_ast = build_workspace_snapshot(
      [],
      Some(spy_fs),
      ["/ws"],
      small_ast_limits,
    )
    assert_true(snap_ast.scan_truncated)
    assert_false(snap_ast.complete)
    assert_true(snap_ast.files.length() > 0 && snap_ast.files.length() < 30)
    assert_true(reads_ast.val < 30)
    assert_true(
      snap_ast.file_errors
      .iter()
      .any(fn(e) {
        e.1.contains("cumulative workspace AST node limit exceeded")
      }),
    )

    // 5d. Zero max_ast_nodes fails closed immediately
    let zero_ast_limits : @eval.EvalLimits = {
      ..default_limits,
      max_ast_nodes: 0,
    }
    let snap_zero = build_workspace_snapshot(
      [],
      Some(mem.to_module_fs()),
      ["/ws"],
      zero_ast_limits,
    )
    assert_true(snap_zero.scan_truncated)
    assert_eq(snap_zero.files.length(), 0)
  }

  // 6. scan_single_readonly_dir debits dirs_scanned against ADV_MAX_SCAN_DIRS
  //    across 600 non-workspace open-doc directories (list_dir calls strictly <= 512).
  let ext_docs : Array[OpenDoc] = []
  let mem_files : Array[(String, String)] = []
  for i in 0..<600 {
    let p = "/ext/d_\{i}/a.cue"
    let u = "file:///ext/d_\{i}/a.cue"
    let txt = "package p\nv: \{i}\n"
    mem_files.push((p, txt))
    ext_docs.push({
      uri: u,
      path: p,
      norm_path: p,
      version: 1,
      text: txt,
      line_index: LineIndex::new(txt),
    })
  }
  let mem = @modsys.MemoryFs::from_files(mem_files)
  let base_fs = mem.to_module_fs()
  let list_calls : Ref[Int32] = { val: 0, }
  let spy_fs : @modsys.ModuleFs = {
    read_file: base_fs.read_file,
    list_dir: fn(d, m) {
      list_calls.val += 1
      (base_fs.list_dir)(d, m)
    },
    path_kind: base_fs.path_kind,
  }
  let snap = build_workspace_snapshot(
    ext_docs,
    Some(spy_fs),
    ["/ws"],
    default_limits,
  )
  assert_true(snap.scan_truncated)
  assert_true(list_calls.val <= ADV_MAX_SCAN_DIRS)
}

///|
fn assert_and_dedup_matches_legacy(
  files : Array[(String, String)],
  expect_fewer_conjunctions~ : Bool = true,
) -> (BindingIndex, BindingIndex) raise {
  let mem = @modsys.MemoryFs::from_files(files)
  let snap = build_workspace_snapshot(
    [],
    Some(mem.to_module_fs()),
    ["/ws"],
    @eval.EvalLimits::default(),
  )
  assert_true(snap.complete)
  let idx_opt = build_binding_index(snap, dedup_and_chains=true)
  let idx_leg = build_binding_index(snap, dedup_and_chains=false)
  assert_eq(idx_opt.unification_truncated, idx_leg.unification_truncated)
  assert_eq(idx_opt.bindings.length(), idx_leg.bindings.length())
  for bi in 0..<idx_opt.bindings.length() {
    let bo = idx_opt.bindings[bi]
    let bl = idx_leg.bindings[bi]
    assert_eq(bo.name, bl.name)
    assert_true(bo.kind == bl.kind)
    assert_eq(idx_opt.canonical_bid(bi), idx_leg.canonical_bid(bi))
    assert_eq(bo.unsafe_reason, bl.unsafe_reason)
  }
  assert_eq(idx_opt.occurrences.length(), idx_leg.occurrences.length())
  for oi in 0..<idx_opt.occurrences.length() {
    let oo = idx_opt.occurrences[oi]
    let ol = idx_leg.occurrences[oi]
    assert_eq(oo.file_idx, ol.file_idx)
    assert_eq(oo.span, ol.span)
    assert_eq(oo.binding_id, ol.binding_id)
    assert_true(oo.role == ol.role)
  }
  if expect_fewer_conjunctions {
    assert_true(idx_opt.conjunctions.length() < idx_leg.conjunctions.length())
  }
  (idx_opt, idx_leg)
}

///|
test "wb: Batch 1B contiguous And-chain dedup matches legacy across nested Struct/List/Alias/Selector/Index/Or and scales linearly" {
  // 1. Rich matrix covering flat chains, parens, Alias scope boundaries, Struct RHS,
  //    List elements & comprehensions, Selector, Index, and Binary(Or) boundaries.
  let rich_src =
    #|package app
    #|safe_top: 1
    #|a: { p1: int, shared: int }
    #|b: { p2: string, shared: int }
    #|c: { p3: bool }
    #|d: { p4: int }
    #|xs: [1]
    #|flat_chain: a & b & c & d
    #|paren_chain: a & (b & c) & d
    #|alias_chain: a & (X=({ ap: 1 } & { aq: X.ap })) & d
    #|struct_nested: a & {
    #|	nested: b & c & d
    #|	inner: {
    #|		deep: { k1: 1 } & { k1: 2 } & { k2: 3 }
    #|	}
    #|}
    #|list_nested: [a & b, c & d] & [{ p1: int }, { p3: bool }]
    #|list_comp_nested: [for _ in xs { a & { p1: int } }]
    #|sel_nested: (a & { sub: { m: 1 } }).sub & ({ sub: { m: 2 } } & d).sub
    #|idx_nested: ([a] & [{ p1: int }])[0] & c
    #|or_nested: (a & b) | (c & d)
    #|
  let (idx_opt, idx_leg) = assert_and_dedup_matches_legacy([
    ("/ws/cue.mod/module.cue", "module: \"example.com/andeq\"\n"),
    ("/ws/app/main.cue", rich_src),
  ])
  // Verify nested Ands inside Alias/Struct/List/Selector/Index/Or were STILL registered!
  assert_true(idx_opt.conjunctions.length() >= 10)
  assert_true(idx_opt.conjunctions.length() < idx_leg.conjunctions.length())

  // 2. Linear scaling on flat `&` chain (30 vs 120 terms within parser MAX_PARSE_DEPTH=128)
  //    AND balanced parenthesized `&` chain (64 vs 256 terms, height 8):
  //    conjunctions.length() == 1, work scales linearly (not O(N^2)), and zero truncation!
  let make_flat_chain_src = fn(n : Int32) -> String {
    let buf = StringBuilder()
    buf.write_string("package app\nport: 8080\n")
    for i in 0..<n {
      buf.write_string("s\{i}: { f\{i}: \{i} }\n")
    }
    buf.write_string("merged: s0")
    for i in 1..<n {
      buf.write_string(" & s\{i}")
    }
    buf.write_char('\n')
    buf.to_string()
  }
  fn write_balanced_and(buf : StringBuilder, lo : Int32, hi : Int32) -> Unit {
    if lo + 1 >= hi {
      buf.write_string("s\{lo}")
    } else {
      let mid = lo + (hi - lo) / 2
      buf.write_char('(')
      write_balanced_and(buf, lo, mid)
      buf.write_string(" & ")
      write_balanced_and(buf, mid, hi)
      buf.write_char(')')
    }
  }
  let make_balanced_chain_src = fn(n : Int32) -> String {
    let buf = StringBuilder()
    buf.write_string("package app\nport: 8080\n")
    for i in 0..<n {
      buf.write_string("s\{i}: { f\{i}: \{i} }\n")
    }
    buf.write_string("merged: ")
    write_balanced_and(buf, 0, n)
    buf.write_char('\n')
    buf.to_string()
  }
  let measure_chain = fn(src : String) -> (Int32, Int32, Bool) raise {
    let doc : OpenDoc = {
      uri: "file:///ws/app/chain.cue",
      path: "/ws/app/chain.cue",
      norm_path: "/ws/app/chain.cue",
      version: 1,
      text: src,
      line_index: LineIndex::new(src),
    }
    let snap = build_workspace_snapshot(
      [doc],
      None,
      ["/ws"],
      @eval.EvalLimits::default(),
    )
    assert_true(snap.complete)
    let wb = BindingWorkBudget::new()
    let idx = build_binding_index(snap, work_budget=wb)
    (idx.conjunctions.length(), wb.used, idx.unification_truncated)
  }
  let (c30, w30, t30) = measure_chain(make_flat_chain_src(30))
  let (c120, w120, t120) = measure_chain(make_flat_chain_src(120))
  assert_eq(c30, 1)
  assert_eq(c120, 1)
  assert_false(t30)
  assert_false(t120)
  assert_true(w120 < w30 * 6)

  let (cb64, wb64, tb64) = measure_chain(make_balanced_chain_src(64))
  let (cb256, wb256, tb256) = measure_chain(make_balanced_chain_src(256))
  assert_eq(cb64, 1)
  assert_eq(cb256, 1)
  assert_false(tb64)
  assert_false(tb256)
  // 4x chain length scales linearly (< 6x, whereas quadratic O(N^2) would be ~16x)
  assert_true(wb256 < wb64 * 6)
}

///|
test "wb: Batch 1B canonical_bid path compression, cycle/OOB fail-closed, work closure, and large-source headroom" {
  // 1. Valid multi-hop redirect chain compresses all hops to canonical root
  {
    let idx = BindingIndex::new()
    let sc = idx.add_scope(None, None)
    for i in 0..<6 {
      ignore(idx.add_binding("f\{i}", Regular, BStructField, sc, false, "u"))
    }
    idx.binding_redirect[0] = 1
    idx.binding_redirect[1] = 2
    idx.binding_redirect[2] = 3
    idx.binding_redirect[3] = 4
    idx.binding_redirect[4] = 5
    assert_eq(idx.canonical_bid(0), 5)
    assert_false(idx.unification_truncated)
    for i in 0..<5 {
      assert_eq(idx.binding_redirect[i], 5)
    }
  }

  // 2. Redirect cycle fails closed without mutating redirects or looping forever
  {
    let idx = BindingIndex::new()
    let sc = idx.add_scope(None, None)
    for i in 0..<3 {
      ignore(idx.add_binding("c\{i}", Regular, BStructField, sc, false, "u"))
    }
    idx.binding_redirect[0] = 1
    idx.binding_redirect[1] = 2
    idx.binding_redirect[2] = 0
    ignore(idx.canonical_bid(0))
    assert_true(idx.unification_truncated)
    // Original cycle entries untouched (never compressed to unproven node)
    assert_eq(idx.binding_redirect[0], 1)
    assert_eq(idx.binding_redirect[1], 2)
    assert_eq(idx.binding_redirect[2], 0)
  }

  // 3. Out-of-bounds redirect target fails closed safely
  {
    let idx = BindingIndex::new()
    let sc = idx.add_scope(None, None)
    ignore(idx.add_binding("x", Regular, BStructField, sc, false, "u"))
    idx.binding_redirect[0] = 999
    ignore(idx.canonical_bid(0))
    assert_true(idx.unification_truncated)
  }

  // 4. Pre-exhausted work budget short-circuits build_binding_index & attach_binding_risks immediately
  {
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/exh\"\n"),
      ("/ws/app/a.cue", "package app\nport: 80\nx: port\n"),
    ])
    let snap = build_workspace_snapshot(
      [],
      Some(mem.to_module_fs()),
      ["/ws"],
      @eval.EvalLimits::default(),
    )
    let exh = BindingWorkBudget::new()
    exh.used = ADV_MAX_BINDING_WORK_STEPS
    let idx = build_binding_index(snap, work_budget=exh)
    assert_true(idx.work_budget.exhausted)
    assert_true(idx.unification_truncated)
    assert_eq(idx.occurrences.length(), 0)
  }

  // 5. Large-source calibration check (50 files matching bench_lsp.py large-source shape):
  //    Verify 10x extrapolation (500 files) stays well within workspace token/AST/work ceilings!
  let schema_src = "package schema\n#Endpoint: {\n\thost: string | *\"127.0.0.1\"\n\tport: int & >=1 & <=65535 | *8080\n}\n#Service: {\n\tname: string\n\tendpoint: #Endpoint\n\treplicas: int & >=1 & <=100 | *2\n\tenv: \"dev\" | \"staging\" | \"prod\" | *\"prod\"\n\tregion: string | *\"us-east-1\"\n\ttags: [string]: string\n}\nlet defaultTag = \"platform\"\ndefaultService: #Service & {\n\tname: \"baseline\"\n\tendpoint: port: 8080\n\ttags: owner: defaultTag\n}\n"
  let files : Array[(String, String)] = [
    ("/ws/cue.mod/module.cue", "module: \"example.com/benchws\"\n"),
    ("/ws/schema/types.cue", schema_src),
  ]
  for pkg_idx in 0..<10 {
    let pkg = "svc_\{pkg_idx}"
    for fi in 0..<5 {
      let b = StringBuilder()
      b.write_string(
        "package \{pkg}\nimport \"example.com/benchws/schema\"\nservice_\{pkg_idx}_\{fi}: schema.#Service & {\n\tname: \"\{pkg}-\{fi}\"\n\tendpoint: { host: \"10.0.0.1\", port: 8100 }\n\treplicas: 2\n\tenv: \"prod\"\n\ttags: tier: \"backend\"\n}\n",
      )
      b.write_string(
        "#Deployment_\{pkg_idx}_\{fi}: {\n\tcluster: \"prod\"\n\tnamespace: \"\{pkg}\"\n\tstrategy: {\n\t\ttype: *\"RollingUpdate\" | \"Recreate\"\n\t\tmaxUnavailable: int & >=0 & <=2 | *1\n\t\tmaxSurge: int & >=1 & <=4 | *1\n\t}\n\tresources: {\n\t\trequests: { cpu: string | *\"250m\", memory: string | *\"512Mi\" }\n\t\tlimits: { cpu: string | *\"1000m\", memory: string | *\"2Gi\" }\n\t}\n\tprobes: {\n\t\tliveness: { path: \"/healthz\", initialDelaySeconds: 10, periodSeconds: 15, timeoutSeconds: 3 }\n\t\treadiness: { path: \"/readyz\", initialDelaySeconds: 5, periodSeconds: 10, timeoutSeconds: 2 }\n\t}\n}\n",
      )
      for r in 0..<18 {
        b.write_string(
          "route_\{pkg_idx}_\{fi}_\{r}: {\n\tpath: \"/api/v1/\{pkg}/s\{fi}/r\{r}\"\n\tmethod: \"GET\" | \"POST\" | \"PUT\" | *\"GET\"\n\ttimeoutMs: int & >=50 & <=30000 | *250\n\tretries: int & >=0 & <=5 | *1\n\trateLimit: { burst: 20, rps: 100 }\n\ttelemetry: { metric: \"m\", sampleRate: 0.25 }\n}\n",
        )
      }
      files.push(("/ws/services/\{pkg}/file_\{fi}.cue", b.to_string()))
    }
  }
  let mem = @modsys.MemoryFs::from_files(files)
  let schema_doc : OpenDoc = {
    uri: "file:///ws/schema/types.cue",
    path: "/ws/schema/types.cue",
    norm_path: "/ws/schema/types.cue",
    version: 1,
    text: schema_src,
    line_index: LineIndex::new(schema_src),
  }
  let snap = build_workspace_snapshot(
    [schema_doc],
    Some(mem.to_module_fs()),
    ["/ws"],
    @eval.EvalLimits::default(),
  )
  assert_true(snap.complete)
  assert_eq(snap.files.length(), 51)
  let mut tot_toks : Int64 = 0L
  let mut tot_ast : Int64 = 0L
  for sf in snap.files {
    tot_toks += sf.raw_token_count.to_int64()
    tot_ast += sf.ast_node_count.to_int64()
  }
  // 10x extrapolation (500 files) must stay strictly below 75% of workspace caps!
  assert_true(tot_toks * 10L < ADV_MAX_WORKSPACE_TOKENS * 3L / 4L)
  assert_true(tot_ast * 10L < ADV_MAX_WORKSPACE_AST_NODES * 3L / 4L)
  // Two full binding builds (before + after rename) extrapolated 10x stay < 75% of 2M work budget!
  let wb = BindingWorkBudget::new()
  let idx1 = build_binding_index(snap, work_budget=wb)
  let idx2 = build_binding_index(snap, work_budget=wb)
  assert_false(idx1.unification_truncated)
  assert_false(idx2.unification_truncated)
  if wb.used.to_int64() * 10L >= ADV_MAX_BINDING_WORK_STEPS.to_int64() * 3L / 4L {
    fail(
      "large-source 51-file 2-pass work too high: wb.used=\{wb.used} (10x=\{wb.used.to_int64() * 10L}), tot_toks=\{tot_toks}, tot_ast=\{tot_ast}",
    )
  }
  // And actual rename of #Service succeeds across all 51 files!
  match
    rename_at_position(
      schema_doc,
      [schema_doc],
      Some(mem.to_module_fs()),
      ["/ws"],
      { line: 5, character: 0, },
      "#Workload",
      @eval.EvalLimits::default(),
    ) {
    Ok(edit) => assert_eq(edit.changes.length(), 51)
    Err(e) => fail("large-source calibration rename failed: \{e.message}")
  }
}

///|
test "wb: Batch 1B B1 manifest root cache, shared read_work_bytes cap, explicit root cap, and N1 exact 512-dir boundary" {
  let default_limits = @eval.EvalLimits::default()

  // 1. 500 subdirs sharing ONE ~900 KiB cue.mod/module.cue -> ALL-path spy proves module.cue read EXACTLY ONCE!
  {
    let big_manifest = "module: \"example.com/sharedmod\"\n// " +
      wb_make_exact_cue_file("pad", 900000)
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", big_manifest),
    ]
    for i in 0..<500 {
      let tag = if i < 10 {
        "00\{i}"
      } else if i < 100 {
        "0\{i}"
      } else {
        "\{i}"
      }
      files.push(("/ws/p\{tag}/a.cue", "package p\{tag}\nv: \{i}\n"))
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let manifest_reads : Ref[Int32] = { val: 0, }
    let total_reads : Ref[Int32] = { val: 0, }
    let spy_fs : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        total_reads.val += 1
        if p.has_suffix("module.cue") {
          manifest_reads.val += 1
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap = build_workspace_snapshot(
      [],
      Some(spy_fs),
      ["/ws"],
      default_limits,
    )
    assert_true(snap.complete)
    assert_false(snap.scan_truncated)
    assert_eq(manifest_reads.val, 1)
    assert_eq(snap.files.length(), 500)
    assert_eq(total_reads.val, 501) // 1 manifest + 500 business files
  }

  // 2. 25 distinct independent modules each with a ~950 KiB module.cue (> 17 MiB read_work_bytes):
  //    ALL-path spy proves manifest reading stops once read_work_bytes hits cap (<= 19 reads, NOT 25!).
  {
    let big_manifest_body = wb_make_exact_cue_file("pad", 950000)
    let files : Array[(String, String)] = []
    for i in 0..<25 {
      let tag = if i < 10 { "0\{i}" } else { "\{i}" }
      files.push(
        (
          "/ws/m\{tag}/cue.mod/module.cue",
          "module: \"example.com/m\{tag}\"\n// " + big_manifest_body,
        ),
      )
      files.push(("/ws/m\{tag}/a.cue", "package app\nv: \{i}\n"))
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let all_reads : Ref[Int32] = { val: 0, }
    let spy_fs : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        all_reads.val += 1
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap = build_workspace_snapshot(
      [],
      Some(spy_fs),
      ["/ws"],
      default_limits,
    )
    assert_true(snap.scan_truncated)
    assert_false(snap.complete)
    assert_true(all_reads.val <= 19)
  }

  // 3. Explicit workspace_roots with 600 distinct roots is capped at ADV_MAX_SCAN_DIRS (512)
  //    before scanning manifests for all 600 roots.
  {
    let roots : Array[String] = []
    let files : Array[(String, String)] = []
    for i in 0..<600 {
      let r = "/roots/r\{i}"
      roots.push(r)
      files.push(("\{r}/cue.mod/module.cue", "module: \"example.com/r\{i}\"\n"))
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let manifest_reads : Ref[Int32] = { val: 0, }
    let spy_fs : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        if p.has_suffix("module.cue") {
          manifest_reads.val += 1
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let snap = build_workspace_snapshot([], Some(spy_fs), roots, default_limits)
    assert_true(snap.scan_truncated)
    assert_true(manifest_reads.val <= ADV_MAX_SCAN_DIRS)
  }

  // 4. N1: Exact 512 directories (1 root + 511 subdirs, all ancestors already scanned) succeeds;
  //    513 directories (1 root + 512 subdirs) truncates!
  let files_512 : Array[(String, String)] = [
    ("/ws/cue.mod/module.cue", "module: \"example.com/exact512\"\n"),
    ("/ws/d000/a.cue", "package d000\nv: 1\n"),
  ]
  for i in 1..<511 {
    let tag = if i < 10 { "00\{i}" } else if i < 100 { "0\{i}" } else { "\{i}" }
    files_512.push(("/ws/d\{tag}/.keep", ""))
  }
  let mem_512 = @modsys.MemoryFs::from_files(files_512)
  let snap_512 = build_workspace_snapshot(
    [],
    Some(mem_512.to_module_fs()),
    ["/ws"],
    default_limits,
  )
  assert_true(snap_512.complete)
  assert_false(snap_512.scan_truncated)
  assert_eq(snap_512.files.length(), 1)

  let files_513 = files_512.copy()
  files_513.push(("/ws/d511/.keep", ""))
  let mem_513 = @modsys.MemoryFs::from_files(files_513)
  let snap_513 = build_workspace_snapshot(
    [],
    Some(mem_513.to_module_fs()),
    ["/ws"],
    default_limits,
  )
  assert_true(snap_513.scan_truncated)
  assert_false(snap_513.complete)
}

///|
test "wb: Batch 1B B2 embed_fields_cache metering/order/8-vs-9 parity and N2 shadowed builtins/imports/ancestors" {
  let default_limits = @eval.EvalLimits::default()

  // 1. 8 vs 9 embedded scopes (testing both direct path and embed_fields_cache path) +
  //    reversed embed order produce identical resolution & ambiguity rejection!
  let make_multi_embed_src = fn(n : Int32, reverse : Bool) -> String {
    let buf = StringBuilder()
    buf.write_string("package app\n")
    for i in 0..<n {
      buf.write_string("e\{i}: { u\{i}: \{i}, dup: \{i} }\n")
    }
    buf.write_string("consumer: {\n")
    if reverse {
      let mut i = n - 1
      while i >= 0 {
        buf.write_string("\te\{i}\n")
        i -= 1
      }
    } else {
      for i in 0..<n {
        buf.write_string("\te\{i}\n")
      }
    }
    buf.write_string("\tref_unique: u0\n\tref_dup: dup\n}\n")
    buf.to_string()
  }
  for n in [8, 9] {
    let src_fwd = make_multi_embed_src(n, false)
    let src_rev = make_multi_embed_src(n, true)
    let doc_fwd : OpenDoc = {
      uri: "file:///ws/app/a.cue",
      path: "/ws/app/a.cue",
      norm_path: "/ws/app/a.cue",
      version: 1,
      text: src_fwd,
      line_index: LineIndex::new(src_fwd),
    }
    let doc_rev : OpenDoc = {
      uri: "file:///ws/app/a.cue",
      path: "/ws/app/a.cue",
      norm_path: "/ws/app/a.cue",
      version: 1,
      text: src_rev,
      line_index: LineIndex::new(src_rev),
    }
    let snap_f = build_workspace_snapshot(
      [doc_fwd],
      None,
      ["/ws"],
      default_limits,
    )
    let snap_r = build_workspace_snapshot(
      [doc_rev],
      None,
      ["/ws"],
      default_limits,
    )
    let idx_f = build_binding_index(snap_f)
    let idx_r = build_binding_index(snap_r)
    assert_false(idx_f.unification_truncated)
    assert_false(idx_r.unification_truncated)
    match
      rename_at_position(
        doc_fwd,
        [doc_fwd],
        None,
        ["/ws"],
        { line: 1, character: 6, },
        "u0_renamed",
        default_limits,
      ) {
      Ok(edit) => assert_eq(edit.changes[0].1.length(), 2)
      Err(e) =>
        fail("unique embed field rename failed for n=\{n}: \{e.message}")
    }
    match
      rename_at_position(
        doc_rev,
        [doc_rev],
        None,
        ["/ws"],
        { line: 1, character: 6, },
        "u0_renamed",
        default_limits,
      ) {
      Ok(edit) => assert_eq(edit.changes[0].1.length(), 2)
      Err(e) =>
        fail(
          "reverse unique embed field rename failed for n=\{n}: \{e.message}",
        )
    }
    assert_true(
      rename_at_position(
        doc_fwd,
        [doc_fwd],
        None,
        ["/ws"],
        { line: 1, character: 13, },
        "dup2",
        default_limits,
      )
      is Err(_),
    )
    assert_true(
      rename_at_position(
        doc_rev,
        [doc_rev],
        None,
        ["/ws"],
        { line: 1, character: 13, },
        "dup2",
        default_limits,
      )
      is Err(_),
    )
  }

  // 2. B2 wide-field embed_fields_cache work metering: 12 embeds x 80 fields + 12 consumers
  //    charges proportionally to field count and fails closed with zero partial edits on tight budget.
  {
    let buf = StringBuilder()
    buf.write_string("package app\nport: 8080\n")
    for e in 0..<12 {
      buf.write_string("e\{e}: {")
      for f in 0..<80 {
        if f > 0 {
          buf.write_string(", ")
        }
        buf.write_string("f\{f}: \{f}")
      }
      buf.write_string("}\n")
    }
    for c in 0..<12 {
      buf.write_string("c\{c}: {\n")
      for e in 0..<12 {
        buf.write_string("\te\{e}\n")
      }
      buf.write_string("\tr0: f0\n\tr1: f1\n}\n")
    }
    let wide_src = buf.to_string()
    let wide_doc : OpenDoc = {
      uri: "file:///ws/app/wide.cue",
      path: "/ws/app/wide.cue",
      norm_path: "/ws/app/wide.cue",
      version: 1,
      text: wide_src,
      line_index: LineIndex::new(wide_src),
    }
    let snap = build_workspace_snapshot(
      [wide_doc],
      None,
      ["/ws"],
      default_limits,
    )
    let wb_full = BindingWorkBudget::new()
    let idx_full = build_binding_index(snap, work_budget=wb_full)
    assert_false(idx_full.unification_truncated)
    assert_true(wb_full.used > 10000)

    let wb_tight = BindingWorkBudget::new()
    wb_tight.used = ADV_MAX_BINDING_WORK_STEPS - 5000
    let idx_tight = build_binding_index(snap, work_budget=wb_tight)
    assert_true(idx_tight.work_budget.exhausted)
    assert_true(idx_tight.unification_truncated)
    match
      check_rename_target_safety(snap, idx_tight, wide_doc.uri, {
        line: 1,
        character: 0,
      }) {
      Err(err) => {
        assert_eq(err.kind, RequestFailed)
        assert_true(err.message.contains("work budget exceeded"))
      }
      Ok(_) => fail("expected tight work budget to reject rename fail-closed")
    }
  }

  // 3. N2: Shadowed scalar builtins (`int`, `string`), shadowed implicit import, and ancestor 9-embed
  let shadow_int_src =
    #|package app
    #|obj: { port: 80 }
    #|int: [obj]
    #|x: int & [{ port: 80 }]
    #|
  let d_int : OpenDoc = {
    uri: "file:///ws/app/si.cue",
    path: "/ws/app/si.cue",
    norm_path: "/ws/app/si.cue",
    version: 1,
    text: shadow_int_src,
    line_index: LineIndex::new(shadow_int_src),
  }
  assert_true(
    rename_at_position(
      d_int,
      [d_int],
      None,
      ["/ws"],
      { line: 1, character: 7, },
      "listen",
      default_limits,
    )
    is Err(_),
  )

  let shadow_str_src =
    #|package app
    #|obj: { port: 80 }
    #|let string = obj
    #|y: string & { port: 80 }
    #|
  let d_str : OpenDoc = {
    uri: "file:///ws/app/ss.cue",
    path: "/ws/app/ss.cue",
    norm_path: "/ws/app/ss.cue",
    version: 1,
    text: shadow_str_src,
    line_index: LineIndex::new(shadow_str_src),
  }
  assert_true(
    rename_at_position(
      d_str,
      [d_str],
      None,
      ["/ws"],
      { line: 1, character: 7, },
      "listen",
      default_limits,
    )
    is Err(_),
  )

  let main_src = "package app\nimport \"example.com/impshadow/dep\"\nouter: dep.val\ninner: {\n\tlet dep = { val: 2 }\n\tx: dep.val\n}\n"
  let mem_imp = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/impshadow\"\n"),
    ("/ws/dep/d.cue", "package dep\nval: 1\n"),
    ("/ws/app/main.cue", main_src),
  ])
  let d_main : OpenDoc = {
    uri: "file:///ws/app/main.cue",
    path: "/ws/app/main.cue",
    norm_path: "/ws/app/main.cue",
    version: 1,
    text: main_src,
    line_index: LineIndex::new(main_src),
  }
  match
    rename_at_position(
      d_main,
      [d_main],
      Some(mem_imp.to_module_fs()),
      ["/ws"],
      { line: 4, character: 5, },
      "local_dep",
      default_limits,
    ) {
    Ok(edit) => {
      assert_eq(edit.changes.length(), 1)
      assert_eq(edit.changes[0].1.length(), 2)
    }
    Err(e) => fail("shadowed local `let dep` rename failed: \{e.message}")
  }

  let anc_files : Array[(String, String)] = [
    ("/ws/cue.mod/module.cue", "module: \"example.com/anc9\"\n"),
    ("/ws/base.cue", "package app\ne0: { a0: 1, shared: 1 }\n"),
  ]
  let child_buf = StringBuilder()
  child_buf.write_string("package app\n")
  for i in 1..<9 {
    child_buf.write_string("e\{i}: { a\{i}: \{i}, shared: \{i} }\n")
  }
  child_buf.write_string("box: {\n")
  for i in 0..<9 {
    child_buf.write_string("\te\{i}\n")
  }
  child_buf.write_string("\tuse_anc: a0\n\tuse_shared: shared\n}\n")
  anc_files.push(("/ws/sub/child.cue", child_buf.to_string()))
  let mem_anc = @modsys.MemoryFs::from_files(anc_files)
  let d_base : OpenDoc = {
    uri: "file:///ws/base.cue",
    path: "/ws/base.cue",
    norm_path: "/ws/base.cue",
    version: 1,
    text: "package app\ne0: { a0: 1, shared: 1 }\n",
    line_index: LineIndex::new("package app\ne0: { a0: 1, shared: 1 }\n"),
  }
  match
    rename_at_position(
      d_base,
      [d_base],
      Some(mem_anc.to_module_fs()),
      ["/ws"],
      { line: 1, character: 6, },
      "anc_a0",
      default_limits,
    ) {
    Ok(edit) => assert_eq(edit.changes.length(), 2)
    Err(e) => fail("ancestor unique 9-embed rename failed: \{e.message}")
  }
  assert_true(
    rename_at_position(
      d_base,
      [d_base],
      Some(mem_anc.to_module_fs()),
      ["/ws"],
      { line: 1, character: 13, },
      "shared2",
      default_limits,
    )
    is Err(_),
  )
}

///|
test "wb: Batch 1B B3 malformed module.cue ParseError marks workspace incomplete and prevents falling through to parent module" {
  let default_limits = @eval.EvalLimits::default()

  // 1. Root module.cue syntax error (`module: {`) marks snapshot incomplete;
  //    prepareRename returns None and rename returns RequestFailed!
  {
    let app_src = "package app\n#Svc: { port: int }\n"
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: {\n"),
      ("/ws/app/a.cue", app_src),
    ])
    let doc : OpenDoc = {
      uri: "file:///ws/app/a.cue",
      path: "/ws/app/a.cue",
      norm_path: "/ws/app/a.cue",
      version: 1,
      text: app_src,
      line_index: LineIndex::new(app_src),
    }
    let snap = build_workspace_snapshot(
      [doc],
      Some(mem.to_module_fs()),
      ["/ws"],
      default_limits,
    )
    assert_false(snap.complete)
    assert_true(!snap.dir_errors.is_empty())
    assert_eq(
      prepare_rename_at_position(
        doc,
        [doc],
        Some(mem.to_module_fs()),
        ["/ws"],
        { line: 1, character: 0, },
        default_limits,
      ),
      None,
    )
    match
      rename_at_position(
        doc,
        [doc],
        Some(mem.to_module_fs()),
        ["/ws"],
        { line: 1, character: 0, },
        "#Service",
        default_limits,
      ) {
      Ok(_) => fail("expected malformed root module.cue to reject rename")
      Err(err) => {
        assert_eq(err.kind, RequestFailed)
        assert_true(err.message.contains("incomplete workspace"))
      }
    }
  }

  // 2. Valid parent module `/ws` + broken nested module `/ws/sub` (`module: {`):
  //    `/ws/sub/app/use.cue` MUST NOT inherit parent `/ws` manifest identity,
  //    snapshot is incomplete, AND broken `/ws/sub/cue.mod/module.cue` is read EXACTLY ONCE!
  let parent_schema = "package schema\n#Svc: { port: int }\n"
  let sub_use = "package app\nimport \"example.com/parent/schema\"\nx: schema.#Svc\n"
  let sub_other = "package other\ny: 1\n"
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/parent\"\n"),
    ("/ws/schema/s.cue", parent_schema),
    ("/ws/sub/cue.mod/module.cue", "module: {\n"),
    ("/ws/sub/app/use.cue", sub_use),
    ("/ws/sub/other/o.cue", sub_other),
  ])
  let base_fs = mem.to_module_fs()
  let broken_reads : Ref[Int32] = { val: 0, }
  let spy_fs : @modsys.ModuleFs = {
    read_file: fn(p, lim) {
      if p == "/ws/sub/cue.mod/module.cue" {
        broken_reads.val += 1
      }
      (base_fs.read_file)(p, lim)
    },
    list_dir: base_fs.list_dir,
    path_kind: base_fs.path_kind,
  }
  let snap = build_workspace_snapshot([], Some(spy_fs), ["/ws"], default_limits)
  assert_false(snap.complete)
  assert_true(!snap.dir_errors.is_empty())
  assert_eq(broken_reads.val, 1)

  let mut saw_parent = false
  let mut saw_sub = false
  for sf in snap.files {
    if sf.norm_path == "/ws/schema/s.cue" {
      saw_parent = true
      assert_eq(sf.manifest_root, Some("/ws"))
      assert_eq(sf.import_prefix, Some("example.com/parent"))
    } else if sf.norm_path.has_prefix("/ws/sub/") {
      saw_sub = true
      assert_eq(sf.manifest_root, None)
      assert_eq(sf.import_prefix, None)
      assert_true(sf.resolved_imports.is_empty())
    }
  }
  assert_true(saw_parent)
  assert_true(saw_sub)
}
