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
  assert_eq(env1.stdout.to_string(), "cuesmith 0.1.0\n")
  let env2 = MockEnv::new()
  assert_eq(@cli.run_cli(["--version"], env2.io()), 0)
  assert_eq(env2.stdout.to_string(), "cuesmith 0.1.0\n")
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
    (
      "unsup.json", "{\"type\":\"object\",\"dependentSchemas\":{\"a\":{\"type\":\"object\"}}}",
    ),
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
  assert_true(env_unsup.stderr.to_string().contains("dependentSchemas"))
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
