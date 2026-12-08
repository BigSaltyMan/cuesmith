///|
fn lookup_field(val : @eval.Value, name : String) -> @eval.Value? {
  match val {
    Struct(s) => {
      for f in s.fields {
        if f.kind == Regular && f.name == name {
          return Some(f.value)
        }
      }
      None
    }
    _ => None
  }
}

///|
test "is_stdlib_import matches exact 22 CUE stdlib packages" {
  let stdlib = [
    "strings", "list", "math", "math/bits", "struct", "regexp", "strconv", "path",
    "encoding/json", "encoding/yaml", "encoding/base64", "encoding/hex", "encoding/csv",
    "net", "time", "crypto/md5", "crypto/sha1", "crypto/sha256", "crypto/sha512",
    "crypto/hmac", "uuid", "html",
  ]
  assert_eq(stdlib.length(), 22)
  for pkg in stdlib {
    assert_true(@modsys.is_stdlib_import(pkg))
    assert_false(@modsys.is_stdlib_import("\{pkg}:custom"))
  }
  assert_true(@modsys.is_stdlib_import("crypto/sha256"))
  assert_false(@modsys.is_stdlib_import("example.com/strings"))
  assert_false(@modsys.is_stdlib_import("example.com/pkg"))
  assert_false(@modsys.is_stdlib_import("tool/exec"))
  assert_false(@modsys.is_stdlib_import(""))
}

