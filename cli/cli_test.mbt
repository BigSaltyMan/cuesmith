// Third-Party Test Fixtures Notice (`SPDX-License-Identifier: MIT`):
// Selected CLI JSON Schema tests in this file adapt fixtures from the official
// JSON Schema Test Suite (`https://github.com/json-schema-org/JSON-Schema-Test-Suite`,
// pinned commit `55719286`, Copyright (c) 2012 Julian Berman, licensed under
// the MIT License; see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`):
// - `tree_schema` (from `remotes/draft2020-12/tree.json`, descriptions omitted)
// - `strict_tree` (from `tests/draft2020-12/dynamicRef.json` strict-tree case)
// - `meta_no_val` / `custom_schema` (adapted from `remotes/draft2020-12/metaschema-no-validation.json`
//   and `tests/draft2020-12/vocabulary.json`)
// Distributed in Git source and Mooncakes `.zip` test files (not compiled into
// release CLI binaries or Web IDE JS bundles). All remaining test code is
// licensed under Apache-2.0.

///|
priv struct MockEnv {
  files : Map[String, String]
  bad_utf8 : Map[String, String]
  io_fail : Map[String, String]
  stdin : String
  writes : Array[(String, String)]
  stdout : StringBuilder
  stderr : StringBuilder
}

///|
fn MockEnv::new(
  files~ : Array[(String, String)] = [],
  stdin~ : String = "",
) -> MockEnv {
  let map : Map[String, String] = Map([])
  for pair in files {
    map[pair.0] = pair.1
  }
  {
    files: map,
    bad_utf8: Map([]),
    io_fail: Map([]),
    stdin,
    writes: [],
    stdout: StringBuilder(),
    stderr: StringBuilder(),
  }
}

///|
fn MockEnv::io(self : MockEnv) -> @cli.CliIo {
  let utf8_len = fn(s : String) -> Int32 {
    let mut n = 0
    for ch in s {
      let c = ch.to_int()
      n += if c <= 0x7F {
        1
      } else if c <= 0x7FF {
        2
      } else if c <= 0xFFFF {
        3
      } else {
        4
      }
    }
    n
  }
  {
    read_file: fn(path, limit) {
      match self.bad_utf8.get(path) {
        Some(msg) => return Err(InvalidUtf8(msg, msg.length()))
        None => ()
      }
      match self.io_fail.get(path) {
        Some(msg) => return Err(IoFailure(msg))
        None => ()
      }
      match self.files.get(path) {
        None => Err(NotFound(path))
        Some(content) => {
          let n = utf8_len(content)
          if n > limit {
            Err(TooLarge(n, limit))
          } else {
            Ok(content)
          }
        }
      }
    },
    write_file_atomic: fn(path, content) {
      self.files[path] = content
      self.writes.push((path, content))
      Ok(())
    },
    read_stdin: fn(limit) {
      let n = utf8_len(self.stdin)
      if n > limit {
        Err(TooLarge(n, limit))
      } else {
        Ok(self.stdin)
      }
    },
    write_stdout: fn(s) {
      self.stdout.write_string(s)
      Ok(())
    },
    write_stderr: fn(s) {
      self.stderr.write_string(s)
      Ok(())
    },
  }
}

///|
test "cli: version, help, and unknown command exit codes" {
  let env1 = MockEnv::new()
  assert_eq(@cli.run_cli(["version"], env1.io()), 0)
  assert_eq(env1.stdout.to_string(), "cuesmith 0.4.0\n")
  let env2 = MockEnv::new()
  assert_eq(@cli.run_cli(["--version"], env2.io()), 0)
  assert_eq(env2.stdout.to_string(), "cuesmith 0.4.0\n")
  let env3 = MockEnv::new()
  assert_eq(@cli.run_cli(["help"], env3.io()), 0)
  assert_true(env3.stdout.to_string().contains("Commands:"))
  let env4 = MockEnv::new()
  assert_eq(@cli.run_cli(["eval", "--help"], env4.io()), 0)
  assert_true(env4.stdout.to_string().contains("cuesmith eval"))
  let env5 = MockEnv::new()
  assert_eq(@cli.run_cli(["bogus"], env5.io()), 2)
  assert_true(env5.stderr.to_string().contains("unknown command"))
  let env6 = MockEnv::new()
  assert_eq(@cli.run_cli([], env6.io()), 2)
}

///|
test "cli eval: -c, -e, --out json|yaml|cue, and stdin" {
  // Incomplete allowed without -c, rejected with -c
  let env1 = MockEnv::new(files=[("a.cue", "x: int & >0\ny: 5\n")])
  assert_eq(@cli.run_cli(["eval", "a.cue"], env1.io()), 0)
  assert_true(env1.stdout.to_string().contains("x: int & >=1"))
  let env2 = MockEnv::new(files=[("a.cue", "x: int & >0\ny: 5\n")])
  assert_eq(@cli.run_cli(["eval", "-c", "a.cue"], env2.io()), 1)
  assert_true(env2.stderr.to_string().contains("incomplete"))
  // Cross-file -e expression with --out json --indent 0
  let env3 = MockEnv::new(files=[("a.cue", "a: 10\n"), ("b.cue", "b: 32\n")])
  assert_eq(
    @cli.run_cli(
      [
        "eval", "-e", "a + b", "--out", "json", "--indent", "0", "a.cue", "b.cue",
      ],
      env3.io(),
    ),
    0,
  )
  assert_eq(env3.stdout.to_string(), "42\n")
  // --out yaml from stdin
  let env4 = MockEnv::new(stdin="name: \"alice\"\ncount: 3\n")
  assert_eq(@cli.run_cli(["eval", "--out", "yaml"], env4.io()), 0)
  assert_true(env4.stdout.to_string().contains("count: 3"))
  assert_true(env4.stdout.to_string().contains("name: alice"))
}

///|
test "cli def: self-contained imports and -e expression" {
  let src =
    #|import s "strings"
    #|#Config: {
    #|  name: s.MinRunes(3)
    #|}
    #|strings: "field-shadow"
  let env = MockEnv::new(files=[("schema.cue", src)])
  assert_eq(@cli.run_cli(["def", "schema.cue"], env.io()), 0)
  let out = env.stdout.to_string()
  assert_true(out.contains("import strings_1 \"strings\""))
  assert_true(out.contains("strings_1.MinRunes(3)"))
  // Re-evaluate output via eval_source to prove self-contained validity
  let cfg = @builtins.default_eval_config()
  let reeval = @eval.eval_source_with_config(out, cfg)
  assert_false(reeval.is_bottom())
  // def -e #Config
  let env2 = MockEnv::new(files=[("schema.cue", src)])
  assert_eq(@cli.run_cli(["def", "-e", "#Config", "schema.cue"], env2.io()), 0)
  assert_true(env2.stdout.to_string().contains("import \"strings\""))
}

///|
test "cli vet: multi-data isolation, -d schema, and --json exact raw path" {
  let schema =
    #|#Item: {
    #|  "a.b": int & >0
    #|  name: string
    #|}
    #|"a.b": int & >0
    #|name: string
  // Two data files with different concrete values MUST validate independently!
  let env1 = MockEnv::new(files=[
    ("schema.cue", schema),
    ("d1.json", "{\"a.b\": 1, \"name\": \"one\"}"),
    ("d2.yaml", "\"a.b\": 2\nname: two\n"),
  ])
  assert_eq(
    @cli.run_cli(["vet", "schema.cue", "d1.json", "d2.yaml"], env1.io()),
    0,
  )
  assert_eq(env1.stdout.to_string(), "")
  assert_eq(env1.stderr.to_string(), "")
  // --json pass output
  let env2 = MockEnv::new(files=[
    ("schema.cue", schema),
    ("d1.json", "{\"a.b\": 1, \"name\": \"one\"}"),
  ])
  assert_eq(
    @cli.run_cli(["vet", "--json", "schema.cue", "d1.json"], env2.io()),
    0,
  )
  assert_eq(env2.stdout.to_string(), "{\"ok\":true,\"errors\":[]}\n")
  // -d #Item with one valid and one invalid data file; raw path preserves "a.b"
  let env3 = MockEnv::new(files=[
    ("schema.cue", schema),
    ("ok.json", "{\"a.b\": 5, \"name\": \"good\"}"),
    ("bad.json", "{\"a.b\": -1, \"name\": \"bad\"}"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Item", "--json", "schema.cue", "ok.json", "bad.json"],
      env3.io(),
    ),
    1,
  )
  let out3 = env3.stdout.to_string()
  assert_true(out3.has_prefix("{\"ok\":false,\"errors\":["))
  assert_true(out3.contains("\"file\":\"bad.json\""))
  assert_true(out3.contains("\"path\":[\"a.b\"]"))
  assert_true(out3.contains("\"kind\":\"BoundsConflict\""))
  assert_false(out3.contains("\"file\":\"ok.json\""))
  // vet with 0 files -> usage error exit 2
  let env4 = MockEnv::new()
  assert_eq(@cli.run_cli(["vet"], env4.io()), 2)
}

///|
test "cli export: mixed cue/json/yaml, -e, --out json|yaml|cue, --indent" {
  let env1 = MockEnv::new(files=[
    (
      "schema.cue", "port: int | *8080\nhost: string\nurl: \"\\(host):\\(port)\"\n",
    ),
    ("data.json", "{\"host\": \"localhost\"}"),
  ])
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "schema.cue", "data.json"],
      env1.io(),
    ),
    0,
  )
  assert_eq(
    env1.stdout.to_string(),
    "{\"host\":\"localhost\",\"port\":8080,\"url\":\"localhost:8080\"}\n",
  )
  // Default indent=2 pretty JSON
  let env2 = MockEnv::new(files=[("a.yaml", "x: 1\ny: 2\n")])
  assert_eq(@cli.run_cli(["export", "a.yaml"], env2.io()), 0)
  assert_eq(env2.stdout.to_string(), "{\n  \"x\": 1,\n  \"y\": 2\n}\n")
  // --out yaml and --out cue with -e
  let env3 = MockEnv::new(files=[
    ("a.cue", "x: 10\ny: 20\n"),
    ("b.yaml", "z: 30\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["export", "-e", "x + y + z", "--out", "yaml", "a.cue", "b.yaml"],
      env3.io(),
    ),
    0,
  )
  assert_eq(env3.stdout.to_string(), "60\n")
  let env4 = MockEnv::new(files=[("a.json", "{\"k\": 1}")])
  assert_eq(@cli.run_cli(["export", "--out", "cue", "a.json"], env4.io()), 0)
  assert_eq(env4.stdout.to_string(), "{\n  k: 1\n}\n")
}

///|
test "cli fmt: stdin, in-place write, no-write when unchanged, and --check" {
  // Stdin formatting
  let env1 = MockEnv::new(stdin="a:1\nb:   2\n")
  assert_eq(@cli.run_cli(["fmt"], env1.io()), 0)
  assert_eq(env1.stdout.to_string(), "a: 1\nb: 2\n")
  // Already formatted file: write_file_atomic must NOT be called
  let clean = "a: 1\nb: 2\n"
  let env2 = MockEnv::new(files=[("clean.cue", clean)])
  assert_eq(@cli.run_cli(["fmt", "clean.cue"], env2.io()), 0)
  assert_eq(env2.writes.length(), 0)
  // --check on clean file -> exit 0, no output
  assert_eq(@cli.run_cli(["fmt", "--check", "clean.cue"], env2.io()), 0)
  assert_eq(env2.stdout.to_string(), "")
  // --check on dirty file -> exit 1, prints filename, does NOT write
  let env3 = MockEnv::new(files=[("dirty.cue", "a:1\n"), ("clean.cue", clean)])
  assert_eq(
    @cli.run_cli(["fmt", "--check", "dirty.cue", "clean.cue"], env3.io()),
    1,
  )
  assert_eq(env3.stdout.to_string(), "dirty.cue\n")
  assert_eq(env3.writes.length(), 0)
  // In-place format with -w updates dirty file only
  let env4 = MockEnv::new(files=[("dirty.cue", "a:1\n"), ("clean.cue", clean)])
  assert_eq(@cli.run_cli(["fmt", "-w", "dirty.cue", "clean.cue"], env4.io()), 0)
  assert_eq(env4.writes.length(), 1)
  assert_eq(env4.writes[0].0, "dirty.cue")
  assert_eq(env4.writes[0].1, "a: 1\n")
}

///|
test "cli edge cases: Windows paths, prefixed stdin, limits, and IO errors" {
  // Windows drive paths C:\... and D:/... are NOT misclassified as prefixes
  let env_win = MockEnv::new(files=[
    ("C:\\dir\\schema.cue", "n: int & >0\n"),
    ("D:/data/in.json", "{\"n\": 7}"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "C:\\dir\\schema.cue", "D:/data/in.json"],
      env_win.io(),
    ),
    0,
  )
  // json:- and yaml:- stdin prefixes
  let env_js = MockEnv::new(files=[("s.cue", "n: int\n")], stdin="{\"n\": 9}")
  assert_eq(@cli.run_cli(["vet", "s.cue", "json:-"], env_js.io()), 0)
  let env_ym = MockEnv::new(stdin="a: 1\nb: 2\n")
  assert_eq(@cli.run_cli(["export", "--indent", "0", "yaml:-"], env_ym.io()), 0)
  assert_eq(env_ym.stdout.to_string(), "{\"a\":1,\"b\":2}\n")
  // Duplicate stdin -> exit 2
  let env_dup = MockEnv::new(stdin="{}")
  assert_eq(@cli.run_cli(["vet", "cue:-", "json:-"], env_dup.io()), 2)
  // NUL byte in path -> exit 2
  let env_nul = MockEnv::new()
  assert_eq(@cli.run_cli(["eval", "a\u{0000}.cue"], env_nul.io()), 2)
  // TooLarge -> exit 1 (both direct and cumulative across files)
  let tiny_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 12,
  }
  let env_big = MockEnv::new(files=[
    ("a.cue", "a: 12345\n"),
    ("b.cue", "b: 67890\n"),
  ])
  assert_eq(
    @cli.run_cli(["eval", "a.cue", "b.cue"], env_big.io(), limits=tiny_limits),
    1,
  )
  // InvalidUtf8 -> exit 1
  let env_utf8 = MockEnv::new()
  env_utf8.bad_utf8["bad.cue"] = "invalid byte 0xFF"
  assert_eq(@cli.run_cli(["eval", "bad.cue"], env_utf8.io()), 1)
  // NotFound -> exit 2
  let env_nf = MockEnv::new()
  assert_eq(@cli.run_cli(["eval", "missing.cue"], env_nf.io()), 2)
  // IoFailure -> exit 2
  let env_iof = MockEnv::new()
  env_iof.io_fail["err.cue"] = "permission denied"
  assert_eq(@cli.run_cli(["eval", "err.cue"], env_iof.io()), 2)
  // > MAX_CLI_FILES (256) -> exit 1
  let too_many : Array[String] = ["eval"]
  for i in 0..<=@cli.MAX_CLI_FILES {
    too_many.push("f\{i}.cue")
  }
  let env_many = MockEnv::new()
  assert_eq(@cli.run_cli(too_many, env_many.io()), 1)
}

///|
test "cli vet: resilient multi-data errors and --json on IO failures" {
  // vet --json bad-utf8.json bad-schema.json reports errors for BOTH files
  let env1 = MockEnv::new(files=[
    ("schema.cue", "n: int & >0\n"),
    ("bad-schema.json", "{\"n\": -5}"),
  ])
  env1.bad_utf8["bad-utf8.json"] = "invalid byte 0xFF"
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "schema.cue", "bad-utf8.json", "bad-schema.json"],
      env1.io(),
    ),
    1,
  )
  let out1 = env1.stdout.to_string()
  assert_true(out1.has_prefix("{\"ok\":false,\"errors\":["))
  assert_true(out1.contains("\"file\":\"bad-utf8.json\""))
  assert_true(out1.contains("\"kind\":\"SyntaxError\""))
  assert_true(out1.contains("\"file\":\"bad-schema.json\""))
  assert_true(out1.contains("\"kind\":\"BoundsConflict\""))
  // vet --json missing.json outputs JSON object on stdout AND exits 2
  let env2 = MockEnv::new()
  assert_eq(@cli.run_cli(["vet", "--json", "missing.json"], env2.io()), 2)
  let out2 = env2.stdout.to_string()
  assert_true(out2.has_prefix("{\"ok\":false,\"errors\":["))
  assert_true(out2.contains("\"file\":\"missing.json\""))
  assert_true(out2.contains("\"path\":[]"))
  assert_true(out2.contains("\"kind\":\"IoError\""))
  assert_eq(env2.stderr.to_string(), "")
  // vet --json schema.cue missing.json bad-schema.json reports both & exits 2
  let env3 = MockEnv::new(files=[
    ("schema.cue", "n: int & >0\n"),
    ("bad-schema.json", "{\"n\": \"bad\"}"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "schema.cue", "missing.json", "bad-schema.json"],
      env3.io(),
    ),
    2,
  )
  let out3 = env3.stdout.to_string()
  assert_true(out3.contains("\"file\":\"missing.json\""))
  assert_true(out3.contains("\"kind\":\"IoError\""))
  assert_true(out3.contains("\"file\":\"bad-schema.json\""))
  assert_true(out3.contains("\"kind\":\"TypeConflict\""))
  // vet schema.cue missing.json does not spuriously vet incomplete schema alone
  let env4 = MockEnv::new(files=[("schema.cue", "n: int & >0\n")])
  assert_eq(
    @cli.run_cli(["vet", "--json", "schema.cue", "missing.json"], env4.io()),
    2,
  )
  let out4 = env4.stdout.to_string()
  assert_true(out4.contains("\"file\":\"missing.json\""))
  assert_false(out4.contains("\"kind\":\"Incomplete\""))
}

///|
test "cli fmt: cue: prefix, duplicate stdin, reject json/yaml, extensionless" {
  // fmt cue:- reads stdin
  let env1 = MockEnv::new(stdin="x:1\n")
  assert_eq(@cli.run_cli(["fmt", "cue:-"], env1.io()), 0)
  assert_eq(env1.stdout.to_string(), "x: 1\n")
  // fmt - cue:- exits 2 (duplicate stdin)
  let env2 = MockEnv::new(stdin="x:1\n")
  assert_eq(@cli.run_cli(["fmt", "-", "cue:-"], env2.io()), 2)
  assert_true(env2.stderr.to_string().contains("stdin"))
  // fmt json:a.json and yaml:a.yaml exit 2
  let env3 = MockEnv::new(files=[("a.json", "{}")])
  assert_eq(@cli.run_cli(["fmt", "json:a.json"], env3.io()), 2)
  let env4 = MockEnv::new(files=[("a.yaml", "a: 1\n")])
  assert_eq(@cli.run_cli(["fmt", "yaml:a.yaml"], env4.io()), 2)
  // fmt cue:path.cue formats path.cue
  let env5 = MockEnv::new(files=[("path.cue", "k:2\n")])
  assert_eq(@cli.run_cli(["fmt", "cue:path.cue"], env5.io()), 0)
  assert_eq(env5.writes.length(), 1)
  assert_eq(env5.writes[0].0, "path.cue")
  assert_eq(env5.writes[0].1, "k: 2\n")
  // Extensionless CUE file still works
  let env6 = MockEnv::new(files=[("C:\\dir\\myconfig", "v:3\n")])
  assert_eq(@cli.run_cli(["fmt", "C:\\dir\\myconfig"], env6.io()), 0)
  assert_eq(env6.writes.length(), 1)
  assert_eq(env6.writes[0].0, "C:\\dir\\myconfig")
  assert_eq(env6.writes[0].1, "v: 3\n")
}

///|
test "cli flags, stderr escalation, indent validation, version and help" {
  // vet -d -- data.json exits 2
  let env1 = MockEnv::new(files=[("data.json", "{\"a\": 1}")])
  assert_eq(@cli.run_cli(["vet", "-d", "--", "data.json"], env1.io()), 2)
  assert_true(env1.stderr.to_string().contains("missing argument"))
  // eval -e -1 still works
  let env2 = MockEnv::new(stdin="{}\n")
  assert_eq(@cli.run_cli(["eval", "-e", "-1"], env2.io()), 0)
  assert_eq(env2.stdout.to_string(), "-1\n")
  // write_stderr failure on syntax-error eval escalates exit code to 2
  let base_env = MockEnv::new(files=[("bad.cue", "a: [\n")])
  let base_io = base_env.io()
  let fail_stderr_io : @cli.CliIo = {
    ..base_io,
    write_stderr: fn(_) { Err(IoFailure("broken stderr pipe")) },
  }
  assert_eq(@cli.run_cli(["eval", "bad.cue"], fail_stderr_io), 2)
  // export --out yaml --indent 2 exits 2; eval --indent 2 exits 2
  let env3 = MockEnv::new(files=[("a.cue", "a: 1\n")])
  assert_eq(
    @cli.run_cli(
      ["export", "--out", "yaml", "--indent", "2", "a.cue"],
      env3.io(),
    ),
    2,
  )
  assert_true(env3.stderr.to_string().contains("--indent"))
  let env4 = MockEnv::new(files=[("a.cue", "a: 1\n")])
  assert_eq(@cli.run_cli(["eval", "--indent", "2", "a.cue"], env4.io()), 2)
  assert_true(env4.stderr.to_string().contains("--indent"))
  // version junk -> exit 2
  let env5 = MockEnv::new()
  assert_eq(@cli.run_cli(["version", "junk"], env5.io()), 2)
  // help unknown -> exit 2; help vet -> exit 0
  let env6 = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "unknown"], env6.io()), 2)
  let env7 = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "vet"], env7.io()), 0)
  assert_true(env7.stdout.to_string().contains("cuesmith vet"))
}

///|
test "cli vet: TooLarge exhausts cumulative read budget for subsequent files" {
  // Two >1 MiB JSON files: first exhausts the 1 MiB budget via TooLarge,
  // second MUST receive max_bytes == 0 and cannot reuse the full budget.
  let recorded : Array[(String, Int32)] = []
  let stdout = StringBuilder()
  let stderr = StringBuilder()
  let oversized_len = 1048577
  let io : @cli.CliIo = {
    read_file: fn(path, max_bytes) {
      recorded.push((path, max_bytes))
      if oversized_len > max_bytes {
        Err(TooLarge(oversized_len, max_bytes))
      } else {
        Ok("{}")
      }
    },
    write_file_atomic: fn(_, _) { Ok(()) },
    read_stdin: fn(_) { Ok("") },
    write_stdout: fn(s) {
      stdout.write_string(s)
      Ok(())
    },
    write_stderr: fn(s) {
      stderr.write_string(s)
      Ok(())
    },
  }
  assert_eq(@cli.run_cli(["vet", "--json", "big1.json", "big2.json"], io), 1)
  assert_eq(recorded.length(), 2)
  assert_eq(recorded[0], ("big1.json", 1048576))
  assert_eq(recorded[1], ("big2.json", 0))
  let out = stdout.to_string()
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@codec.validate_strict_json_with_budget(out, budget) is Ok(_))
  assert_true(out.contains("\"file\":\"big1.json\""))
  assert_true(out.contains("\"file\":\"big2.json\""))
  assert_true(out.contains("\"kind\":\"ResourceLimit\""))
  assert_eq(stderr.to_string(), "")
  // Also verify Ok(content) exceeding budget.remaining exhausts budget to 0
  let recorded2 : Array[(String, Int32)] = []
  let stdout2 = StringBuilder()
  let io2 : @cli.CliIo = {
    read_file: fn(path, max_bytes) {
      recorded2.push((path, max_bytes))
      Ok("{\"payload\":123456}")
    },
    write_file_atomic: fn(_, _) { Ok(()) },
    read_stdin: fn(_) { Ok("") },
    write_stdout: fn(s) {
      stdout2.write_string(s)
      Ok(())
    },
    write_stderr: fn(_) { Ok(()) },
  }
  let tiny : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 10,
  }
  assert_eq(
    @cli.run_cli(["vet", "--json", "f1.json", "f2.json"], io2, limits=tiny),
    1,
  )
  assert_eq(recorded2.length(), 2)
  assert_eq(recorded2[0], ("f1.json", 10))
  assert_eq(recorded2[1], ("f2.json", 0))
  let out2 = stdout2.to_string()
  let budget2 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@codec.validate_strict_json_with_budget(out2, budget2) is Ok(_))
  assert_true(out2.contains("\"file\":\"f1.json\""))
  assert_true(out2.contains("\"file\":\"f2.json\""))
}

///|
test "cli vet: CUE load/parse/schema errors still report data syntax errors" {
  // 1. vet --json missing.cue malformed.json -> exit 2, ONE valid JSON object
  //    containing BOTH missing.cue IoError and malformed.json SyntaxError
  let env1 = MockEnv::new(files=[("malformed.json", "{bad json")])
  assert_eq(
    @cli.run_cli(["vet", "--json", "missing.cue", "malformed.json"], env1.io()),
    2,
  )
  let out1 = env1.stdout.to_string()
  let b1 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@codec.validate_strict_json_with_budget(out1, b1) is Ok(_))
  assert_true(out1.has_prefix("{\"ok\":false,\"errors\":["))
  assert_true(out1.has_suffix("]}\n"))
  assert_true(out1.contains("\"file\":\"missing.cue\""))
  assert_true(out1.contains("\"kind\":\"IoError\""))
  assert_true(out1.contains("\"file\":\"malformed.json\""))
  assert_true(out1.contains("\"kind\":\"SyntaxError\""))
  assert_eq(env1.stderr.to_string(), "")
  // 2. Plain-text mode: vet missing.cue malformed.json -> exit 2, both on stderr
  let env2 = MockEnv::new(files=[("malformed.json", "{bad json")])
  assert_eq(
    @cli.run_cli(["vet", "missing.cue", "malformed.json"], env2.io()),
    2,
  )
  assert_eq(env2.stdout.to_string(), "")
  let err2 = env2.stderr.to_string()
  assert_true(err2.contains("missing.cue"))
  assert_true(err2.contains("malformed.json"))
  // 3. Broken CUE syntax + malformed YAML -> exit 1, reports BOTH errors
  let env3 = MockEnv::new(files=[
    ("broken.cue", "a: [\n"),
    ("malformed.yaml", "a: [1, 2\n"),
  ])
  assert_eq(
    @cli.run_cli(["vet", "--json", "broken.cue", "malformed.yaml"], env3.io()),
    1,
  )
  let out3 = env3.stdout.to_string()
  let b3 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@codec.validate_strict_json_with_budget(out3, b3) is Ok(_))
  assert_true(out3.contains("\"file\":\"broken.cue\""))
  assert_true(out3.contains("\"file\":\"malformed.yaml\""))
  assert_true(out3.contains("\"kind\":\"SyntaxError\""))
  // 4. Broken -d schema evaluation + malformed JSON -> exit 1, reports BOTH
  let env4 = MockEnv::new(files=[
    ("schema.cue", "x: int\n"),
    ("malformed.json", "{\"a\": }"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Missing", "--json", "schema.cue", "malformed.json"],
      env4.io(),
    ),
    1,
  )
  let out4 = env4.stdout.to_string()
  let b4 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@codec.validate_strict_json_with_budget(out4, b4) is Ok(_))
  assert_true(out4.contains("\"file\":\"-d\""))
  assert_true(out4.contains("\"file\":\"malformed.json\""))
  assert_true(out4.contains("\"kind\":\"SyntaxError\""))
}

