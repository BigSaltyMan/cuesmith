///|
fn make_no_deref_fs(
  mem : @modsys.MemoryFs,
  forbidden_paths : Array[String],
) -> (@modsys.ModuleFs, Array[String]) {
  let inner = mem.to_module_fs()
  let violations : Array[String] = []
  let is_forbidden = fn(p : String) -> Bool {
    for fp in forbidden_paths {
      if p == fp || p.has_prefix(fp + "/") {
        return true
      }
    }
    false
  }
  let fs : @modsys.ModuleFs = {
    path_kind: fn(path) { (inner.path_kind)(path) },
    read_file: fn(path, max_bytes) {
      if is_forbidden(path) {
        violations.push("read_file:" + path)
      }
      (inner.read_file)(path, max_bytes)
    },
    list_dir: fn(path, max_entries) {
      if is_forbidden(path) {
        violations.push("list_dir:" + path)
      }
      (inner.list_dir)(path, max_entries)
    },
  }
  (fs, violations)
}

///|
fn make_shallow_symlink_fs(
  files : Array[(String, String)],
  symlinks : Array[String],
) -> @modsys.ModuleFs {
  // Simulates a backing OS where path_kind only marks the symlink itself
  // as SymlinkOrSpecial, while descendant paths appear as Dir/File if followed.
  let mem = @modsys.MemoryFs::from_files(files)
  let base = mem.to_module_fs()
  let sym_set : Map[String, Bool] = Map([])
  for s in symlinks {
    sym_set.set(s, true)
  }
  {
    path_kind: fn(path) {
      if sym_set.contains(path) {
        Ok(SymlinkOrSpecial)
      } else {
        (base.path_kind)(path)
      }
    },
    read_file: base.read_file,
    list_dir: base.list_dir,
  }
}

