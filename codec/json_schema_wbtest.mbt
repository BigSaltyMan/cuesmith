// Third-Party Test Vectors & Fixtures Notice (`SPDX-License-Identifier: MIT`):
// This whitebox test file incorporates test vectors and adapted fixtures from
// the official JSON Schema Test Suite
// (`https://github.com/json-schema-org/JSON-Schema-Test-Suite`, pinned commit
// `55719286`, Copyright (c) 2012 Julian Berman, licensed under the MIT License;
// see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`), specifically:
// - `tests/draft2020-12/optional/format/hostname.json` (58 verbatim vectors)
// - `tests/draft2020-12/optional/format/idn-hostname.json` (92 verbatim vectors)
// - `tests/draft2020-12/optional/format/idn-email.json` (18 verbatim vectors)
// - `tests/draft2020-12/ref.json` (URN `urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed` URI-resolution case)
// - `remotes/draft2020-12/metaschema-no-validation.json` and
//   `remotes/draft2020-12/metaschema-optional-vocabulary.json` (adapted fixtures)
// Distributed in Git source and Mooncakes `.zip` test files (not compiled into
// release CLI binaries or Web IDE JS bundles). All remaining test code is
// licensed under Apache-2.0.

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

///|
test "Wave 3 multi-doc node keys, external_sources canonicalization, and owning resource isolation" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())

  // 1. make_node_key isolates root ("") from external doc_id
  assert_eq(make_node_key("", []), "#")
  assert_eq(make_node_key("", ["$defs", "foo"]), "#/$defs/foo")
  assert_eq(
    make_node_key("http://localhost:1234/a.json", []),
    "http://localhost:1234/a.json#",
  )
  assert_eq(
    make_node_key("http://localhost:1234/a.json", ["$defs", "foo"]),
    "http://localhost:1234/a.json#/$defs/foo",
  )

  // 2. build_external_sources_map strips empty `#` and normalizes dot segments,
  //    without parsing JSON values; rejects bad keys cleanly.
  let raw : Map[String, String] = Map([
    ("HTTP://localhost:1234/dir/../a.json#", "{not valid json at all!"),
    (
      "urn:uuid:1111", "{\"$schema\":\"http://json-schema.org/draft-04/schema#\"}",
    ),
  ])
  let canon = build_external_sources_map(Some(raw), budget)
  assert_true(canon.contains("http://localhost:1234/a.json"))
  assert_true(canon.contains("urn:uuid:1111"))

  let bad_frag : Map[String, String] = Map([
    ("http://localhost:1234/a.json#foo", "{}"),
  ])
  let mut got_bad_frag = false
  try {
    let _ = build_external_sources_map(Some(bad_frag), budget)
  } catch {
    SchemaError(err) => {
      assert_eq(err.kind, InvalidArg)
      got_bad_frag = true
    }
  }
  assert_true(got_bad_frag)

  let bad_rel : Map[String, String] = Map([("a/b.json", "{}")])
  let mut got_bad_rel = false
  try {
    let _ = build_external_sources_map(Some(bad_rel), budget)
  } catch {
    SchemaError(err) => {
      assert_eq(err.kind, InvalidArg)
      got_bad_rel = true
    }
  }
  assert_true(got_bad_rel)

  // 3. resolve_owning_resource_in never leaks root ("") when inside an external doc
  let store = SchemaResourceStore::new(None, budget)
  store.doc_root_resource[""] = "https://example.com/root.json"
  store.doc_root_resource["http://localhost:1234/ext.json"] = "http://localhost:1234/ext-canon.json"
  store.node_to_resource["#"] = "https://example.com/root.json"
  store.node_to_resource["http://localhost:1234/ext.json#"] = "http://localhost:1234/ext-canon.json"
  assert_eq(
    resolve_owning_resource_in(store, "http://localhost:1234/ext.json", [
      "unindexed", "sub",
    ]),
    "http://localhost:1234/ext-canon.json",
  )
}

///|
test "Wave 4 built-in meta-schemas lookup, zero-byte-charge, budget limits, and http/https Draft-07 aliasing" {
  // 1. All 11 official URIs resolve offline; unknown URIs return None
  let builtin_uris = [
    "http://json-schema.org/draft-07/schema", "https://json-schema.org/draft-07/schema",
    "https://json-schema.org/draft/2020-12/schema", "https://json-schema.org/draft/2020-12/meta/core",
    "https://json-schema.org/draft/2020-12/meta/applicator", "https://json-schema.org/draft/2020-12/meta/unevaluated",
    "https://json-schema.org/draft/2020-12/meta/validation", "https://json-schema.org/draft/2020-12/meta/meta-data",
    "https://json-schema.org/draft/2020-12/meta/format-annotation", "https://json-schema.org/draft/2020-12/meta/format-assertion",
    "https://json-schema.org/draft/2020-12/meta/content",
  ]
  for u in builtin_uris {
    assert_true(lookup_builtin_metaschema(u) is Some(_))
  }
  assert_true(
    lookup_builtin_metaschema("http://json-schema.org/draft-04/schema") is None,
  )
  assert_true(
    lookup_builtin_metaschema("https://json-schema.org/draft/2019-09/schema")
    is None,
  )
  assert_true(lookup_builtin_metaschema("file:///etc/passwd") is None)
  assert_true(
    lookup_builtin_metaschema("https://example.com/custom.json") is None,
  )

  // 2. Built-in meta-schemas are NOT charged against caller max_source_bytes
  let tiny_source_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 200,
  }
  let tiny_cfg = @eval.EvalConfig::new(limits=tiny_source_limits)
  let d7_probe = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"https://json-schema.org/draft-07/schema#\"}"
  let d20_probe = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"https://json-schema.org/draft/2020-12/schema\"}"
  assert_true(
    vet_json_schema_with_config(d7_probe, "{\"type\":\"string\"}", tiny_cfg)
    is Ok(_),
  )
  assert_true(
    vet_json_schema_with_config(d20_probe, "{\"type\":\"string\"}", tiny_cfg)
    is Ok(_),
  )
  match import_json_schema(d7_probe, limits=tiny_source_limits) {
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].format_path(), "properties.enum.uniqueItems")
    }
    Ok(_) => fail("unbounded meta-schema enum is not portable")
  }
  // Preserve the original zero-byte-charge contract on an actual supported
  // fragment of the same large built-in resource, over both URI aliases.
  for
    uri in [
      "http://json-schema.org/draft-07/schema#", "https://json-schema.org/draft-07/schema#",
    ] {
    let fragment = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"\{uri}/definitions/nonNegativeInteger\"}"
    match import_json_schema(fragment, limits=tiny_source_limits) {
      Ok(cue_src) => assert_true(@syntax.parse_file(cue_src) is Ok(_))
      Err(errs) =>
        fail(
          "supported offline fragment with tight max_source_bytes: \{errs[0].message}",
        )
    }
  }

  // 3. Built-in meta-schemas still respect max_depth and max_eval_steps
  let shallow_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 2,
  }
  let shallow_cfg = @eval.EvalConfig::new(limits=shallow_limits)
  match
    vet_json_schema_with_config(d20_probe, "{\"type\":\"string\"}", shallow_cfg) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit under max_depth=2")
  }
  let few_steps_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 20,
  }
  let few_steps_cfg = @eval.EvalConfig::new(limits=few_steps_limits)
  match
    vet_json_schema_with_config(
      d20_probe, "{\"type\":\"string\"}", few_steps_cfg,
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit under max_eval_steps=20")
  }

  // 4. Direct import_json_schema & vet on canonical official meta-schema texts
  for
    meta_src in [
      DRAFT07_METASCHEMA_JSON,
      DRAFT2020_12_METASCHEMA_JSON,
      DRAFT2020_12_META_UNEVALUATED_JSON,
    ] {
    match import_json_schema(meta_src) {
      Ok(cue_src) => {
        assert_eq(meta_src, DRAFT2020_12_META_UNEVALUATED_JSON)
        assert_true(@syntax.parse_file(cue_src) is Ok(_))
      }
      Err(errs) => {
        assert_true(meta_src != DRAFT2020_12_META_UNEVALUATED_JSON)
        assert_eq(errs[0].kind, InvalidArg)
        let expected_path = if meta_src == DRAFT07_METASCHEMA_JSON {
          "properties.enum.uniqueItems"
        } else {
          "properties.type.anyOf.1.uniqueItems"
        }
        assert_eq(errs[0].format_path(), expected_path)
      }
    }
    assert_true(
      vet_json_schema_with_config(
        meta_src,
        "{\"type\":\"integer\",\"minimum\":0}",
        @eval.EvalConfig::default(),
      )
      is Ok(_),
    )
    match
      vet_json_schema_with_config(
        meta_src,
        "{\"type\":1,\"unevaluatedProperties\":1}",
        @eval.EvalConfig::default(),
      ) {
      Err(errs) => assert_true(!errs.is_empty())
      Ok(_) => fail("expected invalid schema instance to fail meta-schema vet")
    }
  }
}

