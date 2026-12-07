///|
test "w11 net constants, host/port, IP conversion and formatting" {
  let out = w11_eval_ok(
    (
      #|import "net"
      #|
      #|consts: [net.IPv4len, net.IPv6len]
      #|splits: [
      #|  net.SplitHostPort("127.0.0.1:80"),
      #|  net.SplitHostPort("[::1]:80"),
      #|  net.SplitHostPort(":80"),
      #|  net.SplitHostPort("[::1]:"),
      #|  net.SplitHostPort("example.com:http"),
      #|  net.SplitHostPort("[fe80::1%eth0]:443"),
      #|  net.SplitHostPort("[127.0.0.1]:80"),
      #|]
      #|joins: [
      #|  net.JoinHostPort("127.0.0.1", "80"),
      #|  net.JoinHostPort("::1", "80"),
      #|  net.JoinHostPort("", "80"),
      #|  net.JoinHostPort("example.com", "http"),
      #|  net.JoinHostPort("fe80::1%eth0", "443"),
      #|  net.JoinHostPort("a:b", "80"),
      #|  net.JoinHostPort("[::1]", "80"),
      #|  net.JoinHostPort("", ""),
      #|]
      #|parsed: [
      #|  net.ParseIP("127.0.0.1"),
      #|  net.ParseIP("0.0.0.0"),
      #|  net.ParseIP("::1"),
      #|  net.ParseIP("::"),
      #|  net.ParseIP("::ffff:127.0.0.1"),
      #|  net.ParseIP("2001:db8::1"),
      #|  net.ParseIP("fe80::1%eth0"),
      #|]
      #|ip4s: [
      #|  net.ToIP4("127.0.0.1"),
      #|  net.ToIP4('127.0.0.1'),
      #|  net.ToIP4([127, 0, 0, 1]),
      #|]
      #|ip16s: [
      #|  net.ToIP16("127.0.0.1"),
      #|  net.ToIP16('127.0.0.1'),
      #|  net.ToIP16([127, 0, 0, 1]),
      #|  net.ToIP16("::1"),
      #|  net.ToIP16("fe80::1%eth0"),
      #|  net.ToIP16([0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]),
      #|]
      #|strs: [
      #|  net.IPString([127, 0, 0, 1]),
      #|  net.IPString([0,0,0,0, 0,0,0,0, 0,0,255,255, 10,0,0,1]),
      #|  net.IPString([0,0,0,0, 0,0,0,0, 0,0,255,255, 0,0,0,0]),
      #|  net.IPString([0,0,0,0, 0,0,0,0, 0,0,0,0, 127,0,0,1]),
      #|  net.IPString([0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,1]),
      #|  net.IPString([0,0,0,0, 0,0,0,0, 0,0,0,0, 0,0,0,0]),
      #|  net.IPString([0x20,0x01,0x0d,0xb8, 0,0, 0,0, 0,0, 0,0, 0,0, 0,1]),
      #|  net.IPString([0x20,0x01,0,0, 0,1, 0,0, 0,0, 0,0, 0,0, 0,1]),
      #|  net.IPString([0x20,0x01,0,1, 0,0, 0,1, 0,0, 0,1, 0,0, 0,1]),
      #|  net.IPString("2001:0db8:0000:0000:0000:0000:0000:0001"),
      #|  net.IPString("::ffff:10.0.0.1"),
      #|  net.IPString('127.0.0.1'),
      #|  net.IPString('::1'),
      #|]
    ),
  )
  assert_true(out.contains("\"consts\":[4,16]"))
  assert_true(
    out.contains(
      "\"splits\":[[\"127.0.0.1\",\"80\"],[\"::1\",\"80\"],[\"\",\"80\"],[\"::1\",\"\"],[\"example.com\",\"http\"],[\"fe80::1%eth0\",\"443\"],[\"127.0.0.1\",\"80\"]]",
    ),
  )
  assert_true(
    out.contains(
      "\"joins\":[\"127.0.0.1:80\",\"[::1]:80\",\":80\",\"example.com:http\",\"[fe80::1%eth0]:443\",\"[a:b]:80\",\"[[::1]]:80\",\":\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"parsed\":[[127,0,0,1],[0,0,0,0],[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1],[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0],[0,0,0,0,0,0,0,0,0,0,255,255,127,0,0,1],[32,1,13,184,0,0,0,0,0,0,0,0,0,0,0,1],[254,128,0,0,0,0,0,0,0,0,0,0,0,0,0,1]]",
    ),
  )
  assert_true(out.contains("\"ip4s\":[[127,0,0,1],[127,0,0,1],[127,0,0,1]]"))
  assert_true(
    out.contains(
      "\"ip16s\":[[0,0,0,0,0,0,0,0,0,0,255,255,127,0,0,1],[0,0,0,0,0,0,0,0,0,0,255,255,127,0,0,1],[0,0,0,0,0,0,0,0,0,0,255,255,127,0,0,1],[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1],[254,128,0,0,0,0,0,0,0,0,0,0,0,0,0,1],[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]]",
    ),
  )
  assert_true(
    out.contains(
      "\"strs\":[\"127.0.0.1\",\"::ffff:10.0.0.1\",\"::ffff:0.0.0.0\",\"::7f00:1\",\"::1\",\"::\",\"2001:db8::1\",\"2001:0:1::1\",\"2001:1:0:1:0:1:0:1\",\"2001:db8::1\",\"::ffff:10.0.0.1\",\"127.0.0.1\",\"::1\"]",
    ),
  )

  // Error cases for SplitHostPort, ParseIP, ToIP4, ToIP16, IPString
  let bad_cases : Array[String] = [
    "import \"net\"\nx: net.SplitHostPort(\"no-port\")", "import \"net\"\nx: net.SplitHostPort(\"1:2:3\")",
    "import \"net\"\nx: net.SplitHostPort(\"[::1\")", "import \"net\"\nx: net.SplitHostPort(\"[::1]80\")",
    "import \"net\"\nx: net.SplitHostPort(\"a[b]:80\")", "import \"net\"\nx: net.SplitHostPort(\"[a[b]]:80\")",
    "import \"net\"\nx: net.SplitHostPort(\"host:8[0]\")", "import \"net\"\nx: net.ParseIP(\"bad\")",
    "import \"net\"\nx: net.ParseIP('127.0.0.1')", "import \"net\"\nx: net.ToIP4(\"::ffff:10.0.0.1\")",
    "import \"net\"\nx: net.ToIP4([0,0,0,0,0,0,0,0,0,0,255,255,10,0,0,1])", "import \"net\"\nx: net.ToIP4([0,0,0,0,0,0,0,0,0,0,0,0,10,0,0,1])",
    "import \"net\"\nx: net.ToIP4(\"fe80::1\")", "import \"net\"\nx: net.ToIP4('\\x7f\\x00\\x00\\x01')",
    "import \"net\"\nx: net.ToIP16(\"256.0.0.1\")", "import \"net\"\nx: net.IPString([1,2,3])",
    "import \"net\"\nx: net.IPString([256,0,0,1])",
  ]
  for src in bad_cases {
    assert_true(!w11_eval_err(src).is_empty())
  }
}

