///|
fn eval_trimmed_sources(sources : Array[String]) -> @eval.Value {
  let cfg = @builtins.default_eval_config()
  let raw = @eval.eval_sources_with_config(sources, cfg)
  let budget = @eval.EvalBudget::new(cfg.limits)
  @eval.validate_determined_constraints(
    raw,
    budget,
    validator?=cfg.validator_resolver,
  )
}

///|
fn assert_pkg_equiv(
  before : Array[String],
  after : Array[String],
) -> Unit raise {
  let vb = eval_trimmed_sources(before)
  let va = eval_trimmed_sources(after)
  assert_eq(@eval.collect_errors(vb), [])
  assert_eq(@eval.collect_errors(va), [])
  let b1 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let b2 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let b3 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_eq(@eval.subsumes(va, vb, b1), Ok(true))
  let fin : @eval.SubsumesOptions = { final_mode: true, ignore_closed: false, }
  assert_eq(@eval.subsumes_with_options(vb, va, b2, options=fin), Ok(true))
  assert_eq(@eval.subsumes_with_options(va, vb, b3, options=fin), Ok(true))
}

///|
test "trim_source single file service defaults and idempotence" {
  let src =
    #|#Service: {
    #|	name:  string
    #|	port:  *8080 | int
    #|	proto: "http"
    #|}
    #|api: #Service & {
    #|	name:  "api"
    #|	port:  8080
    #|	proto: "http"
    #|}
    #|
  let res = @trim.trim_source(src, path="main.cue").unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_eq(res.removed_paths, ["api.port", "api.proto"])
  assert_eq(
    res.trimmed,
    "#Service: {\n\tname: string\n\tport: *8080 | int\n\tproto: \"http\"\n}\napi: #Service & {\n\tname: \"api\"\n}\n",
  )
  assert_pkg_equiv([src], [res.trimmed])
  // Idempotent on second pass
  let res2 = @trim.trim_source(res.trimmed, path="main.cue").unwrap()
  assert_false(res2.changed)
  assert_eq(res2.trimmed, res.trimmed)
}

///|
test "trim_source keeps rhs empty struct in lhs & {}" {
  let src =
    #|#Service: {
    #|	port:  *8080 | int
    #|	proto: "http"
    #|}
    #|api: #Service & {
    #|	port:  8080
    #|	proto: "http"
    #|}
    #|
  let res = @trim.trim_source(src).unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_eq(res.removed_paths, ["api.port", "api.proto"])
  assert_true(res.trimmed.contains("api: #Service & {}"))
  assert_false(res.trimmed.contains("port: 8080"))
  assert_pkg_equiv([src], [res.trimmed])
}

///|
test "trim_sources multi file schema and data" {
  let schema =
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|	tls:  *false | bool
    #|}
    #|
  let data =
    #|api: #Service & {
    #|	name: "gateway"
    #|	port: 8080
    #|	tls:  false
    #|}
    #|
  let res = @trim.trim_sources([("schema.cue", schema), ("data.cue", data)]).unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_false(res.files[0].changed)
  assert_eq(res.files[0].trimmed, schema)
  assert_true(res.files[1].changed)
  assert_true(res.files[1].trimmed.contains("name: \"gateway\""))
  assert_false(res.files[1].trimmed.contains("port: 8080"))
  assert_false(res.files[1].trimmed.contains("tls: false"))
  assert_pkg_equiv([schema, data], [res.files[0].trimmed, res.files[1].trimmed])
}

///|
test "trim_source nested config defaults removes empty plain struct" {
  let src =
    #|#Config: {
    #|	app: {
    #|		name: string
    #|		http: {
    #|			host: *"0.0.0.0" | string
    #|			port: *8080 | int
    #|		}
    #|		log: {
    #|			level: *"info" | "debug" | "warn"
    #|			json:  *true | bool
    #|		}
    #|	}
    #|}
    #|prod: #Config & {
    #|	app: {
    #|		name: "billing"
    #|		http: {
    #|			host: "0.0.0.0"
    #|			port: 8080
    #|		}
    #|		log: {
    #|			level: "debug"
    #|			json:  true
    #|		}
    #|	}
    #|}
    #|
  let res = @trim.trim_source(src).unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_true(res.trimmed.contains("name: \"billing\""))
  assert_true(res.trimmed.contains("level: \"debug\""))
  assert_false(res.trimmed.contains("host: \"0.0.0.0\""))
  assert_false(res.trimmed.contains("port: 8080"))
  assert_false(res.trimmed.contains("json: true"))
  assert_false(res.trimmed.contains("http: {}"))
  assert_pkg_equiv([src], [res.trimmed])
}