///|
test "ECMA-262 /u regex lowering, class rules, script aliases, and export strictness" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())

  // 1. Exact lowered RE2 output for General Categories, Scripts, binary props, and \c
  let cases = [
    ("\\p{Letter}", "\\p{L}"),
    ("\\p{digit}", "\\p{Nd}"),
    ("\\p{gc=Punctuation}", "\\p{P}"),
    ("\\p{General_Category=Decimal_Number}", "\\p{Nd}"),
    ("\\p{Script=Latin}", "\\p{Latin}"),
    ("\\p{sc=Grek}", "\\p{Greek}"),
    ("\\p{sc=Hani}", "\\p{Han}"),
    ("\\p{sc=Zyyy}", "\\p{Common}"),
    ("\\p{sc=Zinh}", "\\p{Inherited}"),
    ("\\p{sc=Qaai}", "\\p{Inherited}"),
    ("\\p{sc=Qaac}", "\\p{Coptic}"),
    ("\\p{sc=Plrd}", "\\p{Miao}"),
    ("\\p{Cased_Letter}", "(?:\\p{Lu}|\\p{Ll}|\\p{Lt})"),
    ("\\p{gc=LC}", "(?:\\p{Lu}|\\p{Ll}|\\p{Lt})"),
    ("\\P{LC}", "[^\\p{Lu}\\p{Ll}\\p{Lt}]"),
    ("[\\p{LC}]", "[\\p{Lu}\\p{Ll}\\p{Lt}]"),
    ("[^\\p{Cased_Letter}0-9]", "[^\\p{Lu}\\p{Ll}\\p{Lt}0-9]"),
    ("\\p{Assigned}", "\\P{Cn}"),
    ("\\P{Assigned}", "\\p{Cn}"),
    ("\\p{ASCII}", "[[:ascii:]]"),
    ("\\P{ASCII}", "[[:^ascii:]]"),
    ("[\\p{ASCII}]", "[[:ascii:]]"),
    ("[\\P{ASCII}]", "[[:^ascii:]]"),
    ("\\p{Any}", "\\p{Any}"),
    ("\\cA", "\\x01"),
    ("\\cC", "\\x03"),
    ("\\cc", "\\x03"),
    ("\\cZ", "\\x1a"),
    ("\\cz", "\\x1a"),
    ("[\\cA-\\cZ]", "[\\x01-\\x1a]"),
    ("[a\\p{digit}\\cC]", "[a\\p{Nd}\\x03]"),
  ]
  for tc in cases {
    let (raw, expected) = tc
    let lowered = import_portable_regex(raw, ["pattern"], budget)
    assert_eq(lowered, expected)
  }

  // 2. Invalid ECMA-262 /u escapes fail closed with InvalidArg
  let bad_import = [
    "\\p{^L}", "\\pL", "\\p", "\\p{}", "\\p{L", "\\p{Latin}", "\\p{Grek}", "\\p{letter}",
    "\\p{Digit}", "\\p{Emoji}", "\\p{scx=Latn}", "\\p{Script_Extensions=Latin}",
    "\\p{gc=ASCII}", "\\p{gc=Assigned}", "\\p{gc=L=M}", "\\p{sc=latin}", "\\c", "\\c1",
    "\\c_", "[\\c_]", "[\\p{L}-a]", "[a-\\p{L}]", "[\\p{L}--a]", "[a\\P{LC}]",
  ]
  for raw in bad_import {
    let mut got_err = false
    try {
      let _ = import_portable_regex(raw, ["pattern"], budget)
    } catch {
      SchemaError(err) => {
        assert_eq(err.kind, InvalidArg)
        got_err = true
      }
    }
    assert_true(got_err)
  }

  // 3. Export validation keeps \p, \P, \c strictly rejected
  for raw in ["\\p{L}", "\\P{L}", "\\p{Greek}", "[\\p{L}]", "\\cC", "[\\cC]"] {
    let mut got_err = false
    validate_export_portable_regex(raw, ["a"], budget) catch {
      SchemaError(err) => {
        assert_eq(err.kind, InvalidArg)
        got_err = true
      }
    }
    assert_true(got_err)
  }
}