///|
test "parse_package_target splits :pkg safely across POSIX and Windows paths" {
  assert_eq(@modsys.parse_package_target("."), Ok((".", None)))
  assert_eq(@modsys.parse_package_target("app/sub"), Ok(("app/sub", None)))
  assert_eq(
    @modsys.parse_package_target("app/sub:api"),
    Ok(("app/sub", Some("api"))),
  )
  assert_eq(@modsys.parse_package_target("./a:b"), Ok(("./a", Some("b"))))
  assert_eq(@modsys.parse_package_target("C:\\foo"), Ok(("C:\\foo", None)))
  assert_eq(@modsys.parse_package_target("C:/foo"), Ok(("C:/foo", None)))
  assert_eq(
    @modsys.parse_package_target("C:\\foo\\bar:api"),
    Ok(("C:\\foo\\bar", Some("api"))),
  )
  assert_eq(
    @modsys.parse_package_target("C:/foo/bar:api"),
    Ok(("C:/foo/bar", Some("api"))),
  )
  assert_eq(@modsys.parse_package_target("C:foo"), Ok(("C:foo", None)))

  // Invalid targets
  assert_eq(
    @modsys.parse_package_target("").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("app\u{0000}x").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target(":pkg").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("dir:").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("dir:a:b").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("C:\\dir:a:b").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("dir:123").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("dir:_").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("dir:#Def").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("dir:true").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
}

///|
test "parse_module_manifest validates module path, @vN suffix, and language.version" {
  let ok1 = @modsys.parse_module_manifest(
    "module: \"example.com/app@v2\"\nlanguage: {\n  version: \"v0.9.0\"\n}\n",
    root_dir="/repo",
  ).unwrap()
  assert_eq(ok1.root_dir, "/repo")
  assert_eq(ok1.raw_module, "example.com/app@v2")
  assert_eq(ok1.import_prefix, "example.com/app")
  assert_eq(ok1.major_version, Some("v2"))
  assert_eq(ok1.language_version, Some("v0.9.0"))

  let ok0 = @modsys.parse_module_manifest("module: \"example.com/zero@v0\"").unwrap()
  assert_eq(ok0.import_prefix, "example.com/zero")
  assert_eq(ok0.major_version, Some("v0"))
  assert_eq(ok0.language_version, None)

  // Invalid manifests
  let bad_cases = [
    "language: { version: \"v0.9.0\" }", // missing module
     "module?: \"example.com/a\"", // optional module
     "module: string", // non-concrete
     "module: \"\"", // empty
     "module: \"example.com/./a\"", // dot segment
     "module: \"example.com/../a\"", // dotdot segment
     "module: \"example.com\\\\a\"", // backslash
     "module: \"example.com/a b\"", // whitespace
     "module: \"example.com/a:b\"", // colon
     "module: \"example.com/a@v01\"", // non-canonical version
     "module: \"example.com/a@v\"", // empty digits
     "module: \"example.com/a@1\"", // missing v
     "module: \"example.com/a@v1@v2\"", // multiple @
     "module: \"example.com/a\"\nlanguage: \"v0.9.0\"", // non-struct language
     "module: \"example.com/a\"\nlanguage: { version: 123 }", // non-string version
     "module: \"example.com/a\"\nlanguage: { version: \"\" }", // empty version
  ]
  for src in bad_cases {
    assert_eq(
      @modsys.parse_module_manifest(src).map_err(fn(e) { e.kind }),
      Err(InvalidManifest),
    )
  }
}

///|
test "resolve_package & eval_package: multi-file, package selection, ancestor inheritance, diamond DAG, vendored deps" {
  let mem = @modsys.MemoryFs::from_files([
    (
      "/mod/cue.mod/module.cue", "module: \"example.com/acme@v1\"\nlanguage: { version: \"v0.9.0\" }\n",
    ),
    // Ancestor file for `package app` at module root
    (
      "/mod/anc.cue", "package app\nanc_shared: \"from-root\"\n#Base: { env: string }\n",
    ),
    // Unrelated package at module root should NOT be inherited
    ("/mod/other.cue", "package other\nother_only: 123\n"),
    // Dotfile, *_tool.cue, and packageless file must be ignored
    ("/mod/app/.ignored.cue", "package app\nbad_conflict: 1 & 2\n"),
    ("/mod/app/gen_tool.cue", "package app\ntool_only: 1 & 2\n"),
    ("/mod/app/notes.cue", "no_pkg_clause: 1 & 2\n"),
    // Ambiguity tie-breaker: `app` has both `package app` and `package extra`
    (
      "/mod/app/main.cue",
      (
        #|package app
        #|import (
        #|  "example.com/acme/mid1"
        #|  "example.com/acme/mid2"
        #|  "vendor.org/lib:vlib"
        #|  "strings"
        #|)
        #|from_anc: anc_shared
        #|cfg: #Base & { env: strings.ToUpper(mid1.tag) }
        #|m1: mid1.val
        #|m2: mid2.val
        #|v: vlib.msg
      ),
    ),
    ("/mod/app/extra.cue", "package extra\nextra_val: 77\n"),
    // Diamond DAG: mid1 -> leaf, mid2 -> leaf
    (
      "/mod/leaf/leaf.cue",
      (
        #|package leaf
        #|_secret: "hidden"
        #|base_num: 10
        #|#LeafDef: { ok: bool | *true }
      ),
    ),
    (
      "/mod/mid1/mid1.cue",
      (
        #|package mid1
        #|import "example.com/acme/leaf"
        #|tag: "prod"
        #|val: leaf.base_num + 1
      ),
    ),
    (
      "/mod/mid2/mid2.cue",
      (
        #|package mid2
        #|import "example.com/acme/leaf"
        #|val: leaf.base_num + 2
      ),
    ),
    // Vendored dependency under cue.mod/pkg with non-default package name `vlib`
    (
      "/mod/cue.mod/pkg/vendor.org/lib/lib.cue", "package vlib\nmsg: \"vendored-ok\"\n",
    ),
  ])
  let fs = mem.to_module_fs()
  // Direct directory resolution without `:pkg` must fail closed with AmbiguousPackage (matching cue v0.12.1)
  assert_eq(
    @modsys.resolve_package(fs, "/mod/app").map_err(fn(es) { es[0].kind }),
    Err(AmbiguousPackage),
  )
  // Resolve with explicit `pkg_name="app"` (and confirm unqualified `import` still works when target dir also has `package extra`)
  let graph = @modsys.resolve_package(fs, "/mod/app", pkg_name="app").unwrap()
  assert_eq(graph.root.pkg_name, "app")
  assert_eq(graph.root.import_path, Some("example.com/acme/app"))
  // Ancestor file comes before child file
  assert_eq(graph.root.files.length(), 2)
  assert_eq(graph.root.files[0].path, "/mod/anc.cue")
  assert_eq(graph.root.files[1].path, "/mod/app/main.cue")
  // Diamond DAG: leaf emitted only once, before mid1 & mid2
  assert_eq(graph.deps.length(), 4)
  assert_eq(graph.deps[0].import_path, "example.com/acme/leaf")
  assert_eq(graph.deps[1].import_path, "example.com/acme/mid1")
  assert_eq(graph.deps[2].import_path, "example.com/acme/mid2")
  assert_eq(graph.deps[3].import_path, "vendor.org/lib")
  assert_eq(graph.deps[3].pkg_name, "vlib")

  // Evaluate package with explicit `pkg_name="app"` and also verify unqualified import of multi-pkg dir
  let val = @modsys.eval_package(fs, "/mod/app", pkg_name="app").unwrap()
  assert_eq(lookup_field(val, "from_anc"), Some(String("from-root")))
  assert_eq(lookup_field(val, "m1"), Some(Int(11N)))
  assert_eq(lookup_field(val, "m2"), Some(Int(12N)))
  assert_eq(lookup_field(val, "v"), Some(String("vendored-ok")))
  assert_eq(
    lookup_field(lookup_field(val, "cfg").unwrap(), "env"),
    Some(String("PROD")),
  )
  let imp_multi_fs = @modsys.MemoryFs::from_files([
    ("/m/cue.mod/module.cue", "module: \"example.com/app\""),
    ("/m/alpha/a.cue", "package alpha\nx: 1"),
    ("/m/alpha/b.cue", "package beta\ny: 2"),
    (
      "/m/caller/c.cue", "package caller\nimport \"example.com/app/alpha\"\nout: alpha.x",
    ),
  ]).to_module_fs()
  assert_eq(
    lookup_field(
      @modsys.eval_package(imp_multi_fs, "/m/caller").unwrap(),
      "out",
    ),
    Some(Int(1N)),
  )

  // Explicit pkg_name selects `extra`
  let extra_val = @modsys.eval_package(fs, "/mod/app", pkg_name="extra").unwrap()
  assert_eq(lookup_field(extra_val, "extra_val"), Some(Int(77N)))

  // Expression evaluation on package
  let expr = @syntax.parse_expr("m1 + m2").unwrap()
  assert_eq(
    @modsys.eval_package(fs, "/mod/app", pkg_name="app", expr~),
    Ok(Int(23N)),
  )

  // AmbiguousPackage when directory basename doesn't match any package
  let ambig_fs = @modsys.MemoryFs::from_files([
    ("/m/cue.mod/module.cue", "module: \"example.com/x\""),
    ("/m/dir/a.cue", "package foo\na: 1"),
    ("/m/dir/b.cue", "package bar\nb: 2"),
  ]).to_module_fs()
  assert_eq(
    @modsys.resolve_package(ambig_fs, "/m/dir").map_err(fn(es) { es[0].kind }),
    Err(AmbiguousPackage),
  )

  // EmptyPackage & PackageMismatch
  let empty_fs = @modsys.MemoryFs::from_files([
    ("/m/cue.mod/module.cue", "module: \"example.com/x\""),
    ("/m/empty/nopkg.cue", "x: 1"),
  ]).to_module_fs()
  assert_eq(
    @modsys.resolve_package(empty_fs, "/m/empty").map_err(fn(es) { es[0].kind }),
    Err(EmptyPackage),
  )
  assert_eq(
    @modsys.resolve_package(ambig_fs, "/m/dir", pkg_name="baz").map_err(fn(es) {
      es[0].kind
    }),
    Err(PackageMismatch),
  )
}

///|
test "resolve_package security: cycles, traversal, symlinks, unused imports, and resource limits" {
  // 1. Cycle back to root package
  let cycle_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/cyc\""),
    ("a/a.cue", "package a\nimport \"example.com/cyc/b\"\nx: b.y\n"),
    ("b/b.cue", "package b\nimport \"example.com/cyc/a\"\ny: a.x\n"),
  ]).to_module_fs()
  match @modsys.resolve_package(cycle_fs, "a") {
    Ok(_) => fail("expected ImportCycle")
    Err(errs) => {
      assert_eq(errs[0].kind, ImportCycle)
      assert_eq(
        errs[0].message,
        "import cycle detected: example.com/cyc/a -> example.com/cyc/b -> example.com/cyc/a",
      )
    }
  }

  // 2. Unused invalid / missing / traversal / stdlib:qual imports must be caught eagerly
  let unused_rel = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\""),
    ("app/main.cue", "package app\nimport \"./local\"\nx: 1\n"),
  ]).to_module_fs()
  assert_eq(
    @modsys.resolve_package(unused_rel, "app").map_err(fn(es) { es[0].kind }),
    Err(InvalidImport),
  )

  let unused_trav = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\""),
    ("app/main.cue", "package app\nimport \"../secret\"\nx: 1\n"),
  ]).to_module_fs()
  assert_eq(
    @modsys.resolve_package(unused_trav, "app").map_err(fn(es) { es[0].kind }),
    Err(PathEscape),
  )

  let cue_mod_escape = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\""),
    (
      "app/main.cue", "package app\nimport \"example.com/app/cue.mod/pkg/x\"\nx: 1\n",
    ),
  ]).to_module_fs()
  assert_eq(
    @modsys.resolve_package(cue_mod_escape, "app").map_err(fn(es) { es[0].kind }),
    Err(PathEscape),
  )

  let stdlib_qual = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\""),
    ("app/main.cue", "package app\nimport \"strings:bad\"\nx: 1\n"),
  ]).to_module_fs()
  assert_eq(
    @modsys.resolve_package(stdlib_qual, "app").map_err(fn(es) { es[0].kind }),
    Err(InvalidImport),
  )

  // 3. Symlinks rejected fail-closed (file, dir with descendant, ancestor, cue.mod)
  let sym_file_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\""),
    ("app/main.cue", "package app\nx: 1\n"),
  ])
  sym_file_mem.add_symlink("app/evil.cue")
  assert_eq(
    @modsys.resolve_package(sym_file_mem.to_module_fs(), "app").map_err(fn(es) {
      es[0].kind
    }),
    Err(SymlinkRejected),
  )

  let sym_dir_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\""),
    ("app/sub/main.cue", "package sub\nx: 1\n"),
  ])
  sym_dir_mem.add_symlink("app")
  assert_eq(
    @modsys.resolve_package(sym_dir_mem.to_module_fs(), "app/sub").map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(SymlinkRejected),
  )

  // 4. Resource limits: max_import_depth, max_packages, max_files, max_dir_entries
  let chain_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/ch\""),
    ("a/a.cue", "package a\nimport \"example.com/ch/b\"\nx: b.y\n"),
    ("b/b.cue", "package b\nimport \"example.com/ch/c\"\ny: c.z\n"),
    ("c/c.cue", "package c\nz: 42\n"),
  ]).to_module_fs()
  let depth_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_import_depth: 1,
  }
  assert_eq(
    @modsys.resolve_package(chain_fs, "a", limits=depth_lim).map_err(fn(es) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )
  let pkg_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_packages: 2,
  }
  assert_eq(
    @modsys.resolve_package(chain_fs, "a", limits=pkg_lim).map_err(fn(es) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )
  let file_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_files: 2,
  }
  assert_eq(
    @modsys.resolve_package(chain_fs, "a", limits=file_lim).map_err(fn(es) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )
  let dir_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_dir_entries: 0,
  }
  assert_eq(
    @modsys.resolve_package(chain_fs, "a", limits=dir_lim).map_err(fn(es) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )
}

