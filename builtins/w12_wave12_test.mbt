///|
test "wave 12: regexp capture groups, named submatches, and ReplaceAll" {
  let out = w11_eval_ok(
    (
      #|import "regexp"
      #|
      #|sub: regexp.FindSubmatch("a(x*)b(y|z)?c", "-axxxbc-")
      #|all_sub: regexp.FindAllSubmatch("a(x*)b", "-ab-axxb-", -1)
      #|all_sub_lim: regexp.FindAllSubmatch("a(x*)b", "-ab-axxb-", 1)
      #|named: regexp.FindNamedSubmatch("(?P<first>[a-z]+) (?P<last>[a-z]+)(?P<opt>[0-9]+)?", "ada lovelace")
      #|named_empty: regexp.FindNamedSubmatch("x", "x")
      #|all_named: regexp.FindAllNamedSubmatch("(?P<k>[a-z]+)=(?P<v>[0-9]+)", "a=1 b=2", -1)
      #|rep1: regexp.ReplaceAll("a(x*)b", "-ab-axxb-", "${1}W$1$$")
      #|rep2: regexp.ReplaceAll("(?P<k>[a-z]+)=(?P<v>[0-9]+)", "a=1 b=2", "${v}:$k")
      #|rep3: regexp.ReplaceAll("a(x*)b", "-ab-axxb-", "$1W")
      #|rep4: regexp.ReplaceAll("a(x*)b", "-ab-axxb-", "${0}:${1}:${2}")
      #|rep5: regexp.ReplaceAll("(?P<a>x)(?P<b>y)?", "x", "[$a|$b]")
      #|rep_dollar: regexp.ReplaceAll("(a)", "a", "$!")
    ),
  )
  assert_eq(
    out, "{\"all_named\":[{\"k\":\"a\",\"v\":\"1\"},{\"k\":\"b\",\"v\":\"2\"}],\"all_sub\":[[\"ab\",\"\"],[\"axxb\",\"xx\"]],\"all_sub_lim\":[[\"ab\",\"\"]],\"named\":{\"first\":\"ada\",\"last\":\"lovelace\",\"opt\":\"\"},\"named_empty\":{},\"rep1\":\"-W$-xxWxx$-\",\"rep2\":\"1:a 2:b\",\"rep3\":\"---\",\"rep4\":\"-ab::-axxb:xx:-\",\"rep5\":\"[x|]\",\"rep_dollar\":\"$!\",\"sub\":[\"axxxbc\",\"xxx\",\"\"]}",
  )
  // No match errors across submatch functions
  assert_false(
    w11_eval_err(
      (
        #|import "regexp"
        #|bad: regexp.FindSubmatch("xyz", "abc")
      ),
    ).is_empty(),
  )
  assert_false(
    w11_eval_err(
      (
        #|import "regexp"
        #|bad: regexp.FindAllSubmatch("xyz", "abc", -1)
      ),
    ).is_empty(),
  )
  assert_false(
    w11_eval_err(
      (
        #|import "regexp"
        #|bad: regexp.FindNamedSubmatch("(?P<k>xyz)", "abc")
      ),
    ).is_empty(),
  )
  assert_false(
    w11_eval_err(
      (
        #|import "regexp"
        #|bad: regexp.FindAllNamedSubmatch("(?P<k>xyz)", "abc", -1)
      ),
    ).is_empty(),
  )
  assert_false(
    w11_eval_err(
      (
        #|import "regexp"
        #|bad: regexp.FindAllSubmatch("a", "aaa", 0)
      ),
    ).is_empty(),
  )
}

///|
test "wave 12: custom list.Sort / SortStable / IsSorted comparators end-to-end" {
  let out = w11_eval_ok(
    (
      #|import "list"
      #|
      #|scale: 10
      #|xs: [{k: 2, v: "b"}, {k: 1, v: "a"}, {k: 1, v: "c"}]
      #|s1: list.Sort(xs, {x: _, y: _, less: x.k * scale < y.k * scale})
      #|s2: list.SortStable(xs, {x: {}, y: {}, less: x.k < y.k})
      #|ok1: list.IsSorted(s2, {x: {}, y: {}, less: x.k < y.k})
      #|ok2: list.IsSorted(xs, {x: {}, y: {}, less: x.k < y.k})
      #|desc_int: list.Sort([1, 3, 2], list.Comparer & {T: int, x: T, y: T, less: x > y})
    ),
  )
  assert_eq(
    out, "{\"desc_int\":[3,2,1],\"ok1\":true,\"ok2\":false,\"s1\":[{\"k\":1,\"v\":\"a\"},{\"k\":1,\"v\":\"c\"},{\"k\":2,\"v\":\"b\"}],\"s2\":[{\"k\":1,\"v\":\"a\"},{\"k\":1,\"v\":\"c\"},{\"k\":2,\"v\":\"b\"}],\"scale\":10,\"xs\":[{\"k\":2,\"v\":\"b\"},{\"k\":1,\"v\":\"a\"},{\"k\":1,\"v\":\"c\"}]}",
  )
}

///|
test "wave 12: @if and @ignore file filtering via default_eval_config(tags)" {
  let base = "base: true\n"
  let prod = "@if(prod && !debug)\nenv: \"prod\"\n"
  let ignored = "@ignore()\nbroken: 1 & 2\n"
  let tag_prod : Map[String, String?] = Map([])
  tag_prod.set("prod", None)
  let cfg_prod = @builtins.default_eval_config(tags=tag_prod)
  let val = @codec.export_json_with_config([base, prod, ignored], cfg_prod).unwrap()
  assert_eq(val, "{\"base\":true,\"env\":\"prod\"}")
}