///|
test "Wave 6 content annotations collection, valid-only branch propagation, and contentSchema omission without contentMediaType" {
  let cfg = @eval.EvalConfig::default()

  // 1. Collect exact ContentAnnotation fields across nested properties
  let s_props =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "properties": {
    #|    "blob": {
    #|      "type": "string",
    #|      "contentEncoding": "base64",
    #|      "contentMediaType": "application/json",
    #|      "contentSchema": { "type": "object" }
    #|    },
    #|    "encOnly": {
    #|      "type": "string",
    #|      "contentEncoding": "base64",
    #|      "contentSchema": { "type": "integer" }
    #|    },
    #|    "csOnly": {
    #|      "type": "string",
    #|      "contentSchema": { "type": "integer" }
    #|    }
    #|  }
    #|}
  let inst_props = "{\"blob\":\"not-json\",\"encOnly\":\"!not-b64!\",\"csOnly\":\"ignored\"}"
  match eval_json_schema_direct_with_annotations(s_props, inst_props, cfg) {
    Err(errs) => fail("unexpected error: \{errs[0].message}")
    Ok((_, ann)) => {
      // Only `blob` and `encOnly` emit annotations; `csOnly` emits NONE.
      assert_eq(ann.content_annotations.length(), 2)
      let a0 = ann.content_annotations[0]
      assert_eq(a0.instance_path, ["blob"])
      assert_eq(a0.schema_path, ["properties", "blob"])
      assert_eq(a0.content_encoding, Some("base64"))
      assert_eq(a0.content_media_type, Some("application/json"))
      assert_true(a0.content_schema is Some(_))

      let a1 = ann.content_annotations[1]
      assert_eq(a1.instance_path, ["encOnly"])
      assert_eq(a1.schema_path, ["properties", "encOnly"])
      assert_eq(a1.content_encoding, Some("base64"))
      assert_eq(a1.content_media_type, None)
      // contentSchema MUST be omitted when sibling contentMediaType is absent
      assert_true(a1.content_schema is None)
    }
  }

  // 2. Valid-only branch propagation across anyOf / oneOf / not / if-then-else
  let s_branches =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "anyOf": [
    #|    { "type": "integer", "contentEncoding": "base64" },
    #|    { "type": "string", "minLength": 100, "contentEncoding": "base64" },
    #|    { "type": "string", "minLength": 2, "contentMediaType": "application/json" }
    #|  ],
    #|  "oneOf": [
    #|    { "type": "string", "maxLength": 1, "contentEncoding": "7bit" },
    #|    { "type": "string", "minLength": 2, "contentEncoding": "base64url" }
    #|  ],
    #|  "not": { "type": "integer", "contentEncoding": "base64" },
    #|  "if": { "type": "string", "minLength": 2, "contentEncoding": "7bit" },
    #|  "then": { "contentMediaType": "application/problem+json" },
    #|  "else": { "contentMediaType": "application/octet-stream" }
    #|}
  match eval_json_schema_direct_with_annotations(s_branches, "\"ok\"", cfg) {
    Err(errs) => fail("unexpected error: \{errs[0].message}")
    Ok((_, ann)) => {
      // Only anyOf[2], oneOf[1], if, then should remain (4 annotations)
      assert_eq(ann.content_annotations.length(), 4)
      assert_eq(ann.content_annotations[0].schema_path, ["anyOf", "2"])
      assert_eq(
        ann.content_annotations[0].content_media_type,
        Some("application/json"),
      )
      assert_eq(ann.content_annotations[1].schema_path, ["oneOf", "1"])
      assert_eq(ann.content_annotations[1].content_encoding, Some("base64url"))
      assert_eq(ann.content_annotations[2].schema_path, ["if"])
      assert_eq(ann.content_annotations[2].content_encoding, Some("7bit"))
      assert_eq(ann.content_annotations[3].schema_path, ["then"])
      assert_eq(
        ann.content_annotations[3].content_media_type,
        Some("application/problem+json"),
      )
    }
  }

  // 3. Non-string instances do not emit content annotations
  match
    eval_json_schema_direct_with_annotations(
      "{\"contentEncoding\":\"base64\",\"contentMediaType\":\"application/json\"}",
      "42", cfg,
    ) {
    Err(errs) => fail("unexpected error: \{errs[0].message}")
    Ok((_, ann)) => assert_eq(ann.content_annotations.length(), 0)
  }
}

///|
test "Wave 7 offline $schema resolution, Draft2020VocabSet defaults, cycle detection, and fail-closed checks" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let dummy_span : @syntax.Span = {
    start: @syntax.Position::{ offset: 0, line: 1, column: 1, },
    end: @syntax.Position::{ offset: 0, line: 1, column: 1, },
  }

  let def20 = default_draft2020_vocab_set()
  assert_false(def20.is_custom)
  assert_false(def20.format_assertion)
  assert_true(
    def20.core &&
    def20.applicator &&
    def20.unevaluated &&
    def20.validation &&
    def20.meta_data &&
    def20.format_annotation &&
    def20.content,
  )
  let def07 = default_draft07_vocab_set()
  assert_false(def07.is_custom)
  assert_false(def07.format_assertion)
  assert_true(
    def07.core &&
    def07.applicator &&
    def07.unevaluated &&
    def07.validation &&
    def07.meta_data &&
    def07.format_annotation &&
    def07.content,
  )

  // Adapted from JSON-Schema-Test-Suite@55719286 (`remotes/draft2020-12/metaschema-no-validation.json`
  // and `remotes/draft2020-12/metaschema-optional-vocabulary.json`; Copyright (c)
  // 2012 Julian Berman, MIT; see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`).
  let no_val_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/metaschema-no-validation.json",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/applicator": true
    #|  }
    #|}
  let opt_vocab_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/metaschema-optional-vocabulary.json",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/validation": true,
    #|    "http://localhost:1234/draft/2020-12/vocab/custom": false
    #|  }
    #|}
  let chained_meta =
    #|{
    #|  "$schema": "http://localhost:1234/draft2020-12/metaschema-no-validation.json"
    #|}
  let cycle_a = "{\"$schema\":\"https://example.com/cycle-b.json\"}"
  let cycle_b = "{\"$schema\":\"https://example.com/cycle-a.json\"}"
  let fmt_true = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":true}}"
  let fmt_false = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":false}}"
  let no_core = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/validation\":true}}"
  let false_core = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":false}}"
  let req_unknown = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://example.com/unknown\":true}}"
  let bad_bool_meta = "true"
  let d7_with_vocab = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true}}"

  let ext : Map[String, String] = Map([
    (
      "http://localhost:1234/draft2020-12/metaschema-no-validation.json", no_val_meta,
    ),
    (
      "http://localhost:1234/draft2020-12/metaschema-optional-vocabulary.json", opt_vocab_meta,
    ),
    ("https://example.com/chained.json", chained_meta),
    ("https://example.com/cycle-a.json", cycle_a),
    ("https://example.com/cycle-b.json", cycle_b),
    ("https://example.com/fmt-true.json", fmt_true),
    ("https://example.com/fmt-false.json", fmt_false),
    ("https://example.com/no-core.json", no_core),
    ("https://example.com/false-core.json", false_core),
    ("https://example.com/req-unknown.json", req_unknown),
    ("https://example.com/bool-meta.json", bad_bool_meta),
    ("https://example.com/d7-vocab.json", d7_with_vocab),
  ])
  let store = SchemaResourceStore::new(Some(ext), budget)

  // Trailing '#' normalizes and resolves to the same custom meta-schema
  let (d1, v1) = resolve_dialect_and_vocab_in(
    store,
    "http://localhost:1234/draft2020-12/metaschema-no-validation.json#",
    ["$schema"],
    dummy_span,
    budget,
    [],
  )
  assert_true(d1 == Draft2020_12)
  assert_true(v1.is_custom)
  assert_true(v1.core && v1.applicator)
  assert_false(v1.validation || v1.unevaluated || v1.content)

  let (d2, v2) = resolve_dialect_and_vocab_in(
    store,
    "http://localhost:1234/draft2020-12/metaschema-optional-vocabulary.json",
    ["$schema"],
    dummy_span,
    budget,
    [],
  )
  assert_true(d2 == Draft2020_12)
  assert_true(v2.is_custom && v2.core && v2.validation)
  assert_false(v2.applicator)

  // Chained meta-schema without $vocabulary inherits parent vocab set
  let (d3, v3) = resolve_dialect_and_vocab_in(
    store,
    "https://example.com/chained.json",
    ["$schema"],
    dummy_span,
    budget,
    [],
  )
  assert_true(d3 == Draft2020_12)
  assert_true(v3.is_custom && v3.core && v3.applicator)
  assert_false(v3.validation)

  // Cyclic $schema raises CycleError
  let cyc_res : Result[(JsonSchemaDialect, Draft2020VocabSet), SchemaError] = Ok(
    resolve_dialect_and_vocab_in(
      store,
      "https://example.com/cycle-a.json",
      ["$schema"],
      dummy_span,
      budget,
      [],
    ),
  ) catch {
    e => Err(e)
  }
  match cyc_res {
    Err(SchemaError(e)) => assert_eq(e.kind, CycleError)
    Ok(_) => fail("expected CycleError for cyclic $schema")
  }

  // Core §8.1.2: presence of recognized vocabularies enables them even with `false`
  for
    fmt_uri in [
      "https://example.com/fmt-true.json", "https://example.com/fmt-false.json",
    ] {
    let (df, vf) = resolve_dialect_and_vocab_in(
      store,
      fmt_uri,
      ["$schema"],
      dummy_span,
      budget,
      [],
    )
    assert_true(df == Draft2020_12)
    assert_true(vf.is_custom && vf.core && vf.format_assertion)
    assert_false(vf.validation || vf.format_annotation || vf.applicator)
  }

  // Fail-closed InvalidArg cases
  for
    bad_uri in [
      "https://example.com/no-core.json", "https://example.com/false-core.json",
      "https://example.com/req-unknown.json", "https://example.com/bool-meta.json",
      "https://example.com/d7-vocab.json", "file:///etc/passwd", "https://example.com/unmapped.json",
      "https://json-schema.org/draft/2020-12/schema#frag",
    ] {
    let res : Result[(JsonSchemaDialect, Draft2020VocabSet), SchemaError] = Ok(
      resolve_dialect_and_vocab_in(
        store,
        bad_uri,
        ["$schema"],
        dummy_span,
        budget,
        [],
      ),
    ) catch {
      e => Err(e)
    }
    match res {
      Err(SchemaError(e)) => assert_eq(e.kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg for `\{bad_uri}`")
    }
  }
}