///|
test "resolve_files_imports fast-path makes zero FS calls for stdlib-only files" {
  let poison_fs : @modsys.ModuleFs = {
    read_file: fn(_p, _m) { Err(IoFailure("poison read_file called")) },
    list_dir: fn(_p, _m) { Err(IoFailure("poison list_dir called")) },
    path_kind: fn(_p) { Err(IoFailure("poison path_kind called")) },
  }
  let f = @syntax.parse_file(
    "package main\nimport \"strings\"\nx: strings.ToUpper(\"hi\")\n",
  ).unwrap()
  assert_eq(@modsys.resolve_files_imports(poison_fs, ["main.cue"], [f]), Ok([]))

  // Invalid import is still rejected with zero FS calls
  let bad = @syntax.parse_file("import \"./bad\"\nx: 1\n").unwrap()
  assert_eq(
    @modsys.resolve_files_imports(poison_fs, ["main.cue"], [bad]).map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(InvalidImport),
  )

  // Non-stdlib import uses FS and resolves topologically
  let mem_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/demo\""),
    ("dep/dep.cue", "package dep\nval: 9\n"),
  ]).to_module_fs()
  let root_f = @syntax.parse_file(
    "package app\nimport \"example.com/demo/dep\"\nout: dep.val\n",
  ).unwrap()
  let units = @modsys.resolve_files_imports(mem_fs, ["app/main.cue"], [root_f]).unwrap()
  assert_eq(units.length(), 1)
  assert_eq(units[0].import_path, "example.com/demo/dep")
  assert_eq(units[0].pkg_name, "dep")
}