///|
test "modsys redteam: symlink escape suite fails closed without dereferencing" {
  // 1. Symlinked .cue source file in package dir (even if another valid .cue file exists)
  let sym_src_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("app/main.cue", "package app\nx: 1\n"),
    ("app/secret.cue", "package app\nleak: \"pwn\"\n"),
  ])
  sym_src_mem.add_symlink("app/secret.cue")
  let (sym_src_fs, sym_src_viol) = make_no_deref_fs(sym_src_mem, [
    "app/secret.cue",
  ])
  assert_eq(
    @modsys.resolve_package(sym_src_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_src_viol, [])

  // 1b. Symlinked .cue file of an unrelated package inside the same dir still rejected
  let sym_other_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("app/main.cue", "package app\nx: 1\n"),
    ("app/other.cue", "package other\ny: 2\n"),
  ])
  sym_other_mem.add_symlink("app/other.cue")
  let (sym_other_fs, sym_other_viol) = make_no_deref_fs(sym_other_mem, [
    "app/other.cue",
  ])
  assert_eq(
    @modsys.resolve_package(sym_other_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_other_viol, [])

  // 1c. Symlinked .cue file in ancestor dir of a nested module package
  let sym_anc_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("anc_evil.cue", "package sub\nleak: 1\n"),
    ("sub/main.cue", "package sub\nx: 2\n"),
  ])
  sym_anc_mem.add_symlink("anc_evil.cue")
  let (sym_anc_fs, sym_anc_viol) = make_no_deref_fs(sym_anc_mem, [
    "anc_evil.cue",
  ])
  assert_eq(
    @modsys.resolve_package(sym_anc_fs, "sub").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_anc_viol, [])

  // 2. Symlinked subdirectory (target itself, intermediate ancestor, and imported subdir)
  let sym_sub_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("sub/leaf/main.cue", "package leaf\nx: 1\n"),
  ])
  sym_sub_mem.add_symlink("sub")
  let (sym_sub_fs, sym_sub_viol) = make_no_deref_fs(sym_sub_mem, ["sub"])
  assert_eq(
    @modsys.resolve_package(sym_sub_fs, "sub/leaf").map_err(fn(es) {
      es[0].kind
    }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_sub_viol, [])

  // Even with a shallow OS-like path_kind that only flags the symlink node itself
  let shallow_sub_fs = make_shallow_symlink_fs(
    [
      ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
      ("sub/leaf/main.cue", "package leaf\nx: 1\n"),
    ],
    ["sub"],
  )
  assert_eq(
    @modsys.resolve_package(shallow_sub_fs, "sub/leaf").map_err(fn(es) {
      es[0].kind
    }),
    Err(SymlinkRejected),
  )

  // Imported local subdirectory is a symlink
  let sym_imp_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("app/main.cue", "package app\nimport \"example.com/rt/dep\"\nx: dep.v\n"),
    ("dep/dep.cue", "package dep\nv: 42\n"),
  ])
  sym_imp_mem.add_symlink("dep")
  let (sym_imp_fs, sym_imp_viol) = make_no_deref_fs(sym_imp_mem, ["dep"])
  assert_eq(
    @modsys.resolve_package(sym_imp_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_imp_viol, [])

  // 3. Symlinked cue.mod
  let sym_cuemod_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("app/main.cue", "package app\nimport \"example.com/rt/dep\"\nx: 1\n"),
  ])
  sym_cuemod_mem.add_symlink("cue.mod")
  let (sym_cuemod_fs, sym_cuemod_viol) = make_no_deref_fs(sym_cuemod_mem, [
    "cue.mod",
  ])
  assert_eq(
    @modsys.find_module_root(sym_cuemod_fs, "app").map_err(fn(e) { e.kind }),
    Err(SymlinkRejected),
  )
  assert_eq(
    @modsys.resolve_package(sym_cuemod_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  let parsed_app = @syntax.parse_file(
    "package app\nimport \"example.com/rt/dep\"\nx: 1\n",
  ).unwrap()
  assert_eq(
    @modsys.resolve_files_imports(sym_cuemod_fs, ["app/main.cue"], [parsed_app]).map_err(fn(
        es,
      ) {
        es[0].kind
      },
    ),
    Err(SymlinkRejected),
  )
  assert_eq(sym_cuemod_viol, [])

  // 4. Symlinked cue.mod/module.cue
  let sym_modfile_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("app/main.cue", "package app\nx: 1\n"),
  ])
  sym_modfile_mem.add_symlink("cue.mod/module.cue")
  let (sym_modfile_fs, sym_modfile_viol) = make_no_deref_fs(sym_modfile_mem, [
    "cue.mod/module.cue",
  ])
  assert_eq(
    @modsys.load_module_manifest(sym_modfile_fs, "app").map_err(fn(e) { e.kind }),
    Err(SymlinkRejected),
  )
  assert_eq(
    @modsys.resolve_package(sym_modfile_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_modfile_viol, [])

  // 5. Symlinked vendor package inside cue.mod/pkg/... (pkg dir, vendor dir, pkg file)
  let sym_vendor_dir_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("cue.mod/pkg/vendor.org/lib/lib.cue", "package lib\nval: 1\n"),
    ("app/main.cue", "package app\nimport \"vendor.org/lib\"\nx: lib.val\n"),
  ])
  sym_vendor_dir_mem.add_symlink("cue.mod/pkg/vendor.org/lib")
  let (sym_vd_fs, sym_vd_viol) = make_no_deref_fs(sym_vendor_dir_mem, [
    "cue.mod/pkg/vendor.org/lib",
  ])
  assert_eq(
    @modsys.resolve_package(sym_vd_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_vd_viol, [])

  let sym_vendor_parent_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("cue.mod/pkg/vendor.org/lib/lib.cue", "package lib\nval: 1\n"),
    ("app/main.cue", "package app\nimport \"vendor.org/lib\"\nx: lib.val\n"),
  ])
  sym_vendor_parent_mem.add_symlink("cue.mod/pkg/vendor.org")
  let (sym_vp_fs, sym_vp_viol) = make_no_deref_fs(sym_vendor_parent_mem, [
    "cue.mod/pkg/vendor.org",
  ])
  assert_eq(
    @modsys.resolve_package(sym_vp_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_vp_viol, [])

  let sym_vendor_file_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/rt\"\n"),
    ("cue.mod/pkg/vendor.org/lib/lib.cue", "package lib\nval: 1\n"),
    ("app/main.cue", "package app\nimport \"vendor.org/lib\"\nx: lib.val\n"),
  ])
  sym_vendor_file_mem.add_symlink("cue.mod/pkg/vendor.org/lib/lib.cue")
  let (sym_vf_fs, sym_vf_viol) = make_no_deref_fs(sym_vendor_file_mem, [
    "cue.mod/pkg/vendor.org/lib/lib.cue",
  ])
  assert_eq(
    @modsys.resolve_package(sym_vf_fs, "app").map_err(fn(es) { es[0].kind }),
    Err(SymlinkRejected),
  )
  assert_eq(sym_vf_viol, [])
}