///|
test "cli fmt: prior stderr write failure is not masked by later read error" {
  // File 1: syntax error + first write_stderr fails
  // File 2: InvalidUtf8 (code 1) + second write_stderr succeeds -> MUST exit 2!
  let base1 = MockEnv::new(files=[("bad1.cue", "a: [\n")])
  base1.bad_utf8["bad2.cue"] = "invalid byte 0xFF"
  let base_io1 = base1.io()
  let stderr_calls1 : Ref[Int32] = { val: 0, }
  let io1 : @cli.CliIo = {
    ..base_io1,
    write_stderr: fn(s) {
      stderr_calls1.val += 1
      if stderr_calls1.val == 1 {
        Err(IoFailure("broken stderr on first write"))
      } else {
        base1.stderr.write_string(s)
        Ok(())
      }
    },
  }
  assert_eq(@cli.run_cli(["fmt", "bad1.cue", "bad2.cue"], io1), 2)
  assert_eq(stderr_calls1.val, 2)
  assert_true(base1.stderr.to_string().contains("bad2.cue"))
  // Same scenario when File 2 returns TooLarge (code 1) + second write_stderr succeeds
  let base2 = MockEnv::new(files=[
    ("bad1.cue", "a: [\n"),
    ("big2.cue", "x: 12345678901234567890\n"),
  ])
  let base_io2 = base2.io()
  let stderr_calls2 : Ref[Int32] = { val: 0, }
  let io2 : @cli.CliIo = {
    ..base_io2,
    write_stderr: fn(s) {
      stderr_calls2.val += 1
      if stderr_calls2.val == 1 {
        Err(IoFailure("broken stderr on first write"))
      } else {
        base2.stderr.write_string(s)
        Ok(())
      }
    },
  }
  let tiny : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 12,
  }
  assert_eq(@cli.run_cli(["fmt", "bad1.cue", "big2.cue"], io2, limits=tiny), 2)
  assert_eq(stderr_calls2.val, 2)
  assert_true(base2.stderr.to_string().contains("big2.cue"))
}

///|
test "cli vet: InvalidUtf8 deducts bytes read from cumulative read budget" {
  // (a) Two 1 MiB (1048576-byte) files returning InvalidUtf8(..., 1048576):
  //     file 1 receives max_bytes == 1048576, file 2 receives max_bytes == 0.
  let recorded1 : Array[(String, Int32)] = []
  let stdout1 = StringBuilder()
  let stderr1 = StringBuilder()
  let io1 : @cli.CliIo = {
    read_file: fn(path, max_bytes) {
      recorded1.push((path, max_bytes))
      Err(
        InvalidUtf8(
          "invalid UTF-8 leading byte 0xff at offset 1048575", 1048576,
        ),
      )
    },
    write_file_atomic: fn(_, _) { Ok(()) },
    read_stdin: fn(_) { Ok("") },
    write_stdout: fn(s) {
      stdout1.write_string(s)
      Ok(())
    },
    write_stderr: fn(s) {
      stderr1.write_string(s)
      Ok(())
    },
  }
  assert_eq(@cli.run_cli(["vet", "--json", "bad1.json", "bad2.json"], io1), 1)
  assert_eq(recorded1.length(), 2)
  assert_eq(recorded1[0], ("bad1.json", 1048576))
  assert_eq(recorded1[1], ("bad2.json", 0))
  let out1 = stdout1.to_string()
  let b1 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@codec.validate_strict_json_with_budget(out1, b1) is Ok(_))
  assert_true(out1.contains("\"file\":\"bad1.json\""))
  assert_true(out1.contains("\"file\":\"bad2.json\""))
  assert_true(out1.contains("\"kind\":\"SyntaxError\""))
  assert_eq(stderr1.to_string(), "")
  // (b) Partial deduction: file 1 returns InvalidUtf8(..., 600000) ->
  //     file 2 receives max_bytes == 1048576 - 600000 (448576).
  let recorded2 : Array[(String, Int32)] = []
  let stdout2 = StringBuilder()
  let stderr2 = StringBuilder()
  let io2 : @cli.CliIo = {
    read_file: fn(path, max_bytes) {
      recorded2.push((path, max_bytes))
      if path == "partial1.json" {
        Err(
          InvalidUtf8(
            "invalid UTF-8 leading byte 0xff at offset 599999", 600000,
          ),
        )
      } else {
        Ok("{\"ok\": true}")
      }
    },
    write_file_atomic: fn(_, _) { Ok(()) },
    read_stdin: fn(_) { Ok("") },
    write_stdout: fn(s) {
      stdout2.write_string(s)
      Ok(())
    },
    write_stderr: fn(s) {
      stderr2.write_string(s)
      Ok(())
    },
  }
  assert_eq(
    @cli.run_cli(["vet", "--json", "partial1.json", "ok2.json"], io2),
    1,
  )
  assert_eq(recorded2.length(), 2)
  assert_eq(recorded2[0], ("partial1.json", 1048576))
  assert_eq(recorded2[1], ("ok2.json", 1048576 - 600000))
  let out2 = stdout2.to_string()
  let b2 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(@codec.validate_strict_json_with_budget(out2, b2) is Ok(_))
  assert_true(out2.contains("\"file\":\"partial1.json\""))
  assert_true(out2.contains("\"kind\":\"SyntaxError\""))
  assert_false(out2.contains("\"file\":\"ok2.json\""))
  assert_eq(stderr2.to_string(), "")
}

///|
test "cli import-schema: file, stdin, -d/--def, -o/--out atomic writes, and failure preservation" {
  let schema_json =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["name", "age"],
    #|  "properties": {
    #|    "name": { "type": "string", "minLength": 2 },
    #|    "age": { "type": "integer", "minimum": 0 }
    #|  }
    #|}
  // From file to stdout with default #Schema
  let env1 = MockEnv::new(files=[("user.schema.json", schema_json)])
  assert_eq(@cli.run_cli(["import-schema", "user.schema.json"], env1.io()), 0)
  let out1 = env1.stdout.to_string()
  assert_true(out1.contains("#Schema:"))
  assert_true(out1.has_suffix("\n"))
  assert_eq(env1.stderr.to_string(), "")
  assert_eq(env1.writes.length(), 0)
  // Verify imported CUE validates valid data and rejects invalid data via `vet`
  let env_vet = MockEnv::new(files=[
    ("imported.cue", out1),
    ("ok.json", "{\"name\": \"alice\", \"age\": 30}"),
    ("bad.json", "{\"name\": \"a\", \"age\": -1}"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Schema", "imported.cue", "ok.json"],
      env_vet.io(),
    ),
    0,
  )
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Schema", "imported.cue", "bad.json"],
      env_vet.io(),
    ),
    1,
  )
  // From stdin (`-` and `json:-`) with custom `-d` / `--def=`
  let env2 = MockEnv::new(stdin=schema_json)
  assert_eq(@cli.run_cli(["import-schema", "-d", "#User", "-"], env2.io()), 0)
  assert_true(env2.stdout.to_string().contains("#User:"))
  let env3 = MockEnv::new(stdin=schema_json)
  assert_eq(
    @cli.run_cli(["import-schema", "--def=#Account", "json:-"], env3.io()),
    0,
  )
  assert_true(env3.stdout.to_string().contains("#Account:"))
  // Prefixed json:<path> and Windows path
  let env4 = MockEnv::new(files=[("C:\\schemas\\spec.txt", schema_json)])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "-d=#WinUser", "json:C:\\schemas\\spec.txt"],
      env4.io(),
    ),
    0,
  )
  assert_true(env4.stdout.to_string().contains("#WinUser:"))
  // `-o` atomic write to new target
  let env5 = MockEnv::new(files=[("user.schema.json", schema_json)])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "-d", "#User", "-o", "out.cue", "user.schema.json"],
      env5.io(),
    ),
    0,
  )
  assert_eq(env5.stdout.to_string(), "")
  assert_eq(env5.writes.length(), 1)
  assert_eq(env5.writes[0].0, "out.cue")
  assert_true(env5.writes[0].1.contains("#User:"))
  assert_true(env5.writes[0].1.has_suffix("\n"))
  // `--out=` atomic overwrite of existing target on success
  let env6 = MockEnv::new(files=[
    ("user.schema.json", schema_json),
    ("existing.cue", "#Old: int\n"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--def", "#Replaced", "--out=existing.cue", "user.schema.json",
      ],
      env6.io(),
    ),
    0,
  )
  assert_eq(env6.writes.length(), 1)
  assert_eq(
    env6.files.get("existing.cue").unwrap().contains("#Replaced:"),
    true,
  )
  // Failure cases (malformed JSON, unsupported keyword, invalid def name) MUST NOT touch `-o`
  let sentinel = "#KeepMe: { ok: true }\n"
  let env_bad_json = MockEnv::new(files=[
    ("broken.json", "{not valid json"),
    ("target.cue", sentinel),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "-o", "target.cue", "broken.json"],
      env_bad_json.io(),
    ),
    1,
  )
  assert_eq(env_bad_json.writes.length(), 0)
  assert_eq(env_bad_json.files.get("target.cue"), Some(sentinel))
  assert_true(env_bad_json.stderr.to_string().contains("broken.json"))
  let env_unsup = MockEnv::new(files=[
    ("unsup.json", "{\"type\":\"object\",\"unevaluatedProperties\":false}"),
    ("target.cue", sentinel),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "--out", "target.cue", "unsup.json"],
      env_unsup.io(),
    ),
    1,
  )
  assert_eq(env_unsup.writes.length(), 0)
  assert_eq(env_unsup.files.get("target.cue"), Some(sentinel))
  assert_true(env_unsup.stderr.to_string().contains("unevaluatedProperties"))
  let env_unsup_items = MockEnv::new(files=[
    ("unsup_items.json", "{\"type\":\"array\",\"unevaluatedItems\":false}"),
    ("target.cue", sentinel),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "--out", "target.cue", "unsup_items.json"],
      env_unsup_items.io(),
    ),
    1,
  )
  assert_eq(env_unsup_items.writes.length(), 0)
  assert_eq(env_unsup_items.files.get("target.cue"), Some(sentinel))
  assert_true(env_unsup_items.stderr.to_string().contains("unevaluatedItems"))
  let env_bad_def = MockEnv::new(files=[
    ("user.schema.json", schema_json),
    ("target.cue", sentinel),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "-d", "NotADef", "-o", "target.cue", "user.schema.json"],
      env_bad_def.io(),
    ),
    1,
  )
  assert_eq(env_bad_def.writes.length(), 0)
  assert_eq(env_bad_def.files.get("target.cue"), Some(sentinel))
}

///|
test "cli import-schema: flag/arity/prefix errors, budget, and stderr/IO escalation" {
  // 0 inputs -> exit 2
  let env0 = MockEnv::new()
  assert_eq(@cli.run_cli(["import-schema"], env0.io()), 2)
  // >1 inputs -> exit 2
  let env_many = MockEnv::new(files=[("a.json", "{}"), ("b.json", "{}")])
  assert_eq(
    @cli.run_cli(["import-schema", "a.json", "b.json"], env_many.io()),
    2,
  )
  // Duplicate stdin -> exit 2
  let env_dup = MockEnv::new(stdin="{}")
  assert_eq(@cli.run_cli(["import-schema", "-", "json:-"], env_dup.io()), 2)
  assert_true(env_dup.stderr.to_string().contains("stdin"))
  // Reject cue: and yaml: prefixes and .cue/.yaml extensions -> exit 2
  for bad in ["cue:a.cue", "cue:-", "yaml:a.yaml", "yaml:-", "a.cue", "a.yaml"] {
    let e = MockEnv::new(files=[("a.cue", "x: int\n"), ("a.yaml", "x: 1\n")])
    assert_eq(@cli.run_cli(["import-schema", bad], e.io()), 2)
  }
  // Missing flag value or `--` as value -> exit 2
  let env_f1 = MockEnv::new(files=[("a.json", "{}")])
  assert_eq(
    @cli.run_cli(["import-schema", "-d", "--", "a.json"], env_f1.io()),
    2,
  )
  assert_true(env_f1.stderr.to_string().contains("missing argument"))
  let env_f2 = MockEnv::new(files=[("a.json", "{}")])
  assert_eq(@cli.run_cli(["import-schema", "-d=--", "a.json"], env_f2.io()), 2)
  let env_f3 = MockEnv::new(files=[("a.json", "{}")])
  assert_eq(
    @cli.run_cli(["import-schema", "-o", "--", "a.json"], env_f3.io()),
    2,
  )
  let env_f4 = MockEnv::new(files=[("a.json", "{}")])
  assert_eq(@cli.run_cli(["import-schema", "-o=", "a.json"], env_f4.io()), 2)
  let env_f5 = MockEnv::new(files=[("a.json", "{}")])
  assert_eq(
    @cli.run_cli(["import-schema", "--unknown", "a.json"], env_f5.io()),
    2,
  )
  // Option terminator `--` allows dash-prefixed filename
  let env_dash = MockEnv::new(files=[("-schema.json", "{\"type\":\"string\"}")])
  assert_eq(
    @cli.run_cli(["import-schema", "--", "-schema.json"], env_dash.io()),
    0,
  )
  assert_true(env_dash.stdout.to_string().contains("#Schema: string"))
  // TooLarge and InvalidUtf8 budget enforcement -> exit 1 without touching `-o`
  let tiny : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 10,
  }
  let env_big = MockEnv::new(files=[
    ("big.json", "{\"type\":\"string\",\"minLength\":1}"),
    ("out.cue", "#Old: int\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "-o", "out.cue", "big.json"],
      env_big.io(),
      limits=tiny,
    ),
    1,
  )
  assert_eq(env_big.writes.length(), 0)
  let env_utf8 = MockEnv::new(files=[("out.cue", "#Old: int\n")])
  env_utf8.bad_utf8["bad.json"] = "invalid byte 0xFF"
  assert_eq(
    @cli.run_cli(["import-schema", "-o", "out.cue", "bad.json"], env_utf8.io()),
    1,
  )
  assert_eq(env_utf8.writes.length(), 0)
  // stderr_failed escalation -> exit 2 on schema error (normally exit 1)
  let base_env = MockEnv::new(files=[("broken.json", "{bad")])
  let base_io = base_env.io()
  let fail_stderr_io : @cli.CliIo = {
    ..base_io,
    write_stderr: fn(_) { Err(IoFailure("broken stderr pipe")) },
  }
  assert_eq(@cli.run_cli(["import-schema", "broken.json"], fail_stderr_io), 2)
  // write_file_atomic failure -> exit 2
  let base_ok = MockEnv::new(files=[("ok.json", "{\"type\":\"string\"}")])
  let base_ok_io = base_ok.io()
  let fail_write_io : @cli.CliIo = {
    ..base_ok_io,
    write_file_atomic: fn(_, _) { Err(IoFailure("disk full")) },
  }
  assert_eq(
    @cli.run_cli(["import-schema", "-o", "out.cue", "ok.json"], fail_write_io),
    2,
  )
  assert_true(base_ok.stderr.to_string().contains("disk full"))
}

///|
test "cli export-schema: single/multi-file scope preservation, -d, --indent, -o, and fail-closed" {
  // Single-file export to stdout (default 2-space pretty) and stdin (`-`, `cue:-`)
  let env1 = MockEnv::new(files=[("s.cue", "#User: {\n  name: string\n}\n")])
  assert_eq(
    @cli.run_cli(["export-schema", "-d", "#User", "s.cue"], env1.io()),
    0,
  )
  let out1 = env1.stdout.to_string()
  assert_true(
    out1.contains(
      "\"$schema\": \"https://json-schema.org/draft/2020-12/schema\"",
    ),
  )
  assert_true(out1.contains("\n  \"type\": \"object\""))
  assert_true(out1.has_suffix("\n"))
  // `--indent 0` emits compact single-line JSON Schema from stdin
  let env_stdin = MockEnv::new(stdin="#Pin: int & >=1000 & <=9999\n")
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d=#Pin", "--indent=0", "cue:-"],
      env_stdin.io(),
    ),
    0,
  )
  let compact = env_stdin.stdout.to_string()
  assert_true(compact.contains("\"type\":\"integer\""))
  assert_true(compact.contains("\"minimum\":1000"))
  assert_true(compact.contains("\"maximum\":9999"))
  assert_false(compact.contains("\n  "))
  // CRITICAL: Multi-file scope preservation — separate per-file imports (`import s`)
  // and `let` bindings (`let limit`) MUST NOT collide across files!
  let file_a =
    #|import s "strings"
    #|let limit = 10
    #|#Service: {
    #|  name: s.MinRunes(3) & s.MaxRunes(limit)
    #|}
  let file_b =
    #|import s "list"
    #|let limit = 5
    #|#Service: {
    #|  tags: s.MaxItems(limit) & [...string]
    #|}
  let env_multi = MockEnv::new(files=[("a.cue", file_a), ("b.cue", file_b)])
  assert_eq(
    @cli.run_cli(
      [
        "export-schema", "--def", "#Service", "--indent", "2", "-o", "service.schema.json",
        "a.cue", "b.cue",
      ],
      env_multi.io(),
    ),
    0,
  )
  assert_eq(env_multi.stdout.to_string(), "")
  assert_eq(env_multi.stderr.to_string(), "")
  assert_eq(env_multi.writes.length(), 1)
  assert_eq(env_multi.writes[0].0, "service.schema.json")
  let multi_json = env_multi.writes[0].1
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_true(
    @codec.validate_strict_json_with_budget(multi_json, budget) is Ok(_),
  )
  assert_true(
    multi_json.contains(
      "\"$schema\": \"https://json-schema.org/draft/2020-12/schema\"",
    ),
  )
  assert_true(multi_json.contains("\"minLength\": 3"))
  assert_true(multi_json.contains("\"maxLength\": 10"))
  assert_true(multi_json.contains("\"maxItems\": 5"))
  assert_true(multi_json.has_suffix("\n"))
  // Overwrite existing `-o` target on success
  let env_ov = MockEnv::new(files=[
    ("s.cue", "#Ok: string\n"),
    ("out.schema.json", "{\"old\":true}\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d", "#Ok", "--out=out.schema.json", "s.cue"],
      env_ov.io(),
    ),
    0,
  )
  assert_eq(env_ov.writes.length(), 1)
  assert_true(
    env_ov.files
    .get("out.schema.json")
    .unwrap()
    .contains("\"type\": \"string\""),
  )
  // Fail-closed `bytes` and `net.IPv4` exit 1 and NEVER touch `-o`
  let sentinel = "{\"sentinel\":true}\n"
  let env_bytes = MockEnv::new(files=[
    ("bin.cue", "#Bin: { payload: bytes }\n"),
    ("out.schema.json", sentinel),
  ])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d", "#Bin", "-o", "out.schema.json", "bin.cue"],
      env_bytes.io(),
    ),
    1,
  )
  assert_eq(env_bytes.writes.length(), 0)
  assert_eq(env_bytes.files.get("out.schema.json"), Some(sentinel))
  assert_true(env_bytes.stderr.to_string().contains("bytes"))
  let env_net = MockEnv::new(files=[
    ("net.cue", "import \"net\"\n#Net: { host: net.IPv4 }\n"),
    ("out.schema.json", sentinel),
  ])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d", "#Net", "-o", "out.schema.json", "net.cue"],
      env_net.io(),
    ),
    1,
  )
  assert_eq(env_net.writes.length(), 0)
  assert_eq(env_net.files.get("out.schema.json"), Some(sentinel))
  assert_true(env_net.stderr.to_string().contains("host"))
  assert_true(
    env_net.stderr
    .to_string()
    .contains("cannot be losslessly exported to JSON Schema"),
  )
  let env_net_str = MockEnv::new(files=[
    ("net.cue", "import \"net\"\n#Net: { host: string & net.IPv4 }\n"),
    ("out.schema.json", sentinel),
  ])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d", "#Net", "-o", "out.schema.json", "net.cue"],
      env_net_str.io(),
    ),
    1,
  )
  assert_eq(env_net_str.writes.length(), 0)
  assert_eq(env_net_str.files.get("out.schema.json"), Some(sentinel))
  assert_true(env_net_str.stderr.to_string().contains("net.IPv4"))
}

///|
test "cli export-schema & help: errors, cumulative budget, stderr escalation, and help topics" {
  // 0 inputs -> exit 2
  let env0 = MockEnv::new()
  assert_eq(@cli.run_cli(["export-schema"], env0.io()), 2)
  // Reject json:/yaml: prefixes and .json/.yaml files -> exit 2
  for
    bad in [
      "json:a.json", "json:-", "yaml:a.yaml", "yaml:-", "a.json", "a.yaml",
    ] {
    let e = MockEnv::new(files=[("a.json", "{}"), ("a.yaml", "a: 1\n")])
    assert_eq(@cli.run_cli(["export-schema", bad], e.io()), 2)
  }
  // Duplicate stdin -> exit 2
  let env_dup = MockEnv::new(stdin="a: int\n")
  assert_eq(@cli.run_cli(["export-schema", "-", "cue:-"], env_dup.io()), 2)
  assert_true(env_dup.stderr.to_string().contains("stdin"))
  // Invalid flags / --indent / missing values -> exit 2
  let env_i1 = MockEnv::new(files=[("a.cue", "a: int\n")])
  assert_eq(
    @cli.run_cli(["export-schema", "--indent", "-1", "a.cue"], env_i1.io()),
    2,
  )
  let env_i2 = MockEnv::new(files=[("a.cue", "a: int\n")])
  assert_eq(
    @cli.run_cli(["export-schema", "--indent=abc", "a.cue"], env_i2.io()),
    2,
  )
  let env_d = MockEnv::new(files=[("a.cue", "a: int\n")])
  assert_eq(@cli.run_cli(["export-schema", "-d", "--", "a.cue"], env_d.io()), 2)
  let env_o = MockEnv::new(files=[("a.cue", "a: int\n")])
  assert_eq(@cli.run_cli(["export-schema", "-o=", "a.cue"], env_o.io()), 2)
  // Multi-file syntax error reports BOTH files and leaves `-o` untouched
  let env_syn = MockEnv::new(files=[
    ("bad1.cue", "a: [\n"),
    ("bad2.cue", "b: (\n"),
    ("out.schema.json", "{}\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-o", "out.schema.json", "bad1.cue", "bad2.cue"],
      env_syn.io(),
    ),
    1,
  )
  assert_eq(env_syn.writes.length(), 0)
  assert_true(env_syn.stderr.to_string().contains("bad1.cue"))
  assert_true(env_syn.stderr.to_string().contains("bad2.cue"))
  // Cumulative byte budget across files -> exit 1 without touching `-o`
  let tiny : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 14,
  }
  let env_bud = MockEnv::new(files=[
    ("a.cue", "a: string\n"),
    ("b.cue", "b: string\n"),
    ("out.schema.json", "{}\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-o", "out.schema.json", "a.cue", "b.cue"],
      env_bud.io(),
      limits=tiny,
    ),
    1,
  )
  assert_eq(env_bud.writes.length(), 0)
  // InvalidUtf8 on export-schema -> exit 1 without touching `-o`
  let env_utf8 = MockEnv::new(files=[("out.schema.json", "{}\n")])
  env_utf8.bad_utf8["bad.cue"] = "invalid byte 0xFF"
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-o", "out.schema.json", "bad.cue"],
      env_utf8.io(),
    ),
    1,
  )
  assert_eq(env_utf8.writes.length(), 0)
  // stderr_failed escalation on fail-closed error -> exit 2
  let base_env = MockEnv::new(files=[("bin.cue", "#Bin: { b: bytes }\n")])
  let base_io = base_env.io()
  let fail_stderr_io : @cli.CliIo = {
    ..base_io,
    write_stderr: fn(_) { Err(IoFailure("broken stderr")) },
  }
  assert_eq(
    @cli.run_cli(["export-schema", "-d", "#Bin", "bin.cue"], fail_stderr_io),
    2,
  )
  // help topics & --help flags
  let env_h1 = MockEnv::new()
  assert_eq(@cli.run_cli(["help"], env_h1.io()), 0)
  assert_true(env_h1.stdout.to_string().contains("import-schema"))
  assert_true(env_h1.stdout.to_string().contains("export-schema"))
  let env_h2 = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "import-schema"], env_h2.io()), 0)
  assert_true(env_h2.stdout.to_string().contains("cuesmith import-schema"))
  let env_h3 = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "export-schema"], env_h3.io()), 0)
  assert_true(env_h3.stdout.to_string().contains("cuesmith export-schema"))
  let env_h4 = MockEnv::new()
  assert_eq(@cli.run_cli(["import-schema", "-h"], env_h4.io()), 0)
  assert_true(env_h4.stdout.to_string().contains("cuesmith import-schema"))
  let env_h5 = MockEnv::new()
  assert_eq(@cli.run_cli(["export-schema", "--help"], env_h5.io()), 0)
  assert_true(env_h5.stdout.to_string().contains("cuesmith export-schema"))
}

///|
fn make_mem_env(files : Array[(String, String)]) -> (MockEnv, @modsys.MemoryFs) {
  (MockEnv::new(files~), @modsys.MemoryFs::from_files(files))
}

///|
test "cli modsys: export, eval, def, vet, export-schema on package dirs and :pkg qualifiers" {
  let mod_files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "schema/service.cue", "package schema\n\n#Service: {\n\tname: string\n\tport: int & >=1 & <=65535\n}\n",
    ),
    (
      "app/main.cue", "package app\n\nimport \"example.com/app/schema\"\n\nweb: schema.#Service & {\n\tname: \"frontend\"\n\tport: 8443\n}\n",
    ),
    ("multi/a.cue", "package alpha\n\nrole: \"alpha\"\nreplicas: 2\n"),
    ("multi/b.cue", "package beta\n\nrole: \"beta\"\nreplicas: 5\n"),
    ("extra.yaml", "env: prod\n"),
    ("good.json", "{\"name\": \"orders\", \"port\": 8080}"),
    ("bad.json", "{\"name\": \"orders\", \"port\": 0}"),
    ("notes.txt", "plain text\n"),
  ]
  // 1. export ./app
  let (env1, mfs1) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "./app"],
      env1.io(),
      fs=mfs1.to_module_fs(),
    ),
    0,
  )
  assert_eq(
    env1.stdout.to_string(),
    "{\"web\":{\"name\":\"frontend\",\"port\":8443}}\n",
  )

  // 2. export ./app extra.yaml (package dir + YAML data file)
  let (env2, mfs2) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "./app", "extra.yaml"],
      env2.io(),
      fs=mfs2.to_module_fs(),
    ),
    0,
  )
  assert_eq(
    env2.stdout.to_string(),
    "{\"env\":\"prod\",\"web\":{\"name\":\"frontend\",\"port\":8443}}\n",
  )

  // 3. eval . at root package
  let (env3, mfs3) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/root@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("main.cue", "package root\n\nx: 10\ny: x + 32\n"),
  ])
  assert_eq(@cli.run_cli(["eval", "."], env3.io(), fs=mfs3.to_module_fs()), 0)
  assert_true(env3.stdout.to_string().contains("y: 42"))

  // 4. def ./schema
  let (env4, mfs4) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(["def", "./schema"], env4.io(), fs=mfs4.to_module_fs()),
    0,
  )
  assert_true(env4.stdout.to_string().contains("#Service:"))

  // 5. vet ./app (pass) and vet ./app with invalid concrete value (fail)
  let (env5, mfs5) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(["vet", "./app"], env5.io(), fs=mfs5.to_module_fs()),
    0,
  )
  let (env5_bad, mfs5_bad) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "schema/service.cue", "package schema\n\n#Service: {\n\tname: string\n\tport: int & >=1 & <=65535\n}\n",
    ),
    (
      "app/main.cue", "package app\n\nimport \"example.com/app/schema\"\n\nweb: schema.#Service & {\n\tname: \"frontend\"\n\tport: 70000\n}\n",
    ),
  ])
  assert_eq(
    @cli.run_cli(["vet", "./app"], env5_bad.io(), fs=mfs5_bad.to_module_fs()),
    1,
  )

  // 6. vet -d "#Service" ./schema good.json / bad.json
  let (env6_ok, mfs6_ok) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Service", "./schema", "good.json"],
      env6_ok.io(),
      fs=mfs6_ok.to_module_fs(),
    ),
    0,
  )
  let (env6_bad, mfs6_bad) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Service", "--json", "./schema", "bad.json"],
      env6_bad.io(),
      fs=mfs6_bad.to_module_fs(),
    ),
    1,
  )
  assert_true(env6_bad.stdout.to_string().contains("\"file\":\"bad.json\""))
  assert_true(env6_bad.stdout.to_string().contains("\"path\":[\"port\"]"))

  // 7. export-schema -d "#Service" ./schema
  let (env7, mfs7) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d", "#Service", "./schema"],
      env7.io(),
      fs=mfs7.to_module_fs(),
    ),
    0,
  )
  assert_true(
    env7.stdout
    .to_string()
    .contains("\"https://json-schema.org/draft/2020-12/schema\""),
  )
  assert_true(env7.stdout.to_string().contains("\"port\""))

  // 8. :pkg qualifier ./multi:alpha and ./multi:beta
  let (env8a, mfs8a) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "./multi:alpha"],
      env8a.io(),
      fs=mfs8a.to_module_fs(),
    ),
    0,
  )
  assert_eq(env8a.stdout.to_string(), "{\"replicas\":2,\"role\":\"alpha\"}\n")
  let (env8b, mfs8b) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "./multi:beta"],
      env8b.io(),
      fs=mfs8b.to_module_fs(),
    ),
    0,
  )
  assert_eq(env8b.stdout.to_string(), "{\"replicas\":5,\"role\":\"beta\"}\n")

  // 9. Explicit app/main.cue importing sibling package
  let (env9, mfs9) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "app/main.cue"],
      env9.io(),
      fs=mfs9.to_module_fs(),
    ),
    0,
  )
  assert_eq(
    env9.stdout.to_string(),
    "{\"web\":{\"name\":\"frontend\",\"port\":8443}}\n",
  )

  // 10. Non-default cwd resolution (/work/repo + ./app)
  let (env10, mfs10) = make_mem_env([
    (
      "/work/repo/cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("/work/repo/schema/s.cue", "package schema\n\n#Val: int & >0\n"),
    (
      "/work/repo/app/main.cue", "package app\n\nimport \"example.com/app/schema\"\n\nv: schema.#Val & 7\n",
    ),
  ])
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "./app"],
      env10.io(),
      fs=mfs10.to_module_fs(),
      cwd="/work/repo",
    ),
    0,
  )
  assert_eq(env10.stdout.to_string(), "{\"v\":7}\n")
}

