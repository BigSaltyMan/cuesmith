///|
fn eval_compat_val(src : String) -> @eval.Value raise {
  let cfg = @builtins.default_eval_config()
  let v = @eval.eval_source_with_config(src, cfg)
  let errs = @eval.collect_errors(v)
  if !errs.is_empty() {
    fail("unexpected eval error: \{errs[0].format()}")
  }
  v
}

///|
fn assert_subsumes_invariant(
  old_val : @eval.Value,
  new_val : @eval.Value,
  report : @compat.CompatReport,
) -> Unit raise {
  let cfg = @builtins.default_eval_config()
  let budget = @eval.EvalBudget::new(cfg.limits)
  let sub = @eval.subsumes_with_options(
    new_val,
    old_val,
    budget,
    validator?=cfg.validator_resolver,
  ).unwrap()
  assert_eq(report.compatible, sub)
  assert_eq(report.compatible, report.breaking_count == 0)
  let mut b_count : Int32 = 0
  let mut c_count : Int32 = 0
  let mut i_count : Int32 = 0
  for ch in report.changes {
    match ch.severity {
      Breaking => b_count += 1
      Compatible => c_count += 1
      Info => i_count += 1
    }
  }
  assert_eq(report.breaking_count, b_count)
  assert_eq(report.compatible_count, c_count)
  assert_eq(report.info_count, i_count)
}

///|
fn has_change_at(
  report : @compat.CompatReport,
  path : Array[String],
  kind : @compat.ChangeKind,
) -> Bool {
  for ch in report.changes {
    if ch.path == path && ch.kind == kind {
      return true
    }
  }
  false
}

///|
test "diff_values verifies backward-compatibility invariant across struct, list, bounds, regex, and defaults" {
  let old_v = eval_compat_val(
    (
      #|close({
      #|  req_keep: int & >=1 & <=10
      #|  opt_to_req?: string
      #|  req_to_opt: bool
      #|  removed: string
      #|  code: string & =~"^[a-z]+$"
      #|  status: "a" | "b"
      #|  timeout: *30 | int & >=1 & <=300
      #|  items: [string, ...string]
      #|})
    ),
  )
  let new_v = eval_compat_val(
    (
      #|close({
      #|  req_keep: int & >=2 & <=10
      #|  opt_to_req: string
      #|  req_to_opt?: bool
      #|  added_req: int
      #|  added_opt?: int
      #|  code: string & =~"^[a-z]{3}$"
      #|  status: "b" | "c"
      #|  timeout: *60 | int & >=1 & <=300
      #|  items: [string, string, ...string]
      #|})
    ),
  )
  let report = @compat.diff_values(old_v, new_v, old_label="v1", new_label="v2").unwrap()
  assert_subsumes_invariant(old_v, new_v, report)
  assert_false(report.compatible)
  assert_true(has_change_at(report, ["req_keep"], BoundsTightened))
  assert_true(has_change_at(report, ["opt_to_req"], FieldBecameRequired))
  assert_true(has_change_at(report, ["req_to_opt"], FieldBecameOptional))
  assert_true(has_change_at(report, ["removed"], FieldRemoved))
  assert_true(has_change_at(report, ["added_req"], RequiredFieldAdded))
  assert_true(has_change_at(report, ["added_opt"], OptionalFieldAdded))
  assert_true(has_change_at(report, ["code"], RegexTightened))
  assert_true(has_change_at(report, ["status"], EnumValueRemoved))
  assert_true(has_change_at(report, ["status"], EnumValueAdded))
  assert_true(has_change_at(report, ["timeout"], DefaultChanged))
  assert_true(has_change_at(report, ["items"], ListLengthTightened))
}

///|
test "diff_values compatible widening cases match subsumes" {
  let old_v = eval_compat_val(
    (
      #|close({
      #|  count: int & >=5 & <=20
      #|  kind: int
      #|  tag: "v1" | "v2"
      #|  msg: *"hello" | string
      #|  raw: bytes & >='a'
      #|  tuple: [int, string]
      #|})
    ),
  )
  let new_v = eval_compat_val(
    (
      #|{
      #|  count: int & >=0 & <=100
      #|  kind: number
      #|  tag: string
      #|  msg: *"world" | string
      #|  raw: bytes
      #|  tuple: [int, ...string | int]
      #|  extra?: bool
      #|}
    ),
  )
  let report = @compat.diff_values(old_v, new_v).unwrap()
  assert_subsumes_invariant(old_v, new_v, report)
  assert_true(report.compatible)
  assert_eq(report.breaking_count, 0)
  assert_true(has_change_at(report, [], StructOpened))
  assert_true(has_change_at(report, ["count"], BoundsWidened))
  assert_true(has_change_at(report, ["kind"], TypeWidened))
  assert_true(has_change_at(report, ["tag"], TypeWidened))
  assert_true(has_change_at(report, ["msg"], DefaultChanged))
  assert_true(has_change_at(report, ["raw"], BoundsWidened))
  assert_true(has_change_at(report, ["tuple"], ListWidened))
  assert_true(has_change_at(report, ["extra"], OptionalFieldAdded))
}