///|
test "modsys redteam: traversal, NUL byte, and invalid import attacks" {
  let base_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app\"\n"),
    ("app/main.cue", "package app\nx: 1\n"),
    ("outside/secret.cue", "package secret\nkey: \"top-secret\"\n"),
  ]).to_module_fs()

  // 1. `..` escaping module root / cwd
  assert_eq(
    @modsys.resolve_package(base_fs, "../outside").map_err(fn(es) { es[0].kind }),
    Err(PathEscape),
  )
  assert_eq(
    @modsys.resolve_package(base_fs, "app/../../outside").map_err(fn(es) {
      es[0].kind
    }),
    Err(PathEscape),
  )
  assert_eq(
    @modsys.resolve_package(base_fs, "app", cwd="../outside").map_err(fn(es) {
      es[0].kind
    }),
    Err(PathEscape),
  )
  assert_eq(
    @modsys.find_module_root(base_fs, "../outside").map_err(fn(e) { e.kind }),
    Err(PathEscape),
  )
  let dummy_ast = @syntax.parse_file(
    "package app\nimport \"example.com/app/sub\"\nx: 1\n",
  ).unwrap()
  assert_eq(
    @modsys.resolve_files_imports(base_fs, ["../outside/secret.cue"], [
      dummy_ast,
    ]).map_err(fn(es) { es[0].kind }),
    Err(PathEscape),
  )
  assert_eq(
    @modsys.resolve_files_imports(
      base_fs,
      ["main.cue"],
      [dummy_ast],
      cwd="../outside",
    ).map_err(fn(es) { es[0].kind }),
    Err(PathEscape),
  )

  // 2. Embedded NUL byte `\u{00}` across all entrypoints and FS callbacks
  assert_eq(
    @modsys.resolve_package(base_fs, "app\u{00}evil").map_err(fn(es) {
      es[0].kind
    }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.resolve_package(base_fs, "app", cwd="dir\u{00}evil").map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.resolve_package(base_fs, "app", pkg_name="app\u{00}x").map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.find_module_root(base_fs, "app\u{00}x").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_package_target("app\u{00}x").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.resolve_files_imports(base_fs, ["app\u{00}x.cue"], [dummy_ast]).map_err(fn(
        es,
      ) {
        es[0].kind
      },
    ),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.resolve_files_imports(
      base_fs,
      ["app/main.cue"],
      [dummy_ast],
      cwd="ws\u{00}x",
    ).map_err(fn(es) { es[0].kind }),
    Err(InvalidPath),
  )
  assert_eq(
    @modsys.parse_module_manifest("module: \"example.com/a\u{00}b\"").map_err(fn(
      e,
    ) {
      e.kind
    }),
    Err(InvalidManifest),
  )
  assert_true((base_fs.path_kind)("app\u{00}x") is Err(_))
  assert_true((base_fs.read_file)("app\u{00}x", 1024) is Err(_))
  assert_true((base_fs.list_dir)("app\u{00}x", 1024) is Err(_))

  // 3. Invalid & traversal import paths inside CUE files
  let import_cases : Array[(String, @modsys.ModErrorKind)] = [
    ("../secret", PathEscape),
    ("example.com/app/../../secret", PathEscape),
    ("example.com/app/../sub", PathEscape),
    ("cue.mod", PathEscape),
    ("cue.mod/pkg/vendor.org/lib", PathEscape),
    ("example.com/app/cue.mod/pkg/lib", PathEscape),
    ("/abs/path", InvalidImport),
    ("bad..pkg", InvalidImport),
    ("", InvalidImport),
    ("example.com/pkg/", InvalidImport),
    ("strings/", InvalidImport),
    ("example.com//pkg", InvalidImport),
    ("./local", InvalidImport),
    (".", InvalidImport),
    ("..", PathEscape),
    ("example.com\\\\win\\\\pkg", InvalidImport),
    ("C:\\\\secret", InvalidImport),
    ("C:/secret", InvalidImport),
    ("example.com/pkg with space", InvalidImport),
    ("example.com/pkg:a:b", InvalidImport),
    ("example.com/pkg:123", InvalidImport),
    ("example.com/pkg\\u0000x", InvalidImport),
  ]
  for pair in import_cases {
    let imp_path = pair.0
    let expected_kind = pair.1
    let src = "package app\nimport \"\{imp_path}\"\nx: 1\n"
    let fs = @modsys.MemoryFs::from_files([
      ("cue.mod/module.cue", "module: \"example.com/app\"\n"),
      ("app/main.cue", src),
    ]).to_module_fs()
    let got = @modsys.resolve_package(fs, "app").map_err(fn(es) { es[0].kind })
    assert_eq(got, Err(expected_kind))

    // Also verify via resolve_files_imports
    let ast = @syntax.parse_file(src).unwrap()
    let got_files = @modsys.resolve_files_imports(fs, ["app/main.cue"], [ast]).map_err(fn(
        es,
      ) {
        es[0].kind
      },
    )
    assert_eq(got_files, Err(expected_kind))
  }
}