///|
test "w11 net URL escaping, IP predicates, and URL/AbsURL validators" {
  let out = w11_eval_ok(
    (
      #|import "net"
      #|
      #|esc: [
      #|  net.PathEscape("a b/c?d#e%f+g"),
      #|  net.PathEscape("-._~!$&'()*+,;=:@"),
      #|  net.PathEscape("世界"),
      #|  net.PathUnescape("a%20b%2Fc%3Fd%23e%25f+g"),
      #|  net.PathUnescape("%E4%B8%96%E7%95%8C"),
      #|  net.QueryEscape("a b/c?d#e%f+g"),
      #|  net.QueryUnescape("a+b%2Fc%3Fd%23e%25f%2Bg%20h"),
      #|]
      #|preds: [
      #|  net.LoopbackIP("127.0.0.1"),
      #|  net.LoopbackIP("::1"),
      #|  net.LoopbackIP("8.8.8.8"),
      #|  net.LoopbackIP([127, 0, 0, 1]),
      #|  net.LoopbackIP('127.0.0.1'),
      #|  net.LoopbackIP("::ffff:127.0.0.1"),
      #|  net.LoopbackIP("not-an-ip"),
      #|  net.LoopbackIP([1, 2, 3]),
      #|  net.LoopbackIP([256, 0, 0, 1]),
      #|  net.MulticastIP("224.0.0.1"),
      #|  net.MulticastIP("ff02::1"),
      #|  net.MulticastIP("::ffff:224.0.0.1"),
      #|  net.MulticastIP("127.0.0.1"),
      #|  net.InterfaceLocalMulticastIP("ff01::1"),
      #|  net.InterfaceLocalMulticastIP("ff11::1"),
      #|  net.InterfaceLocalMulticastIP("ff02::1"),
      #|  net.InterfaceLocalMulticastIP("224.0.0.1"),
      #|  net.LinkLocalMulticastIP("224.0.0.1"),
      #|  net.LinkLocalMulticastIP("ff02::1"),
      #|  net.LinkLocalMulticastIP("ff12::1"),
      #|  net.LinkLocalMulticastIP("ff01::1"),
      #|  net.LinkLocalUnicastIP("169.254.1.1"),
      #|  net.LinkLocalUnicastIP("fe80::1"),
      #|  net.LinkLocalUnicastIP("::ffff:169.254.1.1"),
      #|  net.LinkLocalUnicastIP("8.8.8.8"),
      #|  net.GlobalUnicastIP("8.8.8.8"),
      #|  net.GlobalUnicastIP("2001:db8::1"),
      #|  net.GlobalUnicastIP("::ffff:8.8.8.8"),
      #|  net.GlobalUnicastIP("0.0.0.0"),
      #|  net.GlobalUnicastIP("255.255.255.255"),
      #|  net.GlobalUnicastIP("::ffff:255.255.255.255"),
      #|  net.GlobalUnicastIP("fe80::1"),
      #|  net.GlobalUnicastIP("224.0.0.1"),
      #|  net.UnspecifiedIP("0.0.0.0"),
      #|  net.UnspecifiedIP("::"),
      #|  net.UnspecifiedIP("::ffff:0.0.0.0"),
      #|  net.UnspecifiedIP("127.0.0.1"),
      #|]
      #|urls: [
      #|  net.URL("https://example.com/a?b=1#c"),
      #|  net.URL("/relative/path?x=1"),
      #|  net.URL("foo"),
      #|  net.URL(""),
      #|  net.URL("http://[::1]:8080/x"),
      #|  net.URL("mailto:user@example.com"),
      #|  net.URL("http://host/?q=%ZZ"),
      #|  net.URL("http://host:/"),
      #|  net.URL("*"),
      #|  net.AbsURL("https://example.com/a"),
      #|  net.AbsURL("mailto:user@example.com"),
      #|  net.AbsURL("http:"),
      #|  net.AbsURL("http://[::1]:8080/x"),
      #|]
      #|vals: {
      #|  lb: "127.0.0.1" & net.LoopbackIP
      #|  mc: "224.0.0.1" & net.MulticastIP
      #|  ilm: "ff01::1" & net.InterfaceLocalMulticastIP
      #|  llm: "ff02::1" & net.LinkLocalMulticastIP
      #|  llu: "fe80::1" & net.LinkLocalUnicastIP
      #|  gu: (*"127.0.0.1" | "8.8.8.8") & net.GlobalUnicastIP
      #|  un: "0.0.0.0" & net.UnspecifiedIP
      #|  u1: "/rel" & net.URL
      #|  u2: (*"/rel" | "https://example.com") & net.AbsURL
      #|}
    ),
  )
  assert_true(
    out.contains(
      "\"esc\":[\"a%20b%2Fc%3Fd%23e%25f+g\",\"-._~%21$&%27%28%29%2A+%2C%3B=:@\",\"%E4%B8%96%E7%95%8C\",\"a b/c?d#e%f+g\",\"世界\",\"a+b%2Fc%3Fd%23e%25f%2Bg\",\"a b/c?d#e%f+g h\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"preds\":[true,true,false,true,true,true,false,false,false,true,true,true,false,true,true,false,false,true,true,true,false,true,true,true,false,true,true,true,false,false,false,false,false,true,true,false,false]",
    ),
  )
  assert_true(
    out.contains(
      "\"urls\":[true,true,true,true,true,true,true,true,true,true,true,true,true]",
    ),
  )
  assert_true(
    out.contains(
      "\"vals\":{\"gu\":\"8.8.8.8\",\"ilm\":\"ff01::1\",\"lb\":\"127.0.0.1\",\"llm\":\"ff02::1\",\"llu\":\"fe80::1\",\"mc\":\"224.0.0.1\",\"u1\":\"/rel\",\"u2\":\"https://example.com\",\"un\":\"0.0.0.0\"}",
    ),
  )

  let bad_urls_and_preds : Array[String] = [
    "import \"net\"\nx: net.PathUnescape(\"a%20%ZZ\")", "import \"net\"\nx: net.QueryUnescape(\"a+b%ZZ\")",
    "import \"net\"\nx: net.URL(\"://bad\")", "import \"net\"\nx: net.URL(\"http://example.com:badport\")",
    "import \"net\"\nx: net.URL(\"foo\\nbar\")", "import \"net\"\nx: net.URL(\"http://host/%ZZ\")",
    "import \"net\"\nx: net.URL(\"http://host/#%ZZ\")", "import \"net\"\nx: net.URL(\"http://user%ZZ@host/\")",
    "import \"net\"\nx: net.URL(\"http://[::1/\")", "import \"net\"\nx: net.URL(\"1http://host\")",
    "import \"net\"\nx: net.URL('https://example.com')", "import \"net\"\nx: net.AbsURL(\"/relative\")",
    "import \"net\"\nx: net.AbsURL(\"//example.com/path\")", "import \"net\"\nx: net.AbsURL(\"foo\")",
    "import \"net\"\nx: net.AbsURL(\"\")", "import \"net\"\nx: \"not-ip\" & net.LoopbackIP",
    "import \"net\"\nx: \"::ffff:0.0.0.0\" & net.UnspecifiedIP", "import \"net\"\nx: \"://bad\" & net.URL",
    "import \"net\"\nx: \"/rel\" & net.AbsURL",
  ]
  for src in bad_urls_and_preds {
    assert_true(!w11_eval_err(src).is_empty())
  }
}