///|
test "diff_values handles identical values, struct closing, nullable pairs, and open-struct optional constraints" {
  let same = eval_compat_val("{ a: string, b?: int }")
  let same_report = @compat.diff_values(same, same).unwrap()
  assert_subsumes_invariant(same, same, same_report)
  assert_true(same_report.compatible)
  assert_eq(same_report.changes, [])

  let open_s = eval_compat_val("{ a: string }")
  let closed_s = eval_compat_val("close({ a: string })")
  let close_report = @compat.diff_values(open_s, closed_s).unwrap()
  assert_subsumes_invariant(open_s, closed_s, close_report)
  assert_false(close_report.compatible)
  assert_true(has_change_at(close_report, [], StructClosed))

  // Adding optional typed field to an open struct restricts previously unconstrained field
  let open_opt = eval_compat_val("{ a: string, b?: int }")
  let open_opt_report = @compat.diff_values(open_s, open_opt).unwrap()
  assert_subsumes_invariant(open_s, open_opt, open_opt_report)
  assert_false(open_opt_report.compatible)
  assert_true(has_change_at(open_opt_report, ["b"], ConstraintAdded))

  // Nullable bounds tightening
  let null_old = eval_compat_val("{ n: (int & >=1) | null }")
  let null_new = eval_compat_val("{ n: (int & >=10) | null }")
  let null_report = @compat.diff_values(null_old, null_new).unwrap()
  assert_subsumes_invariant(null_old, null_new, null_report)
  assert_false(null_report.compatible)
  assert_true(has_change_at(null_report, ["n"], BoundsTightened))

  // Pattern constraints
  let pat_old = eval_compat_val("{ [string]: int }")
  let pat_new = eval_compat_val("{ [string]: int & >0 }")
  let pat_report = @compat.diff_values(pat_old, pat_new).unwrap()
  assert_subsumes_invariant(pat_old, pat_new, pat_report)
  assert_false(pat_report.compatible)
}

///|
test "diff_schemas handles examples/schema-compat-gate CUE Deployment fixture" {
  let v1 =
    #|#Deployment: close({
    #|	name: string & =~"^[a-z][a-z0-9-]{1,62}$"
    #|	replicas: int & >=1 & <=50
    #|	region: "us-east-1" | "eu-west-1"
    #|	timeout: *30 | int & >=1 & <=300
    #|})
  let v2 =
    #|#Deployment: close({
    #|	name: string & =~"^[a-z][a-z0-9-]{1,62}$"
    #|	replicas: int & >=2 & <=50
    #|	region: "us-east-1" | "eu-west-1" | "ap-southeast-1"
    #|	timeout: *60 | int & >=1 & <=300
    #|	owner: string
    #|	dryRun?: bool
    #|})
  let opts : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    old_label: "examples/schema-compat-gate/schema-v1.cue",
    new_label: "examples/schema-compat-gate/schema-v2.cue",
  }
  let report = @compat.diff_schemas(v1, v2, options=opts).unwrap()
  assert_false(report.compatible)
  assert_eq(report.breaking_count, 2)
  assert_eq(report.compatible_count, 3)
  assert_true(has_change_at(report, ["replicas"], BoundsTightened))
  assert_true(has_change_at(report, ["owner"], RequiredFieldAdded))
  assert_true(has_change_at(report, ["region"], EnumValueAdded))
  assert_true(has_change_at(report, ["dryRun"], OptionalFieldAdded))
  assert_true(has_change_at(report, ["timeout"], DefaultChanged))

  let sarif = @compat.format_sarif(report)
  assert_true(@codec.validate_strict_json(sarif) is Ok(_))
  assert_true(sarif.contains("\"version\": \"2.1.0\""))
  assert_true(sarif.contains("\"name\": \"CueSmith\""))
  assert_true(sarif.contains("\"fullyQualifiedName\": \"replicas\""))
  assert_true(sarif.contains("\"fullyQualifiedName\": \"owner\""))
}

