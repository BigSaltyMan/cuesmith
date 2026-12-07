///|
fn assert_matches(pattern : String, input : String) -> Unit raise {
  match @eval.regex_match(pattern, input) {
    Ok(true) => ()
    Ok(false) =>
      fail("expected pattern \"" + pattern + "\" to match \"" + input + "\"")
    Err(e) => fail("unexpected compile error for \"" + pattern + "\": " + e)
  }
}

///|
fn assert_not_matches(pattern : String, input : String) -> Unit raise {
  match @eval.regex_match(pattern, input) {
    Ok(false) => ()
    Ok(true) =>
      fail(
        "expected pattern \"" + pattern + "\" NOT to match \"" + input + "\"",
      )
    Err(e) => fail("unexpected compile error for \"" + pattern + "\": " + e)
  }
}

///|
fn assert_compile_err(pattern : String) -> Unit raise {
  match @eval.compile_regex(pattern) {
    Err(_) => ()
    Ok(_) =>
      fail("expected compile error for invalid pattern \"" + pattern + "\"")
  }
}

///|
fn repeat_str(s : String, count : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<count {
    buf.write_string(s)
  }
  buf.to_string()
}

///|
test "basic literals and unanchored substring vs anchored semantics" {
  assert_matches("ell", "hello")
  assert_not_matches("^ell$", "hello")
  assert_matches("^hello$", "hello")
  assert_matches("^hel", "hello")
  assert_matches("llo$", "hello")
  assert_not_matches("^llo", "hello")
  assert_not_matches("hel$", "hello")

  assert_matches("", "")
  assert_matches("", "anything")
  assert_matches("^$", "")
  assert_not_matches("^$", "a")
  assert_matches("$", "abc")
  assert_matches("^", "abc")

  // Alternation with anchors
  assert_matches("^a|b$", "axxx")
  assert_matches("^a|b$", "xxxb")
  assert_not_matches("^a|b$", "xaxbx")
}

///|
test "anchors \\A, \\z, \\b, \\B and multiline (?m)" {
  assert_not_matches("^bar$", "foo\nbar\nbaz")
  assert_matches("(?m)^bar$", "foo\nbar\nbaz")
  assert_matches("(?m)^foo$", "foo\nbar\nbaz")
  assert_matches("(?m)^baz$", "foo\nbar\nbaz")
  assert_not_matches("(?m)^qux$", "foo\nbar\nbaz")

  // Trailing empty line under (?m)
  assert_matches("(?m)^$", "a\n\nb")
  assert_matches("(?m)^$", "a\n")
  assert_not_matches("(?m)^$", "abc")

  // \A and \z are unaffected by (?m)
  assert_matches("\\Afoo\\z", "foo")
  assert_not_matches("\\Afoo\\z", "foo\nbar")
  assert_not_matches("(?m)\\Abar\\z", "foo\nbar\nbaz")
  assert_matches("(?m)\\Afoo", "foo\nbar")
  assert_matches("(?m)baz\\z", "foo\nbaz")
  assert_not_matches("(?m)foo\\z", "foo\nbar")

  // Word boundaries \b and \B
  assert_matches("\\bcat\\b", "cat")
  assert_matches("\\bcat\\b", "a cat!")
  assert_not_matches("\\bcat\\b", "catalog")
  assert_not_matches("\\bcat\\b", "scat")
  assert_matches("\\Bcat\\B", "scatters")
  assert_not_matches("\\Bcat\\B", "cat")
  assert_not_matches("\\Bcat\\B", "catalog")
  assert_matches("\\B", "")
  assert_not_matches("\\b", "")
}

///|
test "inline flags (?i), (?m), (?s), negation, and scoped groups" {
  // Case-insensitive (?i)
  assert_not_matches("hello", "HELLO")
  assert_matches("(?i)hello", "HELLO")
  assert_matches("(?i)hello", "HeLLo")
  assert_matches("(?i)a(?-i)b", "Ab")
  assert_not_matches("(?i)a(?-i)b", "AB")

  // Scoped flag groups
  assert_matches("(?i:abc)def", "ABCdef")
  assert_matches("(?i:abc)def", "abcdef")
  assert_not_matches("(?i:abc)def", "abcDEF")
  assert_matches("(?i)(?-i:abc)def", "abcDEF")
  assert_not_matches("(?i)(?-i:abc)def", "ABCdef")

  // Group boundary restores flags, alternation within same group preserves them
  assert_matches("((?i)a)b", "Ab")
  assert_not_matches("((?i)a)b", "AB")
  assert_matches("(?i)a|b", "B")
  assert_matches("((?i)a)|b", "A")
  assert_matches("((?i)a)|b", "b")
  assert_not_matches("((?i)a)|b", "B")
  assert_matches("a|(?i)b", "B")
  assert_not_matches("a|(?i)b", "A")

  // Case-insensitive character classes including negated classes
  assert_matches("(?i)^[a-z]+$", "HelloWorld")
  assert_not_matches("(?i)^[^a-z]$", "M")
  assert_not_matches("(?i)^[^a-z]$", "m")
  assert_matches("(?i)^[^a-z]$", "5")
  assert_matches("(?i)^[Z-a]$", "z")
  assert_matches("(?i)^[Z-a]$", "A")

  // Dotall (?s)
  assert_not_matches("^a.b$", "a\nb")
  assert_matches("(?s)^a.b$", "a\nb")
  assert_matches("^(?s:.).$", "\na")
  assert_not_matches("^(?s:.).$", "\n\n")
  assert_matches("(?s)a.(?-s).", "a\nb")
  assert_not_matches("(?s)a.(?-s).", "a\n\n")

  // Combined flags (?ims)
  assert_matches("(?ims)^a.b$", "prefix\nA\nB\nsuffix")
  assert_not_matches("(?m)(?-m:^bar$)", "foo\nbar\nbaz")
}

///|
test "alternation, grouping, and non-capturing groups" {
  assert_matches("^(cat|dog|bird)$", "dog")
  assert_not_matches("^(cat|dog|bird)$", "fish")
  assert_matches("^(?:ab|cd)+$", "ababcdab")
  assert_not_matches("^(?:ab|cd)+$", "abce")
  assert_matches("^a(|b)c$", "ac")
  assert_matches("^a(|b)c$", "abc")
  assert_matches("^()$", "")
  assert_matches("a|", "xyz")
  assert_matches("|a", "xyz")
}

///|
test "quantifiers greedy, lazy, counted, and empty-loop cycle safety" {
  // *, +, ?
  assert_matches("^a*b$", "b")
  assert_matches("^a*b$", "aaaab")
  assert_not_matches("^a+b$", "b")
  assert_matches("^a+b$", "ab")
  assert_matches("^a?b$", "b")
  assert_matches("^a?b$", "ab")
  assert_not_matches("^a?b$", "aab")

  // {m}, {m,}, {m,n}
  assert_matches("^a{0}b$", "b")
  assert_not_matches("^a{0}b$", "ab")
  assert_matches("^a{0,0}b$", "b")
  assert_matches("^a{3}$", "aaa")
  assert_not_matches("^a{3}$", "aa")
  assert_not_matches("^a{3}$", "aaaa")
  assert_not_matches("^a{2,}$", "a")
  assert_matches("^a{2,}$", "aa")
  assert_matches("^a{2,}$", "aaaaaaa")
  assert_matches("^a{0,}$", "")
  assert_matches("^a{1,}$", "a")
  assert_not_matches("^a{1,}$", "")
  assert_matches("^a{2,4}$", "aa")
  assert_matches("^a{2,4}$", "aaa")
  assert_matches("^a{2,4}$", "aaaa")
  assert_not_matches("^a{2,4}$", "a")
  assert_not_matches("^a{2,4}$", "aaaaa")
  assert_matches("^a{0,2}$", "")
  assert_matches("^a{0,2}$", "aa")
  assert_not_matches("^a{0,2}$", "aaa")

  // Lazy quantifiers have identical boolean match semantics
  assert_matches("^a*?b$", "aaab")
  assert_matches("^a+?b$", "aaab")
  assert_not_matches("^a+?b$", "b")
  assert_matches("^a??b$", "b")
  assert_matches("^a??b$", "ab")
  assert_matches("^a{1,3}?b$", "aab")
  assert_not_matches("^a{1,3}?b$", "aaaab")
  assert_matches("^a{2,}?b$", "aaaab")

  // Empty-match loops must never infinite-loop
  assert_matches("(a*)*", "")
  assert_matches("(a*)*", "aaaa")
  assert_matches("^(a*)*$", "aaaa")
  assert_not_matches("^(a*)*b$", "aaaa")
  assert_matches("^(|a)*$", "aaa")
  assert_not_matches("^(|a)*$", "aab")
  assert_matches("^(|)*$", "")
  assert_not_matches("^(|)*$", "a")
  assert_matches("^(?:)*$", "")
  assert_matches("^()+$", "")
  assert_matches("^*a$", "a")
  assert_matches("^+a$", "a")
}