///|
test "trim_source pattern constraints and aliased pattern constraints" {
  let pat_src =
    #|services: [string]: {
    #|	kind:    *"svc" | string
    #|	enabled: true
    #|}
    #|services: auth: {
    #|	kind:    "svc"
    #|	enabled: true
    #|	port:    8080
    #|}
    #|services: worker: {
    #|	kind:    "batch"
    #|	enabled: true
    #|	port:    9090
    #|}
    #|
  let r1 = @trim.trim_source(pat_src).unwrap()
  assert_true(r1.changed)
  assert_true(r1.proof_verified)
  assert_true(
    r1.trimmed.contains("port:    8080") || r1.trimmed.contains("port: 8080"),
  )
  assert_true(
    r1.trimmed.contains("kind:    \"batch\"") ||
    r1.trimmed.contains("kind: \"batch\""),
  )
  assert_false(r1.trimmed.contains("kind:    \"svc\""))
  assert_false(r1.trimmed.contains("kind: \"svc\""))
  assert_pkg_equiv([pat_src], [r1.trimmed])

  let alias_src =
    #|endpoints: [Name=string]: {
    #|	name: Name
    #|	port: *80 | int
    #|	host: string
    #|}
    #|endpoints: web: {
    #|	name: "web"
    #|	port: 80
    #|	host: "web.internal"
    #|}
    #|endpoints: admin: {
    #|	name: "admin"
    #|	port: 8443
    #|	host: "admin.internal"
    #|}
    #|
  let r2 = @trim.trim_source(alias_src).unwrap()
  assert_true(r2.changed)
  assert_true(r2.proof_verified)
  assert_true(r2.trimmed.contains("host: \"web.internal\""))
  assert_true(r2.trimmed.contains("port: 8443"))
  assert_true(r2.trimmed.contains("host: \"admin.internal\""))
  assert_false(r2.trimmed.contains("name: \"web\""))
  assert_false(r2.trimmed.contains("name: \"admin\""))
  assert_false(r2.trimmed.contains("port: 80"))
  assert_pkg_equiv([alias_src], [r2.trimmed])
}

///|
test "trim_source comprehension implied fields" {
  let src =
    #|base: {
    #|	alpha: 1
    #|	beta:  2
    #|}
    #|derived: {
    #|	for k, v in base {
    #|		(k): v * 10
    #|	}
    #|}
    #|derived: {
    #|	alpha: 10
    #|	beta:  20
    #|	gamma: 30
    #|}
    #|
  let res = @trim.trim_source(src).unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_true(res.trimmed.contains("gamma: 30"))
  assert_false(res.trimmed.contains("alpha: 10"))
  assert_false(res.trimmed.contains("beta: 20"))
  assert_pkg_equiv([src], [res.trimmed])
}

