// Third-Party Test Fixtures Notice (`SPDX-License-Identifier: MIT`):
// Selected JSON Schema test fixtures in this file are adapted from the official
// JSON Schema Test Suite (`https://github.com/json-schema-org/JSON-Schema-Test-Suite`,
// pinned commit `55719286`, Copyright (c) 2012 Julian Berman, licensed under
// the MIT License; see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`),
// specifically:
// - `tests/draft2020-12/ref.json` (URN `urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed` / anchor fixtures)
// - `tests/draft2020-12/unevaluatedItems.json` (adaptation)
// - `remotes/draft7/subSchemas.json` (adapted `subSchemas.json#/refToInteger` fixture)
// - `remotes/draft2020-12/tree.json`, `tests/draft2020-12/dynamicRef.json` (strict-tree / strict-extendible),
//   `remotes/draft2020-12/extendible-dynamic-ref.json`, `remotes/draft2020-12/detached-dynamicref.json` (adaptations)
// - `tests/draft2020-12/refRemote.json`, `remotes/draft2020-12/different-id-ref-string.json`,
//   `remotes/draft2020-12/nested/foo-ref-string.json`, `remotes/draft2020-12/nested-absolute-ref-to-string.json` (adaptations)
// - `remotes/draft2020-12/urn-ref-string.json` (`urn_doc`, adapted retrieval URI,
//   URN identifier and integer constraints) and `remotes/draft2020-12/nested/string.json`
//   (`nested_string_doc`, adapted with a minimum length)
// - `tests/draft2020-12/vocabulary.json`, `remotes/draft2020-12/metaschema-no-validation.json`,
//   `remotes/draft2020-12/metaschema-optional-vocabulary.json` (adaptations)
// Distributed in Git source and Mooncakes `.zip` test files (not compiled into
// release CLI binaries or Web IDE JS bundles). All remaining test logic is
// licensed under Apache-2.0.

///|
fn js_test_validate(
  pkg : String,
  name : String,
  args : Array[@eval.Value],
  cand : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  let inner = match cand {
    Constrained(v, _) => v
    _ => cand
  }
  match (pkg, name) {
    ("strings", "MinRunes") | ("strings", "MaxRunes") =>
      match (args, inner) {
        ([Int(lim)], String(s)) => {
          let mut runes = 0
          for _ in s {
            runes += 1
          }
          let ok = if name == "MinRunes" {
            BigInt::from_int(runes) >= lim
          } else {
            BigInt::from_int(runes) <= lim
          }
          if ok {
            Pass
          } else {
            Fail([
              @eval.CueError::new(ValueConflict, "string rune length mismatch"),
            ])
          }
        }
        (_, Top | StringKind(_, _) | Disjunction(_)) => Pending
        _ => Fail([@eval.CueError::new(TypeConflict, "expected string")])
      }
    ("list", "MinItems") | ("list", "MaxItems") =>
      match (args, inner) {
        ([Int(lim)], List(l)) => {
          let cnt = BigInt::from_int(l.elems.length())
          if name == "MinItems" {
            if cnt >= lim {
              Pass
            } else if l.tail is Some(_) {
              Pending
            } else {
              Fail([@eval.CueError::new(ValueConflict, "too few list items")])
            }
          } else if cnt > lim {
            Fail([@eval.CueError::new(ValueConflict, "too many list items")])
          } else if l.tail is None {
            Pass
          } else {
            Pending
          }
        }
        (_, Top | Disjunction(_)) => Pending
        _ => Fail([@eval.CueError::new(TypeConflict, "expected list")])
      }
    ("list", "MatchN") =>
      match (args, inner) {
        ([cnt_c, sch], List(l)) =>
          if l.tail is Some(_) {
            Pending
          } else {
            let mut matched = 0
            for el in l.elems {
              match
                @eval.validate_matchn_value(
                  el,
                  [
                    @eval.ValidatorConstraint::MatchN(
                      @eval.Value::Int(BigInt::from_int(1)),
                      [sch],
                    ),
                  ],
                  budget,
                  validator=js_test_validate,
                ) {
                Ok(_) => matched += 1
                Err(_) => ()
              }
            }
            match
              @eval.unify(
                @eval.Value::Int(BigInt::from_int(matched)),
                cnt_c,
                budget,
                validator=js_test_validate,
              ) {
              Bottom(_) =>
                Fail([
                  @eval.CueError::new(
                    ValueConflict,
                    "list.MatchN count mismatch",
                  ),
                ])
              _ => Pass
            }
          }
        (_, Top | Disjunction(_)) => Pending
        _ => Fail([@eval.CueError::new(TypeConflict, "expected list")])
      }
    ("list", "UniqueItems") =>
      match inner {
        List(l) => {
          for i in 0..<l.elems.length() {
            for j in (i + 1)..<l.elems.length() {
              if l.elems[i] == l.elems[j] {
                return Fail([
                  @eval.CueError::new(ValueConflict, "duplicate list items"),
                ])
              }
            }
          }
          if l.tail is Some(_) {
            Pending
          } else {
            Pass
          }
        }
        Top | Disjunction(_) => Pending
        _ => Fail([@eval.CueError::new(TypeConflict, "expected list")])
      }
    ("math", "MultipleOf") =>
      match (args, inner) {
        ([Int(m)], Int(x)) =>
          if (x % m).is_zero() {
            Pass
          } else {
            Fail([@eval.CueError::new(ValueConflict, "not a multiple")])
          }
        ([Int(m)], Float(d)) =>
          if d.is_exact_int() {
            match d.trunc() {
              Ok(fl) =>
                if (fl % m).is_zero() {
                  Pass
                } else {
                  Fail([@eval.CueError::new(ValueConflict, "not a multiple")])
                }
              Err(_) =>
                Fail([@eval.CueError::new(ValueConflict, "not a multiple")])
            }
          } else {
            Fail([@eval.CueError::new(ValueConflict, "not a multiple")])
          }
        ([Float(m)], Int(x)) => {
          let (nm, em) = (m.coeff(), m.exp())
          let mut p10 = BigInt::from_int(1)
          let ten = BigInt::from_int(10)
          let mut ok = true
          if em >= 0 {
            for _ in 0..<em {
              p10 = p10 * ten
            }
            ok = (x % (nm * p10)).is_zero()
          } else {
            for _ in 0..<-em {
              p10 = p10 * ten
            }
            ok = (x * p10 % nm).is_zero()
          }
          if ok {
            Pass
          } else {
            Fail([@eval.CueError::new(ValueConflict, "not a multiple")])
          }
        }
        ([Float(m)], Float(d)) => {
          let (nm, em) = (m.coeff(), m.exp())
          let (nx, ex) = (d.coeff(), d.exp())
          let diff = ex - em
          let mut p10 = BigInt::from_int(1)
          let ten = BigInt::from_int(10)
          let ok = if diff >= 0 {
            for _ in 0..<diff {
              p10 = p10 * ten
            }
            (nx * p10 % nm).is_zero()
          } else {
            for _ in 0..<-diff {
              p10 = p10 * ten
            }
            (nx % (nm * p10)).is_zero()
          }
          if ok {
            Pass
          } else {
            Fail([@eval.CueError::new(ValueConflict, "not a multiple")])
          }
        }
        (_, Top | NumKind(_) | Disjunction(_)) => Pending
        _ => Fail([@eval.CueError::new(TypeConflict, "expected number")])
      }
    ("struct", "MinFields") | ("struct", "MaxFields") =>
      match (args, inner) {
        ([Int(lim)], Struct(s)) => {
          let mut cnt = 0
          for f in s.fields {
            if f.kind == Regular && f.constraint == Normal {
              cnt += 1
            }
          }
          let cbi = BigInt::from_int(cnt)
          if name == "MinFields" {
            if cbi >= lim {
              Pass
            } else {
              Pending
            }
          } else if cbi > lim {
            Fail([@eval.CueError::new(ValueConflict, "too many fields")])
          } else {
            Pass
          }
        }
        (_, Top | Disjunction(_)) => Pending
        _ => Fail([@eval.CueError::new(TypeConflict, "expected struct")])
      }
    ("net", "IPv4") => Pending
    _ => Unknown
  }
}

///|
fn js_test_eval_config(limits? : @eval.EvalLimits) -> @eval.EvalConfig {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  @eval.EvalConfig::new(
    limits=eff_limits,
    pkg_resolver=fn(pkg, name, args, budget) {
      match (pkg, name) {
        ("strings", "MinRunes") | ("strings", "MaxRunes") =>
          if args.length() == 1 {
            Some(
              @eval.make_constrained(
                @eval.Value::StringKind(
                  @eval.StringBounds::any(),
                  @eval.RegexConstraints::empty(),
                ),
                [@eval.ValidatorConstraint::Builtin("strings", name, args)],
                budget,
              ),
            )
          } else {
            None
          }
        ("list", "MinItems") | ("list", "MaxItems") =>
          if args.length() == 1 {
            Some(
              @eval.make_constrained(
                @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
                [@eval.ValidatorConstraint::Builtin("list", name, args)],
                budget,
              ),
            )
          } else {
            None
          }
        ("list", "MatchN") =>
          if args.length() == 2 {
            Some(
              @eval.make_constrained(
                @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
                [@eval.ValidatorConstraint::Builtin("list", "MatchN", args)],
                budget,
              ),
            )
          } else {
            None
          }
        ("list", "UniqueItems") =>
          if args.is_empty() {
            Some(
              @eval.make_constrained(
                @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
                [@eval.ValidatorConstraint::Builtin("list", "UniqueItems", [])],
                budget,
              ),
            )
          } else {
            None
          }
        ("math", "MultipleOf") =>
          if args.length() == 1 {
            Some(
              @eval.make_constrained(
                @eval.Value::NumKind(
                  @eval.NumBounds::of_kind(@eval.NumKind::Number),
                ),
                [@eval.ValidatorConstraint::Builtin("math", "MultipleOf", args)],
                budget,
              ),
            )
          } else {
            None
          }
        ("struct", "MinFields") | ("struct", "MaxFields") =>
          if args.length() == 1 {
            Some(
              @eval.make_constrained(
                @eval.Value::Struct(
                  @eval.StructValue::normalized([], [], [], true),
                ),
                [@eval.ValidatorConstraint::Builtin("struct", name, args)],
                budget,
              ),
            )
          } else {
            None
          }
        _ => None
      }
    },
    pkg_value_resolver=fn(pkg, name, budget) {
      if pkg == "net" && name == "IPv4" {
        Some(
          @eval.make_constrained(
            @eval.Value::StringKind(
              @eval.StringBounds::any(),
              @eval.RegexConstraints::empty(),
            ),
            [@eval.ValidatorConstraint::Builtin("net", "IPv4", [])],
            budget,
          ),
        )
      } else if pkg == "list" && name == "UniqueItems" {
        Some(
          @eval.make_constrained(
            @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
            [@eval.ValidatorConstraint::Builtin("list", "UniqueItems", [])],
            budget,
          ),
        )
      } else {
        None
      }
    },
    validator_resolver=js_test_validate,
  )
}

///|
fn assert_imported_accepts(
  schema_json : String,
  json_instance : String,
  def_name~ : String = "#Schema",
) -> Unit raise {
  let cue = match @codec.import_json_schema(schema_json, def_name~) {
    Ok(s) => s
    Err(errs) =>
      fail(
        "import_json_schema unexpectedly failed: \{format_errs(errs)} for schema \{schema_json}",
      )
  }
  let cfg = js_test_eval_config()
  match @codec.vet_json_with_config(cue, json_instance, cfg, def_name~) {
    Ok(_) => ()
    Err(errs) =>
      fail(
        "expected instance \{json_instance} to pass schema \{schema_json}, got errors: \{format_errs(errs)}\nCUE:\n\{cue}",
      )
  }
}

///|
fn assert_imported_rejects(
  schema_json : String,
  json_instance : String,
  def_name~ : String = "#Schema",
) -> Unit raise {
  let cue = match @codec.import_json_schema(schema_json, def_name~) {
    Ok(s) => s
    Err(errs) =>
      fail(
        "import_json_schema unexpectedly failed: \{format_errs(errs)} for schema \{schema_json}",
      )
  }
  let cfg = js_test_eval_config()
  match @codec.vet_json_with_config(cue, json_instance, cfg, def_name~) {
    Ok(v) =>
      fail(
        "expected instance \{json_instance} to FAIL schema \{schema_json}, but got Ok(\{@codec.format_value(v)})\nCUE:\n\{cue}",
      )
    Err(_) => ()
  }
}

///|
test "import_json_schema strict parser rejects duplicate keys, huge exponents, invalid def_name, unknown $schema, and base-changing $id" {
  // Duplicate object key with path
  match
    @codec.import_json_schema(
      "{\"properties\":{\"a\":{\"type\":\"string\",\"type\":\"number\"}}}",
    ) {
    Ok(_) => fail("expected duplicate key error")
    Err(errs) => {
      assert_eq(errs[0].kind, SyntaxError)
      assert_eq(errs[0].path, ["properties", "a", "type"])
    }
  }
  // Excessive exponent
  match @codec.import_json_schema("{\"minimum\": 1e2000}") {
    Ok(_) => fail("expected excessive exponent error")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["minimum"])
    }
  }
  // Invalid def_name (injection & syntax safety)
  for bad_def in ["Schema", "#", "_#", "#123", "#A: 1\nB: 2", "#foo-bar", ""] {
    match @codec.import_json_schema("{}", def_name=bad_def) {
      Ok(_) => fail("expected invalid def_name error for `\{bad_def}`")
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    }
  }
  // Valid hidden definition name
  match
    @codec.import_json_schema("{\"type\":\"string\"}", def_name="_#Secret") {
    Ok(cue) => assert_true(cue.contains("_#Secret: string"))
    Err(errs) => fail("unexpected error: \{format_errs(errs)}")
  }
  // Unknown $schema dialect
  match
    @codec.import_json_schema(
      "{\"$schema\":\"http://json-schema.org/draft-04/schema#\",\"type\":\"string\"}",
    ) {
    Ok(_) => fail("expected unknown $schema error")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["$schema"])
    }
  }
  // Non-string $schema
  match @codec.import_json_schema("{\"$schema\": 123}") {
    Ok(_) => fail("expected non-string $schema error")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["$schema"])
    }
  }
  // Base-changing $id at root succeeds; Draft 2020-12 subschema fragment `$id` fails closed
  match
    @codec.import_json_schema(
      "{\"$id\":\"https://example.com/user.json\",\"type\":\"object\"}",
    ) {
    Ok(cue) => assert_true(cue.contains("#Schema: {"))
    Err(errs) => fail("unexpected error for root $id: \{format_errs(errs)}")
  }
  match
    @codec.import_json_schema(
      "{\"type\":\"object\",\"properties\":{\"sub\":{\"$id\":\"#local\",\"type\":\"string\"}}}",
    ) {
    Ok(_) => fail("expected subschema fragment $id error in Draft 2020-12")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["properties", "sub", "$id"])
    }
  }
}

///|
test "import_json_schema fails closed on unsupported keywords, invalid ranges, and non-portable regexes" {
  let bad_keywords : Array[(String, Array[String])] = [
    (
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"dependentRequired\":{\"a\":[\"b\"]}}",
      ["dependentRequired"],
    ),
    (
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"dependentSchemas\":{\"a\":{\"type\":\"object\"}}}",
      ["dependentSchemas"],
    ),
    ("{\"dependencies\":{\"a\":[\"b\"]}}", ["dependencies"]),
    ("{\"unevaluatedProperties\":false}", ["unevaluatedProperties"]),
    ("{\"unevaluatedItems\":false}", ["unevaluatedItems"]),
    (
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contains\":{\"type\":\"integer\"},\"minContains\":1}",
      ["minContains"],
    ),
    ("{\"contentEncoding\":\"base64\"}", ["contentEncoding"]),
    ("{\"contentSchema\":{\"type\":\"object\"}}", ["contentSchema"]),
    ("{\"$dynamicRef\":\"#meta\"}", ["$dynamicRef"]),
    (
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$anchor\":\"meta\"}",
      ["$anchor"],
    ),
    (
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$dynamicAnchor\":\"meta\"}",
      ["$dynamicAnchor"],
    ),
    (
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$dynamicRef\":\"#meta\"}",
      ["$dynamicRef"],
    ),
    ("{\"$recursiveRef\":\"#\"}", ["$recursiveRef"]),
    ("{\"$recursiveAnchor\":true}", ["$recursiveAnchor"]),
    ("{\"exclusiveMinimum\":true,\"minimum\":5}", ["exclusiveMinimum"]),
    ("{\"exclusiveMaximum\":false,\"maximum\":5}", ["exclusiveMaximum"]),
    (
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"prefixItems\":[{\"type\":\"string\"}]}",
      ["prefixItems"],
    ),
    (
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"additionalItems\":false}",
      ["additionalItems"],
    ),
    (
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"items\":[{\"type\":\"string\"}]}",
      ["items"],
    ),
    ("{\"minLength\":-1}", ["minLength"]),
    ("{\"maxItems\":1.5}", ["maxItems"]),
    ("{\"multipleOf\":0}", ["multipleOf"]),
    ("{\"multipleOf\":-2}", ["multipleOf"]),
    ("{\"multipleOf\":1e100001}", ["multipleOf"]),
    ("{\"required\":[\"a\",\"a\"]}", ["required", "1"]),
    ("{\"type\":[]}", ["type"]),
    ("{\"type\":[\"string\",\"string\"]}", ["type", "1"]),
    ("{\"pattern\":\"(a)\\\\1\"}", ["pattern"]),
    ("{\"pattern\":\"(?=abc)\"}", ["pattern"]),
    ("{\"pattern\":\"(?<=a)b\"}", ["pattern"]),
    ("{\"pattern\":\"(?i)abc\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\Aabc\\\\z\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\u{1F600}\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\p{^L}\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\pL\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\p{Latin}\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\p{letter}\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\p{Digit}\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\c1\"}", ["pattern"]),
    ("{\"pattern\":\"\\\\p{Emoji}\"}", ["pattern"]),
    ("{\"pattern\":\"[[:alpha:]]\"}", ["pattern"]),
  ]
  for tc in bad_keywords {
    let (schema, expected_path) = tc
    match @codec.import_json_schema(schema) {
      Ok(cue) =>
        fail("expected InvalidArg for \{schema}, unexpectedly got:\n\{cue}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, expected_path)
        if expected_path == ["contentEncoding"] ||
          expected_path == ["contentSchema"] {
          assert_true(errs[0].message.contains("lossless static CUE AST"))
        }
      }
    }
  }
}

///|
test "import_json_schema type-scoped keywords and boolean schemas" {
  // Type-less minLength applies ONLY to strings
  let s_minlen = "{\"minLength\": 2}"
  assert_imported_accepts(s_minlen, "1")
  assert_imported_accepts(s_minlen, "true")
  assert_imported_accepts(s_minlen, "null")
  assert_imported_accepts(s_minlen, "[]")
  assert_imported_accepts(s_minlen, "{}")
  assert_imported_accepts(s_minlen, "\"ab\"")
  assert_imported_rejects(s_minlen, "\"a\"")

  // Type-less properties applies ONLY to objects
  let s_props = "{\"properties\": {\"a\": {\"type\": \"integer\"}}}"
  assert_imported_accepts(s_props, "42")
  assert_imported_accepts(s_props, "\"hello\"")
  assert_imported_accepts(s_props, "null")
  assert_imported_accepts(s_props, "[1, 2]")
  assert_imported_accepts(s_props, "{}")
  assert_imported_accepts(s_props, "{\"a\": 5}")
  assert_imported_rejects(s_props, "{\"a\": \"bad\"}")

  // Type array narrows to listed types and scopes keywords per branch
  let s_multi = "{\"type\": [\"string\", \"integer\"], \"minLength\": 3, \"minimum\": 10}"
  assert_imported_accepts(s_multi, "\"abc\"")
  assert_imported_accepts(s_multi, "10")
  assert_imported_accepts(s_multi, "10.0")
  assert_imported_rejects(s_multi, "\"ab\"")
  assert_imported_rejects(s_multi, "9")
  assert_imported_rejects(s_multi, "10.5")
  assert_imported_rejects(s_multi, "true")
  assert_imported_rejects(s_multi, "null")

  // Boolean schemas true / false
  assert_imported_accepts("true", "null")
  assert_imported_accepts("true", "{\"a\": [1, true]}")
  assert_imported_rejects("false", "null")
  assert_imported_rejects("false", "1")
  assert_imported_rejects("false", "{}")
}

///|
test "import_json_schema required, default annotation, const, and enum semantics" {
  // Required property with default or const MUST fail when missing
  let s_req_def =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "host": { "type": "string", "default": "127.0.0.1" },
    #|    "ver": { "const": 1 }
    #|  },
    #|  "required": ["host", "ver"]
    #|}
  assert_imported_accepts(s_req_def, "{\"host\": \"localhost\", \"ver\": 1}")
  assert_imported_accepts(s_req_def, "{\"host\": \"localhost\", \"ver\": 1.0}")
  assert_imported_rejects(s_req_def, "{\"ver\": 1}")
  assert_imported_rejects(s_req_def, "{\"host\": \"localhost\"}")
  assert_imported_rejects(s_req_def, "{}")

  // const object inside open parent MUST still be recursively closed & require all keys
  let s_const_obj =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "cfg": { "const": { "a": 1, "nested": { "k": "v" } } }
    #|  },
    #|  "required": ["cfg"]
    #|}
  assert_imported_accepts(
    s_const_obj, "{\"cfg\": {\"a\": 1, \"nested\": {\"k\": \"v\"}}, \"extra_parent\": true}",
  )
  assert_imported_accepts(
    s_const_obj, "{\"cfg\": {\"a\": 1.0, \"nested\": {\"k\": \"v\"}}}",
  )
  assert_imported_rejects(
    s_const_obj, "{\"cfg\": {\"a\": 1, \"b\": 2, \"nested\": {\"k\": \"v\"}}}",
  )
  assert_imported_rejects(
    s_const_obj, "{\"cfg\": {\"a\": 1, \"nested\": {\"k\": \"v\", \"z\": 0}}}",
  )
  assert_imported_rejects(s_const_obj, "{\"cfg\": {\"a\": 1}}")

  // enum with object & numbers + empty enum
  let s_enum = "{\"enum\": [{\"a\": 1}, \"ok\", 2]}"
  assert_imported_accepts(s_enum, "{\"a\": 1}")
  assert_imported_accepts(s_enum, "{\"a\": 1.0}")
  assert_imported_accepts(s_enum, "\"ok\"")
  assert_imported_accepts(s_enum, "2.0")
  assert_imported_rejects(s_enum, "{\"a\": 1, \"b\": 2}")
  assert_imported_rejects(s_enum, "{}")
  assert_imported_rejects("{\"enum\": []}", "null")
  assert_imported_rejects("{\"enum\": []}", "1")
}

///|
test "import_json_schema additionalProperties and patternProperties exact semantics" {
  // additionalProperties: false + orphan required without patternProperties -> unsatisfiable
  let s_impossible =
    #|{
    #|  "type": "object",
    #|  "properties": { "a": { "type": "integer" } },
    #|  "required": ["x"],
    #|  "additionalProperties": false
    #|}
  assert_imported_rejects(s_impossible, "{\"x\": 1}")
  assert_imported_rejects(s_impossible, "{}")

  // additionalProperties: false + patternProperties + matching orphan required
  let s_pat_req =
    #|{
    #|  "type": "object",
    #|  "properties": { "a": { "type": "integer" } },
    #|  "patternProperties": { "^x_": { "type": "string" } },
    #|  "required": ["x_id"],
    #|  "additionalProperties": false
    #|}
  assert_imported_accepts(s_pat_req, "{\"x_id\": \"ok\"}")
  assert_imported_accepts(
    s_pat_req, "{\"a\": 1, \"x_id\": \"ok\", \"x_tag\": \"v\"}",
  )
  assert_imported_rejects(s_pat_req, "{\"a\": 1}")
  assert_imported_rejects(s_pat_req, "{\"x_id\": 123}")
  assert_imported_rejects(s_pat_req, "{\"x_id\": \"ok\", \"other\": \"no\"}")

  // additionalProperties schema excludes properties & patternProperties, NOT orphan required
  let s_addl_schema =
    #|{
    #|  "type": "object",
    #|  "properties": { "a": { "type": "integer" }, "x_num": { "type": "integer" } },
    #|  "patternProperties": { "^x_": { "minimum": 10 } },
    #|  "additionalProperties": { "type": "boolean" },
    #|  "required": ["a", "extra_flag"]
    #|}
  assert_imported_accepts(
    s_addl_schema, "{\"a\": 1, \"x_num\": 15, \"x_str\": \"ok\", \"extra_flag\": true, \"z\": false}",
  )
  assert_imported_rejects(
    s_addl_schema, "{\"a\": 1, \"x_num\": 5, \"extra_flag\": true}",
  )
  assert_imported_rejects(
    s_addl_schema, "{\"a\": 1, \"extra_flag\": \"not-bool\"}",
  )
  assert_imported_rejects(
    s_addl_schema, "{\"a\": 1, \"extra_flag\": true, \"z\": 42}",
  )
}

///|
test "import_json_schema Draft-07 and Draft 2020-12 tuples, combinators, and integer semantics" {
  // Draft 2020-12 prefixItems + items: false / schema / omitted
  let s_tup_closed =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "array",
    #|  "prefixItems": [{ "type": "integer" }, { "type": "string" }],
    #|  "items": false
    #|}
  assert_imported_accepts(s_tup_closed, "[]")
  assert_imported_accepts(s_tup_closed, "[1]")
  assert_imported_accepts(s_tup_closed, "[1.0, \"ok\"]")
  assert_imported_rejects(s_tup_closed, "[1, \"ok\", true]")
  assert_imported_rejects(s_tup_closed, "[\"bad\"]")

  let s_tup_tail =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "array",
    #|  "prefixItems": [{ "type": "integer" }, { "type": "string" }],
    #|  "items": { "type": "boolean" }
    #|}
  assert_imported_accepts(s_tup_tail, "[]")
  assert_imported_accepts(s_tup_tail, "[1, \"a\", true, false]")
  assert_imported_rejects(s_tup_tail, "[1, \"a\", 99]")

  // Draft-07 tuple items + additionalItems
  let s_d7_tup =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "type": "array",
    #|  "items": [{ "type": "integer" }, { "type": "string" }],
    #|  "additionalItems": false
    #|}
  assert_imported_accepts(s_d7_tup, "[]")
  assert_imported_accepts(s_d7_tup, "[1]")
  assert_imported_accepts(s_d7_tup, "[1, \"x\"]")
  assert_imported_rejects(s_d7_tup, "[1, \"x\", 3]")

  // oneOf with duplicate branches MUST always fail (count == 2)
  let s_dup_oneof = "{\"oneOf\": [{\"type\": \"string\"}, {\"type\": \"string\"}]}"
  assert_imported_rejects(s_dup_oneof, "\"hello\"")
  assert_imported_rejects(s_dup_oneof, "42")

  // not, allOf, anyOf
  let s_not = "{\"not\": {\"type\": \"string\"}}"
  assert_imported_accepts(s_not, "42")
  assert_imported_accepts(s_not, "null")
  assert_imported_rejects(s_not, "\"no\"")

  // JSON Schema integer accepts 1, 1.0, 1e0 and rejects 1.5 and "1"
  let s_int = "{\"type\": \"integer\"}"
  assert_imported_accepts(s_int, "1")
  assert_imported_accepts(s_int, "1.0")
  assert_imported_accepts(s_int, "1e0")
  assert_imported_rejects(s_int, "1.5")
  assert_imported_rejects(s_int, "\"1\"")

  // Exact large integer minimum (> 2^53)
  let s_big = "{\"type\": \"integer\", \"minimum\": 9007199254740993}"
  assert_imported_accepts(s_big, "9007199254740993")
  assert_imported_rejects(s_big, "9007199254740992")
}

///|
test "import_json_schema $defs/$ref Draft-07 vs 2020-12, RFC 6901 escapes, recursion, and cycle/dangling errors" {
  // Draft-07 ignores sibling keywords alongside $ref
  let s_d7_ref =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "definitions": { "Str": { "type": "string" } },
    #|  "$ref": "#/definitions/Str",
    #|  "minLength": 10
    #|}
  assert_imported_accepts(s_d7_ref, "\"hi\"")

  // Draft 2020-12 unifies sibling keywords alongside $ref
  let s_2020_ref =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": { "Str": { "type": "string" } },
    #|  "$ref": "#/$defs/Str",
    #|  "minLength": 5
    #|}
  assert_imported_accepts(s_2020_ref, "\"hello\"")
  assert_imported_rejects(s_2020_ref, "\"hi\"")

  // RFC 6901 ~0 / ~1 and URI percent-decoding in $ref
  let s_esc_ref =
    #|{
    #|  "$defs": {
    #|    "a/b~c d": { "type": "integer", "minimum": 1 }
    #|  },
    #|  "$ref": "#/$defs/a~1b~0c%20d"
    #|}
  assert_imported_accepts(s_esc_ref, "5")
  assert_imported_rejects(s_esc_ref, "0")

  // Collision-free def naming when $defs has "Schema"
  let s_collide =
    #|{
    #|  "$defs": { "Schema": { "type": "string", "minLength": 2 } },
    #|  "type": "object",
    #|  "properties": { "name": { "$ref": "#/$defs/Schema" } },
    #|  "required": ["name"]
    #|}
  assert_imported_accepts(s_collide, "{\"name\": \"ok\"}")
  assert_imported_rejects(s_collide, "{\"name\": \"x\"}")

  // Guarded recursive linked list (#Node)
  let s_rec =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "Node": {
    #|      "type": "object",
    #|      "properties": {
    #|        "val": { "type": "integer" },
    #|        "next": { "$ref": "#/$defs/Node" }
    #|      },
    #|      "required": ["val"],
    #|      "additionalProperties": false
    #|    }
    #|  },
    #|  "$ref": "#/$defs/Node"
    #|}
  let rec_cue = match @codec.import_json_schema(s_rec) {
    Ok(s) => s
    Err(errs) => fail("unexpected recursive import error: \{format_errs(errs)}")
  }
  let cfg = js_test_eval_config()
  let wrapped = "\{rec_cue}\nroot: #Schema\n"
  match
    @codec.vet_json_with_config(
      wrapped, "{\"root\":{\"val\":1,\"next\":{\"val\":2,\"next\":{\"val\":3}}}}",
      cfg,
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail("expected valid recursive list to pass: \{format_errs(errs)}")
  }
  match
    @codec.vet_json_with_config(
      wrapped, "{\"root\":{\"val\":1,\"next\":{\"val\":\"bad\"}}}", cfg,
    ) {
    Ok(_) => fail("expected deep invalid node to fail")
    Err(errs) => assert_eq(errs[0].format_path(), "root.next.val")
  }

  // External $ref, anchor $ref, dangling $ref, unguarded self & mutual cycles
  match @codec.import_json_schema("{\"$ref\":\"https://example.com/a.json\"}") {
    Ok(_) => fail("expected external $ref error")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["$ref"])
    }
  }
  match @codec.import_json_schema("{\"$ref\":\"#myAnchor\"}") {
    Ok(_) => fail("expected anchor $ref error")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["$ref"])
    }
  }
  match @codec.import_json_schema("{\"$ref\":\"#/$defs/Missing\"}") {
    Ok(_) => fail("expected dangling $ref error")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["$ref"])
    }
  }
  match @codec.import_json_schema("{\"$ref\":\"#\"}") {
    Ok(_) => fail("expected CycleError on direct self $ref")
    Err(errs) => assert_eq(errs[0].kind, CycleError)
  }
  match
    @codec.import_json_schema(
      "{\"$defs\":{\"A\":{\"$ref\":\"#/$defs/B\"},\"B\":{\"$ref\":\"#/$defs/A\"}},\"$ref\":\"#/$defs/A\"}",
    ) {
    Ok(_) => fail("expected CycleError on mutual unguarded $ref cycle")
    Err(errs) => assert_eq(errs[0].kind, CycleError)
  }
}