///|
test "character classes, shorthands, escapes, and edge cases" {
  // Basic classes and ranges
  assert_matches("^[abc]+$", "cabba")
  assert_not_matches("^[abc]+$", "cabd")
  assert_matches("^[a-z0-9_-]+$", "foo_bar-09")

  // Negated class matches newline
  assert_matches("^[^a]$", "\n")
  assert_not_matches("^[^a]$", "a")

  // Literal ']' at first position and literal '-' at start/end
  assert_matches("^[]a]+$", "]a]]a")
  assert_not_matches("^[]a]+$", "b")
  assert_not_matches("^[^]a]$", "]")
  assert_not_matches("^[^]a]$", "a")
  assert_matches("^[^]a]$", "b")
  assert_matches("^[]-a]$", "^")
  assert_matches("^[-a]+$", "-a-")
  assert_matches("^[a-]+$", "a-a-")
  assert_matches("^[-]$", "-")
  assert_not_matches("^[^-a]$", "-")
  assert_matches("^[a-z-0]+$", "a-0z")
  assert_matches("^[a\\-z]+$", "a-z")
  assert_not_matches("^[a\\-z]$", "m")
  assert_matches("^[a\\]b]+$", "a]b")
  assert_matches("^[[]$", "[")

  // Shorthands outside and inside [...]
  assert_matches("^\\d+$", "0123456789")
  assert_not_matches("^\\d+$", "12a")
  assert_matches("^\\D+$", "abc!")
  assert_not_matches("^\\D$", "5")
  assert_matches("^\\w+$", "Az_09")
  assert_not_matches("^\\w+$", "a-b")
  assert_matches("^\\W+$", " -!@")
  assert_matches("^\\s+$", " \t\n\r\u{0c}")
  assert_not_matches("^\\s$", "a")
  assert_matches("^\\S+$", "abc123!")
  assert_matches("^[\\d_]+$", "1_2_3")
  assert_not_matches("^[\\d_]+$", "1a2")
  assert_matches("^[^\\d\\s]+$", "abc!")
  assert_not_matches("^[^\\d\\s]$", "5")
  assert_not_matches("^[^\\d\\s]$", " ")
  assert_matches("^[\\d-a]+$", "5-a")

  // Control, hex, Unicode, and metacharacter escapes
  assert_matches("^\\n\\r\\t\\f\\v\\a$", "\n\r\t\u{0c}\u{0b}\u{07}")
  assert_matches("^\\x41\\x62$", "Ab")
  assert_matches("^\\u0041\\u0062$", "Ab")
  assert_matches("^\\x{41}\\x{0062}$", "Ab")
  assert_matches("^[\\x61-\\x7a]+$", "hello")
  assert_matches(
    "^\\.\\*\\+\\?\\\\\\(\\)\\[\\]\\{\\}\\|\\^\\$\\-$", ".*+?\\()[]{}|^$-",
  )

  // Literal '{' / '}' when not a quantifier (RE2 / JSON compatibility)
  assert_matches("^{\"a\":1}$", "{\"a\":1}")
  assert_matches("^a{foo}$", "a{foo}")
}

///|
test "Unicode codepoints (BMP and astral plane)" {
  assert_matches("^[\\u4e00-\\u9fff]+$", "中文测试")
  assert_not_matches("^[\\u4e00-\\u9fff]+$", "中文123")
  assert_matches("^..$", "中文")
  assert_matches("^.$", "🚀")
  assert_matches("^\\x{1F680}$", "🚀")
  assert_matches("^\\u{1F680}$", "🚀")
  assert_matches("^[\\x{1F600}-\\x{1F6FF}]+$", "😀🚀")
  assert_matches("é.*🚀.*世", "héllo 🚀 世界")
}

///|
test "real-world CUE schema patterns" {
  // Kubernetes / RFC 1123 DNS label
  let dns = "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"
  assert_matches(dns, "a")
  assert_matches(dns, "my-service-01")
  assert_not_matches(dns, "")
  assert_not_matches(dns, "-bad")
  assert_not_matches(dns, "bad-")
  assert_not_matches(dns, "BadCase")
  assert_not_matches(dns, "bad_underscore")

  // Semver
  let semver = "^v?[0-9]+\\.[0-9]+\\.[0-9]+$"
  assert_matches(semver, "1.2.3")
  assert_matches(semver, "v0.10.13")
  assert_not_matches(semver, "1.2")
  assert_not_matches(semver, "v1.2.3-rc1")

  // ISO-8601 date
  let iso_date = "^[0-9]{4}-[0-9]{2}-[0-9]{2}$"
  assert_matches(iso_date, "2026-11-25")
  assert_not_matches(iso_date, "26-11-25")
  assert_not_matches(iso_date, "2026-11-25T00:00:00Z")

  // Hex color
  let hex_color = "^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$"
  assert_matches(hex_color, "#fff")
  assert_matches(hex_color, "#1a2B3c")
  assert_not_matches(hex_color, "#1234")
  assert_not_matches(hex_color, "123456")
  assert_not_matches(hex_color, "#gggggg")

  // Email-like pattern
  let email = "^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}$"
  assert_matches(email, "alice.smith+dev@example.co.uk")
  assert_not_matches(email, "not-an-email")
  assert_not_matches(email, "user@localhost")
  assert_not_matches(email, "@example.com")
}

///|
#derive(Eq, Debug)
struct HolderWithRegex {
  re : @eval.CompiledRegex
}

///|
test "CompiledRegex pattern, Eq, and Debug usability" {
  let r1 = match @eval.compile_regex("^foo[0-9]+$") {
    Ok(r) => r
    Err(e) => fail("unexpected error: " + e)
  }
  let r2 = match @eval.compile_regex("^foo[0-9]+$") {
    Ok(r) => r
    Err(e) => fail("unexpected error: " + e)
  }
  let r3 = match @eval.compile_regex("^bar$") {
    Ok(r) => r
    Err(e) => fail("unexpected error: " + e)
  }
  assert_eq(r1.pattern(), "^foo[0-9]+$")
  assert_true(r1.is_match("foo42"))
  assert_false(r1.is_match("bar42"))
  assert_eq(r1, r2)
  assert_not_eq(r1, r3)

  let h1 : HolderWithRegex = { re: r1, }
  let h2 : HolderWithRegex = { re: r2, }
  assert_eq(h1, h2)
}

///|
test "RegexConstraints unification, contradiction, matching, formatting, and lattice laws" {
  let empty = @eval.RegexConstraints::empty()
  assert_true(empty.is_empty())
  assert_eq(empty.format(), "")
  assert_true(empty.matches("anything") is Ok(_))

  // Validation on construction
  assert_true(@eval.RegexConstraints::from_match("[unclosed") is Err(_))
  assert_true(@eval.RegexConstraints::from_not_match("(unclosed") is Err(_))

  let a = match @eval.RegexConstraints::from_match("^foo") {
    Ok(c) => c
    Err(e) => fail(e)
  }
  let b = match @eval.RegexConstraints::from_match("bar$") {
    Ok(c) => c
    Err(e) => fail(e)
  }
  let c = match @eval.RegexConstraints::from_not_match("bad") {
    Ok(c) => c
    Err(e) => fail(e)
  }
  let not_a = match @eval.RegexConstraints::from_not_match("^foo") {
    Ok(c) => c
    Err(e) => fail(e)
  }

  // Identity
  assert_eq(a.unify(empty), Ok(a))
  assert_eq(empty.unify(a), Ok(a))

  // Idempotence
  assert_eq(a.unify(a), Ok(a))

  // Commutativity
  let ab = a.unify(b)
  let ba = b.unify(a)
  assert_eq(ab, ba)

  // Associativity
  let ab_val = match ab {
    Ok(v) => v
    Err(e) => fail(e)
  }
  let bc_val = match b.unify(c) {
    Ok(v) => v
    Err(e) => fail(e)
  }
  let abc_left = ab_val.unify(c)
  let abc_right = a.unify(bc_val)
  assert_eq(abc_left, abc_right)

  let combined = match abc_left {
    Ok(v) => v
    Err(e) => fail(e)
  }
  assert_false(combined.is_empty())
  assert_eq(combined.positive, ["^foo", "bar$"])
  assert_eq(combined.negative, ["bad"])
  assert_eq(combined.format(), "=~\"^foo\" & =~\"bar$\" & !~\"bad\"")

  // Matching semantics
  assert_true(combined.matches("foo-ok-bar") is Ok(_))
  assert_true(combined.matches("nope-bar") is Err(_))
  assert_true(combined.matches("foo-bad-bar") is Err(_))

  // Contradiction: =~"^foo" & !~"^foo" (commutative even on Err)
  let clash1 = a.unify(not_a)
  let clash2 = not_a.unify(a)
  assert_true(clash1 is Err(_))
  assert_eq(clash1, clash2)

  // Formatting properly escapes backslashes and quotes in CUE strings
  let escaped = match @eval.RegexConstraints::from_match("^v\\.[0-9]+$") {
    Ok(v) => v
    Err(e) => fail(e)
  }
  assert_eq(escaped.format(), "=~\"^v\\\\.[0-9]+$\"")
}