///|
test "Wave 8 pure-MoonBit format validators, Draft-07 vs 2020-12, IDNA guard, and budget" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())

  // IDNA Wave 9 implemented: is_unimplemented_idna_format returns false for all formats
  for
    f in [
      "hostname", "idn-hostname", "idn-email", "date", "time", "date-time", "duration",
      "uuid", "ipv4", "ipv6", "email", "uri", "uri-reference", "iri", "iri-reference",
      "uri-template", "json-pointer", "relative-json-pointer", "regex", "unknown",
    ] {
    assert_false(is_unimplemented_idna_format(f))
  }

  // Unknown formats pass through
  assert_true(
    validate_json_schema_format("custom-fmt", "anything", Draft2020_12, budget)
    is Ok(_),
  )

  // date
  for
    ok_d in [
      "2024-02-29", "2000-02-29", "0000-01-01", "9999-12-31", "1582-10-10",
    ] {
    assert_true(
      validate_json_schema_format("date", ok_d, Draft2020_12, budget) is Ok(_),
    )
  }
  for
    bad_d in [
      "2023-02-29", "1900-02-29", "2024-04-31", "2024-13-01", "2024-00-10", "2024-01-00",
      "24-01-01", "2024-01-01\n", " 2024-01-01", "٢٠٢٤-٠١-٠١", "2024/01/01",
    ] {
    assert_true(
      validate_json_schema_format("date", bad_d, Draft2020_12, budget) is Err(_),
    )
  }

  // time (including leap second UTC 23:59)
  for
    ok_t in [
      "00:00:00Z", "23:59:59z", "12:34:56.789+02:30", "23:59:60Z", "23:59:60+00:00",
      "23:59:60-00:00", "00:59:60+01:00", "15:59:60-08:00",
    ] {
    assert_true(
      validate_json_schema_format("time", ok_t, Draft2020_12, budget) is Ok(_),
    )
  }
  for
    bad_t in [
      "22:59:60Z", "23:58:60Z", "12:00:00", "12:00:00.Z", "12:00:00,5Z", "24:00:00Z",
      "12:60:00Z", "12:00:61Z", "12:00:00+24:00", "12:00:00+00:60", "12:00:00Z\n",
    ] {
    assert_true(
      validate_json_schema_format("time", bad_t, Draft2020_12, budget) is Err(_),
    )
  }

  // date-time
  for
    ok_dt in [
      "2024-02-29T23:59:60Z", "2024-02-29t00:59:60+01:00", "1582-10-10T00:00:00-05:00",
    ] {
    assert_true(
      validate_json_schema_format("date-time", ok_dt, Draft2020_12, budget)
      is Ok(_),
    )
  }
  for
    bad_dt in [
      "2024-02-29 12:00:00Z", "2023-02-29T12:00:00Z", "2024-02-29T22:59:60Z", "2024-02-29T12:00:00",
    ] {
    assert_true(
      validate_json_schema_format("date-time", bad_dt, Draft2020_12, budget)
      is Err(_),
    )
  }

  // duration (Draft 2020-12 strict; Draft-07 unknown pass-through)
  for
    ok_dur in [
      "P1Y", "P1Y2M", "P1Y2M3D", "P1Y2M3DT4H5M6S", "P1Y2MT4H", "P1YT4H", "PT1H2M3S",
      "PT1000000000000000000000000S", "P4W",
    ] {
    assert_true(
      validate_json_schema_format("duration", ok_dur, Draft2020_12, budget)
      is Ok(_),
    )
  }
  for
    bad_dur in [
      "P", "PT", "P1DT", "P1.5D", "PT1,5S", "-P1D", "+P1D", "P1Y2D", "PT1H2S", "P1WT1H",
      "P0Y1W", "p1d", "P1D ",
    ] {
    assert_true(
      validate_json_schema_format("duration", bad_dur, Draft2020_12, budget)
      is Err(_),
    )
    assert_true(
      validate_json_schema_format("duration", bad_dur, Draft07, budget) is Ok(_),
    )
  }

  // uuid (Draft 2020-12 strict; Draft-07 unknown pass-through)
  assert_true(
    validate_json_schema_format(
      "uuid",
      "f81d4fae-7dec-11d0-a765-00a0c91e6bf6",
      Draft2020_12,
      budget,
    )
    is Ok(_),
  )
  assert_true(
    validate_json_schema_format(
      "uuid",
      "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF",
      Draft2020_12,
      budget,
    )
    is Ok(_),
  )
  for
    bad_u in [
      "f81d4fae-7dec-11d0-a765-00a0c91e6bf", "f81d4fae7dec11d0a76500a0c91e6bf6",
      "g81d4fae-7dec-11d0-a765-00a0c91e6bf6", "f81d4fae-7dec-11d0-a765-00a0c91e6bf6\n",
    ] {
    assert_true(
      validate_json_schema_format("uuid", bad_u, Draft2020_12, budget) is Err(_),
    )
    assert_true(
      validate_json_schema_format("uuid", bad_u, Draft07, budget) is Ok(_),
    )
  }

  // ipv4 & ipv6
  for ok_4 in ["0.0.0.0", "255.255.255.255", "192.168.0.1"] {
    assert_true(
      validate_json_schema_format("ipv4", ok_4, Draft2020_12, budget) is Ok(_),
    )
  }
  for
    bad_4 in [
      "01.0.0.1", "00.0.0.0", "256.0.0.1", "1.2.3", "1.2.3.4.5", "1.2.3.", ".1.2.3",
      "1.2.3.4\n",
    ] {
    assert_true(
      validate_json_schema_format("ipv4", bad_4, Draft2020_12, budget) is Err(_),
    )
  }
  for
    ok_6 in [
      "::", "::1", "1::", "2001:0db8:85a3:0000:0000:8a2e:0370:7334", "::ffff:192.0.2.128",
      "1:2:3:4:5::1.2.3.4", "0:0:0:0:0:0:192.168.1.1",
    ] {
    assert_true(
      validate_json_schema_format("ipv6", ok_6, Draft2020_12, budget) is Ok(_),
    )
  }
  for
    bad_6 in [
      "1:2:3:4:5:6:7:8::", "1:2:3:4:5:6::1.2.3.4", ":::", "1::2::3", "[::1]", "fe80::1%eth0",
      "1:2:3:4:5:6:7", "1:2:3:4:5:6:7:8:9", "12345::1", "::0192.0.2.1",
    ] {
    assert_true(
      validate_json_schema_format("ipv6", bad_6, Draft2020_12, budget) is Err(_),
    )
  }

  // email
  for
    ok_e in [
      "user@example.com", "a.b+c@sub-1.example.com", "user@localhost", "user@255.255.255.255",
      "\"\"@example.com", "\"foo@bar\"@example.com", "\"a\\ b\"@example.com", "user@[192.0.2.1]",
      "user@[IPv6:2001:db8::1]", "user@[ipv6:::1]",
    ] {
    assert_true(
      validate_json_schema_format("email", ok_e, Draft2020_12, budget) is Ok(_),
    )
  }
  for
    bad_e in [
      ".a@b.com", "a.@b.com", "a..b@b.com", "@b.com", "a@", "a@-b.com", "a@b-.com",
      "a@b..c", "a@[999.0.0.1]", "a@[IPv6:bad]", "üser@example.com", "a@b.com\n",
    ] {
    assert_true(
      validate_json_schema_format("email", bad_e, Draft2020_12, budget)
      is Err(_),
    )
  }

  // uri, uri-reference, iri, iri-reference, uri-template
  for
    ok_u in [
      "https://example.com:8080/a/b?x=1&y=2#frag", "http://[::1]:80/a", "http://[v1.fe80::a+en1]/",
      "http://087.10.0.1/", "http://999.999.999.999/", "urn:isbn:0451450523", "http://example.com:",
    ] {
    assert_true(
      validate_json_schema_format("uri", ok_u, Draft2020_12, budget) is Ok(_),
    )
    assert_true(
      validate_json_schema_format("uri-reference", ok_u, Draft2020_12, budget)
      is Ok(_),
    )
  }
  for
    bad_uri in [
      "//example.com/a", "/a/b", "./a:b", "foo/bar:baz", "?q=1", "#frag", "",
    ] {
    assert_true(
      validate_json_schema_format("uri", bad_uri, Draft2020_12, budget)
      is Err(_),
    )
    assert_true(
      validate_json_schema_format(
        "uri-reference",
        bad_uri,
        Draft2020_12,
        budget,
      )
      is Ok(_),
    )
  }
  for
    bad_uriref in [
      "123:bar", ":bar", "http://[::1", "http://example.com/[a]", "http://example.com/a\\b",
      "http://example.com/a%2G", "http://example.com/café",
    ] {
    assert_true(
      validate_json_schema_format(
        "uri-reference",
        bad_uriref,
        Draft2020_12,
        budget,
      )
      is Err(_),
    )
  }
  assert_true(
    validate_json_schema_format(
      "iri",
      "https://例え.jp/café?q=π\u{E000}#sec",
      Draft2020_12,
      budget,
    )
    is Ok(_),
  )
  assert_true(
    validate_json_schema_format(
      "iri",
      "https://example.com/\u{E000}",
      Draft2020_12,
      budget,
    )
    is Err(_),
  )
  assert_true(
    validate_json_schema_format(
      "iri-reference",
      "//例え.jp/パス?q=\u{E000}",
      Draft2020_12,
      budget,
    )
    is Ok(_),
  )
  for
    ok_tpl in [
      "", "https://example.com/users/{id}/profile's", "{+path:10,x*}", "{#var_1.sub}",
      "{.list*}", "{/a%20b}", "{;x,y:9999}", "{?a,b}", "{&a}", "https://example.com/\u{E000}{x}",
    ] {
    assert_true(
      validate_json_schema_format("uri-template", ok_tpl, Draft2020_12, budget)
      is Ok(_),
    )
  }
  for
    bad_tpl in [
      "{}", "{=x}", "{,x}", "{!x}", "{@x}", "{|x}", "{x:0}", "{x:01}", "{x:10000}",
      "{x:1*}", "{x*y}", "{+.x}", "{..x}", "{x.}", "{x..y}", "{x,}", "{{x}}", "{x",
      "x}", "a\"b", "a%2G",
    ] {
    if !(validate_json_schema_format(
        "uri-template",
        bad_tpl,
        Draft2020_12,
        budget,
      )
      is Err(_)) {
      fail("expected Err for uri-template `\{bad_tpl}`")
    }
  }

  // json-pointer & relative-json-pointer
  for ok_jp in ["", "/", "/a/b", "/a~0b/c~1d", "/café"] {
    assert_true(
      validate_json_schema_format("json-pointer", ok_jp, Draft2020_12, budget)
      is Ok(_),
    )
  }
  for bad_jp in ["a", "~/a", "/~", "/~2"] {
    assert_true(
      validate_json_schema_format("json-pointer", bad_jp, Draft2020_12, budget)
      is Err(_),
    )
  }
  for
    ok_rjp in [
      "0", "1/a/b", "0#", "12#", "3/a~0b~1c", "999999999999999999999999/0",
    ] {
    assert_true(
      validate_json_schema_format(
        "relative-json-pointer",
        ok_rjp,
        Draft2020_12,
        budget,
      )
      is Ok(_),
    )
  }
  for bad_rjp in ["", "01", "-1", "+1", "0#a", "0a", "1/~2"] {
    assert_true(
      validate_json_schema_format(
        "relative-json-pointer",
        bad_rjp,
        Draft2020_12,
        budget,
      )
      is Err(_),
    )
  }

  // regex
  for
    ok_rx in [
      "", "|", "a|b", "^foo.*bar$", "a*?", "a+?", "a??", "a{3}", "a{3,}", "a{3,5}?",
      "[]", "[^]", "[a-z]", "[a-z-0]", "[-a]", "[a-]", "[\\b-\\n]", "[\\x61-\\x7a]",
      "[\\u{10}-\\u{20}]", "(abc)", "(?:abc)", "(?=a)", "(?!a)", "(?<=a)", "(?<!a)",
      "(?<name>a)\\k<name>", "\\k<name>", "\\cA", "\\cz", "\\x41", "\\u0041", "\\u{1F600}",
      "\\p{Letter}", "\\P{ASCII}", "\\p{Emoji}", "\\p{Script=Latin}", "\\d\\D\\s\\S\\w\\W\\b\\B\\f\\n\\r\\t\\v\\0",
      "(a)\\1", "a\\/b",
    ] {
    assert_true(
      validate_json_schema_format("regex", ok_rx, Draft2020_12, budget) is Ok(_),
    )
  }
  let deep_rx = String::make(130, '(') + "a" + String::make(130, ')')
  for
    bad_rx in [
      "*a", "+a", "?a", "{1,2}", "a**", "a{2,1}", "a{", "a}", "a]", "^*", "\\b*",
      "(?=a)*", "a\\", "(abc", "abc)", "[abc", "[z-a]", "[\\d-a]", "(?P<name>a)",
      "(?P=name)", "(?#comment)", "(?i)a", "(?ims:a)", "\\a", "\\01", "\\1", "\\c1",
      "\\x4", "\\u123", "\\u{}", "\\u{110000}", "\\p{}", "\\p{^L}", "\\p{Latin}",
      "(?<>a)", "(?<1a>a)", "(?<a>x)\\k<b>", deep_rx,
    ] {
    assert_true(
      validate_json_schema_format("regex", bad_rx, Draft2020_12, budget)
      is Err(_),
    )
  }

  // EvalBudget exhaustion under tiny step limit
  let tiny_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  })
  let long_dur = "P" + String::make(500, '1') + "D"
  let b_res : Result[Result[Unit, String], SchemaError] = Ok(
    validate_json_schema_format("duration", long_dur, Draft2020_12, tiny_budget),
  ) catch {
    e => Err(e)
  }
  match b_res {
    Err(SchemaError(e)) => assert_eq(e.kind, ResourceLimit)
    _ => fail("expected ResourceLimit under tiny EvalBudget")
  }
}

