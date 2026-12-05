///|
fn sx_eval_ok(src : String) -> String raise {
  let cfg = @builtins.default_eval_config()
  match @codec.export_json_with_config([src], cfg) {
    Ok(out) => out
    Err(errs) =>
      fail("unexpected evaluation error: \{errs[0].format()} in:\n\{src}")
  }
}

///|
fn sx_eval_err(src : String) -> Array[@eval.CueError] {
  let cfg = @builtins.default_eval_config()
  match @codec.export_json_with_config([src], cfg) {
    Ok(_) => []
    Err(errs) => errs
  }
}

///|
test "strconv stdlib functions and error cases" {
  let out = sx_eval_ok(
    (
      #|import "strconv"
      #|a: strconv.Atoi("-42")
      #|pi_hex: strconv.ParseInt("0xFF", 0, 16)
      #|pi_bin: strconv.ParseInt("0b1010_0001", 0, 16)
      #|pi_oct: strconv.ParseInt("0755", 0, 32)
      #|pi_big: strconv.ParseInt("123456789012345678901234567890", 10, 0)
      #|pu: strconv.ParseUint("ff", 16, 8)
      #|pf: strconv.ParseFloat("12.345", 64)
      #|pb1: strconv.ParseBool("TRUE")
      #|pb0: strconv.ParseBool("0")
      #|pn_si: strconv.ParseNumber("2Ki")
      #|pn_fl: strconv.ParseNumber("-0.125")
      #|fb: strconv.FormatBool(true)
      #|fi: strconv.FormatInt(-255, 16)
      #|fu: strconv.FormatUint(42, 2)
      #|ff_f: strconv.FormatFloat(3.14159, 'f', 2, 64)
      #|ff_e: strconv.FormatFloat(1234.5, 'e', 2, 64)
      #|q: strconv.Quote("a\tb\"c")
      #|qa: strconv.QuoteToASCII("hi中")
      #|uq: strconv.Unquote("\"hello\\nworld\"")
      #|uq_raw: strconv.Unquote("`raw\\text`")
      #|pr_ok: strconv.IsPrint('A')
      #|pr_no: strconv.IsPrint('\n')
      #|gr_ok: strconv.IsGraphic(' ')
    ),
  )
  assert_true(out.contains("\"a\":-42"))
  assert_true(out.contains("\"pi_hex\":255"))
  assert_true(out.contains("\"pi_bin\":161"))
  assert_true(out.contains("\"pi_oct\":493"))
  assert_true(out.contains("\"pi_big\":123456789012345678901234567890"))
  assert_true(out.contains("\"pu\":255"))
  assert_true(out.contains("\"pf\":12.345"))
  assert_true(out.contains("\"pb1\":true"))
  assert_true(out.contains("\"pb0\":false"))
  assert_true(out.contains("\"pn_si\":2048"))
  assert_true(out.contains("\"pn_fl\":-0.125"))
  assert_true(out.contains("\"fb\":\"true\""))
  assert_true(out.contains("\"fi\":\"-ff\""))
  assert_true(out.contains("\"fu\":\"101010\""))
  assert_true(out.contains("\"ff_f\":\"3.14\""))
  assert_true(out.contains("\"ff_e\":\"1.23e+03\""))
  assert_true(out.contains("\"q\":\"\\\"a\\\\tb\\\\\\\"c\\\"\""))
  assert_true(out.contains("\"qa\":\"\\\"hi\\\\u4e2d\\\"\""))
  assert_true(out.contains("\"uq\":\"hello\\nworld\""))
  assert_true(out.contains("\"uq_raw\":\"raw\\\\text\""))
  assert_true(out.contains("\"pr_ok\":true"))
  assert_true(out.contains("\"pr_no\":false"))
  assert_true(out.contains("\"gr_ok\":true"))

  // Overflow and malformed inputs fail closed
  assert_true(
    sx_eval_err("import \"strconv\"\nx: strconv.ParseInt(\"128\", 10, 8)").length() >
    0,
  )
  assert_true(
    sx_eval_err("import \"strconv\"\nx: strconv.ParseUint(\"-1\", 10, 8)").length() >
    0,
  )
  assert_true(
    sx_eval_err("import \"strconv\"\nx: strconv.Atoi(\" 12\")").length() > 0,
  )
  assert_true(
    sx_eval_err("import \"strconv\"\nx: strconv.Unquote(\"unquoted\")").length() >
    0,
  )
  assert_true(
    sx_eval_err("import \"strconv\"\nx: strconv.FormatUint(-1, 10)").length() >
    0,
  )
}