///|
test "modsys redteam: case-collision ambiguity and Windows separator/drive normalization" {
  // 1. Case-distinct package names in the same directory
  let case_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/case\"\n"),
    ("mixed/upper.cue", "package Foo\nv: 1\n"),
    ("mixed/lower.cue", "package foo\nv: 2\n"),
    ("Foo/upper.cue", "package Foo\nv: 10\n"),
    ("Foo/lower.cue", "package foo\nv: 20\n"),
  ]).to_module_fs()

  // Neither `Foo` nor `foo` matches `mixed` -> AmbiguousPackage
  assert_eq(
    @modsys.resolve_package(case_fs, "mixed").map_err(fn(es) { es[0].kind }),
    Err(AmbiguousPackage),
  )
  // Explicit `:pkg` disambiguates case cleanly
  let upper_g = @modsys.resolve_package(case_fs, "mixed", pkg_name="Foo").unwrap()
  assert_eq(upper_g.root.pkg_name, "Foo")
  let lower_g = @modsys.resolve_package(case_fs, "mixed", pkg_name="foo").unwrap()
  assert_eq(lower_g.root.pkg_name, "foo")
  // Unqualified multi-package directory fails closed with AmbiguousPackage even when basename matches
  assert_eq(
    @modsys.resolve_package(case_fs, "Foo").map_err(fn(es) { es[0].kind }),
    Err(AmbiguousPackage),
  )
  let tie_g = @modsys.resolve_package(case_fs, "Foo", pkg_name="Foo").unwrap()
  assert_eq(tie_g.root.pkg_name, "Foo")

  // 2. Windows drive-letter & backslash normalization edge cases
  let win_fs = @modsys.MemoryFs::from_files([
    ("C:\\repo\\cue.mod\\module.cue", "module: \"example.com/win\"\n"),
    ("C:\\repo\\dep\\dep.cue", "package dep\nval: 7\n"),
    (
      "C:\\repo\\app\\main.cue", "package app\nimport \"example.com/win/dep\"\nout: dep.val\n",
    ),
    ("C:\\repo\\app\\alt.cue", "package alt\nout: 99\n"),
  ]).to_module_fs()

  // Mixed slashes + dotdot collapsing inside drive root (with explicit `:pkg`)
  let g1 = @modsys.resolve_package(
    win_fs,
    "sub\\..\\app",
    pkg_name="app",
    cwd="C:\\repo",
  ).unwrap()
  assert_eq(g1.root.pkg_name, "app")
  assert_eq(g1.root.dir, "C:/repo/app")

  // Excess `..` from C:\repo clamps at C:/ instead of producing `..`
  let g2 = @modsys.resolve_package(
    win_fs,
    "..\\..\\..\\repo\\app",
    pkg_name="app",
    cwd="C:\\repo",
  ).unwrap()
  assert_eq(g2.root.dir, "C:/repo/app")

  // Escaping above C:/ into nonexistent C:/secret fails with PackageNotFound (not escaping to ..)
  assert_eq(
    @modsys.resolve_package(win_fs, "..\\..\\..\\secret", cwd="C:\\repo").map_err(fn(
        es,
      ) {
        es[0].kind
      },
    ),
    Err(PackageNotFound),
  )

  // parse_package_target with Windows drive paths + `:pkg` qualifier
  let (dir_p, pkg_p) = @modsys.parse_package_target("C:\\repo\\app:alt").unwrap()
  assert_eq(dir_p, "C:\\repo\\app")
  assert_eq(pkg_p, Some("alt"))
  let v_alt = @modsys.eval_package(win_fs, dir_p, pkg_name=pkg_p.unwrap()).unwrap()
  assert_eq(lookup_field(v_alt, "out"), Some(Int(99N)))

  // Drive-relative `C:foo` is preserved without misinterpreting `:foo` as qualifier
  assert_eq(@modsys.parse_package_target("C:foo"), Ok(("C:foo", None)))
  assert_eq(
    @modsys.parse_package_target("C:\\repo\\app:").map_err(fn(e) { e.kind }),
    Err(InvalidPath),
  )
}

