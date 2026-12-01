///|
fn re_resolve_scalar(
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let resolved = @eval.resolve_default(val, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) => Err(@eval.normalize_bottom_errors(errs))
    Constrained(inner, _) => Ok(inner)
    other => Ok(other)
  }
}

///|
fn re_expect_string(
  fn_label : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let resolved = match re_resolve_scalar(val, budget) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    String(s) => Ok(s)
    Top | StringKind(_, _) | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete string argument",
        ),
      ])
    _ =>
      Err([
        @eval.CueError::new(InvalidArg, "\{fn_label}: expected string argument"),
      ])
  }
}

///|
fn re_string_validator(
  pkg : String,
  name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  @eval.make_constrained(
    StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
    [Builtin(pkg, name, args)],
    budget,
  )
}

///|
fn re_eval_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match fn_name {
    "Match" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.Match expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.Match", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match re_expect_string("regexp.Match", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @eval.regex_match_with_budget(pat, text, budget) {
        Ok(matched) => Some(Bool(matched))
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    "Find" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.Find expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.Find", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match re_expect_string("regexp.Find", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @eval.regex_find_with_budget(pat, text, budget) {
        Ok(Some(m)) => Some(String(m))
        Ok(None) => Some(@eval.bottom_err(ValueConflict, "no match"))
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    "Valid" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.Valid expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.Valid", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @eval.compile_regex_with_budget(pat, budget) {
        Ok(_) => Some(Bool(true))
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    _ => None
  }
}

///|
fn re_eval_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match member_name {
    "Valid" => Some(re_string_validator("regexp", "Valid", [], budget))
    _ => None
  }
}

///|
fn re_validate(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  if fn_name != "Valid" || !args.is_empty() {
    return Unknown
  }
  let resolved = match re_resolve_scalar(candidate, budget) {
    Ok(v) => v
    Err(errs) => return Fail(errs)
  }
  match resolved {
    String(pat) =>
      match @eval.compile_regex_with_budget(pat, budget) {
        Ok(_) => Pass
        Err(cue_err) => Fail([cue_err])
      }
    Top | StringKind(_, _) | Disjunction(_) => Pending
    _ =>
      Fail([
        @eval.CueError::new(
          TypeConflict,
          "regexp.Valid expects a string candidate",
        ),
      ])
  }
}

///|
fn net_is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn net_is_ascii_hex(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'f') ||
  (ch >= 'A' && ch <= 'F')
}