///|
test "diff_schemas handles testdata/compat CUE and JSON Schema fixtures and cross-format equivalence" {
  let cue_v1 =
    #|import (
    #|	"math"
    #|	"strings"
    #|)
    #|
    #|#Schema: close({
    #|	id: number & math.MultipleOf(1) & >=1
    #|	name: string & strings.MinRunes(1) & strings.MaxRunes(64)
    #|	tier?: "free" | "pro"
    #|})
  let cue_v2_breaking =
    #|import (
    #|	"math"
    #|	"strings"
    #|)
    #|
    #|#Schema: close({
    #|	id: number & math.MultipleOf(1) & >=10
    #|	name: string & strings.MinRunes(1) & strings.MaxRunes(32)
    #|	tier?: "pro"
    #|	email: string
    #|})
  let cue_v2_compat =
    #|import (
    #|	"math"
    #|	"strings"
    #|)
    #|
    #|#Schema: close({
    #|	id: number & math.MultipleOf(1) & >=0
    #|	name: string & strings.MinRunes(1)
    #|	tier?: "free" | "pro" | "enterprise"
    #|	note?: string
    #|})

  let js_v1 =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "title": "Account",
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["id", "name"],
    #|  "properties": {
    #|    "id": { "type": "integer", "minimum": 1 },
    #|    "name": { "type": "string", "minLength": 1, "maxLength": 64 },
    #|    "tier": { "type": "string", "enum": ["free", "pro"] }
    #|  }
    #|}
  let js_v2_breaking =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "title": "Account",
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["id", "name", "email"],
    #|  "properties": {
    #|    "id": { "type": "integer", "minimum": 10 },
    #|    "name": { "type": "string", "minLength": 1, "maxLength": 32 },
    #|    "tier": { "type": "string", "enum": ["pro"] },
    #|    "email": { "type": "string" }
    #|  }
    #|}
  let js_v2_compat =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "title": "Account",
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["id", "name"],
    #|  "properties": {
    #|    "id": { "type": "integer", "minimum": 0 },
    #|    "name": { "type": "string", "minLength": 1 },
    #|    "tier": { "type": "string", "enum": ["free", "pro", "enterprise"] },
    #|    "note": { "type": "string" }
    #|  }
    #|}

  let r_cue_brk = @compat.diff_schemas(cue_v1, cue_v2_breaking).unwrap()
  assert_false(r_cue_brk.compatible)
  assert_true(has_change_at(r_cue_brk, ["id"], BoundsTightened))
  assert_true(has_change_at(r_cue_brk, ["name"], BoundsTightened))
  assert_true(has_change_at(r_cue_brk, ["tier"], EnumValueRemoved))
  assert_true(has_change_at(r_cue_brk, ["email"], RequiredFieldAdded))

  let r_cue_ok = @compat.diff_schemas(cue_v1, cue_v2_compat).unwrap()
  assert_true(r_cue_ok.compatible)
  assert_eq(r_cue_ok.breaking_count, 0)
  assert_true(has_change_at(r_cue_ok, ["id"], BoundsWidened))
  assert_true(has_change_at(r_cue_ok, ["name"], ConstraintRelaxed))
  assert_true(has_change_at(r_cue_ok, ["tier"], EnumValueAdded))
  assert_true(has_change_at(r_cue_ok, ["note"], OptionalFieldAdded))

  let r_js_brk = @compat.diff_schemas(js_v1, js_v2_breaking).unwrap()
  assert_false(r_js_brk.compatible)
  assert_true(has_change_at(r_js_brk, ["id"], BoundsTightened))
  assert_true(has_change_at(r_js_brk, ["name"], BoundsTightened))
  assert_true(has_change_at(r_js_brk, ["tier"], EnumValueRemoved))
  assert_true(has_change_at(r_js_brk, ["email"], RequiredFieldAdded))

  let r_js_ok = @compat.diff_schemas(js_v1, js_v2_compat).unwrap()
  assert_true(r_js_ok.compatible)
  assert_eq(r_js_ok.breaking_count, 0)

  // Cross-format: JSON Schema v1 vs equivalent CUE v1
  let r_cross_eq = @compat.diff_schemas(js_v1, cue_v1).unwrap()
  assert_true(r_cross_eq.compatible)
  assert_eq(r_cross_eq.changes, [])
}

///|
test "diff_schemas handles OpenAPI 3.0 JSON and 3.1 YAML fixtures and mixed def_name selection" {
  let oa_v1 =
    #|{
    #|  "openapi": "3.0.3",
    #|  "info": { "title": "Auth Service API", "version": "1.0.0" },
    #|  "paths": {},
    #|  "components": {
    #|    "schemas": {
    #|      "User": {
    #|        "type": "object",
    #|        "additionalProperties": false,
    #|        "required": ["id", "role"],
    #|        "properties": {
    #|          "id": { "type": "integer", "minimum": 1 },
    #|          "role": { "type": "string", "enum": ["viewer", "editor"] },
    #|          "bio": { "type": "string", "nullable": true },
    #|          "score": { "type": "number", "minimum": 0, "exclusiveMinimum": true }
    #|        }
    #|      },
    #|      "Session": {
    #|        "type": "object",
    #|        "additionalProperties": false,
    #|        "required": ["token", "user"],
    #|        "properties": {
    #|          "token": { "type": "string", "minLength": 16 },
    #|          "ttlSeconds": { "type": "integer", "minimum": 60 },
    #|          "user": { "$ref": "#/components/schemas/User" }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let oa_v2_brk =
    #|{
    #|  "openapi": "3.0.3",
    #|  "info": { "title": "Auth Service API", "version": "2.0.0" },
    #|  "paths": {},
    #|  "components": {
    #|    "schemas": {
    #|      "User": {
    #|        "type": "object",
    #|        "additionalProperties": false,
    #|        "required": ["id", "role", "email"],
    #|        "properties": {
    #|          "id": { "type": "integer", "minimum": 10 },
    #|          "role": { "type": "string", "enum": ["editor"] },
    #|          "bio": { "type": "string", "nullable": false },
    #|          "score": { "type": "number", "minimum": 1, "exclusiveMinimum": false },
    #|          "email": { "type": "string" }
    #|        }
    #|      },
    #|      "Session": {
    #|        "type": "object",
    #|        "additionalProperties": false,
    #|        "required": ["token", "user"],
    #|        "properties": {
    #|          "token": { "type": "string", "minLength": 16 },
    #|          "ttlSeconds": { "type": "integer", "minimum": 120 },
    #|          "user": { "$ref": "#/components/schemas/User" }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let oa_v2_ok =
    #|openapi: "3.1.0"
    #|info:
    #|  title: Auth Service API
    #|  version: "1.1.0"
    #|paths: {}
    #|components:
    #|  schemas:
    #|    User:
    #|      type: object
    #|      additionalProperties: false
    #|      required:
    #|        - id
    #|        - role
    #|      properties:
    #|        id:
    #|          type: integer
    #|          minimum: 0
    #|        role:
    #|          type: string
    #|          enum:
    #|            - viewer
    #|            - editor
    #|            - admin
    #|        bio:
    #|          type:
    #|            - string
    #|            - "null"
    #|        score:
    #|          type: number
    #|          minimum: 0
    #|        nickname:
    #|          type: string
    #|    Session:
    #|      type: object
    #|      additionalProperties: false
    #|      required:
    #|        - token
    #|        - user
    #|      properties:
    #|        token:
    #|          type: string
    #|        ttlSeconds:
    #|          type: integer
    #|          minimum: 30
    #|        user:
    #|          $ref: "#/components/schemas/User"
    #|        scopes:
    #|          type: array
    #|          items:
    #|            type: string
    #|    AuditInfo:
    #|      type: object
    #|      additionalProperties: false
    #|      required:
    #|        - actor
    #|      properties:
    #|        actor:
    #|          type: string
    #|

  let r_oa_brk = @compat.diff_schemas(oa_v1, oa_v2_brk).unwrap()
  assert_false(r_oa_brk.compatible)
  assert_true(has_change_at(r_oa_brk, ["User", "id"], BoundsTightened))
  assert_true(has_change_at(r_oa_brk, ["User", "role"], EnumValueRemoved))
  assert_true(has_change_at(r_oa_brk, ["User", "bio"], TypeNarrowed))
  assert_true(has_change_at(r_oa_brk, ["User", "score"], BoundsTightened))
  assert_true(has_change_at(r_oa_brk, ["User", "email"], RequiredFieldAdded))
  assert_true(
    has_change_at(r_oa_brk, ["Session", "ttlSeconds"], BoundsTightened),
  )

  let r_oa_ok = @compat.diff_schemas(oa_v1, oa_v2_ok).unwrap()
  assert_true(r_oa_ok.compatible)
  assert_eq(r_oa_ok.breaking_count, 0)
  assert_true(has_change_at(r_oa_ok, ["AuditInfo"], OptionalFieldAdded))
  assert_true(has_change_at(r_oa_ok, ["User", "id"], BoundsWidened))
  assert_true(has_change_at(r_oa_ok, ["User", "role"], EnumValueAdded))
  assert_true(has_change_at(r_oa_ok, ["User", "nickname"], OptionalFieldAdded))
  assert_true(has_change_at(r_oa_ok, ["Session", "token"], ConstraintRelaxed))
  assert_true(has_change_at(r_oa_ok, ["Session", "scopes"], OptionalFieldAdded))

  // Mixed OpenAPI (>1 schemas) vs CUE without def_name returns InvalidArg
  let cue_user =
    #|import "math"
    #|#User: close({
    #|  id: number & math.MultipleOf(1) & >=1
    #|  role: "viewer" | "editor"
    #|  bio?: string | null
    #|  score?: number & >0
    #|})
  let err_mixed = @compat.diff_schemas(oa_v1, cue_user)
  match err_mixed {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) =>
      fail("expected InvalidArg for multi-schema OpenAPI without def_name")
  }

  // With def_name="#User", OpenAPI strips '#' and matches User vs #User cleanly
  let opts_user : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    def_name: Some("#User"),
  }
  let r_mixed_ok = @compat.diff_schemas(oa_v1, cue_user, options=opts_user).unwrap()
  assert_true(r_mixed_ok.compatible)

  // Missing def_name returns UndefinedRef
  let opts_missing : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    def_name: Some("MissingSchema"),
  }
  match @compat.diff_schemas(oa_v1, oa_v2_brk, options=opts_missing) {
    Err(errs) => assert_eq(errs[0].kind, UndefinedRef)
    Ok(_) => fail("expected UndefinedRef for missing OpenAPI schema")
  }
}

