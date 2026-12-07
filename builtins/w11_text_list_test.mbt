///|
test "strings all 22 new builtins match cue.exe" {
  let out = w11_eval_ok(
    (
      #|import "strings"
      #|b_at: [strings.ByteAt("a中b", 0), strings.ByteAt("a中b", 1), strings.ByteAt("a中b", 4)]
      #|runes: [strings.Runes("a中b😀"), strings.Runes("")]
      #|title: [
      #|  strings.ToTitle("hello-world foo_bar"),
      #|  strings.ToTitle("aBc dEf"),
      #|  strings.ToTitle("dz Dž ǳ"),
      #|  strings.ToTitle("a1b a_b a-b a/b a.b a'b"),
      #|  strings.ToTitle("a—b a·b aαb a２b a\u3000b"),
      #|]
      #|camel: [
      #|  strings.ToCamel("HelloWorld"),
      #|  strings.ToCamel("HTTPServer"),
      #|  strings.ToCamel(""),
      #|  strings.ToCamel("Éclair"),
      #|  strings.ToCamel("_Foo"),
      #|]
      #|slice_r: [
      #|  strings.SliceRunes("a中b😀", 1, 3),
      #|  strings.SliceRunes("a中b😀", 0, 4),
      #|  strings.SliceRunes("a中b😀", 2, 2),
      #|  strings.SliceRunes("", 0, 0),
      #|]
      #|cmp: [
      #|  strings.Compare("a", "b"),
      #|  strings.Compare("a", "a"),
      #|  strings.Compare("b", "a"),
      #|  strings.Compare("\uffff", "\U0001f600"),
      #|]
      #|cnt: [
      #|  strings.Count("ab", ""),
      #|  strings.Count("", ""),
      #|  strings.Count("a中", ""),
      #|  strings.Count("cheese", "e"),
      #|  strings.Count("aaaa", "aa"),
      #|]
      #|cany: [
      #|  strings.ContainsAny("team", "i"),
      #|  strings.ContainsAny("fail", "ui"),
      #|  strings.ContainsAny("a中b", "中"),
      #|  strings.ContainsAny("foo", ""),
      #|]
      #|idx: [
      #|  strings.Index("a中b", "b"),
      #|  strings.Index("a中b", "x"),
      #|  strings.Index("a中b", ""),
      #|  strings.Index("", ""),
      #|]
      #|lidx: [
      #|  strings.LastIndex("a中b中c", "中"),
      #|  strings.LastIndex("a中b", "x"),
      #|  strings.LastIndex("a中b", ""),
      #|  strings.LastIndex("aaa", "aa"),
      #|]
      #|iany: [
      #|  strings.IndexAny("a中b", "b"),
      #|  strings.IndexAny("a中b", "中x"),
      #|  strings.IndexAny("a中b", "z"),
      #|  strings.IndexAny("a中b", ""),
      #|]
      #|liany: [
      #|  strings.LastIndexAny("a中b中c", "中b"),
      #|  strings.LastIndexAny("a中b", "z"),
      #|  strings.LastIndexAny("a中b", ""),
      #|]
      #|splitn: [
      #|  strings.SplitN("a,b,c", ",", 2),
      #|  strings.SplitN("a,b,c", ",", 0),
      #|  strings.SplitN("a,b,c", ",", -1),
      #|  strings.SplitN("a中b", "", 2),
      #|  strings.SplitN("", ",", 2),
      #|  strings.SplitN("", "", 2),
      #|  strings.SplitN("a,b", ",", 1),
      #|]
      #|splitafter: [
      #|  strings.SplitAfter("a,b,c", ","),
      #|  strings.SplitAfter("a,b,", ","),
      #|  strings.SplitAfter("a中b", ""),
      #|  strings.SplitAfter("", ","),
      #|  strings.SplitAfter("", ""),
      #|]
      #|splitaftern: [
      #|  strings.SplitAfterN("a,b,c", ",", 2),
      #|  strings.SplitAfterN("a,b,c", ",", 0),
      #|  strings.SplitAfterN("a,b,c", ",", -1),
      #|  strings.SplitAfterN("a中b", "", 2),
      #|  strings.SplitAfterN("", "", 2),
      #|]
      #|flds: [
      #|  strings.Fields("  foo bar  baz   "),
      #|  strings.Fields(""),
      #|  strings.Fields(" \t\n\u00a0\u3000 "),
      #|  strings.Fields("a\u2000b"),
      #|]
      #|rep: [
      #|  strings.Repeat("na", 2),
      #|  strings.Repeat("na", 0),
      #|  strings.Repeat("", 5),
      #|]
      #|trm: [
      #|  strings.Trim("¡¡¡Hello, Gophers!!!", "!¡"),
      #|  strings.Trim("a中b", "ab"),
      #|  strings.Trim("abc", ""),
      #|]
      #|trml: strings.TrimLeft("¡¡¡Hello, Gophers!!!", "!¡")
      #|trmr: strings.TrimRight("¡¡¡Hello, Gophers!!!", "!¡")
      #|trmp: [strings.TrimPrefix("¡¡¡Hello, Gophers!!!", "¡¡¡Hello, "), strings.TrimPrefix("abc", "xyz")]
      #|trms: [strings.TrimSuffix("¡¡¡Hello, Gophers!!!", ", Gophers!!!"), strings.TrimSuffix("abc", "xyz")]
    ),
  )
  assert_true(out.contains("\"b_at\":[97,228,98]"))
  assert_true(out.contains("\"runes\":[[97,20013,98,128512],[]]"))
  assert_true(
    out.contains(
      "\"title\":[\"Hello-world Foo_bar\",\"ABc DEf\",\"Dz Dž ǲ\",\"A1b A_b A-b A/b A.b A'b\",\"A—b A·b Aαb A２b A\u{3000}B\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"camel\":[\"helloWorld\",\"hTTPServer\",\"\",\"éclair\",\"_Foo\"]",
    ),
  )
  assert_true(out.contains("\"slice_r\":[\"中b\",\"a中b😀\",\"\",\"\"]"))
  assert_true(out.contains("\"cmp\":[-1,0,1,-1]"))
  assert_true(out.contains("\"cnt\":[3,1,3,3,2]"))
  assert_true(out.contains("\"cany\":[false,true,true,false]"))
  assert_true(out.contains("\"idx\":[4,-1,0,0]"))
  assert_true(out.contains("\"lidx\":[5,-1,5,1]"))
  assert_true(out.contains("\"iany\":[4,1,-1,-1]"))
  assert_true(out.contains("\"liany\":[5,-1,-1]"))
  assert_true(
    out.contains(
      "\"splitn\":[[\"a\",\"b,c\"],[],[\"a\",\"b\",\"c\"],[\"a\",\"中b\"],[\"\"],[],[\"a,b\"]]",
    ),
  )
  assert_true(
    out.contains(
      "\"splitafter\":[[\"a,\",\"b,\",\"c\"],[\"a,\",\"b,\",\"\"],[\"a\",\"中\",\"b\"],[\"\"],[]]",
    ),
  )
  assert_true(
    out.contains(
      "\"splitaftern\":[[\"a,\",\"b,c\"],[],[\"a,\",\"b,\",\"c\"],[\"a\",\"中b\"],[]]",
    ),
  )
  assert_true(
    out.contains("\"flds\":[[\"foo\",\"bar\",\"baz\"],[],[],[\"a\",\"b\"]]"),
  )
  assert_true(out.contains("\"rep\":[\"nana\",\"\",\"\"]"))
  assert_true(out.contains("\"trm\":[\"Hello, Gophers\",\"中\",\"abc\"]"))
  assert_true(out.contains("\"trml\":\"Hello, Gophers!!!\""))
  assert_true(out.contains("\"trmr\":\"¡¡¡Hello, Gophers\""))
  assert_true(out.contains("\"trmp\":[\"Gophers!!!\",\"abc\"]"))
  assert_true(out.contains("\"trms\":[\"¡¡¡Hello\",\"abc\"]"))

  // Error and budget checks
  assert_true(
    w11_eval_err("import \"strings\"\nx: strings.ByteAt(\"abc\", -1)").length() >
    0,
  )
  assert_true(
    w11_eval_err("import \"strings\"\nx: strings.ByteAt(\"abc\", 3)").length() >
    0,
  )
  assert_true(
    w11_eval_err("import \"strings\"\nx: strings.SliceRunes(\"abc\", -1, 2)").length() >
    0,
  )
  assert_true(
    w11_eval_err("import \"strings\"\nx: strings.SliceRunes(\"abc\", 2, 1)").length() >
    0,
  )
  assert_true(
    w11_eval_err("import \"strings\"\nx: strings.SliceRunes(\"abc\", 4, 4)").length() >
    0,
  )
  assert_true(
    w11_eval_err("import \"strings\"\nx: strings.Repeat(\"a\", -1)").length() >
    0,
  )
  let rep_limit = w11_eval_err(
    "import \"strings\"\nx: strings.Repeat(\"abcd\", 100)",
    limits={ ..@eval.EvalLimits::default(), max_output_bytes: 32, },
  )
  assert_true(rep_limit.length() > 0 && rep_limit[0].kind == ResourceLimit)
}