///|
test "modsys redteam: ModLimits resource bomb guardrails and multi-hop cycle" {
  // 1. Directory entry bomb > max_dir_entries
  let dir_mem = @modsys.MemoryFs::new()
  dir_mem.add_file("cue.mod/module.cue", "module: \"example.com/bomb\"\n")
  dir_mem.add_file("pkg/main.cue", "package pkg\nx: 1\n")
  for i in 0..<12 {
    dir_mem.add_file("pkg/extra_\{i}.txt", "junk")
  }
  let dir_fs = dir_mem.to_module_fs()
  let ok_dir_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_dir_entries: 13,
  }
  assert_true(
    @modsys.resolve_package(dir_fs, "pkg", limits=ok_dir_lim) is Ok(_),
  )
  let boom_dir_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_dir_entries: 10,
  }
  assert_eq(
    @modsys.resolve_package(dir_fs, "pkg", limits=boom_dir_lim).map_err(fn(es) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )

  // 2. File count bomb > max_files
  let file_mem = @modsys.MemoryFs::new()
  file_mem.add_file("cue.mod/module.cue", "module: \"example.com/fbomb\"\n")
  for i in 0..<8 {
    file_mem.add_file("pkg/f_\{i}.cue", "package pkg\nf_\{i}: \{i}\n")
  }
  let file_fs = file_mem.to_module_fs()
  let ok_file_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_files: 8,
  }
  assert_true(
    @modsys.resolve_package(file_fs, "pkg", limits=ok_file_lim) is Ok(_),
  )
  let boom_file_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_files: 5,
  }
  assert_eq(
    @modsys.resolve_package(file_fs, "pkg", limits=boom_file_lim).map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )

  // 3. Package fanout bomb > max_packages
  let fan_mem = @modsys.MemoryFs::new()
  fan_mem.add_file("cue.mod/module.cue", "module: \"example.com/fan\"\n")
  let imp_lines = StringBuilder()
  imp_lines.write_string("package root\nimport (\n")
  for i in 0..<8 {
    imp_lines.write_string("\t\"example.com/fan/p\{i}\"\n")
    fan_mem.add_file("p\{i}/p.cue", "package p\{i}\nv: \{i}\n")
  }
  imp_lines.write_string(")\nx: p0.v\n")
  fan_mem.add_file("root/main.cue", imp_lines.to_string())
  let fan_fs = fan_mem.to_module_fs()
  let ok_pkg_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_packages: 9,
  }
  assert_true(
    @modsys.resolve_package(fan_fs, "root", limits=ok_pkg_lim) is Ok(_),
  )
  let boom_pkg_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_packages: 5,
  }
  assert_eq(
    @modsys.resolve_package(fan_fs, "root", limits=boom_pkg_lim).map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )

  // 4. Linear import depth > max_import_depth
  let depth_mem = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/depth\"\n"),
    ("p0/p.cue", "package p0\nimport \"example.com/depth/p1\"\nv: p1.v\n"),
    ("p1/p.cue", "package p1\nimport \"example.com/depth/p2\"\nv: p2.v\n"),
    ("p2/p.cue", "package p2\nimport \"example.com/depth/p3\"\nv: p3.v\n"),
    ("p3/p.cue", "package p3\nimport \"example.com/depth/p4\"\nv: p4.v\n"),
    ("p4/p.cue", "package p4\nv: 42\n"),
  ]).to_module_fs()
  let ok_depth_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_import_depth: 4,
  }
  assert_true(
    @modsys.resolve_package(depth_mem, "p0", limits=ok_depth_lim) is Ok(_),
  )
  let boom_depth_lim : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_import_depth: 3,
  }
  assert_eq(
    @modsys.resolve_package(depth_mem, "p0", limits=boom_depth_lim).map_err(fn(
      es,
    ) {
      es[0].kind
    }),
    Err(ResourceLimit),
  )

  // 5. Multi-hop import cycle: a -> b -> c -> a (and entry -> a -> b -> c -> a)
  let cyc_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/mcyc\"\n"),
    ("entry/e.cue", "package entry\nimport \"example.com/mcyc/a\"\nv: a.x\n"),
    ("a/a.cue", "package a\nimport \"example.com/mcyc/b\"\nx: b.y\n"),
    ("b/b.cue", "package b\nimport \"example.com/mcyc/c\"\ny: c.z\n"),
    ("c/c.cue", "package c\nimport \"example.com/mcyc/a\"\nz: a.x\n"),
  ]).to_module_fs()
  match @modsys.resolve_package(cyc_fs, "a") {
    Ok(_) => fail("expected multi-hop ImportCycle from a")
    Err(errs) => {
      assert_eq(errs[0].kind, ImportCycle)
      assert_eq(
        errs[0].message,
        "import cycle detected: example.com/mcyc/a -> example.com/mcyc/b -> example.com/mcyc/c -> example.com/mcyc/a",
      )
    }
  }
  match @modsys.resolve_package(cyc_fs, "entry") {
    Ok(_) => fail("expected multi-hop ImportCycle from entry")
    Err(errs) => {
      assert_eq(errs[0].kind, ImportCycle)
      assert_eq(
        errs[0].message,
        "import cycle detected: example.com/mcyc/a -> example.com/mcyc/b -> example.com/mcyc/c -> example.com/mcyc/a",
      )
    }
  }
}