///|
test "trim_source preserves non-default override, defs, hidden, let, optional, required, attrs" {
  let override_src =
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|}
    #|api: #Service & {
    #|	name: "api"
    #|	port: 9090
    #|}
    #|
  let r1 = @trim.trim_source(override_src).unwrap()
  assert_false(r1.changed)
  assert_eq(r1.trimmed, override_src)

  let keep_src =
    #|#Base: {
    #|	port: *8080 | int
    #|	_h:   "same"
    #|	#Inner: {
    #|		a: 1
    #|	}
    #|	opt?: "x"
    #|	req!: string
    #|	val:  int
    #|}
    #|app: #Base & {
    #|	let local = 42
    #|	_h: "same"
    #|	#Inner: {
    #|		a: 1
    #|	}
    #|	opt?: "x"
    #|	req!: string
    #|	req:  "ok"
    #|	port: 8080
    #|	val:  local
    #|}
    #|
  let r2 = @trim.trim_source(keep_src).unwrap()
  assert_true(r2.changed)
  assert_true(r2.proof_verified)
  assert_true(r2.trimmed.contains("let local"))
  assert_true(r2.trimmed.contains("_h:"))
  assert_true(r2.trimmed.contains("#Inner:"))
  assert_true(r2.trimmed.contains("opt?:"))
  assert_true(r2.trimmed.contains("req!:"))
  assert_true(r2.trimmed.contains("req:"))
  assert_true(r2.trimmed.contains("val:"))
  assert_false(r2.trimmed.contains("port: 8080"))

  let attr_src =
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|	env:  *"prod" | string
    #|}
    #|api: #Service & {
    #|	name: "api"
    #|	port: 8080 @keep()
    #|	env:  "prod"
    #|}
    #|
  let r3 = @trim.trim_source(attr_src).unwrap()
  assert_true(r3.changed)
  assert_eq(r3.removed_paths, ["api.env"])
  assert_true(r3.trimmed.contains("port: 8080"))
  assert_true(r3.trimmed.contains("@keep()"))
  assert_false(r3.trimmed.contains("env:  \"prod\""))
  assert_pkg_equiv([attr_src], [r3.trimmed])
}

///|
test "trim_sources preserves duplicate concrete siblings across files" {
  let a = "x: 1\na: \"left\"\n"
  let b = "x: 1\nb: \"right\"\n"
  let res = @trim.trim_sources([("a.cue", a), ("b.cue", b)]).unwrap()
  assert_false(res.changed)
  assert_true(res.proof_verified)
  assert_eq(res.files[0].trimmed, a)
  assert_eq(res.files[1].trimmed, b)

  // Nested concrete duplicates are also preserved.
  let na = "cfg: {\n\tx: 1\n\ta: true\n}\n"
  let nb = "cfg: {\n\tx: 1\n\tb: true\n}\n"
  let res2 = @trim.trim_sources([("a.cue", na), ("b.cue", nb)]).unwrap()
  assert_false(res2.changed)

  // Type constraint `x: int` is not deleted in favor of `x: 1`.
  let tc = "x: int\n"
  let tv = "x: 1\n"
  let res3 = @trim.trim_sources([("schema.cue", tc), ("data.cue", tv)]).unwrap()
  assert_false(res3.changed)
}

///|
test "trim_source comment preservation and targeted comment removal" {
  let src =
    #|// Service configuration schema
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|}
    #|
    #|// Production API instance
    #|api: #Service & {
    #|	// Keep service name comment
    #|	name: "api" // inline name comment
    #|	port: 8080
    #|}
    #|
  let res = @trim.trim_source(src).unwrap()
  assert_true(res.changed)
  assert_true(res.trimmed.contains("// Service configuration schema"))
  assert_true(res.trimmed.contains("// Production API instance"))
  assert_true(res.trimmed.contains("// Keep service name comment"))
  assert_true(res.trimmed.contains("// inline name comment"))
  assert_false(res.trimmed.contains("port: 8080"))

  // Comments directly attached to a removed field or inside a removed block are removed,
  // while blank-line-separated section comments are preserved.
  let doc_src =
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|	tls: {
    #|		enabled: *false | bool
    #|	}
    #|}
    #|api: #Service & {
    #|	// Section header
    #|
    #|	// Doc for removed port
    #|	port: 8080 // inline port comment
    #|	tls: {
    #|		// inner tls comment
    #|		enabled: false
    #|	} // trailing tls comment
    #|	name: "api"
    #|}
    #|
  let res2 = @trim.trim_source(doc_src).unwrap()
  assert_true(res2.changed)
  assert_true(res2.trimmed.contains("// Section header"))
  assert_false(res2.trimmed.contains("Doc for removed port"))
  assert_false(res2.trimmed.contains("inline port comment"))
  assert_false(res2.trimmed.contains("inner tls comment"))
  assert_false(res2.trimmed.contains("trailing tls comment"))
  assert_true(res2.trimmed.contains("name: \"api\""))
}