///|
test "list all 13 new symbols match cue.exe" {
  let out = w11_eval_ok(
    (
      #|import "list"
      #|drop: [list.Drop([1,2,3,4], 2), list.Drop([1,2], 0), list.Drop([1,2], 5), list.Drop([], 3)]
      #|take: [list.Take([1,2,3,4], 2), list.Take([1,2], 0), list.Take([1,2], 5), list.Take([], 3)]
      #|rev: [list.Reverse([1,2,3]), list.Reverse([])]
      #|avg: [list.Avg([1,2,3,4]), list.Avg([1.5, 2.5]), list.Avg([5]), list.Avg([2, 4]) & int]
      #|mx: [list.Max([1, 5, 2.5, 3]), list.Max([-5, -2])]
      #|mn: [list.Min([1, 5, 2.5, 3]), list.Min([-5, -2])]
      #|prod: [list.Product([2, 3, 4]), list.Product([2, 1.5]), list.Product([])]
      #|sum: [list.Sum([1, 2, 3]), list.Sum([1, 2.5]), list.Sum([])]
      #|rng: [
      #|  list.Range(0, 5, 1),
      #|  list.Range(0, 1, 0.5),
      #|  list.Range(5, 0, -2),
      #|  list.Range(0, 0, 1),
      #|  list.Range(1.5, 0, -0.5),
      #|]
      #|ss: list.SortStable([3, 1, 2], list.Ascending)
      #|iss: [
      #|  list.IsSorted([1, 2, 3], list.Ascending),
      #|  list.IsSorted([3, 1], list.Ascending),
      #|  list.IsSorted([3, 2, 1], list.Descending),
      #|  list.IsSorted([], list.Ascending),
      #|  list.IsSorted([3, 1, "a"], list.Ascending),
      #|]
      #|iss_s: [
      #|  list.IsSortedStrings(["a", "b"]),
      #|  list.IsSortedStrings(["b", "a"]),
      #|  list.IsSortedStrings([]),
      #|]
      #|iss_v: ["a", "b"] & list.IsSortedStrings
      #|cmp_has_fields: list.Comparer & {T: 1, x: 1, y: 2, less: true}
    ),
  )
  assert_true(out.contains("\"drop\":[[3,4],[1,2],[],[]]"))
  assert_true(out.contains("\"take\":[[1,2],[],[1,2],[]]"))
  assert_true(out.contains("\"rev\":[[3,2,1],[]]"))
  assert_true(out.contains("\"avg\":[2.5,2,5,3]"))
  assert_true(out.contains("\"mx\":[5,-2]"))
  assert_true(out.contains("\"mn\":[1,-5]"))
  assert_true(out.contains("\"prod\":[24,3,1]"))
  assert_true(out.contains("\"sum\":[6,3.5,0]"))
  assert_true(
    out.contains("\"rng\":[[0,1,2,3,4],[0,0.5],[5,3,1],[],[1.5,1,0.5]]"),
  )
  assert_true(out.contains("\"ss\":[1,2,3]"))
  assert_true(out.contains("\"iss\":[true,false,true,true,false]"))
  assert_true(out.contains("\"iss_s\":[true,false,true]"))
  assert_true(out.contains("\"iss_v\":[\"a\",\"b\"]"))
  assert_true(
    out.contains("\"cmp_has_fields\":{\"T\":1,\"less\":true,\"x\":1,\"y\":2}"),
  )

  // Error cases
  assert_true(
    w11_eval_err("import \"list\"\nx: list.Drop([1, 2], -1)").length() > 0,
  )
  assert_true(
    w11_eval_err("import \"list\"\nx: list.Take([1, 2], -1)").length() > 0,
  )
  assert_true(w11_eval_err("import \"list\"\nx: list.Avg([])").length() > 0)
  assert_true(w11_eval_err("import \"list\"\nx: list.Max([])").length() > 0)
  assert_true(w11_eval_err("import \"list\"\nx: list.Min([])").length() > 0)
  assert_true(
    w11_eval_err("import \"list\"\nx: list.Max([\"a\", \"b\"])").length() > 0,
  )
  assert_true(
    w11_eval_err("import \"list\"\nx: list.Min([\"a\", \"b\"])").length() > 0,
  )
  assert_true(
    w11_eval_err("import \"list\"\nx: list.Range(0, 5, 0)").length() > 0,
  )
  assert_true(
    w11_eval_err("import \"list\"\nx: list.Range(5, 2, 1)").length() > 0,
  )
  assert_true(
    w11_eval_err("import \"list\"\nx: list.Range(2, 5, -1)").length() > 0,
  )
  assert_true(
    w11_eval_err("import \"list\"\nx: [\"b\", \"a\"] & list.IsSortedStrings").length() >
    0,
  )
  let rng_limit = w11_eval_err("import \"list\"\nx: list.Range(0, 100, 1)", limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 10,
  })
  assert_true(rng_limit.length() > 0 && rng_limit[0].kind == ResourceLimit)
}