///|
test "cli modsys errors: exit 1 for semantic/module errors, exit 2 for usage/missing-target/symlinks" {
  // 1. Import cycle -> exit 1
  let (env_cyc, mfs_cyc) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("a/a.cue", "package a\n\nimport \"example.com/app/b\"\n\nx: b.y\n"),
    ("b/b.cue", "package b\n\nimport \"example.com/app/a\"\n\ny: a.x\n"),
  ])
  assert_eq(
    @cli.run_cli(["export", "./a"], env_cyc.io(), fs=mfs_cyc.to_module_fs()),
    1,
  )
  assert_true(env_cyc.stderr.to_string().contains("cycle"))

  // 2. Hidden field cross-pkg -> exit 1
  let (env_hid, mfs_hid) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("schema/s.cue", "package schema\n\n_secret: \"tok\"\n"),
    (
      "app/main.cue", "package app\n\nimport \"example.com/app/schema\"\n\nx: schema._secret\n",
    ),
  ])
  assert_eq(
    @cli.run_cli(["export", "./app"], env_hid.io(), fs=mfs_hid.to_module_fs()),
    1,
  )

  // 3. Missing imported pkg -> exit 1
  let (env_imp, mfs_imp) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "app/main.cue", "package app\n\nimport \"example.com/app/missing\"\n\nx: missing.val\n",
    ),
  ])
  assert_eq(
    @cli.run_cli(["export", "./app"], env_imp.io(), fs=mfs_imp.to_module_fs()),
    1,
  )

  // 4. Missing target dir ./nope -> exit 2 (and vet --json ./nope -> IoError exit 2)
  let (env_nope, mfs_nope) = make_mem_env([("app/main.cue", "a: 1\n")])
  assert_eq(
    @cli.run_cli(
      ["export", "./nope"],
      env_nope.io(),
      fs=mfs_nope.to_module_fs(),
    ),
    2,
  )
  let (env_vet_nope, mfs_vet_nope) = make_mem_env([("app/main.cue", "a: 1\n")])
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "./nope"],
      env_vet_nope.io(),
      fs=mfs_vet_nope.to_module_fs(),
    ),
    2,
  )
  assert_true(env_vet_nope.stdout.to_string().contains("\"kind\":\"IoError\""))

  // 5. foo.txt regression -> exit 2 with unsupported file extension
  let (env_txt, mfs_txt) = make_mem_env([("foo.txt", "hello\n")])
  assert_eq(
    @cli.run_cli(["export", "foo.txt"], env_txt.io(), fs=mfs_txt.to_module_fs()),
    2,
  )
  assert_true(env_txt.stderr.to_string().contains("unsupported file extension"))

  // 6. Multiple package dirs or mixing pkg dir + .cue file -> exit 2
  let (env_mix, mfs_mix) = make_mem_env([
    ("a/a.cue", "package a\nx: 1\n"),
    ("b/b.cue", "package b\ny: 2\n"),
    ("extra.cue", "z: 3\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["export", "./a", "./b"],
      env_mix.io(),
      fs=mfs_mix.to_module_fs(),
    ),
    2,
  )
  assert_eq(
    @cli.run_cli(
      ["export", "./a", "extra.cue"],
      env_mix.io(),
      fs=mfs_mix.to_module_fs(),
    ),
    2,
  )
  assert_eq(
    @cli.run_cli(
      ["export", "./multi:bad pkg"],
      env_mix.io(),
      fs=mfs_mix.to_module_fs(),
    ),
    2,
  )

  // 7. Symlink target dir -> exit 2; symlink file inside module traversal -> exit 2 (unified)
  let mfs_sym_target = @modsys.MemoryFs::from_files([
    ("app/a.cue", "package a\nx: 1\n"),
  ])
  mfs_sym_target.add_symlink("symdir")
  let env_sym_target = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["export", "./symdir"],
      env_sym_target.io(),
      fs=mfs_sym_target.to_module_fs(),
    ),
    2,
  )
  let env_vet_sym = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "./symdir"],
      env_vet_sym.io(),
      fs=mfs_sym_target.to_module_fs(),
    ),
    2,
  )
  assert_true(env_vet_sym.stdout.to_string().contains("\"kind\":\"IoError\""))

  let mfs_sym_file = @modsys.MemoryFs::from_files([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("app/a.cue", "package app\nx: 1\n"),
  ])
  mfs_sym_file.add_symlink("app/sym.cue")
  let env_sym_file = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["export", "./app"],
      env_sym_file.io(),
      fs=mfs_sym_file.to_module_fs(),
    ),
    2,
  )

  // 8. Direct OS IoError inside module traversal -> exit 2 (and vet --json IoError -> exit 2)
  let base_mfs = @modsys.MemoryFs::from_files([
    ("app/a.cue", "package app\nx: 1\n"),
  ]).to_module_fs()
  let io_err_mfs : @modsys.ModuleFs = {
    ..base_mfs,
    list_dir: fn(_, _) { Err(IoFailure("permission denied")) },
  }
  let env_io1 = MockEnv::new()
  assert_eq(@cli.run_cli(["export", "./app"], env_io1.io(), fs=io_err_mfs), 2)
  let env_io2 = MockEnv::new()
  assert_eq(
    @cli.run_cli(["vet", "--json", "./app"], env_io2.io(), fs=io_err_mfs),
    2,
  )
  assert_true(env_io2.stdout.to_string().contains("\"kind\":\"IoError\""))
}

///|
test "cli trim: stdin, single file stdout, multi-file --diff, --check, --write, and comments" {
  let schema_and_api =
    #|// Service schema
    #|#Service: {
    #|	name: string
    #|	port: *8080 | int
    #|}
    #|
    #|// Production API
    #|api: #Service & {
    #|	name: "api" // keep inline comment
    #|	port: 8080
    #|}
    #|
  // 1. Stdin (explicit '-' and implicit default) prints trimmed CUE with comments preserved
  let env_stdin1 = MockEnv::new(stdin=schema_and_api)
  assert_eq(@cli.run_cli(["trim", "-"], env_stdin1.io()), 0)
  let stdin_out1 = env_stdin1.stdout.to_string()
  assert_true(stdin_out1.contains("// Service schema"))
  assert_true(stdin_out1.contains("// Production API"))
  assert_true(stdin_out1.contains("name: \"api\" // keep inline comment"))
  assert_false(stdin_out1.contains("port: 8080"))

  let env_stdin2 = MockEnv::new(stdin=schema_and_api)
  assert_eq(@cli.run_cli(["trim"], env_stdin2.io()), 0)
  assert_eq(env_stdin2.stdout.to_string(), stdin_out1)

  // 2. Single file stdout (default no mode flag) does NOT write to disk
  let env_single = MockEnv::new(files=[("main.cue", schema_and_api)])
  assert_eq(@cli.run_cli(["trim", "main.cue"], env_single.io()), 0)
  assert_eq(env_single.stdout.to_string(), stdin_out1)
  assert_eq(env_single.writes.length(), 0)
  assert_eq(env_single.files.get("main.cue"), Some(schema_and_api))

  // 3. Multi-file --diff and default multi-file emit unified diff without writing
  let schema_src = "#Svc: {\n\tname: string\n\tport: *8080 | int\n}\n"
  let data_src = "api: #Svc & {\n\tname: \"gw\"\n\tport: 8080\n}\n"
  let env_diff = MockEnv::new(files=[
    ("schema.cue", schema_src),
    ("data.cue", data_src),
  ])
  assert_eq(
    @cli.run_cli(["trim", "--diff", "schema.cue", "data.cue"], env_diff.io()),
    0,
  )
  let diff_out = env_diff.stdout.to_string()
  assert_true(diff_out.contains("--- a/data.cue"))
  assert_true(diff_out.contains("+++ b/data.cue"))
  assert_true(diff_out.contains("-\tport: 8080"))
  assert_false(diff_out.contains("schema.cue"))
  assert_eq(env_diff.writes.length(), 0)

  let env_multi_default = MockEnv::new(files=[
    ("schema.cue", schema_src),
    ("data.cue", data_src),
  ])
  assert_eq(
    @cli.run_cli(["trim", "schema.cue", "data.cue"], env_multi_default.io()),
    0,
  )
  assert_eq(env_multi_default.stdout.to_string(), diff_out)
  assert_eq(env_multi_default.writes.length(), 0)

  // 4. --check (exit 1) -> --write (exit 0) -> --check (exit 0) lifecycle
  let env_cycle = MockEnv::new(files=[
    ("schema.cue", schema_src),
    ("data.cue", data_src),
  ])
  assert_eq(
    @cli.run_cli(["trim", "--check", "schema.cue", "data.cue"], env_cycle.io()),
    1,
  )
  assert_eq(env_cycle.stdout.to_string(), "data.cue\n")
  assert_eq(env_cycle.writes.length(), 0)

  let env_write = MockEnv::new(files=[
    ("schema.cue", schema_src),
    ("data.cue", data_src),
  ])
  assert_eq(
    @cli.run_cli(["trim", "--write", "schema.cue", "data.cue"], env_write.io()),
    0,
  )
  assert_eq(env_write.writes.length(), 1)
  assert_eq(env_write.writes[0].0, "data.cue")
  assert_false(env_write.writes[0].1.contains("port: 8080"))
  assert_true(env_write.writes[0].1.contains("name: \"gw\""))
  assert_eq(env_write.files.get("schema.cue"), Some(schema_src))

  // Re-check on the updated files must exit 0 with empty stdout and no writes
  let env_recheck = MockEnv::new(files=[
    ("schema.cue", env_write.files.get("schema.cue").unwrap()),
    ("data.cue", env_write.files.get("data.cue").unwrap()),
  ])
  assert_eq(
    @cli.run_cli(
      ["trim", "--check", "schema.cue", "data.cue"],
      env_recheck.io(),
    ),
    0,
  )
  assert_eq(env_recheck.stdout.to_string(), "")
  assert_eq(env_recheck.writes.length(), 0)
}

///|
test "cli trim modsys: ./app, ., explicit cross-pkg file, and non-default cwd" {
  // 1. Package directory ./app with cue.mod cross-package import
  let mod_files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "schema/service.cue", "package schema\n\n#Service: {\n\tname: string\n\tport: *8080 | int\n}\n",
    ),
    (
      "app/main.cue", "package app\n\nimport \"example.com/app/schema\"\n\nweb: schema.#Service & {\n\tname: \"frontend\"\n\tport: 8080\n}\n",
    ),
  ]
  let (env_app, mfs_app) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["trim", "--write", "./app"],
      env_app.io(),
      fs=mfs_app.to_module_fs(),
    ),
    0,
  )
  assert_eq(env_app.writes.length(), 1)
  assert_eq(env_app.writes[0].0, "app/main.cue")
  assert_false(env_app.writes[0].1.contains("port: 8080"))
  assert_true(env_app.writes[0].1.contains("name: \"frontend\""))
  // Verify exported JSON semantics remain identical after trim --write
  let (env_exp_before, mfs_exp_before) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "./app"],
      env_exp_before.io(),
      fs=mfs_exp_before.to_module_fs(),
    ),
    0,
  )
  let updated_app_files : Array[(String, String)] = [
    mod_files[0],
    mod_files[1],
    ("app/main.cue", env_app.files.get("app/main.cue").unwrap()),
  ]
  let (env_exp_after, mfs_exp_after) = make_mem_env(updated_app_files)
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "./app"],
      env_exp_after.io(),
      fs=mfs_exp_after.to_module_fs(),
    ),
    0,
  )
  assert_eq(env_exp_after.stdout.to_string(), env_exp_before.stdout.to_string())

  // 2. Root package "."
  let dot_files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/root@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "schema.cue", "package app\n\n#Endpoint: {\n\thost: string\n\tport: *443 | int\n}\n",
    ),
    (
      "prod.cue", "package app\n\napi: #Endpoint & {\n\thost: \"api.example.com\"\n\tport: 443\n}\n",
    ),
  ]
  let (env_dot, mfs_dot) = make_mem_env(dot_files)
  assert_eq(
    @cli.run_cli(["trim", "-w", "."], env_dot.io(), fs=mfs_dot.to_module_fs()),
    0,
  )
  assert_eq(env_dot.writes.length(), 1)
  assert_eq(env_dot.writes[0].0, "prod.cue")
  assert_false(env_dot.writes[0].1.contains("port: 443"))
  assert_true(env_dot.writes[0].1.contains("host: \"api.example.com\""))

  // 3. Explicit CUE file path app/main.cue inside cue.mod module
  let (env_file, mfs_file) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["trim", "--write", "app/main.cue"],
      env_file.io(),
      fs=mfs_file.to_module_fs(),
    ),
    0,
  )
  assert_eq(env_file.writes.length(), 1)
  assert_eq(env_file.writes[0].0, "app/main.cue")
  assert_false(env_file.writes[0].1.contains("port: 8080"))

  // 4. Non-default cwd (/work/repo + ./app and .)
  let (env_cwd, mfs_cwd) = make_mem_env([
    (
      "/work/repo/cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "/work/repo/schema/s.cue", "package schema\n\n#Svc: {\n\tname: string\n\tport: *8080 | int\n}\n",
    ),
    (
      "/work/repo/app/main.cue", "package app\n\nimport \"example.com/app/schema\"\n\napi: schema.#Svc & {\n\tname: \"svc\"\n\tport: 8080\n}\n",
    ),
  ])
  assert_eq(
    @cli.run_cli(
      ["trim", "--write", "./app"],
      env_cwd.io(),
      fs=mfs_cwd.to_module_fs(),
      cwd="/work/repo",
    ),
    0,
  )
  assert_eq(env_cwd.writes.length(), 1)
  assert_eq(env_cwd.writes[0].0, "/work/repo/app/main.cue")
  assert_false(env_cwd.writes[0].1.contains("port: 8080"))
}

///|
test "cli trim errors, usage guardrails, and help" {
  // Help & main help listing
  let env_h = MockEnv::new()
  assert_eq(@cli.run_cli(["help"], env_h.io()), 0)
  assert_true(env_h.stdout.to_string().contains("trim"))
  let env_th = MockEnv::new()
  assert_eq(@cli.run_cli(["trim", "--help"], env_th.io()), 0)
  assert_true(env_th.stdout.to_string().contains("cuesmith trim"))

  // Conflicting mode flags -> exit 2
  for
    args in [
      ["trim", "--check", "--write", "a.cue"],
      ["trim", "--check", "--diff", "a.cue"],
      ["trim", "--write", "--diff", "a.cue"],
      ["trim", "-w", "--check", "a.cue"],
    ] {
    let env = MockEnv::new(files=[("a.cue", "a: 1\n")])
    assert_eq(@cli.run_cli(args, env.io()), 2)
    assert_eq(env.writes.length(), 0)
  }

  // Unknown flags & inline flag values -> exit 2
  for
    args in [
      ["trim", "--bogus", "a.cue"],
      ["trim", "--check=true", "a.cue"],
      ["trim", "--write=true", "a.cue"],
      ["trim", "--diff=1", "a.cue"],
      ["trim", "--help=1"],
    ] {
    let env = MockEnv::new(files=[("a.cue", "a: 1\n")])
    assert_eq(@cli.run_cli(args, env.io()), 2)
  }

  // --write with stdin ('-', 'cue:-', or implicit default) -> exit 2
  for
    args in [
      ["trim", "--write", "-"],
      ["trim", "-w", "cue:-"],
      ["trim", "--write"],
    ] {
    let env = MockEnv::new(stdin="a: 1\n")
    assert_eq(@cli.run_cli(args, env.io()), 2)
    assert_true(env.stderr.to_string().contains("stdin"))
  }

  // Reject non-CUE inputs -> exit 2
  let env_json = MockEnv::new(files=[("a.json", "{\"a\": 1}")])
  assert_eq(@cli.run_cli(["trim", "a.json"], env_json.io()), 2)
  assert_true(env_json.stderr.to_string().contains("only accepts CUE inputs"))

  // Disallow mixing package target + file or multiple package targets -> exit 2
  let (env_mix, mfs_mix) = make_mem_env([
    ("a/a.cue", "package a\nx: 1\n"),
    ("b/b.cue", "package b\ny: 2\n"),
    ("extra.cue", "z: 3\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["trim", "./a", "extra.cue"],
      env_mix.io(),
      fs=mfs_mix.to_module_fs(),
    ),
    2,
  )
  assert_eq(
    @cli.run_cli(
      ["trim", "./a", "./b"],
      env_mix.io(),
      fs=mfs_mix.to_module_fs(),
    ),
    2,
  )

  // Missing or symlink target dir -> exit 2
  let mfs_sym = @modsys.MemoryFs::from_files([("a/a.cue", "package a\nx: 1\n")])
  mfs_sym.add_symlink("symdir")
  let env_nope = MockEnv::new()
  assert_eq(
    @cli.run_cli(["trim", "./nope"], env_nope.io(), fs=mfs_sym.to_module_fs()),
    2,
  )
  let env_sym = MockEnv::new()
  assert_eq(
    @cli.run_cli(["trim", "./symdir"], env_sym.io(), fs=mfs_sym.to_module_fs()),
    2,
  )

  // Eval error & syntax error -> exit 1 with disk unchanged
  let env_eval_err = MockEnv::new(files=[("broken.cue", "a: 1 & 2\n")])
  assert_eq(
    @cli.run_cli(["trim", "--write", "broken.cue"], env_eval_err.io()),
    1,
  )
  assert_eq(env_eval_err.writes.length(), 0)
  assert_eq(env_eval_err.files.get("broken.cue"), Some("a: 1 & 2\n"))
  assert_true(env_eval_err.stderr.to_string().contains("broken.cue:"))

  let env_syn_err = MockEnv::new(files=[("bad.cue", "a: {\n")])
  assert_eq(@cli.run_cli(["trim", "--write", "bad.cue"], env_syn_err.io()), 1)
  assert_eq(env_syn_err.writes.length(), 0)
  assert_eq(env_syn_err.files.get("bad.cue"), Some("a: {\n"))
  assert_true(env_syn_err.stderr.to_string().contains("bad.cue:"))

  // write_file_atomic failure -> exit 2
  let base_env = MockEnv::new(files=[
    ("main.cue", "#S: { p: *80 | int }\nx: #S & { p: 80 }\n"),
  ])
  let base_io = base_env.io()
  let fail_write_io : @cli.CliIo = {
    ..base_io,
    write_file_atomic: fn(_, _) { Err(IoFailure("read-only fs")) },
  }
  assert_eq(@cli.run_cli(["trim", "--write", "main.cue"], fail_write_io), 2)
  assert_true(base_env.stderr.to_string().contains("read-only fs"))
}

///|
test "cli diff-schema: CUE vs CUE (text, json, sarif, -d, --fail-on-breaking, -o)" {
  let cue_v1 =
    #|#Deployment: close({
    #|	name: string
    #|	replicas: int & >=1 & <=50
    #|	region: "us-east-1" | "eu-west-1"
    #|	timeout: *30 | int & >=1 & <=300
    #|})
    #|
  let cue_v2_compat =
    #|#Deployment: close({
    #|	name: string
    #|	replicas: int & >=1 & <=50
    #|	region: "us-east-1" | "eu-west-1" | "ap-southeast-1"
    #|	timeout: *60 | int & >=1 & <=300
    #|	dryRun?: bool
    #|})
    #|
  let cue_v2_break =
    #|#Deployment: close({
    #|	name: string
    #|	replicas: int & >=2 & <=50
    #|	region: "us-east-1" | "eu-west-1" | "ap-southeast-1"
    #|	timeout: *60 | int & >=1 & <=300
    #|	owner: string
    #|	dryRun?: bool
    #|})
    #|
  // Compatible CUE diff in text format with --fail-on-breaking -> exit 0
  let env_ok = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_compat),
  ])
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--fail-on-breaking", "v1.cue", "v2.cue"],
      env_ok.io(),
    ),
    0,
  )
  let ok_out = env_ok.stdout.to_string()
  assert_true(ok_out.contains("Compatibility: COMPATIBLE"))
  assert_true(ok_out.contains("0 breaking"))

  // Breaking CUE diff without --fail-on-breaking -> exit 0, text report
  let env_brk_0 = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_break),
  ])
  assert_eq(
    @cli.run_cli(["diff-schema", "v1.cue", "v2.cue"], env_brk_0.io()),
    0,
  )
  let brk_txt = env_brk_0.stdout.to_string()
  assert_true(brk_txt.contains("Compatibility: BREAKING"))
  assert_true(brk_txt.contains("[BREAKING]"))

  // Breaking CUE diff in JSON format (--indent 0) with --fail-on-breaking -> exit 1
  let env_json = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_break),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "-d", "#Deployment", "--format", "json", "--indent", "0",
        "--fail-on-breaking", "v1.cue", "v2.cue",
      ],
      env_json.io(),
    ),
    1,
  )
  let json_out = env_json.stdout.to_string()
  assert_true(json_out.has_suffix("\n"))
  assert_true(json_out.contains("\"compatible\":false"))
  assert_true(json_out.contains("\"breaking_count\":"))
  assert_false(json_out.contains("\n  "))

  // Breaking CUE diff in SARIF format written atomically to -o out.sarif + exit 1
  let env_sarif = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_break),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format=sarif", "--indent=2", "--fail-on-breaking", "-o",
        "out.sarif", "v1.cue", "v2.cue",
      ],
      env_sarif.io(),
    ),
    1,
  )
  assert_eq(env_sarif.stdout.to_string(), "")
  assert_eq(env_sarif.writes.length(), 1)
  assert_eq(env_sarif.writes[0].0, "out.sarif")
  let sarif_out = env_sarif.writes[0].1
  assert_true(sarif_out.has_suffix("\n"))
  assert_true(sarif_out.contains("\"version\": \"2.1.0\""))
  assert_true(sarif_out.contains("\"artifactLocation\""))
  assert_true(sarif_out.contains("\"uri\": \"v2.cue\""))
}

///|
test "cli diff-schema: JSON Schema, OpenAPI, mixed formats, and stdin" {
  // JSON Schema vs JSON Schema: compatible -> exit 0, breaking -> exit 1
  let js_v1 =
    #|{
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["id"],
    #|  "properties": {
    #|    "id": {"type": "string"},
    #|    "role": {"type": "string", "enum": ["user", "admin"]}
    #|  }
    #|}
    #|
  let js_v2_compat =
    #|{
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["id"],
    #|  "properties": {
    #|    "id": {"type": "string"},
    #|    "role": {"type": "string", "enum": ["user", "admin", "guest"]},
    #|    "nick": {"type": "string"}
    #|  }
    #|}
    #|
  let js_v2_break =
    #|{
    #|  "type": "object",
    #|  "additionalProperties": false,
    #|  "required": ["id", "email"],
    #|  "properties": {
    #|    "id": {"type": "string"},
    #|    "email": {"type": "string"}
    #|  }
    #|}
    #|
  let env_js_ok = MockEnv::new(files=[
    ("old.schema.json", js_v1),
    ("new.schema.json", js_v2_compat),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--fail-on-breaking", "old.schema.json", "new.schema.json",
      ],
      env_js_ok.io(),
    ),
    0,
  )
  assert_true(
    env_js_ok.stdout.to_string().contains("Compatibility: COMPATIBLE"),
  )

  // Explicit --old-format/--new-format allows arbitrary file extension
  let env_js_brk = MockEnv::new(files=[
    ("old.txt", js_v1),
    ("new.txt", js_v2_break),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--old-format", "json-schema", "--new-format=json-schema",
        "--fail-on-breaking", "old.txt", "new.txt",
      ],
      env_js_brk.io(),
    ),
    1,
  )
  assert_true(env_js_brk.stdout.to_string().contains("Compatibility: BREAKING"))

  // OpenAPI YAML diff (examples-style multi-schema + -d Order)
  let oapi_v1 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Order API
    #|  version: "1.0.0"
    #|components:
    #|  schemas:
    #|    Money:
    #|      type: object
    #|      required: [amount]
    #|      properties:
    #|        amount:
    #|          type: number
    #|          minimum: 0
    #|    Order:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id, status]
    #|      properties:
    #|        id:
    #|          type: string
    #|        status:
    #|          type: string
    #|          enum: [PENDING, CONFIRMED]
    #|
  let oapi_v2 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Order API
    #|  version: "2.0.0"
    #|components:
    #|  schemas:
    #|    Money:
    #|      type: object
    #|      required: [amount]
    #|      properties:
    #|        amount:
    #|          type: number
    #|          minimum: 0
    #|    Order:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id, status, currency]
    #|      properties:
    #|        id:
    #|          type: string
    #|        status:
    #|          type: string
    #|          enum: [CONFIRMED]
    #|        currency:
    #|          type: string
    #|    AuditMeta:
    #|      type: object
    #|      properties:
    #|        actor:
    #|          type: string
    #|
  let env_oapi_all = MockEnv::new(files=[
    ("openapi-v1.yaml", oapi_v1),
    ("openapi-v2.yaml", oapi_v2),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format", "json", "--fail-on-breaking", "openapi-v1.yaml",
        "openapi-v2.yaml",
      ],
      env_oapi_all.io(),
    ),
    1,
  )
  let oapi_json = env_oapi_all.stdout.to_string()
  assert_true(oapi_json.contains("\"AuditMeta\""))
  assert_true(oapi_json.contains("\"CS001\""))
  assert_true(oapi_json.contains("\"CS005\""))

  let env_oapi_def = MockEnv::new(files=[
    ("openapi-v1.yaml", oapi_v1),
    ("openapi-v2.yaml", oapi_v2),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "-d", "Money", "--fail-on-breaking", "openapi-v1.yaml", "openapi-v2.yaml",
      ],
      env_oapi_def.io(),
    ),
    0,
  )
  assert_true(
    env_oapi_def.stdout.to_string().contains("Compatibility: COMPATIBLE"),
  )

  // Mixed CUE (via stdin '-') vs JSON Schema
  let cue_user =
    #|#User: close({
    #|	id: string
    #|	role: "user" | "admin"
    #|})
    #|
  let env_mixed = MockEnv::new(
    files=[("user.json", js_v2_compat)],
    stdin=cue_user,
  )
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--old-format", "cue", "--fail-on-breaking", "-", "user.json",
      ],
      env_mixed.io(),
    ),
    0,
  )
  assert_true(
    env_mixed.stdout.to_string().contains("Compatibility: COMPATIBLE"),
  )

  // Mixed CUE file vs JSON Schema stdin (`json:-`)
  let env_mixed_stdin = MockEnv::new(
    files=[("user.cue", cue_user)],
    stdin=js_v2_break,
  )
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--fail-on-breaking", "user.cue", "json:-"],
      env_mixed_stdin.io(),
    ),
    1,
  )
  assert_true(
    env_mixed_stdin.stdout.to_string().contains("Compatibility: BREAKING"),
  )
}