///|
test "import_json_schema handles comment sanitization and CUE identifier shadowing" {
  let s_meta =
    #|{
    #|  "title": "User\nInjected: 1",
    #|  "description": "Line1\r\nLine2",
    #|  "type": "object",
    #|  "properties": {
    #|    "string": { "type": "string", "minLength": 2 },
    #|    "strings": { "type": "string", "maxLength": 4 },
    #|    "close": { "type": "object", "properties": { "k": { "type": "integer" } }, "additionalProperties": false }
    #|  },
    #|  "required": ["string", "strings"]
    #|}
  assert_imported_accepts(
    s_meta, "{\"string\": \"abc\", \"strings\": \"ok\", \"close\": {\"k\": 1}}",
  )
  assert_imported_rejects(s_meta, "{\"string\": \"a\", \"strings\": \"ok\"}")
  assert_imported_rejects(
    s_meta, "{\"string\": \"abc\", \"strings\": \"ok\", \"close\": {\"k\": 1, \"extra\": 2}}",
  )
}

///|
test "export_json_schema exports scalars, bounds, structs, tuples, enums, validators, matchN, and recursive $defs/$ref" {
  let cfg = js_test_eval_config()
  let src =
    #|import (
    #|  "strings"
    #|  "list"
    #|  "math"
    #|  "struct"
    #|)
    #|#Address: {
    #|  city: string & strings.MinRunes(2) & strings.MaxRunes(50)
    #|  zip:  =~"^[0-9]{5}$" & !~"^00000$"
    #|}
    #|#Node: {
    #|  val:   int
    #|  next?: #Node
    #|}
    #|#User: {
    #|  name:    string | *"anon"
    #|  age:     int & >=0 & <=150 & !=13
    #|  score:   number & >0 & <100 & math.MultipleOf(5)
    #|  role:    "admin" | "user" | *"user"
    #|  tags:    [...string] & list.MinItems(1) & list.MaxItems(5) & list.UniqueItems()
    #|  pair:    [int, string]
    #|  openTup: [int, ...bool]
    #|  addr:    #Address
    #|  meta:    { [string]: string } & struct.MinFields(1) & struct.MaxFields(10)
    #|  choice:  matchN(1, [int, string])
    #|  nonNull: matchN(0, [null])
    #|  neither: matchN(0, [int, bool])
    #|}
  // The exact original fixture now explicitly requires a rejection: its
  // tags uniqueness claim cannot imply equivalence for sibling int values.
  match @codec.export_json_schema_with_config(src, cfg, def_name="#User") {
    Ok(_) =>
      fail("carried uniqueness must not mask the sibling integer-kind mismatch")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].format_path(), "tags.uniqueItems")
      assert_true(errs[0].message.contains("age"))
    }
  }
  // Preserve all ordinary exporter assertions on precisely the same fixture
  // with only the uniqueness predicate removed.
  let parts = src.split(" & list.UniqueItems()").collect()
  assert_eq(parts.length(), 2)
  let ordinary_src = parts[0].to_owned() + parts[1].to_owned()
  match
    @codec.export_json_schema_with_config(ordinary_src, cfg, def_name="#User") {
    Ok(json) => {
      assert_true(
        json.contains(
          "\"$schema\":\"https://json-schema.org/draft/2020-12/schema\"",
        ),
      )
      assert_true(json.contains("\"$defs\":{\"Address\":"))
      assert_true(json.contains("\"addr\":{\"$ref\":\"#/$defs/Address\"}"))
      assert_true(json.contains("\"minLength\":2"))
      assert_true(json.contains("\"maxLength\":50"))
      assert_true(json.contains("\"pattern\":\"^[0-9]{5}$\""))
      assert_true(json.contains("\"not\":{\"pattern\":\"^00000$\"}"))
      assert_true(json.contains("\"default\":\"anon\""))
      assert_true(json.contains("\"enum\":[\"admin\",\"user\"]"))
      assert_true(json.contains("\"minimum\":0"))
      assert_true(json.contains("\"maximum\":150"))
      assert_true(json.contains("\"not\":{\"enum\":[13]}"))
      assert_true(json.contains("\"exclusiveMinimum\":0"))
      assert_true(json.contains("\"exclusiveMaximum\":100"))
      assert_true(json.contains("\"multipleOf\":5"))
      assert_true(json.contains("\"minItems\":1"))
      assert_true(json.contains("\"maxItems\":5"))
      assert_false(json.contains("\"uniqueItems\":true"))
      assert_true(
        json.contains(
          "\"pair\":{\"items\":false,\"maxItems\":2,\"minItems\":2,\"prefixItems\":[{\"type\":\"integer\"},{\"type\":\"string\"}],\"type\":\"array\"}",
        ),
      )
      assert_true(
        json.contains(
          "\"openTup\":{\"items\":{\"type\":\"boolean\"},\"minItems\":1,\"prefixItems\":[{\"type\":\"integer\"}],\"type\":\"array\"}",
        ),
      )
      assert_true(json.contains("\"minProperties\":1"))
      assert_true(json.contains("\"maxProperties\":10"))
      assert_true(
        json.contains(
          "\"choice\":{\"oneOf\":[{\"type\":\"integer\"},{\"type\":\"string\"}]}",
        ),
      )
      assert_true(json.contains("\"nonNull\":{\"not\":{\"type\":\"null\"}}"))
      assert_true(
        json.contains(
          "\"neither\":{\"not\":{\"anyOf\":[{\"type\":\"integer\"},{\"type\":\"boolean\"}]}}",
        ),
      )
    }
    Err(errs) => fail("unexpected export error: \{format_errs(errs)}")
  }
  // Original tags predicate, exported independently in its proven domain.
  match
    @codec.export_json_schema_with_config(
      "import \"list\"\n#Tags: [...string] & list.MinItems(1) & list.MaxItems(5) & list.UniqueItems()",
      cfg,
      def_name="#Tags",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"uniqueItems\":true"))
      assert_true(json.contains("\"minItems\":1"))
      assert_true(json.contains("\"maxItems\":5"))
    }
    Err(errs) =>
      fail("safe tags export obligation failed: \{format_errs(errs)}")
  }
  // Recursive #Node -> $defs + $ref
  match @codec.export_json_schema_with_config(src, cfg, def_name="#Node") {
    Ok(json) => {
      assert_true(json.contains("\"$defs\":{\"Node\":"))
      assert_true(json.contains("\"$ref\":\"#/$defs/Node\""))
      assert_true(json.contains("\"next\":{\"$ref\":\"#/$defs/Node\"}"))
    }
    Err(errs) => fail("unexpected recursive export error: \{format_errs(errs)}")
  }
}

///|
test "export_json_schema distinguishes unsatisfiable bottom (false) vs runtime errors and fails closed with paths" {
  let cfg = js_test_eval_config()
  // Explicit _|_ and conflict -> JSON Schema false
  assert_eq(
    @codec.export_json_schema_with_config("#Never: _|_", cfg, def_name="#Never"),
    Ok("false"),
  )
  assert_eq(
    @codec.export_json_schema_with_config("#Bad: 1 & 2", cfg, def_name="#Bad"),
    Ok("false"),
  )
  match
    @codec.export_json_schema_with_config(
      "#Obj: { ok: int, impossible?: _|_ }",
      cfg,
      def_name="#Obj",
    ) {
    Ok(json) => assert_true(json.contains("\"impossible\":false"))
    Err(errs) => fail("unexpected error: \{format_errs(errs)}")
  }
  // Runtime errors (UndefinedRef, CycleError, SyntaxError) MUST return Err, never `false`
  match
    @codec.export_json_schema_with_config(
      "#Bad: unknown_ref",
      cfg,
      def_name="#Bad",
    ) {
    Ok(j) => fail("expected UndefinedRef Err, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, UndefinedRef)
  }
  match
    @codec.export_json_schema_with_config(
      "#Cyc: { next: #Cyc }",
      cfg,
      def_name="#Cyc",
    ) {
    Ok(j) => fail("expected CycleError Err, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, CycleError)
  }
  match @codec.export_json_schema_with_config("a: (", cfg) {
    Ok(j) => fail("expected SyntaxError Err, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
  }
  // Fail-closed InvalidArg with exact CUE field paths
  match
    @codec.export_json_schema_with_config(
      "#S: { payload: bytes }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for bytes, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["payload"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { s: >\"a\" }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for string inequality, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["s"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "import \"net\"\n#S: { host: net.IPv4 }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for net.IPv4, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["host"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { x: matchN(2, [int, >0]) }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for matchN(2, ...), got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["x"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { m: { [>\"a\"]: int } }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for complex pattern key, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["m"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { m: close({ a?: int }) & close({ b?: int }) }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for multi-clause closedness, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["m"])
    }
  }
}

///|
test "export_json_schema_files_with_config supports multi-file packages and enforces output limits" {
  let f1 = @syntax.parse_file(
    (
      #|let minPort = 1024
      #|#Base: {
      #|  port: int & >=minPort & <=65535
      #|}
    ),
  ).unwrap()
  let f2 = @syntax.parse_file(
    (
      #|let minPort = 99999
      #|#Service: {
      #|  #Base
      #|  host: string
      #|}
      #|_unused: minPort
    ),
  ).unwrap()
  let cfg = js_test_eval_config()
  match
    @codec.export_json_schema_files_with_config(
      [f1, f2],
      cfg,
      def_name="#Service",
      indent=2,
    ) {
    Ok(json) => {
      assert_true(json.contains("\"minimum\": 1024"))
      assert_true(json.contains("\"maximum\": 65535"))
      assert_true(
        json.contains("\"host\": {\n      \"type\": \"string\"\n    }"),
      )
    }
    Err(errs) =>
      fail("unexpected multi-file export error: \{format_errs(errs)}")
  }
  // Tight output byte limit
  let tight_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  })
  match @codec.export_json_schema_with_config("a: string", tight_cfg) {
    Ok(j) => fail("expected ResourceLimit, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  // Tight output byte limit on import_json_schema
  match
    @codec.import_json_schema(
      "{\"type\":\"object\",\"properties\":{\"longFieldName\":{\"type\":\"string\"}}}",
      limits={ ..@eval.EvalLimits::default(), max_output_bytes: 12, },
    ) {
    Ok(c) => fail("expected ResourceLimit, got \{c}")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
}

///|
test "verifier regression: closedness with patterns, non-ECMA regex export, recursive deferred closing, and hidden helper def_name collision" {
  let cfg = js_test_eval_config()
  // 1. Closed struct unified with extra patterns MUST fail closed (never widen allowed keys)
  match
    @codec.export_json_schema_with_config(
      "#Closed: { a: int }\n#S: #Closed & { [string]: int }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for #Closed & {[string]: int}, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
  match
    @codec.export_json_schema_with_config(
      "#Closed: { a: int }\n#S: { sub: #Closed & { [=~\"^x_\"]: string } }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail("expected InvalidArg for #Closed & {[=~\"^x_\"]: string}, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["sub"])
    }
  }
  // 2. Non-ECMA-262 regexes in string constraints and patternProperties MUST fail closed on export
  match
    @codec.export_json_schema_with_config(
      "#S: { a: =~\"(?i)abc\" }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for (?i) regex export, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["a"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { a: =~\"\\\\p{Greek}\" }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for \\p{Greek} regex export, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["a"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { m: { [=~\"(?i)^x_\"]: int } }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected InvalidArg for non-ECMA patternProperties export, got \{j}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["m"])
    }
  }
  // 3. Deferred recursive optional fields preserve closedness & reject recursive conjunctions
  match
    @codec.export_json_schema_with_config(
      "#Node: { val: int, next?: { child: #Node } }",
      cfg,
      def_name="#Node",
    ) {
    Ok(json) =>
      assert_true(
        json.contains(
          "\"next\":{\"additionalProperties\":false,\"properties\":{\"child\":{\"$ref\":\"#/$defs/Node\"}},\"required\":[\"child\"],\"type\":\"object\"}",
        ),
      )
    Err(errs) =>
      fail("unexpected error on nested recursive struct: \{format_errs(errs)}")
  }
  match
    @codec.export_json_schema_with_config(
      "#Node: { val: int, next?: #Node | { empty: true } }",
      cfg,
      def_name="#Node",
    ) {
    Ok(json) =>
      assert_true(
        json.contains(
          "{\"additionalProperties\":false,\"properties\":{\"empty\":{\"const\":true}},\"required\":[\"empty\"],\"type\":\"object\"}",
        ),
      )
    Err(errs) =>
      fail(
        "unexpected error on recursive disjunction struct: \{format_errs(errs)}",
      )
  }
  match
    @codec.export_json_schema_with_config(
      "#Node: { val: int, next?: #Node & { extra: string } }",
      cfg,
      def_name="#Node",
    ) {
    Ok(j) => fail("expected InvalidArg for recursive conjunction, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["#Node", "next"])
    }
  }
  // 4. def_name colliding with hidden type helper (_#js_string / _#js_number / _#js_bool)
  for
    pair in [
      (
        "_#js_string", "{\"type\":\"object\",\"properties\":{\"string\":{\"type\":\"string\"}},\"required\":[\"string\"]}",
        "{\"string\":\"ok\"}",
      ),
      (
        "_#js_number", "{\"type\":\"object\",\"properties\":{\"number\":{\"type\":\"number\"}},\"required\":[\"number\"]}",
        "{\"number\":42}",
      ),
      (
        "_#js_bool", "{\"type\":\"object\",\"properties\":{\"bool\":{\"type\":\"boolean\"}},\"required\":[\"bool\"]}",
        "{\"bool\":true}",
      ),
    ] {
    let (dname, schema, inst) = pair
    assert_imported_accepts(schema, inst, def_name=dname)
  }
}

///|
test "Batch 1B-1 fixes: RFC 6901 §6 fragment $ref, regex [^^] bypass & ECMAScript/RE2 parity, scanner step budgets, $ref O(1) cache, and prescan" {
  let cfg = js_test_eval_config()

  // 1. RFC 6901 §6: percent-decode ENTIRE fragment BEFORE splitting on `/`
  let s_rfc6901 =
    #|{
    #|  "$defs": {
    #|    "a": {
    #|      "type": "object",
    #|      "properties": {
    #|        "b": { "type": "integer", "minimum": 10 }
    #|      }
    #|    },
    #|    "a/properties/b": { "type": "string" }
    #|  },
    #|  "$ref": "#/$defs/a%2Fproperties%2Fb"
    #|}
  assert_imported_accepts(s_rfc6901, "15")
  assert_imported_rejects(s_rfc6901, "5")
  assert_imported_rejects(s_rfc6901, "\"hello\"")

  // Meanwhile `~1` resolves to the literal key `"a/properties/b"`
  let s_tilde1 =
    #|{
    #|  "$defs": {
    #|    "a": {
    #|      "type": "object",
    #|      "properties": {
    #|        "b": { "type": "integer", "minimum": 10 }
    #|      }
    #|    },
    #|    "a/properties/b": { "type": "string" }
    #|  },
    #|  "$ref": "#/$defs/a~1properties~1b"
    #|}
  assert_imported_accepts(s_tilde1, "\"hello\"")
  assert_imported_rejects(s_tilde1, "15")

  // Percent-encoded leading `/` (`#%2F...`) and `%7E1` (`~1` after percent-decode)
  let s_leading_pct =
    #|{
    #|  "$defs": {
    #|    "a": { "properties": { "b": { "type": "integer", "minimum": 10 } } },
    #|    "a/properties/b": { "type": "string" }
    #|  },
    #|  "$ref": "#%2F$defs%2Fa%2Fproperties%2Fb"
    #|}
  assert_imported_accepts(s_leading_pct, "12")
  assert_imported_rejects(s_leading_pct, "\"hello\"")

  let s_pct_tilde =
    #|{
    #|  "$defs": {
    #|    "a/properties/b": { "type": "string" }
    #|  },
    #|  "$ref": "#/$defs/a%7E1properties%7E1b"
    #|}
  assert_imported_accepts(s_pct_tilde, "\"ok\"")
  assert_imported_rejects(s_pct_tilde, "12")

  // 2. Regex char-class `[^^](?i)a` bypass MUST be rejected on both import and export
  match
    @codec.import_json_schema("{\"type\":\"string\",\"pattern\":\"[^^](?i)a\"}") {
    Ok(cue) => fail("expected InvalidArg for [^^](?i)a, got:\n\{cue}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["pattern"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { p: =~\"[^^](?i)a\" }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg on export for [^^](?i)a, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["p"])
    }
  }
  // Valid `[^^]` still works (rejects "^", accepts "a")
  let s_caret = "{\"type\":\"string\",\"pattern\":\"^[^^]$\"}"
  assert_imported_accepts(s_caret, "\"a\"")
  assert_imported_rejects(s_caret, "\"^\"")

  // 3. ECMAScript vs RE2 regex parity for `.` and `\s` / `\S`
  let s_dot = "{\"type\":\"string\",\"pattern\":\"^.$\"}"
  assert_imported_accepts(s_dot, "\"a\"")
  assert_imported_rejects(s_dot, "\"\\n\"")
  assert_imported_rejects(s_dot, "\"\\r\"")
  assert_imported_rejects(s_dot, "\"\\u2028\"")
  assert_imported_rejects(s_dot, "\"\\u2029\"")

  // Round-trip imported `^.$` back through export_json_schema cleanly!
  let dot_cue = @codec.import_json_schema(s_dot).unwrap()
  match
    @codec.export_json_schema_with_config(dot_cue, cfg, def_name="#Schema") {
    Ok(exported) =>
      assert_true(exported.contains("[^\\\\n\\\\r\\\\u2028\\\\u2029]"))
    Err(errs) =>
      fail(
        "expected imported dot regex to export cleanly: \{format_errs(errs)}",
      )
  }

  // `\s` / `\S` parity including NBSP `\u00a0` and Unicode line separators
  let s_ws = "{\"type\":\"string\",\"pattern\":\"^\\\\s$\"}"
  assert_imported_accepts(s_ws, "\" \"")
  assert_imported_accepts(s_ws, "\"\\t\"")
  assert_imported_accepts(s_ws, "\"\\u000b\"")
  assert_imported_accepts(s_ws, "\"\\u00a0\"")
  assert_imported_accepts(s_ws, "\"\\u2028\"")
  assert_imported_accepts(s_ws, "\"\\u2029\"")
  assert_imported_accepts(s_ws, "\"\\u3000\"")
  assert_imported_accepts(s_ws, "\"\\ufeff\"")
  assert_imported_rejects(s_ws, "\"a\"")
  assert_imported_rejects(s_ws, "\"\\u0085\"")

  let s_not_ws = "{\"type\":\"string\",\"pattern\":\"^\\\\S$\"}"
  assert_imported_rejects(s_not_ws, "\" \"")
  assert_imported_rejects(s_not_ws, "\"\\u00a0\"")
  assert_imported_rejects(s_not_ws, "\"\\u2028\"")
  assert_imported_accepts(s_not_ws, "\"a\"")
  assert_imported_accepts(s_not_ws, "\"\\u0085\"")

  // Export fails closed on raw RE2 `.`, `\s`, `\S`, `[\s]`
  for
    pair in [
      ("#S: { a: =~\"^.$\" }", ["a"]),
      ("#S: { a: =~\"^\\\\s$\" }", ["a"]),
      ("#S: { a: =~\"^\\\\S$\" }", ["a"]),
      ("#S: { a: =~\"^[\\\\s]$\" }", ["a"]),
      ("#S: { m: { [=~\"^a.b$\"]: int } }", ["m"]),
    ] {
    let (src, exp_path) = pair
    match @codec.export_json_schema_with_config(src, cfg, def_name="#S") {
      Ok(j) => fail("expected InvalidArg for `\{src}`, got \{j}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, exp_path)
      }
    }
  }
  // Escaped `\.` and `.` inside `[...]` remain portable and export cleanly
  match
    @codec.export_json_schema_with_config(
      "#S: { a: =~\"^a\\\\.b$\", b: =~\"^[a.b]$\" }",
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"pattern\":\"^a\\\\.b$\""))
      assert_true(json.contains("\"pattern\":\"^[a.b]$\""))
    }
    Err(errs) =>
      fail("unexpected export failure for literal dot: \{format_errs(errs)}")
  }

  // 4. JSON scanner step budget under low `max_eval_steps`
  let low_steps : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 5,
  }
  let long_ws = String::make(2000, ' ') + "{}"
  match @codec.import_json_schema(long_ws, limits=low_steps) {
    Ok(_) => fail("expected ResourceLimit on long whitespace")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  let long_str = "{\"const\":\"" + String::make(2000, 'a') + "\"}"
  match @codec.import_json_schema(long_str, limits=low_steps) {
    Ok(_) => fail("expected ResourceLimit on long string")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  let long_num = "{\"minimum\":1" + String::make(2000, '0') + "}"
  match @codec.import_json_schema(long_num, limits=low_steps) {
    Ok(_) => fail("expected ResourceLimit on long number")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }

  // 5. Repeated `$ref` O(1) cache & object key index
  let defs_sb = StringBuilder()
  defs_sb.write_string("{\"$defs\":{")
  for i in 0..<80 {
    if i > 0 {
      defs_sb.write_char(',')
    }
    defs_sb.write_string("\"d\{i}\":{\"type\":\"integer\"}")
  }
  defs_sb.write_string("},\"type\":\"object\",\"properties\":{")
  for i in 0..<80 {
    if i > 0 {
      defs_sb.write_char(',')
    }
    defs_sb.write_string("\"p\{i}\":{\"$ref\":\"#/$defs/d79\"}")
  }
  defs_sb.write_string("}}")
  match @codec.import_json_schema(defs_sb.to_string()) {
    Ok(cue) => assert_true(cue.contains("#d79"))
    Err(errs) =>
      fail("unexpected error on repeated $ref schema: \{format_errs(errs)}")
  }

  // 6. Name pre-scan does NOT skip `$defs.required` as the `required` keyword
  let s_prescan =
    #|{
    #|  "$defs": {
    #|    "required": {
    #|      "type": "object",
    #|      "properties": {
    #|        "math": { "type": "integer", "multipleOf": 2 }
    #|      },
    #|      "required": ["math"]
    #|    }
    #|  },
    #|  "$ref": "#/$defs/required"
    #|}
  assert_imported_accepts(s_prescan, "{\"math\": 4}")
  assert_imported_rejects(s_prescan, "{\"math\": 3}")
  assert_imported_rejects(s_prescan, "{}")
}

///|
test "Batch 1B-2 fixes: tuple pre-allocation check, exact output budget without double-counting, unreferenced $defs validation, and Draft-07 checks" {
  // 7. 200-item `prefixItems` with 400 KB item 0 under default 4 MiB `max_output_bytes`
  let big_const = String::make(400_000, 'x')
  let tup_sb = StringBuilder()
  tup_sb.write_string("{\"type\":\"array\",\"prefixItems\":[{\"const\":\"")
  tup_sb.write_string(big_const)
  tup_sb.write_string("\"}")
  for _ in 1..<200 {
    tup_sb.write_string(",{\"type\":\"integer\"}")
  }
  tup_sb.write_string("]}")
  match @codec.import_json_schema(tup_sb.to_string()) {
    Ok(_) => fail("expected ResourceLimit on 200-item 400KB tuple expansion")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }

  // 8. Output budget exact-limit without double-counting
  let s_const_arr = "{\"const\":[\"" + String::make(200, 'a') + "\"]}"
  let full_cue = @codec.import_json_schema(s_const_arr).unwrap()
  let mut exact_bytes = 0
  for ch in full_cue {
    let code = ch.to_int()
    exact_bytes += if code <= 0x7F {
      1
    } else if code <= 0x7FF {
      2
    } else if code <= 0xFFFF {
      3
    } else {
      4
    }
  }
  // Succeeds when `max_output_bytes` fits actual CUE output (300 and exact_bytes)
  match
    @codec.import_json_schema(s_const_arr, limits={
      ..@eval.EvalLimits::default(),
      max_output_bytes: 300,
    }) {
    Ok(c) => assert_eq(c, full_cue)
    Err(errs) =>
      fail("expected 300-byte limit to succeed: \{format_errs(errs)}")
  }
  match
    @codec.import_json_schema(s_const_arr, limits={
      ..@eval.EvalLimits::default(),
      max_output_bytes: exact_bytes,
    }) {
    Ok(c) => assert_eq(c, full_cue)
    Err(errs) =>
      fail(
        "expected exact \{exact_bytes}-byte limit to succeed: \{format_errs(errs)}",
      )
  }
  // Fails when `max_output_bytes` is 1 byte smaller than actual formatted CUE
  match
    @codec.import_json_schema(s_const_arr, limits={
      ..@eval.EvalLimits::default(),
      max_output_bytes: exact_bytes - 1,
    }) {
    Ok(_) => fail("expected ResourceLimit at exact_bytes - 1")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }

  // 9. Validate ALL `$defs` / `definitions` entries even when unreferenced
  match
    @codec.import_json_schema("{\"$defs\":{\"bad\":42},\"type\":\"string\"}") {
    Ok(_) => fail("expected InvalidArg for unreferenced non-schema $defs entry")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["$defs", "bad"])
    }
  }
  match
    @codec.import_json_schema(
      "{\"$defs\":{\"bad\":{\"unevaluatedProperties\":false}},\"type\":\"string\"}",
    ) {
    Ok(_) =>
      fail("expected InvalidArg for unreferenced unsupported keyword in $defs")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["$defs", "bad", "unevaluatedProperties"])
    }
  }
  // Draft-07 unreferenced invalid entry inside `definitions` alongside `$ref`
  match
    @codec.import_json_schema(
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"definitions\":{\"bad\":42,\"Ok\":{\"type\":\"string\"}},\"$ref\":\"#/definitions/Ok\"}",
    ) {
    Ok(_) =>
      fail("expected InvalidArg for Draft-07 unreferenced definitions.bad")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["definitions", "bad"])
    }
  }
  // Valid unreferenced `$defs` succeeds WITHOUT emitting unreferenced definitions or unused imports
  match
    @codec.import_json_schema(
      "{\"$defs\":{\"Unused\":{\"type\":\"string\",\"minLength\":2}},\"type\":\"integer\"}",
    ) {
    Ok(cue) => {
      assert_true(!cue.contains("#Unused"))
      assert_true(!cue.contains("strings"))
    }
    Err(errs) =>
      fail("unexpected error on valid unreferenced $defs: \{format_errs(errs)}")
  }

  // 10. Draft-07 meta-schema checks: empty array `items: []`, empty `enum: []`, duplicate `enum`
  for
    pair in [
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"type\":\"array\",\"items\":[]}",
        ["items"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"enum\":[]}",
        ["enum"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"enum\":[1,1]}",
        ["enum", "1"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"enum\":[1,1.0]}",
        ["enum", "1"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"enum\":[{\"a\":1,\"b\":2},{\"b\":2.0,\"a\":1.0}]}",
        ["enum", "1"],
      ),
    ] {
    let (schema, exp_path) = pair
    match @codec.import_json_schema(schema) {
      Ok(c) => fail("expected Draft-07 InvalidArg for \{schema}, got:\n\{c}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, exp_path)
      }
    }
  }
}

///|
test "Batch 1C fixes: bare stdlib validators, float fail-closed, deferred AST lexical scope, root Bottom masking, iterative AST depth, and early JsVal output limit" {
  let cfg = js_test_eval_config()

  // 11. Bare stdlib validators (producing `Constrained(Top, ...)`) MUST enforce required JSON type
  let bare_cfg = @eval.EvalConfig::new(pkg_resolver=fn(
    pkg,
    name,
    args,
    budget,
  ) {
    match (pkg, name) {
      ("strings", "MinRunes")
      | ("strings", "MaxRunes")
      | ("list", "MinItems")
      | ("list", "MaxItems")
      | ("struct", "MinFields")
      | ("struct", "MaxFields")
      | ("math", "MultipleOf") if args.length() == 1 =>
        Some(
          @eval.make_constrained(
            @eval.Value::Top,
            [@eval.ValidatorConstraint::Builtin(pkg, name, args)],
            budget,
          ),
        )
      ("list", "UniqueItems") if args.is_empty() =>
        Some(
          @eval.make_constrained(
            @eval.Value::Top,
            [@eval.ValidatorConstraint::Builtin("list", "UniqueItems", [])],
            budget,
          ),
        )
      _ => None
    }
  })
  match
    @codec.export_json_schema_with_config(
      "import \"strings\"\n#S: strings.MinRunes(2)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"string\""))
      assert_true(json.contains("\"minLength\":2"))
      assert_imported_accepts(json, "\"ab\"")
      assert_imported_rejects(json, "\"a\"")
      assert_imported_rejects(json, "42")
    }
    Err(errs) =>
      fail("unexpected error on bare strings.MinRunes: \{format_errs(errs)}")
  }
  match
    @codec.export_json_schema_with_config(
      "import \"list\"\n#S: list.MinItems(1) & list.UniqueItems()",
      bare_cfg,
      def_name="#S",
    ) {
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].format_path(), "uniqueItems")
      assert_true(errs[0].message.contains("numeric kinds"))
    }
    Ok(_) =>
      fail("unbounded bare UniqueItems must not widen or narrow JSON equality")
  }
  match
    @codec.export_json_schema_with_config(
      "import \"list\"\n#S: list.MinItems(1)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"array\""))
      assert_true(json.contains("\"minItems\":1"))
      assert_imported_rejects(json, "42")
    }
    Err(errs) => fail("unexpected error on bare MinItems: \{format_errs(errs)}")
  }
  match
    @codec.export_json_schema_with_config(
      "import \"list\"\n#S: list.MinItems(1) & list.UniqueItems() & list.MaxItems(1)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"array\""))
      assert_true(json.contains("\"minItems\":1"))
      assert_true(json.contains("\"uniqueItems\":true"))
      assert_imported_rejects(json, "42")
      assert_imported_accepts(json, "[1]")
      assert_imported_rejects(json, "[1,2]")
    }
    Err(errs) =>
      fail("vacuous uniqueness must remain exportable: \{format_errs(errs)}")
  }
  match
    @codec.export_json_schema_with_config(
      "import \"struct\"\n#S: struct.MinFields(1)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"object\""))
      assert_true(json.contains("\"minProperties\":1"))
      assert_imported_rejects(json, "42")
    }
    Err(errs) =>
      fail("unexpected error on bare struct validator: \{format_errs(errs)}")
  }
  match
    @codec.export_json_schema_with_config(
      "import \"math\"\n#S: math.MultipleOf(5)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"number\""))
      assert_true(json.contains("\"multipleOf\":5"))
      assert_imported_rejects(json, "\"hello\"")
    }
    Err(errs) =>
      fail("unexpected error on bare math.MultipleOf: \{format_errs(errs)}")
  }
  // Mixed-type branches with bare validators: each branch carries its required type
  match
    @codec.export_json_schema_with_config(
      "import \"strings\"\n#S: strings.MinRunes(2) | int",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"string\""))
      assert_true(json.contains("\"minLength\":2"))
      assert_imported_accepts(json, "\"ab\"")
      assert_imported_accepts(json, "42")
      assert_imported_rejects(json, "\"a\"")
      assert_imported_rejects(json, "true")
      assert_imported_rejects(json, "null")
      assert_imported_rejects(json, "{}")
    }
    Err(errs) =>
      fail(
        "unexpected error on mixed-type disjunction with bare validator: \{format_errs(errs)}",
      )
  }
  match
    @codec.export_json_schema_with_config(
      "import \"strings\"\n#S: matchN(1, [string, int]) & strings.MinRunes(2)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"string\""))
      assert_true(json.contains("\"minLength\":2"))
      assert_imported_accepts(json, "\"ab\"")
      assert_imported_rejects(json, "\"a\"")
      assert_imported_rejects(json, "42")
    }
    Err(errs) =>
      fail("unexpected error on matchN + bare validator: \{format_errs(errs)}")
  }
  // Mixed-type branch unified with typed stdlib validator narrows cleanly to `"string"`
  match
    @codec.export_json_schema_with_config(
      "import \"strings\"\n#S: (string | int) & strings.MinRunes(2)",
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"type\":\"string\""))
      assert_true(json.contains("\"minLength\":2"))
      assert_imported_accepts(json, "\"ab\"")
      assert_imported_rejects(json, "42")
    }
    Err(errs) =>
      fail(
        "unexpected error on mixed-type branch + stdlib validator: \{format_errs(errs)}",
      )
  }
  // Incompatible base type with bare validator fails closed
  match
    @codec.export_json_schema_with_config(
      "import \"strings\"\n#S: int & strings.MinRunes(2)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected InvalidArg for incompatible int & strings.MinRunes, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
  match
    @codec.export_json_schema_with_config(
      "import \"strings\"\n#S: (string | int) & strings.MinRunes(2)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected InvalidArg for bare (string|int) & strings.MinRunes with incompatible int branch, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
  match
    @codec.export_json_schema_with_config(
      "import \"strings\"\n#S: (bool | int) & strings.MinRunes(2)",
      bare_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected InvalidArg for incompatible (bool|int) & strings.MinRunes, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }

  // 12. CUE `float` (`NumKind(Float)`) fails closed with exact path
  match @codec.export_json_schema_with_config("#S: float", cfg, def_name="#S") {
    Ok(j) => fail("expected InvalidArg for float, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, [])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { ratio: float & >0 }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for float & >0, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["ratio"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { score: float & >=0 & <=100 }",
      cfg,
      def_name="#S",
    ) {
    Ok(j) => fail("expected InvalidArg for bounded float, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["score"])
    }
  }
  // CUE `float64` is a `number` range bound (accepts `1`), so it exports `"type":"number"`
  assert_true(
    @codec.export_json_schema_with_config(
      "#S: { score: float64 }",
      cfg,
      def_name="#S",
    )
    .unwrap()
    .contains("\"type\":\"number\""),
  )
  // `number`, `int`, and `number & math.MultipleOf(1)` still export cleanly
  assert_true(
    @codec.export_json_schema_with_config("#S: number", cfg, def_name="#S")
    .unwrap()
    .contains("\"type\":\"number\""),
  )
  assert_true(
    @codec.export_json_schema_with_config(
      "import \"math\"\n#S: number & math.MultipleOf(1)",
      cfg,
      def_name="#S",
    )
    .unwrap()
    .contains("\"type\":\"integer\""),
  )

  // 13. Deferred recursive optional field referencing local `let` or shadowed field fails closed
  match
    @codec.export_json_schema_with_config(
      "#Node: {\n  let tag = \"inner\"\n  next?: { kind: tag, child: #Node }\n}",
      cfg,
      def_name="#Node",
    ) {
    Ok(j) => fail("expected InvalidArg for local let in deferred AST, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["#Node", "next"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "tag: \"outer\"\n#Node: {\n  let tag = \"inner\"\n  next?: { kind: tag, child: #Node }\n}",
      cfg,
      def_name="#Node",
    ) {
    Ok(j) =>
      fail(
        "expected InvalidArg for shadowed let in deferred AST (must NOT resolve outer), got \{j}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["#Node", "next"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      "tag: \"outer\"\n#Node: {\n  tag: \"inner\"\n  next?: { kind: tag, child: #Node }\n}",
      cfg,
      def_name="#Node",
    ) {
    Ok(j) =>
      fail(
        "expected InvalidArg for shadowed struct field in deferred AST, got \{j}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["#Node", "next"])
    }
  }
  // Unshadowed top-level package field reference still succeeds cleanly
  match
    @codec.export_json_schema_with_config(
      "tag: \"outer\"\n#Node: {\n  val: int\n  next?: { kind: tag, child: #Node }\n}",
      cfg,
      def_name="#Node",
    ) {
    Ok(json) => assert_true(json.contains("\"kind\":{\"const\":\"outer\"}"))
    Err(errs) =>
      fail("unexpected error on unshadowed top-level ref: \{format_errs(errs)}")
  }

  // 14. Package-root `Bottom` MUST NOT mask `-d #S` as `false` or hide `-d #Missing` `UndefinedRef`
  let bad_root_src = "bad: 1 & 2\n#S: int\n"
  match
    @codec.export_json_schema_with_config(bad_root_src, cfg, def_name="#S") {
    Ok(j) =>
      fail("expected Err (not `false`) for bad root with -d #S, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, ValueConflict)
      assert_eq(errs[0].path, ["bad"])
    }
  }
  match
    @codec.export_json_schema_with_config(
      bad_root_src,
      cfg,
      def_name="#Missing",
    ) {
    Ok(j) =>
      fail("expected UndefinedRef for bad root with -d #Missing, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, UndefinedRef)
  }

  // 15. Iterative budgeted AST `#Def` alias-chain traversal rejects under low `max_depth`
  let chain_sb = StringBuilder()
  chain_sb.write_string("#D30: { x: int, ... }\n")
  let mut idx = 29
  while idx >= 1 {
    chain_sb.write_string("#D\{idx}: #D\{idx + 1}\n")
    idx -= 1
  }
  chain_sb.write_string("#D0: #D1 & { y: string }\n")
  let low_depth_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_depth: 10,
  })
  match
    @codec.export_json_schema_with_config(
      chain_sb.to_string(),
      low_depth_cfg,
      def_name="#D0",
    ) {
    Ok(j) => fail("expected ResourceLimit on long #Def alias chain, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  // Direct pure alias chain `#A0: #A1 -> ... -> #A30: { x: int }` also fails cleanly under low `max_depth`
  let pure_chain_sb = StringBuilder()
  pure_chain_sb.write_string("#A30: { x: int }\n")
  let mut aidx = 29
  while aidx >= 0 {
    pure_chain_sb.write_string("#A\{aidx}: #A\{aidx + 1}\n")
    aidx -= 1
  }
  match
    @codec.export_json_schema_with_config(
      pure_chain_sb.to_string(),
      low_depth_cfg,
      def_name="#A0",
    ) {
    Ok(j) => fail("expected ResourceLimit on pure #Def alias chain, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }

  // 16. Early lower-bound output byte tracking rejects wide struct under tiny `max_output_bytes`
  let wide_sb = StringBuilder()
  wide_sb.write_string("#Wide: {\n")
  for i in 0..<200 {
    wide_sb.write_string("  f\{i}: int\n")
  }
  wide_sb.write_string("}\n")
  let tiny_out_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 64,
  })
  match
    @codec.export_json_schema_with_config(
      wide_sb.to_string(),
      tiny_out_cfg,
      def_name="#Wide",
    ) {
    Ok(j) =>
      fail("expected ResourceLimit on wide struct under 64B limit, got \{j}")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
}

///|
test "Codex Round 2B import fixes (findings 1-5)" {
  // 1. patternProperties preserves raw key separately from rewritten RE2 regex
  let pat_collide_1 =
    #|{
    #|  "type": "object",
    #|  "patternProperties": {
    #|    ".": { "$defs": { "x": true } },
    #|    "[^\\n\\r\\u2028\\u2029]": { "$defs": { "x": 42 } }
    #|  }
    #|}
  match @codec.import_json_schema(pat_collide_1) {
    Ok(c) =>
      fail(
        "expected InvalidArg when patternProperties has both `.` and `[^\\n\\r\\u2028\\u2029]` with invalid $defs, got:\n\{c}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, [
        "patternProperties", "[^\\n\\r\\u2028\\u2029]", "$defs", "x",
      ])
    }
  }
  let pat_collide_2 =
    #|{
    #|  "type": "object",
    #|  "patternProperties": {
    #|    ".": { "$defs": { "x": 42 } },
    #|    "[^\\n\\r\\u2028\\u2029]": { "$defs": { "x": true } }
    #|  }
    #|}
  match @codec.import_json_schema(pat_collide_2) {
    Ok(c) =>
      fail(
        "expected InvalidArg for `.` invalid $defs in patternProperties, got:\n\{c}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["patternProperties", ".", "$defs", "x"])
    }
  }
  match
    @codec.import_json_schema(
      "{\"patternProperties\":{\".\":{\"type\":\"bogus\"}}}",
    ) {
    Ok(c) => fail("expected InvalidArg for invalid type under `.`, got:\n\{c}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["patternProperties", ".", "type"])
    }
  }

  // 2. Draft-07 `$ref` recursively scans sibling subtrees for nested `definitions`/`$defs`
  let d7_sibling_bad =
    #|{"$schema":"http://json-schema.org/draft-07/schema#","$ref":"#/definitions/ok","definitions":{"ok":true},"allOf":[{"definitions":{"bad":42}}]}
  match @codec.import_json_schema(d7_sibling_bad) {
    Ok(c) =>
      fail(
        "expected InvalidArg for nested definitions.bad inside Draft-07 $ref allOf sibling, got:\n\{c}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["allOf", "0", "definitions", "bad"])
    }
  }
  for
    pair in [
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"properties\":{\"p\":{\"$defs\":{\"bad\":42}}}}",
        ["properties", "p", "$defs", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"not\":{\"definitions\":{\"bad\":42}}}",
        ["not", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"items\":[{\"definitions\":{\"bad\":42}}]}",
        ["items", "0", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"additionalItems\":{\"definitions\":{\"bad\":42}}}",
        ["additionalItems", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"patternProperties\":{\".\":{\"definitions\":{\"bad\":42}}}}",
        ["patternProperties", ".", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"anyOf\":[{\"oneOf\":[{\"additionalProperties\":{\"definitions\":{\"bad\":42}}}]}]}",
        [
          "anyOf", "0", "oneOf", "0", "additionalProperties", "definitions", "bad",
        ],
      ),
    ] {
    let (schema, exp_path) = pair
    match @codec.import_json_schema(schema) {
      Ok(c) =>
        fail(
          "expected InvalidArg for Draft-07 sibling defs \{schema}, got:\n\{c}",
        )
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, exp_path)
      }
    }
  }
  // Valid nested sibling definitions succeed while sibling validation constraints remain ignored
  let d7_sibling_ok =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$ref": "#/definitions/ok",
    #|  "definitions": { "ok": { "type": "string" } },
    #|  "allOf": [
    #|    {
    #|      "type": "integer",
    #|      "definitions": { "nested_ok": { "type": "boolean" } }
    #|    }
    #|  ]
    #|}
  match @codec.import_json_schema(d7_sibling_ok) {
    Ok(cue) => {
      assert_false(cue.contains("nested_ok"))
      assert_imported_accepts(d7_sibling_ok, "\"hello\"")
      assert_imported_rejects(d7_sibling_ok, "123")
    }
    Err(errs) =>
      fail(
        "unexpected error for valid Draft-07 $ref with valid nested sibling defs: \{format_errs(errs)}",
      )
  }

  // 3. Excluded type branches validate in `validate_only = true` mode (no pre-refund ResourceLimit)
  let s128 = String::make(128, 'a')
  let tiny_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 64,
  }
  let excl_arr_schema = "{\"type\":\"null\",\"items\":{\"const\":\"\{s128}\"}}"
  match @codec.import_json_schema(excl_arr_schema, limits=tiny_limits) {
    Ok(cue) => assert_true(cue.contains("#Schema: null"))
    Err(errs) =>
      fail(
        "expected excluded array branch with 128B const to succeed under 64B limit, got: \{format_errs(errs)}",
      )
  }
  let excl_obj_schema = "{\"type\":\"null\",\"properties\":{\"x\":{\"const\":\"\{s128}\"}},\"patternProperties\":{\".\":{\"const\":\"\{s128}\"}},\"additionalProperties\":{\"const\":\"\{s128}\"}}"
  match @codec.import_json_schema(excl_obj_schema, limits=tiny_limits) {
    Ok(cue) => assert_true(cue.contains("#Schema: null"))
    Err(errs) =>
      fail(
        "expected excluded object branch with 128B consts to succeed under 64B limit, got: \{format_errs(errs)}",
      )
  }
  // Excluded branch must NOT pollute imports or emitted `$defs`
  let excl_ref_schema = "{\"$defs\":{\"Big\":{\"const\":\"\{s128}\"}},\"type\":\"null\",\"items\":{\"$ref\":\"#/$defs/Big\"}}"
  match @codec.import_json_schema(excl_ref_schema, limits=tiny_limits) {
    Ok(cue) => {
      assert_true(cue.contains("#Schema: null"))
      assert_false(cue.contains("#Big"))
    }
    Err(errs) =>
      fail(
        "expected excluded $ref branch not to charge/emit #Big under 64B limit, got: \{format_errs(errs)}",
      )
  }
  let excl_import_schema = "{\"type\":\"null\",\"items\":{\"type\":\"string\",\"minLength\":2}}"
  match @codec.import_json_schema(excl_import_schema, limits=tiny_limits) {
    Ok(cue) => {
      assert_true(cue.contains("#Schema: null"))
      assert_false(cue.contains("import"))
    }
    Err(errs) =>
      fail(
        "unexpected error on excluded string import branch: \{format_errs(errs)}",
      )
  }
  // Excluded branch STILL catches invalid subschemas
  match
    @codec.import_json_schema(
      "{\"type\":\"null\",\"items\":{\"type\":\"bogus\"}}",
      limits=tiny_limits,
    ) {
    Ok(c) =>
      fail("expected InvalidArg for invalid excluded items schema, got:\n\{c}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["items", "type"])
    }
  }

  // 4. O(1) amortized def-name suffix allocation & no name allocation in `validate_only`
  let ref_coll_sb = StringBuilder()
  ref_coll_sb.write_string("{\"type\":\"object\",\"properties\":{")
  for i in 0..<120 {
    if i > 0 {
      ref_coll_sb.write_char(',')
    }
    ref_coll_sb.write_string(
      "\"p\{i}\":{\"$defs\":{\"common\":{\"const\":\{i}}},\"$ref\":\"#/properties/p\{i}/$defs/common\"}",
    )
  }
  ref_coll_sb.write_string("}}")
  match @codec.import_json_schema(ref_coll_sb.to_string()) {
    Ok(cue) => {
      assert_true(cue.contains("#common:"))
      assert_true(cue.contains("#common_120:"))
      assert_true(@syntax.parse_file(cue) is Ok(_))
    }
    Err(errs) =>
      fail(
        "unexpected error on 120 colliding referenced $defs.common: \{format_errs(errs)}",
      )
  }
  // Unreferenced colliding $defs.common validated by canonical pointer only
  let unref_coll_sb = StringBuilder()
  unref_coll_sb.write_string("{\"type\":\"object\",\"properties\":{")
  for i in 0..<120 {
    if i > 0 {
      unref_coll_sb.write_char(',')
    }
    unref_coll_sb.write_string(
      "\"p\{i}\":{\"$defs\":{\"common\":{\"const\":\{i}}},\"type\":\"integer\"}",
    )
  }
  unref_coll_sb.write_string("}}")
  match @codec.import_json_schema(unref_coll_sb.to_string()) {
    Ok(cue) => assert_false(cue.contains("#common"))
    Err(errs) =>
      fail(
        "unexpected error on 120 colliding unreferenced $defs.common: \{format_errs(errs)}",
      )
  }

  // 5. JSON string scanner charges steps proportional to actual consumed source chars
  let plain_1200 = String::make(1200, 'a')
  let esc_buf = StringBuilder()
  for _ in 0..<100 {
    esc_buf.write_string("\\uD83D\\uDE00")
  }
  let esc_1200 = esc_buf.to_string() // 1200 source chars (100 surrogate pairs)
  let plain_schema = "{\"const\":\"\{plain_1200}\"}"
  let esc_schema = "{\"const\":\"\{esc_1200}\"}"
  let low_step_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 15,
  }
  match @codec.import_json_schema(plain_schema, limits=low_step_limits) {
    Ok(_) =>
      fail("expected ResourceLimit on 1200-char plain string with 15 steps")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  match @codec.import_json_schema(esc_schema, limits=low_step_limits) {
    Ok(_) =>
      fail(
        "expected ResourceLimit on 1200-char \\uD83D\\uDE00 escape string with 15 steps",
      )
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  let ok_step_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 200,
  }
  assert_true(
    @codec.import_json_schema(plain_schema, limits=ok_step_limits) is Ok(_),
  )
  assert_true(
    @codec.import_json_schema(esc_schema, limits=ok_step_limits) is Ok(_),
  )
}

///|
test "Codex Round 2C export fixes (findings 6-10)" {
  let cfg = js_test_eval_config()

  // 6. Package-root conflict kind-disambiguation for `-d '#S'`
  let same_name_conflict = "\"#S\": 1 & 2\n#S: int\n"
  match
    @codec.export_json_schema_with_config(
      same_name_conflict,
      cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected Err (NOT `false`) when regular field \"#S\": 1 & 2 conflicts alongside #S: int, got \{j}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, ValueConflict)
      assert_eq(errs[0].path, ["#S"])
    }
  }
  let dyn_same_name = "let k = \"#S\"\n(k): 1 & 2\n#S: int\n"
  match
    @codec.export_json_schema_with_config(dyn_same_name, cfg, def_name="#S") {
    Ok(j) =>
      fail(
        "expected Err (NOT `false`) when dynamic field (k): 1 & 2 conflicts alongside #S: int, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
  }
  // Genuine unsatisfiable `#S: 1 & 2` alone still exports `false`
  assert_eq(
    @codec.export_json_schema_with_config("#S: 1 & 2\n", cfg, def_name="#S"),
    Ok("false"),
  )

  // 7. Shadowed `close` in deferred recursive AST fails closed (NEVER unwrapped as predeclared `close`)
  // Direct shadowed `close` calls fail closed (eval `InvalidOp` or exporter `InvalidArg`)
  for
    src in [
      "#Node: {\n  let close = 0\n  next?: close(#Node)\n}", "close: #Node\n#Node: {\n  next?: close(#Node)\n}",
    ] {
    match @codec.export_json_schema_with_config(src, cfg, def_name="#Node") {
      Ok(j) => fail("expected Err for shadowed close in \{src}, got \{j}")
      Err(errs) => {
        assert_true(errs[0].kind == InvalidArg || errs[0].kind == InvalidOp)
        assert_eq(errs[0].path, ["#Node", "next"])
      }
    }
  }
  // Deferred recursive AST expressions with shadowed `close` in ALL 5 lexical
  // scopes MUST fail closed with `InvalidArg` at exact field path:
  for
    src in [
      "#Node: {\n  let close = #Node\n  next?: close(#Node)\n}", "let close = #Node\n#Node: {\n  next?: close(#Node)\n}",
      "#Node: {\n  let close = 0\n  next?: #Node | close(#Node)\n}", "#Node: {\n  close?: int\n  next?: #Node | close(#Node)\n}",
      "let close = 0\n#Node: {\n  next?: #Node | close(#Node)\n}", "import close \"strings\"\n#Node: {\n  next?: #Node | close(#Node)\n}",
      "close: 0\n#Node: {\n  next?: #Node | close(#Node)\n}",
    ] {
    match @codec.export_json_schema_with_config(src, cfg, def_name="#Node") {
      Ok(j) =>
        fail("expected InvalidArg for shadowed close in \{src}, got \{j}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, ["#Node", "next"])
      }
    }
  }
  // Unshadowed predeclared `close(#Node)` still succeeds
  match
    @codec.export_json_schema_with_config(
      "#Node: {\n  val: int\n  next?: close(#Node)\n}",
      cfg,
      def_name="#Node",
    ) {
    Ok(json) => assert_true(json.contains("\"$ref\":\"#/$defs/Node\""))
    Err(errs) =>
      fail("unexpected error on unshadowed close(#Node): \{format_errs(errs)}")
  }

  // 8. Per-file lexical scope tracking for multi-file export
  let fa1 = @syntax.parse_file("#Node: {\n  val: string\n  next?: #Node\n}\n").unwrap()
  let fb1 = @syntax.parse_file("let string = 1\n#UseString: string\n").unwrap()
  match
    @codec.export_json_schema_files_with_config(
      [fa1, fb1],
      cfg,
      def_name="#Node",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"val\":{\"type\":\"string\"}"))
      assert_true(json.contains("\"next\":{\"$ref\":\"#/$defs/Node\"}"))
    }
    Err(errs) =>
      fail(
        "expected multi-file #Node to ignore File B's private `let string = 1`, got: \{format_errs(errs)}",
      )
  }
  // Deferred AST body in File A referencing predeclared `string` succeeds despite File B's `let string = 1`
  let fa2 = @syntax.parse_file(
    "#Node: {\n  val: string\n  next?: { label: string, child: #Node }\n}\n",
  ).unwrap()
  let fb2 = @syntax.parse_file(
    "let string = 1\nlet close = 0\n#UseBindings: { s: string, c: close }\n",
  ).unwrap()
  match
    @codec.export_json_schema_files_with_config(
      [fa2, fb2],
      cfg,
      def_name="#Node",
    ) {
    Ok(json) => {
      assert_true(json.contains("\"label\":{\"type\":\"string\"}"))
      assert_true(json.contains("\"child\":{\"$ref\":\"#/$defs/Node\"}"))
    }
    Err(errs) =>
      fail(
        "expected File A deferred AST body not to see File B's private lets, got: \{format_errs(errs)}",
      )
  }
  // File A `close(#Node)` succeeds despite File B's `let close = 0` / `import close "strings"`
  let fa3 = @syntax.parse_file(
    "#Node: {\n  val: int\n  next?: close(#Node)\n}\n",
  ).unwrap()
  let fb3 = @syntax.parse_file("import close \"strings\"\n").unwrap()
  match
    @codec.export_json_schema_files_with_config(
      [fa3, fb3],
      cfg,
      def_name="#Node",
    ) {
    Ok(json) =>
      assert_true(json.contains("\"next\":{\"$ref\":\"#/$defs/Node\"}"))
    Err(errs) =>
      fail(
        "expected File A close(#Node) not to be shadowed by File B's import alias, got: \{format_errs(errs)}",
      )
  }
  // Negative control: File A ITSELF having `let string = 1` still fails closed
  let fa_bad = @syntax.parse_file(
    "let string = 1\n#Node: {\n  val: int\n  next?: { label: string, child: #Node }\n}\n",
  ).unwrap()
  match
    @codec.export_json_schema_files_with_config([fa_bad], cfg, def_name="#Node") {
    Ok(j) =>
      fail(
        "expected InvalidArg when File A itself shadows `string` in deferred AST, got \{j}",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["#Node", "next"])
    }
  }

  // 9. Explicit-stack cumulative depth tracking on deferred disjunction flattening
  let low_depth_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_depth: 10,
  })
  let flat_or_sb = StringBuilder()
  flat_or_sb.write_string("#S: { next?: #S | (null")
  for _ in 0..<25 {
    flat_or_sb.write_string(" | null")
  }
  flat_or_sb.write_string(") }\n")
  match
    @codec.export_json_schema_with_config(
      flat_or_sb.to_string(),
      low_depth_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected ResourceLimit (MaxDepthExceeded) on deep deferred disjunction, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  let nested_or_sb = StringBuilder()
  nested_or_sb.write_string("#S: { next?: #S | ")
  for _ in 0..<15 {
    nested_or_sb.write_string("(null | ")
  }
  nested_or_sb.write_string("null")
  for _ in 0..<15 {
    nested_or_sb.write_char(')')
  }
  nested_or_sb.write_string(" }\n")
  match
    @codec.export_json_schema_with_config(
      nested_or_sb.to_string(),
      low_depth_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected ResourceLimit (MaxDepthExceeded) on nested-paren deferred disjunction, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  // Small deferred disjunction still succeeds under low max_depth and preserves BOTH branches
  match
    @codec.export_json_schema_with_config(
      "#S: { next?: #S | null }\n",
      low_depth_cfg,
      def_name="#S",
    ) {
    Ok(json) =>
      assert_true(
        json.contains(
          "\"next\":{\"anyOf\":[{\"$ref\":\"#/$defs/S\"},{\"type\":\"null\"}]}",
        ),
      )
    Err(errs) =>
      fail(
        "unexpected error on small deferred disjunction: \{format_errs(errs)}",
      )
  }

  // 10. Incremental lower-bound output tracking during default value construction
  let tiny_out_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 64,
  })
  let big_list_def = StringBuilder()
  big_list_def.write_string("#S: *[")
  for i in 0..<200 {
    if i > 0 {
      big_list_def.write_string(", ")
    }
    big_list_def.write_string("0")
  }
  big_list_def.write_string("] | [...]\n")
  match
    @codec.export_json_schema_with_config(
      big_list_def.to_string(),
      tiny_out_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected ResourceLimit on huge list default under 64B limit, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  let big_struct_def = StringBuilder()
  big_struct_def.write_string("#S: *{ ")
  for i in 0..<100 {
    if i > 0 {
      big_struct_def.write_string(", ")
    }
    big_struct_def.write_string("f\{i}: \{i}")
  }
  big_struct_def.write_string(" } | {...}\n")
  match
    @codec.export_json_schema_with_config(
      big_struct_def.to_string(),
      tiny_out_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected ResourceLimit on huge struct default under 64B limit, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  // Small default and non-concrete default succeed under tight budgets
  let tight_ok_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 256,
  })
  match
    @codec.export_json_schema_with_config(
      "#S: string | *\"hi\"\n",
      tight_ok_cfg,
      def_name="#S",
    ) {
    Ok(json) => assert_true(json.contains("\"default\":\"hi\""))
    Err(errs) =>
      fail(
        "unexpected error on small default under 256B limit: \{format_errs(errs)}",
      )
  }
  match
    @codec.export_json_schema_with_config(
      "#S: *[1, 2, int] | string\n",
      tight_ok_cfg,
      def_name="#S",
    ) {
    Ok(json) => assert_false(json.contains("\"default\""))
    Err(errs) =>
      fail(
        "unexpected error on non-concrete default under 256B limit: \{format_errs(errs)}",
      )
  }
}