///|
test "diff_schemas handles examples/schema-compat-gate OpenAPI v1 vs v2" {
  let oa1 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Order Service API
    #|  version: "1.0.0"
    #|components:
    #|  schemas:
    #|    Money:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [amount, currency]
    #|      properties:
    #|        amount:
    #|          type: number
    #|          minimum: 0
    #|          exclusiveMinimum: true
    #|        currency:
    #|          type: string
    #|          enum: [USD, EUR]
    #|    LineItem:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [sku, quantity, unitPrice]
    #|      properties:
    #|        sku:
    #|          type: string
    #|          minLength: 3
    #|          maxLength: 32
    #|        quantity:
    #|          type: integer
    #|          minimum: 1
    #|          maximum: 1000
    #|        unitPrice:
    #|          $ref: "#/components/schemas/Money"
    #|    Order:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id, status, items, total]
    #|      properties:
    #|        id:
    #|          type: string
    #|        status:
    #|          type: string
    #|          enum: [PENDING, CONFIRMED, SHIPPED]
    #|        items:
    #|          type: array
    #|          minItems: 1
    #|          items:
    #|            $ref: "#/components/schemas/LineItem"
    #|        total:
    #|          $ref: "#/components/schemas/Money"
    #|        cancelReason:
    #|          type: string
    #|          nullable: true
    #|        legacyId:
    #|          type: string
    #|
  let oa2 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Order Service API
    #|  version: "2.0.0"
    #|components:
    #|  schemas:
    #|    Money:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [amount, currency]
    #|      properties:
    #|        amount:
    #|          type: number
    #|          minimum: 0
    #|          exclusiveMinimum: true
    #|        currency:
    #|          type: string
    #|          enum: [USD, EUR, GBP]
    #|    LineItem:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [sku, quantity, unitPrice]
    #|      properties:
    #|        sku:
    #|          type: string
    #|          minLength: 3
    #|          maxLength: 32
    #|        quantity:
    #|          type: integer
    #|          minimum: 2
    #|          maximum: 1000
    #|        unitPrice:
    #|          $ref: "#/components/schemas/Money"
    #|    Order:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id, status, currency, items, total]
    #|      properties:
    #|        id:
    #|          type: string
    #|        status:
    #|          type: string
    #|          enum: [CONFIRMED, SHIPPED]
    #|        currency:
    #|          type: string
    #|          enum: [USD, EUR, GBP]
    #|        items:
    #|          type: array
    #|          minItems: 1
    #|          items:
    #|            $ref: "#/components/schemas/LineItem"
    #|        total:
    #|          $ref: "#/components/schemas/Money"
    #|        cancelReason:
    #|          type: string
    #|          nullable: false
    #|        notes:
    #|          type: string
    #|          maxLength: 500
    #|    AuditMeta:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [createdBy]
    #|      properties:
    #|        createdBy:
    #|          type: string
    #|
  let report = @compat.diff_schemas(oa1, oa2).unwrap()
  assert_false(report.compatible)
  assert_true(has_change_at(report, ["AuditMeta"], OptionalFieldAdded))
  assert_true(has_change_at(report, ["Money", "currency"], EnumValueAdded))
  assert_true(has_change_at(report, ["LineItem", "quantity"], BoundsTightened))
  assert_true(has_change_at(report, ["Order", "currency"], RequiredFieldAdded))
  assert_true(has_change_at(report, ["Order", "status"], EnumValueRemoved))
  assert_true(has_change_at(report, ["Order", "legacyId"], FieldRemoved))
  assert_true(has_change_at(report, ["Order", "cancelReason"], TypeNarrowed))
  assert_true(has_change_at(report, ["Order", "notes"], OptionalFieldAdded))
}