///|
test "strconv QuoteToGraphic QuoteRune QuoteRuneToASCII QuoteRuneToGraphic and package-private value/validator" {
  let out = w11_eval_ok(
    (
      #|import "strconv"
      #|qg: strconv.QuoteToGraphic("a\t\n\"\\中\u00a0\u200b\u007f")
      #|qr: [
      #|  strconv.QuoteRune(97),
      #|  strconv.QuoteRune(20013),
      #|  strconv.QuoteRune(39),
      #|  strconv.QuoteRune(34),
      #|  strconv.QuoteRune(10),
      #|  strconv.QuoteRune(0xD800),
      #|  strconv.QuoteRune(-1),
      #|  strconv.QuoteRune(0x110000),
      #|  strconv.QuoteRune(0x00A0),
      #|  strconv.QuoteRune(0x10FFFF),
      #|]
      #|qra: [
      #|  strconv.QuoteRuneToASCII(97),
      #|  strconv.QuoteRuneToASCII(20013),
      #|  strconv.QuoteRuneToASCII(0x1F600),
      #|  strconv.QuoteRuneToASCII(0xD800),
      #|  strconv.QuoteRuneToASCII(-1),
      #|]
      #|qrg: [
      #|  strconv.QuoteRuneToGraphic(97),
      #|  strconv.QuoteRuneToGraphic(20013),
      #|  strconv.QuoteRuneToGraphic(0x00A0),
      #|  strconv.QuoteRuneToGraphic(9),
      #|  strconv.QuoteRuneToGraphic(0x200B),
      #|  strconv.QuoteRuneToGraphic(0xD800),
      #|]
      #|isp: [strconv.IsPrint(0x00A0), strconv.IsGraphic(0x00A0), strconv.IsPrint(0x200B), strconv.IsGraphic(0x200B), strconv.IsPrint(0xE000), strconv.IsGraphic(0xE000)]
    ),
  )
  assert_true(
    out.contains(
      "\"qg\":\"\\\"a\\\\t\\\\n\\\\\\\"\\\\\\\\中\u00a0\\\\u200b\\\\x7f\\\"\"",
    ),
  )
  assert_true(
    out.contains(
      "\"qr\":[\"'a'\",\"'中'\",\"'\\\\''\",\"'\\\"'\",\"'\\\\n'\",\"'\u{FFFD}'\",\"'\u{FFFD}'\",\"'\u{FFFD}'\",\"'\\\\u00a0'\",\"'\\\\U0010ffff'\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"qra\":[\"'a'\",\"'\\\\u4e2d'\",\"'\\\\U0001f600'\",\"'\\\\ufffd'\",\"'\\\\ufffd'\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"qrg\":[\"'a'\",\"'中'\",\"'\u00a0'\",\"'\\\\t'\",\"'\\\\u200b'\",\"'\u{FFFD}'\"]",
    ),
  )
  assert_true(out.contains("\"isp\":[false,true,false,false,false,false]"))

  // QuoteRune rejects bytes literal just like CUE v0.12.1
  assert_true(
    w11_eval_err("import \"strconv\"\nx: strconv.QuoteRune('a')").length() > 0,
  )
}