///|
test "Codex Round 3B import/export fixes (findings 1-4)" {
  let cfg = js_test_eval_config()

  // 1. Draft-07 `$ref` sibling subtree scanner covers ALL Draft-07 subschema positions
  for
    pair in [
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"if\":{\"definitions\":{\"bad\":42}}}",
        ["if", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"then\":{\"$defs\":{\"bad\":42}}}",
        ["then", "$defs", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"else\":{\"definitions\":{\"bad\":42}}}",
        ["else", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"contains\":{\"definitions\":{\"bad\":42}}}",
        ["contains", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"propertyNames\":{\"definitions\":{\"bad\":42}}}",
        ["propertyNames", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"items\":{\"definitions\":{\"bad\":42}}}",
        ["items", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"dependencies\":{\"dep_obj\":{\"definitions\":{\"bad\":42}}}}",
        ["dependencies", "dep_obj", "definitions", "bad"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$ref\":\"#/definitions/ok\",\"definitions\":{\"ok\":true},\"if\":{\"then\":{\"dependencies\":{\"k\":{\"contains\":{\"definitions\":{\"bad\":42}}}}}}}",
        ["if", "then", "dependencies", "k", "contains", "definitions", "bad"],
      ),
    ] {
    let (schema, exp_path) = pair
    match @codec.import_json_schema(schema) {
      Ok(c) =>
        fail(
          "expected InvalidArg for Draft-07 sibling defs in \{schema}, got:\n\{c}",
        )
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, exp_path)
      }
    }
  }
  // Valid Draft-07 `$ref` with string-array & schema-valued `dependencies`, plus
  // `if`/`then`/`else`/`contains`/`propertyNames` with valid definitions succeeds
  // while keeping sibling validation keywords ignored in emitted CUE.
  let d7_all_siblings_ok =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$ref": "#/definitions/ok",
    #|  "definitions": { "ok": { "type": "string" } },
    #|  "if": { "type": "integer", "definitions": { "ok_if": { "type": "boolean" } } },
    #|  "then": { "type": "number", "definitions": { "ok_then": { "type": "null" } } },
    #|  "else": { "type": "object", "definitions": { "ok_else": { "type": "string" } } },
    #|  "contains": { "type": "boolean", "definitions": { "ok_contains": { "type": "integer" } } },
    #|  "propertyNames": { "pattern": "^[a-z]+$", "definitions": { "ok_pn": { "type": "string" } } },
    #|  "dependencies": {
    #|    "prop_dep": ["a", "b"],
    #|    "bool_dep": true,
    #|    "schema_dep": {
    #|      "type": "integer",
    #|      "definitions": { "ok_dep": { "type": "boolean" } }
    #|    }
    #|  }
    #|}
  match @codec.import_json_schema(d7_all_siblings_ok) {
    Ok(cue) => {
      assert_false(cue.contains("ok_if"))
      assert_false(cue.contains("ok_dep"))
      assert_imported_accepts(d7_all_siblings_ok, "\"hello\"")
      assert_imported_rejects(d7_all_siblings_ok, "123")
    }
    Err(errs) =>
      fail(
        "unexpected error for valid Draft-07 $ref with sibling keywords and string-array dependencies: \{format_errs(errs)}",
      )
  }

  // 2. Struct AST hint lexical binding check (shadowed local `#Def` must never resolve to top-level `#Def`)
  let shadowed_part_src = "#Part: { next?: #S | \"wrong\" }\n#S: {\n  #Part: { next?: #S | 1 }\n  part: #Part\n}\n"
  match
    @codec.export_json_schema_with_config(shadowed_part_src, cfg, def_name="#S") {
    Ok(json) => {
      assert_false(json.contains("\"wrong\""))
      assert_true(
        json.contains(
          "\"next\":{\"anyOf\":[{\"$ref\":\"#/$defs/S\"},{\"const\":1}]}",
        ),
      )
    }
    Err(errs) =>
      fail(
        "unexpected error on lexically shadowed local #Part: \{format_errs(errs)}",
      )
  }
  // Enclosing struct lexical shadowing propagates into nested child structs
  let nested_shadowed_src = "#Part: { next?: #S | \"wrong\" }\n#S: {\n  #Part: { next?: #S | 1 }\n  wrapper: {\n    part: #Part\n  }\n}\n"
  match
    @codec.export_json_schema_with_config(
      nested_shadowed_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_false(json.contains("\"wrong\""))
      assert_true(
        json.contains(
          "\"next\":{\"anyOf\":[{\"$ref\":\"#/$defs/S\"},{\"const\":1}]}",
        ),
      )
    }
    Err(errs) =>
      fail(
        "unexpected error on enclosing local #Part inside wrapper: \{format_errs(errs)}",
      )
  }
  // Inner struct re-shadowing overrides outer local `#Part`
  let re_shadowed_src = "#Part: { next?: #S | \"wrong\" }\n#S: {\n  #Part: { next?: #S | 1 }\n  wrapper: {\n    #Part: { next?: #S | 2 }\n    part: #Part\n  }\n}\n"
  match
    @codec.export_json_schema_with_config(re_shadowed_src, cfg, def_name="#S") {
    Ok(json) => {
      assert_false(json.contains("\"wrong\""))
      assert_false(json.contains("\"const\":1"))
      assert_true(
        json.contains(
          "\"next\":{\"anyOf\":[{\"$ref\":\"#/$defs/S\"},{\"const\":2}]}",
        ),
      )
    }
    Err(errs) =>
      fail("unexpected error on re-shadowed local #Part: \{format_errs(errs)}")
  }
  // Shadowing via embedded mixin cannot resolve locally -> fails closed rather than emitting `"wrong"`
  let embed_shadowed_rec_src = "#Part: { next?: #S | \"wrong\" }\n#Mixin: { #Part: { next?: #S } }\n#S: {\n  self?: #S\n  #Mixin\n  part: #Part\n}\n"
  match
    @codec.export_json_schema_with_config(
      embed_shadowed_rec_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_false(json.contains("\"wrong\""))
      fail(
        "expected fail-closed InvalidArg for embed-shadowed local #Part, got \{json}",
      )
    }
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
  // Shadowing via embedded mixin with disjunction also never falls back to top-level `#Part` (`"wrong"`)
  let embed_shadowed_disj_src = "#Part: { next?: #S | \"wrong\" }\n#Mixin: { #Part: { next?: #S | 1 } }\n#S: {\n  #Mixin\n  part: #Part\n}\n"
  match
    @codec.export_json_schema_with_config(
      embed_shadowed_disj_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => assert_false(json.contains("\"wrong\""))
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
  // Caller local `#A` MUST NOT leak into root `#Wrap` expanded via `&` conjunction
  let root_wrap_no_leak_src = "#A: { next?: #S | \"real\" }\n#Wrap: {\n  part: #A\n  tag?: int\n}\n#S: {\n  #A: { next?: #S | \"wrong_local\" }\n  w: #Wrap & { tag: 1 }\n}\n"
  match
    @codec.export_json_schema_with_config(
      root_wrap_no_leak_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_false(json.contains("\"wrong_local\""))
      assert_true(json.contains("\"const\":\"real\""))
      assert_true(json.contains("\"$ref\":\"#/$defs/S\""))
    }
    Err(errs) =>
      fail(
        "unexpected error on root #Wrap & { tag: 1 } with caller local #A: \{format_errs(errs)}",
      )
  }
  // Root `#Wrap` with its own local `#A` alongside `#S`'s differently-defined local `#A`
  let root_wrap_own_local_src = "#A: { next?: #S | \"top\" }\n#Wrap: {\n  #A: { next?: #S | \"wrap_local\" }\n  part: #A\n  tag?: int\n}\n#S: {\n  #A: { next?: #S | \"s_local\" }\n  w: #Wrap & { tag: 1 }\n}\n"
  match
    @codec.export_json_schema_with_config(
      root_wrap_own_local_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_false(json.contains("\"top\""))
      assert_false(json.contains("\"s_local\""))
      assert_true(
        json.contains(
          "\"next\":{\"anyOf\":[{\"$ref\":\"#/$defs/S\"},{\"const\":\"wrap_local\"}]}",
        ),
      )
    }
    Err(errs) =>
      fail(
        "unexpected error on root #Wrap with its own local #A: \{format_errs(errs)}",
      )
  }
  // Outer local `#Wrap` inside `#S` referencing top-level `#A` must not be captured by nested `sub`'s local `#A`
  let outer_local_wrap_src = "#A: { next?: #S | \"real\" }\n#S: {\n  #Wrap: {\n    part: #A\n    tag?: int\n  }\n  sub: {\n    #A: { next?: #S | \"sub_local_wrong\" }\n    w: #Wrap & { tag: 1 }\n  }\n}\n"
  match
    @codec.export_json_schema_with_config(
      outer_local_wrap_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_false(json.contains("\"sub_local_wrong\""))
      assert_true(json.contains("\"const\":\"real\""))
      assert_true(json.contains("\"$ref\":\"#/$defs/S\""))
    }
    Err(errs) =>
      fail(
        "unexpected error on outer local #Wrap referencing top-level #A: \{format_errs(errs)}",
      )
  }
  // Caller `let close = 0` must not leak into root `#Wrap` calling predeclared `close(#S)`
  let root_wrap_close_src = "#Wrap: {\n  next?: #S | close(#S)\n  tag?: int\n}\n#S: {\n  self?: #S\n  let close = 0\n  #UseClose: close\n  w: #Wrap & { tag: 1 }\n}\n"
  match
    @codec.export_json_schema_with_config(
      root_wrap_close_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => assert_true(json.contains("\"$ref\":\"#/$defs/S\""))
    Err(errs) =>
      fail(
        "unexpected error when caller `let close = 0` should not shadow root #Wrap's `close(#S)`: \{format_errs(errs)}",
      )
  }
  // Multi-block `&` declaring the same local `#A` in both blocks fails closed rather than picking one block or top-level `#A`
  let split_and_local_src = "#A: { next?: #S | \"top\" }\n#S: {\n  #A: { a?: int }\n} & {\n  #A: { next?: #S }\n  part: #A\n}\n"
  match
    @codec.export_json_schema_with_config(
      split_and_local_src,
      cfg,
      def_name="#S",
    ) {
    Ok(json) => {
      assert_false(json.contains("\"top\""))
      fail(
        "expected fail-closed InvalidArg on split `&` local #A declarations, got \{json}",
      )
    }
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }

  // 3. Cumulative depth propagation across disjunction leaf branches and open list tail traversal
  let low_depth_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_depth: 14,
  })
  // Baseline controls: disjunction-only and open-list-only each stay under `max_depth = 14`
  // (and resulting JSON object depth is <= 11, so failure below proves cumulative AST depth enforcement).
  match
    @codec.export_json_schema_with_config(
      "#S: { next?: #S | (null | null | null | null | null | null | null | null | null | null) }\n",
      low_depth_cfg,
      def_name="#S",
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail(
        "expected disjunction-only baseline under max_depth=14 to succeed, got: \{format_errs(errs)}",
      )
  }
  match
    @codec.export_json_schema_with_config(
      "#S: { next?: #S | [...[...[...[...int]]]] }\n",
      low_depth_cfg,
      def_name="#S",
    ) {
    Ok(json) =>
      assert_true(
        json.contains(
          "\"items\":{\"items\":{\"items\":{\"items\":{\"type\":\"integer\"},\"type\":\"array\"}",
        ),
      )
    Err(errs) =>
      fail(
        "expected open-list-only baseline under max_depth=14 to succeed, got: \{format_errs(errs)}",
      )
  }
  // Mixed nesting: disjunction depth + open-list depth individually < 14, combined > 14 -> ResourceLimit (MaxDepthExceeded)
  for
    mixed_src in [
      "#S: { next?: #S | ([...[...[...[...int]]]] | null | null | null | null | null | null | null | null | null) }\n",
      "#S: { next?: #S | ([...[...[...[...]]]] | null | null | null | null | null | null | null | null | null) }\n",
      "#S: { next?: #S | (null | (null | (null | (null | (null | [...[...[...[...int]]]]))))) }\n",
      "#S: { next?: #S | ((((((((([...[...[...[...int]]]]))))))))) }\n",
    ] {
    match
      @codec.export_json_schema_with_config(
        mixed_src,
        low_depth_cfg,
        def_name="#S",
      ) {
      Ok(j) =>
        fail(
          "expected ResourceLimit (MaxDepthExceeded) on mixed disjunction/list depth in \{mixed_src}, got \{j}",
        )
      Err(errs) => {
        assert_eq(errs[0].kind, ResourceLimit)
        assert_true(errs[0].message.contains("depth"))
      }
    }
  }

  // 4. Pre-check concreteness before charging output bytes on default values
  let big_s500 = String::make(500, 'a')
  let non_concrete_ref_list_src = "#Big: [\"\{big_s500}\", _]\n#Holder: { x: *#Big | [...] }\n#S: { a: #Big, b: #Holder }\n"
  let mid_out_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1000,
  })
  match
    @codec.export_json_schema_with_config(
      non_concrete_ref_list_src,
      mid_out_cfg,
      def_name="#S",
    ) {
    Ok(json) => assert_false(json.contains("\"default\""))
    Err(errs) =>
      fail(
        "expected non-concrete list default with large string + _ to succeed under 1000B limit, got: \{format_errs(errs)}",
      )
  }
  let non_concrete_ref_struct_src = "#BigObj: { s: \"\{big_s500}\", rest: _ }\n#HolderObj: { x: *#BigObj | {...} }\n#S: { a: #BigObj, b: #HolderObj }\n"
  let mid_obj_out_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1100,
  })
  match
    @codec.export_json_schema_with_config(
      non_concrete_ref_struct_src,
      mid_obj_out_cfg,
      def_name="#S",
    ) {
    Ok(json) => assert_false(json.contains("\"default\""))
    Err(errs) =>
      fail(
        "expected non-concrete struct default with large string + _ to succeed under 1100B limit, got: \{format_errs(errs)}",
      )
  }
  // Direct field with large-string + `_` list default succeeds under tight budget (omitting `"default"`)
  let direct_non_concrete_src = "#S: { x: *[\"\{String::make(160, 'a')}\", _] | [...] }\n"
  let tight_direct_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 512,
  })
  match
    @codec.export_json_schema_with_config(
      direct_non_concrete_src,
      tight_direct_cfg,
      def_name="#S",
    ) {
    Ok(json) => assert_false(json.contains("\"default\""))
    Err(errs) =>
      fail(
        "expected direct non-concrete list default to succeed under 512B limit, got: \{format_errs(errs)}",
      )
  }
  // Control: genuinely concrete large list default STILL hits ResourceLimit under 1000B
  let concrete_ref_list_src = "#Big: [\"\{big_s500}\", \"ok\"]\n#Holder: { x: *#Big | [...] }\n#S: { a: #Big, b: #Holder }\n"
  match
    @codec.export_json_schema_with_config(
      concrete_ref_list_src,
      mid_out_cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected ResourceLimit when concrete large default pushes output over 1000B, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
}