///|
test "diff_schemas format detection handles plain JSON {}, YAML JSON Schema, and CUE brace structs" {
  // Plain JSON {} parses as JSON Schema (Top) vs empty object JSON Schema
  let r_empty = @compat.diff_schemas("{}", "{\"type\":\"object\"}").unwrap()
  assert_false(r_empty.compatible)
  assert_true(has_change_at(r_empty, [], TypeNarrowed))

  let r_empty_same = @compat.diff_schemas("{}", "{}").unwrap()
  assert_true(r_empty_same.compatible)
  assert_eq(r_empty_same.changes, [])

  // YAML JSON Schema vs JSON Schema
  let yaml_js =
    #|type: object
    #|additionalProperties: false
    #|required:
    #|  - id
    #|properties:
    #|  id:
    #|    type: integer
    #|    minimum: 1
    #|
  let json_js =
    #|{"type":"object","additionalProperties":false,"required":["id"],"properties":{"id":{"type":"integer","minimum":1}}}
  let r_yaml = @compat.diff_schemas(yaml_js, json_js).unwrap()
  assert_true(r_yaml.compatible)
  assert_eq(r_yaml.changes, [])

  // CUE brace struct is NOT misdetected as JSON Schema
  let cue_brace_1 = "{ a: string, b: int & >=1 }"
  let cue_brace_2 = "{ a: string, b: int & >=5 }"
  let r_brace = @compat.diff_schemas(cue_brace_1, cue_brace_2).unwrap()
  assert_false(r_brace.compatible)
  assert_true(has_change_at(r_brace, ["b"], BoundsTightened))
}

///|
test "diff_packages compares CUE modules via MemoryFs" {
  let mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\"\n"),
    ("common/types.cue", "package common\n#Port: int & >=1 & <=65535\n"),
    (
      "v1/service.cue", "package v1\nimport \"example.com/app/common\"\n#Service: close({\n  port: common.#Port\n  mode: \"http\" | \"https\"\n})\n",
    ),
    (
      "v2/service.cue", "package v2\nimport \"example.com/app/common\"\n#Service: close({\n  port: common.#Port & >=1024\n  mode: \"http\" | \"https\" | \"grpc\"\n  tls?: bool\n})\n",
    ),
  ])
  let fs = mem.to_module_fs()
  let report = @compat.diff_packages(fs, "./v1", "./v2", def_name="#Service").unwrap()
  assert_false(report.compatible)
  assert_true(has_change_at(report, ["port"], BoundsTightened))
  assert_true(has_change_at(report, ["mode"], EnumValueAdded))
  assert_true(has_change_at(report, ["tls"], OptionalFieldAdded))

  // Also test without def_name (single #Service def auto-selected)
  let report_auto = @compat.diff_packages(fs, "./v1", "./v2").unwrap()
  assert_eq(report_auto.changes, report.changes)
}

///|
test "format_text, format_json, and format_sarif emit valid deterministic outputs" {
  let report = @compat.diff_schemas(
    "#S: close({ a: int & >=1 })",
    "#S: close({ a: int & >=5, b: string })",
    options={
      ..@compat.DiffOptions::default(),
      old_label: "old.cue",
      new_label: "new.cue",
    },
  ).unwrap()
  let text = @compat.format_text(report)
  assert_true(text.contains("Compatibility: BREAKING"))
  assert_true(text.contains("[BREAKING] (CS006) a:"))
  assert_true(text.contains("[BREAKING] (CS001) b:"))

  let json_indented = @compat.format_json(report, indent=2)
  let json_compact = @compat.format_json(report, indent=0)
  assert_true(@codec.validate_strict_json(json_indented) is Ok(_))
  assert_true(@codec.validate_strict_json(json_compact) is Ok(_))
  assert_false(json_compact.contains("\n"))
  assert_true(json_indented.contains("\"compatible\": false"))
  assert_true(json_indented.contains("\"breaking_count\": 2"))

  let sarif_indented = @compat.format_sarif(report, indent=2)
  let sarif_compact = @compat.format_sarif(report, indent=0)
  assert_true(@codec.validate_strict_json(sarif_indented) is Ok(_))
  assert_true(@codec.validate_strict_json(sarif_compact) is Ok(_))
  assert_true(
    sarif_indented.contains(
      "\"$schema\": \"https://json.schemastore.org/sarif-2.1.0.json\"",
    ),
  )
  assert_true(sarif_indented.contains("\"uri\": \"new.cue\""))
  assert_true(sarif_indented.contains("\"ruleId\": \"CS001\""))
  assert_true(sarif_indented.contains("\"ruleId\": \"CS006\""))

  // Empty changes text check
  let eq_report = @compat.diff_schemas("{ a: int }", "{ a: int }").unwrap()
  let eq_text = @compat.format_text(eq_report)
  assert_true(eq_text.contains("Compatibility: COMPATIBLE"))
  assert_true(eq_text.contains("No schema changes detected."))
}

