///|
fn w14_lookup_field(val : @eval.Value, name : String) -> @eval.Value? {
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
fn w14_eval_embed(
  files : Array[(String, String)],
  bytes_files~ : Array[(String, Bytes)] = [],
  target_dir~ : String = ".",
  limits? : @modsys.ModLimits,
) -> Result[@eval.Value, Array[@modsys.ModError]] {
  let mem = @modsys.MemoryFs::from_files(files)
  for pair in bytes_files {
    mem.add_bytes_file(pair.0, pair.1)
  }
  let eff_limits = limits.unwrap_or(@modsys.ModLimits::default())
  let cfg = @builtins.default_eval_config(limits=eff_limits.eval_limits)
  let graph = match
    @modsys.resolve_package_with_embed(
      mem.to_module_fs(),
      target_dir,
      limits=eff_limits,
      read_bytes=mem.read_bytes_fn(),
    ) {
    Err(es) => return Err(es)
    Ok(g) => g
  }
  let root_asts = graph.root.files.map(fn(f) { f.ast })
  let raw = @eval.eval_package_graph_with_config(graph.deps, root_asts, cfg)
  let budget = @eval.EvalBudget::new(eff_limits.eval_limits)
  let checked = @eval.validate_determined_constraints(
    raw,
    budget,
    validator?=cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(checked)
  if errs.is_empty() {
    Ok(checked)
  } else {
    Err(
      errs.map(fn(e) {
        let kind : @modsys.ModErrorKind = if e.kind == ResourceLimit {
          ResourceLimit
        } else {
          EvalError
        }
        { kind, path: target_dir, message: e.format(), span: e.span, }
      }),
    )
  }
}

///|
fn w14_assert_err_contains(
  res : Result[@eval.Value, Array[@modsys.ModError]],
  substr : String,
) -> Unit raise {
  match res {
    Ok(_) => fail("expected error containing `\{substr}`, got Ok")
    Err(errs) => {
      assert_true(errs.length() > 0)
      let joined = errs.map(fn(e) { e.format() }).join("\n")
      if !joined.contains(substr) {
        fail("expected `\{substr}` in error:\n\{joined}")
      }
    }
  }
}

///|
test "wave 14 modsys @embed: file decoding, constraints, nested structs, and subpackages" {
  let res = w14_eval_embed(
    [
      (
        "/mod/cue.mod/module.cue", "module: \"example.com/app\"\nlanguage: version: \"v0.12.0\"\n",
      ),
      ("/mod/cue.mod/meta.json", "{\"mod_meta\": true}"),
      ("/mod/.secret.json", "{\"ok\": 1}"),
      ("/mod/data.json", "{\"port\": 8080, \"name\": \"svc\"}"),
      (
        "/mod/cfg.yaml", "base: &b\n  env: prod\nchild:\n  <<: *b\n  replicas: 3\n",
      ),
      ("/mod/short.yml", "enabled: true\n"),
      ("/mod/readme.txt", "hello world\n"),
      ("/mod/raw.dat", "{\"raw_json\": 42}"),
      (
        "/mod/sub/sub.cue", "@extern(embed)\npackage sub\nval: _ @embed(file=\"d.json\")\n",
      ),
      ("/mod/sub/d.json", "{\"v\": 77}"),
      (
        "/mod/main.cue",
        (
          #|@extern(embed)
          #|package app
          #|
          #|import "example.com/app/sub"
          #|
          #|j: {port: int & >0, ...} @embed(file=data.json)
          #|y: _ @embed(file=cfg.yaml)
          #|yml: _ @embed(file=short.yml)
          #|txt: string @embed(file=readme.txt)
          #|t_explicit: _ @embed(file=readme.txt, type=text)
          #|j_explicit: _ @embed(file=raw.dat, type=json, customIgnored=foo)
          #|dot: _ @embed(file=.secret.json)
          #|cmeta: _ @embed(file="cue.mod/meta.json")
          #|b: bytes @embed(file=bin.dat, type=binary)
          #|_h: _ @embed(file=short.yml)
          #|#Def: { inner: _ @embed(file=short.yml) }
          #|nested: { sub_cfg: _ @embed(file=short.yml) }
          #|from_h: _h.enabled
          #|from_def: #Def.inner.enabled
          #|from_sub: sub.val.v
        ),
      ),
    ],
    bytes_files=[("/mod/bin.dat", b"\x00\x01\xff")],
    target_dir="/mod",
  )
  let v = match res {
    Ok(val) => val
    Err(errs) => {
      let msg = errs.map(fn(e) { e.format() }).join("; ")
      fail("unexpected error: \{msg}")
    }
  }
  let j = w14_lookup_field(v, "j").unwrap()
  assert_eq(w14_lookup_field(j, "port"), Some(Int(8080N)))
  assert_eq(w14_lookup_field(j, "name"), Some(String("svc")))
  let y = w14_lookup_field(v, "y").unwrap()
  let child = w14_lookup_field(y, "child").unwrap()
  assert_eq(w14_lookup_field(child, "env"), Some(String("prod")))
  assert_eq(w14_lookup_field(child, "replicas"), Some(Int(3N)))
  assert_eq(
    w14_lookup_field(w14_lookup_field(v, "yml").unwrap(), "enabled"),
    Some(Bool(true)),
  )
  assert_eq(w14_lookup_field(v, "txt"), Some(String("hello world\n")))
  assert_eq(w14_lookup_field(v, "t_explicit"), Some(String("hello world\n")))
  assert_eq(
    w14_lookup_field(w14_lookup_field(v, "j_explicit").unwrap(), "raw_json"),
    Some(Int(42N)),
  )
  assert_eq(
    w14_lookup_field(w14_lookup_field(v, "dot").unwrap(), "ok"),
    Some(Int(1N)),
  )
  assert_eq(
    w14_lookup_field(w14_lookup_field(v, "cmeta").unwrap(), "mod_meta"),
    Some(Bool(true)),
  )
  assert_eq(w14_lookup_field(v, "b"), Some(Bytes(b"\x00\x01\xff")))
  assert_eq(w14_lookup_field(v, "from_h"), Some(Bool(true)))
  assert_eq(w14_lookup_field(v, "from_def"), Some(Bool(true)))
  assert_eq(w14_lookup_field(v, "from_sub"), Some(Int(77N)))
  assert_eq(
    w14_lookup_field(
      w14_lookup_field(w14_lookup_field(v, "nested").unwrap(), "sub_cfg").unwrap(),
      "enabled",
    ),
    Some(Bool(true)),
  )
}

///|
test "wave 14 modsys @embed: glob expansion, dotfiles skipped, and empty globs" {
  let v = w14_eval_embed(
    [
      (
        "/mod/cue.mod/module.cue", "module: \"example.com/app\"\nlanguage: version: \"v0.12.0\"\n",
      ),
      ("/mod/cue.mod/mod.json", "{\"cm\": true}"),
      ("/mod/cfg/b.json", "{\"x\": 2}"),
      ("/mod/cfg/a.json", "{\"x\": 1}"),
      ("/mod/cfg/.hidden.json", "{\"x\": 9}"),
      ("/mod/.h/skip.json", "{\"x\": 8}"),
      ("/mod/d/.sub.json", "{\"x\": 7}"),
      ("/mod/d/keep.json", "{\"x\": 3}"),
      ("/mod/.secret.json", "{\"s\": true}"),
      (
        "/mod/main.cue",
        (
          #|@extern(embed)
          #|package app
          #|
          #|m1: _ @embed(glob=cfg/*.json)
          #|m2: _ @embed(glob=*/*.json)
          #|m_empty: _ @embed(glob=nope/*.json)
          #|m_empty_flag: _ @embed(glob=nope/*.json, allowEmptyGlob)
          #|m_dot_pat: _ @embed(glob=.*.json)
        ),
      ),
    ],
    target_dir="/mod",
  ).unwrap()

  let m1 = w14_lookup_field(v, "m1").unwrap()
  match m1 {
    Struct(s) => {
      assert_eq(s.fields.length(), 2)
      assert_eq(s.fields[0].name, "cfg/a.json")
      assert_eq(s.fields[1].name, "cfg/b.json")
    }
    _ => fail("expected struct for m1")
  }
  let m2 = w14_lookup_field(v, "m2").unwrap()
  assert_eq(w14_lookup_field(m2, ".h/skip.json"), None)
  assert_eq(w14_lookup_field(m2, "d/.sub.json"), None)
  assert_eq(
    w14_lookup_field(w14_lookup_field(m2, "d/keep.json").unwrap(), "x"),
    Some(Int(3N)),
  )
  assert_eq(
    w14_lookup_field(w14_lookup_field(m2, "cue.mod/mod.json").unwrap(), "cm"),
    Some(Bool(true)),
  )
  match w14_lookup_field(v, "m_empty").unwrap() {
    Struct(s) => assert_eq(s.fields.length(), 0)
    _ => fail("expected empty struct for m_empty")
  }
  match w14_lookup_field(v, "m_empty_flag").unwrap() {
    Struct(s) => assert_eq(s.fields.length(), 0)
    _ => fail("expected empty struct for m_empty_flag")
  }
  match w14_lookup_field(v, "m_dot_pat").unwrap() {
    Struct(s) => assert_eq(s.fields.length(), 0)
    _ => fail("expected empty struct for m_dot_pat")
  }
}

///|
test "wave 14 modsys @embed: fail-closed validation, sandbox escapes, and limits" {
  // 1. Without @extern(embed), @embed attribute stays inert and `a` stays Top (`_`)
  let inert_val = w14_eval_embed(
    [
      ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
      ("/mod/d.json", "{\"a\": 1}"),
      ("/mod/main.cue", "package app\na: _ @embed(file=d.json)\n"),
    ],
    target_dir="/mod",
  ).unwrap()
  assert_eq(w14_lookup_field(inert_val, "a"), Some(Top))

  // 2. No cue.mod -> error
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/nomod/d.json", "{\"a\": 1}"),
        (
          "/nomod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=d.json)\n",
        ),
      ],
      target_dir="/nomod",
    ),
    "cannot embed files when not in a module",
  )

  // 3. @extern after package clause & unknown @extern
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/main.cue", "package app\n@extern(embed)\na: 1\n"),
      ],
      target_dir="/mod",
    ),
    "extern attribute must appear before package clause",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/main.cue", "@extern(foo)\npackage app\na: 1\n"),
      ],
      target_dir="/mod",
    ),
    "no interpreter defined for \"foo\"",
  )

  // 4. Malformed @embed attributes: both file+glob, empty @embed()
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/a.json", "1"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=a.json, glob=*.json)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "cannot have both file and glob",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed()\n"),
      ],
      target_dir="/mod",
    ),
    "must have file or glob",
  )

  // 5. Traversal `..`, backslash `\`, absolute `/...`, `**` glob, bad `[` glob
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/secret.json", "1"),
        (
          "/mod/sub/main.cue", "@extern(embed)\npackage sub\na: _ @embed(file=\"../secret.json\")\n",
        ),
      ],
      target_dir="/mod/sub",
    ),
    "cannot refer to parent directory",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=\"/etc/passwd\")\n",
        ),
      ],
      target_dir="/mod",
    ),
    "absolute paths are not allowed",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(glob=**/*.json)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "'**' is not supported",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/a.json", "1"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(glob=\"[unclosed\")\n",
        ),
      ],
      target_dir="/mod",
    ),
    "syntax error in pattern",
  )

  // 6. Symlink rejection for embedded file
  let sym_mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    (
      "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=link.json)\n",
    ),
  ])
  sym_mem.add_symlink("/mod/link.json")
  match
    @modsys.resolve_package_with_embed(
      sym_mem.to_module_fs(),
      "/mod",
      read_bytes=sym_mem.read_bytes_fn(),
    ) {
    Err(errs) => assert_eq(errs[0].kind, SymlinkRejected)
    Ok(_) => fail("expected SymlinkRejected for symlinked embedded file")
  }

  // 7. Nested submodule boundary rejected (both explicit file and glob)
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/sub/cue.mod/module.cue", "module: \"example.com/sub\"\n"),
        ("/mod/sub/x.json", "1"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=sub/x.json)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "in different module",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/sub/cue.mod/module.cue", "module: \"example.com/sub\"\n"),
        ("/mod/sub/x.json", "1"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\nm: _ @embed(glob=*/*.json)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "in different module",
  )

  // 8. Unsupported encodings, multi-doc YAML, unknown ext, missing file, directory target
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/m.yaml", "a: 1\n---\nb: 2\n"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=m.yaml)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "@embed:",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/s.cue", "x: 1\n"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=s.cue)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "encoding \"cue\" not (yet) supported",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/a.xyz", "hi"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=a.xyz)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "unknown file extension .xyz",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=missing.json)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "no such file or directory",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/sub/a.json", "1"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=sub)\n",
        ),
      ],
      target_dir="/mod",
    ),
    "no encoding specified for file \"sub\"",
  )

  // 9. ModLimits enforcement on embedded files
  let tight_files : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_files: 2,
  }
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        ("/mod/a.json", "1"),
        ("/mod/b.json", "2"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=a.json)\nb: _ @embed(file=b.json)\n",
        ),
      ],
      target_dir="/mod",
      limits=tight_files,
    ),
    "exceeds limit",
  )
}