///|
test "round4 regression: unresolvable conjunction branch invalidates field hints and local def scope has no RC cycle" {
  let cfg = js_test_eval_config()

  // 1a. Exact Codex Round 4 case: Embed causes `#F` to be Shadowed in `#S`, so
  //     `child: #F & {item?: #S | string, ...}` MUST NOT drop `#F`'s `int` constraint
  //     and emit `anyOf: [$ref S, string]`. Must fail closed (`InvalidArg`).
  let embed_shadowed_and_src =
    #|#S: {
    #|  {}
    #|  #F: {item?: int, ...}
    #|  child: #F & {item?: #S | string, ...}
    #|}
  match
    @codec.export_json_schema_with_config(
      embed_shadowed_and_src,
      cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected fail-closed InvalidArg when Shadowed #F is conjoined with recursive optional field, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }

  // 1a-ii. Same pattern where `#F` allows structs (`{...}`) or `_`: MUST also fail closed
  //        rather than dropping `#S` and emitting `false` or `{"type":"string"}`.
  for
    alt_src in [
      "#S: {\n  {}\n  #F: {item?: {...}, ...}\n  child: #F & {item?: #S | string, ...}\n}\n",
      "#S: {\n  {}\n  #F: {item?: _, ...}\n  child: #F & {item?: #S | string, ...}\n}\n",
    ] {
    match @codec.export_json_schema_with_config(alt_src, cfg, def_name="#S") {
      Ok(j) =>
        fail(
          "expected fail-closed InvalidArg on shadowed #F with {...}/_ & recursive disjunction, got \{j}",
        )
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    }
  }

  // 1b. Split-`&` shadowed `#F` without any Embed in `#S`
  let split_shadowed_and_src =
    #|#S: {
    #|  #F: {item?: int, ...}
    #|} & {
    #|  #F: {extra?: bool, ...}
    #|  child: #F & {item?: #S | string, ...}
    #|}
  match
    @codec.export_json_schema_with_config(
      split_shadowed_and_src,
      cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected fail-closed InvalidArg on split-shadowed #F & recursive optional field, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }

  // 1c. `let` binding conjoined with recursive optional field (non-def branch)
  let let_and_rec_src =
    #|#S: {
    #|  let base = {item?: int, ...}
    #|  child: base & {item?: #S | string, ...}
    #|}
  match
    @codec.export_json_schema_with_config(let_and_rec_src, cfg, def_name="#S") {
    Ok(j) =>
      fail(
        "expected fail-closed InvalidArg when let-bound struct is conjoined with recursive optional field, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }

  // 1d. Direct two-branch conjunction unifying `item?: int` with deferred `item?: #S | string`
  let direct_and_rec_src =
    #|#S: {
    #|  child: {item?: int, ...} & {item?: #S | string, ...}
    #|}
  match
    @codec.export_json_schema_with_config(
      direct_and_rec_src,
      cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected fail-closed InvalidArg when item?: int is conjoined with deferred item?: #S | string, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }

  // 1e. Multi-label optional field `item?: a: int` alongside recursive `item?: #S | string`
  let multi_label_rec_src =
    #|#S: {
    #|  item?: a: int
    #|  item?: #S | string
    #|}
  match
    @codec.export_json_schema_with_config(
      multi_label_rec_src,
      cfg,
      def_name="#S",
    ) {
    Ok(j) =>
      fail(
        "expected fail-closed InvalidArg when multi-label item?: a: int collides with item?: #S | string, got \{j}",
      )
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }

  // 1f. Control: legitimate recursive struct with non-recursive multi-decl optional field
  let ok_multi_opt_rec_src =
    #|#S: {
    #|  a?: int
    #|  a?: >0
    #|  next?: #S
    #|}
  match
    @codec.export_json_schema_with_config(
      ok_multi_opt_rec_src,
      cfg,
      def_name="#S",
    ) {
    Ok(j) => {
      assert_true(j.contains("\"$ref\":\"#/$defs/S\""))
      assert_true(j.contains("\"type\":\"integer\""))
      assert_true(
        j.contains("\"minimum\":1") || j.contains("\"exclusiveMinimum\":0"),
      )
    }
    Err(errs) =>
      fail(
        "expected non-recursive multi-decl optional field alongside next?: #S to succeed, got \{format_errs(errs)}",
      )
  }

  // 2. Repeated export of local definitions (verifies scope arena has no native RC cycle)
  let local_def_src = "#R: { #N: int, #M: { #K: string, k: #K }, v: #N, m: #M }\n"
  for _ in 0..<200 {
    match
      @codec.export_json_schema_with_config(local_def_src, cfg, def_name="#R") {
      Ok(j) => {
        assert_true(j.contains("\"v\":{\"type\":\"integer\"}"))
        assert_true(j.contains("\"k\":{\"type\":\"string\"}"))
      }
      Err(errs) =>
        fail(
          "unexpected error in repeated local-def export: \{format_errs(errs)}",
        )
    }
  }

  // 3. Wide struct regression: N=500 empty child structs and N=300 local-def child structs
  //    must export in linear O(N) scope memory without quadratic parent-map cloning.
  let wide_empty_buf = StringBuilder()
  wide_empty_buf.write_string("#WideEmpty: {\n")
  for i in 0..<500 {
    wide_empty_buf.write_string("  f\{i}: {}\n")
  }
  wide_empty_buf.write_string("}\n")
  let wide_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 256 * 1024,
  })
  match
    @codec.export_json_schema_with_config(
      wide_empty_buf.to_string(),
      wide_cfg,
      def_name="#WideEmpty",
    ) {
    Ok(j) => {
      assert_true(j.contains("\"f0\":{\"additionalProperties\":false"))
      assert_true(j.contains("\"f499\":{\"additionalProperties\":false"))
    }
    Err(errs) =>
      fail(
        "unexpected error exporting 500-field wide struct: \{format_errs(errs)}",
      )
  }

  let wide_local_buf = StringBuilder()
  wide_local_buf.write_string("#WideLocal: {\n")
  for i in 0..<300 {
    wide_local_buf.write_string("  f\{i}: { #L: int, v: #L }\n")
  }
  wide_local_buf.write_string("}\n")
  match
    @codec.export_json_schema_with_config(
      wide_local_buf.to_string(),
      wide_cfg,
      def_name="#WideLocal",
    ) {
    Ok(j) => {
      assert_true(j.contains("\"f0\":"))
      assert_true(j.contains("\"f299\":"))
    }
    Err(errs) =>
      fail(
        "unexpected error exporting 300-field wide local-def struct: \{format_errs(errs)}",
      )
  }
}

///|
test "import_json_schema preserves lossless high-precision Decimal literals and multipleOf" {
  let const_schema =
    #|{"type": "object", "properties": {"rate": {"const": 1.00000000000000001}}, "required": ["rate"]}
  assert_imported_accepts(const_schema, "{\"rate\": 1.00000000000000001}")
  assert_imported_rejects(const_schema, "{\"rate\": 1.00000000000000002}")
  assert_imported_rejects(const_schema, "{\"rate\": 1.0}")

  let mult_schema =
    #|{"type": "number", "multipleOf": 0.01}
  assert_imported_accepts(mult_schema, "10000000000000000.01")
  assert_imported_rejects(mult_schema, "10000000000000000.005")
}

///|
test "import_json_schema dependentRequired, dependentSchemas, and Draft-07 dependencies" {
  // 1. Draft 2020-12 dependentRequired (object + untyped primitive pass + null trigger + additionalProperties: false)
  let dep_req =
    #|{
    #|  "properties": {
    #|    "credit_card": {"type": ["string", "null"]},
    #|    "billing_address": {"type": "string"},
    #|    "cvv": {"type": "string"}
    #|  },
    #|  "dependentRequired": {
    #|    "credit_card": ["billing_address", "cvv"]
    #|  },
    #|  "additionalProperties": false
    #|}
  assert_imported_accepts(dep_req, "{}")
  assert_imported_accepts(dep_req, "{\"billing_address\": \"1 Main St\"}")
  assert_imported_accepts(
    dep_req, "{\"credit_card\": \"4111\", \"billing_address\": \"1 Main St\", \"cvv\": \"123\"}",
  )
  // Null-valued trigger property IS present in JSON and must still trigger dependentRequired
  assert_imported_rejects(dep_req, "{\"credit_card\": null}")
  assert_imported_accepts(
    dep_req, "{\"credit_card\": null, \"billing_address\": \"1 Main St\", \"cvv\": \"123\"}",
  )
  assert_imported_rejects(
    dep_req, "{\"credit_card\": \"4111\", \"billing_address\": \"1 Main St\"}",
  )
  assert_imported_accepts(dep_req, "42")
  assert_imported_accepts(dep_req, "\"non-object\"")

  // 2. Draft 2020-12 dependentSchemas (normal subschema, false subschema, unguarded $ref cycle)
  let dep_sch =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "name": {"type": "string"}
    #|  },
    #|  "dependentSchemas": {
    #|    "name": {
    #|      "properties": {"age": {"type": "integer", "minimum": 0}},
    #|      "required": ["age"]
    #|    },
    #|    "forbidden": false
    #|  }
    #|}
  assert_imported_accepts(dep_sch, "{}")
  assert_imported_accepts(dep_sch, "{\"age\": 30}")
  assert_imported_accepts(dep_sch, "{\"name\": \"Alice\", \"age\": 30}")
  assert_imported_rejects(dep_sch, "{\"name\": \"Alice\"}")
  assert_imported_rejects(dep_sch, "{\"name\": \"Alice\", \"age\": -1}")
  assert_imported_rejects(dep_sch, "{\"forbidden\": 1}")

  // Unguarded $ref self-cycle inside dependentSchemas must fail closed with CycleError
  match
    @codec.import_json_schema(
      "{\"$defs\":{\"A\":{\"type\":\"object\",\"dependentSchemas\":{\"k\":{\"$ref\":\"#/$defs/A\"}}}},\"$ref\":\"#/$defs/A\"}",
    ) {
    Ok(cue) => fail("expected CycleError, got:\n\{cue}")
    Err(errs) => assert_eq(errs[0].kind, CycleError)
  }

  // 3. Draft-07 dependencies (mixed property array and subschema forms)
  let d07_deps =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "type": "object",
    #|  "properties": {
    #|    "a": {"type": "string"},
    #|    "b": {"type": "integer"}
    #|  },
    #|  "dependencies": {
    #|    "a": ["b"],
    #|    "b": {"required": ["c"], "properties": {"c": {"type": "boolean"}}}
    #|  }
    #|}
  assert_imported_accepts(d07_deps, "{}")
  assert_imported_accepts(d07_deps, "{\"a\": \"x\", \"b\": 1, \"c\": true}")
  assert_imported_rejects(d07_deps, "{\"a\": \"x\"}")
  assert_imported_rejects(d07_deps, "{\"b\": 1}")
  assert_imported_rejects(d07_deps, "{\"b\": 1, \"c\": \"no\"}")
}

///|
test "import_json_schema if/then/else conditionals, shadowing, and O(N) nesting" {
  // 1. Full if/then/else with property constraint (JSON Schema US vs CA postal code)
  let full_cond =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "country": {"type": "string"},
    #|    "postal": {"type": "string"}
    #|  },
    #|  "required": ["country", "postal"],
    #|  "if": {"properties": {"country": {"const": "US"}}},
    #|  "then": {"properties": {"postal": {"pattern": "^[0-9]{5}$"}}},
    #|  "else": {"properties": {"postal": {"pattern": "^[A-Z][0-9][A-Z]$"}}}
    #|}
  assert_imported_accepts(
    full_cond, "{\"country\": \"US\", \"postal\": \"94043\"}",
  )
  assert_imported_rejects(
    full_cond, "{\"country\": \"US\", \"postal\": \"K1A\"}",
  )
  assert_imported_accepts(
    full_cond, "{\"country\": \"CA\", \"postal\": \"K1A\"}",
  )
  assert_imported_rejects(
    full_cond, "{\"country\": \"CA\", \"postal\": \"94043\"}",
  )

  // 2. if + then only, if + else only, if-only no-op, orphan then/else no-op, boolean if
  let if_then_only =
    #|{"if": {"type": "integer"}, "then": {"minimum": 10}}
  assert_imported_accepts(if_then_only, "12")
  assert_imported_accepts(if_then_only, "\"abc\"")
  assert_imported_rejects(if_then_only, "5")

  let if_else_only =
    #|{"if": {"type": "integer"}, "else": {"type": "string", "minLength": 2}}
  assert_imported_accepts(if_else_only, "5")
  assert_imported_accepts(if_else_only, "\"ok\"")
  assert_imported_rejects(if_else_only, "\"x\"")
  assert_imported_rejects(if_else_only, "null")

  assert_imported_accepts("{\"if\": {\"type\": \"integer\"}}", "\"anything\"")
  assert_imported_accepts(
    "{\"then\": false, \"else\": false}", "\"still ignored without if\"",
  )
  assert_imported_rejects(
    "{\"if\": true, \"then\": {\"type\": \"integer\"}}", "\"nope\"",
  )
  assert_imported_accepts(
    "{\"if\": false, \"then\": false, \"else\": {\"type\": \"integer\"}}", "7",
  )

  // 3. Property named `matchN` must not shadow internal matchN(0, ...)
  let shadowed_matchn =
    #|{
    #|  "type": "object",
    #|  "properties": {"matchN": {"type": "integer"}},
    #|  "dependentRequired": {"matchN": ["flag"]},
    #|  "if": {"required": ["matchN"]},
    #|  "then": {"properties": {"matchN": {"minimum": 10}}}
    #|}
  assert_imported_accepts(shadowed_matchn, "{}")
  assert_imported_accepts(shadowed_matchn, "{\"matchN\": 12, \"flag\": true}")
  assert_imported_rejects(shadowed_matchn, "{\"matchN\": 12}")
  assert_imported_rejects(shadowed_matchn, "{\"matchN\": 5, \"flag\": true}")

  // 4. Nested if/then/else (depth 12) must remain compact/linear (hoisted defs, no exponential blowup)
  let mut deep = "{\"type\":\"integer\"}"
  for i in 0..<12 {
    deep = "{\"if\":{\"type\":\"object\",\"properties\":{\"k\{i}\":{\"const\":true}},\"required\":[\"k\{i}\"]},\"then\":\{deep},\"else\":{\"type\":\"string\"}}"
  }
  let deep_cfg = js_test_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 32 * 1024,
  })
  match @codec.import_json_schema(deep, limits=deep_cfg.limits) {
    Ok(cue) => {
      assert_true(cue.length() < 8192)
      match
        @codec.vet_json_with_config(
          cue,
          "\"fallback\"",
          deep_cfg,
          def_name="#Schema",
        ) {
        Ok(_) => ()
        Err(errs) =>
          fail("nested if/then/else vet failed: \{format_errs(errs)}")
      }
      match
        @codec.vet_json_with_config(cue, "42", deep_cfg, def_name="#Schema") {
        Ok(_) => fail("expected 42 to fail top-level else branch (string)")
        Err(_) => ()
      }
    }
    Err(errs) =>
      fail("nested depth-12 if/then/else blew up: \{format_errs(errs)}")
  }
}

///|
test "import_json_schema dependentRequired/dependentSchemas property name collision and keyword trigger guards" {
  // 1. Trigger/required keys named "math" and "strings" must alias stdlib imports cleanly
  let shadow_deps =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "math": {"type": "number", "multipleOf": 0.01},
    #|    "strings": {"type": "string", "minLength": 2}
    #|  },
    #|  "dependentRequired": {
    #|    "math": ["strings"]
    #|  }
    #|}
  let cue_shadow = match @codec.import_json_schema(shadow_deps) {
    Ok(s) => s
    Err(errs) =>
      fail(
        "expected shadowed import_json_schema to succeed: \{format_errs(errs)}",
      )
  }
  assert_true(cue_shadow.contains("std_math_1 \"math\""))
  assert_true(cue_shadow.contains("std_strings_1 \"strings\""))
  assert_imported_accepts(shadow_deps, "{\"math\": 1.25, \"strings\": \"ok\"}")
  assert_imported_rejects(shadow_deps, "{\"math\": 1.25}")

  // 2. dependentSchemas trigger key literally named "required" must not confuse pre-scanner
  let req_key_deps =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "required": {"type": "string"}
    #|  },
    #|  "dependentSchemas": {
    #|    "required": {
    #|      "properties": {"extra": {"type": "integer"}},
    #|      "required": ["extra"]
    #|    }
    #|  }
    #|}
  assert_imported_accepts(req_key_deps, "{}")
  assert_imported_accepts(req_key_deps, "{\"required\": \"yes\", \"extra\": 1}")
  assert_imported_rejects(req_key_deps, "{\"required\": \"yes\"}")
}

///|
test "import_json_schema propertyNames and contains/minContains/maxContains" {
  // 1. propertyNames (pattern, minLength, enum, boolean true/false, combined with properties/additionalProperties)
  let pn_regex =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "ab": {"type": "integer"},
    #|    "x": {"type": "string"}
    #|  },
    #|  "propertyNames": {
    #|    "minLength": 2,
    #|    "pattern": "^[a-z]+$"
    #|  }
    #|}
  assert_imported_accepts(pn_regex, "{}")
  assert_imported_accepts(pn_regex, "{\"ab\": 1, \"cde\": true}")
  assert_imported_rejects(pn_regex, "{\"x\": \"too_short_key\"}")
  assert_imported_rejects(pn_regex, "{\"BAD\": 1}")

  let pn_false = "{\"propertyNames\": false}"
  assert_imported_accepts(pn_false, "{}")
  assert_imported_accepts(
    pn_false, "\"non-object passes when type unspecified\"",
  )
  assert_imported_rejects(pn_false, "{\"a\": 1}")

  let pn_true = "{\"type\": \"object\", \"propertyNames\": true}"
  assert_imported_accepts(pn_true, "{\"anything\": 123}")

  let pn_addl_false =
    #|{
    #|  "type": "object",
    #|  "properties": {"ab": {"type": "integer"}, "x": {"type": "string"}},
    #|  "additionalProperties": false,
    #|  "propertyNames": {"minLength": 2}
    #|}
  assert_imported_accepts(pn_addl_false, "{\"ab\": 1}")
  assert_imported_rejects(pn_addl_false, "{\"x\": \"short\"}")
  assert_imported_rejects(pn_addl_false, "{\"cde\": 1}")

  // 2. contains + minContains + maxContains (Draft 2020-12 & Draft-07)
  let cont_d07 =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "contains": {"type": "integer", "minimum": 10}
    #|}
  assert_imported_accepts(cont_d07, "\"str\"")
  assert_imported_accepts(cont_d07, "[1, \"a\", 10]")
  assert_imported_rejects(cont_d07, "[]")
  assert_imported_rejects(cont_d07, "[1, 9, \"x\"]")

  // Draft-07 must reject minContains / maxContains fail-closed
  assert_true(
    @codec.import_json_schema(
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contains\":{\"type\":\"integer\"},\"minContains\":1}",
    )
    is Err(_),
  )
  assert_true(
    @codec.import_json_schema(
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contains\":{\"type\":\"integer\"},\"maxContains\":2}",
    )
    is Err(_),
  )

  // Draft 2020-12 bounded contains
  let bounded_cont =
    #|{
    #|  "type": "array",
    #|  "contains": {"type": "integer", "minimum": 10},
    #|  "minContains": 2,
    #|  "maxContains": 3
    #|}
  assert_imported_rejects(bounded_cont, "[10]")
  assert_imported_accepts(bounded_cont, "[1, 10, 20]")
  assert_imported_accepts(bounded_cont, "[10, 11, 12]")
  assert_imported_rejects(bounded_cont, "[10, 11, 12, 13]")

  // minContains: 0 allows 0 matches; minContains: 0, maxContains: 0 forbids any match
  let zero_min =
    #|{"type": "array", "contains": false, "minContains": 0}
  assert_imported_accepts(zero_min, "[]")
  assert_imported_accepts(zero_min, "[1, 2]")

  let none_match =
    #|{"type": "array", "contains": {"type": "string"}, "minContains": 0, "maxContains": 0}
  assert_imported_accepts(none_match, "[1, 2, true]")
  assert_imported_rejects(none_match, "[1, \"bad\"]")

  // Contradictory minContains > maxContains fails on arrays, passes non-arrays if untyped
  let bad_bounds =
    #|{"contains": {"type": "integer"}, "minContains": 3, "maxContains": 1}
  assert_imported_accepts(bad_bounds, "{}")
  assert_imported_rejects(bad_bounds, "[1, 2]")

  // minContains/maxContains without contains is ignored (type still validated)
  assert_imported_accepts("{\"type\": \"array\", \"minContains\": 5}", "[]")
  assert_true(@codec.import_json_schema("{\"minContains\": -1}") is Err(_))

  // Unguarded cycle inside propertyNames fails closed
  match
    @codec.import_json_schema(
      "{\"$defs\":{\"A\":{\"propertyNames\":{\"$ref\":\"#/$defs/A\"}}},\"$ref\":\"#/$defs/A\"}",
    ) {
    Ok(cue) => fail("expected CycleError, got:\n\{cue}")
    Err(errs) => assert_eq(errs[0].kind, CycleError)
  }

  // Export on CUE using list.MatchN or propertyNames fails closed without panicking
  let pn_cue = @codec.import_json_schema(pn_regex).unwrap()
  assert_true(@codec.export_json_schema(pn_cue, def_name="#Schema") is Err(_))
  let cont_cue = @codec.import_json_schema(bounded_cont).unwrap()
  assert_true(@codec.export_json_schema(cont_cue, def_name="#Schema") is Err(_))

  // Deeply nested propertyNames remains linear without duplicate subschema recompilation
  let mut deep_pn = "{\"minLength\": 1}"
  for _i in 0..<18 {
    deep_pn = "{\"type\":\"object\",\"propertyNames\":" + deep_pn + "}"
  }
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 10000,
  }
  assert_true(@codec.import_json_schema(deep_pn, limits=tight_limits) is Ok(_))

  // Non-object schema still validates and rejects unsupported keywords inside propertyNames
  match
    @codec.import_json_schema(
      "{\"type\":\"string\",\"propertyNames\":{\"unevaluatedProperties\":false}}",
    ) {
    Ok(cue) => fail("expected InvalidArg, got:\n\{cue}")
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
}

///|
test "import_json_schema and export_json_schema handle anyOf via matchN(>=1), shadowing, and nullable fail-closed" {
  // Overlapping scalar anyOf (previously failed on disjunction `3 | 3 & math.MultipleOf(1)`)
  // Typeless `{"minimum": 2}` allows non-numbers such as `"a"` per JSON Schema semantics
  let overlap_scalar = "{\"anyOf\":[{\"type\":\"integer\"},{\"minimum\":2}]}"
  assert_imported_accepts(overlap_scalar, "1")
  assert_imported_accepts(overlap_scalar, "2.5")
  assert_imported_accepts(overlap_scalar, "3")
  assert_imported_accepts(overlap_scalar, "\"a\"")
  assert_imported_rejects(overlap_scalar, "0.5")
  assert_imported_rejects(overlap_scalar, "1.5")

  // Overlapping open structs with required fields (bar! vs foo!)
  let open_structs =
    #|{
    #|  "anyOf": [
    #|    {"properties": {"bar": {"type": "integer"}}, "required": ["bar"]},
    #|    {"properties": {"foo": {"type": "string"}}, "required": ["foo"]}
    #|  ]
    #|}
  assert_imported_accepts(open_structs, "{\"bar\": 2}")
  assert_imported_accepts(open_structs, "{\"foo\": \"baz\"}")
  assert_imported_accepts(open_structs, "{\"bar\": 2, \"foo\": \"baz\"}")
  assert_imported_rejects(open_structs, "{\"bar\": \"bad\"}")
  assert_imported_rejects(open_structs, "{}")

  // Field named `matchN` safely hoists anyOf matchN(>=1, ...)
  let shadowed_anyof =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "matchN": {"type": "integer"}
    #|  },
    #|  "anyOf": [
    #|    {"required": ["matchN"]},
    #|    {"required": ["alt"]}
    #|  ]
    #|}
  assert_imported_accepts(shadowed_anyof, "{\"matchN\": 7}")
  assert_imported_accepts(shadowed_anyof, "{\"alt\": true}")
  assert_imported_rejects(shadowed_anyof, "{}")

  // Reverse export supports matchN(>=1, ...) and matchN(>0, ...), empty patterns -> false, 2 -> InvalidArg
  let exp_ge1 = @codec.export_json_schema(
    "#S: matchN(>=1, [int, string])",
    def_name="#S",
  ).unwrap()
  assert_true(
    exp_ge1.contains("\"anyOf\":[{\"type\":\"integer\"},{\"type\":\"string\"}]"),
  )
  let exp_gt0 = @codec.export_json_schema(
    "#S: matchN(>0, [int, string])",
    def_name="#S",
  ).unwrap()
  assert_true(
    exp_gt0.contains("\"anyOf\":[{\"type\":\"integer\"},{\"type\":\"string\"}]"),
  )
  assert_eq(
    @codec.export_json_schema("#S: matchN(>=1, [])", def_name="#S")
    .unwrap()
    .contains("false"),
    true,
  )
  match @codec.export_json_schema("#S: matchN(2, [int, >0])", def_name="#S") {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(s) => fail("expected InvalidArg for matchN(2, ...), got \{s}")
  }

  // Plain JSON Schema (both Draft-07 and Draft 2020-12) MUST still reject `nullable`
  for
    bad_nullable in [
      "{\"type\":\"string\",\"nullable\":true}", "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"type\":\"string\",\"nullable\":true}",
    ] {
    match @codec.import_json_schema(bad_nullable) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(s) =>
        fail("expected InvalidArg for plain JSON Schema nullable, got:\n\{s}")
    }
  }
}