///|
test "diff_schemas enforces EvalLimits budget" {
  let tight : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  }
  let opts : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    limits: tight,
  }
  match @compat.diff_schemas("{ a: 1, b: 2 }", "{ a: 1, b: 3 }", options=opts) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit under tiny max_eval_steps")
  }
}

///|
fn count_unescaped_pipes(line : StringView) -> Int32 {
  let chars = line.to_array()
  let mut count = 0
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\\' && i + 1 < chars.length() && chars[i + 1] == '|' {
      i += 2
      continue
    }
    if ch == '|' {
      count += 1
    }
    i += 1
  }
  count
}

///|
fn split_gfm_table_cells(line : String) -> Array[String]? {
  if !line.has_prefix("| ") || !line.has_suffix(" |") {
    return None
  }
  let inner = line.unsafe_substring(start=2, end=line.length() - 2)
  let cells : Array[String] = []
  let cur = StringBuilder()
  let chars = inner.to_array()
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\\' && i + 1 < chars.length() && chars[i + 1] == '|' {
      cur.write_string("\\|")
      i += 2
      continue
    }
    if ch == '|' {
      cells.push(cur.to_string().trim().to_owned())
      cur.reset()
      i += 1
      continue
    }
    cur.write_char(ch)
    i += 1
  }
  cells.push(cur.to_string().trim().to_owned())
  Some(cells)
}

///|
/// Decodes a single inline code span cell from a GFM table, asserting there is
/// strictly one balanced backtick fence and no syntax outside the code span.
fn decode_table_code_span_cell(cell : String) -> Result[String, String] {
  let chars = cell.to_array()
  let n = chars.length()
  if n < 2 || chars[0] != '`' {
    return Err("cell is not an opening backtick code span: \{cell}")
  }
  let mut fence = 0
  while fence < n && chars[fence] == '`' {
    fence += 1
  }
  let close_start = n - fence
  if close_start <= fence {
    return Err("cell has missing or overlapping closing fence: \{cell}")
  }
  for i in close_start..<n {
    if chars[i] != '`' {
      return Err("trailing characters outside closing backticks: \{cell}")
    }
  }
  if chars[close_start - 1] == '`' {
    return Err("closing fence length exceeds opening fence: \{cell}")
  }
  // Ensure no balanced closing fence of equal length appears inside the body
  let mut i = fence
  while i < close_start {
    if chars[i] == '`' {
      let mut run = 0
      while i + run < close_start && chars[i + run] == '`' {
        run += 1
      }
      if run == fence {
        return Err("premature closing backtick run inside cell: \{cell}")
      }
      i += run
    } else {
      i += 1
    }
  }
  // Strip single CommonMark leading+trailing space padding when applicable
  let mut start = fence
  let mut end = close_start
  if end - start >= 2 && chars[start] == ' ' && chars[end - 1] == ' ' {
    let mut has_non_space = false
    for j in (start + 1)..<(end - 1) {
      if chars[j] != ' ' {
        has_non_space = true
        break
      }
    }
    if has_non_space {
      start += 1
      end -= 1
    }
  }
  // Undo GFM table `\|` unescaping that GFM performs before parsing code spans
  let raw_buf = StringBuilder()
  let mut k = start
  while k < end {
    if chars[k] == '\\' && k + 1 < end && chars[k + 1] == '|' {
      raw_buf.write_char('|')
      k += 2
    } else {
      raw_buf.write_char(chars[k])
      k += 1
    }
  }
  Ok(raw_buf.to_string())
}

///|
test "format_markdown emits breaking and compatible GFM reports" {
  let breaking_report = @compat.diff_schemas(
    "#S: close({ a: int & >=1 })",
    "#S: close({ a: int & >=5, b: string, c?: bool })",
    options={
      ..@compat.DiffOptions::default(),
      old_label: "old.cue",
      new_label: "new.cue",
    },
  ).unwrap()
  let md = @compat.format_markdown(breaking_report)
  assert_true(md.contains("## CueSmith Schema Compatibility Report\n"))
  assert_true(md.contains("**Status:** ❌ BREAKING\n"))
  assert_true(md.contains("**Schemas:** `old.cue` → `new.cue`\n"))
  assert_true(
    md.contains("**Summary:** 2 breaking · 1 compatible · 0 info\n"),
  )
  assert_true(md.contains("| Severity | Rule | Path | Old | New | Details |\n"))
  assert_true(md.contains("| --- | --- | --- | --- | --- | --- |\n"))
  assert_true(md.contains("| 🔴 BREAKING | `CS006` | `a` |"))
  assert_true(md.contains("| 🔴 BREAKING | `CS001` | `b` | `<absent>` |"))
  assert_true(md.contains("| 🟢 COMPATIBLE | `CS012` | `c` | `<absent>` |"))

  // Compatible empty-change report
  let eq_report = @compat.diff_schemas("{ a: int }", "{ a: int }").unwrap()
  let eq_md = @compat.format_markdown(eq_report)
  assert_true(eq_md.contains("**Status:** ✅ COMPATIBLE\n"))
  assert_true(eq_md.contains("**Schemas:** `<old>` → `<new>`\n"))
  assert_true(
    eq_md.contains("**Summary:** 0 breaking · 0 compatible · 0 info\n"),
  )
  assert_true(eq_md.has_suffix("_No schema changes detected._\n"))
  assert_false(eq_md.contains("| Severity |"))

  // Compatible non-empty report + root path + Info badge
  let compat_report : @compat.CompatReport = {
    compatible: true,
    breaking_count: 0,
    compatible_count: 1,
    info_count: 1,
    old_source: "v1.cue",
    new_source: "v2.cue",
    changes: [
      {
        path: [],
        severity: Compatible,
        kind: StructOpened,
        rule_id: "CS018",
        message: "closed struct became open",
        old_summary: "close({...})",
        new_summary: "{...}",
      },
      {
        path: ["meta", "version"],
        severity: Info,
        kind: DefaultChanged,
        rule_id: "CS020",
        message: "default value changed",
        old_summary: "\"1\"",
        new_summary: "\"2\"",
      },
    ],
  }
  let compat_md = @compat.format_markdown(compat_report)
  assert_true(compat_md.contains("**Status:** ✅ COMPATIBLE\n"))
  assert_true(compat_md.contains("| 🟢 COMPATIBLE | `CS018` | `(root)` |"))
  assert_true(compat_md.contains("| ℹ️ INFO | `CS020` | `meta.version` |"))
}