///|
test "Wave 9 IDNA 2008 / UTS #46 / NFC / Punycode / Bidi / RFC 6531 suite" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())

  // 1. NFC unit checks (Hangul, recursive NFD->NFC, CCC ordering, non-starter exclusion)
  assert_eq(to_nfc([0x1100, 0x1161], budget), [0xAC00])
  assert_eq(to_nfc([0x1100, 0x1161, 0x11A8], budget), [0xAC01])
  assert_eq(to_nfc([0x01FA], budget), [0x01FA])
  assert_eq(to_nfc([0x0041, 0x030A, 0x0301], budget), [0x01FA])
  assert_eq(to_nfc([0x0061, 0x0302, 0x0323], budget), [0x1EAD])
  assert_eq(to_nfc([0x0061, 0x0323, 0x0302], budget), [0x1EAD])
  // U+0344 decomposes to U+0308 U+0301 and must NOT recompose (non-starter exclusion)
  assert_eq(to_nfc([0x0344], budget), [0x0308, 0x0301])

  // 2. Punycode unit checks (roundtrip, errors)
  let hangul_u = [0xC2E4, 0xB840]
  let hangul_enc = match punycode_encode(hangul_u, budget) {
    Ok(v) => v
    Err(e) => fail("unexpected punycode_encode error: \{e}")
  }
  assert_eq(punycode_decode(hangul_enc, budget), Ok(hangul_u))
  assert_true(punycode_decode([0x58], budget) is Err(_))
  assert_true(punycode_decode([0x80], budget) is Err(_))
  assert_true(punycode_decode([0x21], budget) is Err(_))
  assert_true(
    punycode_decode([0x39, 0x39, 0x39, 0x39, 0x39, 0x39, 0x39, 0x61], budget)
    is Err(_),
  )
  assert_true(
    punycode_decode(
      [0x39, 0x39, 0x39, 0x39, 0x39, 0x39, 0x39, 0x39, 0x61],
      budget,
    )
    is Err(_),
  )

  // Third-Party Test Vectors Notice (`SPDX-License-Identifier: MIT`):
  // The 168 test vectors across sections 3–5 below (`hostname_cases`,
  // `idn_hostname_cases`, and the first 18 entries of `idn_email_cases`) are
  // derived from the JSON Schema Test Suite
  // (`https://github.com/json-schema-org/JSON-Schema-Test-Suite`, pinned commit
  // `55719286`):
  // - `tests/draft2020-12/optional/format/hostname.json` (58 string cases)
  // - `tests/draft2020-12/optional/format/idn-hostname.json` (92 string cases)
  // - `tests/draft2020-12/optional/format/idn-email.json` (18 string cases)
  // Copyright (c) 2012 Julian Berman. Licensed under the MIT License; see
  // `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt` for the full text.
  //
  // 3. Full JSON Schema Test Suite `hostname.json` string cases (58)
  //    Source: tests/draft2020-12/optional/format/hostname.json @ 55719286
  let hostname_cases : Array[(String, Bool)] = [
    ("www.example.com", true),
    ("hostname", true),
    ("h0stn4me", true),
    ("1host", true),
    ("hostnam3", true),
    ("", false),
    (".", false),
    (".example", false),
    ("example.", false),
    ("example\u{FF0E}com", false),
    ("host-name", true),
    ("-hostname", false),
    ("hostname-", false),
    ("host_name", false),
    (
      "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijk.abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijk.abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijk.abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijk.com",
      false,
    ),
    (
      "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijk.com", true,
    ),
    (
      "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijkl.com", false,
    ),
    ("example.com\n", false),
    ("\u{212A}elvin.example.com", false),
    ("a--b.com", true),
    ("xn--X", false),
    ("xn--9n2bp8q.xn--9t4b11yi5a", true),
    ("xn--07jt112bpxg.xn--9t4b11yi5a", false),
    ("xn--hello-txk", false),
    ("xn--hello-zed", false),
    ("xn--hello-6bf", false),
    ("xn--zca29lwxobi7a", true),
    ("xn--qmbc", true),
    ("xn--chb89f", false),
    ("xn--07jceefgh4c", false),
    ("xn--al-0ea", false),
    ("xn--l-fda", false),
    ("xn--la-0ea", false),
    ("xn--l-gda", false),
    ("xn--ll-0ea", true),
    ("xn--S-jib3p", false),
    ("xn--wva3j", false),
    ("xn--wva3je", true),
    ("xn--A-2hc5h", false),
    ("xn--5db1e", false),
    ("xn--4dbc5h", true),
    ("xn--A-2hc8h", false),
    ("xn--5db3e", false),
    ("xn--4dbc8h", true),
    ("xn--defabc-k64e", false),
    ("xn--vek", false),
    ("xn--k8j5u", true),
    ("xn--bck0j", true),
    ("xn--vek778f", true),
    ("xn--ngb6iyr", false),
    ("xn--ngba1o", true),
    ("xn--0-gyc", true),
    ("xn--11b2er09f", false),
    ("xn--02b508i", false),
    ("xn--11b2ezcw70k", true),
    ("xn--11b2ezcs70k", true),
    ("xn--ngba5hb2804a", true),
    ("XN--aa---o47jg78q", false),
  ]
  for pair in hostname_cases {
    let (data, expected) = pair
    let res = validate_json_schema_format(
      "hostname",
      data,
      Draft2020_12,
      budget,
    )
    if (res is Ok(_)) != expected {
      fail("hostname mismatch for `\{data}`: expected \{expected}")
    }
    let res7 = validate_json_schema_format("hostname", data, Draft07, budget)
    if (res7 is Ok(_)) != expected {
      fail("Draft-07 hostname mismatch for `\{data}`: expected \{expected}")
    }
  }

  // 4. Full JSON Schema Test Suite `idn-hostname.json` string cases (92)
  //    Source: tests/draft2020-12/optional/format/idn-hostname.json @ 55719286
  let idn_hostname_cases : Array[(String, Bool)] = [
    ("\u{C2E4}\u{B840}.\u{D14C}\u{C2A4}\u{D2B8}", true),
    ("\u{302E}\u{C2E4}\u{B840}.\u{D14C}\u{C2A4}\u{D2B8}", false),
    ("\u{C2E4}\u{302E}\u{B840}.\u{D14C}\u{C2A4}\u{D2B8}", false),
    ("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", true),
    ("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", false),
    ("-> $1.00 <--", false),
    ("xn--ihqwcrb4cv8a8dqg056pqjye", true),
    ("xn--X", false),
    ("XN--aa---o47jg78q", false),
    ("-hello", false),
    ("hello-", false),
    ("-hello-", false),
    ("\u{903}hello", false),
    ("\u{300}hello", false),
    ("\u{488}hello", false),
    ("\u{DF}\u{3C2}\u{F0B}\u{3007}", true),
    ("\u{6FD}\u{6FE}", true),
    ("\u{640}\u{7FA}", false),
    ("\u{3031}\u{3032}\u{3033}\u{3034}\u{3035}\u{302E}\u{302F}\u{303B}", false),
    ("a\u{B7}l", false),
    ("\u{B7}l", false),
    ("l\u{B7}a", false),
    ("l\u{B7}", false),
    ("l\u{B7}l", true),
    ("\u{3B1}\u{375}S", false),
    ("\u{3B1}\u{375}", false),
    ("\u{3B1}\u{375}\u{3B2}", true),
    ("A\u{5F3}\u{5D1}", false),
    ("\u{5F3}\u{5D1}", false),
    ("\u{5D0}\u{5F3}\u{5D1}", true),
    ("A\u{5F4}\u{5D1}", false),
    ("\u{5F4}\u{5D1}", false),
    ("\u{5D0}\u{5F4}\u{5D1}", true),
    ("def\u{30FB}abc", false),
    ("\u{30FB}", false),
    ("\u{30FB}\u{3041}", true),
    ("\u{30FB}\u{30A1}", true),
    ("\u{30FB}\u{4E08}", true),
    ("\u{628}\u{660}\u{6F0}", false),
    ("\u{628}\u{660}\u{628}", true),
    ("\u{6F0}0", true),
    ("\u{915}\u{200D}\u{937}", false),
    ("\u{200D}\u{937}", false),
    ("\u{915}\u{94D}\u{200D}\u{937}", true),
    ("\u{915}\u{94D}\u{200C}\u{937}", true),
    ("\u{628}\u{64A}\u{200C}\u{628}\u{64A}", true),
    ("hostname", true),
    ("host-name", true),
    ("h0stn4me", true),
    ("1host", true),
    ("hostnam3", true),
    ("", false),
    ("\u{FF11}\u{FF12}\u{FF13}", true),
    ("a\u{200B}b", true),
    ("xn--NXASMQ6B", true),
    ("\u{628}\u{660}.\u{628}\u{6F0}", true),
    ("\u{660}\u{661}", false),
    ("cafe\u{301}.com", true),
    (
      "\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}\u{FF41}",
      true,
    ),
    ("\u{FF58}\u{FF4E}--nxasmq6b", true),
    ("\u{915}\u{94D}\u{200C}\u{937}x\u{200C}y", false),
    ("0a.\u{5D0}", false),
    ("0\u{627}", false),
    ("a\u{5D0}", false),
    ("\u{5D0}0\u{660}", false),
    ("xn--7a", false),
    ("xn--0ca24w", false),
    (
      "\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}\u{FC}",
      false,
    ),
    ("a..b", false),
    (
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      false,
    ),
    ("xn--example-", false),
    ("xn---9uc", false),
    (".", false),
    ("\u{3002}", false),
    ("\u{FF0E}", false),
    ("\u{FF61}", false),
    ("a.b", true),
    ("a\u{3002}b", true),
    ("a\u{FF0E}b", true),
    ("a\u{FF61}b", true),
    (".example", false),
    ("\u{3002}example", false),
    ("\u{FF0E}example", false),
    ("\u{FF61}example", false),
    ("example.", false),
    ("example\u{3002}", false),
    ("example\u{FF0E}", false),
    ("example\u{FF61}", false),
    (
      "\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}.com",
      true,
    ),
    (
      "\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3002}com",
      true,
    ),
    (
      "\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{FF0E}com",
      true,
    ),
    (
      "\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{3C1}\u{3AC}\u{3B4}\u{3B5}\u{3B9}\u{3B3}\u{3BC}\u{3B1}\u{3C0}\u{3B1}\u{FF61}com",
      true,
    ),
  ]
  for pair in idn_hostname_cases {
    let (data, expected) = pair
    let res = validate_json_schema_format(
      "idn-hostname",
      data,
      Draft2020_12,
      budget,
    )
    if (res is Ok(_)) != expected {
      fail("idn-hostname mismatch for `\{data}`: expected \{expected}")
    }
  }

  // 5. Full JSON Schema Test Suite `idn-email.json` string cases (18) + RFC 6531 extras
  //    Source: tests/draft2020-12/optional/format/idn-email.json @ 55719286 (first 18 entries)
  let idn_email_cases : Array[(String, Bool)] = [
    ("\u{C2E4}\u{B840}@\u{C2E4}\u{B840}.\u{D14C}\u{C2A4}\u{D2B8}", true),
    ("2962", false),
    ("joe.bloggs@example.com", true),
    ("\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}@example.com", true),
    ("\"\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}\"@example.com", true),
    ("user@cafe\u{301}.com", true),
    ("cafe\u{301}@example.com", true),
    ("\u{85}@example.com", true),
    ("\u{FFFF}@example.com", true),
    (
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@example.com",
      true,
    ),
    ("user\u{FF20}example.com", false),
    ("\u{1D54F}@example.com", true),
    ("\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}@-example.com", false),
    ("\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}@example-.com", false),
    ("\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}@.example.com", false),
    ("\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}@example.com.", false),
    ("\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}@example..com", false),
    ("\u{3B4}\u{3BF}\u{3BA}\u{3B9}\u{3BC}\u{3AE}@", false),
    // Additional RFC 6531 boundary & literal checks
    ("\"\"@example.com", true),
    ("\"a\\ \u{1D54F}\"@example.com", true),
    ("user@[192.0.2.1]", true),
    ("user@[IPv6:2001:db8::1]", true),
    ("user@[999.0.0.1]", false),
    (
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@example.com",
      false,
    ),
    (String::make(16, '\u{1D54F}') + "@example.com", true),
    (String::make(17, '\u{1D54F}') + "@example.com", false),
  ]
  for pair in idn_email_cases {
    let (data, expected) = pair
    let res = validate_json_schema_format(
      "idn-email",
      data,
      Draft2020_12,
      budget,
    )
    if (res is Ok(_)) != expected {
      fail("idn-email mismatch for `\{data}`: expected \{expected}")
    }
  }

  // 6. EvalBudget exhaustion under tiny step limit on IDNA validators
  let tiny_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  })
  let long_idn = String::make(500, 'a')
  let idn_b_res : Result[Result[Unit, String], SchemaError] = Ok(
    validate_json_schema_format(
      "idn-hostname",
      long_idn,
      Draft2020_12,
      tiny_budget,
    ),
  ) catch {
    e => Err(e)
  }
  match idn_b_res {
    Err(SchemaError(e)) => assert_eq(e.kind, ResourceLimit)
    _ => fail("expected ResourceLimit for idn-hostname under tiny EvalBudget")
  }
}