///|
test "cli diff-schema modsys: package dirs, cue.mod imports, and mixed dir+file" {
  let mod_files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/apis@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("common/types.cue", "package common\n\n#Id: string & =~\"^[a-z0-9-]+$\"\n"),
    (
      "v1/order.cue", "package order\n\nimport \"example.com/apis/common\"\n\n#Order: close({\n\tid: common.#Id\n\tqty: int & >=1\n})\n",
    ),
    (
      "v2/order.cue", "package order\n\nimport \"example.com/apis/common\"\n\n#Order: close({\n\tid: common.#Id\n\tqty: int & >=2\n\tnote?: string\n})\n",
    ),
    (
      "v2compat/order.cue", "package order\n\nimport \"example.com/apis/common\"\n\n#Order: close({\n\tid: common.#Id\n\tqty: int & >=1\n\tnote?: string\n})\n",
    ),
    (
      "standalone.cue", "#Order: close({\n\tid: string & =~\"^[a-z0-9-]+$\"\n\tqty: int & >=1\n\tnote?: string\n})\n",
    ),
  ]
  // Two package dirs (compatible -> 0, breaking -> 1)
  let (env_pkg_ok, mfs_pkg_ok) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--fail-on-breaking", "./v1", "./v2compat"],
      env_pkg_ok.io(),
      fs=mfs_pkg_ok.to_module_fs(),
    ),
    0,
  )
  assert_true(
    env_pkg_ok.stdout.to_string().contains("Compatibility: COMPATIBLE"),
  )

  let (env_pkg_brk, mfs_pkg_brk) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--format", "sarif", "--fail-on-breaking", "./v1", "./v2"],
      env_pkg_brk.io(),
      fs=mfs_pkg_brk.to_module_fs(),
    ),
    1,
  )
  let pkg_sarif = env_pkg_brk.stdout.to_string()
  assert_true(pkg_sarif.contains("\"CS006\""))
  assert_true(pkg_sarif.contains("\"CS012\""))

  // Explicit cue.mod-backed .cue files
  let (env_files, mfs_files) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--fail-on-breaking", "v1/order.cue", "v2/order.cue"],
      env_files.io(),
      fs=mfs_files.to_module_fs(),
    ),
    1,
  )
  assert_true(env_files.stdout.to_string().contains("Compatibility: BREAKING"))

  // Mixed dir package + standalone file
  let (env_mix, mfs_mix) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--fail-on-breaking", "./v1", "standalone.cue"],
      env_mix.io(),
      fs=mfs_mix.to_module_fs(),
    ),
    0,
  )
  assert_true(env_mix.stdout.to_string().contains("Compatibility: COMPATIBLE"))
}

///|
test "cli diff-schema errors: usage, help, IO, missing/symlink dirs, and broken schemas" {
  // Help and main help listing
  let env_h = MockEnv::new()
  assert_eq(@cli.run_cli(["help"], env_h.io()), 0)
  assert_true(env_h.stdout.to_string().contains("diff-schema"))
  let env_dh1 = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "diff-schema"], env_dh1.io()), 0)
  assert_true(env_dh1.stdout.to_string().contains("cuesmith diff-schema"))
  let env_dh2 = MockEnv::new()
  assert_eq(@cli.run_cli(["diff-schema", "-h"], env_dh2.io()), 0)
  assert_true(env_dh2.stdout.to_string().contains("cuesmith diff-schema"))

  // Arity < 2 and > 2 -> exit 2
  for
    args in [
      ["diff-schema"],
      ["diff-schema", "a.cue"],
      ["diff-schema", "a.cue", "b.cue", "c.cue"],
    ] {
    let env = MockEnv::new(files=[
      ("a.cue", "x: int\n"),
      ("b.cue", "x: int\n"),
      ("c.cue", "x: int\n"),
    ])
    assert_eq(@cli.run_cli(args, env.io()), 2)
  }

  // Flag validation errors -> exit 2
  for
    args in [
      ["diff-schema", "--indent", "2", "a.cue", "b.cue"],
      ["diff-schema", "--format", "json", "--indent", "-1", "a.cue", "b.cue"],
      ["diff-schema", "--format", "json", "--indent=abc", "a.cue", "b.cue"],
      ["diff-schema", "--format", "xml", "a.cue", "b.cue"],
      ["diff-schema", "--old-format", "toml", "a.cue", "b.cue"],
      ["diff-schema", "--new-format", "toml", "a.cue", "b.cue"],
      ["diff-schema", "--fail-on-breaking=true", "a.cue", "b.cue"],
      ["diff-schema", "--help=1"],
      ["diff-schema", "--bogus", "a.cue", "b.cue"],
      ["diff-schema", "-d", "--", "a.cue", "b.cue"],
      ["diff-schema", "-d=--", "a.cue", "b.cue"],
      ["diff-schema", "-o=", "a.cue", "b.cue"],
      ["diff-schema", "-o", "--", "a.cue", "b.cue"],
      ["diff-schema", "a.txt", "b.cue"],
      ["diff-schema", "-", "-"],
      ["diff-schema", "-", "json:-"],
      ["diff-schema", "a\u{0000}.cue", "b.cue"],
    ] {
    let env = MockEnv::new(
      files=[("a.cue", "x: int\n"), ("b.cue", "x: int\n")],
      stdin="x: int\n",
    )
    assert_eq(@cli.run_cli(args, env.io()), 2)
  }

  // Missing dir, symlink dir, and incompatible --old-format on dir -> exit 2
  let mfs_sym = @modsys.MemoryFs::from_files([
    ("v1/a.cue", "package v1\nx: int\n"),
    ("v2/a.cue", "package v2\nx: int\n"),
  ])
  mfs_sym.add_symlink("symdir")
  let env_miss_dir = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "./v1", "./nope"],
      env_miss_dir.io(),
      fs=mfs_sym.to_module_fs(),
    ),
    2,
  )
  let env_sym_dir = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "./symdir", "./v2"],
      env_sym_dir.io(),
      fs=mfs_sym.to_module_fs(),
    ),
    2,
  )
  let env_bad_dir_fmt = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--old-format", "json-schema", "./v1", "./v2"],
      env_bad_dir_fmt.io(),
      fs=mfs_sym.to_module_fs(),
    ),
    2,
  )

  // Missing file (NotFound) -> exit 2; TooLarge / InvalidUtf8 -> exit 1
  let env_not_found = MockEnv::new(files=[("a.cue", "x: int\n")])
  assert_eq(
    @cli.run_cli(["diff-schema", "a.cue", "missing.cue"], env_not_found.io()),
    2,
  )
  let tiny : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 8,
  }
  let env_big = MockEnv::new(files=[
    ("a.cue", "x: int\n"),
    ("b.cue", "longfield: string\n"),
  ])
  assert_eq(
    @cli.run_cli(["diff-schema", "a.cue", "b.cue"], env_big.io(), limits=tiny),
    1,
  )
  let env_utf8 = MockEnv::new(files=[("a.cue", "x: int\n")])
  env_utf8.bad_utf8["b.cue"] = "invalid utf8"
  assert_eq(@cli.run_cli(["diff-schema", "a.cue", "b.cue"], env_utf8.io()), 1)

  // Broken schema / syntax error / missing -d def -> exit 1 without touching -o
  let env_broken = MockEnv::new(files=[
    ("a.cue", "x: int\n"),
    ("bad.cue", "x: {\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "-o", "out.json", "--format", "json", "a.cue", "bad.cue"],
      env_broken.io(),
    ),
    1,
  )
  assert_eq(env_broken.writes.length(), 0)

  let env_undef = MockEnv::new(files=[
    ("a.cue", "#A: { x: int }\n"),
    ("b.cue", "#A: { x: int }\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "-d", "#Missing", "a.cue", "b.cue"],
      env_undef.io(),
    ),
    1,
  )

  // write_file_atomic failure -> exit 2
  let base_env = MockEnv::new(files=[
    ("a.cue", "x: int\n"),
    ("b.cue", "x: int\n"),
  ])
  let base_io = base_env.io()
  let fail_write_io : @cli.CliIo = {
    ..base_io,
    write_file_atomic: fn(_, _) { Err(IoFailure("disk full")) },
  }
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "-o", "out.txt", "a.cue", "b.cue"],
      fail_write_io,
    ),
    2,
  )
  assert_true(base_env.stderr.to_string().contains("disk full"))
}

///|
test "run_cli: diff-schema -d <Name> mixes OpenAPI with cue.mod package and modsys-imported CUE" {
  let openapi_src =
    #|openapi: "3.0.3"
    #|info:
    #|  title: API
    #|  version: "1.0"
    #|components:
    #|  schemas:
    #|    User:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id]
    #|      properties:
    #|        id:
    #|          type: string
    #|    Meta:
    #|      type: object
    #|      properties:
    #|        tag:
    #|          type: string
  let fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app@v0\"\n"),
    ("api.yaml", openapi_src),
    (
      "base/base.cue",
      (
        #|package base
        #|#UserBase: {
        #|  id: string
        #|  ...
        #|}
      ),
    ),
    (
      "svc_compat/main.cue",
      (
        #|package svc_compat
        #|import "example.com/app/base"
        #|#User: base.#UserBase & {
        #|  note?: string
        #|}
      ),
    ),
    (
      "svc_break/main.cue",
      (
        #|package svc_break
        #|import "example.com/app/base"
        #|#User: base.#UserBase & {
        #|  email: string
        #|}
      ),
    ),
  ]).to_module_fs()
  let env = MockEnv::new(files=[
    ("api.yaml", openapi_src),
    (
      "svc_compat/main.cue",
      (
        #|package svc_compat
        #|import "example.com/app/base"
        #|#User: base.#UserBase & {
        #|  note?: string
        #|}
      ),
    ),
    (
      "svc_break/main.cue",
      (
        #|package svc_break
        #|import "example.com/app/base"
        #|#User: base.#UserBase & {
        #|  email: string
        #|}
      ),
    ),
  ])

  // OpenAPI vs CUE directory package with -d User
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "-d", "User", "--fail-on-breaking", "api.yaml", "./svc_compat",
      ],
      env.io(),
      fs~,
    ),
    0,
  )
  env.stdout.reset()
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "-d", "User", "--fail-on-breaking", "api.yaml", "./svc_break",
      ],
      env.io(),
      fs~,
    ),
    1,
  )
  assert_true(env.stdout.to_string().contains("BREAKING"))

  // OpenAPI vs modsys-imported explicit .cue file with -d #User
  env.stdout.reset()
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "-d", "#User", "--fail-on-breaking", "api.yaml", "svc_compat/main.cue",
      ],
      env.io(),
      fs~,
    ),
    0,
  )
  env.stdout.reset()
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "-d", "#User", "--fail-on-breaking", "api.yaml", "svc_break/main.cue",
      ],
      env.io(),
      fs~,
    ),
    1,
  )

  // Missing -d schema in OpenAPI -> exit 1
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "-d", "Missing", "api.yaml", "./svc_compat"],
      env.io(),
      fs~,
    ),
    1,
  )
}

///|
fn lsp_test_split_chunks(data : Bytes, chunk_size : Int32) -> Array[Bytes] {
  let out : Array[Bytes] = []
  let mut i : Int32 = 0
  while i < data.length() {
    let end = if i + chunk_size > data.length() {
      data.length()
    } else {
      i + chunk_size
    }
    let slice : Array[Byte] = []
    for j in i..<end {
      slice.push(data[j])
    }
    out.push(Bytes::from_array(slice))
    i = end
  }
  out
}

///|
fn lsp_test_concat_frames(frames : Array[Bytes]) -> Bytes {
  let buf : Array[Byte] = []
  for frame in frames {
    for b in frame {
      buf.push(b)
    }
  }
  Bytes::from_array(buf)
}

///|
fn lsp_test_stdio_from_chunks(
  chunks : Array[Bytes],
) -> (@cli.LspStdio, Array[Bytes]) {
  let idx : Ref[Int32] = { val: 0, }
  let written : Array[Bytes] = []
  let stdio : @cli.LspStdio = {
    read_chunk: fn(_max_bytes) {
      if idx.val >= chunks.length() {
        Ok(b"")
      } else {
        let chunk = chunks[idx.val]
        idx.val += 1
        Ok(chunk)
      }
    },
    write_bytes: fn(data) {
      written.push(data)
      Ok(())
    },
  }
  (stdio, written)
}

///|
fn lsp_test_decode_responses(
  written : Array[Bytes],
) -> Array[@lsp.JsonValue] raise Error {
  let reader = @lsp.FrameReader::new()
  let payloads : Array[String] = []
  for frame in written {
    match reader.push_bytes(frame) {
      Ok(ps) =>
        for p in ps {
          payloads.push(p)
        }
      Err(e) => fail("invalid LSP response frame: \{e.format()}")
    }
  }
  assert_false(reader.has_pending())
  let out : Array[@lsp.JsonValue] = []
  for payload in payloads {
    match @lsp.JsonValue::parse(payload) {
      Ok(v) => out.push(v)
      Err(msg) => fail("invalid JSON-RPC response payload: \{msg}")
    }
  }
  out
}

///|
test "cli lsp: help, usage errors, and missing stdio transport" {
  let env1 = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "lsp"], env1.io()), 0)
  assert_eq(env1.stdout.to_string(), "Usage: cuesmith lsp\n")
  assert_eq(env1.stderr.to_string(), "")

  let env2 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp", "--help"], env2.io()), 0)
  assert_eq(env2.stdout.to_string(), "Usage: cuesmith lsp\n")
  assert_eq(env2.stderr.to_string(), "")

  let env3 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp", "--unknown", "-h"], env3.io()), 0)
  assert_eq(env3.stdout.to_string(), "Usage: cuesmith lsp\n")
  assert_eq(env3.stderr.to_string(), "")

  let env4 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp", "--unknown"], env4.io()), 2)
  assert_eq(env4.stdout.to_string(), "")
  assert_true(env4.stderr.to_string().contains("unknown flag '--unknown'"))

  let env5 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp", "foo"], env5.io()), 2)
  assert_eq(env5.stdout.to_string(), "")
  assert_true(env5.stderr.to_string().contains("unexpected argument 'foo'"))

  let env6 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp"], env6.io()), 2)
  assert_eq(env6.stdout.to_string(), "")
  assert_eq(
    env6.stderr.to_string(),
    "cuesmith lsp: stdio transport unavailable\n",
  )

  let env7 = MockEnv::new()
  assert_true(
    @cli.run_cli(["help"], env7.io()) == 0 &&
    env7.stdout.to_string().contains("  lsp "),
  )
}

///|
test "cli lsp: full chunked session (initialize, didOpen, hover, shutdown, exit)" {
  let uri = "file:///ws/main.cue"
  let cue_src =
    #|package app
    #|
    #|// Server listening port
    #|port: int | *8080
    #|
  let req_init = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("id", @lsp.JsonValue::int(1)),
    ("method", JString("initialize")),
    ("params", @lsp.JsonValue::obj([])),
  ]).stringify()
  let notif_inited = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("method", JString("initialized")),
    ("params", @lsp.JsonValue::obj([])),
  ]).stringify()
  let notif_open = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("method", JString("textDocument/didOpen")),
    (
      "params",
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("uri", JString(uri)),
            ("languageId", JString("cue")),
            ("version", @lsp.JsonValue::int(1)),
            ("text", JString(cue_src)),
          ]),
        ),
      ]),
    ),
  ]).stringify()
  let req_hover = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("id", @lsp.JsonValue::int(2)),
    ("method", JString("textDocument/hover")),
    (
      "params",
      @lsp.JsonValue::obj([
        ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        (
          "position",
          @lsp.JsonValue::obj([
            ("line", @lsp.JsonValue::int(3)),
            ("character", @lsp.JsonValue::int(1)),
          ]),
        ),
      ]),
    ),
  ]).stringify()
  let req_shutdown = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("id", @lsp.JsonValue::int(3)),
    ("method", JString("shutdown")),
    ("params", @lsp.JsonValue::obj([])),
  ]).stringify()
  let notif_exit = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("method", JString("exit")),
    ("params", @lsp.JsonValue::obj([])),
  ]).stringify()

  let wire = lsp_test_concat_frames([
    @lsp.encode_frame(req_init),
    @lsp.encode_frame(notif_inited),
    @lsp.encode_frame(notif_open),
    @lsp.encode_frame(req_hover),
    @lsp.encode_frame(req_shutdown),
    @lsp.encode_frame(notif_exit),
  ])
  let chunks = lsp_test_split_chunks(wire, 13)
  let (stdio, written) = lsp_test_stdio_from_chunks(chunks)
  let env = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp"], env.io(), cwd="/ws", lsp_stdio=stdio), 0)
  assert_eq(env.stdout.to_string(), "")
  assert_eq(env.stderr.to_string(), "")

  let messages = lsp_test_decode_responses(written)
  // initialize + publishDiagnostics + hover + shutdown = 4 messages
  assert_eq(messages.length(), 4)
  assert_eq(messages[0].get("id"), Some(@lsp.JsonValue::int(1)))
  assert_true(messages[0].get("result").unwrap().get("capabilities") is Some(_))
  assert_eq(
    messages[1].get("method"),
    Some(JString("textDocument/publishDiagnostics")),
  )
  assert_eq(messages[1].get("params").unwrap().get("uri"), Some(JString(uri)))
  assert_eq(messages[2].get("id"), Some(@lsp.JsonValue::int(2)))
  let hover_val = messages[2]
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  assert_true(hover_val.contains("Server listening port"))
  assert_eq(messages[3].get("id"), Some(@lsp.JsonValue::int(3)))
  assert_eq(messages[3].get("result"), Some(JNull))
}

///|
test "cli lsp: exit without shutdown, malformed Content-Length, and IO failures" {
  // 1. exit without shutdown -> exit 1
  let req_init = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("id", @lsp.JsonValue::int(1)),
    ("method", JString("initialize")),
    ("params", @lsp.JsonValue::obj([])),
  ]).stringify()
  let notif_exit = @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("method", JString("exit")),
    ("params", @lsp.JsonValue::obj([])),
  ]).stringify()
  let wire1 = lsp_test_concat_frames([
    @lsp.encode_frame(req_init),
    @lsp.encode_frame(notif_exit),
  ])
  let (stdio1, written1) = lsp_test_stdio_from_chunks(
    lsp_test_split_chunks(wire1, 17),
  )
  let env1 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp"], env1.io(), lsp_stdio=stdio1), 1)
  assert_eq(env1.stderr.to_string(), "")
  let msgs1 = lsp_test_decode_responses(written1)
  assert_eq(msgs1.length(), 1)
  assert_eq(msgs1[0].get("id"), Some(@lsp.JsonValue::int(1)))

  // 2. Malformed Content-Length -> exit 1, error ONLY on stderr, stdout empty
  let (stdio2, written2) = lsp_test_stdio_from_chunks([
    b"Content-Length: nope\r\n\r\n",
  ])
  let env2 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp"], env2.io(), lsp_stdio=stdio2), 1)
  assert_eq(written2.length(), 0)
  assert_eq(env2.stdout.to_string(), "")
  assert_true(env2.stderr.to_string().contains("invalid LSP header"))

  // 3. read_chunk IO error -> exit 1, error on stderr, stdout empty
  let stdio3 : @cli.LspStdio = {
    read_chunk: fn(_n) { Err(IoFailure("stdin broken")) },
    write_bytes: fn(_b) { Ok(()) },
  }
  let env3 = MockEnv::new()
  assert_eq(@cli.run_cli(["lsp"], env3.io(), lsp_stdio=stdio3), 1)
  assert_eq(env3.stdout.to_string(), "")
  assert_true(env3.stderr.to_string().contains("stdin broken"))
}

///|
test "cli diff-schema: markdown format (--fail-on-breaking, -o, --indent rejection)" {
  let cue_v1 =
    #|#Deployment: close({
    #|	name: string
    #|	replicas: int & >=1 & <=50
    #|})
    #|
  let cue_v2_compat =
    #|#Deployment: close({
    #|	name: string
    #|	replicas: int & >=1 & <=50
    #|	dryRun?: bool
    #|})
    #|
  let cue_v2_break =
    #|#Deployment: close({
    #|	name: string
    #|	replicas: int & >=2 & <=50
    #|	owner: string
    #|})
    #|

  // help diff-schema mentions markdown
  let env_help = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "diff-schema"], env_help.io()), 0)
  assert_true(env_help.stdout.to_string().contains("markdown"))

  // Compatible diff in markdown -> exit 0
  let env_ok = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_compat),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format", "markdown", "--fail-on-breaking", "v1.cue", "v2.cue",
      ],
      env_ok.io(),
    ),
    0,
  )
  let ok_md = env_ok.stdout.to_string()
  assert_true(ok_md.has_suffix("\n"))
  assert_true(ok_md.contains("## CueSmith Schema Compatibility Report"))
  assert_true(ok_md.contains("COMPATIBLE"))
  assert_true(
    ok_md.contains("| Severity | Rule | Path | Old | New | Details |"),
  )

  // Breaking diff in markdown with --fail-on-breaking -> exit 1
  let env_brk = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_break),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format", "markdown", "--fail-on-breaking", "v1.cue", "v2.cue",
      ],
      env_brk.io(),
    ),
    1,
  )
  let brk_md = env_brk.stdout.to_string()
  assert_true(brk_md.has_suffix("\n"))
  assert_true(brk_md.contains("BREAKING"))
  assert_true(brk_md.contains("v1.cue"))
  assert_true(brk_md.contains("v2.cue"))

  // -o report.md writes atomically and exits 1 with --fail-on-breaking
  let env_out = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_break),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format=markdown", "--fail-on-breaking", "-o", "report.md",
        "v1.cue", "v2.cue",
      ],
      env_out.io(),
    ),
    1,
  )
  assert_eq(env_out.stdout.to_string(), "")
  assert_eq(env_out.writes.length(), 1)
  assert_eq(env_out.writes[0].0, "report.md")
  assert_true(env_out.writes[0].1.has_suffix("\n"))
  assert_true(
    env_out.writes[0].1.contains("## CueSmith Schema Compatibility Report"),
  )

  // --indent with --format markdown -> exit 2
  let env_ind = MockEnv::new(files=[
    ("v1.cue", cue_v1),
    ("v2.cue", cue_v2_compat),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format", "markdown", "--indent", "2", "v1.cue", "v2.cue",
      ],
      env_ind.io(),
    ),
    2,
  )
  assert_true(env_ind.stderr.to_string().contains("--indent"))
}

///|
test "cli graph: mermaid, dot, json, --include-stdlib, -o, :pkg, and help" {
  // Help and main help listing
  let env_main = MockEnv::new()
  assert_eq(@cli.run_cli(["--help"], env_main.io()), 0)
  assert_true(env_main.stdout.to_string().contains("graph"))

  for args in [["help", "graph"], ["graph", "--help"], ["graph", "-h"]] {
    let env_h = MockEnv::new()
    assert_eq(@cli.run_cli(args, env_h.io()), 0)
    assert_true(env_h.stdout.to_string().contains("cuesmith graph"))
  }

  let mod_files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/platform@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("schema/service.cue", "package schema\n\n#Service: {\n\tname: string\n}\n"),
    (
      "defaults/prod.cue", "package defaults\n\nimport \"example.com/platform/schema\"\n\n#Prod: schema.#Service & {\n\treplicas: *3 | int\n}\n",
    ),
    (
      "app/main.cue", "package app\n\nimport (\n\t\"strings\"\n\t\"example.com/platform/defaults\"\n)\n\napi: defaults.#Prod & {\n\tname: strings.ToLower(\"API\")\n}\n",
    ),
    ("multi/a.cue", "package alpha\n\nx: 1\n"),
    ("multi/b.cue", "package beta\n\ny: 2\n"),
  ]

  // Default format (mermaid), without stdlib
  let (env_mmd, mfs_mmd) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(["graph", "./app"], env_mmd.io(), fs=mfs_mmd.to_module_fs()),
    0,
  )
  let mmd_out = env_mmd.stdout.to_string()
  assert_true(mmd_out.has_suffix("\n"))
  assert_true(mmd_out.has_prefix("graph TD\n"))
  assert_true(mmd_out.contains("example.com/platform/app"))
  assert_true(mmd_out.contains("example.com/platform/defaults"))
  assert_true(mmd_out.contains("example.com/platform/schema"))
  assert_false(mmd_out.contains("strings"))

  // Mermaid with --include-stdlib
  let (env_mmd_std, mfs_mmd_std) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["graph", "--include-stdlib", "./app"],
      env_mmd_std.io(),
      fs=mfs_mmd_std.to_module_fs(),
    ),
    0,
  )
  let mmd_std_out = env_mmd_std.stdout.to_string()
  assert_true(mmd_std_out.contains("strings"))
  assert_true(mmd_std_out.contains("-.->"))

  // DOT format with --include-stdlib
  let (env_dot, mfs_dot) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["graph", "--format", "dot", "--include-stdlib", "./app"],
      env_dot.io(),
      fs=mfs_dot.to_module_fs(),
    ),
    0,
  )
  let dot_out = env_dot.stdout.to_string()
  assert_true(dot_out.has_suffix("\n"))
  assert_true(dot_out.has_prefix("digraph cuesmith_deps {\n"))
  assert_true(dot_out.contains("\"example.com/platform/app\""))
  assert_true(dot_out.contains("\"strings\""))
  assert_true(dot_out.contains("[style=dashed]"))

  // JSON format with --indent 0 and -o
  let (env_json, mfs_json) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      [
        "graph", "--format=json", "--indent", "0", "--include-stdlib", "-o", "graph.json",
        "./app",
      ],
      env_json.io(),
      fs=mfs_json.to_module_fs(),
    ),
    0,
  )
  assert_eq(env_json.stdout.to_string(), "")
  assert_eq(env_json.writes.length(), 1)
  assert_eq(env_json.writes[0].0, "graph.json")
  let json_out = env_json.writes[0].1
  assert_true(json_out.has_suffix("\n"))
  assert_false(json_out.contains("\n  "))
  assert_true(json_out.contains("\"module\":\"example.com/platform@v0\""))
  assert_true(json_out.contains("\"id\":\"strings\""))
  assert_true(json_out.contains("\"is_stdlib\":true"))

  // :pkg qualifier target
  let (env_qual, mfs_qual) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["graph", "--format", "json", "./multi:alpha"],
      env_qual.io(),
      fs=mfs_qual.to_module_fs(),
    ),
    0,
  )
  assert_true(env_qual.stdout.to_string().contains("\"pkg_name\": \"alpha\""))
}