///|
test "invalid regex syntax returns clean Err" {
  // Unbalanced parentheses and brackets
  assert_compile_err("(")
  assert_compile_err(")")
  assert_compile_err("(abc")
  assert_compile_err("abc)")
  assert_compile_err("((a)")
  assert_compile_err("(a))")
  assert_compile_err("[")
  assert_compile_err("[abc")
  assert_compile_err("[]")
  assert_compile_err("[^]")

  // Invalid character class ranges and escapes
  assert_compile_err("[z-a]")
  assert_compile_err("[9-0]")
  assert_compile_err("[a-\\d]")
  assert_compile_err("[\\A]")
  assert_compile_err("[\\b]")
  assert_compile_err("[a-\\")

  // Invalid quantifiers
  assert_compile_err("*")
  assert_compile_err("+")
  assert_compile_err("?")
  assert_compile_err("{2}")
  assert_compile_err("a{5,2}")
  assert_compile_err("a**")
  assert_compile_err("a+*")
  assert_compile_err("a*??")
  assert_compile_err("a{1,2}*")
  assert_compile_err("a{1,2}{3}")
  assert_compile_err("(?i)*")

  // Trailing backslash and invalid escapes
  assert_compile_err("\\")
  assert_compile_err("abc\\")
  assert_compile_err("\\q")
  assert_compile_err("\\1")
  assert_compile_err("\\x")
  assert_compile_err("\\x4")
  assert_compile_err("\\xGG")
  assert_compile_err("\\x{}")
  assert_compile_err("\\x{41")
  assert_compile_err("\\x{110000}")
  assert_compile_err("\\x{D800}")
  assert_compile_err("\\u123")
  assert_compile_err("\\uD800")

  // Invalid inline flags and unsupported group syntax
  assert_compile_err("(?q)")
  assert_compile_err("(?q:a)")
  assert_compile_err("(?)")
  assert_compile_err("(?-)")
  assert_compile_err("(?i-)")
  assert_compile_err("(?--i)")
  assert_compile_err("(?=a)")
  assert_compile_err("(?!a)")
  assert_compile_err("(?i")
}

///|
test "ReDoS immunity and bounded compilation limits" {
  // Classic catastrophic backtracking inputs finish in linear time
  let many_a = repeat_str("a", 120) + "!"
  assert_not_matches("^(a+)+b$", many_a)
  assert_not_matches("^(a|aa)+b$", many_a)
  assert_not_matches("^(a*)*b$", many_a)
  assert_not_matches("^([a-zA-Z]+)*$", many_a)
  assert_not_matches("^(a+){10}b$", many_a)
  assert_matches("^(a+)+b$", repeat_str("a", 120) + "b")

  // Bounded repeat count, state count, nesting depth, pattern length, and compile budget
  assert_compile_err("a{100000}")
  assert_compile_err("a{1,999999999999999999999}")
  assert_compile_err("(a{100}){100}")
  assert_compile_err("((((a{0}){100}){100}){100})")
  assert_compile_err(repeat_str("(", 80) + "a" + repeat_str(")", 80))
  assert_compile_err(repeat_str("a", 4100))

  // Boundary within limit succeeds
  assert_matches("^a{1000}$", repeat_str("a", 1000))
  assert_not_matches("^a{1000}$", repeat_str("a", 999))
}

///|
test "Unicode simple case folding for (?i) literals and character classes" {
  // Latin-1 Supplement
  assert_matches("(?i)^é$", "É")
  assert_matches("(?i)^é$", "é")
  assert_not_matches("(?i)^é$", "e")
  assert_not_matches("(?i)^[^é]$", "É")
  assert_not_matches("(?i)^[^é]$", "é")
  assert_matches("(?i)^[^é]$", "a")
  assert_matches("(?i)^[à-ö]+$", "ÉÀÖ")
  assert_not_matches("(?i)^[à-ö]$", "\u{00D7}") // multiplication sign is not a letter

  // Kelvin sign (U+212A), Long S (U+017F), Angstrom sign (U+212B), Ohm sign (U+2126)
  assert_matches("(?i)^k$", "\u{212A}")
  assert_not_matches("(?i)^[^k]$", "k")
  assert_not_matches("(?i)^[^k]$", "K")
  assert_not_matches("(?i)^[^k]$", "\u{212A}")
  assert_matches("(?i)^[^k]$", "a")
  assert_matches("(?i)^s$", "\u{017F}")
  assert_not_matches("(?i)^[^s]$", "\u{017F}")
  assert_matches("(?i)^å$", "\u{212B}")
  assert_matches("(?i)^å$", "Å")
  assert_matches("(?i)^ω$", "\u{2126}")

  // Greek (including final sigma ς) & Cyrillic & Latin Extended-A
  assert_matches("(?i)^σ$", "Σ")
  assert_matches("(?i)^σ$", "ς")
  assert_matches("(?i)^[α-ω]+$", "ΑΒΓΔΩς")
  assert_matches("(?i)^[а-я]+$", "ПРИВЕТ")
  assert_matches("(?i)^[а-я]+$", "привет")
  assert_matches("(?i)^č$", "Č")
  assert_not_matches("(?i)^[^č]$", "Č")
}

///|
test "character class normalization and per-position caching with large repeated class" {
  // Build a large overlapping character class repeated {0,500} so many states are active at once
  let cls_buf = StringBuilder()
  cls_buf.write_char('[')
  for i in 0..<80 {
    let ch = (0x61 + i % 26).to_char().unwrap()
    cls_buf.write_char(ch)
    if i % 4 == 0 {
      cls_buf.write_string("a-z0-9")
    }
  }
  cls_buf.write_char(']')
  let large_cls = cls_buf.to_string()
  let pat_exact = "^" + large_cls + "{500}$"
  let pat_opt = "^" + large_cls + "{0,500}x$"
  let s500 = repeat_str("a", 500)
  let s499 = repeat_str("a", 499)
  assert_matches(pat_exact, s500)
  assert_not_matches(pat_exact, s499)
  assert_matches(pat_opt, s500 + "x")
  assert_not_matches(pat_opt, repeat_str("a", 600) + "!")
}

///|
test "POSIX character classes and Unicode property escapes" {
  // POSIX classes inside [...]
  assert_matches("^[[:digit:]]+$", "0123456789")
  assert_not_matches("^[[:digit:]]$", "d]")
  assert_not_matches("^[[:digit:]]$", "a")
  assert_matches("^[[:^alpha:]]+$", "123-_!")
  assert_not_matches("^[[:^alpha:]]$", "A")
  assert_not_matches("^[[:^alpha:]]$", "z")
  assert_matches("^[[:alnum:]]+$", "Az09")
  assert_not_matches("^[[:alnum:]]$", "_")
  assert_matches("^[[:word:]]+$", "Az09_")
  assert_matches("^[[:xdigit:]]+$", "09afAF")
  assert_not_matches("^[[:xdigit:]]$", "g")
  assert_matches("^[[:blank:]]+$", " \t")
  assert_not_matches("^[[:blank:]]$", "\n")
  assert_matches("^[[:space:]]+$", " \t\n\r\u{0b}\u{0c}")
  assert_matches("^[[:lower:]]+$", "abc")
  assert_not_matches("^[[:lower:]]$", "A")
  assert_matches("(?i)^[[:lower:]]+$", "AbC")
  assert_matches("^[[:upper:]]+$", "ABC")
  assert_matches("^[[:punct:]]+$", "!@#$%^&*()")
  assert_matches("^[[:cntrl:]]+$", "\u{00}\u{1f}\u{7f}")
  assert_matches("^[[:ascii:]]+$", "Hello 123!\n")
  assert_not_matches("^[[:ascii:]]$", "é")
  assert_matches("^[[:graph:]]+$", "a1!")
  assert_not_matches("^[[:graph:]]$", " ")
  assert_matches("^[[:print:]]+$", "a1! ")
  assert_not_matches("^[[:print:]]$", "\n")
  assert_matches("^[[:digit:]_a-f]+$", "9_f0")

  // Invalid / unclosed POSIX classes must error cleanly
  assert_compile_err("[[:bogus:]]")
  assert_compile_err("[[:^bogus:]]")
  assert_compile_err("[[:digit:]")
  assert_compile_err("[[:digit:")
  assert_compile_err("[a-[:digit:]]")

  // Unicode property escapes outside and inside [...]
  assert_matches("^\\p{Greek}+$", "ΑβγΩ")
  assert_not_matches("^\\p{Greek}$", "a")
  assert_matches("^\\P{Greek}+$", "abc123")
  assert_not_matches("^\\P{Greek}$", "α")
  assert_matches("^\\p{Nd}+$", "09٠٩０９")
  assert_not_matches("^\\p{Nd}$", "a")
  assert_matches("^\\p{Latin}+$", "HelloÉñ")
  assert_not_matches("^\\p{Latin}$", "α")
  assert_matches("^\\p{Cyrillic}+$", "Привет")
  assert_matches("^\\p{Han}+$", "中文汉字")
  assert_matches("^\\p{Lu}+$", "ABCÉΩД")
  assert_not_matches("^\\p{Lu}$", "a")
  assert_matches("^\\p{Ll}+$", "abcéωд")
  assert_not_matches("^\\p{Ll}$", "A")
  assert_matches("^\\p{ASCII}+$", "abc123")
  assert_not_matches("^\\p{ASCII}$", "é")
  assert_matches("^\\pL+$", "HelloαПривет中文")
  assert_matches("^\\PL+$", "123! ")
  assert_matches("^\\pN+$", "123²")
  assert_matches("^\\pP+$", ".,!?;:")
  assert_matches("^\\pS+$", "$+€🚀")
  assert_matches("^\\pZ+$", " \u{00A0}\u{3000}")
  assert_matches("^\\p{C}+$", "\u{00}\u{1F}")
  assert_matches("^[\\p{Greek}\\p{Nd}]+$", "αβ42")
  assert_not_matches("^[\\p{Greek}\\p{Nd}]+$", "αβx")
  assert_matches("^[\\P{ASCII}]+$", "éα中")
  assert_not_matches("^[\\P{ASCII}]$", "a")

  // Unsupported or malformed Unicode property escapes return clean Err
  assert_compile_err("\\p{UnknownProp}")
  assert_compile_err("\\P{UnknownProp}")
  assert_compile_err("\\p{}")
  assert_compile_err("\\p{Greek")
  assert_compile_err("\\p")
  assert_compile_err("\\p1")
  assert_compile_err("[a-\\p{Nd}]")
}