///|
test "BA02 proof distinguishes primitive values, shared item templates, and independent composite prefixes" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let composite = @eval.Value::List({
    elems: [],
    tail: Some(@eval.Value::BoolKind),
  })
  let shared = @eval.Value::List({ elems: [], tail: Some(composite), })
  let independent = @eval.Value::List({
    elems: [composite, composite],
    tail: None,
  })
  let primitive = @eval.Value::List({
    elems: [@eval.Value::BoolKind, @eval.Value::BoolKind],
    tail: None,
  })
  let singleton = @eval.Value::List({ elems: [composite], tail: None, })
  assert_true(unique_cue_list_portability(shared, None, budget) is Equivalent)
  assert_true(
    unique_cue_list_portability(independent, None, budget) is NotProven,
  )
  assert_true(
    unique_cue_list_portability(primitive, None, budget) is Equivalent,
  )
  assert_true(unique_cue_list_portability(singleton, None, budget) is Vacuous)
  let raw = @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), })
  let matcher = @eval.ValidatorConstraint::MatchN(
    @eval.Value::Int(BigInt::from_int(1)),
    [independent],
  )
  assert_true(unique_raw_matchn_domain(raw, [matcher], budget))
  assert_false(unique_raw_matchn_domain(independent, [matcher], budget))
  let no_match = @eval.ValidatorConstraint::MatchN(
    @eval.Value::Int(BigInt::from_int(0)),
    [independent],
  )
  assert_false(unique_raw_matchn_domain(raw, [no_match], budget))
  let numeric = @eval.Value::List({
    elems: [],
    tail: Some(
      @eval.Value::NumKind(@eval.NumBounds::of_kind(@eval.NumKind::Number)),
    ),
  })
  let numeric_match = @eval.ValidatorConstraint::MatchN(
    @eval.Value::Int(BigInt::from_int(1)),
    [numeric],
  )
  assert_false(unique_raw_matchn_domain(raw, [numeric_match], budget))
  let shallow = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_depth: 1,
  })
  try unique_cue_list_portability(shared, None, shallow) catch {
    SchemaError(err) => assert_eq(err.kind, ResourceLimit)
  } noraise {
    _ =>
      fail("recursive portability proof must respect the existing depth limit")
  }
}