///|
test "path stdlib functions across Unix and Windows conventions" {
  let out = sx_eval_ok(
    (
      #|import "path"
      #|u_clean: path.Clean("/a/b/../c/./d")
      #|u_base: path.Base("/a/b/file.tar.gz")
      #|u_dir: path.Dir("/a/b/file.txt")
      #|u_ext: path.Ext("/a/b/archive.tar.gz")
      #|u_abs: path.IsAbs("/etc/hosts")
      #|u_rel_abs: path.IsAbs("foo/bar")
      #|u_split: path.Split("/a/b/c.cue")
      #|u_join: path.Join(["a", "b", "../c"])
      #|u_res: path.Resolve("/etc/app", "conf.yaml")
      #|u_res_abs: path.Resolve("/etc/app", "/var/log")
      #|u_rel: path.Rel("/a/b", "/a/b/c/d")
      #|u_rel_up: path.Rel("/a/b/x", "/a/c/y")
      #|u_list: path.SplitList("/usr/bin:/bin")
      #|u_match1: path.Match("a/*/c?.txt", "a/foo/c1.txt")
      #|u_match0: path.Match("a/*/c?.txt", "a/foo/bar/c1.txt")
      #|w_vol: path.VolumeName("C:\\Users\\demo\\a.txt", path.Windows)
      #|w_abs: path.IsAbs("C:\\Users\\demo", path.Windows)
      #|w_from: path.FromSlash("a/b/c", path.Windows)
      #|w_to: path.ToSlash("a\\b\\c", path.Windows)
      #|w_join: path.Join(["C:\\a", "b", "c"], path.Windows)
      #|w_list: path.SplitList("C:\\a;D:\\b", path.Windows)
    ),
  )
  assert_true(out.contains("\"u_clean\":\"/a/c/d\""))
  assert_true(out.contains("\"u_base\":\"file.tar.gz\""))
  assert_true(out.contains("\"u_dir\":\"/a/b\""))
  assert_true(out.contains("\"u_ext\":\".gz\""))
  assert_true(out.contains("\"u_abs\":true"))
  assert_true(out.contains("\"u_rel_abs\":false"))
  assert_true(out.contains("\"u_split\":[\"/a/b/\",\"c.cue\"]"))
  assert_true(out.contains("\"u_join\":\"a/c\""))
  assert_true(out.contains("\"u_res\":\"/etc/app/conf.yaml\""))
  assert_true(out.contains("\"u_res_abs\":\"/var/log\""))
  assert_true(out.contains("\"u_rel\":\"c/d\""))
  assert_true(out.contains("\"u_rel_up\":\"../../c/y\""))
  assert_true(out.contains("\"u_list\":[\"/usr/bin\",\"/bin\"]"))
  assert_true(out.contains("\"u_match1\":true"))
  assert_true(out.contains("\"u_match0\":false"))
  assert_true(out.contains("\"w_vol\":\"C:\""))
  assert_true(out.contains("\"w_abs\":true"))
  assert_true(out.contains("\"w_from\":\"a\\\\b\\\\c\""))
  assert_true(out.contains("\"w_to\":\"a/b/c\""))
  assert_true(out.contains("\"w_join\":\"C:\\\\a\\\\b\\\\c\""))
  assert_true(out.contains("\"w_list\":[\"C:\\\\a\",\"D:\\\\b\"]"))

  assert_true(
    sx_eval_err("import \"path\"\nx: path.Match(\"[a-\", \"a\")").length() > 0,
  )
  assert_true(
    sx_eval_err("import \"path\"\nx: path.Rel(\"/a\", \"b\")").length() > 0,
  )
}

///|
test "encoding/csv Decode and Encode RFC 4180 roundtrip and validation" {
  let out = sx_eval_ok(
    (
      #|import "encoding/csv"
      #|rows: csv.Decode("name,role,note\r\nAlice,\"admin,ops\",\"says \"\"hi\"\"\"\r\nBob,user,plain\n")
      #|encoded: csv.Encode(rows)
      #|empty: csv.Decode("")
    ),
  )
  assert_true(
    out.contains(
      "\"rows\":[[\"name\",\"role\",\"note\"],[\"Alice\",\"admin,ops\",\"says \\\"hi\\\"\"],[\"Bob\",\"user\",\"plain\"]]",
    ),
  )
  assert_true(
    out.contains(
      "\"encoded\":\"name,role,note\\nAlice,\\\"admin,ops\\\",\\\"says \\\"\\\"hi\\\"\\\"\\\"\\nBob,user,plain\\n\"",
    ),
  )
  assert_true(out.contains("\"empty\":[]"))

  assert_true(
    sx_eval_err("import \"encoding/csv\"\nx: csv.Decode(\"a,\\\"unclosed\")").length() >
    0,
  )
  assert_true(
    sx_eval_err("import \"encoding/csv\"\nx: csv.Decode(\"a,b\\\"c\")").length() >
    0,
  )
  assert_true(
    sx_eval_err("import \"encoding/csv\"\nx: csv.Encode([[1, 2]])").length() >
    0,
  )
}