///|
test "modsys v0.3.4 Batch 1C: @embed glob DP, shared budgets, depth cap, and InvalidUtf8 ParseError" {
  // 1. Pathological backtracking glob `a*a*...*b` finishes immediately via 2-row DP
  let long_a = "a".repeat(36)
  let evil_glob = "*a".repeat(18) + "*b"
  let dp_val = w14_eval_embed(
    [
      ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
      ("/mod/\{long_a}.json", "1"),
      (
        "/mod/main.cue",
        "@extern(embed)\npackage app\nm: _ @embed(glob=\"\{evil_glob}.json\")\n",
      ),
    ],
    target_dir="/mod",
  ).unwrap()
  let dp_json = @codec.export_json_value(dp_val).unwrap()
  assert_eq(dp_json, "{\"m\":{}}")

  // 2. Unicode scalar `?` matching and character class negation/ranges work accurately
  let uni_val = w14_eval_embed(
    [
      ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
      ("/mod/a中1.json", "10"),
      ("/mod/aX2.json", "20"),
      ("/mod/aXY1.json", "30"),
      (
        "/mod/main.cue", "@extern(embed)\npackage app\nm: _ @embed(glob=\"a?[1-9].json\")\n",
      ),
    ],
    target_dir="/mod",
  ).unwrap()
  let uni_json = @codec.export_json_value(uni_val).unwrap()
  assert_true(uni_json.contains("\"a中1.json\":10"))
  assert_true(uni_json.contains("\"aX2.json\":20"))
  assert_true(!uni_json.contains("aXY1.json"))

  // 3. Invalid glob syntax (`[unclosed`, `[^`) fails even in empty/missing subdir (pre-parsed)
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\nm: _ @embed(glob=\"empty/[unclosed\")\n",
        ),
      ],
      target_dir="/mod",
    ),
    "syntax error in pattern",
  )
  w14_assert_err_contains(
    w14_eval_embed(
      [
        ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
        (
          "/mod/main.cue", "@extern(embed)\npackage app\nm: _ @embed(glob=\"empty/[^\")\n",
        ),
      ],
      target_dir="/mod",
    ),
    "syntax error in pattern",
  )

  // 4. Glob depth > 32 segments is rejected with ResourceLimit before traversal
  let deep_pat = "a/".repeat(33) + "*.json"
  let deep_mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    (
      "/mod/main.cue",
      "@extern(embed)\npackage app\nm: _ @embed(glob=\"\{deep_pat}\")\n",
    ),
  ])
  match
    @modsys.resolve_package_with_embed(
      deep_mem.to_module_fs(),
      "/mod",
      read_bytes=deep_mem.read_bytes_fn(),
    ) {
    Err(errs) => {
      assert_eq(errs[0].kind, ResourceLimit)
      assert_true(errs[0].message.contains("glob depth"))
    }
    Ok(_) => fail("expected ResourceLimit for glob depth > 32")
  }

  // 5. Caller-lowered max_files is respected for cumulative glob directory traversal across multiple @embed attributes
  let multi_files : Array[(String, String)] = [
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    (
      "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(glob=\"*/*.json\")\nb: _ @embed(glob=\"*/*.json\")\nc: _ @embed(glob=\"*/*.json\")\n",
    ),
  ]
  for i in 0..<5 {
    multi_files.push(("/mod/d\{i}/keep.txt", "ok"))
  }
  let multi_mem = @modsys.MemoryFs::from_files(multi_files)
  let low_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_files: 6, // max_glob_dirs = 12; 3 globs * (1 root + 5 subdirs) = 18 > 12
  }
  match
    @modsys.resolve_package_with_embed(
      multi_mem.to_module_fs(),
      "/mod",
      limits=low_limits,
      read_bytes=multi_mem.read_bytes_fn(),
    ) {
    Err(errs) => {
      assert_eq(errs[0].kind, ResourceLimit)
      assert_true(errs[0].message.contains("glob directory traversal"))
    }
    Ok(_) => fail("expected shared cumulative glob directory budget exhaustion")
  }

  // 6. Glob match work budget fails closed on repeated heavy pattern matching across entries
  let work_files : Array[(String, String)] = [
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    (
      "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(glob=\"*[a-z]*[a-z]*[a-z]*[a-z]*[a-z]*[a-z]*[a-z]*[a-z]*z\")\n",
    ),
  ]
  for i in 0..<12 {
    work_files.push(("/mod/f\{i}_" + "a".repeat(40) + ".txt", "x"))
  }
  let work_mem = @modsys.MemoryFs::from_files(work_files)
  let tight_work_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_files: 2,
    max_dir_entries: 16, // max_glob_dirs=4, max_glob_entries=64, max_glob_work=4096
  }
  match
    @modsys.resolve_package_with_embed(
      work_mem.to_module_fs(),
      "/mod",
      limits=tight_work_limits,
      read_bytes=work_mem.read_bytes_fn(),
    ) {
    Err(errs) => {
      assert_eq(errs[0].kind, ResourceLimit)
      assert_true(errs[0].message.contains("glob match work"))
    }
    Ok(_) => fail("expected glob match work budget exhaustion")
  }

  // 7. InvalidUtf8 during module/embed file load maps to ParseError (not IoError)
  let utf8_mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    ("/mod/main.cue", "package app\nx: 1\n"),
  ])
  let base_fs = utf8_mem.to_module_fs()
  let bad_utf8_fs : @modsys.ModuleFs = {
    ..base_fs,
    read_file: fn(path, max_bytes) {
      if path == "/mod/main.cue" {
        Err(InvalidUtf8("invalid byte 0xFF at offset 0"))
      } else {
        (base_fs.read_file)(path, max_bytes)
      }
    },
  }
  match @modsys.resolve_package(bad_utf8_fs, "/mod") {
    Err(errs) => assert_eq(errs[0].kind, ParseError)
    Ok(_) => fail("expected ParseError for InvalidUtf8 in modsys")
  }

  // 8. N2: Oversized filename from custom ModuleFs is rejected BEFORE DP row allocation
  let base_long = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    (
      "/mod/main.cue", "@extern(embed)\npackage app\na: _ @embed(glob=\"*.json\")\n",
    ),
  ]).to_module_fs()
  let huge_name = "x".repeat(8192) + ".json"
  let long_entry_fs : @modsys.ModuleFs = {
    ..base_long,
    list_dir: fn(dir, lim) {
      if dir == "/mod" {
        Ok(["main.cue", huge_name])
      } else {
        (base_long.list_dir)(dir, lim)
      }
    },
  }
  let tiny_work : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    max_files: 2,
    max_dir_entries: 4, // max_glob_dirs=4, max_glob_entries=16, max_glob_work=1024
  }
  match
    @modsys.resolve_package_with_embed(long_entry_fs, "/mod", limits=tiny_work) {
    Err(errs) => {
      assert_eq(errs[0].kind, ResourceLimit)
      assert_true(errs[0].message.contains("glob match work"))
    }
    Ok(_) =>
      fail("expected early glob match work rejection on oversized entry name")
  }
}