///|
test "cli graph errors: usage, missing/symlink/file targets, module errors, and IO failure" {
  let mod_files : Array[(String, String)] = [
    ("cue.mod/module.cue", "module: \"example.com/app@v0\"\n"),
    ("app/main.cue", "package app\n\nx: 1\n"),
  ]

  // Missing fs -> exit 2
  let env_nofs = MockEnv::new(files=mod_files)
  assert_eq(@cli.run_cli(["graph", "./app"], env_nofs.io()), 2)
  assert_true(env_nofs.stderr.to_string().contains("filesystem"))

  // Usage errors -> exit 2
  for
    args in [
      ["graph"],
      ["graph", "./app", "./app"],
      ["graph", "--format", "xml", "./app"],
      ["graph", "--indent", "4", "./app"],
      ["graph", "--format", "dot", "--indent", "4", "./app"],
      ["graph", "--format", "json", "--indent", "-1", "./app"],
      ["graph", "--format", "json", "--indent=abc", "./app"],
      ["graph", "--include-stdlib=true", "./app"],
      ["graph", "--help=1"],
      ["graph", "--bogus", "./app"],
      ["graph", "-o", "", "./app"],
      ["graph", "-o", "--", "./app"],
      ["graph", "-o", "bad\u{0000}out", "./app"],
      ["graph", ""],
      ["graph", "app\u{0000}dir"],
      ["graph", "./missing"],
      ["graph", "app/main.cue"],
      ["graph", "./app:"],
      ["graph", "./app:bad pkg"],
    ] {
    let (env, mfs) = make_mem_env(mod_files)
    assert_eq(@cli.run_cli(args, env.io(), fs=mfs.to_module_fs()), 2)
    assert_true(env.stderr.to_string().length() > 0)
  }

  // Symlink target dir -> exit 2
  let mfs_sym = @modsys.MemoryFs::from_files(mod_files)
  mfs_sym.add_symlink("symapp")
  let env_sym = MockEnv::new()
  assert_eq(
    @cli.run_cli(["graph", "./symapp"], env_sym.io(), fs=mfs_sym.to_module_fs()),
    2,
  )
  assert_true(env_sym.stderr.to_string().contains("symlink"))

  // Import cycle -> module error exit 1
  let (env_cyc, mfs_cyc) = make_mem_env([
    ("cue.mod/module.cue", "module: \"example.com/cyc@v0\"\n"),
    ("a/a.cue", "package a\n\nimport \"example.com/cyc/b\"\n\nx: b.y\n"),
    ("b/b.cue", "package b\n\nimport \"example.com/cyc/a\"\n\ny: a.x\n"),
  ])
  assert_eq(
    @cli.run_cli(["graph", "./a"], env_cyc.io(), fs=mfs_cyc.to_module_fs()),
    1,
  )
  assert_true(env_cyc.stderr.to_string().contains("cycle"))

  // Write failure on -o -> exit 2
  let (env_wfail, mfs_wfail) = make_mem_env(mod_files)
  let base_io = env_wfail.io()
  let fail_io : @cli.CliIo = {
    ..base_io,
    write_file_atomic: fn(_p, _c) { Err(IoFailure("disk full")) },
  }
  assert_eq(
    @cli.run_cli(
      ["graph", "-o", "out.mmd", "./app"],
      fail_io,
      fs=mfs_wfail.to_module_fs(),
    ),
    2,
  )
  assert_true(env_wfail.stderr.to_string().contains("disk full"))

  // max_output_bytes enforcement on graph --format json and diff-schema --format markdown
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  }
  let (env_g_lim_std, mfs_g_lim_std) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["graph", "--format", "json", "./app"],
      env_g_lim_std.io(),
      limits=tight_limits,
      fs=mfs_g_lim_std.to_module_fs(),
    ),
    1,
  )
  assert_eq(env_g_lim_std.stdout.to_string(), "")
  assert_true(env_g_lim_std.stderr.to_string().contains("output size"))

  let (env_g_lim_out, mfs_g_lim_out) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["graph", "--format", "json", "-o", "deps.json", "./app"],
      env_g_lim_out.io(),
      limits=tight_limits,
      fs=mfs_g_lim_out.to_module_fs(),
    ),
    1,
  )
  assert_eq(env_g_lim_out.stdout.to_string(), "")
  assert_eq(env_g_lim_out.writes.length(), 0)
  assert_true(env_g_lim_out.stderr.to_string().contains("output size"))

  let env_d_lim = MockEnv::new(files=[
    ("old.cue", "a: int"),
    ("new.cue", "a: int & >=1"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format", "markdown", "-o", "diff.md", "old.cue", "new.cue",
      ],
      env_d_lim.io(),
      limits=tight_limits,
    ),
    1,
  )
  assert_eq(env_d_lim.stdout.to_string(), "")
  assert_eq(env_d_lim.writes.length(), 0)
  assert_true(env_d_lim.stderr.to_string().contains("output size"))

  // Huge --indent must abort before allocating indent spaces when max_output_bytes is tight
  let env_d_ind_json = MockEnv::new(files=[
    ("old.cue", "a: int"),
    ("new.cue", "a: int"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format", "json", "--indent", "100000", "old.cue", "new.cue",
      ],
      env_d_ind_json.io(),
      limits=tight_limits,
    ),
    1,
  )
  assert_eq(env_d_ind_json.stdout.to_string(), "")
  assert_eq(env_d_ind_json.writes.length(), 0)
  assert_true(env_d_ind_json.stderr.to_string().contains("output size"))

  let env_d_ind_sarif = MockEnv::new(files=[
    ("old.cue", "a: int"),
    ("new.cue", "a: int"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "diff-schema", "--format", "sarif", "--indent", "1000000000", "old.cue",
        "new.cue",
      ],
      env_d_ind_sarif.io(),
      limits=tight_limits,
    ),
    1,
  )
  assert_eq(env_d_ind_sarif.stdout.to_string(), "")
  assert_eq(env_d_ind_sarif.writes.length(), 0)
  assert_true(env_d_ind_sarif.stderr.to_string().contains("output size"))

  let (env_g_ind_json, mfs_g_ind_json) = make_mem_env(mod_files)
  assert_eq(
    @cli.run_cli(
      ["graph", "--format", "json", "--indent", "100000", "./app"],
      env_g_ind_json.io(),
      limits=tight_limits,
      fs=mfs_g_ind_json.to_module_fs(),
    ),
    1,
  )
  assert_eq(env_g_ind_json.stdout.to_string(), "")
  assert_eq(env_g_ind_json.writes.length(), 0)
  assert_true(env_g_ind_json.stderr.to_string().contains("output size"))
}

///|
test "cli output budget: eval, vet --json, export, import/export-schema, fmt, and trim" {
  // 1. Nested non-empty object + huge --indent aborted before indent spaces on eval/export/export-schema
  let tight16 : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  }
  for
    argv in [
      ["eval", "--out", "json", "--indent", "100000", "nested.cue"],
      ["export", "--out", "json", "--indent", "100000", "nested.cue"],
      [
        "export-schema", "-d", "#S", "--indent", "100000", "-o", "out.schema.json",
        "nested.cue",
      ],
    ] {
    let env = MockEnv::new(files=[
      ("nested.cue", "#S: { a: { b: 1 } }\na: { b: 1 }\n"),
    ])
    assert_eq(@cli.run_cli(argv, env.io(), limits=tight16), 1)
    assert_eq(env.stdout.to_string(), "")
    assert_eq(env.writes.length(), 0)
    assert_true(env.stderr.to_string().contains("output size"))
  }

  // 2. Exact multi-byte UTF-8 boundary (including trailing `\n`) on export / import-schema / export-schema
  let exp_ref = MockEnv::new(files=[("utf8.cue", "msg: \"你好\"\n")])
  assert_eq(
    @cli.run_cli(["export", "--indent", "0", "utf8.cue"], exp_ref.io()),
    0,
  )
  let exp_bytes = exp_ref.stdout
    .to_string()
    .to_array()
    .fold(init=0, fn(acc, ch) {
      let c = ch.to_int()
      acc + (if c < 0x80 { 1 } else if c < 0x800 { 2 } else { 3 })
    })
  assert_eq(
    @cli.run_cli(
      ["export", "--indent", "0", "utf8.cue"],
      MockEnv::new(files=[("utf8.cue", "msg: \"你好\"\n")]).io(),
      limits={ ..@eval.EvalLimits::default(), max_output_bytes: exp_bytes, },
    ),
    0,
  )
  let exp_under = MockEnv::new(files=[("utf8.cue", "msg: \"你好\"\n")])
  assert_eq(
    @cli.run_cli(["export", "--indent", "0", "utf8.cue"], exp_under.io(), limits={
      ..@eval.EvalLimits::default(),
      max_output_bytes: exp_bytes - 1,
    }),
    1,
  )
  assert_eq(exp_under.stdout.to_string(), "")
  assert_true(exp_under.stderr.to_string().contains("output size"))

  let imp_ref = MockEnv::new(files=[
    ("in.schema.json", "{\"type\":\"string\",\"default\":\"你好\"}"),
  ])
  assert_eq(@cli.run_cli(["import-schema", "in.schema.json"], imp_ref.io()), 0)
  let imp_bytes = imp_ref.stdout
    .to_string()
    .to_array()
    .fold(init=0, fn(acc, ch) {
      let c = ch.to_int()
      acc + (if c < 0x80 { 1 } else if c < 0x800 { 2 } else { 3 })
    })
  let imp_exact = MockEnv::new(files=[
    ("in.schema.json", "{\"type\":\"string\",\"default\":\"你好\"}"),
    ("keep.cue", "// original\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "-o", "keep.cue", "in.schema.json"],
      imp_exact.io(),
      limits={ ..@eval.EvalLimits::default(), max_output_bytes: imp_bytes, },
    ),
    0,
  )
  assert_eq(imp_exact.writes.length(), 1)
  let imp_under = MockEnv::new(files=[
    ("in.schema.json", "{\"type\":\"string\",\"default\":\"你好\"}"),
    ("keep.cue", "// original\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "-o", "keep.cue", "in.schema.json"],
      imp_under.io(),
      limits={ ..@eval.EvalLimits::default(), max_output_bytes: imp_bytes - 1, },
    ),
    1,
  )
  assert_eq(imp_under.stdout.to_string(), "")
  assert_eq(imp_under.writes.length(), 0)
  assert_true(imp_under.stderr.to_string().contains("output size"))

  let es_ref = MockEnv::new(files=[("s.cue", "#S: { \"键\": \"值\" }\n")])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d", "#S", "--indent", "0", "s.cue"],
      es_ref.io(),
    ),
    0,
  )
  let es_bytes = es_ref.stdout
    .to_string()
    .to_array()
    .fold(init=0, fn(acc, ch) {
      let c = ch.to_int()
      acc + (if c < 0x80 { 1 } else if c < 0x800 { 2 } else { 3 })
    })
  let es_under = MockEnv::new(files=[
    ("s.cue", "#S: { \"键\": \"值\" }\n"),
    ("old.json", "{}\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["export-schema", "-d", "#S", "--indent", "0", "-o", "old.json", "s.cue"],
      es_under.io(),
      limits={ ..@eval.EvalLimits::default(), max_output_bytes: es_bytes - 1, },
    ),
    1,
  )
  assert_eq(es_under.stdout.to_string(), "")
  assert_eq(es_under.writes.length(), 0)
  assert_true(es_under.stderr.to_string().contains("output size"))

  // 3. vet --json honors max_output_bytes (both passing & error JSON)
  let env_vet_ok = MockEnv::new(files=[
    ("s.cue", "a: int"),
    ("d.json", "{\"a\": 1}"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "s.cue", "d.json"],
      env_vet_ok.io(),
      limits=tight16,
    ),
    1,
  )
  assert_eq(env_vet_ok.stdout.to_string(), "")
  assert_true(env_vet_ok.stderr.to_string().contains("output size"))

  let env_vet_err = MockEnv::new(files=[
    ("s.cue", "a: int & >0"),
    ("d.json", "{\"a\": -5}"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "s.cue", "d.json"],
      env_vet_err.io(),
      limits=tight16,
    ),
    1,
  )
  assert_eq(env_vet_err.stdout.to_string(), "")
  assert_true(env_vet_err.stderr.to_string().contains("output size"))

  // 4. fmt two-phase cumulative budget: two dirty files individually <= 16 bytes, together > 16 bytes -> 0 writes!
  let env_fmt_two = MockEnv::new(files=[
    ("a.cue", "a:   1\n"), // formatted "a: 1\n" (5 bytes)
    ("b.cue", "b:   12345678\n"), // formatted "b: 12345678\n" (12 bytes) -> 5+12=17 > 16
  ])
  assert_eq(
    @cli.run_cli(["fmt", "a.cue", "b.cue"], env_fmt_two.io(), limits=tight16),
    1,
  )
  assert_eq(env_fmt_two.writes.length(), 0)
  assert_true(env_fmt_two.stderr.to_string().contains("output size"))

  // Unchanged file consumes 0 write-back budget; dirty file <= 16 bytes still succeeds
  let env_fmt_unchanged = MockEnv::new(files=[
    ("clean.cue", "longunchangedkey: 1234567890\n"),
    ("b.cue", "b:   12345678\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["fmt", "clean.cue", "b.cue"],
      env_fmt_unchanged.io(),
      limits=tight16,
    ),
    0,
  )
  assert_eq(env_fmt_unchanged.writes.length(), 1)
  assert_eq(env_fmt_unchanged.writes[0].0, "b.cue")

  // fmt mixing stdin (-) and dirty file exceeding cumulative budget -> empty stdout and 0 file writes
  let env_fmt_mix = MockEnv::new(
    files=[("b.cue", "b:   12345678\n")],
    stdin="a:   1\n",
  )
  assert_eq(
    @cli.run_cli(["fmt", "-", "b.cue"], env_fmt_mix.io(), limits=tight16),
    1,
  )
  assert_eq(env_fmt_mix.stdout.to_string(), "")
  assert_eq(env_fmt_mix.writes.length(), 0)
  assert_true(env_fmt_mix.stderr.to_string().contains("output size"))

  // fmt --check tight budget
  let env_fmt_chk = MockEnv::new(files=[
    ("very_long_unformatted_name.cue", "a:1\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["fmt", "--check", "very_long_unformatted_name.cue"],
      env_fmt_chk.io(),
      limits=tight16,
    ),
    1,
  )
  assert_eq(env_fmt_chk.stdout.to_string(), "")
  assert_true(env_fmt_chk.stderr.to_string().contains("output size"))

  // 5. trim -w two changed files individually <= 16 bytes, combined > 16 bytes -> 0 writes!
  let trim_f1 = "#A: { x: *1 | int }\n" + "a: #A & { x: 1 }\n"
  let trim_f2 = "#B: { x: *1 | int }\n" + "b: #B & { x: 1 }\n"
  let lim45 : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 45,
  }
  let env_trim_two = MockEnv::new(files=[("a.cue", trim_f1), ("b.cue", trim_f2)])
  assert_eq(
    @cli.run_cli(
      ["trim", "-w", "a.cue", "b.cue"],
      env_trim_two.io(),
      limits=lim45,
    ),
    1,
  )
  assert_eq(env_trim_two.writes.length(), 0)
  assert_true(env_trim_two.stderr.to_string().contains("output size"))

  // trim --check and --diff under tight 16-byte budget
  let env_trim_chk = MockEnv::new(files=[("long_redundant_file.cue", trim_f1)])
  assert_eq(
    @cli.run_cli(
      ["trim", "--check", "long_redundant_file.cue"],
      env_trim_chk.io(),
      limits=tight16,
    ),
    1,
  )
  assert_eq(env_trim_chk.stdout.to_string(), "")
  assert_true(env_trim_chk.stderr.to_string().contains("output size"))

  let env_trim_diff = MockEnv::new(files=[("long_redundant_file.cue", trim_f1)])
  assert_eq(
    @cli.run_cli(
      ["trim", "--diff", "long_redundant_file.cue"],
      env_trim_diff.io(),
      limits=tight16,
    ),
    1,
  )
  assert_eq(env_trim_diff.stdout.to_string(), "")
  assert_true(env_trim_diff.stderr.to_string().contains("output size"))

  // 6. fmt multi-file / stdin mix with syntax error -> zero disk writes & zero stdout!
  let env_fmt_err = MockEnv::new(files=[
    ("a.cue", "a:   1\n"),
    ("broken.cue", "b: {\n"),
  ])
  assert_eq(@cli.run_cli(["fmt", "a.cue", "broken.cue"], env_fmt_err.io()), 1)
  assert_eq(env_fmt_err.writes.length(), 0)
  assert_eq(env_fmt_err.stdout.to_string(), "")
  assert_true(env_fmt_err.stderr.to_string().contains("broken.cue"))

  let env_fmt_stdin_err = MockEnv::new(
    files=[("broken.cue", "b: {\n")],
    stdin="a:   1\n",
  )
  assert_eq(@cli.run_cli(["fmt", "-", "broken.cue"], env_fmt_stdin_err.io()), 1)
  assert_eq(env_fmt_stdin_err.stdout.to_string(), "")
  assert_true(env_fmt_stdin_err.stderr.to_string().contains("broken.cue"))

  // fmt --check detects unformatted when formatted output expands past original bytes
  let env_fmt_expand = MockEnv::new(files=[("expand.cue", "a:1\n")])
  assert_eq(
    @cli.run_cli(["fmt", "--check", "expand.cue"], env_fmt_expand.io()),
    1,
  )
  assert_eq(env_fmt_expand.stdout.to_string(), "expand.cue\n")

  // trim --diff aborts early via unified_diff_bounded when old line has huge padding
  let pad_sb = StringBuilder()
  for _ in 0..<256 {
    pad_sb.write_char(' ')
  }
  let trim_padded = "#A: { x: *1 | int }\na: #A & { x:" +
    pad_sb.to_string() +
    "1 }\n"
  let env_trim_pad = MockEnv::new(files=[("pad.cue", trim_padded)])
  let lim64 : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 64,
  }
  assert_eq(
    @cli.run_cli(["trim", "--diff", "pad.cue"], env_trim_pad.io(), limits=lim64),
    1,
  )
  assert_eq(env_trim_pad.stdout.to_string(), "")
  assert_true(env_trim_pad.stderr.to_string().contains("output size"))
}

///|
test "cli vet -d recursive schema and multi-document session isolation" {
  let rec_schema =
    #|#Node: close({
    #|  foo?: #Node
    #|  val?: int
    #|})
  let js_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "properties": { "foo": { "$ref": "#" } },
    #|  "additionalProperties": false
    #|}
  let files : Array[(String, String)] = [
    ("node.cue", rec_schema),
    ("ref.schema.json", js_schema),
    ("node_good.json", "{\"foo\":{\"val\":1}}"),
    ("node_bad.json", "{\"foo\":{\"bar\":false}}"),
    ("good.json", "{\"foo\":{\"foo\":false}}"),
    ("bad.json", "{\"foo\":{\"bar\":false}}"),
  ]
  // Recursive CUE -d across both orderings [bad, good] and [good, bad] in one command
  let env_bg = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "-d", "#Node", "--json", "node.cue", "node_bad.json", "node_good.json",
      ],
      env_bg.io(),
    ),
    1,
  )
  let out_bg = env_bg.stdout.to_string()
  assert_true(out_bg.contains("node_bad.json"))
  assert_false(out_bg.contains("node_good.json"))

  let env_gb = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "-d", "#Node", "--json", "node.cue", "node_good.json", "node_bad.json",
      ],
      env_gb.io(),
    ),
    1,
  )
  let out_gb = env_gb.stdout.to_string()
  assert_true(out_gb.contains("node_bad.json"))
  assert_false(out_gb.contains("node_good.json"))

  // Direct JSON Schema vet with recursive $ref across [good, bad]
  let env_js = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "ref.schema.json", "good.json",
        "bad.json",
      ],
      env_js.io(),
    ),
    1,
  )
  let out_js = env_js.stdout.to_string()
  assert_true(out_js.contains("bad.json"))
  assert_false(out_js.contains("good.json"))
}

///|
test "cli eval rejects snapshot ResourceLimit instead of printing bottom" {
  let dag_opt =
    #|let x0 = 0
    #|let x1 = [x0, x0]
    #|let x2 = [x1, x1]
    #|let x3 = [x2, x2]
    #|let x4 = [x3, x3]
    #|let x5 = [x4, x4]
    #|let x6 = [x5, x5]
    #|let x7 = [x6, x6]
    #|let x8 = [x7, x7]
    #|let x9 = [x8, x8]
    #|let x10 = [x9, x9]
    #|let x11 = [x10, x10]
    #|let x12 = [x11, x11]
    #|a?: x12
    #|ok: 1
  let env = MockEnv::new(files=[("dag_opt.cue", dag_opt)])
  let tight_steps : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 400,
  }
  assert_eq(
    @cli.run_cli(["eval", "dag_opt.cue"], env.io(), limits=tight_steps),
    1,
  )
  assert_eq(env.stdout.to_string(), "")
  assert_true(env.stderr.to_string().contains("exceeds limit"))
}

///|
test "cli vet --schema-format json-schema validates unevaluatedProperties, unevaluatedItems, YAML, and schema error isolation" {
  let uneval_props_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "allOf": [
    #|    { "properties": { "a": { "type": "integer" } } }
    #|  ],
    #|  "properties": { "b": { "type": "string" } },
    #|  "unevaluatedProperties": false
    #|}
  let uneval_props_yaml =
    #|$schema: "https://json-schema.org/draft/2020-12/schema"
    #|type: object
    #|allOf:
    #|  - properties:
    #|      a:
    #|        type: integer
    #|properties:
    #|  b:
    #|    type: string
    #|unevaluatedProperties: false
  let uneval_items_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "array",
    #|  "prefixItems": [{ "type": "string" }],
    #|  "contains": { "type": "integer", "minimum": 10 },
    #|  "unevaluatedItems": false
    #|}
  let plain_uneval_schema =
    #|{
    #|  "properties": { "ok": { "type": "boolean" } },
    #|  "unevaluatedProperties": false
    #|}
  let draft07_uneval_schema =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "type": "object",
    #|  "unevaluatedProperties": false
    #|}
  let dup_key_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "type": "string"
    #|}
  let files : Array[(String, String)] = [
    ("props.schema.json", uneval_props_schema),
    ("props.yaml", uneval_props_yaml),
    ("items.schema.json", uneval_items_schema),
    ("plain_uneval.json", plain_uneval_schema),
    ("d07_uneval.schema.json", draft07_uneval_schema),
    ("dup.schema.json", dup_key_schema),
    ("broken.schema.json", "{not valid json"),
    ("ok.json", "{\"a\":1,\"b\":\"hi\"}\n"),
    ("bad.json", "{\"a\":1,\"extra\":true}\n"),
    ("ok.yaml", "a: 2\nb: ok\n"),
    ("bad.yaml", "a: 2\nextra: true\n"),
    ("malformed.json", "{bad\n"),
    ("arr_ok.json", "[\"head\", 15]\n"),
    ("arr_bad.json", "[\"head\", 15, \"stray\"]\n"),
    ("plain_ok.json", "{\"ok\":true}\n"),
    ("plain_bad.json", "{\"ok\":true,\"extra\":1}\n"),
  ]
  // 1. Multi-file pass (JSON + YAML) with explicit --schema-format json-schema
  let env_pass = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "props.schema.json", "ok.json",
        "ok.yaml",
      ],
      env_pass.io(),
    ),
    0,
  )
  assert_eq(env_pass.stdout.to_string(), "{\"ok\":true,\"errors\":[]}\n")
  // 2. Multi-file pass + fail (JSON + YAML) reports exact `file` fields only for failing inputs
  let env_mix = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "props.schema.json", "ok.json",
        "bad.json", "ok.yaml", "bad.yaml",
      ],
      env_mix.io(),
    ),
    1,
  )
  let out_mix = env_mix.stdout.to_string()
  assert_true(out_mix.contains("\"file\":\"bad.json\""))
  assert_true(out_mix.contains("\"file\":\"bad.yaml\""))
  assert_false(out_mix.contains("\"file\":\"ok.json\""))
  assert_false(out_mix.contains("\"file\":\"ok.yaml\""))
  assert_false(out_mix.contains("\"file\":\"props.schema.json\""))
  // 3. YAML schema source + -d "#Schema" explicit default
  let env_yaml_sch = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "-d", "#Schema", "props.yaml", "ok.json",
      ],
      env_yaml_sch.io(),
    ),
    0,
  )
  let env_yaml_bad = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "props.yaml", "bad.yaml",
      ],
      env_yaml_bad.io(),
    ),
    1,
  )
  assert_true(env_yaml_bad.stdout.to_string().contains("\"file\":\"bad.yaml\""))
  // 4. Auto-detected JSON Schema (with unevaluatedProperties even without $schema)
  let env_auto_ok = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      ["vet", "plain_uneval.json", "plain_ok.json"],
      env_auto_ok.io(),
    ),
    0,
  )
  let env_auto_bad = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "plain_uneval.json", "plain_bad.json"],
      env_auto_bad.io(),
    ),
    1,
  )
  assert_true(
    env_auto_bad.stdout.to_string().contains("\"file\":\"plain_bad.json\""),
  )
  // 5. unevaluatedItems with prefixItems + contains
  let env_items = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "items.schema.json", "arr_ok.json",
        "arr_bad.json",
      ],
      env_items.io(),
    ),
    1,
  )
  let out_items = env_items.stdout.to_string()
  assert_true(out_items.contains("\"file\":\"arr_bad.json\""))
  assert_false(out_items.contains("\"file\":\"arr_ok.json\""))
  // 6. Data syntax error + validation error isolation
  let env_data_syn = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "props.schema.json", "malformed.json",
        "ok.json", "bad.json",
      ],
      env_data_syn.io(),
    ),
    1,
  )
  let out_data_syn = env_data_syn.stdout.to_string()
  assert_true(out_data_syn.contains("\"file\":\"malformed.json\""))
  assert_true(out_data_syn.contains("\"file\":\"bad.json\""))
  assert_false(out_data_syn.contains("\"file\":\"ok.json\""))
  // 7. Draft-07 unevaluatedProperties rejected fail-closed, attributed ONCE to schema file
  let env_d07 = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "d07_uneval.schema.json",
        "ok.json", "bad.json",
      ],
      env_d07.io(),
    ),
    1,
  )
  let out_d07 = env_d07.stdout.to_string()
  assert_true(out_d07.contains("\"file\":\"d07_uneval.schema.json\""))
  assert_true(out_d07.contains("\"kind\":\"InvalidArg\""))
  assert_false(out_d07.contains("\"file\":\"ok.json\""))
  assert_false(out_d07.contains("\"file\":\"bad.json\""))
  // 8. Broken JSON syntax & duplicate keys in schema report schema file ONCE, not data files
  let env_brk = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "broken.schema.json",
        "ok.json", "bad.json",
      ],
      env_brk.io(),
    ),
    1,
  )
  let out_brk = env_brk.stdout.to_string()
  assert_true(out_brk.contains("\"file\":\"broken.schema.json\""))
  assert_false(out_brk.contains("\"file\":\"ok.json\""))
  assert_false(out_brk.contains("\"file\":\"bad.json\""))
  let env_dup = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "dup.schema.json", "ok.json",
        "bad.json",
      ],
      env_dup.io(),
    ),
    1,
  )
  let out_dup = env_dup.stdout.to_string()
  assert_true(out_dup.contains("\"file\":\"dup.schema.json\""))
  assert_false(out_dup.contains("\"file\":\"ok.json\""))
  assert_false(out_dup.contains("\"file\":\"bad.json\""))
  // 9. Custom -d #Other or -t flag does NOT bypass CUE import fail-closed path
  let env_other_d = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "-d", "#Other", "--json", "props.schema.json",
        "ok.json",
      ],
      env_other_d.io(),
    ),
    1,
  )
  assert_true(
    env_other_d.stdout.to_string().contains("\"file\":\"props.schema.json\""),
  )
  let env_tag = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "-t", "env=prod", "--json", "props.schema.json",
        "ok.json",
      ],
      env_tag.io(),
    ),
    1,
  )
  assert_true(
    env_tag.stdout.to_string().contains("\"file\":\"props.schema.json\""),
  )
  // 10. Dynamic schema ($dynamicRef + $dynamicAnchor + unevaluatedProperties)
  let dyn_uneval_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "https://example.com/root",
    #|  "$dynamicAnchor": "node",
    #|  "type": "object",
    #|  "properties": {
    #|    "kind": { "type": "string" },
    #|    "child": { "$dynamicRef": "#node" }
    #|  },
    #|  "unevaluatedProperties": false,
    #|  "$defs": {
    #|    "extended": {
    #|      "$id": "https://example.com/ext",
    #|      "$dynamicAnchor": "node",
    #|      "type": "object",
    #|      "properties": {
    #|        "extra": { "type": "integer" }
    #|      },
    #|      "$ref": "https://example.com/root"
    #|    }
    #|  }
    #|}
  let env_dyn = MockEnv::new(files=[
    ("dyn.schema.json", dyn_uneval_schema),
    ("dyn_ok.json", "{\"kind\":\"root\",\"child\":{\"kind\":\"leaf\"}}\n"),
    (
      "dyn_bad.json", "{\"kind\":\"root\",\"child\":{\"kind\":\"leaf\",\"bogus\":1}}\n",
    ),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "dyn.schema.json", "dyn_ok.json",
        "dyn_bad.json",
      ],
      env_dyn.io(),
    ),
    1,
  )
  let out_dyn = env_dyn.stdout.to_string()
  assert_true(out_dyn.contains("\"file\":\"dyn_bad.json\""))
  assert_false(out_dyn.contains("\"file\":\"dyn_ok.json\""))
  assert_false(out_dyn.contains("\"file\":\"dyn.schema.json\""))
}

