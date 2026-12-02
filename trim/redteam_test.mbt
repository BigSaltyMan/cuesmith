///|
fn eval_redteam_sources(sources : Array[String]) -> @eval.Value raise {
  let cfg = @builtins.default_eval_config()
  let raw = @eval.eval_sources_with_config(sources, cfg)
  let budget = @eval.EvalBudget::new(cfg.limits)
  let val = @eval.validate_determined_constraints(
    raw,
    budget,
    validator?=cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(val)
  if !errs.is_empty() {
    fail("unexpected eval error: \{errs[0].format()}")
  }
  val
}

///|
fn assert_trim_equiv_and_idempotent(
  src : String,
  label : String,
) -> @trim.TrimFileResult raise {
  let res = match @trim.trim_source(src, path=label) {
    Ok(r) => r
    Err(errs) => fail("trim_source failed for \{label}: \{errs[0].format()}")
  }
  assert_true(res.proof_verified)
  assert_eq(res.original, src)
  assert_eq(res.changed, res.trimmed != src)

  // Independently re-evaluate original and trimmed via @eval
  let orig_val = eval_redteam_sources([src])
  let trimmed_val = eval_redteam_sources([res.trimmed])

  let cfg = @builtins.default_eval_config()
  let raw_opts : @eval.SubsumesOptions = {
    final_mode: false,
    ignore_closed: false,
  }
  let fin_opts : @eval.SubsumesOptions = {
    final_mode: true,
    ignore_closed: false,
  }

  let b1 = @eval.EvalBudget::new(cfg.limits)
  assert_eq(
    @eval.subsumes_with_options(
      trimmed_val,
      orig_val,
      b1,
      options=raw_opts,
      validator?=cfg.validator_resolver,
    ),
    Ok(true),
  )

  let b2 = @eval.EvalBudget::new(cfg.limits)
  assert_eq(
    @eval.subsumes_with_options(
      orig_val,
      trimmed_val,
      b2,
      options=fin_opts,
      validator?=cfg.validator_resolver,
    ),
    Ok(true),
  )

  let b3 = @eval.EvalBudget::new(cfg.limits)
  assert_eq(
    @eval.subsumes_with_options(
      trimmed_val,
      orig_val,
      b3,
      options=fin_opts,
      validator?=cfg.validator_resolver,
    ),
    Ok(true),
  )

  // Mandatory second-pass idempotence
  let res2 = match @trim.trim_source(res.trimmed, path=label) {
    Ok(r) => r
    Err(errs) =>
      fail("second-pass trim_source failed for \{label}: \{errs[0].format()}")
  }
  assert_false(res2.changed)
  assert_true(res2.proof_verified)
  assert_eq(res2.trimmed, res.trimmed)
  assert_eq(res2.removed_paths, [])
  res
}

///|
fn assert_trim_sources_equiv_and_idempotent(
  writable : Array[(String, String)],
  readonly_sources~ : Array[(String, String)] = [],
  package_deps~ : Array[@eval.PackageUnit] = [],
) -> @trim.TrimResult raise {
  let res = match
    @trim.trim_sources(writable, readonly_sources~, package_deps~) {
    Ok(r) => r
    Err(errs) => fail("trim_sources failed: \{errs[0].format()}")
  }
  assert_true(res.proof_verified)

  let orig_all : Array[String] = []
  let trimmed_all : Array[String] = []
  for pair in writable {
    orig_all.push(pair.1)
  }
  for f in res.files {
    assert_true(f.proof_verified)
    trimmed_all.push(f.trimmed)
  }
  for pair in readonly_sources {
    orig_all.push(pair.1)
    trimmed_all.push(pair.1)
  }

  let cfg = @builtins.default_eval_config().with_package_deps(package_deps)
  let orig_asts : Array[@syntax.File] = []
  for s in orig_all {
    orig_asts.push(@syntax.parse_file(s).unwrap())
  }
  let trim_asts : Array[@syntax.File] = []
  for s in trimmed_all {
    trim_asts.push(@syntax.parse_file(s).unwrap())
  }
  let b_val1 = @eval.EvalBudget::new(cfg.limits)
  let orig_val = @eval.validate_determined_constraints(
    @eval.eval_files_with_config(orig_asts, cfg),
    b_val1,
    validator?=cfg.validator_resolver,
  )
  let b_val2 = @eval.EvalBudget::new(cfg.limits)
  let trimmed_val = @eval.validate_determined_constraints(
    @eval.eval_files_with_config(trim_asts, cfg),
    b_val2,
    validator?=cfg.validator_resolver,
  )
  assert_eq(@eval.collect_errors(orig_val), [])
  assert_eq(@eval.collect_errors(trimmed_val), [])

  let raw_opts : @eval.SubsumesOptions = {
    final_mode: false,
    ignore_closed: false,
  }
  let fin_opts : @eval.SubsumesOptions = {
    final_mode: true,
    ignore_closed: false,
  }
  assert_eq(
    @eval.subsumes_with_options(
      trimmed_val,
      orig_val,
      @eval.EvalBudget::new(cfg.limits),
      options=raw_opts,
      validator?=cfg.validator_resolver,
    ),
    Ok(true),
  )
  assert_eq(
    @eval.subsumes_with_options(
      orig_val,
      trimmed_val,
      @eval.EvalBudget::new(cfg.limits),
      options=fin_opts,
      validator?=cfg.validator_resolver,
    ),
    Ok(true),
  )
  assert_eq(
    @eval.subsumes_with_options(
      trimmed_val,
      orig_val,
      @eval.EvalBudget::new(cfg.limits),
      options=fin_opts,
      validator?=cfg.validator_resolver,
    ),
    Ok(true),
  )

  // Idempotence on second pass
  let second_writable : Array[(String, String)] = []
  for f in res.files {
    second_writable.push((f.path, f.trimmed))
  }
  let res2 = match
    @trim.trim_sources(second_writable, readonly_sources~, package_deps~) {
    Ok(r) => r
    Err(errs) => fail("second-pass trim_sources failed: \{errs[0].format()}")
  }
  assert_false(res2.changed)
  assert_true(res2.proof_verified)
  res
}

///|
test "redteam trim: 24-case semantic equivalence property & fuzz suite" {
  // 1. Nested disjunction defaults (*8080 | int, nested structs with defaults)
  let case01 =
    #|#Net: {
    #|	port: *8080 | int
    #|	tls: *{ enabled: *false | bool, mode: *"strict" | "lax" } | { enabled: bool, mode: string }
    #|}
    #|svc: #Net & {
    #|	port: 8080
    #|	tls: {
    #|		enabled: false
    #|		mode: "strict"
    #|	}
    #|}
    #|
  let r01 = assert_trim_equiv_and_idempotent(case01, "case01_nested_disj.cue")
  assert_true(r01.changed)
  assert_false(r01.trimmed.contains("port: 8080"))

  // 2. Disjunction default with non-default override kept intact
  let case02 =
    #|#Net: {
    #|	port: *8080 | int
    #|	host: *"127.0.0.1" | string
    #|}
    #|svc: #Net & {
    #|	port: 9090
    #|	host: "127.0.0.1"
    #|}
    #|
  let r02 = assert_trim_equiv_and_idempotent(
    case02, "case02_override_default.cue",
  )
  assert_true(r02.changed)
  assert_true(r02.trimmed.contains("port: 9090"))
  assert_false(r02.trimmed.contains("host: \"127.0.0.1\""))

  // 3. Nested disjunction with multiple layers of defaults
  let case03 =
    #|#Tier: *"free" | "pro" | "ent"
    #|#Quota: {
    #|	tier: #Tier
    #|	maxReqs: *100 | int & >0
    #|	burst: {
    #|		enabled: *true | bool
    #|		factor: *2 | int
    #|	}
    #|}
    #|q: #Quota & {
    #|	tier: "free"
    #|	maxReqs: 100
    #|	burst: {
    #|		enabled: true
    #|		factor: 2
    #|	}
    #|}
    #|
  let r03 = assert_trim_equiv_and_idempotent(case03, "case03_deep_disj.cue")
  assert_true(r03.changed)
  assert_true(r03.trimmed.contains("q: #Quota & {}"))

  // 4. Closed #Schema with optional ? and required ! fields
  let case04 =
    #|#Account: close({
    #|	id!: string
    #|	role?: *"user" | "admin"
    #|	region: *"us-east-1" | string
    #|	meta?: {
    #|		active: *true | bool
    #|		note?: string
    #|	}
    #|})
    #|acct: #Account & {
    #|	id: "u-1"
    #|	role: "user"
    #|	region: "us-east-1"
    #|	meta: {
    #|		active: true
    #|		note: "ok"
    #|	}
    #|}
    #|
  let r04 = assert_trim_equiv_and_idempotent(
    case04, "case04_closed_opt_req.cue",
  )
  assert_true(r04.changed)
  // Optional field `role: "user"` cannot be dropped even though default is "user", because optional field presence changes concreteness!
  assert_true(r04.trimmed.contains("role: \"user\""))
  assert_true(r04.trimmed.contains("id: \"u-1\""))
  assert_false(r04.trimmed.contains("region: \"us-east-1\""))
  assert_false(r04.trimmed.contains("active: true"))

  // 5. Required ! field satisfied in data, optional ? constraint preserved
  let case05 =
    #|#Spec: {
    #|	must!: int
    #|	opt?: int & >0
    #|	def: *42 | int
    #|}
    #|inst: #Spec & {
    #|	must!: int
    #|	opt?: int & >0
    #|	must: 7
    #|	def: 42
    #|}
    #|
  let r05 = assert_trim_equiv_and_idempotent(
    case05, "case05_opt_req_markers.cue",
  )
  assert_true(r05.changed)
  assert_true(r05.trimmed.contains("must!:"))
  assert_true(r05.trimmed.contains("opt?:"))
  assert_false(r05.trimmed.contains("def: 42"))

  // 6. Duplicate Concrete Sibling Guard (same file, top-level & nested)
  let case06 =
    #|x: 1
    #|x: 1
    #|nested: {
    #|	k: "same"
    #|	k: "same"
    #|}
    #|
  let r06 = assert_trim_equiv_and_idempotent(case06, "case06_dup_sibling.cue")
  assert_false(r06.changed)
  assert_eq(r06.trimmed, case06)

  // 7. Duplicate Concrete Sibling Guard with explicit type constraint alongside concrete value
  let case07 =
    #|#S: { a: int }
    #|v: #S & { a: 5 }
    #|v: { a: 5 }
    #|plain: { b: "hello" }
    #|plain: { b: "hello" }
    #|
  let _ = assert_trim_equiv_and_idempotent(
    case07, "case07_mixed_dup_sibling.cue",
  )

  // 8. Pattern constraints: [string]: int & >0 (leaves preserved, nested defaults trimmed)
  let case08 =
    #|limits: [string]: int & >0
    #|limits: {
    #|	cpu: 4
    #|	mem: 16
    #|}
    #|defaultsMap: [string]: {
    #|	val: *10 | int & >0
    #|	tag: string
    #|}
    #|defaultsMap: {
    #|	a: { val: 10, tag: "x" }
    #|	b: { val: 20, tag: "y" }
    #|}
    #|scalarPat: [string]: *10 | int
    #|scalarPat: {
    #|	k: 10
    #|}
    #|
  let r08 = assert_trim_equiv_and_idempotent(
    case08, "case08_pattern_constraints.cue",
  )
  assert_true(r08.changed)
  assert_true(r08.trimmed.contains("cpu: 4"))
  assert_true(r08.trimmed.contains("mem: 16"))
  assert_true(r08.trimmed.contains("val: 20"))
  assert_false(r08.trimmed.contains("val: 10"))
  assert_true(r08.trimmed.contains("k: 10"))

  // 9. Regex pattern constraint with default and aliased pattern key
  let case09 =
    #|routes: [Path=string]: {
    #|	path: Path
    #|	method: *"GET" | "POST"
    #|	timeout: *30 | int & >0
    #|}
    #|routes: "/health": {
    #|	path: "/health"
    #|	method: "GET"
    #|	timeout: 30
    #|}
    #|routes: "/orders": {
    #|	path: "/orders"
    #|	method: "POST"
    #|	timeout: 30
    #|}
    #|
  let r09 = assert_trim_equiv_and_idempotent(
    case09, "case09_aliased_pattern.cue",
  )
  assert_true(r09.changed)
  assert_true(r09.trimmed.contains("method: \"POST\""))
  assert_false(r09.trimmed.contains("method: \"GET\""))
  assert_false(r09.trimmed.contains("timeout: 30"))

  // 10. Struct comprehensions (for + if guard)
  let case10 =
    #|envs: {
    #|	dev:  1
    #|	prod: 2
    #|}
    #|out: {
    #|	for k, v in envs if v > 0 {
    #|		(k): {
    #|			scale: v
    #|			mode: *"auto" | string
    #|		}
    #|	}
    #|}
    #|out: {
    #|	dev: {
    #|		scale: 1
    #|		mode: "auto"
    #|	}
    #|	prod: {
    #|		scale: 2
    #|		mode: "manual"
    #|	}
    #|}
    #|
  let r10 = assert_trim_equiv_and_idempotent(case10, "case10_comprehension.cue")
  assert_true(r10.changed)
  assert_false(r10.trimmed.contains("scale: 1"))
  assert_false(r10.trimmed.contains("scale: 2"))
  assert_false(r10.trimmed.contains("mode: \"auto\""))
  assert_true(r10.trimmed.contains("mode: \"manual\""))

  // 11. _hidden fields and _#HiddenDef definitions
  let case11 =
    #|_#HiddenCfg: {
    #|	host: *"localhost" | string
    #|	port: *8080 | int
    #|}
    #|_secret: "tok"
    #|#Pub: {
    #|	_#HiddenCfg
    #|	_internal: _secret
    #|	name: string
    #|}
    #|app: #Pub & {
    #|	_internal: "tok"
    #|	name: "web"
    #|	host: "localhost"
    #|	port: 8080
    #|}
    #|
  let r11 = assert_trim_equiv_and_idempotent(case11, "case11_hidden_defs.cue")
  assert_true(r11.changed)
  assert_true(r11.trimmed.contains("_#HiddenCfg:"))
  assert_true(r11.trimmed.contains("_secret: \"tok\""))
  assert_true(r11.trimmed.contains("_internal: \"tok\""))
  assert_false(r11.trimmed.contains("host: \"localhost\""))
  assert_false(r11.trimmed.contains("port: 8080"))

  // 12. Shadowed `let` bindings at outer and inner scopes
  let case12 =
    #|let basePort = 8080
    #|#Svc: {
    #|	port: *basePort | int
    #|	other: int
    #|	tag: string
    #|}
    #|svc: #Svc & {
    #|	let basePort = 9000
    #|	let tagVal = "v1"
    #|	port: 8080
    #|	other: basePort
    #|	tag: tagVal
    #|}
    #|
  let r12 = assert_trim_equiv_and_idempotent(case12, "case12_shadowed_let.cue")
  assert_true(r12.changed)
  assert_true(r12.trimmed.contains("let basePort = 9000"))
  assert_true(r12.trimmed.contains("other: basePort"))
  assert_true(r12.trimmed.contains("tag: tagVal"))
  assert_false(r12.trimmed.contains("port: 8080"))

  // 13. @attr(...) attributes on fields and structs
  let case13 =
    #|#Cfg: {
    #|	a: *1 | int
    #|	b: *2 | int
    #|	c: *3 | int
    #|}
    #|x: #Cfg & {
    #|	@structAttr(v=1)
    #|	a: 1 @tag(keep)
    #|	b: 2
    #|	c: 99 @other(val)
    #|}
    #|
  let r13 = assert_trim_equiv_and_idempotent(case13, "case13_attributes.cue")
  assert_true(r13.changed)
  assert_true(r13.trimmed.contains("@structAttr(v=1)"))
  assert_true(r13.trimmed.contains("a: 1"))
  assert_true(r13.trimmed.contains("@tag(keep)"))
  assert_true(r13.trimmed.contains("c: 99"))
  assert_false(r13.trimmed.contains("b: 2"))

  // 14. Comment preservation (file header, section header, inline comments on kept vs removed fields)
  let case14 =
    #|// Header comment
    #|#S: {
    #|	keep: string // schema keep
    #|	drop: *10 | int
    #|}
    #|
    #|// Instance comment
    #|inst: #S & {
    #|	// Section header
    #|
    #|	// Doc for dropped
    #|	drop: 10 // inline dropped
    #|	// Doc for kept
    #|	keep: "yes" // inline kept
    #|}
    #|
  let r14 = assert_trim_equiv_and_idempotent(case14, "case14_comments.cue")
  assert_true(r14.changed)
  assert_true(r14.trimmed.contains("// Header comment"))
  assert_true(r14.trimmed.contains("// Instance comment"))
  assert_true(r14.trimmed.contains("// Section header"))
  assert_true(r14.trimmed.contains("// Doc for kept"))
  assert_true(r14.trimmed.contains("// inline kept"))
  assert_false(r14.trimmed.contains("Doc for dropped"))
  assert_false(r14.trimmed.contains("inline dropped"))

  // 15. Computed arithmetic and string expressions equivalent to defaults
  let case15 =
    #|#Calc: {
    #|	port: *8080 | int
    #|	mask: *255 | int
    #|	label: *"svc-1" | string
    #|	custom: int
    #|}
    #|c: #Calc & {
    #|	port: 8000 + 80
    #|	mask: 256 - 1
    #|	label: "svc-" + "1"
    #|	custom: 10 * 2
    #|}
    #|
  let r15 = assert_trim_equiv_and_idempotent(
    case15, "case15_computed_exprs.cue",
  )
  assert_true(r15.changed)
  assert_false(r15.trimmed.contains("8000 + 80"))
  assert_false(r15.trimmed.contains("256 - 1"))
  assert_false(r15.trimmed.contains("\"svc-\" + \"1\""))
  assert_true(r15.trimmed.contains("custom: 10 * 2"))

  // 16. Chained labels (a: b: c: 1) and quoted keys ("a.b": "val")
  let case16 =
    #|#Cfg: {
    #|	a: b: {
    #|		c: *1 | int
    #|		d: string
    #|	}
    #|	"x.y": *"default-xy" | string
    #|	"q\"k": *"def-q" | string
    #|}
    #|inst: #Cfg & {
    #|	a: b: c: 1
    #|	a: b: d: "stay"
    #|	"x.y": "default-xy"
    #|	"q\"k": "override"
    #|}
    #|
  let r16 = assert_trim_equiv_and_idempotent(
    case16, "case16_chained_quoted.cue",
  )
  assert_true(r16.changed)
  assert_true(r16.trimmed.contains("d: \"stay\""))
  assert_true(r16.trimmed.contains("\"q\\\"k\": \"override\""))
  assert_false(r16.trimmed.contains("c: 1"))
  assert_false(r16.trimmed.contains("\"x.y\": \"default-xy\""))

  // 17. List defaults, open list tails, and concrete lists
  let case17 =
    #|#Lists: {
    #|	ports: *[80, 443] | [...int]
    #|	tags: ["core", ...string]
    #|	fixed: [1, 2]
    #|}
    #|l: #Lists & {
    #|	ports: [80, 443]
    #|	tags: ["core", "edge"]
    #|	fixed: [1, 2]
    #|}
    #|
  let r17 = assert_trim_equiv_and_idempotent(case17, "case17_lists.cue")
  assert_true(r17.changed)
  assert_eq(r17.removed_paths, ["l.ports", "l.fixed"])
  assert_false(r17.trimmed.contains("ports: [80, 443]"))
  assert_true(r17.trimmed.contains("tags: [\"core\", \"edge\"]"))

  // 18. Builtin stdlib constraints (strings.MinRunes, list.MinItems, math.MultipleOf)
  let case18 =
    #|import (
    #|	"strings"
    #|	"math"
    #|)
    #|#Validated: {
    #|	name: *"alpha" | (string & strings.MinRunes(3))
    #|	even: *4 | (int & math.MultipleOf(2))
    #|	custom: string & strings.MinRunes(2)
    #|}
    #|v: #Validated & {
    #|	name: "alpha"
    #|	even: 4
    #|	custom: "ok"
    #|}
    #|
  let r18 = assert_trim_equiv_and_idempotent(
    case18, "case18_stdlib_validators.cue",
  )
  assert_true(r18.changed)
  assert_true(r18.trimmed.contains("custom: \"ok\""))
  assert_false(r18.trimmed.contains("name: \"alpha\""))
  assert_false(r18.trimmed.contains("even: 4"))

  // 19. Disjunction of structs where trimming must NOT change default choice
  let case19 =
    #|#Variant: *{ kind: "a", x: 1 } | { kind: "b", y: 2 }
    #|v1: #Variant & {
    #|	kind: "a"
    #|	x: 1
    #|}
    #|v2: #Variant & {
    #|	kind: "b"
    #|	y: 2
    #|}
    #|
  let r19 = assert_trim_equiv_and_idempotent(case19, "case19_struct_disj.cue")
  assert_true(r19.trimmed.contains("kind: \"b\""))

  // 20. Embeddings inside structs
  let case20 =
    #|#Base: {
    #|	env: *"prod" | string
    #|	port: *8080 | int
    #|}
    #|app: {
    #|	#Base
    #|	env: "prod"
    #|	port: 8080
    #|	name: "svc"
    #|}
    #|
  let r20 = assert_trim_equiv_and_idempotent(case20, "case20_embedding.cue")
  assert_true(r20.changed)
  assert_true(r20.trimmed.contains("name: \"svc\""))
  assert_false(r20.trimmed.contains("env: \"prod\""))
  assert_false(r20.trimmed.contains("port: 8080"))

  // 21. Parenthesized expressions & multi-conjunction (lhs & (mid & rhs))
  let case21 =
    #|baseA: { a: *1 | int }
    #|baseB: { b: *2 | int, c: string }
    #|x: (baseA & baseB) & ({ a: 1 } & { b: 2, c: "hi" })
    #|
  let r21 = assert_trim_equiv_and_idempotent(case21, "case21_parens_conj.cue")
  assert_true(r21.changed)
  assert_true(r21.trimmed.contains("c: \"hi\""))
  assert_false(r21.trimmed.contains("a: 1"))
  assert_false(r21.trimmed.contains("b: 2"))

  // 22. Null, bool, float, and bytes defaults
  let case22 =
    #|#Scalars: {
    #|	n: *null | string
    #|	b: *true | bool
    #|	f: *1.5 | float
    #|	raw: *'abc' | bytes
    #|	keep: *0 | int
    #|}
    #|s: #Scalars & {
    #|	n: null
    #|	b: true
    #|	f: 1.5
    #|	raw: 'abc'
    #|	keep: 7
    #|}
    #|
  let r22 = assert_trim_equiv_and_idempotent(case22, "case22_scalars.cue")
  assert_true(r22.changed)
  assert_true(r22.trimmed.contains("keep: 7"))
  assert_false(r22.trimmed.contains("n: null"))
  assert_false(r22.trimmed.contains("b: true"))
  assert_false(r22.trimmed.contains("f: 1.5"))
  assert_false(r22.trimmed.contains("raw: 'abc'"))

  // 23. Multiple instances sharing one schema with mixed default/override combinations
  let case23 =
    #|#Item: {
    #|	id: string
    #|	retries: *3 | int
    #|	nested: {
    #|		dryRun: *false | bool
    #|		zone: *"us" | string
    #|	}
    #|}
    #|items: {
    #|	one: #Item & { id: "1", retries: 3, nested: { dryRun: false, zone: "us" } }
    #|	two: #Item & { id: "2", retries: 5, nested: { dryRun: false, zone: "eu" } }
    #|	three: #Item & { id: "3", retries: 3, nested: { dryRun: true, zone: "us" } }
    #|}
    #|
  let r23 = assert_trim_equiv_and_idempotent(
    case23, "case23_multi_instances.cue",
  )
  assert_true(r23.changed)
  assert_true(r23.trimmed.contains("retries: 5"))
  assert_true(r23.trimmed.contains("zone: \"eu\""))
  assert_true(r23.trimmed.contains("dryRun: true"))
  assert_false(r23.trimmed.contains("retries: 3"))

  // 24. Empty / pure-schema file (nothing to trim, must stay identical)
  let case24 =
    #|#OnlySchema: close({
    #|	name: string
    #|	count?: int & >=0
    #|})
    #|
  let r24 = assert_trim_equiv_and_idempotent(case24, "case24_pure_schema.cue")
  assert_false(r24.changed)
  assert_eq(r24.trimmed, case24)
}

///|
test "redteam trim: multi-file cue.mod package trimming with cross-package deps and equivalence proof" {
  let files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/redteam@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "base/types.cue",
      (
        #|package base
        #|
        #|#Endpoint: close({
        #|	host: *"0.0.0.0" | string
        #|	port: *8080 | int & >0 & <=65535
        #|	tls: {
        #|		enabled: *false | bool
        #|		minVer: *"1.3" | "1.2" | "1.3"
        #|	}
        #|})
        #|
      ),
    ),
    (
      "svc/schema.cue",
      (
        #|package svc
        #|
        #|import "example.com/redteam/base"
        #|
        #|#Service: close({
        #|	name: string
        #|	http: base.#Endpoint
        #|	labels: [string]: string
        #|})
        #|
      ),
    ),
    (
      "svc/prod.cue",
      (
        #|package svc
        #|
        #|// Production service config
        #|prod: #Service & {
        #|	name: "checkout"
        #|	http: {
        #|		host: "0.0.0.0"
        #|		port: 8080
        #|		tls: {
        #|			enabled: false
        #|			minVer: "1.3"
        #|		}
        #|	}
        #|	labels: {
        #|		tier: "critical"
        #|	}
        #|}
        #|
      ),
    ),
    (
      "svc/staging.cue",
      (
        #|package svc
        #|
        #|staging: #Service & {
        #|	name: "checkout-stg"
        #|	http: {
        #|		host: "127.0.0.1"
        #|		port: 8080
        #|		tls: {
        #|			enabled: false
        #|			minVer: "1.2"
        #|		}
        #|	}
        #|	labels: {
        #|		tier: "staging"
        #|	}
        #|}
        #|
      ),
    ),
  ]
  let fs = @modsys.MemoryFs::from_files(files).to_module_fs()
  let res = @trim.trim_package(fs, "./svc").unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_eq(res.files.length(), 3)

  // Verify idempotence by writing trimmed contents back into MemoryFs and re-trimming
  let next_files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/redteam@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("base/types.cue", files[1].1),
  ]
  for f in res.files {
    next_files.push((f.path, f.trimmed))
  }
  let fs2 = @modsys.MemoryFs::from_files(next_files).to_module_fs()
  let res2 = @trim.trim_package(fs2, "./svc").unwrap()
  assert_false(res2.changed)
  assert_true(res2.proof_verified)

  // Also test multi-file trim_sources with Duplicate Concrete Sibling Guard across writable files
  let _ = assert_trim_sources_equiv_and_idempotent([
    ("a.cue", "shared: { k: 1, left: true }\n"),
    ("b.cue", "shared: { k: 1, right: true }\n"),
  ])

  // Multi-file trim_sources with schema in one writable file and data in another
  let res_split = assert_trim_sources_equiv_and_idempotent([
    ("schema.cue", "#S: { a: *1 | int, b: string }\n"),
    ("data.cue", "x: #S & { a: 1, b: \"ok\" }\n"),
  ])
  assert_true(res_split.changed)
  assert_false(res_split.files[0].changed)
  assert_true(res_split.files[1].changed)
  assert_false(res_split.files[1].trimmed.contains("a: 1"))
}