///|
test "negated sub-classes fold before complement under (?i)" {
  // (?i)^[[:^upper:]]$ rejects both 'A' and 'a', accepts '1'
  assert_not_matches("(?i)^[[:^upper:]]$", "A")
  assert_not_matches("(?i)^[[:^upper:]]$", "a")
  assert_matches("(?i)^[[:^upper:]]$", "1")
  // Case-sensitive [[:^upper:]] still accepts 'a' and rejects 'A'
  assert_not_matches("^[[:^upper:]]$", "A")
  assert_matches("^[[:^upper:]]$", "a")

  // (?i)^[[:^lower:]]$ rejects both 'A' and 'a', accepts '1'
  assert_not_matches("(?i)^[[:^lower:]]$", "A")
  assert_not_matches("(?i)^[[:^lower:]]$", "a")
  assert_matches("(?i)^[[:^lower:]]$", "1")

  // (?i)^[\P{Lu}]$ rejects both 'A' and 'a' (and Unicode upper/lower pairs), accepts '1'
  assert_not_matches("(?i)^[\\P{Lu}]$", "A")
  assert_not_matches("(?i)^[\\P{Lu}]$", "a")
  assert_not_matches("(?i)^[\\P{Lu}]$", "Ω")
  assert_not_matches("(?i)^[\\P{Lu}]$", "ω")
  assert_matches("(?i)^[\\P{Lu}]$", "1")
  // Case-sensitive [\P{Lu}] still accepts 'a' and rejects 'A'
  assert_not_matches("^[\\P{Lu}]$", "A")
  assert_matches("^[\\P{Lu}]$", "a")

  // Standalone (?i)^\P{Lu}$ rejects both 'A' and 'a', accepts '1'
  assert_not_matches("(?i)^\\P{Lu}$", "A")
  assert_not_matches("(?i)^\\P{Lu}$", "a")
  assert_not_matches("(?i)^\\P{Lu}$", "Ω")
  assert_not_matches("(?i)^\\P{Lu}$", "ω")
  assert_matches("(?i)^\\P{Lu}$", "1")

  // Outer negation (?i)^[^[:upper:]]$ still rejects 'A' and 'a', accepts '1'
  assert_not_matches("(?i)^[^[:upper:]]$", "A")
  assert_not_matches("(?i)^[^[:upper:]]$", "a")
  assert_matches("(?i)^[^[:upper:]]$", "1")

  // Double negation (?i)^[^[:^upper:]]$ accepts 'A' and 'a', rejects '1'
  assert_matches("(?i)^[^[:^upper:]]$", "A")
  assert_matches("(?i)^[^[:^upper:]]$", "a")
  assert_not_matches("(?i)^[^[:^upper:]]$", "1")

  // Mixed negated sub-class + positive literal inside (?i)[...]
  assert_matches("(?i)^[[:^upper:]A]$", "A")
  assert_matches("(?i)^[[:^upper:]A]$", "a")
  assert_not_matches("(?i)^[[:^upper:]A]$", "B")
  assert_not_matches("(?i)^[[:^upper:]A]$", "b")
  assert_matches("(?i)^[[:^upper:]A]$", "1")

  // Negated shorthand inside (?i)[...] (\W, \D, \S)
  assert_not_matches("(?i)^[\\W]$", "A")
  assert_not_matches("(?i)^[\\W]$", "a")
  assert_not_matches("(?i)^[\\W]$", "\u{212A}") // Kelvin sign folds to 'k'
  assert_matches("(?i)^[\\W]$", "!")
  assert_not_matches("(?i)^[\\D]$", "5")
  assert_matches("(?i)^[\\D]$", "a")
  assert_not_matches("(?i)^[\\S]$", " ")
  assert_matches("(?i)^[\\S]$", "a")
}

///|
test "standalone and bracketed shorthands agree under (?i) while \\b/\\B stay ASCII" {
  let kelvin = "\u{212A}" // U+212A KELVIN SIGN -> folds to 'k'
  let long_s = "\u{017F}" // U+017F LATIN SMALL LETTER LONG S -> folds to 's'

  // (?i) standalone \W agrees with (?i)[\W]: false on Kelvin and Long S, true on non-word
  assert_not_matches("(?i)^\\W$", kelvin)
  assert_not_matches("(?i)^[\\W]$", kelvin)
  assert_not_matches("(?i)^\\W$", long_s)
  assert_not_matches("(?i)^[\\W]$", long_s)
  assert_not_matches("(?i)^\\W$", "A")
  assert_not_matches("(?i)^\\W$", "a")
  assert_matches("(?i)^\\W$", "!")
  assert_matches("(?i)^[\\W]$", "!")

  // (?i) standalone \w agrees with (?i)[\w]: true on Kelvin and Long S, false on non-word
  assert_matches("(?i)^\\w$", kelvin)
  assert_matches("(?i)^[\\w]$", kelvin)
  assert_matches("(?i)^\\w$", long_s)
  assert_matches("(?i)^[\\w]$", long_s)
  assert_matches("(?i)^\\w$", "A")
  assert_matches("(?i)^\\w$", "a")
  assert_not_matches("(?i)^\\w$", "!")
  assert_not_matches("(?i)^[\\w]$", "!")

  // Case-sensitive \w / \W remain strictly ASCII
  assert_matches("^\\W$", kelvin)
  assert_matches("^[\\W]$", kelvin)
  assert_not_matches("^\\w$", kelvin)
  assert_not_matches("^[\\w]$", kelvin)
  assert_matches("^\\W$", long_s)
  assert_not_matches("^\\w$", long_s)

  // Scoped flag toggling for standalone shorthands
  assert_matches("^(?i:\\w)(?-i:\\W)$", kelvin + kelvin)
  assert_not_matches("(?i)^(?-i:\\w)$", kelvin)
  assert_matches("(?i)^(?-i:\\W)$", kelvin)

  // \d, \D, \s, \S remain consistent between standalone and bracketed forms under (?i)
  assert_matches("(?i)^\\d$", "5")
  assert_matches("(?i)^[\\d]$", "5")
  assert_not_matches("(?i)^\\d$", kelvin)
  assert_not_matches("(?i)^[\\d]$", kelvin)
  assert_not_matches("(?i)^\\D$", "5")
  assert_not_matches("(?i)^[\\D]$", "5")
  assert_matches("(?i)^\\D$", kelvin)
  assert_matches("(?i)^[\\D]$", kelvin)
  assert_matches("(?i)^\\s$", " ")
  assert_matches("(?i)^[\\s]$", " ")
  assert_not_matches("(?i)^\\s$", kelvin)
  assert_not_matches("(?i)^[\\s]$", kelvin)
  assert_not_matches("(?i)^\\S$", " ")
  assert_not_matches("(?i)^[\\S]$", " ")
  assert_matches("(?i)^\\S$", kelvin)
  assert_matches("(?i)^[\\S]$", kelvin)

  // \b / \B retain RE2 ASCII word-boundary semantics even under (?i)
  assert_matches("(?i)\\bcat\\b", "CAT")
  assert_not_matches("(?i)\\b" + kelvin + "\\b", kelvin)
  assert_matches("(?i)\\B" + kelvin + "\\B", kelvin)
  assert_matches("(?i)^a\\b" + kelvin + "$", "a" + kelvin)
  assert_not_matches("(?i)^a\\B" + kelvin + "$", "a" + kelvin)
  assert_not_matches("(?i)\\b" + long_s + "\\b", long_s)
  assert_matches("(?i)^a\\b" + long_s + "$", "a" + long_s)
}

