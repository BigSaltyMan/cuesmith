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
test "wb: build_indexed_doc_unit matches separate lex/parse and BindingIndex work budget fails closed" {
  // 1. Single-lex build_indexed_doc_unit matches TokenIndex::from_tokens + build_parsed_doc_unit
  let src = "package demo\n// doc comment\n#Svc: {\n\tport: int | *8080\n}\n"
  let (tok_idx, unit) = match
    build_indexed_doc_unit("file:///ws/a.cue", "/ws/a.cue", src) {
    Ok(pair) => pair
    Err(e) => fail("build_indexed_doc_unit failed: \{e.message()}")
  }
  let separate_unit = match
    build_parsed_doc_unit("file:///ws/a.cue", "/ws/a.cue", src) {
    Ok(u) => u
    Err(e) => fail("build_parsed_doc_unit failed: \{e.message()}")
  }
  assert_true(tok_idx.tokens.length() > 5)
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