///|
test "cli vet & import-schema: --schema-resource and --schema-resource-map validation, paths, and help" {
  // 1. Help text mentions new flags on both vet and import-schema
  let env_hv = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "vet"], env_hv.io()), 0)
  let hv = env_hv.stdout.to_string()
  assert_true(hv.contains("--schema-resource"))
  assert_true(hv.contains("--schema-resource-map"))

  let env_hi = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "import-schema"], env_hi.io()), 0)
  let hi = env_hi.stdout.to_string()
  assert_true(hi.contains("--schema-resource"))
  assert_true(hi.contains("--schema-resource-map"))

  // 2. Valid schemas pass with repeatable --schema-resource / --schema-resource-map (including `=`, trailing `#`, and `./` normalization)
  let simple_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "required": ["id"],
    #|  "properties": { "id": { "type": "integer" } }
    #|}
  let base_files : Array[(String, String)] = [
    ("schema.json", simple_schema),
    ("ok.json", "{\"id\": 1}\n"),
    ("bad.json", "{\"id\": \"no\"}\n"),
    ("res/a=b.json", "{\"type\": \"string\"}"),
    ("dir/sub/c.json", "{\"type\": \"integer\"}"),
    ("dir/d.json", "{\"type\": \"boolean\"}"),
    ("shared/e.json", "{\"type\": \"number\"}"),
    (
      "dir/map.json", "{\"http://example.com/c\":\"sub/c.json\",\"http://example.com/d#\":\"./d.json\",\"http://example.com/e\":\"../shared/e.json\"}",
    ),
    ("C:\\abs\\abs.json", "{\"type\": \"null\"}"),
  ]
  let env_ok = MockEnv::new(files=base_files)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource=http://example.com/ab#=res/a=b.json", "--schema-resource",
        "urn:example:abs", "--schema-resource-map", "./dir/map.json", "schema.json",
        "ok.json",
      ],
      env_ok.io(),
    ),
    2,
  )
  // Missing `=` in second --schema-resource above exited 2; now pass valid `URI=PATH` on all flags
  let env_pass = MockEnv::new(files=base_files)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource=http://example.com/ab#=./res/a=b.json", "--schema-resource",
        "urn:example:abs=C:\\abs\\abs.json", "--schema-resource-map=./dir/map.json",
        "--json", "schema.json", "ok.json",
      ],
      env_pass.io(),
    ),
    0,
  )
  assert_eq(env_pass.stdout.to_string(), "{\"ok\":true,\"errors\":[]}\n")

  // `import-schema` also accepts both repeatable flags + cwd relative resolution
  let env_imp = MockEnv::new(files=[
    ("work/schema.json", simple_schema),
    ("work/dir/map.json", "{\"http://example.com/c\":\"sub/c.json\"}"),
    ("work/dir/sub/c.json", "{\"type\":\"integer\"}"),
    ("work/extra.json", "{\"type\":\"string\"}"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--schema-resource", "http://example.com/extra=extra.json",
        "--schema-resource-map=dir/map.json", "work/schema.json",
      ],
      env_imp.io(),
      cwd="work",
    ),
    0,
  )
  assert_true(env_imp.stdout.to_string().contains("#Schema:"))

  // 3. Invalid --schema-resource flag values -> exit 2
  let bad_inline_flags : Array[String] = [
    "not-an-assignment", "=a.json", "http://example.com/a=", "not-a-uri=a.json",
    "1bad://example.com/a=a.json", "bad_scheme://example.com/a=a.json", "path/foo:bar=a.json",
    "http://example.com/a b=a.json", "http://example.com/a%ZZ=a.json", "http://example.com/a#frag=a.json",
    "http://example.com/a##=a.json", "http://example.com/a\u{0000}=a.json", "http://example.com/a=a\u{0000}.json",
  ]
  for bad in bad_inline_flags {
    let e_vet = MockEnv::new(files=base_files)
    assert_eq(
      @cli.run_cli(
        ["vet", "--schema-resource", bad, "schema.json", "ok.json"],
        e_vet.io(),
      ),
      2,
    )
    assert_true(e_vet.stderr.to_string().length() > 0)

    let e_imp = MockEnv::new(files=base_files)
    assert_eq(
      @cli.run_cli(
        ["import-schema", "--schema-resource", bad, "schema.json"],
        e_imp.io(),
      ),
      2,
    )
    assert_true(e_imp.stderr.to_string().length() > 0)
  }

  // Missing argument for --schema-resource / --schema-resource-map
  for flag in ["--schema-resource", "--schema-resource-map"] {
    let e_miss = MockEnv::new(files=base_files)
    assert_eq(@cli.run_cli(["vet", flag], e_miss.io()), 2)
    let e_dash = MockEnv::new(files=base_files)
    assert_eq(
      @cli.run_cli(["import-schema", flag, "--", "schema.json"], e_dash.io()),
      2,
    )
  }
  let e_empty_map = MockEnv::new(files=base_files)
  assert_eq(
    @cli.run_cli(
      ["vet", "--schema-resource-map=", "schema.json", "ok.json"],
      e_empty_map.io(),
    ),
    2,
  )
  let e_nul_map = MockEnv::new(files=base_files)
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--schema-resource-map", "m\u{0000}.json", "schema.json",
      ],
      e_nul_map.io(),
    ),
    2,
  )

  // 4. Duplicate URIs (including normalized trailing `#`) across flags and manifests -> exit 2
  let e_dup1 = MockEnv::new(files=base_files)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource", "http://example.com/x=dir/d.json", "--schema-resource",
        "http://example.com/x#=dir/d.json", "schema.json", "ok.json",
      ],
      e_dup1.io(),
    ),
    2,
  )
  let e_dup2 = MockEnv::new(files=base_files)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource", "http://example.com/d=dir/d.json", "--schema-resource-map",
        "dir/map.json", "schema.json", "ok.json",
      ],
      e_dup2.io(),
    ),
    2,
  )
  let e_dup3 = MockEnv::new(files=base_files)
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--schema-resource-map", "dir/map.json", "--schema-resource",
        "http://example.com/c=dir/sub/c.json", "schema.json",
      ],
      e_dup3.io(),
    ),
    2,
  )
}

///|
test "cli vet & import-schema: resource map JSON errors, IO errors, deduplicated reads, budgets, and incompatibilities" {
  let simple_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "integer"
    #|}
  // 1. Manifest JSON syntax/structure/value validation -> exit 2
  let bad_manifests : Array[(String, String)] = [
    ("bad_json.json", "{not json"),
    ("trailing.json", "{\"http://example.com/a\":\"a.json\",}"),
    ("not_obj.json", "[\"a.json\"]"),
    ("bad_val_num.json", "{\"http://example.com/a\":123}"),
    ("bad_val_empty.json", "{\"http://example.com/a\":\"\"}"),
    ("bad_val_nul.json", "{\"http://example.com/a\":\"a\\u0000.json\"}"),
    ("bad_uri.json", "{\"relative.json\":\"a.json\"}"),
    ("bad_frag.json", "{\"http://example.com/a#def\":\"a.json\"}"),
    (
      "dup_same.json", "{\"http://example.com/a\":\"a.json\",\"http://example.com/a\":\"a.json\"}",
    ),
    (
      "dup_norm.json", "{\"http://example.com/a\":\"a.json\",\"http://example.com/a#\":\"a.json\"}",
    ),
  ]
  for pair in bad_manifests {
    let e_v = MockEnv::new(files=[
      ("schema.json", simple_schema),
      ("ok.json", "1\n"),
      ("a.json", "{}"),
      pair,
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--schema-resource-map", pair.0, "schema.json", "ok.json"],
        e_v.io(),
      ),
      2,
    )
    assert_true(e_v.stderr.to_string().length() > 0)

    let e_i = MockEnv::new(files=[
      ("schema.json", simple_schema),
      ("a.json", "{}"),
      pair,
    ])
    assert_eq(
      @cli.run_cli(
        ["import-schema", "--schema-resource-map", pair.0, "schema.json"],
        e_i.io(),
      ),
      2,
    )
    assert_true(e_i.stderr.to_string().length() > 0)
  }

  // 2. IO failures on manifest and mapped resource files (NotFound / IoFailure -> exit 2; InvalidUtf8 -> exit 1; --json emits JSON)
  let e_miss_map = MockEnv::new(files=[
    ("schema.json", simple_schema),
    ("ok.json", "1\n"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-resource-map", "missing_map.json", "schema.json",
        "ok.json",
      ],
      e_miss_map.io(),
    ),
    2,
  )
  assert_true(e_miss_map.stdout.to_string().contains("\"kind\":\"IoError\""))
  assert_true(
    e_miss_map.stdout.to_string().contains("\"file\":\"missing_map.json\""),
  )

  let e_miss_res = MockEnv::new(files=[
    ("schema.json", simple_schema),
    ("ok.json", "1\n"),
    ("map.json", "{\"http://example.com/a\":\"sub/missing.json\"}"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-resource-map", "map.json", "schema.json", "ok.json",
      ],
      e_miss_res.io(),
    ),
    2,
  )
  assert_true(
    e_miss_res.stdout.to_string().contains("\"file\":\"sub/missing.json\""),
  )

  let e_utf8_res = MockEnv::new(files=[
    ("schema.json", simple_schema),
    ("ok.json", "1\n"),
  ])
  e_utf8_res.bad_utf8["bad_utf8.json"] = "invalid byte at 0"
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-resource", "http://example.com/a=bad_utf8.json",
        "schema.json", "ok.json",
      ],
      e_utf8_res.io(),
    ),
    1,
  )
  assert_true(
    e_utf8_res.stdout.to_string().contains("\"kind\":\"SyntaxError\""),
  )
  assert_true(
    e_utf8_res.stdout.to_string().contains("\"file\":\"bad_utf8.json\""),
  )

  let e_iof_imp = MockEnv::new(files=[("schema.json", simple_schema)])
  e_iof_imp.io_fail["err.json"] = "permission denied"
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--schema-resource", "http://example.com/a=err.json", "schema.json",
      ],
      e_iof_imp.io(),
    ),
    2,
  )
  assert_true(e_iof_imp.stderr.to_string().contains("err.json"))

  // 3. Each unique resolved path is read once even when multiple URIs map to it, and cumulative byte budget is enforced
  let read_counts : Map[String, Int32] = Map([])
  let env_once = MockEnv::new(files=[
    ("schema.json", simple_schema),
    ("ok.json", "42\n"),
    ("shared.json", "{\"type\":\"string\"}"),
    (
      "map.json", "{\"http://example.com/a\":\"./shared.json\",\"http://example.com/b\":\"shared.json\"}",
    ),
  ])
  let base_io = env_once.io()
  let counted_io : @cli.CliIo = {
    ..base_io,
    read_file: fn(path, limit) {
      read_counts[path] = read_counts.get(path).unwrap_or(0) + 1
      (base_io.read_file)(path, limit)
    },
  }
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource-map", "map.json", "--schema-resource", "http://example.com/c=shared.json",
        "schema.json", "ok.json",
      ],
      counted_io,
    ),
    0,
  )
  assert_eq(read_counts.get("shared.json"), Some(1))

  // Cumulative budget TooLarge across manifest + resources + schema -> exit 1 ResourceLimit
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 120,
  }
  let e_big_res = MockEnv::new(files=[
    ("schema.json", simple_schema),
    ("ok.json", "1\n"),
    ("big.json", "{\"description\":\"" + "x".repeat(120) + "\"}"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-resource", "http://example.com/big=big.json",
        "schema.json", "ok.json",
      ],
      e_big_res.io(),
      limits=tight_limits,
    ),
    1,
  )
  assert_true(
    e_big_res.stdout.to_string().contains("\"kind\":\"ResourceLimit\""),
  )

  let e_big_imp = MockEnv::new(files=[
    ("schema.json", simple_schema),
    ("r1.json", "{\"type\":\"string\",\"minLength\":1}"),
    ("r2.json", "{\"type\":\"string\",\"maxLength\":5}"),
  ])
  let lim_imp : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 90,
  }
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--schema-resource", "http://example.com/1=r1.json", "--schema-resource",
        "http://example.com/2=r2.json", "schema.json",
      ],
      e_big_imp.io(),
      limits=lim_imp,
    ),
    1,
  )
  assert_true(e_big_imp.stderr.to_string().contains("exceeds limit"))

  // 4. MAX_CLI_FILES (256) limit on combined external resource map
  let big_map_buf = StringBuilder()
  big_map_buf.write_char('{')
  let map_files_256 : Array[(String, String)] = [
    ("schema.json", simple_schema),
    ("ok.json", "1\n"),
    ("unit.json", "{}"),
  ]
  for i in 0..<@cli.MAX_CLI_FILES {
    if i > 0 {
      big_map_buf.write_char(',')
    }
    big_map_buf.write_string("\"http://example.com/r\{i}\":\"unit.json\"")
  }
  big_map_buf.write_char('}')
  map_files_256.push(("m256.json", big_map_buf.to_string()))
  let e_256 = MockEnv::new(files=map_files_256)
  assert_eq(
    @cli.run_cli(
      ["vet", "--schema-resource-map", "m256.json", "schema.json", "ok.json"],
      e_256.io(),
    ),
    0,
  )
  let e_257 = MockEnv::new(files=map_files_256)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-resource-map", "m256.json", "--schema-resource",
        "http://example.com/extra=unit.json", "schema.json", "ok.json",
      ],
      e_257.io(),
    ),
    1,
  )
  assert_true(e_257.stdout.to_string().contains("\"kind\":\"ResourceLimit\""))

  // 5. Incompatibilities in vet -> exit 2
  let (e_pkg, mfs_pkg) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("app/main.cue", "package app\nx: 1\n"),
    ("unit.json", "{}"),
    ("ok.json", "1\n"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource", "http://example.com/u=unit.json", "./app", "ok.json",
      ],
      e_pkg.io(),
      fs=mfs_pkg.to_module_fs(),
    ),
    2,
  )
  let incompat_files : Array[(String, String)] = [
    ("s.cue", "x: int\n"),
    ("s.json", simple_schema),
    (
      "oa.yaml", "openapi: '3.1.0'\ncomponents:\n  schemas:\n    A:\n      type: integer\n",
    ),
    ("unit.json", "{}"),
    ("ok.json", "1\n"),
  ]
  for
    args in (
      [
        [
          "vet", "--schema-format", "cue", "--schema-resource", "http://example.com/u=unit.json",
          "s.json", "ok.json",
        ],
        [
          "vet", "--schema-format", "openapi", "--schema-resource", "http://example.com/u=unit.json",
          "oa.yaml", "ok.json",
        ],
        [
          "vet", "--schema-resource", "http://example.com/u=unit.json", "s.cue",
          "ok.json",
        ],
        [
          "vet", "--schema-resource", "http://example.com/u=unit.json", "oa.yaml",
          "ok.json",
        ],
        ["vet", "--schema-resource", "http://example.com/u=unit.json", "s.json"],
      ] : Array[Array[String]]) {
    let e_inc = MockEnv::new(files=incompat_files)
    assert_eq(@cli.run_cli(args, e_inc.io()), 2)
    assert_true(e_inc.stderr.to_string().length() > 0)
  }

  // 6. Auto-detection of $ref/$id-only schema and non-keyword schema with --schema-resource
  let e_auto_enum = MockEnv::new(files=[
    ("enum.json", "{\"enum\":[1,2]}"),
    ("unit.json", "{}"),
    ("ok.json", "1\n"),
    ("bad.json", "3\n"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource", "http://example.com/u=unit.json", "enum.json",
        "ok.json",
      ],
      e_auto_enum.io(),
    ),
    0,
  )
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-resource", "http://example.com/u=unit.json", "enum.json",
        "bad.json",
      ],
      e_auto_enum.io(),
    ),
    1,
  )
  let e_auto_ref = MockEnv::new(files=[
    ("ref_only.json", "{\"$ref\":\"https://example.com/unmapped\"}"),
    ("ok.json", "{}\n"),
  ])
  assert_eq(
    @cli.run_cli(["vet", "--json", "ref_only.json", "ok.json"], e_auto_ref.io()),
    1,
  )
  assert_true(e_auto_ref.stdout.to_string().contains("\"kind\":\"InvalidArg\""))
}

///|
test "cli vet & import-schema: end-to-end cross-document $ref/$dynamicRef and fail-closed file://" {
  // `tree_schema` matches `remotes/draft2020-12/tree.json` (descriptions omitted)
  // and `strict_tree` matches the strict-tree case in `tests/draft2020-12/dynamicRef.json`
  // from JSON-Schema-Test-Suite@55719286 (Copyright (c) 2012 Julian Berman, MIT;
  // see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`).
  let tree_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/tree.json",
    #|  "$dynamicAnchor": "node",
    #|  "type": "object",
    #|  "properties": {
    #|    "data": true,
    #|    "children": { "type": "array", "items": { "$dynamicRef": "#node" } }
    #|  }
    #|}
  let strict_tree =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/strict-tree.json",
    #|  "$dynamicAnchor": "node",
    #|  "$ref": "tree.json",
    #|  "unevaluatedProperties": false
    #|}
  let files : Array[(String, String)] = [
    ("remotes/tree.json", tree_schema),
    (
      "remotes/map.json", "{\"http://localhost:1234/draft2020-12/tree.json\":\"tree.json\"}",
    ),
    ("strict-tree.schema.json", strict_tree),
    ("ok_tree.json", "{\"data\":1,\"children\":[{\"data\":2}]}\n"),
    ("bad_tree.json", "{\"data\":1,\"children\":[{\"daat\":2}]}\n"),
    ("draft7_num.json", "{\"type\":\"integer\",\"minimum\":10}"),
    (
      "draft7_main.schema.json", "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"type\":\"object\",\"required\":[\"n\"],\"properties\":{\"n\":{\"$ref\":\"http://example.com/d7/num.json\"}}}",
    ),
    ("ok_d7.json", "{\"n\":12}\n"),
    ("bad_d7.json", "{\"n\":5}\n"),
    ("secret.json", "{\"type\":\"integer\"}"),
    (
      "file_ref.schema.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$ref\":\"file:///secret.json\"}",
    ),
  ]

  // 1. Direct vet passes & rejects cross-doc strict-tree (with unevaluatedProperties)
  let e1 = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--schema-resource-map", "remotes/map.json",
        "strict-tree.schema.json", "ok_tree.json",
      ],
      e1.io(),
    ),
    0,
  )
  let e2 = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "--schema-resource-map",
        "remotes/map.json", "strict-tree.schema.json", "bad_tree.json",
      ],
      e2.io(),
    ),
    1,
  )
  assert_true(e2.stdout.to_string().contains("\"kind\":\"FieldNotAllowed\""))

  // 2. import-schema fails closed on cross-doc unevaluatedProperties (exit 1 InvalidArg)
  let e_imp_fail = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--schema-resource-map", "remotes/map.json", "strict-tree.schema.json",
      ],
      e_imp_fail.io(),
    ),
    1,
  )
  assert_true(e_imp_fail.stderr.to_string().contains("unevaluatedProperties"))

  // 3. Draft-07 cross-doc import-schema + vet -t path both work via --schema-resource
  let e_imp_d7 = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "import-schema", "--schema-resource", "http://example.com/d7/num.json=draft7_num.json",
        "draft7_main.schema.json",
      ],
      e_imp_d7.io(),
    ),
    0,
  )
  assert_true(e_imp_d7.stdout.to_string().contains("#Schema:"))

  let e_vet_d7_import = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "-t", "env=ok", "--schema-resource",
        "http://example.com/d7/num.json=draft7_num.json", "draft7_main.schema.json",
        "ok_d7.json",
      ],
      e_vet_d7_import.io(),
    ),
    0,
  )
  let e_vet_d7_bad = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "-t", "env=ok", "--schema-resource",
        "http://example.com/d7/num.json=draft7_num.json", "draft7_main.schema.json",
        "bad_d7.json",
      ],
      e_vet_d7_bad.io(),
    ),
    1,
  )

  // 4. Real local file exists at `secret.json`, but unmapped `file:///secret.json` MUST fail closed (`InvalidArg`)
  let e_file_sec = MockEnv::new(files~)
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--schema-format", "json-schema", "--json", "file_ref.schema.json",
        "ok_tree.json",
      ],
      e_file_sec.io(),
    ),
    1,
  )
  assert_true(e_file_sec.stdout.to_string().contains("\"kind\":\"InvalidArg\""))
}

///|
test "cli vet & import-schema: fail-closed invalid ECMA-262 regex escapes" {
  let invalid_patterns : Array[String] = [
    "^\\\\p{^L}+$", "^\\\\pL+$", "^\\\\p{Latin}+$", "^\\\\p{letter}+$", "^\\\\c1$",
    "^\\\\p{Emoji}+$", "^[\\\\p{^L}]$", "^[\\\\p{letter}]$", "^[\\\\c1]$",
  ]
  let dialects : Array[String] = [
    "https://json-schema.org/draft/2020-12/schema", "http://json-schema.org/draft-07/schema#",
  ]
  let sentinel = "#KeepMe: true\n"
  for dialect in dialects {
    for pat in invalid_patterns {
      let pat_schema = "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"\{pat}\"}"
      let prop_schema = "{\"$schema\":\"\{dialect}\",\"type\":\"object\",\"patternProperties\":{\"\{pat}\":{\"type\":\"string\"}}}"
      for
        entry in [
          ("pat.schema.json", pat_schema, "\"abc\""),
          ("prop.schema.json", prop_schema, "{\"abc\":\"ok\"}"),
        ] {
        let (schema_name, schema_src, sample_data) = entry
        let e_vet = MockEnv::new(files=[
          (schema_name, schema_src),
          ("data.json", sample_data),
        ])
        assert_eq(
          @cli.run_cli(
            [
              "vet", "--schema-format", "json-schema", "--json", schema_name, "data.json",
            ],
            e_vet.io(),
          ),
          1,
        )
        let vet_out = e_vet.stdout.to_string()
        let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
        assert_true(
          @codec.validate_strict_json_with_budget(vet_out, budget) is Ok(_),
        )
        assert_true(vet_out.contains("\"ok\":false"))
        assert_true(vet_out.contains("\"kind\":\"InvalidArg\""))
        assert_eq(e_vet.stderr.to_string(), "")

        let e_imp = MockEnv::new(files=[
          (schema_name, schema_src),
          ("out.cue", sentinel),
        ])
        assert_eq(
          @cli.run_cli(
            ["import-schema", "-o", "out.cue", schema_name],
            e_imp.io(),
          ),
          1,
        )
        assert_eq(e_imp.writes.length(), 0)
        assert_eq(e_imp.files.get("out.cue"), Some(sentinel))
        assert_true(e_imp.stderr.to_string().length() > 0)
      }
    }
  }
}