///|
test "format_markdown renders dynamic table cells as literal GFM code spans" {
  let autolink_msg = "see https://example.org here &copy;"
  let tricky_report : @compat.CompatReport = {
    compatible: false,
    breaking_count: 2,
    compatible_count: 0,
    info_count: 0,
    old_source: "v1`a\r\nb.cue",
    new_source: "`v2`\\new.cue",
    changes: [
      {
        path: ["user", "a|b\\|c`d\ne"],
        severity: Breaking,
        kind: TypeNarrowed,
        rule_id: "CS004",
        message: "bad `val` | <script>alert(1)</script>\r\nnext\\line",
        old_summary: "int | string\n`old`",
        new_summary: "<script> | \"a\\b\"",
      },
      {
        path: [autolink_msg],
        severity: Breaking,
        kind: RequiredFieldAdded,
        rule_id: "CS001",
        message: autolink_msg,
        old_summary: "",
        new_summary: "![badge](https://example.org/icon.png) &copy;",
      },
    ],
  }
  let md = @compat.format_markdown(tricky_report)
  // Schema line backticks & newlines safely collapsed/fenced
  assert_true(
    md.contains("**Schemas:** ``v1`a b.cue`` → `` `v2`\\new.cue ``\n"),
  )

  let table_lines = md.split("\n").collect().filter(fn(l) { l.has_prefix("|") })
  assert_eq(table_lines.length(), 4)
  for tl in table_lines {
    assert_eq(count_unescaped_pipes(tl), 7)
  }

  // Row 1: Path, Old, New, Details each decode strictly as single literal code spans
  let row1_cells = split_gfm_table_cells(table_lines[2].to_owned()).unwrap()
  assert_eq(row1_cells.length(), 6)
  assert_eq(decode_table_code_span_cell(row1_cells[1]), Ok("CS004"))
  assert_eq(decode_table_code_span_cell(row1_cells[2]), Ok("user.a|b\\|c`d e"))
  assert_eq(
    decode_table_code_span_cell(row1_cells[3]),
    Ok("int | string `old`"),
  )
  assert_eq(
    decode_table_code_span_cell(row1_cells[4]),
    Ok("<script> | \"a\\b\""),
  )
  assert_eq(
    decode_table_code_span_cell(row1_cells[5]),
    Ok("bad `val` | <script>alert(1)</script> next\\line"),
  )

  // Row 2: autolinks, image syntax, and HTML entities stay literal in every dynamic cell
  let row2_cells = split_gfm_table_cells(table_lines[3].to_owned()).unwrap()
  assert_eq(row2_cells.length(), 6)
  assert_eq(decode_table_code_span_cell(row2_cells[1]), Ok("CS001"))
  assert_eq(decode_table_code_span_cell(row2_cells[2]), Ok(autolink_msg))
  assert_eq(row2_cells[3], "—")
  assert_eq(
    decode_table_code_span_cell(row2_cells[4]),
    Ok("![badge](https://example.org/icon.png) &copy;"),
  )
  assert_eq(decode_table_code_span_cell(row2_cells[5]), Ok(autolink_msg))

  // Distinct GFM table rendering between `a\|b` and `a\\|b`
  let pipe_pair_report : @compat.CompatReport = {
    compatible: false,
    breaking_count: 2,
    compatible_count: 0,
    info_count: 0,
    old_source: "old.cue",
    new_source: "new.cue",
    changes: [
      {
        path: ["a\\|b"],
        severity: Breaking,
        kind: FieldRemoved,
        rule_id: "CS002",
        message: "removed a\\|b",
        old_summary: "string",
        new_summary: "<absent>",
      },
      {
        path: ["a\\\\|b"],
        severity: Breaking,
        kind: FieldRemoved,
        rule_id: "CS002",
        message: "removed a\\\\|b",
        old_summary: "string",
        new_summary: "<absent>",
      },
    ],
  }
  let pipe_pair_md = @compat.format_markdown(pipe_pair_report)
  let pair_lines = pipe_pair_md
    .split("\n")
    .collect()
    .filter(fn(l) { l.has_prefix("|") })
  assert_eq(pair_lines.length(), 4)
  for tl in pair_lines {
    assert_eq(count_unescaped_pipes(tl), 7)
  }
  let pair_r1 = split_gfm_table_cells(pair_lines[2].to_owned()).unwrap()
  let pair_r2 = split_gfm_table_cells(pair_lines[3].to_owned()).unwrap()
  assert_not_eq(pair_r1[2], pair_r2[2])
  assert_eq(pair_r1[2], "`a\\\\|b`")
  assert_eq(pair_r2[2], "`a\\\\\\|b`")
  assert_eq(decode_table_code_span_cell(pair_r1[2]), Ok("a\\|b"))
  assert_eq(decode_table_code_span_cell(pair_r2[2]), Ok("a\\\\|b"))
  assert_eq(decode_table_code_span_cell(pair_r1[5]), Ok("removed a\\|b"))
  assert_eq(decode_table_code_span_cell(pair_r2[5]), Ok("removed a\\\\|b"))

  // End-to-end diff_schemas with removed URL/Markdown/entity and distinct pipe field names
  let raw_diff_report = @compat.diff_schemas(
    "close({\n  \"![badge](https://example.org/icon.png)\": int\n  \"[doc](https://example.org)\": int\n  \"a\\\\|b\": int\n  \"a\\\\\\\\|b\": int\n  \"see https://example.org here &copy;\": int\n})",
    "close({})",
  ).unwrap()
  let raw_diff_md = @compat.format_markdown(raw_diff_report)
  let raw_lines = raw_diff_md
    .split("\n")
    .collect()
    .filter(fn(l) { l.has_prefix("|") })
  assert_eq(raw_lines.length(), 7)
  let decoded_paths : Array[String] = []
  for line_idx in 2..<raw_lines.length() {
    let tl = raw_lines[line_idx]
    assert_eq(count_unescaped_pipes(tl), 7)
    let cells = split_gfm_table_cells(tl.to_owned()).unwrap()
    for c_idx in 1..<6 {
      match decode_table_code_span_cell(cells[c_idx]) {
        Ok(decoded) => if c_idx == 2 { decoded_paths.push(decoded) }
        Err(e) => fail("cell \{c_idx} not single safe code span: \{e}")
      }
    }
  }
  assert_true(decoded_paths.contains("![badge](https://example.org/icon.png)"))
  assert_true(decoded_paths.contains("[doc](https://example.org)"))
  assert_true(decoded_paths.contains("a\\|b"))
  assert_true(decoded_paths.contains("a\\\\|b"))
  assert_true(decoded_paths.contains("see https://example.org here &copy;"))
  assert_true(raw_diff_md.contains("`a\\\\|b`"))
  assert_true(raw_diff_md.contains("`a\\\\\\|b`"))
}