///|
test "trim_source lists, chained labels, computed expr, closed optional struct, multiple instances" {
  let list_src =
    #|#Config: {
    #|	ports:  *[80, 443] | [...int]
    #|	fixed:  ["core"]
    #|	custom: *[1] | [...int]
    #|}
    #|cfg: #Config & {
    #|	ports:  [80, 443]
    #|	fixed:  ["core"]
    #|	custom: [9000, 9001]
    #|}
    #|
  let rl = @trim.trim_source(list_src).unwrap()
  assert_eq(rl.removed_paths, ["cfg.ports", "cfg.fixed"])
  assert_true(rl.trimmed.contains("custom: [9000, 9001]"))
  assert_false(rl.trimmed.contains("ports: [80, 443]"))
  assert_pkg_equiv([list_src], [rl.trimmed])

  let chained_src =
    #|#Spec: a: b: {
    #|	c: *1 | int
    #|	d: string
    #|}
    #|x: #Spec & {
    #|	a: b: c: 1
    #|	a: b: d: "keep"
    #|}
    #|
  let rc = @trim.trim_source(chained_src).unwrap()
  assert_true(rc.trimmed.contains("d: \"keep\""))
  assert_false(rc.trimmed.contains("c: 1"))
  assert_pkg_equiv([chained_src], [rc.trimmed])

  let calc_src =
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|}
    #|api: #Service & {
    #|	name: "calc"
    #|	port: 8000 + 80
    #|}
    #|
  let rcalc = @trim.trim_source(calc_src).unwrap()
  assert_true(rcalc.trimmed.contains("name: \"calc\""))
  assert_false(rcalc.trimmed.contains("8000 + 80"))
  assert_pkg_equiv([calc_src], [rcalc.trimmed])

  let opt_struct_src =
    #|#Sub: {
    #|	env:    *"prod" | string
    #|	region: string
    #|}
    #|#App: {
    #|	sub?: #Sub
    #|}
    #|app: #App & {
    #|	sub: {
    #|		env:    "prod"
    #|		region: "us-east-1"
    #|	}
    #|}
    #|
  let ro = @trim.trim_source(opt_struct_src).unwrap()
  assert_eq(ro.removed_paths, ["app.sub.env"])
  assert_true(ro.trimmed.contains("region: \"us-east-1\""))
  assert_false(ro.trimmed.contains("env: \"prod\""))
  assert_pkg_equiv([opt_struct_src], [ro.trimmed])

  let multi_src =
    #|#Svc: {
    #|	name: string
    #|	port: *8080 | int
    #|	tls:  *false | bool
    #|}
    #|svcA: #Svc & {
    #|	name: "a"
    #|	port: 8080
    #|	tls:  false
    #|}
    #|svcB: #Svc & {
    #|	name: "b"
    #|	port: 9090
    #|	tls:  false
    #|}
    #|
  let rm = @trim.trim_source(multi_src).unwrap()
  assert_eq(rm.removed_paths, ["svcA.port", "svcA.tls", "svcB.tls"])
  assert_true(rm.trimmed.contains("port: 9090"))
  assert_false(rm.trimmed.contains("port: 8080"))
  assert_false(rm.trimmed.contains("tls: false"))
  assert_pkg_equiv([multi_src], [rm.trimmed])
}

///|
test "trim_against_schema trims data against read-only schema" {
  let schema =
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|}
    #|api: #Service
    #|
  let data =
    #|api: {
    #|	name: "api"
    #|	port: 8080
    #|}
    #|
  let res = @trim.trim_against_schema(schema, data, data_path="data.cue").unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_eq(res.path, "data.cue")
  assert_true(res.trimmed.contains("name: \"api\""))
  assert_false(res.trimmed.contains("port: 8080"))
  assert_pkg_equiv([schema, data], [schema, res.trimmed])
}

