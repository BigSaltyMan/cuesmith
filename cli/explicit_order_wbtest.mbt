///|
fn order_test_input(
  path : String,
  kind : InputKind,
  content : String,
) -> LoadedInput {
  { spec: { kind, path, display: path, is_stdin: path == "-", }, content, }
}

///|
test "explicit CUE package ordered by normalized depth and host filename bytes" {
  let entries = [
    order_test_input("db/same.cue", Cue, "b"),
    order_test_input("aa/deep/a.cue", Cue, "deep"),
    order_test_input("da/same.cue", Cue, "a"),
    order_test_input("zz/z.cue", Cue, "shallow"),
    order_test_input("da/../da/A.cue", Cue, "upper"),
    order_test_input("./root.cue", Cue, "root"),
  ]
  for cwd in ["/work/pkg", "C:\\work\\pkg"] {
    let items = entries.copy()
    order_explicit_cue_inputs(items, cwd)
    assert_eq(items.map(fn(x) { x.content }), [
      "root", "upper", "a", "b", "shallow", "deep",
    ])
  }
}

///|
test "explicit CUE loader uses Windows and POSIX separator byte differences" {
  let left = order_test_input("a/a.cue", Cue, "left")
  let right = order_test_input("aa/a.cue", Cue, "right")
  let dash = order_test_input("a-b/a.cue", Cue, "dash")
  let items = [right, left, dash]
  order_explicit_cue_inputs(items, "/work/pkg")
  assert_eq(items.map(fn(x) { x.content }), ["dash", "left", "right"])
  order_explicit_cue_inputs(items, "C:\\work\\pkg")
  assert_eq(items.map(fn(x) { x.content }), ["dash", "left", "right"])
  // '/' sorts before capital A, '\\' after it.
  let upper = order_test_input("aA/a.cue", Cue, "upper")
  let items = [upper, left]
  order_explicit_cue_inputs(items, "/work/pkg")
  assert_eq(items.map(fn(x) { x.content }), ["left", "upper"])
  order_explicit_cue_inputs(items, "C:\\work\\pkg")
  assert_eq(items.map(fn(x) { x.content }), ["upper", "left"])
  let backslash = order_test_input("a\\b.cue", Cue, "backslash")
  assert_eq(
    explicit_cue_order_key(backslash.spec, "/work"),
    (2, "/work/a\\b.cue"),
  )
}

///|
test "explicit CUE package sorting keeps data positions and input content aligned" {
  let items = [
    order_test_input("z.cue", Cue, "z"),
    order_test_input("2.json", Json, "json"),
    order_test_input("./a.cue", Cue, "a"),
    order_test_input("1.yaml", Yaml, "yaml"),
    order_test_input("-", Cue, "stdin"),
    order_test_input("a.cue", Cue, "equal path second"),
  ]
  order_explicit_cue_inputs(items, "/work")
  assert_eq(items.map(fn(x) { x.content }), [
    "stdin", "json", "a", "yaml", "equal path second", "z",
  ])
}