///|
test "format_*_bounded enforces max_output_bytes before indent and text allocation" {
  let small_same = @compat.diff_schemas("{ a: int }", "{ a: int }").unwrap()
  // Large --indent on JSON/SARIF must fail closed even under tiny byte budgets
  match @compat.format_json_bounded(small_same, 16, indent=100_000) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for huge indent JSON")
  }
  match @compat.format_json_bounded(small_same, 16, indent=2_147_483_647) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for max Int32 indent")
  }
  match @compat.format_sarif_bounded(small_same, 16, indent=100_000) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for huge indent SARIF")
  }
  match @compat.format_markdown_bounded(small_same, 16) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for Markdown")
  }
  match @compat.format_text_bounded(small_same, 16) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for Text")
  }
  match @compat.format_json_bounded(small_same, 0, indent=0) {
    Err(@eval.OutputBytesExceeded(_, 0)) => ()
    _ => fail("expected OutputBytesExceeded for max_output_bytes=0")
  }
  match @compat.format_json_bounded(small_same, -1, indent=0) {
    Err(@eval.OutputBytesExceeded(_, -1)) => ()
    _ => fail("expected OutputBytesExceeded for max_output_bytes=-1")
  }
  // Exact byte fit succeeds cleanly and matches unbounded formatter
  let expected_json = @compat.format_json(small_same, indent=0)
  assert_eq(
    @compat.format_json_bounded(
      small_same,
      expected_json.length().to_int(),
      indent=0,
    ),
    Ok(expected_json),
  )

  // Long 1M-char segment and 10k-segment path each abort before path allocation
  let huge_seg = String::make(1_000_000, 'x')
  let many_segs : Array[String] = []
  for _ in 0..<10_000 {
    many_segs.push("abcdefghij")
  }
  let huge_seg_report : @compat.CompatReport = {
    compatible: false,
    breaking_count: 1,
    compatible_count: 0,
    info_count: 0,
    old_source: "v1.cue",
    new_source: "v2.cue",
    changes: [
      {
        path: [huge_seg],
        severity: Breaking,
        kind: FieldRemoved,
        rule_id: "CS002",
        message: "removed",
        old_summary: "string",
        new_summary: "<absent>",
      },
    ],
  }
  let many_segs_report : @compat.CompatReport = {
    ..huge_seg_report,
    changes: [
      {
        path: many_segs,
        severity: Breaking,
        kind: FieldRemoved,
        rule_id: "CS002",
        message: "removed",
        old_summary: "string",
        new_summary: "<absent>",
      },
    ],
  }
  for report in [huge_seg_report, many_segs_report] {
    for
      mode_res in [
        @compat.format_text_bounded(report, 1024),
        @compat.format_json_bounded(report, 1024),
        @compat.format_sarif_bounded(report, 1024),
        @compat.format_markdown_bounded(report, 1024),
      ] {
      match mode_res {
        Err(@eval.OutputBytesExceeded(_, 1024)) => ()
        _ => fail("expected OutputBytesExceeded for long path report")
      }
    }
  }
}