///|
test "path Plan9 OS support matches cue.exe" {
  let out = w11_eval_ok(
    (
      #|import "path"
      #|os: path.Plan9
      #|clean: [
      #|  path.Clean("", path.Plan9),
      #|  path.Clean("/", path.Plan9),
      #|  path.Clean("#c/foo/../bar", path.Plan9),
      #|  path.Clean("#c/..", path.Plan9),
      #|  path.Clean("#c/../../foo", path.Plan9),
      #|  path.Clean("#c/", path.Plan9),
      #|  path.Clean("#/", path.Plan9),
      #|  path.Clean("//a/b", path.Plan9),
      #|]
      #|isabs: [
      #|  path.IsAbs("/", path.Plan9),
      #|  path.IsAbs("#c/foo", path.Plan9),
      #|  path.IsAbs("#", path.Plan9),
      #|  path.IsAbs("#/", path.Plan9),
      #|  path.IsAbs("a/b", path.Plan9),
      #|  path.IsAbs("", path.Plan9),
      #|]
      #|vol: [path.VolumeName("#c/foo", path.Plan9), path.VolumeName("/foo", path.Plan9)]
      #|split: [path.Split("#c/foo", path.Plan9), path.Split("#c", path.Plan9)]
      #|dir: [path.Dir("#c/foo", path.Plan9), path.Dir("#c", path.Plan9), path.Dir("#c/", path.Plan9), path.Dir("#/", path.Plan9)]
      #|base: [path.Base("#c/foo", path.Plan9), path.Base("#c/", path.Plan9), path.Base("#/", path.Plan9), path.Base("", path.Plan9)]
      #|join: [path.Join(["#c", "foo", "bar"], path.Plan9), path.Join(["#c", "..", "a"], path.Plan9), path.Join(["", "a"], path.Plan9)]
      #|splitlist: [path.SplitList("a\u0000b\u0000c", path.Plan9), path.SplitList("a:b", path.Plan9), path.SplitList("", path.Plan9)]
      #|match_p9: [path.Match("a\\*b", "a*b", path.Plan9), path.Match("#c/*", "#c/foo", path.Plan9)]
      #|rel: [path.Rel("#c/a", "#c/b", path.Plan9), path.Rel("#c/a", "b", path.Plan9)]
      #|res: [path.Resolve("/a", "#c/b", path.Plan9), path.Resolve("#c/a", "b", path.Plan9)]
      #|slash: [path.ToSlash("a\\b", path.Plan9), path.FromSlash("a/b", path.Plan9)]
    ),
  )
  assert_true(out.contains("\"os\":\"plan9\""))
  assert_true(
    out.contains(
      "\"clean\":[\".\",\"/\",\"#c/bar\",\".\",\"../foo\",\"#c\",\"#\",\"/a/b\"]",
    ),
  )
  assert_true(out.contains("\"isabs\":[true,true,true,true,false,false]"))
  assert_true(out.contains("\"vol\":[\"\",\"\"]"))
  assert_true(out.contains("\"split\":[[\"#c/\",\"foo\"],[\"\",\"#c\"]]"))
  assert_true(out.contains("\"dir\":[\"#c\",\".\",\"#c\",\"#\"]"))
  assert_true(out.contains("\"base\":[\"foo\",\"#c\",\"#\",\".\"]"))
  assert_true(out.contains("\"join\":[\"#c/foo/bar\",\"a\",\"a\"]"))
  assert_true(out.contains("\"splitlist\":[[\"a\",\"b\",\"c\"],[\"a:b\"],[]]"))
  assert_true(out.contains("\"match_p9\":[true,true]"))
  assert_true(out.contains("\"rel\":[\"../b\",\"../../b\"]"))
  assert_true(out.contains("\"res\":[\"#c/b\",\"#c/a/b\"]"))
  assert_true(out.contains("\"slash\":[\"a\\\\b\",\"a/b\"]"))

  assert_true(
    w11_eval_err("import \"path\"\nx: path.Rel(\"/a\", \"#c/b\", path.Plan9)").length() >
    0,
  )
  assert_true(
    w11_eval_err("import \"path\"\nx: path.Rel(\"#c/a\", \"/b\", path.Plan9)").length() >
    0,
  )
}
