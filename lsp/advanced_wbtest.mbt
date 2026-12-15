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
}