///|
test "cli export-schema: fail-closed non-ECMA regex escapes" {
  let sentinel = "{\"sentinel\":true}\n"
  for
    bad_cue in [
      "#S: { a: =~\"\\\\Aabc\\\\z\" }\n", "#S: { a: =~\"\\\\p{^L}\" }\n", "#S: { a: =~\"\\\\pL\" }\n",
      "#S: { a: =~\"[[:alpha:]]\" }\n", "#S: { a: =~\"^\\\\s$\" }\n", "#S: { a: =~\"^.$\" }\n",
      "#S: { m: { [=~\"^a.b$\"]: int } }\n",
    ] {
    let e_exp = MockEnv::new(files=[
      ("s.cue", bad_cue),
      ("out.schema.json", sentinel),
    ])
    assert_eq(
      @cli.run_cli(
        ["export-schema", "-d", "#S", "-o", "out.schema.json", "s.cue"],
        e_exp.io(),
      ),
      1,
    )
    assert_eq(e_exp.writes.length(), 0)
    assert_eq(e_exp.files.get("out.schema.json"), Some(sentinel))
    assert_true(e_exp.stderr.to_string().length() > 0)
  }
  match
    @codec.export_json_schema("#S: { a: =~\"\\\\Aabc\\\\z\" }", def_name="#S") {
    Ok(_) => fail("expected export_json_schema to reject \\A...\\z")
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
  // Portable RE2 regexes continue to export cleanly
  let e_ok = MockEnv::new(files=[
    ("ok.cue", "#S: { a: =~\"^[a-z0-9]+$\", m: { [=~\"^x_\"]: int } }\n"),
  ])
  assert_eq(@cli.run_cli(["export-schema", "-d", "#S", "ok.cue"], e_ok.io()), 0)
  assert_true(e_ok.stdout.to_string().contains("\"pattern\": \"^[a-z0-9]+$\""))
}

///|
test "wave5 ecmascript regex vet and import" {
  let dialects : Array[String] = [
    "https://json-schema.org/draft/2020-12/schema", "http://json-schema.org/draft-07/schema#",
  ]
  for dialect in dialects {
    let cases : Array[(String, Array[String], Array[String])] = [
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"^\\\\p{Letter}+$\"}",
        ["\"hello\"", "\"café\"", "\"αβ\""],
        ["\"abc1\"", "\"\"", "\"hello!\""],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"^\\\\p{digit}+$\"}",
        ["\"042\"", "\"9\""],
        ["\"42a\"", "\"\""],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"^\\\\cC$\"}",
        ["\"\\u0003\""],
        ["\"C\"", "\"c\"", "\"\\u0004\""],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"^\\\\cc$\"}",
        ["\"\\u0003\""],
        ["\"C\"", "\"c\"", "\"\\u0004\""],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"^\\\\p{Script=Latin}+$\"}",
        ["\"Hello\"", "\"café\""],
        ["\"αβ\"", "\"123\""],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"^\\\\P{ASCII}+$\"}",
        ["\"éα中\""],
        ["\"a\"", "\"aé\"", "\"0\""],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"string\",\"pattern\":\"^[-\\\\p{Letter}]+$\"}",
        ["\"foo-bar\"", "\"café-noir\"", "\"-\""],
        ["\"foo_bar\"", "\"a1\""],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"object\",\"patternProperties\":{\"^\\\\p{Letter}+$\":{\"type\":\"integer\"},\"^\\\\p{digit}+$\":{\"type\":\"string\"}},\"additionalProperties\":false}",
        ["{\"alpha\":1,\"café\":2,\"42\":\"ok\"}"],
        ["{\"alpha\":\"bad\"}", "{\"42\":99}", "{\"bad_key\":1}"],
      ),
      (
        "{\"$schema\":\"\{dialect}\",\"type\":\"object\",\"patternProperties\":{\"^\\\\p{Letter}+$\":{\"type\":\"integer\"}}}",
        ["{\"αβ\":1,\"café\":2,\"123\":\"hello\"}", "{\"123\":\"hello\"}"],
        [
          "{\"αβ\":\"bad\",\"123\":\"hello\"}", "{\"foo\":\"bad\",\"123\":\"hello\"}",
        ],
      ),
    ]
    for tc in cases {
      let (schema_src, good_list, bad_list) = tc
      let e_imp = MockEnv::new(files=[("schema.json", schema_src)])
      assert_eq(@cli.run_cli(["import-schema", "schema.json"], e_imp.io()), 0)
      let imported_cue = e_imp.stdout.to_string()
      assert_true(imported_cue.contains("#Schema:"))
      for good_data in good_list {
        let e_v = MockEnv::new(files=[
          ("schema.json", schema_src),
          ("good.json", good_data),
        ])
        assert_eq(
          @cli.run_cli(
            [
              "vet", "--schema-format", "json-schema", "schema.json", "good.json",
            ],
            e_v.io(),
          ),
          0,
        )
        let e_iv = MockEnv::new(files=[
          ("imported.cue", imported_cue),
          ("good.json", good_data),
        ])
        assert_eq(
          @cli.run_cli(
            ["vet", "-d", "#Schema", "imported.cue", "good.json"],
            e_iv.io(),
          ),
          0,
        )
      }
      for bad_data in bad_list {
        let e_v = MockEnv::new(files=[
          ("schema.json", schema_src),
          ("bad.json", bad_data),
        ])
        assert_eq(
          @cli.run_cli(
            [
              "vet", "--schema-format", "json-schema", "--json", "schema.json", "bad.json",
            ],
            e_v.io(),
          ),
          1,
        )
        assert_true(e_v.stdout.to_string().contains("\"ok\":false"))
        let e_iv = MockEnv::new(files=[
          ("imported.cue", imported_cue),
          ("bad.json", bad_data),
        ])
        assert_eq(
          @cli.run_cli(
            ["vet", "-d", "#Schema", "--json", "imported.cue", "bad.json"],
            e_iv.io(),
          ),
          1,
        )
        assert_true(e_iv.stdout.to_string().contains("\"ok\":false"))
      }
    }
  }
}

///|
test "cli vet --content-assertion exit-2 guardrails and import-schema fail-closed" {
  // 1. Help text mentions --content-assertion on vet only
  let e_hv = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "vet"], e_hv.io()), 0)
  assert_true(e_hv.stdout.to_string().contains("--content-assertion"))

  // 2. Exit-2 guardrails on vet --content-assertion misuse and import-schema unknown flag
  let files : Array[(String, String)] = [
    ("schema.cue", "x: string\n"),
    ("data.cue", "x: \"ok\"\n"),
    ("schema.json", "{\"type\":\"string\"}\n"),
    ("data.json", "\"ok\"\n"),
    (
      "oa.yaml", "openapi: '3.1.0'\ncomponents:\n  schemas:\n    A:\n      type: string\n",
    ),
  ]
  for
    args in (
      [
        ["vet", "--content-assertion=foo", "schema.json", "data.json"],
        ["vet", "--content-assertion=true", "schema.json", "data.json"],
        ["vet", "--content-assertion"],
        ["vet", "--content-assertion", "schema.json"],
        ["vet", "--content-assertion", "schema.cue", "data.cue"],
        ["vet", "--content-assertion", "schema.cue", "data.json"],
        ["vet", "--content-assertion", "schema.json", "data.cue"],
        ["vet", "--schema-format", "cue", "--content-assertion"],
        [
          "vet", "--schema-format", "cue", "--content-assertion", "schema.json",
          "data.json",
        ],
        ["vet", "--schema-format", "openapi", "--content-assertion"],
        [
          "vet", "--schema-format", "openapi", "--content-assertion", "oa.yaml",
          "data.json",
        ],
        ["vet", "--content-assertion", "oa.yaml", "data.json"],
        ["import-schema", "--content-assertion", "schema.json"],
      ] : Array[Array[String]]) {
    let env = MockEnv::new(files~)
    assert_eq(@cli.run_cli(args, env.io()), 2)
    assert_true(env.stderr.to_string().length() > 0)
  }

  // 3. CUE package target with --content-assertion -> exit 2
  let (e_pkg, mfs_pkg) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("app/main.cue", "package app\nx: 1\n"),
    ("data.json", "1\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--content-assertion", "./app", "data.json"],
      e_pkg.io(),
      fs=mfs_pkg.to_module_fs(),
    ),
    2,
  )
  assert_true(e_pkg.stderr.to_string().length() > 0)

  // 4. import-schema still fails closed (exit 1) on contentEncoding / contentMediaType / contentSchema
  for
    sch in [
      "{\"contentEncoding\":\"base64\"}", "{\"contentMediaType\":\"application/json\"}",
      "{\"contentSchema\":{\"type\":\"object\"}}", "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contentEncoding\":\"base64\"}",
      "{\"$schema\":\"http://json-schema.org/draft-07/schema#\",\"contentMediaType\":\"application/json\"}",
    ] {
    let e_imp = MockEnv::new(files=[("s.json", sch)])
    assert_eq(@cli.run_cli(["import-schema", "s.json"], e_imp.io()), 1)
    assert_true(e_imp.stderr.to_string().length() > 0)
  }
}

///|
test "wave6 vet content annotations and --content-assertion" {
  let d20_content_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "contentEncoding": "base64",
    #|  "contentMediaType": "application/json",
    #|  "contentSchema": {
    #|    "type": "object",
    #|    "required": ["id"],
    #|    "properties": { "id": { "type": "integer" } }
    #|  }
    #|}
  // 1. Draft 2020-12 default annotation mode accepts invalid base64, invalid JSON, schema mismatch, and non-strings
  for
    payload in [
      "\"not-base64!\"", "\"bm90LWpzb24=\"", "\"e30=\"", "123", "{\"raw\":true}",
    ] {
    let e_def = MockEnv::new(files=[
      ("schema.json", d20_content_schema),
      ("data.json", payload),
    ])
    assert_eq(@cli.run_cli(["vet", "schema.json", "data.json"], e_def.io()), 0)
  }
  // Auto-detection without $schema works for contentEncoding-only schema too
  let e_auto_enc = MockEnv::new(files=[
    ("enc.json", "{\"contentEncoding\":\"base64\"}"),
    ("bad.json", "\"not-base64!\""),
  ])
  assert_eq(@cli.run_cli(["vet", "enc.json", "bad.json"], e_auto_enc.io()), 0)
  assert_eq(
    @cli.run_cli(
      ["vet", "--content-assertion", "--json", "enc.json", "bad.json"],
      e_auto_enc.io(),
    ),
    1,
  )
  assert_true(
    e_auto_enc.stdout.to_string().contains("\"kind\":\"ValueConflict\""),
  )

  // 2. Draft 2020-12 --content-assertion: valid vs invalid base64, JSON, contentSchema, and non-strings ignored
  for ok_payload in ["\"eyJpZCI6MX0=\"", "123", "true", "{}"] {
    let e_ok = MockEnv::new(files=[
      ("schema.json", d20_content_schema),
      ("ok.json", ok_payload),
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--content-assertion", "schema.json", "ok.json"],
        e_ok.io(),
      ),
      0,
    )
  }
  for
    bad_payload in [
      "\"not-base64!\"", "\"AR==\"", "\"bm90LWpzb24=\"", "\"e30=\"", "\"eyJpZCI6ImJhZCJ9\"",
    ] {
    let e_bad = MockEnv::new(files=[
      ("schema.json", d20_content_schema),
      ("bad.json", bad_payload),
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--content-assertion", "--json", "schema.json", "bad.json"],
        e_bad.io(),
      ),
      1,
    )
    assert_true(e_bad.stdout.to_string().contains("\"ok\":false"))
  }

  // 3. contentSchema without contentMediaType is ignored even under --content-assertion; invalid media type fails InvalidArg
  let e_no_mt = MockEnv::new(files=[
    (
      "no_mt.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"contentSchema\":{\"type\":\"integer\"}}",
    ),
    ("str.json", "\"not-an-integer\""),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--content-assertion", "no_mt.json", "str.json"],
      e_no_mt.io(),
    ),
    0,
  )
  let e_bad_mt = MockEnv::new(files=[
    (
      "bad_mt.json", "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"contentMediaType\":\"text/plain\"}",
    ),
    ("str.json", "\"hello\""),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--content-assertion", "--json", "bad_mt.json", "str.json"],
      e_bad_mt.io(),
    ),
    1,
  )
  assert_true(e_bad_mt.stdout.to_string().contains("\"kind\":\"InvalidArg\""))

  // 4. Draft-07 optional/content.json semantics: default fails closed, --content-assertion passes valid & rejects invalid
  let d07_content_schema =
    #|{
    #|  "$schema": "http://json-schema.org/draft-07/schema#",
    #|  "contentEncoding": "base64",
    #|  "contentMediaType": "application/json"
    #|}
  let e_d07_def = MockEnv::new(files=[
    ("d07.json", d07_content_schema),
    ("ok.json", "\"eyJhIjoiYiJ9\""),
  ])
  assert_eq(
    @cli.run_cli(["vet", "--json", "d07.json", "ok.json"], e_d07_def.io()),
    1,
  )
  assert_true(e_d07_def.stdout.to_string().contains("\"kind\":\"InvalidArg\""))
  assert_eq(
    @cli.run_cli(
      ["vet", "--content-assertion", "d07.json", "ok.json"],
      e_d07_def.io(),
    ),
    0,
  )
  let e_d07_bad = MockEnv::new(files=[
    ("d07.json", d07_content_schema),
    ("bad.json", "\"not-base64!\""),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--content-assertion", "--json", "d07.json", "bad.json"],
      e_d07_bad.io(),
    ),
    1,
  )
  assert_true(
    e_d07_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""),
  )

  // 5. import-schema explicit non-lossless InvalidArg message
  for
    sch in [
      "{\"contentEncoding\":\"base64\"}", "{\"contentMediaType\":\"application/json\"}",
      "{\"contentSchema\":{\"type\":\"object\"}}",
    ] {
    let e_imp = MockEnv::new(files=[("s.json", sch)])
    assert_eq(@cli.run_cli(["import-schema", "s.json"], e_imp.io()), 1)
    let err = e_imp.stderr.to_string()
    assert_true(err.contains("lossless static CUE AST"))
    assert_true(err.contains("vet --schema-format json-schema"))
  }
}

///|
test "wave7 fail-closed custom $schema and $vocabulary rejections" {
  // (a) Unmapped custom $schema without --schema-resource / --schema-resource-map -> exit 1 (InvalidArg)
  let unmapped_schema =
    #|{
    #|  "$schema": "https://example.com/meta/custom-2020-12.json",
    #|  "type": "integer",
    #|  "minimum": 10
    #|}
  let e_unmapped_vet = MockEnv::new(files=[
    ("schema.json", unmapped_schema),
    ("data.json", "5\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "schema.json", "data.json"],
      e_unmapped_vet.io(),
    ),
    1,
  )
  assert_true(
    e_unmapped_vet.stdout.to_string().contains("\"kind\":\"InvalidArg\""),
  )

  let e_unmapped_imp = MockEnv::new(files=[("schema.json", unmapped_schema)])
  assert_eq(
    @cli.run_cli(["import-schema", "schema.json"], e_unmapped_imp.io()),
    1,
  )
  assert_true(e_unmapped_imp.stderr.to_string().length() > 0)

  // (b) Unmapped file:///... custom $schema (even when local file exists) -> exit 1 (InvalidArg)
  let file_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/applicator": true
    #|  }
    #|}
  let file_uri_schema =
    #|{
    #|  "$schema": "file:///secret_meta.json",
    #|  "properties": { "ok": true }
    #|}
  let e_file_vet = MockEnv::new(files=[
    ("secret_meta.json", file_meta),
    ("schema.json", file_uri_schema),
    ("data.json", "{}\n"),
  ])
  assert_eq(
    @cli.run_cli(["vet", "--json", "schema.json", "data.json"], e_file_vet.io()),
    1,
  )
  assert_true(e_file_vet.stdout.to_string().contains("\"kind\":\"InvalidArg\""))

  let e_file_imp = MockEnv::new(files=[
    ("secret_meta.json", file_meta),
    ("schema.json", file_uri_schema),
  ])
  assert_eq(@cli.run_cli(["import-schema", "schema.json"], e_file_imp.io()), 1)
  assert_true(e_file_imp.stderr.to_string().length() > 0)

  // (c) Custom meta-schema declaring an unrecognized required vocabulary (`true`) via --schema-resource -> exit 1 (InvalidArg)
  let unrec_meta_uri = "http://example.com/meta/unrec-required.json"
  let unrec_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://example.com/meta/unrec-required.json",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://example.com/vocab/unknown-required": true
    #|  }
    #|}
  let unrec_schema =
    #|{
    #|  "$schema": "http://example.com/meta/unrec-required.json",
    #|  "type": "string"
    #|}
  let e_unrec_vet = MockEnv::new(files=[
    ("unrec_meta.json", unrec_meta),
    ("schema.json", unrec_schema),
    ("data.json", "\"ok\"\n"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet",
        "--json",
        "--schema-resource",
        "\{unrec_meta_uri}=unrec_meta.json",
        "schema.json",
        "data.json",
      ],
      e_unrec_vet.io(),
    ),
    1,
  )
  assert_true(
    e_unrec_vet.stdout.to_string().contains("\"kind\":\"InvalidArg\""),
  )

  let e_unrec_imp = MockEnv::new(files=[
    ("unrec_meta.json", unrec_meta),
    ("schema.json", unrec_schema),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "import-schema",
        "--schema-resource",
        "\{unrec_meta_uri}=unrec_meta.json",
        "schema.json",
      ],
      e_unrec_imp.io(),
    ),
    1,
  )
  assert_true(e_unrec_imp.stderr.to_string().length() > 0)

  // (d) Custom meta-schema declaring vocab/format-assertion (`true` and `false`) via --schema-resource:
  //     vet executes format-assertion (0 valid, 1 ValueConflict invalid); lossless import-schema stays fail-closed (exit 1 InvalidArg)
  for flag_val in ["true", "false"] {
    let fmt_meta_uri = "http://example.com/meta/format-assertion-\{flag_val}.json"
    let fmt_meta = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$id\":\"\{fmt_meta_uri}\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":\{flag_val}}}"
    let fmt_schema = "{\"$schema\":\"\{fmt_meta_uri}\",\"format\":\"email\"}"
    let e_fmt_vet_ok = MockEnv::new(files=[
      ("fmt_meta.json", fmt_meta),
      ("schema.json", fmt_schema),
      ("data.json", "\"a@b.com\"\n"),
    ])
    assert_eq(
      @cli.run_cli(
        [
          "vet",
          "--json",
          "--schema-resource",
          "\{fmt_meta_uri}=fmt_meta.json",
          "schema.json",
          "data.json",
        ],
        e_fmt_vet_ok.io(),
      ),
      0,
    )
    let e_fmt_vet_bad = MockEnv::new(files=[
      ("fmt_meta.json", fmt_meta),
      ("schema.json", fmt_schema),
      ("data.json", "\"not-an-email\"\n"),
    ])
    assert_eq(
      @cli.run_cli(
        [
          "vet",
          "--json",
          "--schema-resource",
          "\{fmt_meta_uri}=fmt_meta.json",
          "schema.json",
          "data.json",
        ],
        e_fmt_vet_bad.io(),
      ),
      1,
    )
    assert_true(
      e_fmt_vet_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""),
    )

    let e_fmt_imp = MockEnv::new(files=[
      ("fmt_meta.json", fmt_meta),
      ("schema.json", fmt_schema),
    ])
    assert_eq(
      @cli.run_cli(
        [
          "import-schema",
          "--schema-resource",
          "\{fmt_meta_uri}=fmt_meta.json",
          "schema.json",
        ],
        e_fmt_imp.io(),
      ),
      1,
    )
    assert_true(e_fmt_imp.stderr.to_string().contains("vocab/format-assertion"))
  }
}

///|
test "wave7 custom $schema and $vocabulary direct vet and import-schema" {
  // Adapted from JSON-Schema-Test-Suite@55719286 (`remotes/draft2020-12/metaschema-no-validation.json`
  // and `tests/draft2020-12/vocabulary.json`; Copyright (c) 2012 Julian Berman, MIT;
  // see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`).
  let meta_uri = "http://localhost:1234/draft2020-12/metaschema-no-validation.json"
  let meta_no_val =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://localhost:1234/draft2020-12/metaschema-no-validation.json",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": true,
    #|    "https://json-schema.org/draft/2020-12/vocab/applicator": true
    #|  }
    #|}
  let custom_schema =
    #|{
    #|  "$schema": "http://localhost:1234/draft2020-12/metaschema-no-validation.json",
    #|  "properties": {
    #|    "badProperty": false,
    #|    "numberProperty": {
    #|      "minimum": 10
    #|    }
    #|  }
    #|}
  // (a) vet auto-detects JSON Schema from custom $schema: enforces enabled applicator (badProperty: false)
  // while ignoring disabled validation (minimum: 10 on value 5)
  let e_ok = MockEnv::new(files=[
    ("meta.json", meta_no_val),
    ("schema.json", custom_schema),
    ("ok_5.json", "{\"numberProperty\":5}\n"),
    ("bad_prop.json", "{\"badProperty\":\"x\"}\n"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet",
        "--schema-resource",
        "\{meta_uri}=meta.json",
        "schema.json",
        "ok_5.json",
      ],
      e_ok.io(),
    ),
    0,
  )
  assert_eq(
    @cli.run_cli(
      [
        "vet",
        "--schema-resource",
        "\{meta_uri}=meta.json",
        "schema.json",
        "bad_prop.json",
      ],
      e_ok.io(),
    ),
    1,
  )

  // (b) import-schema imports cleanly without lowering disabled minimum: 10, and rejects vocab/core: false
  let e_imp = MockEnv::new(files=[
    ("meta.json", meta_no_val),
    ("schema.json", custom_schema),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "import-schema",
        "--schema-resource",
        "\{meta_uri}=meta.json",
        "schema.json",
      ],
      e_imp.io(),
    ),
    0,
  )
  let imported_cue = e_imp.stdout.to_string()
  assert_true(imported_cue.contains("#Schema:"))
  assert_false(imported_cue.contains(">=10"))
  let e_imp_vet = MockEnv::new(files=[
    ("imported.cue", imported_cue),
    ("ok_5.json", "{\"numberProperty\":5}\n"),
    ("bad_prop.json", "{\"badProperty\":\"x\"}\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Schema", "imported.cue", "ok_5.json"],
      e_imp_vet.io(),
    ),
    0,
  )
  assert_eq(
    @cli.run_cli(
      ["vet", "-d", "#Schema", "imported.cue", "bad_prop.json"],
      e_imp_vet.io(),
    ),
    1,
  )

  let core_false_uri = "http://example.com/meta/core-false.json"
  let core_false_meta =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$id": "http://example.com/meta/core-false.json",
    #|  "$vocabulary": {
    #|    "https://json-schema.org/draft/2020-12/vocab/core": false,
    #|    "https://json-schema.org/draft/2020-12/vocab/validation": true
    #|  }
    #|}
  let core_false_schema =
    #|{
    #|  "$schema": "http://example.com/meta/core-false.json",
    #|  "type": "integer"
    #|}
  let e_core_false = MockEnv::new(files=[
    ("core_false.json", core_false_meta),
    ("schema.json", core_false_schema),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "import-schema",
        "--schema-resource",
        "\{core_false_uri}=core_false.json",
        "schema.json",
      ],
      e_core_false.io(),
    ),
    1,
  )
  assert_true(e_core_false.stderr.to_string().length() > 0)
}

///|
test "cli vet --format-assertion exit-2 guardrails" {
  // 1. Help text mentions --format-assertion on vet only
  let e_hv = MockEnv::new()
  assert_eq(@cli.run_cli(["help", "vet"], e_hv.io()), 0)
  assert_true(e_hv.stdout.to_string().contains("--format-assertion"))

  // 2. Exit-2 guardrails on vet --format-assertion misuse and import-schema unknown flag
  let files : Array[(String, String)] = [
    ("schema.cue", "x: string\n"),
    ("data.cue", "x: \"ok\"\n"),
    ("schema.json", "{\"type\":\"string\"}\n"),
    ("data.json", "\"ok\"\n"),
    (
      "oa.yaml", "openapi: '3.1.0'\ncomponents:\n  schemas:\n    A:\n      type: string\n",
    ),
  ]
  for
    args in (
      [
        ["vet", "--format-assertion=foo", "schema.json", "data.json"],
        ["vet", "--format-assertion=true", "schema.json", "data.json"],
        ["vet", "--format-assertion"],
        ["vet", "--format-assertion", "schema.json"],
        ["vet", "--format-assertion", "schema.cue", "data.cue"],
        ["vet", "--format-assertion", "schema.cue", "data.json"],
        ["vet", "--format-assertion", "schema.json", "data.cue"],
        ["vet", "--schema-format", "cue", "--format-assertion"],
        [
          "vet", "--schema-format", "cue", "--format-assertion", "schema.json", "data.json",
        ],
        ["vet", "--schema-format", "openapi", "--format-assertion"],
        [
          "vet", "--schema-format", "openapi", "--format-assertion", "oa.yaml", "data.json",
        ],
        ["vet", "--format-assertion", "oa.yaml", "data.json"],
        [
          "vet", "--format-assertion", "--content-assertion", "oa.yaml", "data.json",
        ],
        [
          "vet", "--format-assertion", "--content-assertion", "schema.cue", "data.json",
        ],
        ["vet", "--format-assertion", "--content-assertion", "schema.json"],
        ["import-schema", "--format-assertion", "schema.json"],
      ] : Array[Array[String]]) {
    let env = MockEnv::new(files~)
    assert_eq(@cli.run_cli(args, env.io()), 2)
    assert_true(env.stderr.to_string().length() > 0)
  }

  // 3. CUE package target with --format-assertion -> exit 2
  let (e_pkg, mfs_pkg) = make_mem_env([
    (
      "cue.mod/module.cue", "module: \"example.com/app@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    ("app/main.cue", "package app\nx: 1\n"),
    ("data.json", "1\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--format-assertion", "./app", "data.json"],
      e_pkg.io(),
      fs=mfs_pkg.to_module_fs(),
    ),
    2,
  )
  assert_true(e_pkg.stderr.to_string().length() > 0)
}

///|
test "wave8 vet format annotations, --format-assertion, and vocab/format-assertion" {
  // (a) vet --format-assertion on date/ipv4/email/uri/regex vs default annotation-only mode
  let fmt_cases : Array[(String, String, String)] = [
    ("date", "\"2026-12-07\"", "\"2026-02-29\""),
    ("ipv4", "\"192.0.2.1\"", "\"01.0.0.1\""),
    ("email", "\"user@example.com\"", "\"not-an-email\""),
    ("uri", "\"https://example.com/a?b=1\"", "\"/relative/path\""),
    ("regex", "\"^[a-z]+$\"", "\"[z-a]\""),
  ]
  for case_item in fmt_cases {
    let (fmt_name, ok_val, bad_val) = case_item
    let sch = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"format\":\"\{fmt_name}\"}"
    let e_def = MockEnv::new(files=[("s.json", sch), ("bad.json", bad_val)])
    assert_eq(@cli.run_cli(["vet", "s.json", "bad.json"], e_def.io()), 0)
    let e_ok = MockEnv::new(files=[("s.json", sch), ("ok.json", ok_val)])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "s.json", "ok.json"],
        e_ok.io(),
      ),
      0,
    )
    let e_bad = MockEnv::new(files=[("s.json", sch), ("bad.json", bad_val)])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "--json", "s.json", "bad.json"],
        e_bad.io(),
      ),
      1,
    )
    assert_true(e_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""))
  }
  // (b) vocab/format-assertion (true and false) enforces format in vet without --format-assertion,
  // while import-schema remains fail-closed (exit 1 InvalidArg)
  for flag_val in ["true", "false"] {
    let meta_uri = "http://example.com/meta/fmt-\{flag_val}.json"
    let meta_doc = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$id\":\"\{meta_uri}\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":\{flag_val}}}"
    let fmt_sch = "{\"$schema\":\"\{meta_uri}\",\"format\":\"email\"}"
    let e_v_ok = MockEnv::new(files=[
      ("meta.json", meta_doc),
      ("s.json", fmt_sch),
      ("ok.json", "\"user@example.com\"\n"),
    ])
    assert_eq(
      @cli.run_cli(
        [
          "vet",
          "--schema-resource",
          "\{meta_uri}=meta.json",
          "s.json",
          "ok.json",
        ],
        e_v_ok.io(),
      ),
      0,
    )
    let e_v_bad = MockEnv::new(files=[
      ("meta.json", meta_doc),
      ("s.json", fmt_sch),
      ("bad.json", "\"not-an-email\"\n"),
    ])
    assert_eq(
      @cli.run_cli(
        [
          "vet",
          "--json",
          "--schema-resource",
          "\{meta_uri}=meta.json",
          "s.json",
          "bad.json",
        ],
        e_v_bad.io(),
      ),
      1,
    )
    assert_true(
      e_v_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""),
    )
    let e_imp = MockEnv::new(files=[
      ("meta.json", meta_doc),
      ("s.json", fmt_sch),
    ])
    assert_eq(
      @cli.run_cli(
        [
          "import-schema",
          "--schema-resource",
          "\{meta_uri}=meta.json",
          "s.json",
        ],
        e_imp.io(),
      ),
      1,
    )
    assert_true(e_imp.stderr.to_string().contains("vocab/format-assertion"))
  }
  // (c) --format-assertion and --content-assertion are composable
  let combo_sch = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"object\",\"properties\":{\"when\":{\"type\":\"string\",\"format\":\"date\"},\"payload\":{\"type\":\"string\",\"contentEncoding\":\"base64\",\"contentMediaType\":\"application/json\",\"contentSchema\":{\"type\":\"object\",\"required\":[\"id\"],\"properties\":{\"id\":{\"type\":\"integer\"}}}}}}"
  let combo_ok = "{\"when\":\"2026-12-07\",\"payload\":\"eyJpZCI6MX0=\"}"
  let combo_bad_fmt = "{\"when\":\"2026-02-29\",\"payload\":\"eyJpZCI6MX0=\"}"
  let combo_bad_cnt = "{\"when\":\"2026-12-07\",\"payload\":\"not-base64!\"}"
  let e_c_ok = MockEnv::new(files=[("s.json", combo_sch), ("ok.json", combo_ok)])
  assert_eq(
    @cli.run_cli(
      ["vet", "--format-assertion", "--content-assertion", "s.json", "ok.json"],
      e_c_ok.io(),
    ),
    0,
  )
  let e_c_bf = MockEnv::new(files=[
    ("s.json", combo_sch),
    ("bf.json", combo_bad_fmt),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--content-assertion", "s.json", "bf.json"],
      e_c_bf.io(),
    ),
    0,
  )
  assert_eq(
    @cli.run_cli(
      ["vet", "--format-assertion", "--content-assertion", "s.json", "bf.json"],
      e_c_bf.io(),
    ),
    1,
  )
  let e_c_bc = MockEnv::new(files=[
    ("s.json", combo_sch),
    ("bc.json", combo_bad_cnt),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--format-assertion", "s.json", "bc.json"],
      e_c_bc.io(),
    ),
    0,
  )
  assert_eq(
    @cli.run_cli(
      ["vet", "--format-assertion", "--content-assertion", "s.json", "bc.json"],
      e_c_bc.io(),
    ),
    1,
  )
  // (d) --format-assertion enforces hostname/idn-hostname/idn-email (0 valid, 1 ValueConflict invalid)
  // while default annotation-only mode accepts invalid instances cleanly (exit 0)
  for
    pair in [
      ("hostname", "\"example.com\"", "\"-bad\""),
      ("idn-hostname", "\"example.com\"", "\"-bad\""),
      ("idn-email", "\"a@b.com\"", "\"not_an_email\""),
    ] {
    let (idna_fmt, ok_val, bad_val) = pair
    let sch = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"format\":\"\{idna_fmt}\"}"
    let e_def = MockEnv::new(files=[("s.json", sch), ("d.json", bad_val)])
    assert_eq(@cli.run_cli(["vet", "s.json", "d.json"], e_def.io()), 0)
    let e_ok = MockEnv::new(files=[("s.json", sch), ("d.json", ok_val)])
    assert_eq(
      @cli.run_cli(["vet", "--format-assertion", "s.json", "d.json"], e_ok.io()),
      0,
    )
    let e_fa = MockEnv::new(files=[("s.json", sch), ("d.json", bad_val)])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "--json", "s.json", "d.json"],
        e_fa.io(),
      ),
      1,
    )
    assert_true(e_fa.stdout.to_string().contains("\"kind\":\"ValueConflict\""))
  }
}