///|
test "w11 time constants, durations, Unix, Split, Parse, FormatString" {
  let out = w11_eval_ok(
    (
      #|import "time"
      #|
      #|consts: [
      #|  time.Nanosecond, time.Microsecond, time.Millisecond, time.Second, time.Minute, time.Hour,
      #|  time.RFC3339Date, time.Kitchen24,
      #|  time.January, time.February, time.March, time.April, time.May, time.June,
      #|  time.July, time.August, time.September, time.October, time.November, time.December,
      #|  time.Sunday, time.Monday, time.Tuesday, time.Wednesday, time.Thursday, time.Friday, time.Saturday,
      #|]
      #|fmt_dur: [
      #|  time.FormatDuration(0),
      #|  time.FormatDuration(1),
      #|  time.FormatDuration(1000),
      #|  time.FormatDuration(1500),
      #|  time.FormatDuration(1000000),
      #|  time.FormatDuration(1500000000),
      #|  time.FormatDuration(-1500000000),
      #|  time.FormatDuration(60000000000),
      #|  time.FormatDuration(3661000000000),
      #|  time.FormatDuration(3600001000000),
      #|  time.FormatDuration(-9223372036854775808),
      #|  time.FormatDuration(9223372036854775807),
      #|  time.FormatDuration(9223372036854775808),
      #|  time.FormatDuration(-9223372036854775809),
      #|]
      #|parse_dur: [
      #|  time.ParseDuration("0"),
      #|  time.ParseDuration("0s"),
      #|  time.ParseDuration("-1.5s"),
      #|  time.ParseDuration("+1h30m2.5ms"),
      #|  time.ParseDuration("1us"),
      #|  time.ParseDuration("1µs"),
      #|  time.ParseDuration("1μs"),
      #|  time.ParseDuration("100ns"),
      #|  time.ParseDuration("-.5s"),
      #|  time.ParseDuration("1h2h"),
      #|  time.ParseDuration("-2562047h47m16.854775808s"),
      #|]
      #|unixs: [
      #|  time.Unix(0, 0),
      #|  time.Unix(0, 123000000),
      #|  time.Unix(0, -1),
      #|  time.Unix(0, -1000000000),
      #|  time.Unix(0, -1000000001),
      #|  time.Unix(0, 1000000001),
      #|  time.Unix(0, 2500000000),
      #|  time.Unix(1710469230, 500),
      #|  time.Unix(-1, 0),
      #|  time.Unix(253402300800, 0),
      #|  time.Unix(-62167219201, 0),
      #|]
      #|splits: [
      #|  time.Split("2024-03-15T10:20:30.123456789+08:00"),
      #|  time.Split("2024-03-15T10:20:30-05:30"),
      #|  time.Split("2024-03-15T10:20:30Z") & {extra?: 1},
      #|]
      #|split_open: time.Split("2024-03-15T10:20:30Z") & {extra: 1}
      #|parses: [
      #|  time.Parse("2006-01-02 15:04:05 -0700", "2024-03-15 10:20:30 +0800"),
      #|  time.Parse(time.RFC3339, "2024-03-15T10:20:30+08:00"),
      #|  time.Parse(time.RFC3339Nano, "2024-03-15T10:20:30.123456789Z"),
      #|  time.Parse(time.Kitchen, "3:04PM"),
      #|  time.Parse(time.RFC3339Date, "2024-03-15"),
      #|  time.Parse("06-01-02", "69-01-02"),
      #|  time.Parse("06-01-02", "68-01-02"),
      #|  time.Parse("Jan _2 15:04:05 2006", "Mar  5 01:02:03 2024"),
      #|  time.Parse("2006-002", "2024-060"),
      #|  time.Parse("2006-01-02 3:04PM", "2024-03-15 12:00AM"),
      #|  time.Parse("2006-01-02 3:04PM", "2024-03-15 12:00PM"),
      #|  time.Parse("2006-01-02 3:04PM", "2024-03-15 1:05PM"),
      #|  time.Parse("3:04", "12:00"),
      #|  time.Parse("2006-01-02 15:04:05 Z07", "2024-03-15 10:20:30 -05"),
      #|  time.Parse("2006-01-02 15:04:05 Z070000", "2024-03-15 10:20:30 +010203"),
      #|  time.Parse("2006-01-02 15:04:05 Z07:00:00", "2024-03-15 10:20:30 -01:02:03"),
      #|  time.Parse("2006-01-02T15:04:05Z07:00", "2024-03-15T00:00:00-00:00"),
      #|  time.Parse("2006-01-02 15:04:05 MST", "2024-03-15 10:20:30 UTC"),
      #|  time.Parse("15:04:05.txt", "12:34:56.txt"),
      #|]
      #|fmt_strs: [
      #|  time.FormatString("2006-01-02 15:04:05", "2024-03-15T10:20:30+08:00"),
      #|  time.FormatString(time.Kitchen, "2024-03-15T15:04:05Z"),
      #|  time.FormatString(time.RFC1123, "2024-03-15T10:20:30Z"),
      #|  time.FormatString(time.RFC3339Nano, "2024-03-15T10:20:30.120000000+08:00"),
      #|  time.FormatString("2006-002 Mon Jan _2 03:04:05PM .000 .999", "2024-03-05T00:04:05.1Z"),
      #|  time.FormatString("2006-01-02 15:04:05,999", "2024-03-15T10:20:30.1200Z"),
      #|  time.FormatString("15:04:05.000", "2024-03-15T10:20:30Z"),
      #|  time.FormatString("15:04:05.999", "2024-03-15T10:20:30Z"),
      #|  time.FormatString("__2", "2024-01-05T00:00:00Z"),
      #|  time.FormatString("__2", "2024-01-15T00:00:00Z"),
      #|  time.FormatString("__2", "2024-05-15T00:00:00Z"),
      #|  time.FormatString("MST", "2024-03-15T10:20:30Z"),
      #|  time.FormatString("MST", "2024-03-15T10:20:30+05:30"),
      #|  time.FormatString("MST", "2024-03-15T10:20:30-00:00"),
      #|  time.FormatString("-07", "2024-03-15T10:20:30+05:30"),
      #|  time.FormatString("-07:00", "2024-03-15T10:20:30Z"),
      #|  time.FormatString("Z07:00", "2024-03-15T10:20:30Z"),
      #|  time.FormatString("Z07:00", "2024-03-15T10:20:30+05:30"),
      #|  time.FormatString("-070000 -07:00:00", "2024-03-15T10:20:30+05:30"),
      #|  time.FormatString("", "2024-03-15T10:20:30Z"),
      #|]
    ),
  )
  assert_true(
    out.contains(
      "\"consts\":[1,1000,1000000,1000000000,60000000000,3600000000000,\"2006-01-02\",\"15:04\",1,2,3,4,5,6,7,8,9,10,11,12,0,1,2,3,4,5,6]",
    ),
  )
  assert_true(
    out.contains(
      "\"fmt_dur\":[\"0s\",\"1ns\",\"1µs\",\"1.5µs\",\"1ms\",\"1.5s\",\"-1.5s\",\"1m0s\",\"1h1m1s\",\"1h0m0.001s\",\"-2562047h47m16.854775808s\",\"2562047h47m16.854775807s\",\"2562047h47m16.854775807s\",\"-2562047h47m16.854775808s\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"parse_dur\":[0,0,-1500000000,5400002500000,1000,1000,1000,100,-500000000,10800000000000,-9223372036854775808]",
    ),
  )
  assert_true(
    out.contains(
      "\"unixs\":[\"1970-01-01T00:00:00Z\",\"1970-01-01T00:00:00.123Z\",\"1969-12-31T23:59:59.999999999Z\",\"1969-12-31T23:59:59Z\",\"1969-12-31T23:59:58.999999999Z\",\"1970-01-01T00:00:01.000000001Z\",\"1970-01-01T00:00:02.5Z\",\"2024-03-15T02:20:30.0000005Z\",\"1969-12-31T23:59:59Z\",\"10000-01-01T00:00:00Z\",\"-0001-12-31T23:59:59Z\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"splits\":[{\"day\":15,\"hour\":10,\"minute\":20,\"month\":3,\"nanosecond\":123456789,\"second\":30,\"year\":2024},{\"day\":15,\"hour\":10,\"minute\":20,\"month\":3,\"nanosecond\":0,\"second\":30,\"year\":2024},{\"day\":15,\"hour\":10,\"minute\":20,\"month\":3,\"nanosecond\":0,\"second\":30,\"year\":2024}]",
    ),
  )
  assert_true(out.contains("\"extra\":1"))
  assert_true(
    out.contains(
      "\"parses\":[\"2024-03-15T02:20:30Z\",\"2024-03-15T02:20:30Z\",\"2024-03-15T10:20:30.123456789Z\",\"0000-01-01T15:04:00Z\",\"2024-03-15T00:00:00Z\",\"1969-01-02T00:00:00Z\",\"2068-01-02T00:00:00Z\",\"2024-03-05T01:02:03Z\",\"2024-02-29T00:00:00Z\",\"2024-03-15T00:00:00Z\",\"2024-03-15T12:00:00Z\",\"2024-03-15T13:05:00Z\",\"0000-01-01T12:00:00Z\",\"2024-03-15T15:20:30Z\",\"2024-03-15T09:18:27Z\",\"2024-03-15T11:22:33Z\",\"2024-03-15T00:00:00Z\",\"2024-03-15T10:20:30Z\",\"0000-01-01T12:34:56Z\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"fmt_strs\":[\"2024-03-15 10:20:30\",\"3:04PM\",\"Fri, 15 Mar 2024 10:20:30 UTC\",\"2024-03-15T10:20:30.12+08:00\",\"2024-065 Tue Mar  5 12:04:05AM .100 .1\",\"2024-03-15 10:20:30,12\",\"10:20:30.000\",\"10:20:30\",\"  5\",\" 15\",\"136\",\"UTC\",\"+0530\",\"+0000\",\"+05\",\"+00:00\",\"Z\",\"+05:30\",\"+053000 +05:30:00\",\"\"]",
    ),
  )

  let bad_time_cases : Array[String] = [
    "import \"time\"\nx: time.ParseDuration(\"1h-30m\")", "import \"time\"\nx: time.ParseDuration(\"1.\")",
    "import \"time\"\nx: time.ParseDuration(\".s\")", "import \"time\"\nx: time.ParseDuration(\"9999999h\")",
    "import \"time\"\nx: time.ParseDuration(\"2562047h47m16.854775808s\")", "import \"time\"\nx: time.Split(\"2024-03-15\")",
    "import \"time\"\nx: time.Parse(\"2006-01-02\", \"2024-02-30\")", "import \"time\"\nx: time.Parse(\"2006-01-02\", \"2024-03-15 extra\")",
    "import \"time\"\nx: time.FormatString(\"2006-01-02\", \"bad\")",
  ]
  for src in bad_time_cases {
    assert_true(!w11_eval_err(src).is_empty())
  }
}