///|
test "import_json_schema Draft 2020-12 dependentRequired and dependentSchemas regression cases" {
  // Empty requirement list is always satisfied when key is present or absent
  let dep_req_empty = "{\"dependentRequired\":{\"a\":[]}}"
  assert_imported_accepts(dep_req_empty, "{}")
  assert_imported_accepts(dep_req_empty, "{\"a\": 1}")

  // Multiple triggers + shared dependencies + null-valued trigger + non-object pass-through
  let dep_req_multi =
    #|{
    #|  "dependentRequired": {
    #|    "card": ["billing", "cvv"],
    #|    "phone": ["country"]
    #|  }
    #|}
  assert_imported_accepts(dep_req_multi, "{}")
  assert_imported_accepts(dep_req_multi, "123")
  assert_imported_accepts(
    dep_req_multi, "{\"card\": null, \"billing\": \"1 Main\", \"cvv\": \"999\"}",
  )
  assert_imported_rejects(
    dep_req_multi, "{\"card\": null, \"billing\": \"1 Main\"}",
  )
  assert_imported_rejects(dep_req_multi, "{\"phone\": \"123\"}")
  assert_imported_accepts(
    dep_req_multi, "{\"phone\": \"123\", \"country\": \"US\"}",
  )

  // dependentSchemas with boolean subschemas + special-character keys
  let dep_sch_cases =
    #|{
    #|  "dependentSchemas": {
    #|    "k.1": true,
    #|    "forbid": false,
    #|    "extra-meta": {
    #|      "properties": {"v": {"type": "integer", "minimum": 10}},
    #|      "required": ["v"]
    #|    }
    #|  }
    #|}
  assert_imported_accepts(dep_sch_cases, "{}")
  assert_imported_accepts(dep_sch_cases, "[1, 2]")
  assert_imported_accepts(dep_sch_cases, "{\"k.1\": 1}")
  assert_imported_rejects(dep_sch_cases, "{\"forbid\": 1}")
  assert_imported_accepts(dep_sch_cases, "{\"extra-meta\": null, \"v\": 12}")
  assert_imported_rejects(dep_sch_cases, "{\"extra-meta\": null, \"v\": 5}")
  assert_imported_rejects(dep_sch_cases, "{\"extra-meta\": 1}")
}

///|
test "import_json_schema Draft 2020-12 $anchor and embedded $id relative URI resolution" {
  // 1. Local $anchor + embedded $id with relative URI + same $anchor across distinct base URIs
  let s_anchors =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/foobar",
    #|  "$defs": {
    #|    "A": {
    #|      "$id": "child1",
    #|      "allOf": [
    #|        {
    #|          "$id": "child2",
    #|          "$anchor": "my_anchor",
    #|          "type": "number"
    #|        },
    #|        {
    #|          "$anchor": "my_anchor",
    #|          "type": "string"
    #|        }
    #|      ]
    #|    },
    #|    "ignored_in_enum": {
    #|      "enum": [
    #|        { "$anchor": "my_anchor", "$id": "child1", "type": "null" }
    #|      ]
    #|    }
    #|  },
    #|  "$ref": "child1#my_anchor"
    #|}
  assert_imported_accepts(s_anchors, "\"hello\"")
  assert_imported_rejects(s_anchors, "42")

  // 2. Nearest parent $id + $id before $ref evaluation order + URN/file URIs
  let s_nearest_id =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://example.com/a.json",
    #|  "$defs": {
    #|    "x": {
    #|      "$id": "http://example.com/b/c.json",
    #|      "not": {
    #|        "$defs": {
    #|          "y": { "$id": "d.json", "type": "number" }
    #|        }
    #|      }
    #|    }
    #|  },
    #|  "$ref": "http://example.com/b/d.json"
    #|}
  assert_imported_accepts(s_nearest_id, "3.14")
  assert_imported_rejects(s_nearest_id, "\"not-num\"")

  // Adapted from JSON Schema Test Suite @ 55719286 (`tests/draft2020-12/ref.json`,
  // Copyright (c) 2012 Julian Berman, MIT; see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`).
  let s_urn =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed",
    #|  "properties": {
    #|    "foo": { "$ref": "urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed#something" }
    #|  },
    #|  "$defs": {
    #|    "bar": { "$anchor": "something", "type": "string" }
    #|  }
    #|}
  assert_imported_accepts(s_urn, "{\"foo\": \"ok\"}")
  assert_imported_rejects(s_urn, "{\"foo\": 12}")
}

///|
test "import_json_schema Draft 2020-12 $dynamicRef and $dynamicAnchor cross-resource scopes" {
  // 1. Bookending satisfied + intermediate scope without $dynamicAnchor skipped
  let s_bookend =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://test.json-schema.org/interm/root",
    #|  "$ref": "interm",
    #|  "$defs": {
    #|    "foo": { "$dynamicAnchor": "items", "type": "string" },
    #|    "interm": { "$id": "interm", "$ref": "list" },
    #|    "list": {
    #|      "$id": "list",
    #|      "type": "array",
    #|      "items": { "$dynamicRef": "#items" },
    #|      "$defs": {
    #|        "items": { "$dynamicAnchor": "items" }
    #|      }
    #|    }
    #|  }
    #|}
  assert_imported_accepts(s_bookend, "[\"a\", \"b\"]")
  assert_imported_rejects(s_bookend, "[\"a\", 42]")

  // 2. Bookending NOT satisfied ($anchor only, or mismatched $dynamicAnchor) -> static fallback
  let s_no_bookend =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://test.json-schema.org/nobook/root",
    #|  "$ref": "list",
    #|  "$defs": {
    #|    "foo": { "$dynamicAnchor": "items", "type": "string" },
    #|    "list": {
    #|      "$id": "list",
    #|      "type": "array",
    #|      "items": { "$dynamicRef": "#items" },
    #|      "$defs": {
    #|        "items": { "$anchor": "items", "$dynamicAnchor": "other", "type": "integer" }
    #|      }
    #|    }
    #|  }
    #|}
  assert_imported_accepts(s_no_bookend, "[1, 2]")
  assert_imported_rejects(s_no_bookend, "[\"a\"]")

  // 3. Multiple dynamic paths specialize #Def independently + leaving scope pops if-branch
  let s_multi_paths =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://test.json-schema.org/multi/main",
    #|  "if": {
    #|    "$id": "if_only_scope",
    #|    "properties": { "kind": { "const": "num" } },
    #|    "required": ["kind"],
    #|    "$defs": {
    #|      "unused": { "$dynamicAnchor": "itemType", "type": "boolean" }
    #|    }
    #|  },
    #|  "then": { "$ref": "numList" },
    #|  "else": { "$ref": "strList" },
    #|  "$defs": {
    #|    "genericList": {
    #|      "$id": "genericList",
    #|      "properties": {
    #|        "list": { "type": "array", "items": { "$dynamicRef": "#itemType" } }
    #|      },
    #|      "$defs": {
    #|        "defaultItemType": { "$dynamicAnchor": "itemType" }
    #|      }
    #|    },
    #|    "numList": {
    #|      "$id": "numList",
    #|      "$defs": { "t": { "$dynamicAnchor": "itemType", "type": "number" } },
    #|      "$ref": "genericList"
    #|    },
    #|    "strList": {
    #|      "$id": "strList",
    #|      "$defs": { "t": { "$dynamicAnchor": "itemType", "type": "string" } },
    #|      "$ref": "genericList"
    #|    }
    #|  }
    #|}
  assert_imported_accepts(
    s_multi_paths, "{\"kind\": \"num\", \"list\": [1.5, 2]}",
  )
  assert_imported_rejects(
    s_multi_paths, "{\"kind\": \"num\", \"list\": [\"bad\"]}",
  )
  assert_imported_accepts(
    s_multi_paths, "{\"kind\": \"str\", \"list\": [\"ok\"]}",
  )
  assert_imported_rejects(s_multi_paths, "{\"kind\": \"str\", \"list\": [1.5]}")

  // 4. Pointer ref across resource boundary skips intermediate resource + root $dynamicAnchor recursion
  let s_skip_interm =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://test.json-schema.org/skip/main",
    #|  "type": "object",
    #|  "properties": { "bar-item": { "$ref": "bar#/$defs/item" } },
    #|  "$defs": {
    #|    "bar": {
    #|      "$id": "bar",
    #|      "$defs": {
    #|        "item": {
    #|          "$id": "item",
    #|          "type": "object",
    #|          "properties": { "content": { "$dynamicRef": "#content" } },
    #|          "$defs": {
    #|            "defaultContent": { "$dynamicAnchor": "content", "type": "integer" }
    #|          }
    #|        },
    #|        "content": { "$dynamicAnchor": "content", "type": "string" }
    #|      }
    #|    }
    #|  }
    #|}
  assert_imported_accepts(s_skip_interm, "{\"bar-item\": {\"content\": 42}}")
  assert_imported_rejects(
    s_skip_interm, "{\"bar-item\": {\"content\": \"str\"}}",
  )

  let s_root_dyn =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://test.json-schema.org/rec/root",
    #|  "$dynamicAnchor": "meta",
    #|  "type": "object",
    #|  "properties": { "foo": { "const": "pass" } },
    #|  "$ref": "extended",
    #|  "$defs": {
    #|    "extended": {
    #|      "$id": "extended",
    #|      "$dynamicAnchor": "meta",
    #|      "type": "object",
    #|      "properties": { "bar": { "$ref": "bar" } }
    #|    },
    #|    "bar": {
    #|      "$id": "bar",
    #|      "type": "object",
    #|      "properties": { "baz": { "$dynamicRef": "extended#meta" } }
    #|    }
    #|  }
    #|}
  assert_imported_accepts(
    s_root_dyn, "{\"foo\": \"pass\", \"bar\": {\"baz\": {\"foo\": \"pass\"}}}",
  )
  assert_imported_rejects(
    s_root_dyn, "{\"foo\": \"pass\", \"bar\": {\"baz\": {\"foo\": \"fail\"}}}",
  )

  // 5. $dynamicRef to JSON Pointer & boolean schemas (true / false)
  let s_bool_dyn =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": { "t": true, "f": false },
    #|  "properties": {
    #|    "ok": { "$dynamicRef": "#/$defs/t" },
    #|    "no": { "$dynamicRef": "#/$defs/f" }
    #|  }
    #|}
  assert_imported_accepts(s_bool_dyn, "{\"ok\": 1}")
  assert_imported_rejects(s_bool_dyn, "{\"no\": 1}")
}

///|
test "import_json_schema Draft-07 $id anchors vs Draft 2020-12 dynamic keyword rejection and fail-closed cycles" {
  // 1. Draft-07 $id "#anchor", <uri>#anchor, and $ref suppressing sibling $id
  let s_d7_anchor =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$id": "http://localhost:1234/d7/root",
    #|  "allOf": [
    #|    { "$ref": "http://localhost:1234/d7/nested.json#foo" }
    #|  ],
    #|  "definitions": {
    #|    "A": {
    #|      "$id": "nested.json",
    #|      "definitions": {
    #|        "B": { "$id": "#foo", "type": "integer" }
    #|      }
    #|    }
    #|  }
    #|}
  assert_imported_accepts(s_d7_anchor, "7")
  assert_imported_rejects(s_d7_anchor, "\"bad\"")

  let s_d7_sibling_id =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$id": "http://localhost:1234/sib/base/",
    #|  "definitions": {
    #|    "outer": { "$id": "http://localhost:1234/sib/foo.json", "type": "string" },
    #|    "base": { "$id": "foo.json", "type": "number" }
    #|  },
    #|  "allOf": [
    #|    { "$id": "http://localhost:1234/sib/", "$ref": "foo.json" }
    #|  ]
    #|}
  assert_imported_accepts(s_d7_sibling_id, "12")
  assert_imported_rejects(s_d7_sibling_id, "\"str\"")

  // 2. Draft-07 MUST reject $anchor, $dynamicAnchor, $dynamicRef cleanly (even in definitions)
  for
    bad_d7 in [
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$anchor\":\"a\"}",
        ["$anchor"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$dynamicAnchor\":\"a\"}",
        ["$dynamicAnchor"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$dynamicRef\":\"#a\"}",
        ["$dynamicRef"],
      ),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"definitions\":{\"x\":{\"$dynamicAnchor\":\"a\"}}}",
        ["definitions", "x", "$dynamicAnchor"],
      ),
    ] {
    match @codec.import_json_schema(bad_d7.0) {
      Ok(c) => fail("expected Draft-07 rejection for \{bad_d7.0}, got:\n\{c}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, bad_d7.1)
      }
    }
  }

  // 3. Fail-closed errors: invalid plain-name anchors, duplicate resource/anchor, external URI, dangling $dynamicRef
  for
    bad_schema in [
      ("{\"$anchor\":\"1invalid\"}", ["$anchor"]),
      ("{\"$dynamicAnchor\":\"bad/name\"}", ["$dynamicAnchor"]),
      (
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"definitions\":{\"a\":{\"$id\":\"#1bad\"}}}",
        ["definitions", "a", "$id"],
      ),
      (
        "{\"$defs\":{\"a\":{\"$anchor\":\"dup\"},\"b\":{\"$anchor\":\"dup\"}}}",
        ["$defs", "b", "$anchor"],
      ),
      (
        "{\"$id\":\"https://example.com/a\",\"$defs\":{\"x\":{\"$id\":\"https://example.com/a\"}}}",
        ["$defs", "x", "$id"],
      ),
      ("{\"$ref\":\"https://remote.example.com/other.json\"}", ["$ref"]),
      (
        "{\"$id\":\"https://example.com/m\",\"$ref\":\"sub\",\"$defs\":{\"a\":{\"$dynamicAnchor\":\"x\"},\"sub\":{\"$id\":\"sub\",\"$dynamicRef\":\"#x\"}}}",
        ["$defs", "sub", "$dynamicRef"],
      ),
    ] {
    match @codec.import_json_schema(bad_schema.0) {
      Ok(c) => fail("expected InvalidArg for \{bad_schema.0}, got:\n\{c}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, bad_schema.1)
      }
    }
  }

  // 4. Unguarded $dynamicRef cycles (self and cross-resource) fail closed with CycleError
  match
    @codec.import_json_schema(
      "{\"$id\":\"https://example.com/loop\",\"$dynamicAnchor\":\"self\",\"$dynamicRef\":\"#self\"}",
    ) {
    Ok(_) => fail("expected CycleError on unguarded self $dynamicRef")
    Err(errs) => assert_eq(errs[0].kind, CycleError)
  }
  match
    @codec.import_json_schema(
      "{\"$id\":\"https://example.com/main\",\"$dynamicAnchor\":\"a\",\"$ref\":\"sub\",\"$defs\":{\"sub\":{\"$id\":\"sub\",\"$dynamicRef\":\"#a\",\"$defs\":{\"a\":{\"$dynamicAnchor\":\"a\",\"type\":\"string\"}}}}}",
    ) {
    Ok(_) =>
      fail("expected CycleError on cross-resource unguarded $dynamicRef cycle")
    Err(errs) => assert_eq(errs[0].kind, CycleError)
  }
}

///|
fn assert_direct_accepts(
  schema_json : String,
  data : String,
  is_yaml_data~ : Bool = false,
) -> Unit raise {
  let cfg = @eval.EvalConfig::default()
  match
    @codec.vet_json_schema_with_config(schema_json, data, cfg, is_yaml_data~) {
    Ok(_) => ()
    Err(errs) =>
      fail(
        "expected direct vet_json_schema_with_config to ACCEPT data \{data}, got errors: \{format_errs(errs)} for schema \{schema_json}",
      )
  }
}

///|
fn assert_direct_rejects(
  schema_json : String,
  data : String,
  is_yaml_data~ : Bool = false,
) -> Unit raise {
  let cfg = @eval.EvalConfig::default()
  match
    @codec.vet_json_schema_with_config(schema_json, data, cfg, is_yaml_data~) {
    Ok(v) =>
      fail(
        "expected direct vet_json_schema_with_config to REJECT data \{data}, got Ok(\{@codec.format_value(v)}) for schema \{schema_json}",
      )
    Err(errs) => {
      assert_true(errs[0].kind != InvalidArg)
      assert_true(errs[0].kind != CycleError)
    }
  }
}

///|
fn assert_both_accept(schema_json : String, json_data : String) -> Unit raise {
  assert_imported_accepts(schema_json, json_data)
  assert_direct_accepts(schema_json, json_data)
}

///|
fn assert_both_reject(schema_json : String, json_data : String) -> Unit raise {
  assert_imported_rejects(schema_json, json_data)
  assert_direct_rejects(schema_json, json_data)
}

///|
test "Wave 1 5-point $anchor and $dynamicRef edge cases across import and direct vet" {
  // 1. Local $anchor at root WITHOUT $id (plus subschema $anchor)
  let s_root_anchor =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$anchor": "rootNode",
    #|  "type": "object",
    #|  "properties": {
    #|    "next": { "$ref": "#rootNode" },
    #|    "val": { "$ref": "#leaf" }
    #|  },
    #|  "$defs": {
    #|    "leaf": { "$anchor": "leaf", "type": "integer" }
    #|  }
    #|}
  assert_both_accept(s_root_anchor, "{\"val\": 1, \"next\": {\"val\": 2}}")
  assert_both_reject(
    s_root_anchor, "{\"val\": 1, \"next\": {\"val\": \"bad\"}}",
  )

  // 2. Same $anchor name across distinct embedded $id resources resolved simultaneously
  let s_same_anchor_multi =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/multi-anchor/root.json",
    #|  "$defs": {
    #|    "r1": {
    #|      "$id": "child1.json",
    #|      "$defs": { "x": { "$anchor": "shared", "type": "string", "minLength": 2 } }
    #|    },
    #|    "r2": {
    #|      "$id": "child2.json",
    #|      "$defs": { "x": { "$anchor": "shared", "type": "integer", "minimum": 10 } }
    #|    }
    #|  },
    #|  "type": "object",
    #|  "properties": {
    #|    "a": { "$ref": "child1.json#shared" },
    #|    "b": { "$ref": "child2.json#shared" }
    #|  },
    #|  "required": ["a", "b"]
    #|}
  assert_both_accept(s_same_anchor_multi, "{\"a\": \"ok\", \"b\": 10}")
  assert_both_reject(s_same_anchor_multi, "{\"a\": \"x\", \"b\": 10}")
  assert_both_reject(s_same_anchor_multi, "{\"a\": \"ok\", \"b\": 5}")

  // 3. $dynamicRef outermost dynamic scope + bookending (both static/dynamic & direct unevaluatedProperties)
  let s_outermost =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/outermost/root",
    #|  "$ref": "mid",
    #|  "$defs": {
    #|    "outer": { "$dynamicAnchor": "item", "type": "string" },
    #|    "mid": {
    #|      "$id": "mid",
    #|      "$ref": "inner",
    #|      "$defs": { "m": { "$dynamicAnchor": "item", "type": "integer" } }
    #|    },
    #|    "inner": {
    #|      "$id": "inner",
    #|      "type": "array",
    #|      "items": { "$dynamicRef": "#item" },
    #|      "$defs": { "d": { "$dynamicAnchor": "item" } }
    #|    }
    #|  }
    #|}
  assert_both_accept(s_outermost, "[\"hello\", \"world\"]")
  assert_both_reject(s_outermost, "[1, 2]")

  // 4a. Plain $anchor in OUTER resource MUST NOT dynamically override inner $dynamicAnchor (dynamicRef.json G06)
  let s_outer_plain_anchor =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/plain-no-override/root",
    #|  "$ref": "list",
    #|  "$defs": {
    #|    "foo": { "$anchor": "items", "type": "string" },
    #|    "list": {
    #|      "$id": "list",
    #|      "type": "array",
    #|      "items": { "$dynamicRef": "#items" },
    #|      "$defs": {
    #|        "items": { "$dynamicAnchor": "items", "type": "integer" }
    #|      }
    #|    }
    #|  }
    #|}
  assert_both_accept(s_outer_plain_anchor, "[1, 2]")
  assert_both_reject(s_outer_plain_anchor, "[\"a\"]")

  // 4b. Static $ref targeting a $dynamicAnchor MUST NOT dynamically rebind (static vs dynamic contrast)
  let s_static_ref_to_dyn_anchor =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/static-vs-dyn/root",
    #|  "$defs": {
    #|    "outer_override": { "$dynamicAnchor": "elem", "type": "string" },
    #|    "inner": {
    #|      "$id": "inner",
    #|      "type": "object",
    #|      "properties": {
    #|        "dyn": { "$dynamicRef": "#elem" },
    #|        "sta": { "$ref": "#elem" }
    #|      },
    #|      "$defs": {
    #|        "default_elem": { "$dynamicAnchor": "elem", "type": "integer" }
    #|      }
    #|    }
    #|  },
    #|  "$ref": "inner"
    #|}
  assert_both_accept(
    s_static_ref_to_dyn_anchor, "{\"dyn\": \"str\", \"sta\": 42}",
  )
  assert_both_reject(s_static_ref_to_dyn_anchor, "{\"dyn\": 42, \"sta\": 42}")
  assert_both_reject(
    s_static_ref_to_dyn_anchor, "{\"dyn\": \"str\", \"sta\": \"str\"}",
  )

  // 5. Same $dynamicRef reached via different branches/scopes (anyOf/properties + if/then/else)
  let s_branch_dyn =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/branch-dyn/main",
    #|  "type": "object",
    #|  "anyOf": [
    #|    {
    #|      "$id": "override_scope",
    #|      "$defs": {
    #|        "v": { "$dynamicAnchor": "val", "type": "string" }
    #|      },
    #|      "properties": {
    #|        "mode": { "const": "str" },
    #|        "data": { "$ref": "target" }
    #|      },
    #|      "required": ["mode", "data"]
    #|    },
    #|    {
    #|      "properties": {
    #|        "mode": { "const": "int" },
    #|        "data": { "$ref": "target" }
    #|      },
    #|      "required": ["mode", "data"]
    #|    }
    #|  ],
    #|  "$defs": {
    #|    "target": {
    #|      "$id": "target",
    #|      "$dynamicRef": "#val",
    #|      "$defs": {
    #|        "defaultVal": { "$dynamicAnchor": "val", "type": "integer" }
    #|      }
    #|    }
    #|  }
    #|}
  assert_both_accept(s_branch_dyn, "{\"mode\": \"str\", \"data\": \"hello\"}")
  assert_both_reject(s_branch_dyn, "{\"mode\": \"str\", \"data\": 7}")
  assert_both_accept(s_branch_dyn, "{\"mode\": \"int\", \"data\": 7}")
  assert_both_reject(s_branch_dyn, "{\"mode\": \"int\", \"data\": \"hello\"}")
}

///|
test "direct vet_json_schema_with_config unevaluatedProperties and annotation propagation" {
  // 1. allOf + anyOf (MUST evaluate all branches, discard failing branch annotations)
  let s_anyof =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "properties": { "foo": { "type": "string" } },
    #|  "anyOf": [
    #|    { "properties": { "bar": { "const": "bar" } }, "required": ["bar"] },
    #|    { "properties": { "baz": { "const": "baz" } }, "required": ["baz"] }
    #|  ],
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_accepts(s_anyof, "{\"foo\": \"a\", \"bar\": \"bar\"}")
  assert_direct_accepts(
    s_anyof, "{\"foo\": \"a\", \"bar\": \"bar\", \"baz\": \"baz\"}",
  )
  assert_direct_rejects(
    s_anyof, "{\"foo\": \"a\", \"bar\": \"bar\", \"baz\": \"wrong\"}",
  )

  // 2. oneOf exact match == 1 + nested $ref + unevaluatedProperties: true inside branch
  let s_oneof_nested =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "one": {
    #|      "oneOf": [
    #|        { "required": ["b"], "properties": { "b": true } },
    #|        { "required": ["xx"], "patternProperties": { "x": true } },
    #|        { "required": ["all"], "unevaluatedProperties": true }
    #|      ]
    #|    }
    #|  },
    #|  "oneOf": [
    #|    { "$ref": "#/$defs/one" },
    #|    { "required": ["a"], "properties": { "a": true } }
    #|  ],
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_accepts(s_oneof_nested, "{\"xx\": 1, \"foox\": 2}")
  assert_direct_rejects(s_oneof_nested, "{\"xx\": 1, \"foo\": 2}")
  assert_direct_accepts(s_oneof_nested, "{\"all\": 1, \"extra\": 2}")
  assert_direct_rejects(s_oneof_nested, "{\"all\": 1, \"a\": 2}")

  // 3. not: collects annotations internally, NEVER leaks outward
  let s_not_internal =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "not": {
    #|    "anyOf": [true, { "properties": { "foo": true } }],
    #|    "unevaluatedProperties": false
    #|  }
    #|}
  assert_direct_accepts(s_not_internal, "{\"bar\": 1}")
  assert_direct_rejects(s_not_internal, "{\"foo\": 1}")

  let s_not_no_leak =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "properties": { "foo": { "type": "string" } },
    #|  "not": { "not": { "properties": { "bar": { "const": "bar" } }, "required": ["bar"] } },
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_rejects(s_not_no_leak, "{\"foo\": \"a\", \"bar\": \"bar\"}")

  // 4. if/then/else (including if without then/else, and orphan then/else ignored)
  let s_if_only =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "if": { "patternProperties": { "^foo": { "type": "string" } } },
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_accepts(s_if_only, "{\"foo1\": \"ok\"}")
  assert_direct_rejects(s_if_only, "{\"bar\": \"no\"}")

  let s_orphan_then_else =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "then": { "properties": { "a": true } },
    #|  "else": { "properties": { "b": true } },
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_rejects(s_orphan_then_else, "{\"a\": 1}")
  assert_direct_rejects(s_orphan_then_else, "{\"b\": 1}")

  // 5. dependentSchemas (including null value) & propertyNames non-marking
  let s_dep_pn =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "propertyNames": { "maxLength": 4 },
    #|  "properties": { "flag": { "type": ["null", "boolean"] } },
    #|  "dependentSchemas": {
    #|    "flag": { "properties": { "ext": { "type": "integer" } } }
    #|  },
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_accepts(s_dep_pn, "{\"flag\": null, \"ext\": 42}")
  assert_direct_rejects(s_dep_pn, "{\"ext\": 42}")
  assert_direct_rejects(s_dep_pn, "{\"toolong\": 1}")

  // 6. Child annotation isolation & cousin isolation
  let s_child_iso =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "properties": {
    #|    "foo": { "properties": { "bar": { "type": "string" } } }
    #|  },
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_accepts(s_child_iso, "{\"foo\": {\"bar\": \"ok\"}}")
  assert_direct_rejects(
    s_child_iso, "{\"foo\": {\"bar\": \"ok\"}, \"bar\": \"leak\"}",
  )

  let s_cousin =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "allOf": [
    #|    { "properties": { "foo": true } },
    #|    { "unevaluatedProperties": false }
    #|  ]
    #|}
  assert_direct_rejects(s_cousin, "{\"foo\": 1}")

  // 7. Guarded recursive $ref + unevaluatedProperties (and YAML data!)
  let s_rec_up =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "properties": { "x": { "$ref": "#" } },
    #|  "unevaluatedProperties": false
    #|}
  assert_direct_accepts(s_rec_up, "{\"x\": {\"x\": {}}}")
  assert_direct_rejects(s_rec_up, "{\"x\": {\"x\": {}, \"y\": {}}}")
  assert_direct_accepts(s_rec_up, "x:\n  x: {}\n", is_yaml_data=true)
  assert_direct_rejects(s_rec_up, "x:\n  y: 1\n", is_yaml_data=true)

  // 8. $dynamicRef + unevaluatedProperties (dynamicRef.json G13 / unevaluatedProperties.json G19)
  let s_dyn_up =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/uneval-dyn/derived",
    #|  "$ref": "./base",
    #|  "$defs": {
    #|    "derived": {
    #|      "$dynamicAnchor": "addons",
    #|      "properties": { "bar": { "type": "string" } }
    #|    },
    #|    "base": {
    #|      "$id": "./base",
    #|      "unevaluatedProperties": false,
    #|      "properties": { "foo": { "type": "string" } },
    #|      "$dynamicRef": "#addons",
    #|      "$defs": {
    #|        "defaultAddons": { "$dynamicAnchor": "addons" }
    #|      }
    #|    }
    #|  }
    #|}
  assert_direct_accepts(s_dyn_up, "{\"foo\": \"a\", \"bar\": \"b\"}")
  assert_direct_rejects(
    s_dyn_up, "{\"foo\": \"a\", \"bar\": \"b\", \"baz\": \"c\"}",
  )

  // 9. Non-object instances are ignored by unevaluatedProperties
  let s_non_obj =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "unevaluatedProperties": false
    #|}
  for ok_val in ["true", "123", "1.5", "[]", "\"hi\"", "null"] {
    assert_direct_accepts(s_non_obj, ok_val)
  }
}

///|
test "direct vet_json_schema_with_config unevaluatedItems and upfront/budget/separation guards" {
  // 1. prefixItems + items + nested unevaluatedItems + contains (minContains: 0)
  let s_contains_min0 =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "contains": { "type": "string" },
    #|  "minContains": 0,
    #|  "unevaluatedItems": false
    #|}
  assert_direct_accepts(s_contains_min0, "[]")
  assert_direct_accepts(s_contains_min0, "[\"a\", \"b\"]")
  assert_direct_rejects(s_contains_min0, "[0]")
  assert_direct_rejects(s_contains_min0, "[\"a\", 0]")

  // Adapted from JSON Schema Test Suite @ 55719286 (`tests/draft2020-12/unevaluatedItems.json`,
  // Copyright (c) 2012 Julian Berman, MIT; see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`).
  let s_if_contains_chain =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "if": { "contains": { "const": "a" } },
    #|  "then": {
    #|    "if": { "contains": { "const": "b" } },
    #|    "then": {
    #|      "if": { "contains": { "const": "c" } }
    #|    }
    #|  },
    #|  "unevaluatedItems": false
    #|}
  assert_direct_accepts(s_if_contains_chain, "[]")
  assert_direct_accepts(s_if_contains_chain, "[\"a\", \"b\", \"a\"]")
  assert_direct_accepts(s_if_contains_chain, "[\"c\", \"a\", \"b\"]")
  assert_direct_rejects(s_if_contains_chain, "[\"a\", \"c\"]")
  assert_direct_rejects(s_if_contains_chain, "[\"b\", \"b\"]")

  let s_prefix_dyn_ui =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/ui-dyn/derived",
    #|  "$ref": "./base",
    #|  "$defs": {
    #|    "ext": { "$dynamicAnchor": "ext", "prefixItems": [true, { "type": "string" }] },
    #|    "base": {
    #|      "$id": "./base",
    #|      "unevaluatedItems": false,
    #|      "type": "array",
    #|      "prefixItems": [{ "type": "integer" }],
    #|      "$dynamicRef": "#ext",
    #|      "$defs": { "defExt": { "$dynamicAnchor": "ext" } }
    #|    }
    #|  }
    #|}
  assert_direct_accepts(s_prefix_dyn_ui, "[1, \"two\"]")
  assert_direct_rejects(s_prefix_dyn_ui, "[1, \"two\", true]")
  assert_direct_accepts(s_prefix_dyn_ui, "- 1\n- two\n", is_yaml_data=true)
  assert_direct_rejects(
    s_prefix_dyn_ui,
    "- 1\n- two\n- true\n",
    is_yaml_data=true,
  )

  // 2. Non-array instances ignored by unevaluatedItems
  let s_non_arr =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "unevaluatedItems": false
    #|}
  for ok_val in ["true", "123", "{}", "\"hi\"", "null"] {
    assert_direct_accepts(s_non_arr, ok_val)
  }

  // 3. Draft-07 MUST reject unevaluatedProperties and unevaluatedItems upfront even on non-object/non-array data!
  let cfg = @eval.EvalConfig::default()
  for
    bad_d7 in [
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"unevaluatedProperties\":false}",
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"unevaluatedItems\":false}",
    ] {
    match @codec.vet_json_schema_with_config(bad_d7, "123", cfg) {
      Ok(_) => fail("expected Draft-07 rejection for \{bad_d7}")
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    }
  }

  // 4. Upfront schema errors (duplicate key, unguarded cycle, remote ref, unknown kw, content*, $vocabulary) fail even on arbitrary data
  match @codec.vet_json_schema_with_config("{\"a\":1,\"a\":2}", "\"x\"", cfg) {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected SyntaxError on duplicate key in schema")
  }
  match
    @codec.vet_json_schema_with_config(
      "{\"$defs\":{\"a\":{\"$ref\":\"#/$defs/a\"}},\"type\":\"string\"}", "\"x\"",
      cfg,
    ) {
    Err(errs) => assert_eq(errs[0].kind, CycleError)
    Ok(_) => fail("expected CycleError on unguarded $ref cycle")
  }
  match
    @codec.vet_json_schema_with_config(
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$vocabulary\":{\"https://example.com/v\":true}}",
      "1", cfg,
    ) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg on $vocabulary in Draft-07")
  }
  match
    @codec.vet_json_schema_with_config(
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contentMediaType\":\"application/json\"}",
      "1", cfg,
    ) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) =>
      fail(
        "expected InvalidArg on Draft-07 contentMediaType when assert_content=false",
      )
  }
  match
    @codec.vet_json_schema_with_config("{\"contentMediaType\":123}", "1", cfg) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg on non-string contentMediaType")
  }
  match
    @codec.vet_json_schema_with_config(
      "{\"$ref\":\"https://remote.example.com/s.json\"}", "1", cfg,
    ) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg on external HTTP $ref")
  }

  // 5. EvalBudget enforcement (max_eval_steps)
  let tight_cfg = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 20,
  })
  match
    @codec.vet_json_schema_with_config(
      "{\"type\":\"array\",\"items\":{\"type\":\"integer\"}}", "[1,2,3,4,5,6,7,8,9,10,11,12]",
      tight_cfg,
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on tight max_eval_steps")
  }

  // 6. import_json_schema MUST remain fail-closed on unevaluatedProperties / unevaluatedItems with explicit guidance
  for kw in ["unevaluatedProperties", "unevaluatedItems"] {
    match @codec.import_json_schema("{\"\{kw}\":false}") {
      Ok(_) => fail("expected import_json_schema to fail closed on \{kw}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_true(errs[0].message.contains("lossless static CUE AST"))
        assert_true(errs[0].message.contains("vet_json_schema"))
      }
    }
  }
}