///|
test "regex_find: greedy vs lazy quantifiers and leftmost-first alternation" {
  // Greedy vs lazy +
  assert_eq(@eval.regex_find("a+", "baaaac"), Ok(Some("aaaa")))
  assert_eq(@eval.regex_find("a+?", "baaaac"), Ok(Some("a")))
  assert_eq(@eval.regex_find("a+?b", "aaab"), Ok(Some("aaab")))
  assert_eq(@eval.regex_find("<.+>", "<a><b>"), Ok(Some("<a><b>")))
  assert_eq(@eval.regex_find("<.+?>", "<a><b>"), Ok(Some("<a>")))

  // Greedy vs lazy *
  assert_eq(@eval.regex_find("a*", "aaa"), Ok(Some("aaa")))
  assert_eq(@eval.regex_find("a*?", "aaa"), Ok(Some("")))
  assert_eq(@eval.regex_find("a*", "bbb"), Ok(Some("")))
  assert_eq(@eval.regex_find("a*", "baaa"), Ok(Some("")))

  // Greedy vs lazy ? and counted {m,n}
  assert_eq(@eval.regex_find("a?", "aa"), Ok(Some("a")))
  assert_eq(@eval.regex_find("a??", "aa"), Ok(Some("")))
  assert_eq(@eval.regex_find("a{1,3}", "aaaa"), Ok(Some("aaa")))
  assert_eq(@eval.regex_find("a{1,3}?", "aaaa"), Ok(Some("a")))
  assert_eq(@eval.regex_find("a{1,3}?b", "aaab"), Ok(Some("aaab")))
  assert_eq(@eval.regex_find("a{2,4}?", "aaaa"), Ok(Some("aa")))

  // RE2 leftmost-first alternation
  assert_eq(@eval.regex_find("a|ab", "ab"), Ok(Some("a")))
  assert_eq(@eval.regex_find("ab|a", "ab"), Ok(Some("ab")))
  assert_eq(@eval.regex_find("foo|foobar", "xxfoobar"), Ok(Some("foo")))
  assert_eq(@eval.regex_find("foobar|foo", "xxfoobar"), Ok(Some("foobar")))
  assert_eq(@eval.regex_find("(?:a|)b", "ab"), Ok(Some("ab")))
}

///|
test "regex_find: empty match vs no match, anchors, Unicode, and ReDoS" {
  // Distinguish None (no match) from Some("") (empty match)
  assert_eq(@eval.regex_find("z+", "abc"), Ok(None))
  assert_eq(@eval.regex_find("z*", "abc"), Ok(Some("")))
  assert_eq(@eval.regex_find("^$", ""), Ok(Some("")))
  assert_eq(@eval.regex_find("^$", "a"), Ok(None))

  // Anchors ^, $, \b
  assert_eq(@eval.regex_find("^abc", "abcdef"), Ok(Some("abc")))
  assert_eq(@eval.regex_find("^abc", "xabc"), Ok(None))
  assert_eq(@eval.regex_find("def$", "abcdef"), Ok(Some("def")))
  assert_eq(@eval.regex_find("$", "abc"), Ok(Some("")))
  assert_eq(
    @eval.regex_find("\\bcat\\b", "a catalog of cat naps"),
    Ok(Some("cat")),
  )

  // Unicode multi-byte scalar slicing
  assert_eq(@eval.regex_find("世+", "你好世界世世!"), Ok(Some("世")))
  assert_eq(@eval.regex_find("[α-ω]+", "123αβγ456"), Ok(Some("αβγ")))
  assert_eq(@eval.regex_find("🚀+?", "hi 🚀🚀🚀!"), Ok(Some("🚀")))

  // ReDoS linear-time resistance
  let many_a = String::make(30, 'a')
  assert_eq(@eval.regex_find("(a+)+b", many_a), Ok(None))
  assert_eq(@eval.regex_find("(a+)+b", many_a + "b"), Ok(Some(many_a + "b")))

  // Invalid syntax returns Err
  match @eval.regex_find("[unterminated", "abc") {
    Err(_) => ()
    Ok(_) => fail("expected compile error")
  }
}

///|
test "regex_find: nullable repeat leftmost-first RE2 priority" {
  assert_eq(@eval.regex_find("(a??)*", "a"), Ok(Some("")))
  assert_eq(@eval.regex_find("(a?)*", "a"), Ok(Some("a")))
  assert_eq(@eval.regex_find("(a?)*?", "a"), Ok(Some("")))
  assert_eq(@eval.regex_find("(a??)+", "a"), Ok(Some("")))
  assert_eq(@eval.regex_find("(a??){2,}", "a"), Ok(Some("")))
  assert_eq(@eval.regex_find("(a??)*b", "ab"), Ok(Some("ab")))
}

///|
test "regex_*_with_budget: enforces eval steps, output bytes, and syntax errors" {
  let normal = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_eq(@eval.regex_match_with_budget("a+b", "aaab", normal), Ok(true))
  assert_eq(
    @eval.regex_find_with_budget("a+b", "xxaaabyy", normal),
    Ok(Some("aaab")),
  )
  assert_eq(@eval.regex_find_with_budget("z+", "abc", normal), Ok(None))

  // Invalid regex syntax returns RegexConflict
  match @eval.compile_regex_with_budget("[unterminated", normal) {
    Err(err) => assert_eq(err.kind, RegexConflict)
    Ok(_) => fail("expected RegexConflict on invalid regex")
  }

  // Tiny step budget fails during compile / match / find with ResourceLimit
  let tight_compile = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  })
  match
    @eval.regex_match_with_budget("(a|b)+c+d+", "aaabbbcccddd", tight_compile) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on tight step budget")
  }
  let re = @eval.compile_regex_with_budget("a+b", normal).unwrap()
  let tight_exec = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 3,
  })
  match re.is_match_with_budget("aaaaaaaaaab", tight_exec) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on is_match_with_budget")
  }
  let tight_find = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 3,
  })
  match re.find_with_budget("aaaaaaaaaab", tight_find) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on find_with_budget")
  }

  // Output byte limit checks UTF-8 byte length (e.g. 'é' is 2 UTF-8 bytes)
  let tiny_out = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1,
  })
  match @eval.regex_find_with_budget("é", "é", tiny_out) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for 2-byte UTF-8 match under limit 1")
  }
  let ok_out = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 2,
  })
  assert_eq(@eval.regex_find_with_budget("é", "é", ok_out), Ok(Some("é")))
}

///|
test "non-nullable star keeps single Split (4096 states exact) and incremental scan enforces budget" {
  // Exact 4096-state boundary: 4000 'a' + 91 'b' + 1 Match('c') + 1 Split + 2 top-level Save + 1 Accept = 4096
  let pat_4096 = "a{1000}a{1000}a{1000}a{1000}b{91}c*"
  match @eval.compile_regex(pat_4096) {
    Ok(re) => {
      assert_true(
        re.is_match(repeat_str("a", 4000) + repeat_str("b", 91) + "ccc"),
      )
      assert_true(re.is_match(repeat_str("a", 4000) + repeat_str("b", 91)))
      assert_false(re.is_match(repeat_str("a", 4000) + repeat_str("b", 90)))
    }
    Err(e) => fail("expected 4096-state pattern to compile, got: \{e}")
  }
  // 4097 states exceeds MAX_NFA_STATES (4096)
  assert_compile_err("a{1000}a{1000}a{1000}a{1000}b{92}c*")
  // Nullable star still uses (inner+)? construction for RE2 leftmost-first semantics
  assert_eq(@eval.regex_find("(a??)*", "a"), Ok(Some("")))

  // Huge pattern (>4096 chars) with tiny step budget fails immediately with ResourceLimit
  let huge_pat = repeat_str("a", 20000)
  let tiny_pat_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 5,
  })
  match @eval.compile_regex_with_budget(huge_pat, tiny_pat_budget) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit scanning huge pattern")
  }
  // Huge pattern (>4096 chars) with ample step budget fails with RegexConflict
  let normal_budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  match @eval.compile_regex_with_budget(huge_pat, normal_budget) {
    Err(err) => assert_eq(err.kind, RegexConflict)
    Ok(_) => fail("expected RegexConflict for pattern > 4096 chars")
  }

  // Huge input with tiny step budget fails immediately with ResourceLimit in is_match & find
  let re = @eval.compile_regex_with_budget("z", normal_budget).unwrap()
  let huge_input = repeat_str("a", 20000)
  let tiny_match_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 5,
  })
  match re.is_match_with_budget(huge_input, tiny_match_budget) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit scanning huge input in is_match")
  }
  let tiny_find_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 5,
  })
  match re.find_with_budget(huge_input, tiny_find_budget) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit scanning huge input in find")
  }
}