///|
test "ModError::format and ModError::to_cue_error" {
  let sp : @syntax.Span = {
    start: { offset: 0, line: 3, column: 5, },
    end: { offset: 4, line: 3, column: 9, },
  }
  let err : @modsys.ModError = {
    kind: ImportCycle,
    path: "a/a.cue",
    message: "import cycle detected: a -> a",
    span: Some(sp),
  }
  assert_eq(err.format(), "a/a.cue:3:5: import cycle detected: a -> a")
  let ce = err.to_cue_error()
  assert_eq(ce.kind, CycleError)
  assert_eq(ce.span, Some(sp))
}

///|
test "modsys extra coverage: gen/usr vendoring, cue.mod symlinks, cwd/Windows paths, eval errors, source byte limits" {
  // cue.mod/gen and cue.mod/usr vendoring + cwd relative resolution
  let vend_fs = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/ws\""),
    ("/ws/cue.mod/gen/gen.org/schema/s.cue", "package schema\n#S: { v: int }\n"),
    ("/ws/cue.mod/usr/usr.org/ext/e.cue", "package ext\ntag: \"usr\"\n"),
    (
      "/ws/svc/main.cue",
      (
        #|package svc
        #|import (
        #|  "gen.org/schema"
        #|  "usr.org/ext"
        #|)
        #|item: schema.#S & { v: 7 }
        #|t: ext.tag
      ),
    ),
  ]).to_module_fs()
  let vend_val = @modsys.eval_package(vend_fs, "svc", cwd="/ws").unwrap()
  assert_eq(
    lookup_field(lookup_field(vend_val, "item").unwrap(), "v"),
    Some(Int(7N)),
  )
  assert_eq(lookup_field(vend_val, "t"), Some(String("usr")))

  // Windows backslash paths in MemoryFs
  let win_fs = @modsys.MemoryFs::from_files([
    ("C:\\repo\\cue.mod\\module.cue", "module: \"example.com/win\""),
    ("C:\\repo\\lib\\lib.cue", "package lib\nx: 42\n"),
    (
      "C:\\repo\\app\\main.cue", "package app\nimport \"example.com/win/lib\"\nout: lib.x\n",
    ),
  ]).to_module_fs()
  let win_val = @modsys.eval_package(win_fs, "C:\\repo\\app").unwrap()
  assert_eq(lookup_field(win_val, "out"), Some(Int(42N)))

  // Symlink at cue.mod or cue.mod/module.cue rejected
  let sym_mod = @modsys.MemoryFs::from_files([
    ("app/main.cue", "package app\nx: 1"),
  ])
  sym_mod.add_symlink("cue.mod")
  assert_eq(
    @modsys.find_module_root(sym_mod.to_module_fs(), "app").map_err(fn(e) {
      e.kind
    }),
    Err(SymlinkRejected),
  )
  let sym_mod_file = @modsys.MemoryFs::from_files([
    ("app/main.cue", "package app\nx: 1"),
  ])
  sym_mod_file.add_dir("cue.mod")
  sym_mod_file.add_symlink("cue.mod/module.cue")
  assert_eq(
    @modsys.find_module_root(sym_mod_file.to_module_fs(), "app").map_err(fn(e) {
      e.kind
    }),
    Err(SymlinkRejected),
  )

  // EvalError propagation (hidden access & value conflict)
  let err_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/err\""),
    ("dep/dep.cue", "package dep\n_secret: 1\npub_v: 2\n"),
    (
      "app/main.cue", "package app\nimport \"example.com/err/dep\"\nx: dep._secret\n",
    ),
  ]).to_module_fs()
  assert_eq(
    @modsys.eval_package(err_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(EvalError),
  )

  // Cumulative max_source_bytes enforced across files
  let tight_bytes : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    eval_limits: { ..@eval.EvalLimits::default(), max_source_bytes: 40, },
  }
  assert_eq(
    @modsys.resolve_package(err_fs, "app", limits=tight_bytes).map_err(fn(es) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )

  // resolve_files_imports detects cycle back to root package
  let cyc_files_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/cf\""),
    ("b/b.cue", "package b\nimport \"example.com/cf/a\"\ny: a.x\n"),
  ]).to_module_fs()
  let root_a = @syntax.parse_file(
    "package a\nimport \"example.com/cf/b\"\nx: b.y\n",
  ).unwrap()
  assert_eq(
    @modsys.resolve_files_imports(cyc_files_fs, ["a/a.cue"], [root_a]).map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(ImportCycle),
  )

  // Cross-package pattern & aliased-pattern hidden fields never leak
  let pat_leak_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/leak\""),
    (
      "dep/dep.cue",
      (
        #|package dep
        #|m: [string]: {
        #|  a: 1
        #|  _priv: "secret"
        #|  pub: _priv
        #|}
        #|am: [K=string]: {
        #|  _priv: K
        #|  pub: _priv
        #|}
      ),
    ),
    (
      "app/main.cue",
      (
        #|package app
        #|import "example.com/leak/dep"
        #|x: dep.m & { foo: {} }
        #|y: x.foo._priv
      ),
    ),
  ]).to_module_fs()
  assert_eq(
    @modsys.eval_package(pat_leak_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(EvalError),
  )
  let aliased_leak_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/leak\""),
    (
      "dep/dep.cue",
      (
        #|package dep
        #|am: [K=string]: {
        #|  _priv: K
        #|  pub: _priv
        #|}
      ),
    ),
    (
      "app/main.cue",
      (
        #|package app
        #|import "example.com/leak/dep"
        #|x: dep.am & { bar: {} }
        #|y: x.bar._priv
      ),
    ),
  ]).to_module_fs()
  assert_eq(
    @modsys.eval_package(aliased_leak_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(EvalError),
  )
}