///|
fn net_is_ascii_letter(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn net_split_char(s : String, sep : Char) -> Array[String] {
  let parts : Array[String] = []
  let buf = StringBuilder()
  for ch in s {
    if ch == sep {
      parts.push(buf.to_string())
      buf.reset()
    } else {
      buf.write_char(ch)
    }
  }
  parts.push(buf.to_string())
  parts
}

///|
fn net_parse_uint_no_leading_zero(s : String, max_val : Int32) -> Int32? {
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 || (len > 1 && chars[0] == '0') {
    return None
  }
  let mut acc = 0
  for ch in chars {
    if !net_is_ascii_digit(ch) {
      return None
    }
    acc = acc * 10 + (ch.to_int() - 48)
    if acc > max_val {
      return None
    }
  }
  Some(acc)
}

///|
fn net_is_ipv4(s : String) -> Bool {
  let parts = net_split_char(s, '.')
  if parts.length() != 4 {
    return false
  }
  for part in parts {
    if net_parse_uint_no_leading_zero(part, 255) is None {
      return false
    }
  }
  true
}

///|
fn net_parse_ipv6_groups(part : String, allow_ipv4_tail : Bool) -> Int32? {
  if part.is_empty() {
    return Some(0)
  }
  if part.has_prefix(":") || part.has_suffix(":") {
    return None
  }
  let pieces = net_split_char(part, ':')
  let mut groups = 0
  let last_idx = pieces.length() - 1
  for i, piece in pieces {
    if i == last_idx && allow_ipv4_tail && piece.contains(".") {
      if !net_is_ipv4(piece) {
        return None
      }
      groups += 2
    } else {
      let chars = piece.to_array()
      if chars.is_empty() || chars.length() > 4 {
        return None
      }
      for ch in chars {
        if !net_is_ascii_hex(ch) {
          return None
        }
      }
      groups += 1
    }
  }
  Some(groups)
}

///|
fn net_is_ipv6_addr(s : String) -> Bool {
  let chars = s.to_array()
  let len = chars.length()
  if len < 2 {
    return false
  }
  let mut dcolon_idx = -1
  for i in 0..<len {
    let ch = chars[i]
    if !net_is_ascii_hex(ch) && ch != ':' && ch != '.' {
      return false
    }
    if ch == ':' && i + 1 < len && chars[i + 1] == ':' {
      if dcolon_idx >= 0 {
        return false
      }
      dcolon_idx = i
    }
  }
  if dcolon_idx < 0 {
    match net_parse_ipv6_groups(s, true) {
      Some(8) => true
      _ => false
    }
  } else {
    let left_buf = StringBuilder()
    for i in 0..<dcolon_idx {
      left_buf.write_char(chars[i])
    }
    let right_buf = StringBuilder()
    for i in (dcolon_idx + 2)..<len {
      right_buf.write_char(chars[i])
    }
    let left = left_buf.to_string()
    let right = right_buf.to_string()
    match
      (net_parse_ipv6_groups(left, false), net_parse_ipv6_groups(right, true)) {
      (Some(lc), Some(rc)) => lc + rc <= 7
      _ => false
    }
  }
}

///|
fn net_is_ipv6_zone(zone : String) -> Bool {
  let chars = zone.to_array()
  if chars.is_empty() {
    return false
  }
  for ch in chars {
    let code = ch.to_int()
    if code <= 0x20 || code == 0x7F || ch == '%' || ch.is_whitespace() {
      return false
    }
  }
  true
}

///|
fn net_is_ipv6(s : String) -> Bool {
  let chars = s.to_array()
  let len = chars.length()
  let mut pct_idx = -1
  for i in 0..<len {
    if chars[i] == '%' {
      pct_idx = i
      break
    }
  }
  if pct_idx < 0 {
    return net_is_ipv6_addr(s)
  }
  let addr_buf = StringBuilder()
  for i in 0..<pct_idx {
    addr_buf.write_char(chars[i])
  }
  let zone_buf = StringBuilder()
  for i in (pct_idx + 1)..<len {
    zone_buf.write_char(chars[i])
  }
  net_is_ipv6_addr(addr_buf.to_string()) &&
  net_is_ipv6_zone(zone_buf.to_string())
}

///|
fn net_is_ipcidr(s : String) -> Bool {
  let parts = net_split_char(s, '/')
  if parts.length() != 2 {
    return false
  }
  let ip = parts[0]
  let prefix = parts[1]
  if net_is_ipv4(ip) {
    net_parse_uint_no_leading_zero(prefix, 32) is Some(_)
  } else if net_is_ipv6_addr(ip) {
    net_parse_uint_no_leading_zero(prefix, 128) is Some(_)
  } else {
    false
  }
}

///|
fn net_is_fqdn(s : String) -> Bool {
  let chars = s.to_array()
  let mut end = chars.length()
  if end == 0 {
    return false
  }
  let has_trailing_dot = chars[end - 1] == '.'
  if has_trailing_dot {
    end -= 1
  }
  if end < 1 || end > 253 {
    return false
  }
  let buf = StringBuilder()
  for i in 0..<end {
    buf.write_char(chars[i])
  }
  let labels = net_split_char(buf.to_string(), '.')
  if !has_trailing_dot && labels.length() < 2 {
    return false
  }
  for idx, label in labels {
    let lchars = label.to_array()
    let llen = lchars.length()
    if llen < 1 || llen > 63 {
      return false
    }
    if lchars[0] == '-' || lchars[llen - 1] == '-' {
      return false
    }
    let mut has_letter = false
    for ch in lchars {
      if net_is_ascii_letter(ch) {
        has_letter = true
      } else if !net_is_ascii_digit(ch) && ch != '-' {
        return false
      }
    }
    if idx == labels.length() - 1 {
      if !has_letter {
        return false
      }
    }
  }
  true
}

///|
priv enum NetCheckOutcome {
  NetValid
  NetInvalid(String)
  NetWrongType(String)
  NetIncomplete(String)
  NetErrors(Array[@eval.CueError])
}

///|
fn net_check_octet_list(
  list : @eval.ListValue,
  allow_v4 : Bool,
  allow_v6 : Bool,
  budget : @eval.EvalBudget,
) -> NetCheckOutcome {
  if list.tail is Some(_) {
    return NetIncomplete("open list is incomplete for IP validation")
  }
  let n = list.elems.length()
  let mut all_valid_octets = true
  for elem in list.elems {
    let resolved = match re_resolve_scalar(elem, budget) {
      Ok(v) => v
      Err(errs) => return NetErrors(errs)
    }
    match resolved {
      Int(v) => if v < 0N || v > 255N { all_valid_octets = false }
      Top | NumKind(_) | Disjunction(_) =>
        return NetIncomplete("non-concrete element in IP octet list")
      _ => return NetWrongType("IP octet list elements must be integers")
    }
  }
  let ok_len = (allow_v4 && n == 4) || (allow_v6 && n == 16)
  if ok_len && all_valid_octets {
    NetValid
  } else {
    NetInvalid("invalid IP octet list")
  }
}

///|
fn net_check_ip_candidate(
  fn_name : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> NetCheckOutcome {
  let resolved = match re_resolve_scalar(val, budget) {
    Ok(v) => v
    Err(errs) => return NetErrors(errs)
  }
  match fn_name {
    "IP" | "IPv4" | "IPv6" => {
      let allow_v4 = fn_name == "IP" || fn_name == "IPv4"
      let allow_v6 = fn_name == "IP" || fn_name == "IPv6"
      match resolved {
        String(s) => {
          let ok = (allow_v4 && net_is_ipv4(s)) || (allow_v6 && net_is_ipv6(s))
          if ok {
            NetValid
          } else {
            NetInvalid("invalid \{fn_name} address \"\{s}\"")
          }
        }
        Bytes(bs) =>
          match enc_decode_utf8(bs) {
            Ok(s) => {
              let ok = (allow_v4 && net_is_ipv4(s)) ||
                (allow_v6 && net_is_ipv6(s))
              if ok {
                NetValid
              } else {
                NetInvalid("invalid \{fn_name} address \"\{s}\"")
              }
            }
            Err(msg) => NetInvalid("invalid UTF-8 in \{fn_name}: \{msg}")
          }
        List(l) => net_check_octet_list(l, allow_v4, allow_v6, budget)
        Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
          NetIncomplete("incomplete value for net.\{fn_name}")
        _ =>
          NetWrongType("net.\{fn_name} expects string, bytes, or list of ints")
      }
    }
    "IPCIDR" =>
      match resolved {
        String(s) =>
          if net_is_ipcidr(s) {
            NetValid
          } else {
            NetInvalid("invalid CIDR address \"\{s}\"")
          }
        Bytes(bs) =>
          match enc_decode_utf8(bs) {
            Ok(s) =>
              if net_is_ipcidr(s) {
                NetValid
              } else {
                NetInvalid("invalid CIDR address \"\{s}\"")
              }
            Err(msg) => NetInvalid("invalid UTF-8 in IPCIDR: \{msg}")
          }
        Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
          NetIncomplete("incomplete value for net.IPCIDR")
        _ => NetWrongType("net.IPCIDR expects string or bytes")
      }
    "FQDN" =>
      match resolved {
        String(s) =>
          if net_is_fqdn(s) {
            NetValid
          } else {
            NetInvalid("invalid FQDN \"\{s}\"")
          }
        Top | StringKind(_, _) | Disjunction(_) =>
          NetIncomplete("incomplete value for net.FQDN")
        _ => NetWrongType("net.FQDN expects string")
      }
    _ => NetWrongType("unknown net validator \{fn_name}")
  }
}

///|
fn net_ip_domain(budget : @eval.EvalBudget) -> @eval.Value {
  let int_list : @eval.Value = List({
    elems: [],
    tail: Some(NumKind(@eval.NumBounds::of_kind(Int))),
  })
  @eval.make_disjunction(
    [
      {
        value: StringKind(
          @eval.StringBounds::any(),
          @eval.RegexConstraints::empty(),
        ),
        is_default: false,
      },
      { value: BytesKind(@eval.BytesBounds::any()), is_default: false, },
      { value: int_list, is_default: false, },
    ],
    budget,
  )
}

///|
fn net_eval_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match fn_name {
    "IP" | "IPv4" | "IPv6" | "FQDN" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.\{fn_name} expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match net_check_ip_candidate(fn_name, args[0], budget) {
        NetValid => Some(Bool(true))
        NetInvalid(_) => Some(Bool(false))
        NetWrongType(msg) => Some(@eval.bottom_err(InvalidArg, msg))
        NetIncomplete(msg) => Some(@eval.bottom_err(Incomplete, msg))
        NetErrors(errs) => Some(Bottom(errs))
      }
    }
    "IPCIDR" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.IPCIDR expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match net_check_ip_candidate("IPCIDR", args[0], budget) {
        NetValid => Some(Bool(true))
        NetInvalid(msg) => Some(@eval.bottom_err(InvalidArg, msg))
        NetWrongType(msg) => Some(@eval.bottom_err(InvalidArg, msg))
        NetIncomplete(msg) => Some(@eval.bottom_err(Incomplete, msg))
        NetErrors(errs) => Some(Bottom(errs))
      }
    }
    _ => None
  }
}