///|
test "UCD 16.0.0 full Simple Case Folding (C + S only, BMP and SMP)" {
  // Armenian (BMP): U+0531 <-> U+0561
  assert_matches("(?i)^Ա$", "ա")
  assert_matches("(?i)^ա$", "Ա")
  assert_matches("(?i)^[Ա-Ֆ]+$", "աբգդե")

  // Deseret (SMP): U+10400 <-> U+10428
  assert_matches("(?i)^\\u{10400}$", "\u{10428}")
  assert_matches("(?i)^\\u{10428}$", "\u{10400}")
  assert_matches("(?i)^[\\u{10400}-\\u{10427}]+$", "\u{10428}\u{1044F}")

  // Additional BMP & SMP scripts: Georgian Mtavruli, Cherokee, Osage, Warang Citi, Medefaidrin, Adlam
  assert_matches("(?i)^\\u{1C90}$", "\u{10D0}")
  assert_matches("(?i)^\\u{13A0}$", "\u{AB70}")
  assert_matches("(?i)^\\u{104B0}$", "\u{104D8}")
  assert_matches("(?i)^\\u{118A0}$", "\u{118C0}")
  assert_matches("(?i)^\\u{16E40}$", "\u{16E60}")
  assert_matches("(?i)^\\u{1E900}$", "\u{1E922}")

  // Sharp S: U+00DF <-> U+1E9E (status S), NEVER expands to "ss" (status F excluded)
  assert_matches("(?i)^ß$", "\u{1E9E}")
  assert_matches("(?i)^\\u{1E9E}$", "ß")
  assert_not_matches("(?i)^ß$", "ss")
  assert_not_matches("(?i)^ß$", "SS")

  // Multi-member equivalence classes: K/k/K, S/s/ſ, Σ/σ/ς, Μ/μ/µ
  assert_matches("(?i)^k$", "\u{212A}")
  assert_matches("(?i)^K$", "\u{212A}")
  assert_matches("(?i)^s$", "\u{017F}")
  assert_matches("(?i)^S$", "\u{017F}")
  assert_matches("(?i)^σ$", "ς")
  assert_matches("(?i)^σ$", "Σ")
  assert_matches("(?i)^ς$", "Σ")
  assert_matches("(?i)^μ$", "\u{00B5}")
  assert_matches("(?i)^Μ$", "\u{00B5}")

  // Turkic status T mappings excluded (U+0049 'I' does not fold to U+0131 'ı')
  assert_not_matches("(?i)^I$", "\u{0131}")
  assert_not_matches("(?i)^i$", "\u{0130}")
}

///|
test "Unicode property inner negation \\p{^Name} and \\P{^Name}" {
  // Case-sensitive standalone and bracketed equivalence:
  // \p{^Lu} == \P{Lu}, \P{^Lu} == \p{Lu}
  assert_not_matches("^\\p{^Lu}$", "A")
  assert_matches("^\\p{^Lu}$", "a")
  assert_matches("^\\p{^Lu}$", "1")
  assert_not_matches("^[\\p{^Lu}]$", "A")
  assert_matches("^[\\p{^Lu}]$", "a")
  assert_matches("^[\\p{^Lu}]$", "1")

  assert_matches("^\\P{^Lu}$", "A")
  assert_not_matches("^\\P{^Lu}$", "a")
  assert_not_matches("^\\P{^Lu}$", "1")
  assert_matches("^[\\P{^Lu}]$", "A")
  assert_not_matches("^[\\P{^Lu}]$", "a")
  assert_not_matches("^[\\P{^Lu}]$", "1")

  // Case-insensitive (?i) RE2 semantics: complement(fold(pos))
  // Both (?i)\P{Lu} and (?i)\p{^Lu} reject BOTH 'A' and 'a' (and 'Ω'/'ω'), accept '1'
  assert_not_matches("(?i)^\\p{^Lu}$", "A")
  assert_not_matches("(?i)^\\p{^Lu}$", "a")
  assert_not_matches("(?i)^\\p{^Lu}$", "Ω")
  assert_not_matches("(?i)^\\p{^Lu}$", "ω")
  assert_matches("(?i)^\\p{^Lu}$", "1")
  assert_not_matches("(?i)^[\\p{^Lu}]$", "A")
  assert_not_matches("(?i)^[\\p{^Lu}]$", "a")
  assert_not_matches("(?i)^[\\p{^Lu}]$", "Ω")
  assert_not_matches("(?i)^[\\p{^Lu}]$", "ω")
  assert_matches("(?i)^[\\p{^Lu}]$", "1")

  // Double negation (?i)\P{^Lu} == (?i)\p{Lu}: accepts BOTH 'A' and 'a', rejects '1'
  assert_matches("(?i)^\\P{^Lu}$", "A")
  assert_matches("(?i)^\\P{^Lu}$", "a")
  assert_not_matches("(?i)^\\P{^Lu}$", "1")
  assert_matches("(?i)^[\\P{^Lu}]$", "A")
  assert_matches("(?i)^[\\P{^Lu}]$", "a")
  assert_not_matches("(?i)^[\\P{^Lu}]$", "1")

  // Scripts with inner negation
  assert_not_matches("^\\p{^Greek}$", "α")
  assert_matches("^\\p{^Greek}$", "a")
  assert_matches("^\\P{^Greek}$", "α")
  assert_not_matches("^\\P{^Greek}$", "a")

  // Invalid inner negation syntax rejected cleanly
  assert_compile_err("\\p{^}")
  assert_compile_err("\\P{^}")
  assert_compile_err("[\\p{^}]")
  assert_compile_err("[\\P{^}]")
  assert_compile_err("\\p{^^Lu}")
  assert_compile_err("\\p{^UnknownProp}")
  assert_compile_err("\\p^")
}

///|
test "UCD 16.0.0 full General Categories and Scripts" {
  // All General Category subcategories + Any
  assert_matches("^\\p{Lu}$", "A")
  assert_matches("^\\p{Ll}$", "a")
  assert_matches("^\\p{Lt}$", "\u{01C5}") // LATIN CAPITAL LETTER D WITH SMALL LETTER Z WITH CARON
  assert_matches("^\\p{Lm}$", "\u{02B0}") // MODIFIER LETTER SMALL H
  assert_matches("^\\p{Lo}$", "中")
  assert_matches("^\\p{Mn}$", "\u{0301}") // COMBINING ACUTE ACCENT
  assert_matches("^\\p{Mc}$", "\u{0903}") // DEVANAGARI SIGN VISARGA
  assert_matches("^\\p{Me}$", "\u{20DD}") // COMBINING ENCLOSING CIRCLE
  assert_matches("^\\p{M}+$", "\u{0301}\u{0903}\u{20DD}")
  assert_matches("^\\p{Nd}$", "7")
  assert_matches("^\\p{Nl}$", "\u{2160}") // ROMAN NUMERAL ONE
  assert_matches("^\\p{No}$", "²")
  assert_matches("^\\p{Pc}$", "_")
  assert_matches("^\\p{Pd}$", "—")
  assert_matches("^\\p{Ps}$", "(")
  assert_matches("^\\p{Pe}$", ")")
  assert_matches("^\\p{Pi}$", "«")
  assert_matches("^\\p{Pf}$", "»")
  assert_matches("^\\p{Po}$", "!")
  assert_matches("^\\p{Sm}$", "+")
  assert_matches("^\\p{Sc}$", "€")
  assert_matches("^\\p{Sk}$", "^")
  assert_matches("^\\p{So}$", "🚀")
  assert_matches("^\\p{Zs}$", "\u{00A0}")
  assert_matches("^\\p{Zl}$", "\u{2028}")
  assert_matches("^\\p{Zp}$", "\u{2029}")
  assert_matches("^\\p{Cc}$", "\u{00}")
  assert_matches("^\\p{Cf}$", "\u{200D}")
  assert_matches("^\\p{Co}$", "\u{E000}")
  assert_matches("^\\p{Cn}$", "\u{0378}") // Unassigned in Unicode 16.0.0
  assert_not_matches("^\\p{Cn}$", "A")
  assert_matches("^\\p{C}$", "\u{0378}")
  // Cs compiles cleanly (RE2 syntax acceptance), never matches scalar Char
  assert_not_matches("^\\p{Cs}$", "a")
  assert_matches("^\\P{Cs}$", "a")
  assert_matches("^\\P{Cs}$", "🚀")
  // Any matches full Unicode scalar range
  assert_matches("^\\p{Any}+$", "Aé中🚀\u{10FFFF}")

  // Diverse UCD 16.0.0 Scripts (BMP + SMP)
  assert_matches("^\\p{Deseret}+$", "\u{10400}\u{10428}")
  assert_not_matches("^\\p{Deseret}$", "A")
  assert_matches("^\\p{Adlam}+$", "\u{1E900}\u{1E922}")
  assert_matches("^\\p{Hiragana}+$", "あいう")
  assert_not_matches("^\\p{Hiragana}$", "ア")
  assert_matches("^\\p{Katakana}+$", "アイウ")
  assert_matches("^\\p{Hangul}+$", "한글")
  assert_matches("^\\p{Arabic}+$", "العربية")
  assert_matches("^\\p{Hebrew}+$", "עברית")
  assert_matches("^\\p{Devanagari}+$", "हिन्दी")
  assert_matches("^\\p{Armenian}+$", "Աբգ")
  assert_matches("^\\p{Georgian}+$", "ქართული")
  assert_matches("^\\p{Thai}+$", "ไทย")
  assert_matches("^\\p{Common}+$", "09! ")
  assert_matches("^\\p{Inherited}+$", "\u{0301}")
  // Unknown (Zzzz) script matches unassigned U+0378 and rejects assigned 'a'
  assert_matches("^\\p{Unknown}$", "\u{0378}")
  assert_not_matches("^\\p{Unknown}$", "a")
  assert_not_matches("^\\P{Unknown}$", "\u{0378}")
  assert_matches("^\\P{Unknown}$", "a")
}