///|
test "trim_package handles multi-package modules and ancestor read-only files" {
  let files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "schema/service.cue", "package schema\n\n#Service: {\n\tname: string\n\tport: *8080 | int\n}\n",
    ),
    (
      "defaults/net.cue", "package defaults\n\n#Net: {\n\tbind:      *\"0.0.0.0\" | string\n\ttimeoutMs: *5000 | int\n}\n",
    ),
    (
      "app/main.cue",
      (
        #|package app
        #|
        #|import (
        #|	"example.com/app/schema"
        #|	"example.com/app/defaults"
        #|)
        #|
        #|service: schema.#Service & {
        #|	name: "orders"
        #|	port: 8080
        #|}
        #|net: defaults.#Net & {
        #|	bind:      "0.0.0.0"
        #|	timeoutMs: 3000
        #|}
        #|
      ),
    ),
  ]
  let fs = @modsys.MemoryFs::from_files(files).to_module_fs()
  let res = @trim.trim_package(fs, "./app").unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_eq(res.files.length(), 1)
  assert_eq(res.files[0].path, "app/main.cue")
  assert_true(res.files[0].trimmed.contains("\"orders\""))
  assert_true(res.files[0].trimmed.contains("timeoutMs: 3000"))
  assert_false(res.files[0].trimmed.contains("port: 8080"))
  assert_false(res.files[0].trimmed.contains("bind:"))

  // Ancestor inherited file is treated as read-only; only target_dir file appears in result.
  let anc_files : Array[(String, String)] = [
    ("cue.mod/module.cue", "module: \"example.com/anc@v0\"\n"),
    (
      "parent.cue", "package sub\n\n#Cfg: {\n\tname: string\n\tport: *8080 | int\n}\n",
    ),
    (
      "sub/main.cue", "package sub\n\nsvc: #Cfg & {\n\tport: 8080\n\tname: \"x\"\n}\n",
    ),
  ]
  let fs2 = @modsys.MemoryFs::from_files(anc_files).to_module_fs()
  let res2 = @trim.trim_package(fs2, "sub").unwrap()
  assert_true(res2.changed)
  assert_eq(res2.files.length(), 1)
  assert_eq(res2.files[0].path, "sub/main.cue")
  assert_false(res2.files[0].trimmed.contains("port: 8080"))
  assert_true(res2.files[0].trimmed.contains("name: \"x\""))

  // Root `.` package with cue.mod/module.cue (`s10_trim_cue_mod_dot_package`)
  let dot_files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "schema.cue", "package app\n\n#Endpoint: {\n\thost: string\n\tport: *443 | int\n}\n",
    ),
    (
      "prod.cue", "package app\n\napi: #Endpoint & {\n\thost: \"api.example.com\"\n\tport: 443\n}\n",
    ),
  ]
  let fs3 = @modsys.MemoryFs::from_files(dot_files).to_module_fs()
  let res3 = @trim.trim_package(fs3, ".").unwrap()
  assert_true(res3.changed)
  assert_true(res3.proof_verified)
  assert_eq(res3.files.length(), 2)
  assert_eq(res3.files[0].path, "prod.cue")
  assert_true(res3.files[0].changed)
  assert_true(res3.files[0].trimmed.contains("host: \"api.example.com\""))
  assert_false(res3.files[0].trimmed.contains("port: 443"))
  assert_eq(res3.files[1].path, "schema.cue")
  assert_false(res3.files[1].changed)
}