///|
test "Wave 3 cross-document $ref (Draft 2020-12 and Draft-07) and multi-doc node isolation" {
  let cfg = @eval.EvalConfig::default()

  // 1. Draft 2020-12 cross-doc $ref with identical `#/$defs/foo` pointers in both docs
  let root_2020 =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "foo": { "type": "integer", "minimum": 10 }
    #|  },
    #|  "type": "object",
    #|  "properties": {
    #|    "local": { "$ref": "#/$defs/foo" },
    #|    "remote": { "$ref": "http://localhost:1234/ext.json#/$defs/foo" }
    #|  },
    #|  "required": ["local", "remote"]
    #|}
  let ext_2020 =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/ext.json",
    #|  "$defs": {
    #|    "foo": { "type": "string", "minLength": 2 }
    #|  }
    #|}
  let res_map_1 : Map[String, String] = Map([
    ("http://localhost:1234/ext.json", ext_2020),
  ])
  let cue_2020 = match
    @codec.import_json_schema(root_2020, external_resources=res_map_1) {
    Ok(s) => s
    Err(e) => fail("unexpected import error: \{e[0].message}")
  }
  let js_cfg = js_test_eval_config()
  assert_true(
    @codec.vet_json_with_config(
      cue_2020,
      "{\"local\":12,\"remote\":\"ok\"}",
      js_cfg,
      def_name="#Schema",
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_with_config(
      cue_2020,
      "{\"local\":12,\"remote\":99}",
      js_cfg,
      def_name="#Schema",
    )
    is Err(_),
  )
  assert_true(
    @codec.vet_json_with_config(
      cue_2020,
      "{\"local\":5,\"remote\":\"ok\"}",
      js_cfg,
      def_name="#Schema",
    )
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_2020,
      "{\"local\":12,\"remote\":\"ok\"}",
      cfg,
      external_resources=res_map_1,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_2020,
      "{\"local\":12,\"remote\":99}",
      cfg,
      external_resources=res_map_1,
    )
    is Err(_),
  )

  // 2. Draft-07 cross-doc $ref: sibling keywords + $id ignored, $id:"#anchor", "$ref":"#" inside external doc,
  //    and non-keyword container like `subSchemas.json#/refToInteger`
  let root_d7 =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "type": "object",
    #|  "properties": {
    #|    "num": { "$ref": "http://localhost:1234/subSchemas.json#/refToInteger" },
    #|    "node": { "$ref": "http://localhost:1234/d7-node.json" },
    #|    "sib": { "$ref": "http://localhost:1234/d7-sib.json" }
    #|  },
    #|  "required": ["num", "node", "sib"]
    #|}
  let sub_schemas_d7 =
    #|{
    #|  "integer": { "type": "integer" },
    #|  "refToInteger": { "$ref": "#/integer" }
    #|}
  let d7_node =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "definitions": {
    #|    "leaf": { "$id": "#leafAnchor", "type": "boolean" }
    #|  },
    #|  "type": "object",
    #|  "properties": {
    #|    "flag": { "$ref": "#leafAnchor" },
    #|    "next": { "$ref": "#" }
    #|  },
    #|  "required": ["flag"]
    #|}
  let d7_sib =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$id": "http://localhost:1234/ignored-id.json",
    #|  "$ref": "http://localhost:1234/subSchemas.json#/integer",
    #|  "type": "string"
    #|}
  let res_map_d7 : Map[String, String] = Map([
    ("http://localhost:1234/subSchemas.json", sub_schemas_d7),
    ("http://localhost:1234/d7-node.json", d7_node),
    ("http://localhost:1234/d7-sib.json", d7_sib),
  ])
  let cue_d7 = match
    @codec.import_json_schema(root_d7, external_resources=res_map_d7) {
    Ok(s) => s
    Err(e) => fail("unexpected Draft-07 import error: \{e[0].message}")
  }
  let ok_d7 = "{\"num\":3,\"node\":{\"flag\":true,\"next\":{\"flag\":false}},\"sib\":7}"
  let bad_d7 = "{\"num\":3,\"node\":{\"flag\":true,\"next\":{\"flag\":123}},\"sib\":7}"
  assert_true(
    @codec.vet_json_with_config(cue_d7, ok_d7, js_cfg, def_name="#Schema")
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_with_config(cue_d7, bad_d7, js_cfg, def_name="#Schema")
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_d7,
      ok_d7,
      cfg,
      external_resources=res_map_d7,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_d7,
      bad_d7,
      cfg,
      external_resources=res_map_d7,
    )
    is Err(_),
  )

  // 3. Mixed dialect: Draft 2020-12 root referencing Draft-07 external doc (with Draft-07 $ref ignoring sibling)
  let root_mixed =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$ref": "http://localhost:1234/d7-sib.json",
    #|  "minimum": 5
    #|}
  let cue_mixed = match
    @codec.import_json_schema(root_mixed, external_resources=res_map_d7) {
    Ok(s) => s
    Err(e) => fail("unexpected mixed dialect import error: \{e[0].message}")
  }
  assert_true(
    @codec.vet_json_with_config(cue_mixed, "5", js_cfg, def_name="#Schema")
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_with_config(cue_mixed, "4", js_cfg, def_name="#Schema")
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_mixed,
      "5",
      cfg,
      external_resources=res_map_d7,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_mixed,
      "4",
      cfg,
      external_resources=res_map_d7,
    )
    is Err(_),
  )
}

///|
test "Wave 3 cross-document $dynamicRef (strict-tree, strict-extendible, allOf order, detached-dynamicref)" {
  let cfg = @eval.EvalConfig::default()

  // Adapted from JSON-Schema-Test-Suite@55719286 (`remotes/draft2020-12/tree.json`,
  // `tests/draft2020-12/dynamicRef.json` strict-tree/strict-extendible,
  // `remotes/draft2020-12/extendible-dynamic-ref.json`, and
  // `remotes/draft2020-12/detached-dynamicref.json`; Copyright (c) 2012 Julian
  // Berman, MIT; see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`).
  // 1. tree.json / strict-tree.json with unevaluatedProperties: false: direct vet passes & rejects, import fails closed
  let base_tree =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/tree.json",
    #|  "$dynamicAnchor": "node",
    #|  "type": "object",
    #|  "properties": {
    #|    "data": true,
    #|    "children": {
    #|      "type": "array",
    #|      "items": { "$dynamicRef": "#node" }
    #|    }
    #|  }
    #|}
  let strict_tree =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/strict-tree.json",
    #|  "$dynamicAnchor": "node",
    #|  "$ref": "http://localhost:1234/tree.json",
    #|  "unevaluatedProperties": false
    #|}
  let extended_tree =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/extended-strict-tree",
    #|  "$dynamicAnchor": "node",
    #|  "$ref": "http://localhost:1234/tree.json",
    #|  "properties": {
    #|    "tag": { "type": "string" }
    #|  },
    #|  "unevaluatedProperties": false
    #|}
  let strict_map : Map[String, String] = Map([
    ("http://localhost:1234/tree.json", base_tree),
    ("http://localhost:1234/strict-tree.json", strict_tree),
  ])
  // Direct evaluator MUST pass with `tag` in root and child, and reject unknown `extra`!
  let valid_tree = "{\"data\":1,\"tag\":\"root\",\"children\":[{\"data\":2,\"tag\":\"leaf\"}]}"
  let bad_tree = "{\"data\":1,\"tag\":\"root\",\"children\":[{\"data\":2,\"extra\":true}]}"
  assert_true(
    @codec.vet_json_schema_with_config(
      extended_tree,
      valid_tree,
      cfg,
      external_resources=strict_map,
    )
    is Ok(_),
  )
  match
    @codec.vet_json_schema_with_config(
      extended_tree,
      bad_tree,
      cfg,
      external_resources=strict_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, FieldNotAllowed)
    Ok(_) => fail("expected FieldNotAllowed on unevaluated property `extra`")
  }
  // strict-tree.json itself rejects any property beyond `data` and `children`
  let strict_ref_root = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"http://localhost:1234/strict-tree.json\"}"
  assert_true(
    @codec.vet_json_schema_with_config(
      strict_ref_root,
      "{\"data\":1,\"children\":[{\"data\":2}]}",
      cfg,
      external_resources=strict_map,
    )
    is Ok(_),
  )
  match
    @codec.vet_json_schema_with_config(
      strict_ref_root,
      "{\"data\":1,\"extra\":2}",
      cfg,
      external_resources=strict_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, FieldNotAllowed)
    Ok(_) => fail("expected FieldNotAllowed on strict-tree.json")
  }
  // import_json_schema MUST fail closed on unevaluatedProperties in referenced external doc
  match
    @codec.import_json_schema(strict_ref_root, external_resources=strict_map) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) =>
      fail("expected import_json_schema to fail closed on strict-tree.json")
  }

  // 2. strict-extendible + allOf order independence
  let strict_extendible =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/strict-extendible.json",
    #|  "$ref": "http://localhost:1234/extendible.json",
    #|  "$defs": {
    #|    "elements": {
    #|      "$dynamicAnchor": "elements",
    #|      "properties": { "a": { "type": "integer" } }
    #|    }
    #|  },
    #|  "unevaluatedProperties": false
    #|}
  let extendible =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/extendible.json",
    #|  "type": "object",
    #|  "$dynamicRef": "#elements",
    #|  "$defs": {
    #|    "elements": { "$dynamicAnchor": "elements" }
    #|  }
    #|}
  let ext_allof_1 =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/main",
    #|  "allOf": [
    #|    { "$ref": "http://localhost:1234/strict-extendible.json" },
    #|    { "$defs": { "el": { "$dynamicAnchor": "elements", "properties": { "b": { "type": "string" } } } } }
    #|  ]
    #|}
  let ext_allof_2 =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/main",
    #|  "allOf": [
    #|    { "$defs": { "el": { "$dynamicAnchor": "elements", "properties": { "b": { "type": "string" } } } } },
    #|    { "$ref": "http://localhost:1234/strict-extendible.json" }
    #|  ]
    #|}
  let ext_map : Map[String, String] = Map([
    ("http://localhost:1234/strict-extendible.json", strict_extendible),
    ("http://localhost:1234/extendible.json", extendible),
  ])
  for s in [ext_allof_1, ext_allof_2] {
    // Note: in `main`, `elements` overrides `strict-extendible`'s `elements`, so `"b"` is evaluated and `"a"` is NOT
    assert_true(
      @codec.vet_json_schema_with_config(
        s,
        "{\"b\":\"hi\"}",
        cfg,
        external_resources=ext_map,
      )
      is Ok(_),
    )
    assert_true(
      @codec.vet_json_schema_with_config(
        s,
        "{\"a\":1}",
        cfg,
        external_resources=ext_map,
      )
      is Err(_),
    )
  }

  // 3. detached-dynamicref.json (both static fallback and outer dynamic override)
  let detached_doc =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/detached-dynamicref.json",
    #|  "$defs": {
    #|    "foo": { "$dynamicAnchor": "detached", "type": "integer" }
    #|  }
    #|}
  let detached_map : Map[String, String] = Map([
    ("http://localhost:1234/detached-dynamicref.json", detached_doc),
  ])
  let schema_no_override =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$dynamicRef": "http://localhost:1234/detached-dynamicref.json#detached"
    #|}
  let schema_with_override =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/outer",
    #|  "$defs": {
    #|    "bar": { "$dynamicAnchor": "detached", "type": "string" }
    #|  },
    #|  "$dynamicRef": "http://localhost:1234/detached-dynamicref.json#detached"
    #|}
  let cue_no_ov = match
    @codec.import_json_schema(
      schema_no_override,
      external_resources=detached_map,
    ) {
    Ok(s) => s
    Err(e) => fail("unexpected error: \{e[0].message}")
  }
  let js_cfg = js_test_eval_config()
  match
    @codec.vet_json_with_config(cue_no_ov, "42", js_cfg, def_name="#Schema") {
    Ok(_) => ()
    Err(e) => fail("vet_json failed: \{e[0].message}\nCUE:\n\{cue_no_ov}")
  }
  assert_true(
    @codec.vet_json_with_config(
      cue_no_ov,
      "\"str\"",
      js_cfg,
      def_name="#Schema",
    )
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      schema_no_override,
      "42",
      cfg,
      external_resources=detached_map,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      schema_no_override,
      "\"str\"",
      cfg,
      external_resources=detached_map,
    )
    is Err(_),
  )

  let cue_with_ov = match
    @codec.import_json_schema(
      schema_with_override,
      external_resources=detached_map,
    ) {
    Ok(s) => s
    Err(e) => fail("unexpected error: \{e[0].message}")
  }
  match
    @codec.vet_json_with_config(
      cue_with_ov,
      "\"str\"",
      js_cfg,
      def_name="#Schema",
    ) {
    Ok(_) => ()
    Err(e) => fail("vet_json failed: \{e[0].message}\nCUE:\n\{cue_with_ov}")
  }
  assert_true(
    @codec.vet_json_with_config(cue_with_ov, "42", js_cfg, def_name="#Schema")
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      schema_with_override,
      "\"str\"",
      cfg,
      external_resources=detached_map,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      schema_with_override,
      "42",
      cfg,
      external_resources=detached_map,
    )
    is Err(_),
  )
}

///|
test "Wave 3 URI canonicalization: different-id, urn-id, nested relative base, embedded-wins, and stdlib collision" {
  let cfg = @eval.EvalConfig::default()

  // Adapted from JSON-Schema-Test-Suite@55719286 (`tests/draft2020-12/refRemote.json`,
  // `remotes/draft2020-12/different-id-ref-string.json`,
  // `remotes/draft2020-12/urn-ref-string.json`,
  // `remotes/draft2020-12/nested/foo-ref-string.json`,
  // `remotes/draft2020-12/nested/string.json`, and
  // `remotes/draft2020-12/nested-absolute-ref-to-string.json`).
  // The URN identifier `urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed` comes from
  // `tests/draft2020-12/ref.json`. Copyright (c) 2012 Julian Berman, MIT.
  // See `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`.
  let diff_id_doc =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/canonical-string.json",
    #|  "type": "string",
    #|  "minLength": 3
    #|}
  let urn_doc =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed",
    #|  "type": "integer",
    #|  "minimum": 1
    #|}
  let nested_abs_doc =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "inner": {
    #|      "$id": "http://localhost:1234/the-nested-id.json",
    #|      "type": "boolean"
    #|    }
    #|  },
    #|  "$ref": "http://localhost:1234/the-nested-id.json"
    #|}
  // No $id at root -> base stays retrieval URI `http://localhost:1234/nested/foo-ref-string.json`
  let nested_rel_doc =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "properties": {
    #|    "strings": { "$ref": "string.json" }
    #|  },
    #|  "required": ["strings"]
    #|}
  let nested_string_doc =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "string",
    #|  "minLength": 2
    #|}
  // Embedded $id in root MUST win over external_resources with the same URI
  let ext_overridden =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "number"
    #|}
  let root_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "emb": { "$id": "http://localhost:1234/emb.json", "type": "null" }
    #|  },
    #|  "type": "object",
    #|  "properties": {
    #|    "a": { "$ref": "http://localhost:1234/different-id-ref-string.json" },
    #|    "b": { "$ref": "http://localhost:1234/canonical-string.json" },
    #|    "c": { "$ref": "http://localhost:1234/urn-ref-string.json" },
    #|    "d": { "$ref": "urn:uuid:deadbeef-1234-ff00-00ff-4321feebdaed" },
    #|    "e": { "$ref": "http://localhost:1234/nested-absolute-ref-to-string.json" },
    #|    "f": { "$ref": "http://localhost:1234/nested/foo-ref-string.json" },
    #|    "g": { "$ref": "http://localhost:1234/emb.json" }
    #|  },
    #|  "required": ["a", "b", "c", "d", "e", "f", "g"]
    #|}
  let ext_map : Map[String, String] = Map([
    ("http://localhost:1234/different-id-ref-string.json#", diff_id_doc),
    ("http://localhost:1234/urn-ref-string.json", urn_doc),
    ("http://localhost:1234/nested-absolute-ref-to-string.json", nested_abs_doc),
    ("http://localhost:1234/nested/foo-ref-string.json", nested_rel_doc),
    ("http://localhost:1234/nested/string.json", nested_string_doc),
    ("http://localhost:1234/emb.json", ext_overridden),
  ])
  // `nested_rel_doc` introduces property `"strings"` alongside `minLength: 2` (which needs `strings.MinRunes(2)`!)
  let js_cfg = js_test_eval_config()
  let cue = match
    @codec.import_json_schema(root_schema, external_resources=ext_map) {
    Ok(s) => s
    Err(e) => fail("unexpected import error: \{e[0].message}")
  }
  if !cue.contains("std_strings_1 \"strings\"") {
    fail("expected std_strings_1 alias in CUE:\n\{cue}")
  }
  let ok_json = "{\"a\":\"abc\",\"b\":\"xyz\",\"c\":1,\"d\":2,\"e\":true,\"f\":{\"strings\":\"hi\"},\"g\":null}"
  let bad_json = "{\"a\":\"abc\",\"b\":\"xyz\",\"c\":1,\"d\":2,\"e\":true,\"f\":{\"strings\":\"hi\"},\"g\":123}"
  assert_true(
    @codec.vet_json_with_config(cue, ok_json, js_cfg, def_name="#Schema")
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_with_config(cue, bad_json, js_cfg, def_name="#Schema")
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_schema,
      ok_json,
      cfg,
      external_resources=ext_map,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      root_schema,
      bad_json,
      cfg,
      external_resources=ext_map,
    )
    is Err(_),
  )
}

///|
test "Wave 3 fail-closed security, unguarded cross-doc cycles, lazy catalog, and max_source_bytes" {
  let cfg = @eval.EvalConfig::default()

  // 1. Missing external URI and unmapped file:/// URI fail closed with InvalidArg
  for
    missing_ref in ["http://localhost:1234/missing.json", "file:///etc/passwd"] {
    let s = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"\{missing_ref}\"}"
    match @codec.import_json_schema(s) {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_true(
          errs[0].message.contains(
            "not in embedded resources or external_resources",
          ),
        )
      }
      Ok(_) => fail("expected InvalidArg for unmapped URI \{missing_ref}")
    }
    match @codec.vet_json_schema_with_config(s, "1", cfg) {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_true(
          errs[0].message.contains(
            "not in embedded resources or external_resources",
          ),
        )
      }
      Ok(_) => fail("expected InvalidArg for unmapped URI \{missing_ref}")
    }
  }

  // 2. Cross-document unguarded $ref cycle (including via unreferenced $defs) fails closed with CycleError
  let cyc_root =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "entry": { "$ref": "http://localhost:1234/cyc-a.json" }
    #|  },
    #|  "type": "string"
    #|}
  let cyc_a =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$ref": "http://localhost:1234/cyc-b.json"
    #|}
  let cyc_b =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$ref": "http://localhost:1234/cyc-a.json"
    #|}
  let cyc_map : Map[String, String] = Map([
    ("http://localhost:1234/cyc-a.json", cyc_a),
    ("http://localhost:1234/cyc-b.json", cyc_b),
  ])
  match @codec.import_json_schema(cyc_root, external_resources=cyc_map) {
    Err(errs) => assert_eq(errs[0].kind, CycleError)
    Ok(_) => fail("expected CycleError in import_json_schema")
  }
  match
    @codec.vet_json_schema_with_config(
      cyc_root,
      "\"ok\"",
      cfg,
      external_resources=cyc_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, CycleError)
    Ok(_) => fail("expected CycleError in vet_json_schema_with_config")
  }

  // 3. Lazy catalog: unused Draft-04, unused $vocabulary, unused invalid JSON, and huge unused entry MUST NOT fail!
  let valid_ext = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"integer\"}"
  let huge_unused = String::make(20000, ' ') + "{}"
  let lazy_map : Map[String, String] = Map([
    ("http://localhost:1234/ok.json", valid_ext),
    (
      "http://localhost:1234/d4.json", "{\"$schema\":\"http://json-schema.org/draft-04/schema#\"}",
    ),
    (
      "http://localhost:1234/vocab.json", "{\"$vocabulary\":{\"https://example.com/v\":true}}",
    ),
    ("http://localhost:1234/bad.json", "{not json"),
    ("http://localhost:1234/huge.json", huge_unused),
  ])
  let lazy_root = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"http://localhost:1234/ok.json\"}"
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 512,
  }
  let tight_cfg = @eval.EvalConfig::new(limits=tight_limits)
  assert_true(
    @codec.import_json_schema(
      lazy_root,
      limits=tight_limits,
      external_resources=lazy_map,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      lazy_root,
      "42",
      tight_cfg,
      external_resources=lazy_map,
    )
    is Ok(_),
  )

  // 4. max_source_bytes MUST account for root + loaded external docs (+ data for vet)
  let tighter_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 120,
  }
  let tighter_cfg = @eval.EvalConfig::new(limits=tighter_limits)
  match
    @codec.import_json_schema(
      lazy_root,
      limits=tighter_limits,
      external_resources=lazy_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) =>
      fail(
        "expected ResourceLimit when root + loaded external > max_source_bytes",
      )
  }
  match
    @codec.vet_json_schema_with_config(
      lazy_root,
      "42",
      tighter_cfg,
      external_resources=lazy_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) =>
      fail(
        "expected ResourceLimit in direct vet when total bytes > max_source_bytes",
      )
  }

  // 5. Cross-document unguarded $dynamicRef cycle fails closed with CycleError in both paths
  let dyncyc_root =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/dyncyc-root",
    #|  "$dynamicAnchor": "loop",
    #|  "$ref": "http://localhost:1234/dyncyc-ext.json"
    #|}
  let dyncyc_ext =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/dyncyc-ext.json",
    #|  "$dynamicRef": "#loop",
    #|  "$defs": {
    #|    "loop": { "$dynamicAnchor": "loop", "type": "string" }
    #|  }
    #|}
  let dyncyc_map : Map[String, String] = Map([
    ("http://localhost:1234/dyncyc-ext.json", dyncyc_ext),
  ])
  match @codec.import_json_schema(dyncyc_root, external_resources=dyncyc_map) {
    Err(errs) => assert_eq(errs[0].kind, CycleError)
    Ok(_) =>
      fail("expected CycleError on cross-doc unguarded $dynamicRef cycle")
  }
  match
    @codec.vet_json_schema_with_config(
      dyncyc_root,
      "\"ok\"",
      cfg,
      external_resources=dyncyc_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, CycleError)
    Ok(_) =>
      fail(
        "expected CycleError in vet_json_schema_with_config on cross-doc $dynamicRef cycle",
      )
  }

  // 6. Invalid external_resources key (non-empty fragment) fails closed with InvalidArg
  let bad_map : Map[String, String] = Map([
    ("http://localhost:1234/a.json#frag", "{}"),
  ])
  match
    @codec.import_json_schema(
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"string\"}",
      external_resources=bad_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg on external_resources key with fragment")
  }
  match
    @codec.vet_json_schema_with_config(
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"string\"}",
      "\"ok\"",
      cfg,
      external_resources=bad_map,
    ) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg on external_resources key with fragment")
  }
}

///|
test "Wave 4 offline built-in Draft-07 and Draft 2020-12 meta-schemas without external_resources" {
  let cfg = @eval.EvalConfig::default()

  // 1. Draft-07 definitions.json / ref.json G07 style (`http://` and `https://`)
  let d7_http =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$ref": "http://json-schema.org/draft-07/schema#"
    #|}
  let d7_https =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$ref": "https://json-schema.org/draft-07/schema#"
    #|}
  for s in [d7_http, d7_https] {
    match @codec.import_json_schema(s) {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), "properties.enum.uniqueItems")
        assert_true(errs[0].message.contains("numeric equality"))
      }
      Ok(_) =>
        fail(
          "Draft-07 meta-schema enum allows arbitrary numeric values; cannot port uniqueItems",
        )
    }
    assert_true(
      @codec.vet_json_schema_with_config(
        s, "{\"definitions\":{\"foo\":{\"type\":\"integer\"}}}", cfg,
      )
      is Ok(_),
    )
    assert_true(
      @codec.vet_json_schema_with_config(
        s, "{\"properties\":{\"a\":{\"type\":\"string\",\"minLength\":1}},\"required\":[\"a\"]}",
        cfg,
      )
      is Ok(_),
    )
    assert_true(
      @codec.vet_json_schema_with_config(
        s, "{\"definitions\":{\"foo\":{\"type\":1}}}", cfg,
      )
      is Err(_),
    )
    assert_true(
      @codec.vet_json_schema_with_config(s, "{\"minLength\":-1}", cfg) is Err(_),
    )
  }

  // Both http:// and https:// Draft-07 meta-schema refs in the same schema (both orders)
  let d7_both_1 =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "type": "object",
    #|  "properties": {
    #|    "s": {"$ref": "http://json-schema.org/draft-07/schema#"},
    #|    "n": {"$ref": "https://json-schema.org/draft-07/schema#/definitions/nonNegativeInteger"}
    #|  }
    #|}
  let d7_both_2 =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "type": "object",
    #|  "properties": {
    #|    "s": {"$ref": "https://json-schema.org/draft-07/schema#"},
    #|    "n": {"$ref": "http://json-schema.org/draft-07/schema#/definitions/nonNegativeInteger"}
    #|  }
    #|}
  for s in [d7_both_1, d7_both_2] {
    match @codec.import_json_schema(s) {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), "properties.enum.uniqueItems")
      }
      Ok(_) =>
        fail(
          "Draft-07 root meta-schema uniqueness is nonportable even with URI aliases",
        )
    }
    assert_true(
      @codec.vet_json_schema_with_config(
        s, "{\"s\":{\"type\":\"string\"},\"n\":0}", cfg,
      )
      is Ok(_),
    )
    assert_true(
      @codec.vet_json_schema_with_config(s, "{\"s\":{\"type\":1},\"n\":0}", cfg)
      is Err(_),
    )
    assert_true(
      @codec.vet_json_schema_with_config(
        s, "{\"s\":{\"type\":\"string\"},\"n\":-1}", cfg,
      )
      is Err(_),
    )
  }

  // 2. Draft 2020-12 defs.json / ref.json G06 style + all 9 official documents
  let d20_root =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$ref": "https://json-schema.org/draft/2020-12/schema"
    #|}
  match @codec.import_json_schema(d20_root) {
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].format_path(), "properties.type.anyOf.1.uniqueItems")
    }
    Ok(_) =>
      fail(
        "Draft 2020-12 root meta-schema uniqueness needs a reference-domain proof",
      )
  }
  assert_true(
    @codec.vet_json_schema_with_config(
      d20_root, "{\"$defs\":{\"foo\":{\"type\":\"integer\"}},\"properties\":{\"x\":{\"$ref\":\"#/$defs/foo\"}}}",
      cfg,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      d20_root, "{\"$defs\":{\"foo\":{\"type\":1}}}", cfg,
    )
    is Err(_),
  )
  // Official Draft-07 meta-schema enforces writeOnly boolean and enum minItems/uniqueItems
  let d7_root =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "$ref": "http://json-schema.org/draft-07/schema#"
    #|}
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_root, "{\"type\":\"string\",\"writeOnly\":true,\"enum\":[\"a\",\"b\"]}",
      cfg,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_root, "{\"writeOnly\":\"not-bool\"}", cfg,
    )
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(d7_root, "{\"enum\":[]}", cfg) is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(d7_root, "{\"enum\":[1,1]}", cfg)
    is Err(_),
  )

  assert_true(
    @codec.vet_json_schema_with_config(
      d20_root, "{\"properties\":{\"a\":{\"minLength\":-1}}}", cfg,
    )
    is Err(_),
  )

  // Every individual 2020-12 vocabulary meta-schema URI resolves offline
  for
    sub_uri in [
      "https://json-schema.org/draft/2020-12/meta/core", "https://json-schema.org/draft/2020-12/meta/applicator",
      "https://json-schema.org/draft/2020-12/meta/unevaluated", "https://json-schema.org/draft/2020-12/meta/validation",
      "https://json-schema.org/draft/2020-12/meta/meta-data", "https://json-schema.org/draft/2020-12/meta/format-annotation",
      "https://json-schema.org/draft/2020-12/meta/format-assertion", "https://json-schema.org/draft/2020-12/meta/content",
    ] {
    let sub_schema = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"\{sub_uri}\"}"
    match @codec.import_json_schema(sub_schema) {
      Ok(cue_src) => {
        assert_false(sub_uri.has_suffix("/validation"))
        assert_true(@syntax.parse_file(cue_src) is Ok(_))
      }
      Err(errs) => {
        // No change to offline lookup or direct validation. Only the
        // validation vocabulary's unresolved uniqueness domain is rejected.
        assert_true(sub_uri.has_suffix("/validation"))
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), "properties.type.anyOf.1.uniqueItems")
      }
    }
    assert_true(
      @codec.vet_json_schema_with_config(sub_schema, "{}", cfg) is Ok(_),
    )
  }

  // 3. Explicit caller external_resources override MUST win over built-in meta-schema
  let override_map : Map[String, String] = Map([
    (
      "https://json-schema.org/draft/2020-12/schema", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"string\"}",
    ),
    (
      "http://json-schema.org/draft-07/schema", "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"type\":\"integer\"}",
    ),
  ])
  assert_true(
    @codec.vet_json_schema_with_config(
      d20_root,
      "\"hello\"",
      cfg,
      external_resources=override_map,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      d20_root,
      "{}",
      cfg,
      external_resources=override_map,
    )
    is Err(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_http,
      "42",
      cfg,
      external_resources=override_map,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_http,
      "{}",
      cfg,
      external_resources=override_map,
    )
    is Err(_),
  )
  match @codec.import_json_schema(d20_root, external_resources=override_map) {
    Ok(cue_src) => {
      assert_true(@syntax.parse_file(cue_src) is Ok(_))
      assert_true(cue_src.contains("string"))
    }
    Err(errs) =>
      fail(
        "expected caller external_resources override import to succeed: \{errs[0].message}",
      )
  }
}