///|
test "wave9 vet idna hostname, idn-hostname, and idn-email formats" {
  // (a) hostname (RFC 1123 / RFC 5890)
  let host_sch = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"format\":\"hostname\"}"
  for ok_host in ["\"www.example.com\"", "\"xn--9n2bp8q.xn--9t4b11yi5a\""] {
    let e_ok = MockEnv::new(files=[("s.json", host_sch), ("ok.json", ok_host)])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "s.json", "ok.json"],
        e_ok.io(),
      ),
      0,
    )
  }
  for
    bad_host in [
      "\"xn--X\"", "\"xn--07jt112bpxg.xn--9t4b11yi5a\"", "\"host_name\"",
    ] {
    let e_def = MockEnv::new(files=[
      ("s.json", host_sch),
      ("bad.json", bad_host),
    ])
    assert_eq(@cli.run_cli(["vet", "s.json", "bad.json"], e_def.io()), 0)
    let e_bad = MockEnv::new(files=[
      ("s.json", host_sch),
      ("bad.json", bad_host),
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "--json", "s.json", "bad.json"],
        e_bad.io(),
      ),
      1,
    )
    assert_true(e_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""))
  }

  // (b) idn-hostname (UTS #46 + NFC + IDNA 2008 + Bidi)
  let idn_host_sch = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"format\":\"idn-hostname\"}"
  for
    ok_idn in [
      "\"실례.테스트\"", "\"cafe\u{0301}.com\"", "\"a\u{3002}b\"", "\"\u{ff11}\u{ff12}\u{ff13}\"",
      "\"a\u{200b}b\"",
    ] {
    let e_ok = MockEnv::new(files=[
      ("s.json", idn_host_sch),
      ("ok.json", ok_idn),
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "s.json", "ok.json"],
        e_ok.io(),
      ),
      0,
    )
  }
  for
    bad_idn in [
      "\"\u{302e}실례.테스트\"", "\"0a.\u{05d0}\"", "\"a..b\"", "\"xn---9uc\"",
    ] {
    let e_def = MockEnv::new(files=[
      ("s.json", idn_host_sch),
      ("bad.json", bad_idn),
    ])
    assert_eq(@cli.run_cli(["vet", "s.json", "bad.json"], e_def.io()), 0)
    let e_bad = MockEnv::new(files=[
      ("s.json", idn_host_sch),
      ("bad.json", bad_idn),
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "--json", "s.json", "bad.json"],
        e_bad.io(),
      ),
      1,
    )
    assert_true(e_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""))
  }

  // (c) idn-email (RFC 6531)
  let idn_email_sch = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"format\":\"idn-email\"}"
  for
    ok_email in [
      "\"실례@실례.테스트\"", "\"user@cafe\u{0301}.com\"", "\"\u{1d54f}@example.com\"",
    ] {
    let e_ok = MockEnv::new(files=[
      ("s.json", idn_email_sch),
      ("ok.json", ok_email),
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "s.json", "ok.json"],
        e_ok.io(),
      ),
      0,
    )
  }
  for
    bad_email in [
      "\"user\u{ff20}example.com\"", "\"\u{03b4}\u{03bf}\u{03ba}\u{03b9}\u{03bc}\u{03ae}@-example.com\"",
    ] {
    let e_def = MockEnv::new(files=[
      ("s.json", idn_email_sch),
      ("bad.json", bad_email),
    ])
    assert_eq(@cli.run_cli(["vet", "s.json", "bad.json"], e_def.io()), 0)
    let e_bad = MockEnv::new(files=[
      ("s.json", idn_email_sch),
      ("bad.json", bad_email),
    ])
    assert_eq(
      @cli.run_cli(
        ["vet", "--format-assertion", "--json", "s.json", "bad.json"],
        e_bad.io(),
      ),
      1,
    )
    assert_true(e_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""))
  }

  // (d) vocab/format-assertion (true) with format: "idn-hostname" succeeds in vet
  // and stays fail-closed InvalidArg (exit 1) in import-schema
  let meta_uri = "http://example.com/meta/wave9-idna-fmt.json"
  let meta_doc = "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"$id\":\"\{meta_uri}\",\"$vocabulary\":{\"https://json-schema.org/draft/2020-12/vocab/core\":true,\"https://json-schema.org/draft/2020-12/vocab/format-assertion\":true}}"
  let vocab_sch = "{\"$schema\":\"\{meta_uri}\",\"format\":\"idn-hostname\"}"
  let e_v_ok = MockEnv::new(files=[
    ("meta.json", meta_doc),
    ("s.json", vocab_sch),
    ("ok.json", "\"실례.테스트\"\n"),
  ])
  assert_eq(
    @cli.run_cli(
      ["vet", "--schema-resource", "\{meta_uri}=meta.json", "s.json", "ok.json"],
      e_v_ok.io(),
    ),
    0,
  )
  let e_v_bad = MockEnv::new(files=[
    ("meta.json", meta_doc),
    ("s.json", vocab_sch),
    ("bad.json", "\"\u{302e}실례.테스트\"\n"),
  ])
  assert_eq(
    @cli.run_cli(
      [
        "vet",
        "--json",
        "--schema-resource",
        "\{meta_uri}=meta.json",
        "s.json",
        "bad.json",
      ],
      e_v_bad.io(),
    ),
    1,
  )
  assert_true(e_v_bad.stdout.to_string().contains("\"kind\":\"ValueConflict\""))
  let e_imp = MockEnv::new(files=[
    ("meta.json", meta_doc),
    ("s.json", vocab_sch),
  ])
  assert_eq(
    @cli.run_cli(
      ["import-schema", "--schema-resource", "\{meta_uri}=meta.json", "s.json"],
      e_imp.io(),
    ),
    1,
  )
  assert_true(e_imp.stderr.to_string().contains("vocab/format-assertion"))
}

///|
test "cli wave 13: multi-doc YAML with anchors and merge keys across vet and export" {
  let schema = "#S: {\n\tbase?: {\n\t\ta: int\n\t}\n\ta: int\n\tb: int\n}\n"
  let ok_yaml = "a: &x 1\nb: 2\n---\nbase: &b\n  a: 10\n<<: *b\nb: 20\n"
  let bad_yaml = "a: 1\nb: 2\n---\na: \"bad\"\nb: 3\n"
  let vet_ok = MockEnv::new(files=[("s.cue", schema), ("d.yaml", ok_yaml)])
  assert_eq(
    @cli.run_cli(["vet", "-d", "#S", "s.cue", "d.yaml"], vet_ok.io()),
    0,
  )

  let vet_no_d_ok = MockEnv::new(files=[
    ("s.cue", "base?: { a: int }\na: int\nb: int\n"),
    ("d.yaml", ok_yaml),
  ])
  assert_eq(@cli.run_cli(["vet", "s.cue", "d.yaml"], vet_no_d_ok.io()), 0)

  let vet_bad = MockEnv::new(files=[("s.cue", schema), ("d.yaml", bad_yaml)])
  assert_eq(
    @cli.run_cli(["vet", "-d", "#S", "s.cue", "d.yaml"], vet_bad.io()),
    1,
  )

  let exp_ok = MockEnv::new(files=[
    ("d.yaml", "base: &b\n  a: 1\n---\n<<: *b\nb: 2\n"),
  ])
  assert_eq(@cli.run_cli(["export", "--out", "json", "d.yaml"], exp_ok.io()), 0)
  assert_true(exp_ok.stdout.to_string().contains("\"a\": 1"))
  assert_true(exp_ok.stdout.to_string().contains("\"b\": 2"))

  let exp_conflict = MockEnv::new(files=[("d.yaml", "a: 1\n---\na: 2\n")])
  assert_eq(
    @cli.run_cli(["export", "--out", "json", "d.yaml"], exp_conflict.io()),
    1,
  )
}

///|
test "cli wave 14: @extern(embed) and @embed across package dir, explicit file, vet, and binary bytes" {
  let mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    ("/mod/cfg/a.json", "{\"k\": 1}"),
    ("/mod/cfg/b.json", "{\"k\": 2}"),
    ("/mod/app.yaml", "host: localhost\nport: 8080\n"),
    (
      "/mod/main.cue",
      (
        #|@extern(embed)
        #|package app
        #|
        #|srv: {host: string, port: int} @embed(file=app.yaml)
        #|gl: _ @embed(glob=cfg/*.json)
        #|raw: bytes @embed(file=blob.bin, type=binary)
      ),
    ),
  ])
  mem.add_bytes_file("/mod/blob.bin", b"\x00\x01\xfe\xff")

  // 1. Package directory export
  let exp_pkg = MockEnv::new()
  assert_eq(
    @cli.run_cli_with_bytes(
      ["export", "--out", "json", "/mod"],
      exp_pkg.io(),
      fs=mem.to_module_fs(),
      read_bytes=mem.read_bytes_fn(),
    ),
    0,
  )
  let pkg_out = exp_pkg.stdout.to_string()
  assert_true(pkg_out.contains("\"host\": \"localhost\""))
  assert_true(pkg_out.contains("\"port\": 8080"))
  assert_true(pkg_out.contains("\"cfg/a.json\""))
  assert_true(pkg_out.contains("\"cfg/b.json\""))
  assert_true(pkg_out.contains("\"raw\": \"AAH+/w==\""))

  // 2. Explicit file eval + vet with non-UTF-8 binary embed
  let exp_file = MockEnv::new(files=[
    (
      "/mod/main.cue", "@extern(embed)\npackage app\nsrv: _ @embed(file=app.yaml)\nraw: bytes @embed(file=blob.bin, type=binary)\n",
    ),
    ("/mod/schema.cue", "srv: {host: string, port: int & >0}\nraw: bytes\n"),
  ])
  assert_eq(
    @cli.run_cli_with_bytes(
      ["eval", "--out", "json", "/mod/main.cue"],
      exp_file.io(),
      fs=mem.to_module_fs(),
      read_bytes=mem.read_bytes_fn(),
    ),
    0,
  )
  assert_true(exp_file.stdout.to_string().contains("\"raw\": \"AAH+/w==\""))
  assert_eq(
    @cli.run_cli_with_bytes(
      ["vet", "/mod/schema.cue", "/mod/main.cue"],
      exp_file.io(),
      fs=mem.to_module_fs(),
      read_bytes=mem.read_bytes_fn(),
    ),
    0,
  )

  // 3. Explicit file without cue.mod fails closed
  let nomod_mem = @modsys.MemoryFs::from_files([
    ("/nomod/d.json", "{\"x\": 1}"),
    (
      "/nomod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=d.json)\n",
    ),
  ])
  let nomod_env = MockEnv::new(files=[
    (
      "/nomod/main.cue", "@extern(embed)\npackage app\na: _ @embed(file=d.json)\n",
    ),
  ])
  assert_eq(
    @cli.run_cli_with_bytes(
      ["export", "/nomod/main.cue"],
      nomod_env.io(),
      fs=nomod_mem.to_module_fs(),
      read_bytes=nomod_mem.read_bytes_fn(),
    ),
    1,
  )
  assert_true(
    nomod_env.stderr
    .to_string()
    .contains("cannot embed files when not in a module"),
  )
}

///|
test "cli v0.3.4 Batch 1C: unified exit codes (SymlinkRejected/PathEscape/IoError -> 2, InvalidUtf8 -> 1)" {
  // 1. Symlink file inside package directory -> exit 2 across export, vet, trim, graph, export-schema, diff-schema
  let mfs_sym = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app@v0\"\n"),
    ("app/a.cue", "package app\n#S: { x: int }\n"),
    ("v2/a.cue", "package v2\n#S: { x: int }\n"),
  ])
  mfs_sym.add_symlink("app/sym.cue")
  let sym_fs = mfs_sym.to_module_fs()
  for
    argv in [
      ["export", "./app"],
      ["vet", "--json", "./app"],
      ["trim", "./app"],
      ["graph", "./app"],
      ["export-schema", "./app"],
      ["diff-schema", "./app", "./v2"],
      ["diff-schema", "./v2", "./app"],
    ] {
    let env = MockEnv::new()
    assert_eq(@cli.run_cli(argv, env.io(), fs=sym_fs), 2)
  }

  // 2a. Host/CLI PathEscape (target path escapes working dir, span == None) -> exit 2 across export, trim, graph, diff-schema
  let mfs_host_esc = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app@v0\"\n"),
    ("app/a.cue", "package app\nx: 1\n"),
    ("v2/a.cue", "package v2\nx: 1\n"),
  ])
  let host_esc_fs = mfs_host_esc.to_module_fs()
  for
    argv in [
      ["export", "../escape"],
      ["trim", "../escape"],
      ["graph", "../escape"],
      ["diff-schema", "../escape", "./v2"],
    ] {
    let env = MockEnv::new()
    assert_eq(@cli.run_cli(argv, env.io(), fs=host_esc_fs), 2)
  }

  // 2a-bis. Injected ModuleFs::read_file PathEscape (span == None) on a normal package dir
  // directly exercises `mod_errors_exit_code` after CLI target pre-checks succeed.
  let fs_esc_wrapped : @modsys.ModuleFs = {
    ..host_esc_fs,
    read_file: fn(path, lim) {
      if path.has_suffix("app/a.cue") {
        Err(PathEscape("injected fs escape"))
      } else {
        (host_esc_fs.read_file)(path, lim)
      }
    },
  }
  for
    argv in [
      ["export", "./app"],
      ["trim", "./app"],
      ["graph", "./app"],
      ["diff-schema", "./app", "./v2"],
    ] {
    let env = MockEnv::new()
    assert_eq(@cli.run_cli(argv, env.io(), fs=fs_esc_wrapped), 2)
    assert_true(env.stderr.to_string().contains("injected fs escape"))
  }

  // 2b. In-source CUE PathEscape (`import "../secret"` and `@embed(file="../secret.json")`, span == Some(_)) -> exit 1 (matches `cue v0.12.1`)
  let mfs_src_esc = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app@v0\"\n"),
    ("app/a.cue", "package app\nimport \"../secret\"\nx: secret.v\n"),
    ("secret.json", "{\"s\": 1}\n"),
    (
      "emb/main.cue", "@extern(embed)\npackage emb\nval: _ @embed(file=\"../secret.json\")\n",
    ),
    ("v2/a.cue", "package v2\nx: int\n"),
  ])
  let src_esc_fs = mfs_src_esc.to_module_fs()
  for
    argv in [
      ["export", "./app"],
      ["trim", "./app"],
      ["graph", "./app"],
      ["diff-schema", "./app", "./v2"],
      ["export", "./emb"],
      ["vet", "./emb"],
    ] {
    let env = MockEnv::new()
    assert_eq(@cli.run_cli(argv, env.io(), fs=src_esc_fs), 1)
  }

  // 3. IoError inside module traversal -> exit 2 for trim and diff-schema dir-vs-dir
  let base_fs = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/app@v0\"\n"),
    ("app/a.cue", "package app\nx: 1\n"),
    ("v2/a.cue", "package v2\nx: 1\n"),
  ]).to_module_fs()
  let io_fs : @modsys.ModuleFs = {
    ..base_fs,
    list_dir: fn(dir, lim) {
      if dir == "app" {
        Err(IoFailure("permission denied"))
      } else {
        (base_fs.list_dir)(dir, lim)
      }
    },
  }
  let env_trim_io = MockEnv::new()
  assert_eq(@cli.run_cli(["trim", "./app"], env_trim_io.io(), fs=io_fs), 2)
  let env_diff_io = MockEnv::new()
  assert_eq(
    @cli.run_cli(["diff-schema", "./app", "./v2"], env_diff_io.io(), fs=io_fs),
    2,
  )

  // 4. InvalidUtf8 inside module traversal -> exit 1 (content error) for export, vet, trim, diff-schema
  let utf8_fs : @modsys.ModuleFs = {
    ..base_fs,
    read_file: fn(path, lim) {
      if path == "app/a.cue" {
        Err(InvalidUtf8("invalid UTF-8 byte 0xFF"))
      } else {
        (base_fs.read_file)(path, lim)
      }
    },
  }
  for
    argv in [
      ["export", "./app"],
      ["vet", "--json", "./app"],
      ["trim", "./app"],
      ["diff-schema", "./app", "./v2"],
    ] {
    let env = MockEnv::new()
    assert_eq(@cli.run_cli(argv, env.io(), fs=utf8_fs), 1)
  }

  // 5. Multi-def dir-vs-dir diff-schema without -d preserves @compat.diff_packages parity
  //    (shared max_eval_steps budget, long summary parity, single-read cache, SchemaMap output)
  let long_desc = "a".repeat(95)
  let mfs_multi = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/api@v0\"\n"),
    (
      "v1/a.cue",
      "package api\n#A: { x: int }\n#B: { long_field: \"\{long_desc}\" }\n",
    ),
    (
      "v2/a.cue",
      "package api\n#A: { x: string }\n#C: { added_field: \"\{long_desc}\" }\n",
    ),
  ])
  let multi_base_fs = mfs_multi.to_module_fs()
  let read_counts : Map[String, Int32] = Map([])
  let counted_multi_fs : @modsys.ModuleFs = {
    ..multi_base_fs,
    read_file: fn(path, lim) {
      read_counts[path] = read_counts.get(path).unwrap_or(0) + 1
      (multi_base_fs.read_file)(path, lim)
    },
  }
  let env_multi = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "--fail-on-breaking", "--format", "json", "./v1", "./v2"],
      env_multi.io(),
      fs=counted_multi_fs,
    ),
    1,
  )
  let direct_report = @compat.diff_packages(multi_base_fs, "./v1", "./v2").unwrap()
  let direct_json = @compat.format_json(direct_report)
  assert_eq(env_multi.stdout.to_string(), direct_json + "\n")
  // Each source file was read once via CachedModuleFs (no double disk read)
  assert_eq(read_counts.get("v1/a.cue"), Some(1))
  assert_eq(read_counts.get("v2/a.cue"), Some(1))

  // 6. B1: Shared max_eval_steps budget across SchemaMap defs in dir-vs-dir diff-schema
  let v1_buf = StringBuilder()
  let v2_buf = StringBuilder()
  v1_buf.write_string("package big\n")
  v2_buf.write_string("package big\n")
  for i in 0..<8 {
    v1_buf.write_string(
      "#D\{i}: { a: \"v0\" | \"v1\" | \"v2\" | \"v3\" | \"v4\" | \"v5\" | \"v6\" | \"v7\" }\n",
    )
    v2_buf.write_string(
      "#D\{i}: { a: \"v0\" | \"v1\" | \"v2\" | \"v3\" | \"v4\" | \"v5\" | \"v6\" | \"v8\" }\n",
    )
  }
  let mfs_budget = @modsys.MemoryFs::from_files([
    ("cue.mod/module.cue", "module: \"example.com/big@v0\"\n"),
    ("v1/big.cue", v1_buf.to_string()),
    ("v2/big.cue", v2_buf.to_string()),
  ])
  let budget_fs = mfs_budget.to_module_fs()
  // Calibrated max_eval_steps where comparing any single def succeeds, but cumulative SchemaMap hits ResourceLimit
  let shared_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 400,
  }
  for i in 0..<8 {
    let env_single_def = MockEnv::new()
    assert_eq(
      @cli.run_cli(
        ["diff-schema", "-d", "#D\{i}", "./v1", "./v2"],
        env_single_def.io(),
        fs=budget_fs,
        limits=shared_limits,
      ),
      0,
    )
  }
  let env_all_defs = MockEnv::new()
  assert_eq(
    @cli.run_cli(
      ["diff-schema", "./v1", "./v2"],
      env_all_defs.io(),
      fs=budget_fs,
      limits=shared_limits,
    ),
    1,
  )
  assert_true(env_all_defs.stderr.to_string().contains("evaluation steps"))
  let direct_budget_res = @compat.diff_packages(budget_fs, "./v1", "./v2", limits={
    ..@modsys.ModLimits::default(),
    eval_limits: shared_limits,
  })
  assert_true(direct_budget_res is Err(_))

  // 7. B2: vet --json --schema-format json-schema/openapi with InvalidUtf8 and first-file failures
  let js_schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\"}},\"required\":[\"x\"]}"
  let oapi_schema =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Demo
    #|  version: "1.0"
    #|components:
    #|  schemas:
    #|    Item:
    #|      type: object
    #|      properties:
    #|        x:
    #|          type: integer
    #|      required: [x]
  // 7a. json-schema: valid schema + InvalidUtf8 data -> exit 1 with JSON SyntaxError (NOT usage exit 2)
  let e_js_bad_data = MockEnv::new(files=[("schema.json", js_schema)])
  e_js_bad_data.bad_utf8["bad.json"] = "invalid byte 0xFF"
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-format", "json-schema", "schema.json", "bad.json",
      ],
      e_js_bad_data.io(),
    ),
    1,
  )
  assert_true(
    e_js_bad_data.stdout.to_string().contains("\"kind\":\"SyntaxError\""),
  )
  assert_true(
    e_js_bad_data.stdout.to_string().contains("\"file\":\"bad.json\""),
  )

  // 7b. json-schema: InvalidUtf8 schema + 2 valid data files -> exit 1, MUST NOT promote ok1.json to schema
  let e_js_bad_schema = MockEnv::new(files=[
    ("ok1.json", "{\"x\":1}"),
    ("ok2.json", "{\"x\":\"not_int\"}"),
  ])
  e_js_bad_schema.bad_utf8["bad_schema.json"] = "invalid byte 0xFF"
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-format", "json-schema", "bad_schema.json", "ok1.json",
        "ok2.json",
      ],
      e_js_bad_schema.io(),
    ),
    1,
  )
  let bad_schema_out = e_js_bad_schema.stdout.to_string()
  assert_true(bad_schema_out.contains("\"file\":\"bad_schema.json\""))
  assert_true(bad_schema_out.contains("\"kind\":\"SyntaxError\""))
  assert_true(!bad_schema_out.contains("ok1.json"))

  // 7c. openapi: valid schema + InvalidUtf8 data -> exit 1 with JSON SyntaxError
  let e_oa_bad_data = MockEnv::new(files=[("api.yaml", oapi_schema)])
  e_oa_bad_data.bad_utf8["bad.json"] = "invalid byte 0xFF"
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-format", "openapi", "-d", "#Item", "api.yaml",
        "bad.json",
      ],
      e_oa_bad_data.io(),
    ),
    1,
  )
  assert_true(
    e_oa_bad_data.stdout.to_string().contains("\"kind\":\"SyntaxError\""),
  )

  // 7d. openapi: InvalidUtf8 schema + 2 valid data files -> exit 1, no schema promotion
  let e_oa_bad_schema = MockEnv::new(files=[
    ("ok1.json", "{\"x\":1}"),
    ("ok2.json", "{\"x\":2}"),
  ])
  e_oa_bad_schema.bad_utf8["bad_api.yaml"] = "invalid byte 0xFF"
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-format", "openapi", "-d", "#Item", "bad_api.yaml",
        "ok1.json", "ok2.json",
      ],
      e_oa_bad_schema.io(),
    ),
    1,
  )
  assert_true(
    e_oa_bad_schema.stdout.to_string().contains("\"file\":\"bad_api.yaml\""),
  )

  // 7e. Real missing-arg usage error and host NotFound IO error STILL return exit 2
  let e_missing_arg = MockEnv::new(files=[("schema.json", js_schema)])
  assert_eq(
    @cli.run_cli(
      ["vet", "--json", "--schema-format", "json-schema", "schema.json"],
      e_missing_arg.io(),
    ),
    2,
  )
  let e_host_io = MockEnv::new(files=[("schema.json", js_schema)])
  assert_eq(
    @cli.run_cli(
      [
        "vet", "--json", "--schema-format", "json-schema", "schema.json", "missing.json",
      ],
      e_host_io.io(),
    ),
    2,
  )
  assert_true(e_host_io.stdout.to_string().contains("\"kind\":\"IoError\""))
}

///|
test "CLI reads explicit CUE files in package depth/path order, independent of argv" {
  let obs = "package p\nobs: [for k,_ in s {k}]\n"
  let pairs = [
    ("obs.cue", obs),
    ("zz/z.cue", "package p\ns:{shallow:1}\n"),
    ("aa/deep/a.cue", "package p\ns:{deep:1}\n"),
    ("da/same.cue", "package p\ns:{first:1}\n"),
    ("db/same.cue", "package p\ns:{second:1}\n"),
  ]
  for
    paths in [
      ["aa/deep/a.cue", "db/same.cue", "zz/z.cue", "obs.cue", "da/same.cue"],
      ["da/same.cue", "obs.cue", "zz/z.cue", "db/same.cue", "aa/deep/a.cue"],
    ] {
    let env = MockEnv::new(files=pairs)
    let args = ["export", "-e", "obs", "--indent", "0"]
    for path in paths {
      args.push(path)
    }
    assert_eq(@cli.run_cli(args, env.io(), cwd="/work"), 0)
    assert_eq(
      env.stdout.to_string(),
      "[\"first\",\"second\",\"shallow\",\"deep\"]\n",
    )
  }
}

///|
test "CLI sorts CUE stdin before file sources, independent of argv" {
  let pairs = [
    ("a.cue", "package p\ns:{first:1}\n"),
    ("obs.cue", "package p\nobs:[for k,_ in s {k}]\n"),
  ]
  let env = MockEnv::new(files=pairs, stdin="package p\ns:{fromStdin:1}\n")
  assert_eq(
    @cli.run_cli(
      ["export", "-e", "obs", "--indent", "0", "a.cue", "obs.cue", "-"],
      env.io(),
      cwd="/work",
    ),
    0,
  )
  assert_eq(env.stdout.to_string(), "[\"fromStdin\",\"first\"]\n")
}