///|
test "unified_diff produces deterministic diffs and empty string when unchanged" {
  assert_eq(@trim.unified_diff("main.cue", "a: 1\n", "a: 1\n"), "")
  let orig = "a: 1\nb: 2\nc: 3\n"
  let trimmed = "a: 1\nc: 3\n"
  let diff = @trim.unified_diff("main.cue", orig, trimmed)
  assert_eq(
    diff, "--- a/main.cue\n+++ b/main.cue\n@@ -1,3 +1,2 @@\n a: 1\n-b: 2\n c: 3\n",
  )
  // Multi-hunk diff when changes are separated by >6 context lines.
  let multi_a = "l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\n"
  let multi_b = "L1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nL11\n"
  let mdiff = @trim.unified_diff("m.cue", multi_a, multi_b)
  assert_true(mdiff.contains("@@ -1,4 +1,4 @@"))
  assert_true(mdiff.contains("@@ -8,4 +8,4 @@"))
  // Trailing newline only change still produces a valid non-empty diff.
  let nl_diff = @trim.unified_diff("n.cue", "a: 1\n", "a: 1")
  assert_true(nl_diff.contains("--- a/n.cue"))
  assert_true(nl_diff.contains("\\ No newline at end of file"))
  // Bounded diff aborts early on oversized lines without copying huge lines
  let spaces = StringBuilder()
  for _ in 0..<200000 {
    spaces.write_char(' ')
  }
  let huge_old = "a: 1\nb:" + spaces.to_string() + "2\n"
  match @trim.unified_diff_bounded("huge.cue", huge_old, "a: 1\n", 64) {
    Err(OutputBytesExceeded(_, 64)) => ()
    Err(other) => fail("unexpected LimitError: " + other.message())
    Ok(_) => fail("expected OutputBytesExceeded(64)")
  }
  match @trim.unified_diff_bounded("huge.cue", huge_old, "a: 1\n", 10) {
    Err(OutputBytesExceeded(_, 10)) => ()
    Err(other) =>
      fail("unexpected LimitError for small header: " + other.message())
    Ok(_) => fail("expected OutputBytesExceeded(10)")
  }
  assert_eq(
    @trim.unified_diff_bounded("main.cue", orig, trimmed, 512),
    Ok(diff),
  )
}

///|
test "trim fails closed on syntax, eval, module, and resource limit errors" {
  match @trim.trim_source("a: \"unterminated", path="bad.cue") {
    Err(errs) => {
      assert_eq(errs[0].kind, SyntaxError)
      assert_eq(errs[0].path, "bad.cue")
    }
    Ok(_) => fail("expected SyntaxError")
  }
  match @trim.trim_source("a: 1 & 2\n", path="broken.cue") {
    Err(errs) => assert_eq(errs[0].kind, EvalError)
    Ok(_) => fail("expected EvalError")
  }
  let stdlib_bad =
    #|import "strings"
    #|a: strings.MinRunes(3) & "ab"
    #|
  match @trim.trim_source(stdlib_bad, path="stdlib_bad.cue") {
    Err(errs) => assert_eq(errs[0].kind, EvalError)
    Ok(_) => fail("expected EvalError on determined stdlib constraint")
  }
  // Probe bounds: max_probes=0 leaves unchanged, max_probes=-1 fails closed with ResourceLimit.
  let trimmable = "#S: { a: *1 | int, b: *2 | int }\nx: #S & { a: 1, b: 2 }\n"
  let p0 = @trim.trim_sources([("main.cue", trimmable)], options={
    ..@trim.TrimOptions::default(),
    max_probes: 0,
  }).unwrap()
  assert_false(p0.changed)
  assert_eq(p0.probes_used, 0)
  assert_true(p0.proof_verified)
  let p1 = @trim.trim_sources([("main.cue", trimmable)], options={
    ..@trim.TrimOptions::default(),
    max_probes: 1,
  }).unwrap()
  assert_true(p1.changed)
  assert_eq(p1.probes_used, 1)
  assert_true(p1.proof_verified)
  assert_true(p1.files[0].trimmed.contains("b: 2"))
  assert_false(p1.files[0].trimmed.contains("a: 1"))
  match
    @trim.trim_source(trimmable, options={
      ..@trim.TrimOptions::default(),
      max_probes: -1,
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for negative max_probes")
  }
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 10,
  }
  match
    @trim.trim_source(trimmable, options={
      ..@trim.TrimOptions::default(),
      limits: tight_limits,
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for max_source_bytes")
  }
  let empty_fs = @modsys.MemoryFs::new().to_module_fs()
  match @trim.trim_package(empty_fs, "missing") {
    Err(errs) => assert_eq(errs[0].kind, ModuleError)
    Ok(_) => fail("expected ModuleError for missing package dir")
  }
}