///|
test "Wave 4 Draft 2020-12 $vocabulary validation and fail-closed security checks" {
  let cfg = @eval.EvalConfig::default()

  // 1. Valid Draft 2020-12 $vocabulary object-of-booleans (non-asserting on data)
  let valid_vocab =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "urn:example:optional-vocab": false
    #|  },
    #|  "type": "string"
    #|}
  match @codec.import_json_schema(valid_vocab) {
    Ok(cue_src) => assert_true(@syntax.parse_file(cue_src) is Ok(_))
    Err(errs) => fail("valid $vocabulary import failed: \{errs[0].message}")
  }
  assert_true(
    @codec.vet_json_schema_with_config(valid_vocab, "\"ok\"", cfg) is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(valid_vocab, "123", cfg) is Err(_),
  )

  // 2. Invalid $vocabulary shapes & Draft-07 rejection -> InvalidArg
  let invalid_vocabs = [
    "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":[]}",
    "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":\"bad\"}",
    "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://example.com/v\":\"yes\"}}",
    "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://example.com/v\":1}}",
    "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"relative/vocab\":true}}",
    "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"\":true}}",
    "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"not a uri\":true}}",
  ]
  for s in invalid_vocabs {
    match @codec.import_json_schema(s) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg for invalid $vocabulary: \{s}")
    }
    match @codec.vet_json_schema_with_config(s, "\"ok\"", cfg) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg in vet for invalid $vocabulary: \{s}")
    }
  }

  let d7_vocab = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true}}"
  match @codec.import_json_schema(d7_vocab) {
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_true(
        errs[0].message.contains(
          "is a Draft 2020-12 keyword and is not supported in Draft-07",
        ),
      )
    }
    Ok(_) => fail("expected InvalidArg for $vocabulary in Draft-07")
  }
  match @codec.vet_json_schema_with_config(d7_vocab, "{}", cfg) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg in vet for $vocabulary in Draft-07")
  }

  // 3. Unknown custom $schema URI (e.g. vocabulary.json custom metaschema) stays fail-closed
  let custom_dialect = "{\"$schema\":\"http://localhost:1234/draft2020-12/metaschema-no-validation.json\",\"minimum\":5}"
  match @codec.import_json_schema(custom_dialect) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg for unknown custom $schema")
  }
  match @codec.vet_json_schema_with_config(custom_dialect, "1", cfg) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg in vet for unknown custom $schema")
  }

  // 4. Unmapped remote URI & unmapped file:/// URI stay fail-closed with InvalidArg
  for
    unmapped in [
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"https://example.com/unknown.json\"}",
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"http://localhost:1234/missing.json\"}",
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"file:///tmp/secret.json\"}",
    ] {
    match @codec.import_json_schema(unmapped) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg for unmapped URI: \{unmapped}")
    }
    match @codec.vet_json_schema_with_config(unmapped, "{}", cfg) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg in vet for unmapped URI: \{unmapped}")
    }
  }
}

///|
test "ECMA-262 /u Unicode property and control escapes across import and direct vet" {
  // 1. `pattern` with General Category, Script/sc, Cased_Letter, Assigned, ASCII, \cC/\cc, and [...]
  let p_letter = "{\"type\":\"string\",\"pattern\":\"^\\\\p{Letter}+$\"}"
  assert_both_accept(p_letter, "\"abcΑβγ\"")
  assert_both_reject(p_letter, "\"123\"")
  assert_both_reject(p_letter, "\"\"")

  let p_digit = "{\"type\":\"string\",\"pattern\":\"^\\\\p{digit}+$\"}"
  assert_both_accept(p_digit, "\"01239\"")
  assert_both_accept(p_digit, "\"٠١٢\"")
  assert_both_reject(p_digit, "\"abc\"")

  let p_gc_punct = "{\"type\":\"string\",\"pattern\":\"^\\\\p{gc=Punctuation}$\"}"
  assert_both_accept(p_gc_punct, "\"!\"")
  assert_both_accept(p_gc_punct, "\"—\"")
  assert_both_reject(p_gc_punct, "\"a\"")

  let p_sc_latin = "{\"type\":\"string\",\"pattern\":\"^\\\\p{Script=Latin}+$\"}"
  assert_both_accept(p_sc_latin, "\"Cafeé\"")
  assert_both_reject(p_sc_latin, "\"αβγ\"")

  let p_sc_grek = "{\"type\":\"string\",\"pattern\":\"^\\\\p{sc=Grek}+$\"}"
  assert_both_accept(p_sc_grek, "\"Αβγ\"")
  assert_both_reject(p_sc_grek, "\"abc\"")

  let p_cased = "{\"type\":\"string\",\"pattern\":\"^\\\\p{Cased_Letter}+$\"}"
  assert_both_accept(p_cased, "\"Aaǅ\"")
  assert_both_reject(p_cased, "\"中\"")
  assert_both_reject(p_cased, "\"1\"")

  let p_not_lc = "{\"type\":\"string\",\"pattern\":\"^\\\\P{LC}$\"}"
  assert_both_accept(p_not_lc, "\"中\"")
  assert_both_accept(p_not_lc, "\"1\"")
  assert_both_reject(p_not_lc, "\"a\"")
  assert_both_reject(p_not_lc, "\"A\"")

  let p_assigned = "{\"type\":\"string\",\"pattern\":\"^\\\\p{Assigned}$\"}"
  assert_both_accept(p_assigned, "\"a\"")
  assert_both_accept(p_assigned, "\"中\"")
  assert_both_reject(p_assigned, "\"\\uffff\"")

  let p_unassigned = "{\"type\":\"string\",\"pattern\":\"^\\\\P{Assigned}$\"}"
  assert_both_accept(p_unassigned, "\"\\uffff\"")
  assert_both_reject(p_unassigned, "\"a\"")

  let p_not_ascii = "{\"type\":\"string\",\"pattern\":\"^\\\\P{ASCII}$\"}"
  assert_both_accept(p_not_ascii, "\"é\"")
  assert_both_reject(p_not_ascii, "\"a\"")

  let p_ctrl = "{\"type\":\"string\",\"pattern\":\"^\\\\cC\\\\cc$\"}"
  assert_both_accept(p_ctrl, "\"\\u0003\\u0003\"")
  assert_both_reject(p_ctrl, "\"cc\"")

  // 2. Character classes containing ECMA-262 /u escapes
  let p_class_props = "{\"type\":\"string\",\"pattern\":\"^[\\\\p{Letter}\\\\p{digit}_]+$\"}"
  assert_both_accept(p_class_props, "\"abc_123_α\"")
  assert_both_reject(p_class_props, "\"a-b\"")

  let p_class_lc = "{\"type\":\"string\",\"pattern\":\"^[^\\\\p{Cased_Letter}]$\"}"
  assert_both_accept(p_class_lc, "\"1\"")
  assert_both_accept(p_class_lc, "\"中\"")
  assert_both_reject(p_class_lc, "\"a\"")

  let p_class_ctrl = "{\"type\":\"string\",\"pattern\":\"^[\\\\cA-\\\\cZ]$\"}"
  assert_both_accept(p_class_ctrl, "\"\\u0001\"")
  assert_both_accept(p_class_ctrl, "\"\\u001a\"")
  assert_both_reject(p_class_ctrl, "\" \"")

  let p_class_dash = "{\"type\":\"string\",\"pattern\":\"^[\\\\p{digit}-]+$\"}"
  assert_both_accept(p_class_dash, "\"1-2\"")
  assert_both_reject(p_class_dash, "\"a\"")

  // 3. `patternProperties` using ECMA-262 /u escapes
  let s_pat_props =
    #|{
    #|  "type": "object",
    #|  "patternProperties": {
    #|    "^\\p{Script=Latin}+$": { "type": "integer" },
    #|    "^\\p{sc=Grek}+$": { "type": "string" },
    #|    "^[\\cA\\p{digit}]$": { "type": "boolean" }
    #|  },
    #|  "additionalProperties": false
    #|}
  assert_both_accept(
    s_pat_props, "{\"abc\": 1, \"αβ\": \"ok\", \"\\u0001\": true, \"7\": false}",
  )
  assert_both_reject(s_pat_props, "{\"abc\": \"not_int\"}")
  assert_both_reject(s_pat_props, "{\"αβ\": 42}")
  assert_both_reject(s_pat_props, "{\"\\u0001\": 1}")
  assert_both_reject(s_pat_props, "{\"!\": 1}")

  // 3b. Mixed-key `patternProperties` (open object, non-matching digit keys allow string)
  for
    dialect in [
      "https://json-schema.org/draft/2020-12/schema", "http://json-schema.org/draft-07/schema#",
    ] {
    let s_mixed = "{\"$schema\":\"\{dialect}\",\"type\":\"object\",\"patternProperties\":{\"^\\\\p{Letter}+$\":{\"type\":\"integer\"}}}"
    assert_both_accept(
      s_mixed, "{\"αβ\": 1, \"café\": 2, \"123\": \"hello\"}",
    )
    assert_both_accept(s_mixed, "{\"123\": \"hello\"}")
    assert_both_reject(s_mixed, "{\"αβ\": \"bad\", \"123\": \"hello\"}")
    assert_both_reject(s_mixed, "{\"foo\": \"bad\", \"123\": \"hello\"}")
  }

  // 4. Invalid ECMA-262 /u escapes fail closed with InvalidArg on both import and direct vet
  let cfg = @eval.EvalConfig::default()
  let invalid_patterns = [
    "\\\\p{^L}", "\\\\pL", "\\\\p", "\\\\p{}", "\\\\p{L", "\\\\p{Latin}", "\\\\p{Grek}",
    "\\\\p{letter}", "\\\\p{Digit}", "\\\\p{Emoji}", "\\\\p{scx=Latn}", "\\\\p{Script_Extensions=Latin}",
    "\\\\p{gc=ASCII}", "\\\\p{gc=Assigned}", "\\\\p{gc=L=M}", "\\\\c", "\\\\c1",
    "\\\\c_", "[\\\\c_]", "[\\\\p{L}-a]", "[a-\\\\p{L}]", "[\\\\p{L}--a]", "[a\\\\P{LC}]",
  ]
  for pat in invalid_patterns {
    let s1 = "{\"type\":\"string\",\"pattern\":\"\{pat}\"}"
    match @codec.import_json_schema(s1) {
      Ok(cue) =>
        fail("expected InvalidArg on import for `\{pat}`, got:\n\{cue}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, ["pattern"])
      }
    }
    match @codec.vet_json_schema_with_config(s1, "\"x\"", cfg) {
      Ok(_) => fail("expected InvalidArg on direct vet for `\{pat}`")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, ["pattern"])
      }
    }
    let s_pp = "{\"type\":\"object\",\"patternProperties\":{\"" +
      pat +
      "\":{\"type\":\"string\"}}}"
    match @codec.import_json_schema(s_pp) {
      Ok(cue) =>
        fail(
          "expected InvalidArg on patternProperties import for `\{pat}`, got:\n\{cue}",
        )
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path[0], "patternProperties")
      }
    }
    match @codec.vet_json_schema_with_config(s_pp, "{}", cfg) {
      Ok(_) =>
        fail("expected InvalidArg on patternProperties direct vet for `\{pat}`")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path[0], "patternProperties")
      }
    }
  }

  // 5. Export path remains strict: \p, \P stay rejected on export_json_schema
  for
    src in [
      "#S: { a: =~\"\\\\p{Greek}\" }", "#S: { a: =~\"\\\\P{ASCII}\" }", "#S: { a: =~\"[\\\\p{L}]\" }",
      "#S: { a: =~\"\\\\P{Cn}\" }",
    ] {
    match @codec.export_json_schema_with_config(src, cfg, def_name="#S") {
      Ok(j) => fail("expected InvalidArg on export for `\{src}`, got \{j}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].path, ["a"])
      }
    }
  }
}

///|
test "Wave 6 JSON Schema Draft 2020-12 content keywords: default annotation mode, opt-in assert_content, Draft-07, and fail-closed import" {
  let cfg = @eval.EvalConfig::default()

  // 1. Default annotation mode (assert_content=false):
  //    Draft 2020-12 accepts invalid JSON, invalid base64, contentSchema mismatches, and non-strings
  let s_all_2020 =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "contentEncoding": "base64",
    #|  "contentMediaType": "application/json",
    #|  "contentSchema": {
    #|    "type": "object",
    #|    "required": ["foo"],
    #|    "properties": { "foo": { "type": "string" } }
    #|  }
    #|}
  for
    inst in [
      "\"!not-base64!\"", "\"e30=\"", "\"eyJmb28iOjEyM30=\"", "100", "null", "{}",
    ] {
    assert_true(
      @codec.vet_json_schema_with_config(s_all_2020, inst, cfg) is Ok(_),
    )
  }
  // Arbitrary encoding/media-type strings are valid annotations in default mode
  let s_custom_ann = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"contentEncoding\":\"quoted-printable\",\"contentMediaType\":\"text/plain\"}"
  assert_true(
    @codec.vet_json_schema_with_config(s_custom_ann, "\"anything\"", cfg)
    is Ok(_),
  )

  // 2. Upfront validation of content* keywords (even when instance is non-string or unused)
  for
    bad_shape in [
      "{\"contentEncoding\":123}", "{\"contentMediaType\":true}", "{\"contentSchema\":123}",
      "{\"contentSchema\":{\"minLength\":-1}}", "{\"contentSchema\":{\"pattern\":\"[unclosed\"}}",
      "{\"contentSchema\":{\"$ref\":\"#/$defs/missing\"}}", "{\"$defs\":{\"unused\":{\"contentSchema\":{\"type\":\"bogus\"}}},\"type\":\"integer\"}",
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contentSchema\":{\"type\":\"string\"}}",
    ] {
    match @codec.vet_json_schema_with_config(bad_shape, "100", cfg) {
      Ok(_) => fail("expected InvalidArg for \{bad_shape}")
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    }
    match
      @codec.vet_json_schema_with_config(
        bad_shape,
        "100",
        cfg,
        assert_content=true,
      ) {
      Ok(_) =>
        fail("expected InvalidArg (assert_content=true) for \{bad_shape}")
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    }
  }
  // Duplicate $anchor inside contentSchema caught upfront
  let dup_anchor_cs =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "contentMediaType": "application/json",
    #|  "contentSchema": { "$id": "https://example.com/sub.json", "$anchor": "a", "type": "object" },
    #|  "$defs": { "other": { "$id": "https://example.com/sub.json", "$anchor": "a" } }
    #|}
  match @codec.vet_json_schema_with_config(dup_anchor_cs, "100", cfg) {
    Ok(_) =>
      fail("expected InvalidArg for duplicate $id/$anchor inside contentSchema")
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
  // Unsupported encoding / media type fails upfront in assert_content=true even on non-strings
  for
    bad_assert_meta in [
      "{\"contentEncoding\":\"quoted-printable\"}", "{\"contentMediaType\":\"text/plain\"}",
      "{\"contentMediaType\":\"application/json; charset=latin1\"}", "{\"contentMediaType\":\"application/+json\"}",
      "{\"contentMediaType\":\"application/json; \"}",
    ] {
    match
      @codec.vet_json_schema_with_config(
        bad_assert_meta,
        "100",
        cfg,
        assert_content=true,
      ) {
      Ok(_) =>
        fail(
          "expected InvalidArg in assert_content=true for \{bad_assert_meta}",
        )
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    }
  }

  // 3. Opt-in assert_content=true: base64, base64url, 7bit, UTF-8, JSON, +json, contentSchema
  // 3a. base64 binary (without contentMediaType) allows arbitrary binary bytes, checks strict padding & pad bits
  let s_b64 = "{\"contentEncoding\":\"BASE64\"}"
  assert_true(
    @codec.vet_json_schema_with_config(
      s_b64,
      "\"/+8=\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  ) // [0xFF, 0xEF] non-UTF8 binary OK!
  assert_true(
    @codec.vet_json_schema_with_config(s_b64, "\"\"", cfg, assert_content=true)
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      s_b64,
      "\"Zg==\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(s_b64, "100", cfg, assert_content=true)
    is Ok(_),
  ) // non-string ignored
  for
    bad_b64 in [
      "\"!not!\"", "\"Zg\"", "\"Zh==\"", "\"Zm9=\"", "\"ab cd\"", "\"Zg=a\"", "\"-_==\"",
    ] {
    match
      @codec.vet_json_schema_with_config(
        s_b64,
        bad_b64,
        cfg,
        assert_content=true,
      ) {
      Ok(_) => fail("expected ValueConflict on bad base64 \{bad_b64}")
      Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    }
  }

  // 3b. base64url (unpadded and padded, rejects + and /, checks pad bits)
  let s_b64url = "{\"contentEncoding\":\"base64url\"}"
  for ok_u in ["\"\"", "\"Zg\"", "\"Zg==\"", "\"Zm8\"", "\"Zm8=\"", "\"_-8\""] {
    assert_true(
      @codec.vet_json_schema_with_config(
        s_b64url,
        ok_u,
        cfg,
        assert_content=true,
      )
      is Ok(_),
    )
  }
  for bad_u in ["\"Z\"", "\"Zg=\"", "\"Zh\"", "\"+/==\"", "\"Zm9\""] {
    match
      @codec.vet_json_schema_with_config(
        s_b64url,
        bad_u,
        cfg,
        assert_content=true,
      ) {
      Ok(_) => fail("expected ValueConflict on bad base64url \{bad_u}")
      Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    }
  }

  // 3c. 7bit ASCII
  let s_7bit = "{\"contentEncoding\":\"7bit\"}"
  assert_true(
    @codec.vet_json_schema_with_config(
      s_7bit,
      "\"hello ASCII!\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  match
    @codec.vet_json_schema_with_config(
      s_7bit,
      "\"héllo\"",
      cfg,
      assert_content=true,
    ) {
    Ok(_) => fail("expected ValueConflict on non-7bit string")
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
  }

  // 3d. base64 + JSON checks UTF-8 validity and JSON parsing
  let s_b64_json = "{\"contentEncoding\":\"base64\",\"contentMediaType\":\"application/problem+json; charset=utf-8\"}"
  // {"foo":"bar"} -> eyJmb28iOiJiYXIifQ==
  assert_true(
    @codec.vet_json_schema_with_config(
      s_b64_json,
      "\"eyJmb28iOiJiYXIifQ==\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  // Valid base64 but invalid UTF-8 bytes (/+8= -> [0xFF, 0xEF])
  match
    @codec.vet_json_schema_with_config(
      s_b64_json,
      "\"/+8=\"",
      cfg,
      assert_content=true,
    ) {
    Ok(_) => fail("expected ValueConflict on invalid UTF-8 in JSON base64")
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
  }
  // Valid base64 & UTF-8 ("aGVsbG8=" -> "hello") but invalid JSON
  match
    @codec.vet_json_schema_with_config(
      s_b64_json,
      "\"aGVsbG8=\"",
      cfg,
      assert_content=true,
    ) {
    Ok(_) => fail("expected ValueConflict on non-JSON UTF-8 in JSON base64")
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
  }

  // 3e. Full pipeline with contentSchema
  // {"foo":"bar"} -> eyJmb28iOiJiYXIifQ==
  assert_true(
    @codec.vet_json_schema_with_config(
      s_all_2020,
      "\"eyJmb28iOiJiYXIifQ==\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  // {"foo":123} -> eyJmb28iOjEyM30= (fails contentSchema foo: string)
  match
    @codec.vet_json_schema_with_config(
      s_all_2020,
      "\"eyJmb28iOjEyM30=\"",
      cfg,
      assert_content=true,
    ) {
    Ok(_) => fail("expected contentSchema rejection for foo=123")
    Err(errs) => assert_eq(errs[0].kind, TypeConflict)
  }
  // {} -> e30= (fails contentSchema required foo)
  match
    @codec.vet_json_schema_with_config(
      s_all_2020,
      "\"e30=\"",
      cfg,
      assert_content=true,
    ) {
    Ok(_) => fail("expected contentSchema rejection for missing foo")
    Err(errs) => assert_eq(errs[0].kind, MissingRequired)
  }

  // 3f. contentSchema WITHOUT contentMediaType MUST be ignored per Draft 2020-12 §8.5
  let s_cs_no_mt = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"contentSchema\":{\"type\":\"integer\"}}"
  assert_true(
    @codec.vet_json_schema_with_config(
      s_cs_no_mt,
      "\"not-even-json\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  let s_enc_cs_no_mt = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"contentEncoding\":\"base64\",\"contentSchema\":{\"type\":\"integer\"}}"
  // "aGVsbG8=" is valid base64 for "hello", would fail integer if contentSchema were run
  assert_true(
    @codec.vet_json_schema_with_config(
      s_enc_cs_no_mt,
      "\"aGVsbG8=\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )

  // 3g. Recursive JSON-in-JSON via contentSchema: {"$ref": "#"}
  let s_rec_json =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "anyOf": [
    #|    { "type": "integer", "minimum": 1 },
    #|    {
    #|      "type": "string",
    #|      "contentMediaType": "application/json",
    #|      "contentSchema": { "$ref": "#" }
    #|    }
    #|  ]
    #|}
  assert_true(
    @codec.vet_json_schema_with_config(
      s_rec_json,
      "\"\\\"42\\\"\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  match
    @codec.vet_json_schema_with_config(
      s_rec_json,
      "\"\\\"0\\\"\"",
      cfg,
      assert_content=true,
    ) {
    Ok(_) =>
      fail("expected recursive contentSchema rejection for 0 < minimum 1")
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
  }

  // 4. Draft-07 behavior: default fails closed on contentEncoding/contentMediaType; assert_content=true opts in
  let d7_b64_json = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contentEncoding\":\"base64\",\"contentMediaType\":\"application/json\"}"
  match @codec.vet_json_schema_with_config(d7_b64_json, "\"e30=\"", cfg) {
    Ok(_) => fail("expected Draft-07 contentEncoding to fail closed by default")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_true(errs[0].message.contains("unsupported JSON Schema keyword"))
    }
  }
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_b64_json,
      "\"e30=\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  match
    @codec.vet_json_schema_with_config(
      d7_b64_json,
      "\"!bad!\"",
      cfg,
      assert_content=true,
    ) {
    Ok(_) =>
      fail(
        "expected Draft-07 invalid base64 rejection when assert_content=true",
      )
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
  }

  // 5. import_json_schema fails closed across Draft 2020-12, Draft-07, and cross-doc $ref
  for kw in ["contentEncoding", "contentMediaType", "contentSchema"] {
    match @codec.import_json_schema("{\"\{kw}\":\"base64\"}") {
      Ok(_) =>
        fail("expected import_json_schema to fail on Draft 2020-12 \{kw}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_true(errs[0].message.contains("lossless static CUE AST"))
        assert_true(errs[0].message.contains("--content-assertion"))
      }
    }
  }
  for kw in ["contentEncoding", "contentMediaType"] {
    match
      @codec.import_json_schema(
        "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"\{kw}\":\"base64\"}",
      ) {
      Ok(_) => fail("expected import_json_schema to fail on Draft-07 \{kw}")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_true(errs[0].message.contains("lossless static CUE AST"))
        assert_true(errs[0].message.contains("assert_content=true"))
      }
    }
  }
  match
    @codec.import_json_schema(
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contentSchema\":true}",
    ) {
    Ok(_) =>
      fail("expected import_json_schema to fail on Draft-07 contentSchema")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_true(errs[0].message.contains("Draft 2020-12 keyword"))
    }
  }
  let ext_res : Map[String, String] = Map([
    (
      "https://example.com/ext.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"string\",\"contentMediaType\":\"application/json\"}",
    ),
  ])
  match
    @codec.import_json_schema(
      "{\"$ref\":\"https://example.com/ext.json\"}",
      external_resources=ext_res,
    ) {
    Ok(_) =>
      fail("expected import_json_schema to fail on cross-doc contentMediaType")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_true(errs[0].message.contains("lossless static CUE AST"))
    }
  }
}

///|
test "Wave 7 custom $schema and $vocabulary execution across Direct Validation and Lossless CUE Import" {
  let cfg = @eval.EvalConfig::default()
  let js_cfg = js_test_eval_config()

  fn assert_both_ext_accept(
    schema : String,
    instance : String,
    ext : Map[String, String],
  ) -> Unit raise {
    let cue = match @codec.import_json_schema(schema, external_resources=ext) {
      Ok(s) => s
      Err(errs) =>
        fail(
          "import_json_schema failed: \{format_errs(errs)}\nschema:\{schema}",
        )
    }
    match
      @codec.vet_json_with_config(cue, instance, js_cfg, def_name="#Schema") {
      Ok(_) => ()
      Err(errs) =>
        fail(
          "imported CUE rejected valid instance \{instance}: \{format_errs(errs)}\nCUE:\n\{cue}",
        )
    }
    match
      @codec.vet_json_schema_with_config(
        schema,
        instance,
        cfg,
        external_resources=ext,
      ) {
      Ok(_) => ()
      Err(errs) =>
        fail(
          "direct vet rejected valid instance \{instance}: \{format_errs(errs)}",
        )
    }
  }

  fn assert_both_ext_reject(
    schema : String,
    instance : String,
    ext : Map[String, String],
  ) -> Unit raise {
    let cue = match @codec.import_json_schema(schema, external_resources=ext) {
      Ok(s) => s
      Err(errs) =>
        fail(
          "import_json_schema failed: \{format_errs(errs)}\nschema:\{schema}",
        )
    }
    match
      @codec.vet_json_with_config(cue, instance, js_cfg, def_name="#Schema") {
      Ok(_) =>
        fail("imported CUE unexpectedly accepted \{instance}\nCUE:\n\{cue}")
      Err(_) => ()
    }
    match
      @codec.vet_json_schema_with_config(
        schema,
        instance,
        cfg,
        external_resources=ext,
      ) {
      Ok(_) => fail("direct vet unexpectedly accepted \{instance}")
      Err(_) => ()
    }
  }

  // Third-Party Test Fixtures Notice (`SPDX-License-Identifier: MIT`):
  // The `metaschema_no_validation`, `metaschema_optional_vocab`, and `s_no_val`
  // fixtures below are adapted from the JSON Schema Test Suite
  // (`https://github.com/json-schema-org/JSON-Schema-Test-Suite`, pinned commit
  // `55719286`: `tests/draft2020-12/vocabulary.json`,
  // `remotes/draft2020-12/metaschema-no-validation.json`, and
  // `remotes/draft2020-12/metaschema-optional-vocabulary.json`).
  // Copyright (c) 2012 Julian Berman. Licensed under the MIT License; see
  // `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`.
  //
  // 1. Draft 2020-12 vocabulary.json G0: metaschema-no-validation.json
  let metaschema_no_validation =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/metaschema-no-validation.json",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/applicator": true
    #|  },
    #|  "$dynamicAnchor": "meta",
    #|  "allOf": [
    #|    { "$ref": "https://json-schema.org/draft/2020-12/meta/core" },
    #|    { "$ref": "https://json-schema.org/draft/2020-12/meta/applicator" }
    #|  ]
    #|}
  let metaschema_optional_vocab =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/metaschema-optional-vocabulary.json",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/validation": true,
    #|    "http://localhost:1234/draft/2020-12/vocab/custom": false
    #|  }
    #|}
  let chained_no_val =
    #|{
    #|  "$schema": "http://localhost:1234/draft2020-12/metaschema-no-validation.json"
    #|}
  let no_uneval_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/applicator": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/validation": true
    #|  }
    #|}
  let val_false_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/applicator": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/validation": false
    #|  }
    #|}
  let core_only_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true
    #|  }
    #|}
  let ext_map : Map[String, String] = Map([
    (
      "http://localhost:1234/draft2020-12/metaschema-no-validation.json", metaschema_no_validation,
    ),
    (
      "http://localhost:1234/draft2020-12/metaschema-optional-vocabulary.json", metaschema_optional_vocab,
    ),
    ("https://example.com/chained-no-val.json", chained_no_val),
    ("https://example.com/no-uneval.json", no_uneval_meta),
    ("https://example.com/val-false.json", val_false_meta),
    ("https://example.com/core-only.json", core_only_meta),
  ])

  let s_no_val =
    #|{
    #|  "$schema": "http://localhost:1234/draft2020-12/metaschema-no-validation.json",
    #|  "properties": {
    #|    "badProperty": false,
    #|    "numberProperty": {
    #|      "minimum": 10
    #|    }
    #|  }
    #|}
  assert_both_ext_accept(s_no_val, "{\"numberProperty\": 20}", ext_map)
  assert_both_ext_accept(s_no_val, "{\"numberProperty\": 5}", ext_map)
  assert_both_ext_reject(s_no_val, "{\"badProperty\": \"foo\"}", ext_map)

  // Validation keywords with non-standard/malformed shapes + minContains ignored when validation=false
  let s_no_val_contains =
    #|{
    #|  "$schema": "http://localhost:1234/draft2020-12/metaschema-no-validation.json",
    #|  "minimum": "not-a-number",
    #|  "contains": { "properties": { "ok": true }, "additionalProperties": false },
    #|  "minContains": 5
    #|}
  assert_both_ext_accept(s_no_val_contains, "[{\"ok\": 1}]", ext_map)
  assert_both_ext_reject(s_no_val_contains, "[{\"bad\": 1}]", ext_map)

  // 2. Draft 2020-12 vocabulary.json G1: metaschema-optional-vocabulary.json
  let s_opt_vocab =
    #|{
    #|  "$schema": "http://localhost:1234/draft2020-12/metaschema-optional-vocabulary.json",
    #|  "type": "number"
    #|}
  assert_both_ext_accept(s_opt_vocab, "1", ext_map)
  assert_both_ext_reject(s_opt_vocab, "\"foo\"", ext_map)

  // 3. Chained custom $schema & disabled unevaluated/content/meta-data/format-annotation/applicator
  let s_chained =
    #|{
    #|  "$schema": "https://example.com/chained-no-val.json",
    #|  "properties": {
    #|    "bad": false,
    #|    "num": { "minimum": 100 }
    #|  }
    #|}
  assert_both_ext_accept(s_chained, "{\"num\": 1}", ext_map)
  assert_both_ext_reject(s_chained, "{\"bad\": 1}", ext_map)

  // Omitting vocab/unevaluated ignores unevaluatedProperties even in lossless CUE import
  let s_no_uneval =
    #|{
    #|  "$schema": "https://example.com/no-uneval.json",
    #|  "type": "object",
    #|  "properties": { "a": { "type": "integer" } },
    #|  "unevaluatedProperties": false,
    #|  "unevaluatedItems": false
    #|}
  assert_both_ext_accept(s_no_uneval, "{\"a\": 1, \"extra\": \"ok\"}", ext_map)
  assert_both_ext_reject(s_no_uneval, "{\"a\": \"bad\"}", ext_map)

  // Core §8.1.2: "vocab/validation": false still enables validation because it is present
  let s_val_false =
    #|{
    #|  "$schema": "https://example.com/val-false.json",
    #|  "type": "integer",
    #|  "minimum": 10
    #|}
  assert_both_ext_accept(s_val_false, "10", ext_map)
  assert_both_ext_reject(s_val_false, "9", ext_map)
  assert_both_ext_reject(s_val_false, "\"10\"", ext_map)

  // core-only disables validation, applicator, unevaluated, meta-data, format-annotation, content
  let s_core_only =
    #|{
    #|  "$schema": "https://example.com/core-only.json",
    #|  "$defs": { "Exact": { "$schema": "https://json-schema.org/draft/2020-12/schema", "type": "integer" } },
    #|  "$ref": "#/$defs/Exact",
    #|  "type": "string",
    #|  "properties": { "x": false },
    #|  "title": 123,
    #|  "format": 456,
    #|  "contentEncoding": "base64",
    #|  "unevaluatedProperties": false
    #|}
  assert_both_ext_accept(s_core_only, "42", ext_map)
  assert_both_ext_reject(s_core_only, "\"not-int\"", ext_map)

  // meta-data: false omits title/description doc comments from CUE output
  let cue_core_only = match
    @codec.import_json_schema(
      "{\"$schema\":\"https://example.com/core-only.json\",\"title\":\"HiddenTitle\",\"description\":\"HiddenDesc\"}",
      external_resources=ext_map,
    ) {
    Ok(s) => s
    Err(errs) => fail("unexpected error: \{format_errs(errs)}")
  }
  assert_false(cue_core_only.contains("HiddenTitle"))
  assert_false(cue_core_only.contains("HiddenDesc"))

  // 4. Fail-closed checks in BOTH import_json_schema and vet_json_schema_with_config
  let bad_ext : Map[String, String] = Map([
    (
      "https://example.com/req-unknown.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://example.com/custom\":true}}",
    ),
    (
      "https://example.com/core-false.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":false}}",
    ),
    (
      "https://example.com/core-missing.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/validation\":true}}",
    ),
    (
      "https://example.com/fmt-true.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":true}}",
    ),
    (
      "https://example.com/fmt-false.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":false}}",
    ),
    (
      "https://example.com/non-bool-vocab.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":\"yes\"}}",
    ),
    (
      "https://example.com/cyc-1.json", "{\"$schema\":\"https://example.com/cyc-2.json\"}",
    ),
    (
      "https://example.com/cyc-2.json", "{\"$schema\":\"https://example.com/cyc-1.json\"}",
    ),
    (
      "http://localhost:1234/draft2020-12/metaschema-no-validation.json", metaschema_no_validation,
    ),
  ])

  for
    bad_schema in [
      "{\"$schema\":\"https://example.com/unmapped.json\"}", "{\"$schema\":\"file:///etc/passwd\"}",
      "{\"$schema\":\"https://example.com/req-unknown.json\"}", "{\"$schema\":\"https://example.com/core-false.json\"}",
      "{\"$schema\":\"https://example.com/core-missing.json\"}", "{\"$schema\":\"https://example.com/non-bool-vocab.json\"}",
      "{\"$schema\":\"http://localhost:1234/draft2020-12/metaschema-no-validation.json\",\"fooBar\":1}",
      "{\"$schema\":\"http://localhost:1234/draft2020-12/metaschema-no-validation.json\",\"dependencies\":{}}",
      "{\"$schema\":\"http://localhost:1234/draft2020-12/metaschema-no-validation.json\",\"additionalItems\":false}",
    ] {
    match @codec.import_json_schema(bad_schema, external_resources=bad_ext) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg on import for: \{bad_schema}")
    }
    match
      @codec.vet_json_schema_with_config(
        bad_schema,
        "{}",
        cfg,
        external_resources=bad_ext,
      ) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg on vet for: \{bad_schema}")
    }
  }

  let cyc_schema = "{\"$schema\":\"https://example.com/cyc-1.json\"}"
  match @codec.import_json_schema(cyc_schema, external_resources=bad_ext) {
    Err(errs) => assert_eq(errs[0].kind, CycleError)
    Ok(_) => fail("expected CycleError on import for cyclic $schema")
  }
  match
    @codec.vet_json_schema_with_config(
      cyc_schema,
      "{}",
      cfg,
      external_resources=bad_ext,
    ) {
    Err(errs) => assert_eq(errs[0].kind, CycleError)
    Ok(_) => fail("expected CycleError on vet for cyclic $schema")
  }
}

///|
test "Wave 8 vocab/format-assertion, assert_format opt-in, Draft-07 vs 2020-12, and IDNA fail-closed" {
  let cfg = @eval.EvalConfig::new()
  let ext_fmt : Map[String, String] = Map([
    (
      "https://example.com/fmt-true.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":true}}",
    ),
    (
      "https://example.com/fmt-false.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":false}}",
    ),
    (
      "https://example.com/core-only.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true}}",
    ),
  ])

  // 1. Core §8.1.2: vocab/format-assertion (true OR false) enforces format WITHOUT assert_format=true,
  //    even when vocab/validation is omitted!
  for
    meta_uri in [
      "https://example.com/fmt-true.json", "https://example.com/fmt-false.json",
    ] {
    let s_date = "{\"$schema\":\"\{meta_uri}\",\"format\":\"date\"}"
    assert_true(
      @codec.vet_json_schema_with_config(
        s_date,
        "\"2024-02-29\"",
        cfg,
        external_resources=ext_fmt,
      )
      is Ok(_),
    )
    match
      @codec.vet_json_schema_with_config(
        s_date,
        "\"2023-02-29\"",
        cfg,
        external_resources=ext_fmt,
      ) {
      Err(errs) => assert_eq(errs[0].kind, ValueConflict)
      Ok(_) => fail("expected ValueConflict for invalid date under \{meta_uri}")
    }
    // Non-string instances still pass when type is not constrained
    assert_true(
      @codec.vet_json_schema_with_config(
        s_date,
        "123",
        cfg,
        external_resources=ext_fmt,
      )
      is Ok(_),
    )
    // Lossless CUE import fails closed on format under vocab/format-assertion
    match @codec.import_json_schema(s_date, external_resources=ext_fmt) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg on import_json_schema for \{meta_uri}")
    }
    // Unreferenced $defs with format under vocab/format-assertion also fails closed on import
    let s_unref = "{\"$schema\":\"\{meta_uri}\",\"$defs\":{\"D\":{\"format\":\"date\"}}}"
    match @codec.import_json_schema(s_unref, external_resources=ext_fmt) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) =>
        fail(
          "expected InvalidArg on unreferenced $defs in import_json_schema for \{meta_uri}",
        )
    }
  }

  // 2. Default assert_format=false accepts invalid formats (including IDNA), while assert_format=true enforces them
  let cases : Array[(String, String, String)] = [
    ("date", "\"2024-02-29\"", "\"2023-02-29\""),
    ("time", "\"23:59:60Z\"", "\"22:59:60Z\""),
    ("date-time", "\"2024-02-29T12:00:00Z\"", "\"2024-02-29 12:00:00Z\""),
    ("duration", "\"P1Y2M3DT4H5M6S\"", "\"P1Y2D\""),
    ("uuid", "\"f81d4fae-7dec-11d0-a765-00a0c91e6bf6\"", "\"not-a-uuid\""),
    ("ipv4", "\"192.168.1.1\"", "\"01.0.0.1\""),
    ("ipv6", "\"::ffff:192.0.2.128\"", "\"1:2:3:4:5:6:7:8::\""),
    ("email", "\"\\\"foo@bar\\\"@example.com\"", "\"a..b@example.com\""),
    ("uri", "\"https://example.com:8080/a?x=1#y\"", "\"//example.com/a\""),
    ("uri-reference", "\"foo/bar:baz\"", "\"123:bar\""),
    (
      "iri", "\"https://例え.jp/café?q=\\uE000\"", "\"https://example.com/\\uE000\"",
    ),
    ("iri-reference", "\"//例え.jp/パス\"", "\"123:パス\""),
    ("uri-template", "\"https://example.com/{id}/'a'\"", "\"{x:0}\""),
    ("json-pointer", "\"/a~0b/c~1d\"", "\"/a~2b\""),
    ("relative-json-pointer", "\"1/a~0b\"", "\"01/a\""),
    ("regex", "\"(?<n>[a-z]+)-\\\\k<n>\"", "\"(?i)a\""),
  ]
  for item in cases {
    let (fmt, good_val, bad_val) = item
    let s20 = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"string\",\"format\":\"\{fmt}\"}"
    // Default annotation-only accepts even bad_val
    assert_true(@codec.vet_json_schema_with_config(s20, bad_val, cfg) is Ok(_))
    assert_true(
      @codec.vet_json_schema_with_config(s20, good_val, cfg, assert_format=true)
      is Ok(_),
    )
    match
      @codec.vet_json_schema_with_config(s20, bad_val, cfg, assert_format=true) {
      Err(errs) => assert_eq(errs[0].kind, ValueConflict)
      Ok(_) => fail("expected ValueConflict for format `\{fmt}` on \{bad_val}")
    }
  }

  // 3. Draft-07 assert_format=true enforces Draft-07 formats but treats duration/uuid as unknown
  let d7_dur = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"format\":\"duration\"}"
  let d7_uuid = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"format\":\"uuid\"}"
  let d7_date = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"format\":\"date\"}"
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_dur,
      "\"bad\"",
      cfg,
      assert_format=true,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_uuid,
      "\"bad\"",
      cfg,
      assert_format=true,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      d7_date,
      "\"bad\"",
      cfg,
      assert_format=true,
    )
    is Err(_),
  )

  // 4. core-only meta-schema omits format-annotation and format-assertion -> assert_format=true does NOT assert
  let s_core_fmt = "{\"$schema\":\"https://example.com/core-only.json\",\"format\":\"date\"}"
  assert_true(
    @codec.vet_json_schema_with_config(
      s_core_fmt,
      "\"not-a-date\"",
      cfg,
      external_resources=ext_fmt,
      assert_format=true,
    )
    is Ok(_),
  )

  // 5. Composability with assert_content=true inside contentSchema
  let s_combo = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"contentEncoding\":\"base64\",\"contentMediaType\":\"application/json\",\"contentSchema\":{\"type\":\"object\",\"properties\":{\"day\":{\"type\":\"string\",\"format\":\"date\"}},\"required\":[\"day\"]}}"
  // {"day":"2023-02-29"} -> eyJkYXkiOiIyMDIzLTAyLTI5In0=
  // {"day":"2024-02-29"} -> eyJkYXkiOiIyMDI0LTAyLTI5In0=
  assert_true(
    @codec.vet_json_schema_with_config(
      s_combo,
      "\"eyJkYXkiOiIyMDIzLTAyLTI5In0=\"",
      cfg,
      assert_content=true,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      s_combo,
      "\"eyJkYXkiOiIyMDI0LTAyLTI5In0=\"",
      cfg,
      assert_content=true,
      assert_format=true,
    )
    is Ok(_),
  )
  match
    @codec.vet_json_schema_with_config(
      s_combo,
      "\"eyJkYXkiOiIyMDIzLTAyLTI5In0=\"",
      cfg,
      assert_content=true,
      assert_format=true,
    ) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) =>
      fail("expected ValueConflict in contentSchema with assert_format=true")
  }

  // 6. IDNA formats validate under assertion (both assert_format=true and vocab/format-assertion),
  //    ignore non-strings, accept anything in default annotation-only mode, and fail closed in import_json_schema
  //    when vocab/format-assertion is active
  let idna_test_pairs : Array[(String, String, String)] = [
    (
      "hostname", "\"xn--9n2bp8q.xn--9t4b11yi5a\"", "\"xn--07jt112bpxg.xn--9t4b11yi5a\"",
    ),
    (
      "idn-hostname", "\"\u{C2E4}\u{B840}.\u{D14C}\u{C2A4}\u{D2B8}\"", "\"\u{302E}\u{C2E4}\u{B840}.\u{D14C}\u{C2A4}\u{D2B8}\"",
    ),
    (
      "idn-email", "\"\u{C2E4}\u{B840}@\u{C2E4}\u{B840}.\u{D14C}\u{C2A4}\u{D2B8}\"",
      "\"user\u{FF20}example.com\"",
    ),
  ]
  for pair in idna_test_pairs {
    let (idna_fmt, ok_inst, bad_inst) = pair
    let s_std = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"format\":\"\{idna_fmt}\"}"
    let s_vfa = "{\"$schema\":\"https://example.com/fmt-true.json\",\"format\":\"\{idna_fmt}\"}"
    let s_d07 = "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"format\":\"\{idna_fmt}\"}"
    // Annotation-only mode accepts invalid strings
    assert_true(
      @codec.vet_json_schema_with_config(s_std, bad_inst, cfg) is Ok(_),
    )
    assert_true(@codec.import_json_schema(s_std) is Ok(_))
    // Lossless import_json_schema stays fail-closed on vocab/format-assertion
    match @codec.import_json_schema(s_vfa, external_resources=ext_fmt) {
      Err(errs) => assert_eq(errs[0].kind, InvalidArg)
      Ok(_) =>
        fail(
          "expected InvalidArg in import_json_schema for `\{idna_fmt}` with vocab/format-assertion",
        )
    }
    // Non-string instances pass under assertion
    for non_str in ["12", "13.7", "{}", "[]", "false", "null"] {
      assert_true(
        @codec.vet_json_schema_with_config(
          s_std,
          non_str,
          cfg,
          assert_format=true,
        )
        is Ok(_),
      )
    }
    // Draft 2020-12 assert_format=true
    assert_true(
      @codec.vet_json_schema_with_config(
        s_std,
        ok_inst,
        cfg,
        assert_format=true,
      )
      is Ok(_),
    )
    match
      @codec.vet_json_schema_with_config(
        s_std,
        bad_inst,
        cfg,
        assert_format=true,
      ) {
      Err(errs) => assert_eq(errs[0].kind, ValueConflict)
      Ok(_) =>
        fail("expected ValueConflict for `\{idna_fmt}` with assert_format=true")
    }
    // Draft-07 assert_format=true
    assert_true(
      @codec.vet_json_schema_with_config(
        s_d07,
        ok_inst,
        cfg,
        assert_format=true,
      )
      is Ok(_),
    )
    match
      @codec.vet_json_schema_with_config(
        s_d07,
        bad_inst,
        cfg,
        assert_format=true,
      ) {
      Err(errs) => assert_eq(errs[0].kind, ValueConflict)
      Ok(_) =>
        fail(
          "expected ValueConflict for Draft-07 `\{idna_fmt}` with assert_format=true",
        )
    }
    // Draft 2020-12 vocab/format-assertion
    assert_true(
      @codec.vet_json_schema_with_config(
        s_vfa,
        ok_inst,
        cfg,
        external_resources=ext_fmt,
      )
      is Ok(_),
    )
    match
      @codec.vet_json_schema_with_config(
        s_vfa,
        bad_inst,
        cfg,
        external_resources=ext_fmt,
      ) {
      Err(errs) => assert_eq(errs[0].kind, ValueConflict)
      Ok(_) =>
        fail(
          "expected ValueConflict for `\{idna_fmt}` with vocab/format-assertion",
        )
    }
  }
}