///|
test "fast giant-range (?i) folding and compile budget guardrails for Unicode classes" {
  // (?i)[\x00-\x{10FFFF}] and (?i)\p{Any} compile via O(active_entries) two-pointer merge
  assert_matches("(?i)^[\\x00-\\x{10FFFF}]+$", "Aa\u{10400}🚀")
  assert_matches("(?i)^\\p{Any}+$", "Aa\u{10400}🚀")

  // Repeated huge Unicode property references cannot bypass MAX_COMPILE_OPS
  let repeated_l = "[" + repeat_str("\\p{L}", 30) + "]"
  assert_compile_err(repeated_l)
  let repeated_any_ci = "(?i)[" + repeat_str("\\p{Any}", 15) + "]"
  assert_compile_err(repeated_any_ci)

  // Tight EvalBudget fails cleanly with ResourceLimit when expanding large Unicode properties
  let tight_l = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 200,
  })
  match @eval.compile_regex_with_budget("[\\p{L}]", tight_l) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) =>
      fail("expected ResourceLimit expanding [\\p{L}] under tight budget")
  }
  let tight_any = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 200,
  })
  match @eval.compile_regex_with_budget("(?i)[\\p{Any}]", tight_any) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) =>
      fail("expected ResourceLimit folding (?i)[\\p{Any}] under tight budget")
  }
}

///|
test "RE2 ungreedy flag (?U), (?-U), (?U:...), and combined flags" {
  // Polarity flipping on +, +?, *, *?, ?, ??, {m,n}, {m,n}?
  assert_eq(@eval.regex_find("(?U)a+", "aaa"), Ok(Some("a")))
  assert_eq(@eval.regex_find("(?U)a+?", "aaa"), Ok(Some("aaa")))
  assert_eq(@eval.regex_find("(?U)a*", "aaa"), Ok(Some("")))
  assert_eq(@eval.regex_find("(?U)a*?", "aaa"), Ok(Some("aaa")))
  assert_eq(@eval.regex_find("(?U)a?", "aaa"), Ok(Some("")))
  assert_eq(@eval.regex_find("(?U)a??", "aaa"), Ok(Some("a")))
  assert_eq(@eval.regex_find("(?U)a{2,4}", "aaaaa"), Ok(Some("aa")))
  assert_eq(@eval.regex_find("(?U)a{2,4}?", "aaaaa"), Ok(Some("aaaa")))

  // Lazy vs greedy interaction with trailing atoms and (?-U) toggle
  assert_eq(@eval.regex_find("(?U:a+)b", "aaab"), Ok(Some("aaab")))
  assert_eq(@eval.regex_find("(?U)a.*b", "axbxb"), Ok(Some("axb")))
  assert_eq(
    @eval.regex_find("(?U)a.*b(?-U)c.*", "axbxbcppp"),
    Ok(Some("axbxbcppp")),
  )
  assert_eq(@eval.regex_find("(?U-U)a+", "aaa"), Ok(Some("aaa")))
  assert_eq(@eval.regex_find("((?U)a+)b+", "aaabbb"), Ok(Some("aaabbb")))
  assert_eq(@eval.regex_find("(?U)(a??)*", "a"), Ok(Some("")))
  assert_eq(@eval.regex_find("(?U)(a??)+", "a"), Ok(Some("a")))

  // Combined flags (?iU-ms:...)
  assert_eq(@eval.regex_find("(?iU-ms:^a+)", "AA\naa"), Ok(Some("A")))
  assert_eq(@eval.regex_find("(?ms)(?iU-ms:^a.*b$)", "A\nB"), Ok(None))

  // =~ matching with (?U) and (?i)/(?-i)
  assert_matches("^(?U:a+)(b+)$", "aabb")
  assert_matches("(?i)a(?-i)b", "Ab")
  assert_not_matches("(?i)a(?-i)b", "AB")
  assert_not_matches("(?i)a(?-i)b", "A")

  // Invalid / unsupported flags & PCRE-only features remain fail-closed
  assert_compile_err("(?U-)")
  assert_compile_err("(?--U)")
  assert_compile_err("(?u)a")
  assert_compile_err("(a)\\1")
  assert_compile_err("(?=a)a")
  assert_compile_err("(?!b)a")
}

///|
fn slice_runes(input : String, span : (Int32, Int32)?) -> String? {
  match span {
    None => None
    Some((s, e)) => {
      let chars = input.to_array()
      let buf = StringBuilder()
      for i in s..<e {
        buf.write_char(chars[i])
      }
      Some(buf.to_string())
    }
  }
}

///|
fn find_submatch_strs(
  pattern : String,
  input : String,
) -> Result[Array[String?]?, @eval.CueError] {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  match @eval.compile_regex_with_budget(pattern, budget) {
    Err(e) => Err(e)
    Ok(re) =>
      match re.find_submatch_indices_with_budget(input, budget) {
        Err(e) => Err(e)
        Ok(None) => Ok(None)
        Ok(Some(spans)) =>
          Ok(Some(spans.map(fn(sp) { slice_runes(input, sp) })))
      }
  }
}

///|
fn find_all_submatch_strs(
  pattern : String,
  input : String,
  n : Int32,
) -> Result[Array[Array[String?]], @eval.CueError] {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  match @eval.compile_regex_with_budget(pattern, budget) {
    Err(e) => Err(e)
    Ok(re) =>
      match re.find_all_submatch_indices_with_budget(input, n, budget) {
        Err(e) => Err(e)
        Ok(matches) =>
          Ok(matches.map(fn(m) { m.map(fn(sp) { slice_runes(input, sp) }) }))
      }
  }
}

///|
test "PikeVM capturing groups, named groups, group_names, and flag scoping" {
  let re = @eval.compile_regex("(?P<year>\\d{4})-(?P<month>\\d{2})-(\\d{2})").unwrap()
  assert_eq(re.group_names(), [None, Some("year"), Some("month"), None])

  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_eq(
    re.find_submatch_indices_with_budget("date: 2026-12-07!", budget),
    Ok(Some([Some((6, 16)), Some((6, 10)), Some((11, 13)), Some((14, 16))])),
  )
  assert_eq(
    re.find_submatch_indices_with_budget("no date here", budget),
    Ok(None),
  )

  // Non-capturing (?:...) and flag groups (?i:...) / (?m) allocate no group IDs
  let re_nc = @eval.compile_regex("(?:a)(?i:b)(?m)(c)(?P<last>d)").unwrap()
  assert_eq(re_nc.group_names(), [None, None, Some("last")])
  assert_eq(
    re_nc.find_submatch_indices_with_budget("aBcd", budget),
    Ok(Some([Some((0, 4)), Some((2, 3)), Some((3, 4))])),
  )

  // Nested groups get sequential 1-based outer-before-inner IDs
  let re_nested = @eval.compile_regex("(?P<outer>(a)(?P<inner>b))").unwrap()
  assert_eq(re_nested.group_names(), [None, Some("outer"), None, Some("inner")])
  assert_eq(
    re_nested.find_submatch_indices_with_budget("xxabyy", budget),
    Ok(Some([Some((2, 4)), Some((2, 4)), Some((2, 3)), Some((3, 4))])),
  )

  // Flags inside (?P<name>...) are scoped and restored on ')'
  assert_eq(
    find_submatch_strs("(?P<g>(?i)a)b", "Ab"),
    Ok(Some([Some("Ab"), Some("A")])),
  )
  assert_eq(find_submatch_strs("(?P<g>(?i)a)b", "AB"), Ok(None))
  assert_eq(
    find_submatch_strs("(?P<g>(?U)a+)a+", "aaa"),
    Ok(Some([Some("aaa"), Some("a")])),
  )

  // Digits allowed in named capture group names per RE2
  let re_digit_name = @eval.compile_regex("(?P<_1a>x+)").unwrap()
  assert_eq(re_digit_name.group_names(), [None, Some("_1a")])
  assert_eq(
    re_digit_name.find_submatch_indices_with_budget("xxx", budget),
    Ok(Some([Some((0, 3)), Some((0, 3))])),
  )
}