///|
fn net_eval_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match member_name {
    "IP" | "IPv4" | "IPv6" =>
      Some(
        @eval.make_constrained(
          net_ip_domain(budget),
          [Builtin("net", member_name, [])],
          budget,
        ),
      )
    "IPCIDR" =>
      Some(
        @eval.make_constrained(
          enc_string_or_bytes_domain(budget),
          [Builtin("net", "IPCIDR", [])],
          budget,
        ),
      )
    "FQDN" => Some(re_string_validator("net", "FQDN", [], budget))
    _ => None
  }
}

///|
fn net_validate(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  if !args.is_empty() {
    return Unknown
  }
  match fn_name {
    "IP" | "IPv4" | "IPv6" | "IPCIDR" | "FQDN" =>
      match net_check_ip_candidate(fn_name, candidate, budget) {
        NetValid => Pass
        NetInvalid(msg) => Fail([@eval.CueError::new(ValueConflict, msg)])
        NetWrongType(msg) => Fail([@eval.CueError::new(ValueConflict, msg)])
        NetIncomplete(_) => Pending
        NetErrors(errs) => Fail(errs)
      }
    _ => Unknown
  }
}

///|
fn tm_is_leap_year(year : Int32) -> Bool {
  (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

///|
fn tm_days_in_month(year : Int32, month : Int32) -> Int32 {
  match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if tm_is_leap_year(year) { 29 } else { 28 }
    _ => 0
  }
}

///|
fn tm_parse_fixed_digits(
  chars : Array[Char],
  start : Int32,
  count : Int32,
) -> Int32? {
  if start + count > chars.length() {
    return None
  }
  let mut acc = 0
  for i in 0..<count {
    let ch = chars[start + i]
    if !net_is_ascii_digit(ch) {
      return None
    }
    acc = acc * 10 + (ch.to_int() - 48)
  }
  Some(acc)
}

///|
fn tm_scan_chars_with_budget(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Array[Char], @eval.CueError] {
  let out : Array[Char] = []
  for ch in s {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    out.push(ch)
  }
  Ok(out)
}

///|
fn tm_is_valid_rfc3339(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Bool, Array[@eval.CueError]] {
  let chars = match tm_scan_chars_with_budget(s, budget) {
    Ok(v) => v
    Err(err) => return Err([err])
  }
  let len = chars.length()
  if len < 20 {
    return Ok(false)
  }
  let year = match tm_parse_fixed_digits(chars, 0, 4) {
    Some(v) => v
    None => return Ok(false)
  }
  if chars[4] != '-' {
    return Ok(false)
  }
  let month = match tm_parse_fixed_digits(chars, 5, 2) {
    Some(v) => v
    None => return Ok(false)
  }
  if month < 1 || month > 12 || chars[7] != '-' {
    return Ok(false)
  }
  let day = match tm_parse_fixed_digits(chars, 8, 2) {
    Some(v) => v
    None => return Ok(false)
  }
  if day < 1 || day > tm_days_in_month(year, month) {
    return Ok(false)
  }
  if chars[10] != 'T' && chars[10] != 't' {
    return Ok(false)
  }
  let hour = match tm_parse_fixed_digits(chars, 11, 2) {
    Some(v) => v
    None => return Ok(false)
  }
  if hour > 23 || chars[13] != ':' {
    return Ok(false)
  }
  let minute = match tm_parse_fixed_digits(chars, 14, 2) {
    Some(v) => v
    None => return Ok(false)
  }
  if minute > 59 || chars[16] != ':' {
    return Ok(false)
  }
  let second = match tm_parse_fixed_digits(chars, 17, 2) {
    Some(v) => v
    None => return Ok(false)
  }
  if second > 59 {
    return Ok(false)
  }
  let mut pos = 19
  if pos < len && chars[pos] == '.' {
    pos += 1
    let mut frac_count = 0
    while pos < len && net_is_ascii_digit(chars[pos]) {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      pos += 1
      frac_count += 1
    }
    if frac_count < 1 {
      return Ok(false)
    }
  }
  if pos >= len {
    return Ok(false)
  }
  if chars[pos] == 'Z' || chars[pos] == 'z' {
    return Ok(pos + 1 == len)
  }
  if (chars[pos] == '+' || chars[pos] == '-') && pos + 6 == len {
    let tz_h = match tm_parse_fixed_digits(chars, pos + 1, 2) {
      Some(v) => v
      None => return Ok(false)
    }
    if tz_h > 23 || chars[pos + 3] != ':' {
      return Ok(false)
    }
    let tz_m = match tm_parse_fixed_digits(chars, pos + 4, 2) {
      Some(v) => v
      None => return Ok(false)
    }
    return Ok(tz_m <= 59)
  }
  Ok(false)
}

///|
fn tm_exact_frac_ns(
  s : String,
  frac_start : Int32,
  frac_end : Int32,
  unit_ns_i64 : Int64,
) -> Int64 {
  if frac_start >= frac_end || unit_ns_i64 <= 1L {
    return 0L
  }
  let mut carry = 0L
  let mut i = frac_end - 1
  while i >= frac_start {
    let d = (s.code_unit_at(i).to_int() - 48).to_int64()
    carry = (d * unit_ns_i64 + carry) / 10L
    i -= 1
  }
  carry
}

///|
fn tm_is_valid_duration(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Bool, Array[@eval.CueError]] {
  let len = s.length()
  if len == 0 {
    return Ok(false)
  }
  let mut pos = 0
  let mut neg = false
  let first_cu = s.code_unit_at(pos).to_int()
  if first_cu == 45 {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    neg = true
    pos += 1
  } else if first_cu == 43 {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    pos += 1
  }
  if pos >= len {
    return Ok(false)
  }
  if pos + 1 == len && s.code_unit_at(pos).to_int() == 48 {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    return Ok(true)
  }
  let max_pos = 9223372036854775807N
  let max_neg = 9223372036854775808N
  let mut total_ns = 0N
  while pos < len {
    let mut int_digits = 0
    let mut int_val = 0N
    while pos < len {
      let cu = s.code_unit_at(pos).to_int()
      if cu < 48 || cu > 57 {
        break
      }
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      int_val = int_val * 10N + BigInt::from_int(cu - 48)
      if int_val > max_neg {
        return Ok(false)
      }
      int_digits += 1
      pos += 1
    }
    let mut frac_start = pos
    let mut frac_end = pos
    let mut frac_digits = 0
    let mut leading_zeros = 0
    let mut seen_nonzero = false
    if pos < len && s.code_unit_at(pos).to_int() == 46 {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      pos += 1
      frac_start = pos
      while pos < len {
        let cu = s.code_unit_at(pos).to_int()
        if cu < 48 || cu > 57 {
          break
        }
        match budget.consume_step() {
          Err(e) =>
            return Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        if !seen_nonzero {
          if cu == 48 {
            leading_zeros += 1
          } else {
            seen_nonzero = true
          }
        }
        frac_digits += 1
        pos += 1
      }
      frac_end = pos
    }
    if int_digits == 0 && frac_digits == 0 {
      return Ok(false)
    }
    if pos >= len {
      return Ok(false)
    }
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let u0 = s.code_unit_at(pos).to_int()
    pos += 1
    let unit_ns_i64 : Int64 = match u0 {
      104 => 3_600_000_000_000L // 'h'
      115 => 1_000_000_000L // 's'
      109 =>
        // 'm' or "ms"
        if pos < len && s.code_unit_at(pos).to_int() == 115 {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
          pos += 1
          1_000_000L
        } else {
          60_000_000_000L
        }
      110 =>
        // "ns"
        if pos < len && s.code_unit_at(pos).to_int() == 115 {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
          pos += 1
          1L
        } else {
          return Ok(false)
        }
      117 | 0x00B5 | 0x03BC =>
        // "us" | "µs" | "μs"
        if pos < len && s.code_unit_at(pos).to_int() == 115 {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
          pos += 1
          1_000L
        } else {
          return Ok(false)
        }
      _ => return Ok(false)
    }
    if pos < len {
      let next_cu = s.code_unit_at(pos).to_int()
      if next_cu != 46 && (next_cu < 48 || next_cu > 57) {
        return Ok(false)
      }
    }
    let unit_ns = BigInt::from_int64(unit_ns_i64)
    let frac_ns = if seen_nonzero && leading_zeros <= 14 {
      BigInt::from_int64(tm_exact_frac_ns(s, frac_start, frac_end, unit_ns_i64))
    } else {
      0N
    }
    let part_ns = int_val * unit_ns + frac_ns
    total_ns = total_ns + part_ns
    if (!neg && total_ns > max_pos) || (neg && total_ns > max_neg) {
      return Ok(false)
    }
  }
  Ok(true)
}

///|
fn tm_starts_with_at(chars : Array[Char], pos : Int32, lit : String) -> Bool {
  let lchars = lit.to_array()
  if pos + lchars.length() > chars.length() {
    return false
  }
  for i in 0..<lchars.length() {
    if chars[pos + i] != lchars[i] {
      return false
    }
  }
  true
}

///|
fn tm_ascii_lower_char(ch : Char) -> Char {
  if ch >= 'A' && ch <= 'Z' {
    Int32::unsafe_to_char(ch.to_int() + 32)
  } else {
    ch
  }
}

///|
fn tm_starts_with_ci(chars : Array[Char], pos : Int32, lit : String) -> Bool {
  let lchars = lit.to_array()
  if pos + lchars.length() > chars.length() {
    return false
  }
  for i in 0..<lchars.length() {
    if tm_ascii_lower_char(chars[pos + i]) != tm_ascii_lower_char(lchars[i]) {
      return false
    }
  }
  true
}

///|
fn tm_match_one_of_ci(
  chars : Array[Char],
  pos : Int32,
  words : Array[String],
) -> (Int32, Int32)? {
  for idx, w in words {
    if tm_starts_with_ci(chars, pos, w) {
      return Some((idx + 1, pos + w.to_array().length()))
    }
  }
  None
}

///|
fn tm_parse_1_or_2_digits(
  chars : Array[Char],
  pos : Int32,
  min_v : Int32,
  max_v : Int32,
) -> (Int32, Int32)? {
  if pos >= chars.length() || !net_is_ascii_digit(chars[pos]) {
    return None
  }
  if pos + 1 < chars.length() && net_is_ascii_digit(chars[pos + 1]) {
    let v2 = (chars[pos].to_int() - 48) * 10 + (chars[pos + 1].to_int() - 48)
    if v2 >= min_v && v2 <= max_v {
      return Some((v2, pos + 2))
    }
  }
  let v1 = chars[pos].to_int() - 48
  if v1 >= min_v && v1 <= max_v {
    Some((v1, pos + 1))
  } else {
    None
  }
}

///|
fn tm_match_offset(
  chars : Array[Char],
  pos : Int32,
  allow_z : Bool,
  has_min : Bool,
  has_sec : Bool,
  colon : Bool,
) -> Int32? {
  let len = chars.length()
  if pos >= len {
    return None
  }
  if allow_z && chars[pos] == 'Z' {
    return Some(pos + 1)
  }
  if chars[pos] != '+' && chars[pos] != '-' {
    return None
  }
  let mut cur = pos + 1
  let hh = match tm_parse_fixed_digits(chars, cur, 2) {
    Some(v) if v <= 23 => v
    _ => return None
  }
  let _ = hh
  cur += 2
  if has_min {
    if colon {
      if cur >= len || chars[cur] != ':' {
        return None
      }
      cur += 1
    }
    match tm_parse_fixed_digits(chars, cur, 2) {
      Some(v) if v <= 59 => cur += 2
      _ => return None
    }
  }
  if has_sec {
    if colon {
      if cur >= len || chars[cur] != ':' {
        return None
      }
      cur += 1
    }
    match tm_parse_fixed_digits(chars, cur, 2) {
      Some(v) if v <= 59 => cur += 2
      _ => return None
    }
  }
  Some(cur)
}

///|
fn tm_is_upper_ascii(ch : Char) -> Bool {
  ch >= 'A' && ch <= 'Z'
}

///|
fn tm_is_lower_ascii(ch : Char) -> Bool {
  ch >= 'a' && ch <= 'z'
}

///|
fn tm_match_mst(chars : Array[Char], pos : Int32) -> Int32? {
  let len = chars.length()
  if tm_starts_with_at(chars, pos, "ChST") {
    return Some(pos + 4)
  }
  if pos + 4 <= len &&
    tm_is_upper_ascii(chars[pos]) &&
    tm_is_upper_ascii(chars[pos + 1]) &&
    tm_is_upper_ascii(chars[pos + 2]) &&
    chars[pos + 3] == 'T' {
    return Some(pos + 4)
  }
  if pos + 3 <= len &&
    tm_is_upper_ascii(chars[pos]) &&
    tm_is_upper_ascii(chars[pos + 1]) &&
    tm_is_upper_ascii(chars[pos + 2]) {
    return Some(pos + 3)
  }
  None
}

///|
fn tm_count_layout_frac(
  lchars : Array[Char],
  li : Int32,
  digit : Char,
) -> Int32 {
  let len = lchars.length()
  if li >= len || (lchars[li] != '.' && lchars[li] != ',') {
    return 0
  }
  let mut k = 0
  while li + 1 + k < len && lchars[li + 1 + k] == digit {
    k += 1
  }
  if k == 0 {
    return 0
  }
  if li + 1 + k < len && net_is_ascii_digit(lchars[li + 1 + k]) {
    return 0
  }
  k
}

///|
priv struct TmParsed {
  mut has_year : Bool
  mut year : Int32
  mut has_month : Bool
  mut month : Int32
  mut has_day : Bool
  mut day : Int32
  mut has_yday : Bool
  mut yday : Int32
  mut has_hour24 : Bool
  mut hour24 : Int32
  mut has_hour12 : Bool
  mut hour12 : Int32
  mut has_am_pm : Bool
  mut is_pm : Bool
}

///|
fn tm_parsed_new() -> TmParsed {
  {
    has_year: false,
    year: 0,
    has_month: false,
    month: 1,
    has_day: false,
    day: 1,
    has_yday: false,
    yday: 1,
    has_hour24: false,
    hour24: 0,
    has_hour12: false,
    hour12: 0,
    has_am_pm: false,
    is_pm: false,
  }
}

///|
fn tm_month_day_from_yday(year : Int32, yday : Int32) -> (Int32, Int32) {
  let mut rem = yday
  for m in 1..<=12 {
    let dim = tm_days_in_month(year, m)
    if rem <= dim {
      return (m, rem)
    }
    rem -= dim
  }
  (12, rem)
}

///|
fn tm_long_months() -> Array[String] {
  [
    "January", "February", "March", "April", "May", "June", "July", "August", "September",
    "October", "November", "December",
  ]
}

///|
fn tm_short_months() -> Array[String] {
  [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov",
    "Dec",
  ]
}

///|
fn tm_long_weekdays() -> Array[String] {
  ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
}

///|
fn tm_short_weekdays() -> Array[String] {
  ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
}

///|
priv enum TmTokenStep {
  TmMatched(Int32, Int32)
  TmFailed
  TmLiteral
  TmError(Array[@eval.CueError])
}

///|
fn tm_match_layout_token(
  lchars : Array[Char],
  li : Int32,
  vchars : Array[Char],
  vi : Int32,
  parsed : TmParsed,
  budget : @eval.EvalBudget,
) -> TmTokenStep {
  let llen = lchars.length()
  let vlen = vchars.length()
  // Fractional seconds: .000..., ,000..., .999..., or ,999...
  let zeros = tm_count_layout_frac(lchars, li, '0')
  if zeros > 0 {
    if vi >= vlen ||
      (vchars[vi] != '.' && vchars[vi] != ',') ||
      vi + 1 + zeros > vlen {
      return TmFailed
    }
    for k in 0..<zeros {
      match budget.consume_step() {
        Err(e) =>
          return TmError([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      if !net_is_ascii_digit(vchars[vi + 1 + k]) {
        return TmFailed
      }
    }
    return TmMatched(li + 1 + zeros, vi + 1 + zeros)
  }
  let nines = tm_count_layout_frac(lchars, li, '9')
  if nines > 0 {
    if vi + 1 < vlen &&
      (vchars[vi] == '.' || vchars[vi] == ',') &&
      net_is_ascii_digit(vchars[vi + 1]) {
      let mut k = 0
      while vi + 1 + k < vlen && net_is_ascii_digit(vchars[vi + 1 + k]) {
        match budget.consume_step() {
          Err(e) =>
            return TmError([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        k += 1
      }
      return TmMatched(li + 1 + nines, vi + 1 + k)
    }
    return TmMatched(li + 1 + nines, vi)
  }
  // Named months & weekdays
  if tm_starts_with_at(lchars, li, "January") {
    return match tm_match_one_of_ci(vchars, vi, tm_long_months()) {
      Some((m, next_vi)) => {
        parsed.has_month = true
        parsed.month = m
        TmMatched(li + 7, next_vi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Jan") &&
    !(li + 3 < llen && tm_is_lower_ascii(lchars[li + 3])) {
    return match tm_match_one_of_ci(vchars, vi, tm_short_months()) {
      Some((m, next_vi)) => {
        parsed.has_month = true
        parsed.month = m
        TmMatched(li + 3, next_vi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Monday") {
    return match tm_match_one_of_ci(vchars, vi, tm_long_weekdays()) {
      Some((_, next_vi)) => TmMatched(li + 6, next_vi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Mon") &&
    !(li + 3 < llen && tm_is_lower_ascii(lchars[li + 3])) {
    return match tm_match_one_of_ci(vchars, vi, tm_short_weekdays()) {
      Some((_, next_vi)) => TmMatched(li + 3, next_vi)
      None => TmFailed
    }
  }
  // Timezone formats (longest first)
  if tm_starts_with_at(lchars, li, "Z07:00:00") {
    return match tm_match_offset(vchars, vi, true, true, true, true) {
      Some(nvi) => TmMatched(li + 9, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z070000") {
    return match tm_match_offset(vchars, vi, true, true, true, false) {
      Some(nvi) => TmMatched(li + 7, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z07:00") {
    return match tm_match_offset(vchars, vi, true, true, false, true) {
      Some(nvi) => TmMatched(li + 6, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z0700") {
    return match tm_match_offset(vchars, vi, true, true, false, false) {
      Some(nvi) => TmMatched(li + 5, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z07") {
    return match tm_match_offset(vchars, vi, true, false, false, false) {
      Some(nvi) => TmMatched(li + 3, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-07:00:00") {
    return match tm_match_offset(vchars, vi, false, true, true, true) {
      Some(nvi) => TmMatched(li + 9, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-070000") {
    return match tm_match_offset(vchars, vi, false, true, true, false) {
      Some(nvi) => TmMatched(li + 7, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-07:00") {
    return match tm_match_offset(vchars, vi, false, true, false, true) {
      Some(nvi) => TmMatched(li + 6, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-0700") {
    return match tm_match_offset(vchars, vi, false, true, false, false) {
      Some(nvi) => TmMatched(li + 5, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-07") {
    return match tm_match_offset(vchars, vi, false, false, false, false) {
      Some(nvi) => TmMatched(li + 3, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "MST") {
    return match tm_match_mst(vchars, vi) {
      Some(nvi) => TmMatched(li + 3, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "2006") {
    return match tm_parse_fixed_digits(vchars, vi, 4) {
      Some(y) => {
        parsed.has_year = true
        parsed.year = y
        TmMatched(li + 4, vi + 4)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "06") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(y) => {
        parsed.has_year = true
        parsed.year = if y >= 69 { 1900 + y } else { 2000 + y }
        TmMatched(li + 2, vi + 2)
      }
      None => TmFailed
    }
  }
  TmLiteral
}

///|
fn tm_consume_opt_frac(
  lchars : Array[Char],
  next_li : Int32,
  vchars : Array[Char],
  vi : Int32,
  budget : @eval.EvalBudget,
) -> Result[Int32, Array[@eval.CueError]] {
  if tm_count_layout_frac(lchars, next_li, '0') > 0 ||
    tm_count_layout_frac(lchars, next_li, '9') > 0 {
    return Ok(vi)
  }
  let vlen = vchars.length()
  if vi + 1 < vlen &&
    (vchars[vi] == '.' || vchars[vi] == ',') &&
    net_is_ascii_digit(vchars[vi + 1]) {
    let mut k = 0
    while vi + 1 + k < vlen && net_is_ascii_digit(vchars[vi + 1 + k]) {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      k += 1
    }
    return Ok(vi + 1 + k)
  }
  Ok(vi)
}

///|
fn tm_match_layout_num_token(
  lchars : Array[Char],
  li : Int32,
  vchars : Array[Char],
  vi : Int32,
  parsed : TmParsed,
  budget : @eval.EvalBudget,
) -> TmTokenStep {
  let vlen = vchars.length()
  if tm_starts_with_at(lchars, li, "002") {
    return match tm_parse_fixed_digits(vchars, vi, 3) {
      Some(yd) if yd >= 1 && yd <= 366 => {
        parsed.has_yday = true
        parsed.yday = yd
        TmMatched(li + 3, vi + 3)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "__2") {
    if vi + 3 > vlen {
      return TmFailed
    }
    if vchars[vi] == ' ' && vchars[vi + 1] == ' ' {
      if net_is_ascii_digit(vchars[vi + 2]) {
        let yd = vchars[vi + 2].to_int() - 48
        if yd >= 1 && yd <= 9 {
          parsed.has_yday = true
          parsed.yday = yd
          return TmMatched(li + 3, vi + 3)
        }
      }
      return TmFailed
    }
    if vchars[vi] == ' ' {
      return match tm_parse_fixed_digits(vchars, vi + 1, 2) {
        Some(yd) if yd >= 1 && yd <= 99 => {
          parsed.has_yday = true
          parsed.yday = yd
          TmMatched(li + 3, vi + 3)
        }
        _ => TmFailed
      }
    }
    return match tm_parse_fixed_digits(vchars, vi, 3) {
      Some(yd) if yd >= 1 && yd <= 366 => {
        parsed.has_yday = true
        parsed.yday = yd
        TmMatched(li + 3, vi + 3)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "01") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(m) if m >= 1 && m <= 12 => {
        parsed.has_month = true
        parsed.month = m
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "02") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(d) if d >= 1 && d <= 31 => {
        parsed.has_day = true
        parsed.day = d
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "_2") {
    if vi + 2 > vlen {
      return TmFailed
    }
    if vchars[vi] == ' ' {
      if net_is_ascii_digit(vchars[vi + 1]) {
        let d = vchars[vi + 1].to_int() - 48
        if d >= 1 && d <= 9 {
          parsed.has_day = true
          parsed.day = d
          return TmMatched(li + 2, vi + 2)
        }
      }
      return TmFailed
    }
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(d) if d >= 10 && d <= 31 => {
        parsed.has_day = true
        parsed.day = d
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "15") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(h) if h <= 23 => {
        parsed.has_hour24 = true
        parsed.hour24 = h
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "03") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(h) if h >= 1 && h <= 12 => {
        parsed.has_hour12 = true
        parsed.hour12 = h
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "04") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(m) if m <= 59 => TmMatched(li + 2, vi + 2)
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "05") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(s) if s <= 59 =>
        match tm_consume_opt_frac(lchars, li + 2, vchars, vi + 2, budget) {
          Ok(nvi) => TmMatched(li + 2, nvi)
          Err(errs) => TmError(errs)
        }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "PM") {
    if tm_starts_with_at(vchars, vi, "AM") {
      parsed.has_am_pm = true
      parsed.is_pm = false
      return TmMatched(li + 2, vi + 2)
    }
    if tm_starts_with_at(vchars, vi, "PM") {
      parsed.has_am_pm = true
      parsed.is_pm = true
      return TmMatched(li + 2, vi + 2)
    }
    return TmFailed
  }
  if tm_starts_with_at(lchars, li, "pm") {
    if tm_starts_with_at(vchars, vi, "am") {
      parsed.has_am_pm = true
      parsed.is_pm = false
      return TmMatched(li + 2, vi + 2)
    }
    if tm_starts_with_at(vchars, vi, "pm") {
      parsed.has_am_pm = true
      parsed.is_pm = true
      return TmMatched(li + 2, vi + 2)
    }
    return TmFailed
  }
  match lchars[li] {
    '1' =>
      match tm_parse_1_or_2_digits(vchars, vi, 1, 12) {
        Some((m, nvi)) => {
          parsed.has_month = true
          parsed.month = m
          TmMatched(li + 1, nvi)
        }
        None => TmFailed
      }
    '2' =>
      match tm_parse_1_or_2_digits(vchars, vi, 1, 31) {
        Some((d, nvi)) => {
          parsed.has_day = true
          parsed.day = d
          TmMatched(li + 1, nvi)
        }
        None => TmFailed
      }
    '3' =>
      match tm_parse_1_or_2_digits(vchars, vi, 1, 12) {
        Some((h, nvi)) => {
          parsed.has_hour12 = true
          parsed.hour12 = h
          TmMatched(li + 1, nvi)
        }
        None => TmFailed
      }
    '4' =>
      match tm_parse_1_or_2_digits(vchars, vi, 0, 59) {
        Some((_, nvi)) => TmMatched(li + 1, nvi)
        None => TmFailed
      }
    '5' =>
      match tm_parse_1_or_2_digits(vchars, vi, 0, 59) {
        Some((_, nvi)) =>
          match tm_consume_opt_frac(lchars, li + 1, vchars, nvi, budget) {
            Ok(nvi2) => TmMatched(li + 1, nvi2)
            Err(errs) => TmError(errs)
          }
        None => TmFailed
      }
    _ => TmLiteral
  }
}

///|
fn tm_matches_layout(
  value : String,
  layout : String,
  budget : @eval.EvalBudget,
) -> Result[Bool, Array[@eval.CueError]] {
  let lchars = match tm_scan_chars_with_budget(layout, budget) {
    Ok(v) => v
    Err(err) => return Err([err])
  }
  let vchars = match tm_scan_chars_with_budget(value, budget) {
    Ok(v) => v
    Err(err) => return Err([err])
  }
  let llen = lchars.length()
  let vlen = vchars.length()
  let parsed = tm_parsed_new()
  let mut li = 0
  let mut vi = 0
  while li < llen {
    match tm_match_layout_token(lchars, li, vchars, vi, parsed, budget) {
      TmMatched(nli, nvi) => {
        li = nli
        vi = nvi
      }
      TmFailed => return Ok(false)
      TmError(errs) => return Err(errs)
      TmLiteral =>
        match
          tm_match_layout_num_token(lchars, li, vchars, vi, parsed, budget) {
          TmMatched(nli, nvi) => {
            li = nli
            vi = nvi
          }
          TmFailed => return Ok(false)
          TmError(errs) => return Err(errs)
          TmLiteral => {
            if vi >= vlen || lchars[li] != vchars[vi] {
              return Ok(false)
            }
            li += 1
            vi += 1
          }
        }
    }
  }
  if vi != vlen {
    return Ok(false)
  }
  if parsed.has_month && parsed.has_day {
    let eff_year = if parsed.has_year { parsed.year } else { 0 }
    if parsed.day > tm_days_in_month(eff_year, parsed.month) {
      return Ok(false)
    }
  }
  if parsed.has_yday {
    let max_yday = if parsed.has_year {
      if tm_is_leap_year(parsed.year) {
        366
      } else {
        365
      }
    } else {
      366
    }
    if parsed.yday < 1 || parsed.yday > max_yday {
      return Ok(false)
    }
    let eff_year = if parsed.has_year { parsed.year } else { 0 }
    let (derived_month, derived_day) = tm_month_day_from_yday(
      eff_year,
      parsed.yday,
    )
    if parsed.has_month && parsed.month != derived_month {
      return Ok(false)
    }
    if parsed.has_day && parsed.day != derived_day {
      return Ok(false)
    }
  }
  if parsed.has_hour12 && parsed.has_hour24 {
    if parsed.has_am_pm {
      let conv = if parsed.is_pm {
        if parsed.hour12 == 12 {
          12
        } else {
          parsed.hour12 + 12
        }
      } else if parsed.hour12 == 12 {
        0
      } else {
        parsed.hour12
      }
      if conv != parsed.hour24 {
        return Ok(false)
      }
    } else if parsed.hour12 != parsed.hour24 &&
      parsed.hour12 % 12 != parsed.hour24 % 12 {
      return Ok(false)
    }
  }
  Ok(true)
}

///|
fn tm_eval_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match fn_name {
    "Time" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Time expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("time.Time", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_is_valid_rfc3339(s, budget) {
        Ok(true) => Some(Bool(true))
        Ok(false) =>
          Some(
            @eval.bottom_err(InvalidArg, "invalid RFC 3339 timestamp \"\{s}\""),
          )
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Duration" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Duration expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("time.Duration", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_is_valid_duration(s, budget) {
        Ok(true) => Some(Bool(true))
        Ok(false) =>
          Some(@eval.bottom_err(InvalidArg, "invalid duration \"\{s}\""))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Format" =>
      if args.length() == 1 {
        let layout = match re_expect_string("time.Format", args[0], budget) {
          Ok(v) => v
          Err(errs) => return Some(Bottom(errs))
        }
        Some(re_string_validator("time", "Format", [String(layout)], budget))
      } else if args.length() == 2 {
        let value = match re_expect_string("time.Format", args[0], budget) {
          Ok(v) => v
          Err(errs) => return Some(Bottom(errs))
        }
        let layout = match re_expect_string("time.Format", args[1], budget) {
          Ok(v) => v
          Err(errs) => return Some(Bottom(errs))
        }
        match tm_matches_layout(value, layout, budget) {
          Ok(true) => Some(Bool(true))
          Ok(false) =>
            Some(
              @eval.bottom_err(
                InvalidArg,
                "time \"\{value}\" does not match layout \"\{layout}\"",
              ),
            )
          Err(errs) => Some(Bottom(errs))
        }
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Format expects 1 or 2 arguments, got \{args.length()}",
          ),
        )
      }
    _ => None
  }
}

///|
fn tm_eval_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match member_name {
    "RFC3339" => Some(String("2006-01-02T15:04:05Z07:00"))
    "RFC3339Nano" => Some(String("2006-01-02T15:04:05.999999999Z07:00"))
    "DateOnly" => Some(String("2006-01-02"))
    "TimeOnly" => Some(String("15:04:05"))
    "DateTime" => Some(String("2006-01-02 15:04:05"))
    "RFC822" => Some(String("02 Jan 06 15:04 MST"))
    "RFC822Z" => Some(String("02 Jan 06 15:04 -0700"))
    "RFC850" => Some(String("Monday, 02-Jan-06 15:04:05 MST"))
    "RFC1123" => Some(String("Mon, 02 Jan 2006 15:04:05 MST"))
    "RFC1123Z" => Some(String("Mon, 02 Jan 2006 15:04:05 -0700"))
    "ANSIC" => Some(String("Mon Jan _2 15:04:05 2006"))
    "UnixDate" => Some(String("Mon Jan _2 15:04:05 MST 2006"))
    "RubyDate" => Some(String("Mon Jan 02 15:04:05 -0700 2006"))
    "Kitchen" => Some(String("3:04PM"))
    "Stamp" => Some(String("Jan _2 15:04:05"))
    "StampMilli" => Some(String("Jan _2 15:04:05.000"))
    "StampMicro" => Some(String("Jan _2 15:04:05.000000"))
    "StampNano" => Some(String("Jan _2 15:04:05.000000000"))
    "Time" => Some(re_string_validator("time", "Time", [], budget))
    "Duration" => Some(re_string_validator("time", "Duration", [], budget))
    _ => None
  }
}

///|
fn tm_validate(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match fn_name {
    "Time" | "Duration" => {
      if !args.is_empty() {
        return Unknown
      }
      let resolved = match re_resolve_scalar(candidate, budget) {
        Ok(v) => v
        Err(errs) => return Fail(errs)
      }
      match resolved {
        String(s) => {
          let res = if fn_name == "Time" {
            tm_is_valid_rfc3339(s, budget)
          } else {
            tm_is_valid_duration(s, budget)
          }
          match res {
            Ok(true) => Pass
            Ok(false) =>
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "invalid time.\{fn_name} value \"\{s}\"",
                ),
              ])
            Err(errs) => Fail(errs)
          }
        }
        Top | StringKind(_, _) | Disjunction(_) => Pending
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "time.\{fn_name} expects a string candidate",
            ),
          ])
      }
    }
    "Format" => {
      if args.length() != 1 {
        return Unknown
      }
      let layout = match re_expect_string("time.Format", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Fail(errs)
      }
      let resolved = match re_resolve_scalar(candidate, budget) {
        Ok(v) => v
        Err(errs) => return Fail(errs)
      }
      match resolved {
        String(s) =>
          match tm_matches_layout(s, layout, budget) {
            Ok(true) => Pass
            Ok(false) =>
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "time \"\{s}\" does not match layout \"\{layout}\"",
                ),
              ])
            Err(errs) => Fail(errs)
          }
        Top | StringKind(_, _) | Disjunction(_) => Pending
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "time.Format expects a string candidate",
            ),
          ])
      }
    }
    _ => Unknown
  }
}

///|
/// Evaluates a call to a builtin function in `net`, `time`, or `regexp`.
pub fn eval_net_time_regexp_call(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match pkg {
    "regexp" => re_eval_call(fn_name, args, budget)
    "net" => net_eval_call(fn_name, args, budget)
    "time" => tm_eval_call(fn_name, args, budget)
    _ => None
  }
}

///|
/// Evaluates a bare member value (constant or validator) from `net`, `time`, or `regexp`.
pub fn eval_net_time_regexp_value(
  pkg : String,
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match pkg {
    "regexp" => re_eval_value(member_name, budget)
    "net" => net_eval_value(member_name, budget)
    "time" => tm_eval_value(member_name, budget)
    _ => None
  }
}

///|
/// Validates a candidate value against a builtin validator from `net`, `time`, or `regexp`.
pub fn validate_net_time_regexp_builtin(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match pkg {
    "regexp" => re_validate(fn_name, args, candidate, budget)
    "net" => net_validate(fn_name, args, candidate, budget)
    "time" => tm_validate(fn_name, args, candidate, budget)
    _ => Unknown
  }
}