///|
test "wave 12: @if and @ignore file filtering across modsys packages" {
  let build_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/buildtags\""),
    ("dep/base.cue", "package dep\nbase: true\n"),
    ("dep/prod.cue", "@if(prod && !debug)\npackage dep\nenv: \"prod\"\n"),
    ("dep/ignored.cue", "@ignore()\npackage dep\nbad: 1 & 2\n"),
    (
      "app/main.cue",
      (
        #|package app
        #|import "example.com/buildtags/dep"
        #|out: dep
      ),
    ),
    (
      "app/staging.cue",
      (
        #|@if(staging || prod)
        #|package app
        #|active: true
      ),
    ),
    ("onlyignored/a.cue", "@ignore()\npackage onlyignored\na: 1\n"),
  ]).to_module_fs()
  // Default (no tags): dep excludes prod & ignored, app excludes staging
  let cfg_none = @builtins.default_eval_config()
  let v_none = @modsys.eval_package_with_config(build_fs, "app", cfg_none).unwrap()
  match v_none {
    Struct(sv) => {
      assert_eq(sv.fields.length(), 1)
      assert_eq(sv.fields[0].name, "out")
      match sv.fields[0].value {
        Struct(dep_sv) => {
          assert_eq(dep_sv.fields.length(), 1)
          assert_eq(dep_sv.fields[0].name, "base")
          assert_eq(dep_sv.fields[0].value, Bool(true))
        }
        _ => fail("expected dep Struct")
      }
    }
    _ => fail("expected app Struct")
  }
  // With -t prod: both dep/prod.cue and app/staging.cue included
  let tags_prod : Map[String, String?] = Map([])
  tags_prod.set("prod", None)
  let cfg_prod = @builtins.default_eval_config(tags=tags_prod)
  let v_prod = @modsys.eval_package_with_config(build_fs, "app", cfg_prod).unwrap()
  match v_prod {
    Struct(sv) => {
      assert_eq(sv.fields.length(), 2)
      let mut saw_active = false
      let mut saw_env = false
      for f in sv.fields {
        if f.name == "active" {
          assert_eq(f.value, Bool(true))
          saw_active = true
        } else if f.name == "out" {
          match f.value {
            Struct(dep_sv) => {
              assert_eq(dep_sv.fields.length(), 2)
              for df in dep_sv.fields {
                if df.name == "env" {
                  assert_eq(df.value, String("prod"))
                  saw_env = true
                }
              }
            }
            _ => fail("expected dep Struct")
          }
        }
      }
      assert_true(saw_active && saw_env)
    }
    _ => fail("expected app Struct")
  }
  // With -t prod -t debug: dep/prod.cue excluded again, app/staging.cue stays
  let tags_pd : Map[String, String?] = Map([])
  tags_pd.set("prod", None)
  tags_pd.set("debug", None)
  let cfg_pd = @builtins.default_eval_config(tags=tags_pd)
  let v_pd = @modsys.eval_package_with_config(build_fs, "app", cfg_pd).unwrap()
  match v_pd {
    Struct(sv) => {
      assert_eq(sv.fields.length(), 2)
      for f in sv.fields {
        if f.name == "active" {
          assert_eq(f.value, Bool(true))
        } else if f.name == "out" {
          match f.value {
            Struct(dep_sv) => assert_eq(dep_sv.fields.length(), 1)
            _ => fail("expected dep Struct")
          }
        }
      }
    }
    _ => fail("expected app Struct")
  }
  // Directory where all CUE files are excluded returns EmptyPackage
  assert_eq(
    @modsys.eval_package(build_fs, "onlyignored").map_err(fn(es) { es[0].kind }),
    Err(EmptyPackage),
  )
}