///|
test "BA02 uniqueItems portability forward, native equality unchanged" {
  let cfg = js_test_eval_config()
  for
    schema in [
      "{\"type\":\"array\",\"uniqueItems\":true}", "{\"type\":\"array\",\"uniqueItems\":true,\"items\":{\"type\":\"number\"}}",
      "{\"type\":\"array\",\"uniqueItems\":true,\"items\":{\"type\":\"integer\"}}",
      "{\"type\":\"array\",\"uniqueItems\":true,\"items\":{\"type\":\"array\",\"maxItems\":1}}",
      "{\"type\":\"array\",\"uniqueItems\":true,\"items\":{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"string\"}}}}",
      "{\"type\":\"array\",\"uniqueItems\":true,\"items\":{\"anyOf\":[{\"type\":\"number\"},{\"type\":\"string\"}]}}",
      "{\"type\":\"array\",\"uniqueItems\":true,\"items\":{\"$ref\":\"#/$defs/e\"},\"$defs\":{\"e\":{\"type\":\"number\"}}}",
    ] {
    match @codec.import_json_schema(schema) {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), "uniqueItems")
        assert_true(errs[0].message.contains("numeric equality"))
        assert_true(errs[0].message.contains("vet_json_schema"))
      }
      Ok(_) => fail("unproven array uniqueness must fail closed")
    }
  }
  let native =
    #|{"type":"array","uniqueItems":true}
  for
    data in [
      "[1,1.0]", "[1,10e-1]", "[-0,0.0]", "[[1],[1.0]]", "[{\"x\":1},{\"x\":1.0}]",
      "[9007199254740993,9007199254740993.0]",
    ] {
    assert_true(@codec.vet_json_schema_with_config(native, data, cfg) is Err(_))
  }
  for
    data in [
      "[1,true]", "[0,false]", "[9007199254740992,9007199254740993.0]", "[1,2]",
    ] {
    assert_true(@codec.vet_json_schema_with_config(native, data, cfg) is Ok(_))
  }
  let safe =
    #|{"type":"array","uniqueItems":true,"items":{"type":"string"}}
  assert_imported_accepts(safe, "[\"x\",\"y\"]")
  assert_imported_rejects(safe, "[\"x\",\"x\"]")
  let vacuous =
    #|{"type":"array","uniqueItems":true,"items":{"type":"number"},"maxItems":1}
  assert_imported_accepts(vacuous, "[1.0]")
  assert_imported_rejects(vacuous, "[1,2]")
  let finite =
    #|{"type":"array","uniqueItems":true,"items":{"enum":[1,1.0,2.5,false,"x",null]}}
  match @codec.import_json_schema(finite) {
    Ok(cue) => {
      assert_true(cue.contains("list.MatchN(<=1,"))
      assert_false(cue.contains("list.UniqueItems"))
      assert_true(@syntax.parse_file(cue) is Ok(_))
    }
    Err(errs) =>
      fail(
        "finite scalar equality classes should be portable: \{format_errs(errs)}",
      )
  }
  assert_imported_accepts(finite, "[1.0,2.5,false,\"x\",null]")
  assert_imported_rejects(finite, "[1,1.0]")
  assert_imported_rejects(finite, "[2.5,2.50]")
  let tuple =
    #|{"type":"array","uniqueItems":true,"prefixItems":[{"type":"string"},{"type":"string"}],"items":false}
  match @codec.import_json_schema(tuple) {
    Ok(cue) => {
      assert_true(cue.contains("matchN(>=1,"))
      assert_true(cue.contains("list.UniqueItems"))
      assert_true(@syntax.parse_file(cue) is Ok(_))
    }
    Err(errs) =>
      fail(
        "number-free tuple should lower to portable length matcher: \{format_errs(errs)}",
      )
  }
}

///|
test "BA02 uniqueItems portability reverse rejects numeric or open domains" {
  let cfg = js_test_eval_config()
  for
    source in [
      "import \"list\"\n#S: [...number] & list.UniqueItems()", "import \"list\"\n#S: [...int] & list.UniqueItems()",
      "import \"list\"\n#S: [...] & list.UniqueItems()", "import \"list\"\n#S: [...[...number]] & list.UniqueItems()",
      "import \"list\"\n#S: [...close({x:number})] & list.UniqueItems()",
    ] {
    match @codec.export_json_schema_with_config(source, cfg, def_name="#S") {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), "uniqueItems")
        assert_true(errs[0].message.contains("numeric kinds"))
        assert_true(errs[0].message.contains("cuesmith vet"))
      }
      Ok(_) => fail("numeric or open domain uniqueness must not be exported")
    }
  }
  for
    source in [
      "import \"list\"\n#S: [...string] & list.UniqueItems()", "import \"list\"\n#S: [...bool] & list.UniqueItems()",
      "import \"list\"\n#S: [...null] & list.UniqueItems()", "import \"list\"\n#S: [...number] & list.UniqueItems() & list.MaxItems(1)",
    ] {
    match @codec.export_json_schema_with_config(source, cfg, def_name="#S") {
      Ok(js) => assert_true(js.contains("\"uniqueItems\":true"))
      Err(errs) =>
        fail("expected supported uniqueness schema: \{format_errs(errs)}")
    }
  }
}

///|
test "BA02 complete UniqueItems context rejects intersecting providers, even primitives and finite values" {
  let cfg = js_test_eval_config()
  for
    (schema, path) in [
      (
        "{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"uniqueItems\":true,\"allOf\":[{\"prefixItems\":[{\"type\":\"string\"},{\"type\":\"string\"}],\"items\":false}]}",
        "uniqueItems",
      ),
      (
        "{\"type\":\"array\",\"items\":{\"enum\":[1,2]},\"uniqueItems\":true,\"allOf\":[{\"prefixItems\":[{\"type\":\"number\"},{\"type\":\"number\"}],\"items\":false}]}",
        "uniqueItems",
      ),
      (
        "{\"type\":\"array\",\"items\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"uniqueItems\":true,\"allOf\":[{\"prefixItems\":[{\"type\":\"array\",\"items\":{\"type\":\"string\"}},{\"type\":\"array\",\"items\":{\"type\":\"string\"}}],\"items\":false}]}",
        "uniqueItems",
      ),
      (
        "{\"type\":\"object\",\"properties\":{\"p\":{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"uniqueItems\":true}},\"patternProperties\":{\"^p$\":{\"prefixItems\":[{\"type\":\"string\"},{\"type\":\"string\"}],\"items\":false}}}",
        "properties.p.uniqueItems",
      ),
      (
        "{\"allOf\":[{\"properties\":{\"p\":{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"uniqueItems\":true}}},{\"properties\":{\"p\":{\"prefixItems\":[{\"type\":\"string\"},{\"type\":\"string\"}],\"items\":false}}}]}",
        "allOf.0.properties.p.uniqueItems",
      ),
    ] {
    match @codec.import_json_schema(schema) {
      Ok(_) => fail("a local proof cannot justify a composed equality domain")
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), path)
        assert_true(errs[0].message.contains("whole constraint context"))
      }
    }
  }
  let pure =
    #|{"allOf":[{"type":"array","items":{"type":"string"},"uniqueItems":true},{"maxItems":3}]}
  assert_imported_accepts(pure, "[\"x\",\"y\"]")
  assert_imported_rejects(pure, "[\"x\",\"x\"]")
  let vacuous =
    #|{"type":"array","items":{"type":"number"},"uniqueItems":true,"maxItems":1,"allOf":[{"prefixItems":[{"type":"number"},{"type":"number"}],"items":false}]}
  match @codec.import_json_schema(vacuous) {
    Ok(cue) => assert_false(cue.contains("list.UniqueItems"))
    Err(errs) =>
      fail("vacuous clause emits no equality predicate: \{format_errs(errs)}")
  }
  let ref_schema =
    #|{"$schema":"https://json-schema.org/draft/2020-12/schema","$ref":"#/$defs/U","$defs":{"U":{"type":"array","items":{"type":"string"},"uniqueItems":true}}}
  assert_imported_accepts(ref_schema, "[\"x\",\"y\"]")
  assert_imported_rejects(ref_schema, "[\"x\",\"x\"]")
  // The clean call schedules A before B. B introduces a later tainted
  // use of the same definition through another ref; no memo-cache bypass.
  let late =
    #|{"type":"object","properties":{"early":{"$ref":"#/$defs/A"},"late":{"$ref":"#/$defs/B"}},"$defs":{"A":{"$ref":"#/$defs/U"},"U":{"type":"array","items":{"type":"string"},"uniqueItems":true},"B":{"allOf":[{"$ref":"#/$defs/A"},{"prefixItems":[{"type":"string"},{"type":"string"}],"items":false}]}}}
  match @codec.import_json_schema(late) {
    Ok(_) =>
      fail(
        "a later transitive tainted reference cannot reuse a clean uniqueness proof",
      )
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].format_path(), "$defs.U.uniqueItems")
    }
  }
  assert_true(
    @codec.vet_json_schema_with_config(
      late, "{\"early\":[\"q\"],\"late\":[\"q\",\"p\"]}", cfg,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(late, "{\"late\":[\"q\",\"q\"]}", cfg)
    is Err(_),
  )
}

///|
test "BA02 vacuous uniqueness cannot hide CUE integral-kind restrictions" {
  let cfg = js_test_eval_config()
  for
    source in [
      "import \"list\"\n#S: [...int] & list.MaxItems(1) & list.UniqueItems()", "import \"list\"\n#S: [1] & list.UniqueItems()",
      "import \"list\"\n#S: [(1|2)] & list.UniqueItems()", "import \"list\"\n#S: [...close({x:int})] & list.MaxItems(1) & list.UniqueItems()",
    ] {
    match @codec.export_json_schema_with_config(source, cfg, def_name="#S") {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), "uniqueItems")
      }
      Ok(_) =>
        fail(
          "vacuity of equality does not prove kind-compatible instance validation",
        )
    }
  }
  for
    source in [
      "import \"list\"\n#S: [...number] & list.MaxItems(1) & list.UniqueItems()",
      "import \"list\"\n#S: [...int] & list.MaxItems(0) & list.UniqueItems()", "#S: [...int]",
    ] {
    match @codec.export_json_schema_with_config(source, cfg, def_name="#S") {
      Ok(js) => assert_true(js.contains("\"type\":\"array\""))
      Err(errs) =>
        fail("safe or unchanged conversion rejected: \{format_errs(errs)}")
    }
  }
}

///|
test "BA02 uniqueItems static conversion requires an independently safe contains context" {
  let cfg = js_test_eval_config()
  // The official CUE engine counts the empty prefix of an open list before
  // data is conjoined. Even a scalar or true pattern does not establish
  // portability for a positive lower bound.
  let rejects = [
    (
      "{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"uniqueItems\":true,\"contains\":true}",
      "uniqueItems", "[\"x\",\"y\"]",
    ),
    (
      "{\"type\":\"array\",\"items\":{\"enum\":[1,2]},\"uniqueItems\":true,\"contains\":{\"const\":1},\"maxContains\":1}",
      "uniqueItems", "[1.0,2]",
    ),
    (
      "{\"type\":\"array\",\"items\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"uniqueItems\":true,\"contains\":{\"type\":\"array\",\"prefixItems\":[{\"type\":\"string\"}],\"items\":false},\"minContains\":2}",
      "uniqueItems", "[[\"x\"],[\"y\"]]",
    ),
    (
      "{\"type\":\"object\",\"properties\":{\"p\":{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"uniqueItems\":true},\"q\":{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"contains\":{\"const\":\"x\"}}}}",
      "properties.p.uniqueItems", "{\"p\":[\"y\"],\"q\":[\"x\"]}",
    ),
    (
      "{\"type\":\"object\",\"properties\":{\"p\":{\"$ref\":\"#/$defs/U\"},\"q\":{\"$ref\":\"#/$defs/C\"}},\"$defs\":{\"U\":{\"type\":\"array\",\"items\":{\"type\":\"string\"},\"uniqueItems\":true},\"C\":{\"type\":\"array\",\"contains\":true}}}",
      "$defs.U.uniqueItems", "{\"p\":[\"y\"],\"q\":[\"x\"]}",
    ),
  ]
  for (schema, path, data) in rejects {
    match @codec.import_json_schema(schema) {
      Ok(_) =>
        fail(
          "unproven count matcher must be declined in a carried uniqueItems conversion",
        )
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_eq(errs[0].format_path(), path)
        assert_true(errs[0].message.contains("contains at"))
        assert_true(errs[0].message.contains("vet_json_schema"))
      }
    }
    assert_true(@codec.vet_json_schema_with_config(schema, data, cfg) is Ok(_))
  }
  // The contains provider is compiled from the first clean ref before a
  // second, transitively tainted call site adds a refining tuple.
  let late =
    #|{"type":"object","properties":{"p":{"type":"array","items":{"type":"string"},"uniqueItems":true},"early":{"$ref":"#/$defs/A"},"late":{"allOf":[{"$ref":"#/$defs/A"},{"prefixItems":[{"type":"string"},{"type":"string"}],"items":false}]}},"$defs":{"A":{"$ref":"#/$defs/C"},"C":{"type":"array","items":{"type":"string"},"contains":{"const":"x"},"minContains":0,"maxContains":1}}}
  match @codec.import_json_schema(late) {
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].format_path(), "properties.p.uniqueItems")
      assert_true(errs[0].message.contains("$defs.C.contains"))
    }
    Ok(_) => fail("a late tainted count matcher may not reuse its clean proof")
  }
  assert_true(
    @codec.vet_json_schema_with_config(
      late, "{\"p\":[\"x\",\"y\"],\"early\":[\"x\"],\"late\":[\"y\",\"z\"]}", cfg,
    )
    is Ok(_),
  )
  let upper =
    #|{"type":"array","items":{"type":"string"},"uniqueItems":true,"contains":{"const":"x"},"minContains":0,"maxContains":1}
  assert_imported_accepts(upper, "[\"x\",\"y\"]")
  assert_imported_rejects(upper, "[\"x\",\"x\"]")
  let tuple =
    #|{"type":"array","prefixItems":[{"type":"string"},{"type":"string"}],"items":false,"uniqueItems":true,"contains":{"const":"x"}}
  assert_imported_accepts(tuple, "[\"x\",\"y\"]")
  assert_imported_rejects(tuple, "[\"y\"]")
  let unchanged =
    #|{"type":"array","items":{"type":"string"},"uniqueItems":false,"contains":{"const":"x"}}
  assert_imported_accepts(unchanged, "[\"x\"]")
  let noop =
    #|{"type":"array","items":{"type":"string"},"uniqueItems":true,"contains":{"type":"object"},"minContains":0}
  assert_imported_accepts(noop, "[\"x\",\"y\"]")
  let unused =
    #|{"type":"array","items":{"type":"string"},"uniqueItems":true,"$defs":{"Unused":{"type":"array","contains":true}}}
  assert_imported_accepts(unused, "[\"x\",\"y\"]")
}

///|
test "BA02 carried UniqueItems export checks the selected whole value and reachable definitions" {
  let cfg = js_test_eval_config()
  let cases = [
    (
      "{a:[...string] & list.UniqueItems()} | {a:[...bool] & list.UniqueItems()}",
      "{a:[...string]} | {a:[...bool]}",
    ),
    ("{p:[...string] & list.UniqueItems(), n:int}", "{p:[...string], n:int}"),
    (
      "[..._] & matchN(1,[[...string],[...bool]]) & list.UniqueItems()", "[..._] & matchN(1,[[...string],[...bool]])",
    ),
    (
      "{p:#U,n:#N}\n#U:[...string] & list.UniqueItems()\n#N:int", "{p:#U,n:#N}\n#U:[...string]\n#N:int",
    ),
  ]
  for (on, off) in cases {
    match
      @codec.export_json_schema_with_config(
        "import \"list\"\n#S:" + on,
        cfg,
        def_name="#S",
      ) {
      Err(errs) => {
        assert_eq(errs[0].kind, InvalidArg)
        assert_true(errs[0].format_path().contains("uniqueItems"))
        assert_true(errs[0].message.contains("whole-schema"))
      }
      Ok(_) =>
        fail(
          "whole carried uniqueness conversion must not hide a known representation/compound mismatch",
        )
    }
    assert_true(
      @codec.export_json_schema_with_config("#S:" + off, cfg, def_name="#S")
      is Ok(_),
    )
  }
  for
    s in [
      "{p:[...string] & list.UniqueItems(), n:number}", "{p:#U,n:#N}\n#U:[...string] & list.UniqueItems()\n#N:number",
      "[..._] & matchN(>=1,[[...string],[...bool]]) & list.UniqueItems()", "{p:[...string] & list.UniqueItems()}\n#Unused:int",
      "([...int] & list.MaxItems(0) & list.UniqueItems())",
    ] {
    match
      @codec.export_json_schema_with_config(
        "import \"list\"\n#S:" + s,
        cfg,
        def_name="#S",
      ) {
      Ok(js) => assert_true(js.contains("\"uniqueItems\":true"))
      Err(errs) => fail("whole-schema control declined: \{format_errs(errs)}")
    }
  }
}