///|
test "redteam trim: trim_against_schema preserves equivalence and idempotence" {
  let schema =
    #|#Config: close({
    #|	name: string
    #|	port: *8080 | int
    #|	nested: {
    #|		retries: *3 | int
    #|		timeout: *"5s" | string
    #|	}
    #|})
    #|cfg: #Config
    #|
  let data =
    #|cfg: {
    #|	name: "worker"
    #|	port: 8080
    #|	nested: {
    #|		retries: 3
    #|		timeout: "10s"
    #|	}
    #|}
    #|
  let res = @trim.trim_against_schema(schema, data, data_path="cfg.cue").unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_true(res.trimmed.contains("name: \"worker\""))
  assert_true(res.trimmed.contains("timeout: \"10s\""))
  assert_false(res.trimmed.contains("port: 8080"))
  assert_false(res.trimmed.contains("retries: 3"))

  let res2 = @trim.trim_against_schema(schema, res.trimmed, data_path="cfg.cue").unwrap()
  assert_false(res2.changed)
  assert_eq(res2.trimmed, res.trimmed)
}

///|
test "redteam trim: fail-closed error handling for syntax, eval conflicts, and tight probe/eval budgets" {
  // 1. Broken syntax (lex error and parse error)
  match @trim.trim_source("a: \"unterminated", path="bad_lex.cue") {
    Err(errs) => {
      assert_eq(errs[0].kind, SyntaxError)
      assert_eq(errs[0].path, "bad_lex.cue")
    }
    Ok(_) => fail("expected SyntaxError on unterminated string")
  }
  match @trim.trim_source("a: { b: ", path="bad_parse.cue") {
    Err(errs) => {
      assert_eq(errs[0].kind, SyntaxError)
      assert_eq(errs[0].path, "bad_parse.cue")
    }
    Ok(_) => fail("expected SyntaxError on unclosed brace")
  }

  // 2. Eval conflicts: type conflict, bounds conflict, closed struct field not allowed, regex, stdlib, cycle
  let eval_conflicts : Array[(String, String)] = [
    ("type_conflict.cue", "a: int & \"str\"\n"),
    ("bounds_conflict.cue", "a: int & >10 & <5\n"),
    (
      "closed_conflict.cue", "#S: close({ a: int })\nx: #S & { a: 1, extra: 2 }\n",
    ),
    ("regex_conflict.cue", "a: \"abc\" & =~\"^[0-9]+$\"\n"),
    ("undefined_ref.cue", "a: unknownVar\n"),
    (
      "stdlib_conflict.cue", "import \"strings\"\na: strings.MinRunes(5) & \"hi\"\n",
    ),
    ("cycle_conflict.cue", "a: b\nb: a + 1\n"),
  ]
  for tc in eval_conflicts {
    match @trim.trim_source(tc.1, path=tc.0) {
      Err(errs) => assert_eq(errs[0].kind, EvalError)
      Ok(_) => fail("expected EvalError for \{tc.0}")
    }
  }

  // 3. Exhausted probe budgets: max_probes: 0, max_probes: 1, max_probes: -1
  let trimmable =
    #|#S: {
    #|	a: *1 | int
    #|	b: *2 | int
    #|	c: *3 | int
    #|}
    #|x: #S & {
    #|	a: 1
    #|	b: 2
    #|	c: 3
    #|}
    #|
  let p0 = @trim.trim_sources([("m.cue", trimmable)], options={
    ..@trim.TrimOptions::default(),
    max_probes: 0,
  }).unwrap()
  assert_false(p0.changed)
  assert_eq(p0.probes_used, 0)
  assert_true(p0.proof_verified)
  assert_eq(p0.files[0].trimmed, trimmable)

  let p1 = @trim.trim_sources([("m.cue", trimmable)], options={
    ..@trim.TrimOptions::default(),
    max_probes: 1,
  }).unwrap()
  assert_true(p1.changed)
  assert_eq(p1.probes_used, 1)
  assert_true(p1.proof_verified)
  let _ = assert_trim_equiv_and_idempotent(
    p1.files[0].trimmed,
    "p1_partial.cue",
  )

  match
    @trim.trim_source(trimmable, options={
      ..@trim.TrimOptions::default(),
      max_probes: -1,
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for negative max_probes")
  }

  // 4. Tight EvalLimits (max_eval_steps, max_source_bytes, max_depth)
  match
    @trim.trim_source(trimmable, options={
      ..@trim.TrimOptions::default(),
      limits: { ..@eval.EvalLimits::default(), max_eval_steps: 2, },
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for max_eval_steps=2")
  }
  match
    @trim.trim_source(trimmable, options={
      ..@trim.TrimOptions::default(),
      limits: { ..@eval.EvalLimits::default(), max_source_bytes: 16, },
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for max_source_bytes=16")
  }
  match
    @trim.trim_source("a: { b: { c: { d: 1 } } }\n", options={
      ..@trim.TrimOptions::default(),
      limits: { ..@eval.EvalLimits::default(), max_depth: 2, },
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for max_depth=2")
  }
}

///|
test "redteam trim: deterministic combinatorial fuzz matrix & CRLF handling" {
  // Generate 16 combinations of closed/open schema, default/override port,
  // nested default/override tls, optional field, and attributes.
  let mut idx : Int32 = 0
  for closed in [false, true] {
    for override_port in [false, true] {
      for override_tls in [false, true] {
        for with_attr in [false, true] {
          let schema_body =
            #|	name: string
            #|	port: *8080 | int
            #|	opt?: *"off" | string
            #|	tls: {
            #|		enabled: *false | bool
            #|		alpn: *"h2" | string
            #|	}
          let schema_hdr = if closed {
            "#S: close({\n\{schema_body}\n})"
          } else {
            "#S: {\n\{schema_body}\n}"
          }
          let port_val = if override_port { "9090" } else { "8080" }
          let port_attr = if with_attr { " @keep()" } else { "" }
          let tls_enabled = if override_tls { "true" } else { "false" }
          let src = "\{schema_hdr}\n" +
            "inst: #S & {\n" +
            "\tname: \"svc-\{idx}\"\n" +
            "\tport: \{port_val}\{port_attr}\n" +
            "\topt: \"off\"\n" +
            "\ttls: {\n" +
            "\t\tenabled: \{tls_enabled}\n" +
            "\t\talpn: \"h2\"\n" +
            "\t}\n" +
            "}\n"
          let res = assert_trim_equiv_and_idempotent(src, "fuzz_\{idx}.cue")
          // `opt: "off"` must always stay because optional field presence cannot be inferred.
          assert_true(res.trimmed.contains("opt: \"off\""))
          // `alpn: "h2"` matches default and has no attr, so it is always trimmed.
          assert_false(res.trimmed.contains("alpn: \"h2\""))
          if with_attr || override_port {
            assert_true(res.trimmed.contains("port: \{port_val}"))
          } else {
            assert_false(res.trimmed.contains("port: 8080"))
          }
          idx += 1
        }
      }
    }
  }
  assert_eq(idx, 16)

  // CRLF line endings must trim cleanly, verify equivalence, and stay idempotent
  let crlf_src = "#S: {\r\n\tport: *8080 | int\r\n\tname: string\r\n}\r\napi: #S & {\r\n\tport: 8080\r\n\tname: \"crlf\"\r\n}\r\n"
  let r_crlf = assert_trim_equiv_and_idempotent(crlf_src, "crlf.cue")
  assert_true(r_crlf.changed)
  assert_false(r_crlf.trimmed.contains("port: 8080"))
}