///|
test "w11 regexp QuoteMeta, FindAll, and ReplaceAllLiteral" {
  let out = w11_eval_ok(
    (
      #|import "regexp"
      #|
      #|qm: [
      #|  regexp.QuoteMeta(""),
      #|  regexp.QuoteMeta("a.b+c*d?e(f)|[g]{h}^$i\\j"),
      #|  regexp.QuoteMeta("hello-world_123"),
      #|]
      #|fa: [
      #|  regexp.FindAll("a+", "baaabaa", -1),
      #|  regexp.FindAll("a+", "baaabaa", 1),
      #|  regexp.FindAll("a+", "baaabaa", 2),
      #|  regexp.FindAll("a*", "bab", -1),
      #|  regexp.FindAll("a*", "bab", 2),
      #|  regexp.FindAll("a*", "ba", -1),
      #|  regexp.FindAll("a*", "ab", -1),
      #|  regexp.FindAll("a*", "b", -1),
      #|  regexp.FindAll("a*", "a", -1),
      #|  regexp.FindAll("a*", "aa", -1),
      #|  regexp.FindAll("a*", "aba", -1),
      #|  regexp.FindAll("a*", "bb", -1),
      #|  regexp.FindAll("a*", "", -1),
      #|  regexp.FindAll("a*", "世界", -1),
      #|  regexp.FindAll("^a", "aba\na", -1),
      #|  regexp.FindAll("(?m)^a", "aba\na", -1),
      #|  regexp.FindAll("\\ba", "ba a ab", -1),
      #|  regexp.FindAll("^", "ab", -1),
      #|  regexp.FindAll("a*", "bab", -2),
      #|]
      #|repl: [
      #|  regexp.ReplaceAllLiteral("a+", "baaabaa", "X"),
      #|  regexp.ReplaceAllLiteral("a+", "baaabaa", "$1"),
      #|  regexp.ReplaceAllLiteral("a*", "bab", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "ba", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "ab", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "b", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "a", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "aa", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "aba", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "", "X"),
      #|  regexp.ReplaceAllLiteral("a*", "世界", "X"),
      #|  regexp.ReplaceAllLiteral("z+", "abc", "X"),
      #|  regexp.ReplaceAllLiteral("^a", "aa", "X"),
      #|  regexp.ReplaceAllLiteral("(?m)^a", "aba\na", "X"),
      #|  regexp.ReplaceAllLiteral("\\ba", "ba a ab", "X"),
      #|  regexp.ReplaceAllLiteral("^", "ab", "X"),
      #|  regexp.ReplaceAllLiteral("$", "ab", "X"),
      #|]
    ),
  )
  assert_true(
    out.contains(
      "\"qm\":[\"\",\"a\\\\.b\\\\+c\\\\*d\\\\?e\\\\(f\\\\)\\\\|\\\\[g\\\\]\\\\{h\\\\}\\\\^\\\\$i\\\\\\\\j\",\"hello-world_123\"]",
    ),
  )
  assert_true(
    out.contains(
      "\"fa\":[[\"aaa\",\"aa\"],[\"aaa\"],[\"aaa\",\"aa\"],[\"\",\"a\",\"\"],[\"\",\"a\"],[\"\",\"a\"],[\"a\",\"\"],[\"\",\"\"],[\"a\"],[\"aa\"],[\"a\",\"a\"],[\"\",\"\",\"\"],[\"\"],[\"\",\"\",\"\"],[\"a\"],[\"a\",\"a\"],[\"a\",\"a\"],[\"\"],[\"\",\"a\",\"\"]]",
    ),
  )
  assert_true(
    out.contains(
      "\"repl\":[\"bXbX\",\"b$1b$1\",\"XbXbX\",\"XbX\",\"XbX\",\"XbX\",\"X\",\"X\",\"XbX\",\"X\",\"X世X界X\",\"abc\",\"Xa\",\"Xba\\nX\",\"ba X Xb\",\"Xab\",\"abX\"]",
    ),
  )

  let bad_re_cases : Array[String] = [
    "import \"regexp\"\nx: regexp.FindAll(\"a+\", \"baaabaa\", 0)", "import \"regexp\"\nx: regexp.FindAll(\"a+\", \"bbb\", -1)",
    "import \"regexp\"\nx: regexp.FindAll(\"a*\", \"bab\", 0)", "import \"regexp\"\nx: regexp.FindAll(\"z+\", \"abc\", 1)",
    "import \"regexp\"\nx: regexp.FindAll(\"[unterminated\", \"abc\", -1)", "import \"regexp\"\nx: regexp.ReplaceAllLiteral(\"[unterminated\", \"abc\", \"X\")",
  ]
  for src in bad_re_cases {
    assert_true(!w11_eval_err(src).is_empty())
  }

  // Tight budget enforces ResourceLimit on FindAll and ReplaceAllLiteral
  let tight : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 20,
  }
  let rl_fa = w11_eval_err(
    "import \"regexp\"\nx: regexp.FindAll(\"a\", \"aaaaaaaaaaaaaaaaaaaa\", -1)",
    limits=tight,
  )
  assert_true(rl_fa.any(fn(e) { e.kind == ResourceLimit }))
  let rl_rep = w11_eval_err(
    "import \"regexp\"\nx: regexp.ReplaceAllLiteral(\"a\", \"aaaaaaaaaaaaaaaaaaaa\", \"b\")",
    limits=tight,
  )
  assert_true(rl_rep.any(fn(e) { e.kind == ResourceLimit }))
}