///|
test "PikeVM leftmost-first priority, optional/repeated groups, and Unicode rune indices" {
  // Unmatched optional group vs matched empty group
  assert_eq(
    find_submatch_strs("(a)|(b)", "b"),
    Ok(Some([Some("b"), None, Some("b")])),
  )
  assert_eq(
    find_submatch_strs("(?P<first>a)(?P<second>b)?", "a"),
    Ok(Some([Some("a"), Some("a"), None])),
  )
  assert_eq(
    find_submatch_strs("(a?)(b)?", ""),
    Ok(Some([Some(""), Some(""), None])),
  )

  // Leftmost-first alternation and (?U) ungreedy capture splits
  assert_eq(
    find_submatch_strs("(a|ab)(b|)", "ab"),
    Ok(Some([Some("ab"), Some("a"), Some("b")])),
  )
  assert_eq(
    find_submatch_strs("(ab|a)(b|)", "ab"),
    Ok(Some([Some("ab"), Some("ab"), Some("")])),
  )
  assert_eq(
    find_submatch_strs("(a+)(a+)", "aaa"),
    Ok(Some([Some("aaa"), Some("aa"), Some("a")])),
  )
  assert_eq(
    find_submatch_strs("(?U)(a+)(a+)", "aaa"),
    Ok(Some([Some("aa"), Some("a"), Some("a")])),
  )
  assert_eq(
    find_submatch_strs("(?U)(a*)(a*)", "aa"),
    Ok(Some([Some(""), Some(""), Some("")])),
  )

  // Repeated groups: outer keeps last iteration, inner retains earlier iteration
  assert_eq(find_submatch_strs("(a)*", "aba"), Ok(Some([Some("a"), Some("a")])))
  assert_eq(find_submatch_strs("(a)*", "ba"), Ok(Some([Some(""), None])))
  assert_eq(
    find_submatch_strs("((a)|b)*", "ab"),
    Ok(Some([Some("ab"), Some("b"), Some("a")])),
  )
  assert_eq(
    find_submatch_strs("((a)?(b)?)*", "ba"),
    Ok(Some([Some("ba"), Some("a"), Some("a"), Some("b")])),
  )
  assert_eq(find_submatch_strs("(a??)*", "a"), Ok(Some([Some(""), Some("")])))
  assert_eq(find_submatch_strs("(a?)*", "a"), Ok(Some([Some("a"), Some("a")])))

  // Unicode multi-byte / astral scalar rune indices (not UTF-8 bytes or UTF-16 units)
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let re_uni = @eval.compile_regex("🚀(?P<mid>[α-ω]+)世").unwrap()
  assert_eq(
    re_uni.find_submatch_indices_with_budget("hi 🚀αβγ世界", budget),
    Ok(Some([Some((3, 8)), Some((4, 7))])),
  )
}

///|
test "PikeVM find_all_submatch_indices_with_budget matches Go RE2 allMatches" {
  // n == 0 returns Ok([])
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let re_a_star = @eval.compile_regex("a*").unwrap()
  assert_eq(
    re_a_star.find_all_submatch_indices_with_budget("bab", 0, budget),
    Ok([]),
  )

  // "a*" on "bab": ["", "a", ""] (empty match at 2 skipped immediately after non-empty [1,2], empty at 3 accepted)
  assert_eq(
    find_all_submatch_strs("a*", "bab", -1),
    Ok([[Some("")], [Some("a")], [Some("")]]),
  )
  assert_eq(
    find_all_submatch_strs("a*", "bab", 2),
    Ok([[Some("")], [Some("a")]]),
  )
  assert_eq(
    find_all_submatch_strs("a*", "ab", 2),
    Ok([[Some("a")], [Some("")]]),
  )
  assert_eq(
    find_all_submatch_strs("a*?", "bab", -1),
    Ok([[Some("")], [Some("")], [Some("")], [Some("")]]),
  )
  assert_eq(
    find_all_submatch_strs("a*|b", "ab", -1),
    Ok([[Some("a")], [Some("")]]),
  )

  // Full-input anchors across iterations (^, $, (?m)^, \b)
  assert_eq(find_all_submatch_strs("^a?", "aba", -1), Ok([[Some("a")]]))
  assert_eq(find_all_submatch_strs("^a?", "ba", -1), Ok([[Some("")]]))
  assert_eq(
    find_all_submatch_strs("\\b\\w*", "ab cd", -1),
    Ok([[Some("ab")], [Some("cd")]]),
  )
  assert_eq(find_all_submatch_strs("\\b\\w*", " a ", -1), Ok([[Some("a")]]))
  assert_eq(
    find_all_submatch_strs("(?m)^", "a\nb\n", -1),
    Ok([[Some("")], [Some("")], [Some("")]]),
  )
  assert_eq(
    find_all_submatch_strs("(?m)$", "a\nb", -1),
    Ok([[Some("")], [Some("")]]),
  )

  // Named and positional submatches across multiple matches
  assert_eq(
    find_all_submatch_strs("(?P<k>\\w+)=(\\d+)", "a=1, b=22", -1),
    Ok([
      [Some("a=1"), Some("a"), Some("1")],
      [Some("b=22"), Some("b"), Some("22")],
    ]),
  )
  assert_eq(find_all_submatch_strs("z+", "abc", -1), Ok([]))
}

///|
test "PikeVM validation, MAX_CAPTURE_GROUPS, ReDoS immunity, and EvalBudget enforcement" {
  // Invalid named capture groups
  assert_eq(@eval.compile_regex("(?P<>a)"), Err("invalid named capture group"))
  assert_eq(
    @eval.compile_regex("(?P<a-b>a)"),
    Err("invalid named capture group"),
  )
  assert_eq(
    @eval.compile_regex("(?P<a b>a)"),
    Err("invalid named capture group"),
  )
  assert_eq(
    @eval.compile_regex("(?P<é>a)"),
    Err("invalid named capture group"),
  )
  assert_eq(@eval.compile_regex("(?P<abc"), Err("invalid named capture group"))
  assert_eq(@eval.compile_regex("(?P=a)"), Err("invalid named capture group"))
  assert_eq(@eval.compile_regex("(?P)"), Err("invalid named capture group"))

  // MAX_CAPTURE_GROUPS = 64 boundary
  let ok_64 = repeat_str("(a)", 64)
  let re_64 = @eval.compile_regex(ok_64).unwrap()
  assert_eq(re_64.group_names().length(), 65)
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let res_64 = re_64
    .find_submatch_indices_with_budget(repeat_str("a", 64), budget)
    .unwrap()
    .unwrap()
  assert_eq(res_64.length(), 65)
  assert_eq(res_64[0], Some((0, 64)))
  assert_eq(res_64[64], Some((63, 64)))
  assert_compile_err(repeat_str("(a)", 65))

  // Linear-time ReDoS immunity with captures
  let re_redos = @eval.compile_regex("^(a+)+b$").unwrap()
  assert_eq(
    re_redos.find_submatch_indices_with_budget(
      repeat_str("a", 120) + "!",
      budget,
    ),
    Ok(None),
  )

  // EvalBudget enforcement on find_submatch_indices_with_budget & find_all_submatch_indices_with_budget
  let re_ab = @eval.compile_regex("(a)+b").unwrap()
  let tight_sub = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 4,
  })
  match re_ab.find_submatch_indices_with_budget("aaaaaaaaaab", tight_sub) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on find_submatch_indices_with_budget")
  }
  let tight_all = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 4,
  })
  match
    re_ab.find_all_submatch_indices_with_budget("ab ab ab ab", -1, tight_all) {
    Err(err) => assert_eq(err.kind, ResourceLimit)
    Ok(_) =>
      fail("expected ResourceLimit on find_all_submatch_indices_with_budget")
  }
}
