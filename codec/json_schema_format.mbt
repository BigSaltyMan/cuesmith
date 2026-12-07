///|
/// Pure-MoonBit JSON Schema `format` validators (Draft 2020-12 & Draft-07)
/// with strict ASCII digit checks, no trailing whitespace tolerance, and
/// `EvalBudget`-bounded linear/recursive execution.

///|
/// Maximum nesting depth permitted by the recursive-descent ECMA-262 `regex`
/// format validator.
const FORMAT_REGEX_MAX_DEPTH : Int32 = 128

///|
/// Retained as `false` now that Wave 9 IDNA 2008 / UTS #46 validators
/// (`hostname`, `idn-hostname`, `idn-email`) are implemented in
/// `codec/json_schema_idna.mbt`.
fn is_unimplemented_idna_format(_fmt_name : String) -> Bool {
  false
}

///|
fn fmt_charge_step(budget : @eval.EvalBudget) -> Unit raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn fmt_enter_depth(budget : @eval.EvalBudget) -> Unit raise SchemaError {
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn fmt_is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn fmt_is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn fmt_is_ascii_alnum(ch : Char) -> Bool {
  fmt_is_ascii_alpha(ch) || fmt_is_ascii_digit(ch)
}

///|
fn fmt_hex_val(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 'a'.to_int() + 10)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn fmt_is_ascii_hex(ch : Char) -> Bool {
  fmt_hex_val(ch) is Some(_)
}

///|
fn fmt_parse_2digits(chars : Array[Char], idx : Int32) -> Int32? {
  let d0 = chars[idx]
  let d1 = chars[idx + 1]
  if !fmt_is_ascii_digit(d0) || !fmt_is_ascii_digit(d1) {
    None
  } else {
    Some((d0.to_int() - 48) * 10 + (d1.to_int() - 48))
  }
}

///|
fn fmt_parse_4digits(chars : Array[Char], idx : Int32) -> Int32? {
  match (fmt_parse_2digits(chars, idx), fmt_parse_2digits(chars, idx + 2)) {
    (Some(hi), Some(lo)) => Some(hi * 100 + lo)
    _ => None
  }
}

///|
fn fmt_is_pct_encoded_at(chars : Array[Char], idx : Int32, end : Int32) -> Bool {
  idx + 2 < end &&
  chars[idx] == '%' &&
  fmt_is_ascii_hex(chars[idx + 1]) &&
  fmt_is_ascii_hex(chars[idx + 2])
}

///|
/// RFC 3987 §2.2 `ucschar`.
fn fmt_is_ucschar(ch : Char) -> Bool {
  let c = ch.to_int()
  (c >= 0xA0 && c <= 0xD7FF) ||
  (c >= 0xF900 && c <= 0xFDCF) ||
  (c >= 0xFDF0 && c <= 0xFFEF) ||
  (c >= 0x10000 && c <= 0x1FFFD) ||
  (c >= 0x20000 && c <= 0x2FFFD) ||
  (c >= 0x30000 && c <= 0x3FFFD) ||
  (c >= 0x40000 && c <= 0x4FFFD) ||
  (c >= 0x50000 && c <= 0x5FFFD) ||
  (c >= 0x60000 && c <= 0x6FFFD) ||
  (c >= 0x70000 && c <= 0x7FFFD) ||
  (c >= 0x80000 && c <= 0x8FFFD) ||
  (c >= 0x90000 && c <= 0x9FFFD) ||
  (c >= 0xA0000 && c <= 0xAFFFD) ||
  (c >= 0xB0000 && c <= 0xBFFFD) ||
  (c >= 0xC0000 && c <= 0xCFFFD) ||
  (c >= 0xD0000 && c <= 0xDFFFD) ||
  (c >= 0xE1000 && c <= 0xEFFFD)
}

///|
/// RFC 3987 §2.2 `iprivate`.
fn fmt_is_iprivate(ch : Char) -> Bool {
  let c = ch.to_int()
  (c >= 0xE000 && c <= 0xF8FF) ||
  (c >= 0xF0000 && c <= 0xFFFFD) ||
  (c >= 0x100000 && c <= 0x10FFFD)
}

///|
fn fmt_is_uri_unreserved(ch : Char) -> Bool {
  fmt_is_ascii_alnum(ch) || ch == '-' || ch == '.' || ch == '_' || ch == '~'
}

///|
fn fmt_is_uri_sub_delim(ch : Char) -> Bool {
  match ch {
    '!' | '$' | '&' | '\'' | '(' | ')' | '*' | '+' | ',' | ';' | '=' => true
    _ => false
  }
}

///|
/// Validates an RFC 3339 `full-date` over `chars[start..<end]`.
fn validate_format_date_chars(
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> Result[Unit, String] {
  if end - start != 10 {
    return Err("expected 10-character YYYY-MM-DD date")
  }
  if chars[start + 4] != '-' || chars[start + 7] != '-' {
    return Err("expected `-` separators in YYYY-MM-DD date")
  }
  let year = match fmt_parse_4digits(chars, start) {
    Some(y) => y
    None => return Err("invalid year in date")
  }
  let month = match fmt_parse_2digits(chars, start + 5) {
    Some(m) => m
    None => return Err("invalid month in date")
  }
  let day = match fmt_parse_2digits(chars, start + 8) {
    Some(d) => d
    None => return Err("invalid day in date")
  }
  if month < 1 || month > 12 {
    return Err("month out of range 01..12")
  }
  let is_leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
  let max_day = match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if is_leap { 29 } else { 28 }
    _ => 0
  }
  if day < 1 || day > max_day {
    return Err("day out of range for month")
  }
  Ok(())
}

///|
/// Validates an RFC 3339 `full-time` over `chars[start..<end]`.
fn validate_format_time_chars(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  if end - start < 9 {
    return Err("time value is too short")
  }
  if chars[start + 2] != ':' || chars[start + 5] != ':' {
    return Err("expected `:` separators in HH:MM:SS time")
  }
  let hh = match fmt_parse_2digits(chars, start) {
    Some(v) => v
    None => return Err("invalid hour in time")
  }
  let mm = match fmt_parse_2digits(chars, start + 3) {
    Some(v) => v
    None => return Err("invalid minute in time")
  }
  let ss = match fmt_parse_2digits(chars, start + 6) {
    Some(v) => v
    None => return Err("invalid second in time")
  }
  if hh < 0 || hh > 23 || mm < 0 || mm > 59 || ss < 0 || ss > 60 {
    return Err("time component out of range")
  }
  let mut i = start + 8
  if i < end && chars[i] == '.' {
    i += 1
    let frac_start = i
    let mut ticks = 0
    while i < end && fmt_is_ascii_digit(chars[i]) {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      i += 1
    }
    if i == frac_start {
      return Err("fractional seconds `.` must be followed by digits")
    }
  }
  if i >= end {
    return Err("missing mandatory time-offset")
  }
  let offset_min : Int32 = if chars[i] == 'Z' || chars[i] == 'z' {
    if i + 1 != end {
      return Err("unexpected trailing characters after time-offset")
    }
    0
  } else if chars[i] == '+' || chars[i] == '-' {
    let sign = chars[i]
    if i + 6 != end || chars[i + 3] != ':' {
      return Err("invalid numeric time-offset")
    }
    let oh = match fmt_parse_2digits(chars, i + 1) {
      Some(v) => v
      None => return Err("invalid hour in time-offset")
    }
    let om = match fmt_parse_2digits(chars, i + 4) {
      Some(v) => v
      None => return Err("invalid minute in time-offset")
    }
    if oh < 0 || oh > 23 || om < 0 || om > 59 {
      return Err("time-offset out of range")
    }
    if sign == '+' {
      oh * 60 + om
    } else {
      -(oh * 60 + om)
    }
  } else {
    return Err("invalid time-offset")
  }
  if ss == 60 {
    let utc_min = ((hh * 60 + mm - offset_min) % 1440 + 1440) % 1440
    if utc_min != 1439 {
      return Err("leap second :60 is only valid at UTC 23:59")
    }
  }
  Ok(())
}

///|
/// Validates an RFC 3339 `date-time`.
fn validate_format_date_time(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  if len < 20 {
    return Err("date-time value is too short")
  }
  match validate_format_date_chars(chars, 0, 10) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  if chars[10] != 'T' && chars[10] != 't' {
    return Err("expected `T` or `t` separator in date-time")
  }
  validate_format_time_chars(chars, 11, len, budget)
}

///|
fn fmt_scan_duration_digits_unit(
  chars : Array[Char],
  start : Int32,
  len : Int32,
  budget : @eval.EvalBudget,
) -> Result[(Char, Int32), String] raise SchemaError {
  let mut i = start
  let mut ticks = 0
  while i < len && fmt_is_ascii_digit(chars[i]) {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    i += 1
  }
  if i == start {
    return Err("expected digits in duration component")
  }
  if i >= len {
    return Err("missing duration designator after digits")
  }
  Ok((chars[i], i + 1))
}

///|
fn fmt_validate_dur_time(
  chars : Array[Char],
  start : Int32,
  len : Int32,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  if start >= len || chars[start] != 'T' {
    return Err("expected `T` in duration time part")
  }
  let (u1, i1) = match
    fmt_scan_duration_digits_unit(chars, start + 1, len, budget) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  match u1 {
    'H' => {
      if i1 == len {
        return Ok(())
      }
      let (u2, i2) = match
        fmt_scan_duration_digits_unit(chars, i1, len, budget) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      if u2 != 'M' {
        return Err("expected `M` after `H` in duration time part")
      }
      if i2 == len {
        return Ok(())
      }
      let (u3, i3) = match
        fmt_scan_duration_digits_unit(chars, i2, len, budget) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      if u3 != 'S' || i3 != len {
        return Err("expected `S` at end of duration time part")
      }
      Ok(())
    }
    'M' => {
      if i1 == len {
        return Ok(())
      }
      let (u2, i2) = match
        fmt_scan_duration_digits_unit(chars, i1, len, budget) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      if u2 != 'S' || i2 != len {
        return Err("expected `S` at end of duration time part")
      }
      Ok(())
    }
    'S' =>
      if i1 == len {
        Ok(())
      } else {
        Err("unexpected trailing characters after `S` in duration")
      }
    _ => Err("invalid duration time designator")
  }
}

///|
/// Validates an RFC 3339 Appendix A `duration`.
fn validate_format_duration(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  if len < 3 || chars[0] != 'P' {
    return Err("duration must begin with `P` followed by components")
  }
  if chars[1] == 'T' {
    return fmt_validate_dur_time(chars, 1, len, budget)
  }
  let (u1, i1) = match fmt_scan_duration_digits_unit(chars, 1, len, budget) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  match u1 {
    'W' =>
      if i1 == len {
        Ok(())
      } else {
        Err("duration week designator `W` cannot be combined with other parts")
      }
    'Y' => {
      if i1 == len {
        return Ok(())
      }
      if chars[i1] == 'T' {
        return fmt_validate_dur_time(chars, i1, len, budget)
      }
      let (u2, i2) = match
        fmt_scan_duration_digits_unit(chars, i1, len, budget) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      if u2 != 'M' {
        return Err("expected `M` or `T` after `Y` in duration")
      }
      if i2 == len {
        return Ok(())
      }
      if chars[i2] == 'T' {
        return fmt_validate_dur_time(chars, i2, len, budget)
      }
      let (u3, i3) = match
        fmt_scan_duration_digits_unit(chars, i2, len, budget) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      if u3 != 'D' {
        return Err("expected `D` or `T` after `M` in duration")
      }
      if i3 == len {
        Ok(())
      } else {
        fmt_validate_dur_time(chars, i3, len, budget)
      }
    }
    'M' => {
      if i1 == len {
        return Ok(())
      }
      if chars[i1] == 'T' {
        return fmt_validate_dur_time(chars, i1, len, budget)
      }
      let (u2, i2) = match
        fmt_scan_duration_digits_unit(chars, i1, len, budget) {
        Ok(p) => p
        Err(e) => return Err(e)
      }
      if u2 != 'D' {
        return Err("expected `D` or `T` after `M` in duration")
      }
      if i2 == len {
        Ok(())
      } else {
        fmt_validate_dur_time(chars, i2, len, budget)
      }
    }
    'D' =>
      if i1 == len {
        Ok(())
      } else {
        fmt_validate_dur_time(chars, i1, len, budget)
      }
    _ => Err("invalid duration date designator")
  }
}

///|
/// Validates an RFC 4122 / RFC 9562 canonical 36-byte UUID string.
fn validate_format_uuid(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  if chars.length() != 36 {
    return Err("expected 36-character UUID")
  }
  for i in 0..<36 {
    let ch = chars[i]
    if i == 8 || i == 13 || i == 18 || i == 23 {
      if ch != '-' {
        return Err("expected `-` separator in UUID")
      }
    } else if !fmt_is_ascii_hex(ch) {
      return Err("invalid hex digit in UUID")
    }
  }
  Ok(())
}

///|
/// Validates a strict dotted-quad IPv4 address over `chars[start..<end]`.
fn validate_format_ipv4_chars(
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> Result[Unit, String] {
  if start >= end {
    return Err("empty IPv4 address")
  }
  let mut i = start
  let mut octets = 0
  while i < end {
    let oct_start = i
    let mut val = 0
    while i < end && chars[i] != '.' {
      let ch = chars[i]
      if !fmt_is_ascii_digit(ch) {
        return Err("invalid character in IPv4 octet")
      }
      if i - oct_start >= 3 {
        return Err("IPv4 octet has too many digits")
      }
      val = val * 10 + (ch.to_int() - 48)
      i += 1
    }
    let oct_len = i - oct_start
    if oct_len == 0 {
      return Err("empty IPv4 octet")
    }
    if oct_len > 1 && chars[oct_start] == '0' {
      return Err("leading zero in IPv4 octet")
    }
    if val > 255 {
      return Err("IPv4 octet exceeds 255")
    }
    octets += 1
    if i < end {
      if octets >= 4 {
        return Err("too many octets in IPv4 address")
      }
      i += 1
      if i == end {
        return Err("trailing `.` in IPv4 address")
      }
    }
  }
  if octets != 4 {
    return Err("IPv4 address must have exactly 4 octets")
  }
  Ok(())
}

///|
fn fmt_parse_ipv6_side(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  allow_ipv4 : Bool,
  budget : @eval.EvalBudget,
) -> Result[Int32, String] raise SchemaError {
  if start == end {
    return Ok(0)
  }
  if chars[start] == ':' || chars[end - 1] == ':' {
    return Err("unexpected `:` boundary in IPv6 address")
  }
  let mut i = start
  let mut groups = 0
  let mut ticks = 0
  while i < end {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let seg_start = i
    let mut has_dot = false
    while i < end && chars[i] != ':' {
      if chars[i] == '.' {
        has_dot = true
      }
      i += 1
    }
    let seg_len = i - seg_start
    if seg_len == 0 {
      return Err("unexpected empty segment in IPv6 address")
    }
    let is_last = i == end
    if has_dot {
      if !allow_ipv4 || !is_last {
        return Err("embedded IPv4 in IPv6 is only valid as trailing segment")
      }
      match validate_format_ipv4_chars(chars, seg_start, i) {
        Err(e) => return Err(e)
        Ok(_) => groups += 2
      }
    } else {
      if seg_len > 4 {
        return Err("IPv6 hex group exceeds 4 digits")
      }
      for j in seg_start..<i {
        if !fmt_is_ascii_hex(chars[j]) {
          return Err("invalid hex character in IPv6 group")
        }
      }
      groups += 1
    }
    if i < end {
      i += 1
    }
  }
  Ok(groups)
}

///|
/// Validates a strict RFC 4291 ASCII IPv6 address over `chars[start..<end]`.
fn validate_format_ipv6_chars(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  if start >= end {
    return Err("empty IPv6 address")
  }
  let mut dcolon_idx : Int32 = -1
  let mut i = start
  let mut ticks = 0
  while i + 1 < end {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    if chars[i] == ':' && chars[i + 1] == ':' {
      if i + 2 < end && chars[i + 2] == ':' {
        return Err("triple `:::` is invalid in IPv6 address")
      }
      if dcolon_idx >= 0 {
        return Err("multiple `::` compressions in IPv6 address")
      }
      dcolon_idx = i
      i += 2
    } else {
      i += 1
    }
  }
  if dcolon_idx < 0 {
    let groups = match fmt_parse_ipv6_side(chars, start, end, true, budget) {
      Ok(g) => g
      Err(e) => return Err(e)
    }
    if groups != 8 {
      return Err("uncompressed IPv6 address must have 8 groups")
    }
    Ok(())
  } else {
    let left = match
      fmt_parse_ipv6_side(chars, start, dcolon_idx, false, budget) {
      Ok(g) => g
      Err(e) => return Err(e)
    }
    let right = match
      fmt_parse_ipv6_side(chars, dcolon_idx + 2, end, true, budget) {
      Ok(g) => g
      Err(e) => return Err(e)
    }
    if left + right >= 8 {
      return Err("compressed IPv6 `::` must elide at least one 16-bit group")
    }
    Ok(())
  }
}

///|
fn fmt_is_email_atext(ch : Char) -> Bool {
  fmt_is_ascii_alnum(ch) ||
  (match ch {
    '!'
    | '#'
    | '$'
    | '%'
    | '&'
    | '\''
    | '*'
    | '+'
    | '-'
    | '/'
    | '='
    | '?'
    | '^'
    | '_'
    | '`'
    | '{'
    | '|'
    | '}'
    | '~' => true
    _ => false
  })
}

///|
fn fmt_is_qtext_smtp(ch : Char) -> Bool {
  let code = ch.to_int()
  (code >= 0x20 && code <= 0x21) ||
  (code >= 0x23 && code <= 0x5B) ||
  (code >= 0x5D && code <= 0x7E)
}

///|
/// Validates a strict RFC 5321 ASCII `Mailbox`.
fn validate_format_email(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  if len < 3 {
    return Err("email is too short")
  }
  let mut i = 0
  let mut ticks = 0
  if chars[0] == '"' {
    i = 1
    let mut closed = false
    while i < len {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      let ch = chars[i]
      if ch == '"' {
        closed = true
        i += 1
        break
      } else if ch == '\\' {
        if i + 1 >= len {
          return Err("dangling escape in quoted email local-part")
        }
        let next_code = chars[i + 1].to_int()
        if next_code < 0x20 || next_code > 0x7E {
          return Err("invalid quoted-pair in email local-part")
        }
        i += 2
      } else if fmt_is_qtext_smtp(ch) {
        i += 1
      } else {
        return Err("invalid character in quoted email local-part")
      }
    }
    if !closed {
      return Err("unclosed quoted email local-part")
    }
  } else {
    let mut prev_dot = true
    while i < len && chars[i] != '@' {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      let ch = chars[i]
      if ch == '.' {
        if prev_dot {
          return Err("invalid `.` placement in email local-part")
        }
        prev_dot = true
      } else if fmt_is_email_atext(ch) {
        prev_dot = false
      } else {
        return Err("invalid character in email local-part")
      }
      i += 1
    }
    if prev_dot {
      return Err("empty or trailing `.` in email local-part")
    }
  }
  if i >= len || chars[i] != '@' {
    return Err("expected `@` separating email local-part and domain")
  }
  let dom_start = i + 1
  let dom_len = len - dom_start
  if dom_len < 1 {
    return Err("empty email domain")
  }
  if chars[dom_start] == '[' {
    if dom_len < 2 || chars[len - 1] != ']' {
      return Err("unclosed address-literal in email domain")
    }
    let lit_start = dom_start + 1
    let lit_end = len - 1
    let lit_len = lit_end - lit_start
    if lit_len >= 5 &&
      (chars[lit_start] == 'i' || chars[lit_start] == 'I') &&
      (chars[lit_start + 1] == 'p' || chars[lit_start + 1] == 'P') &&
      (chars[lit_start + 2] == 'v' || chars[lit_start + 2] == 'V') &&
      chars[lit_start + 3] == '6' &&
      chars[lit_start + 4] == ':' {
      validate_format_ipv6_chars(chars, lit_start + 5, lit_end, budget)
    } else {
      validate_format_ipv4_chars(chars, lit_start, lit_end)
    }
  } else {
    if dom_len > 253 {
      return Err("email domain exceeds 253 ASCII characters")
    }
    let mut j = dom_start
    while j < len {
      let lbl_start = j
      while j < len && chars[j] != '.' {
        ticks += 1
        if ticks >= JSON_SCAN_STEP_STRIDE {
          ticks = 0
          fmt_charge_step(budget)
        }
        let ch = chars[j]
        if !(fmt_is_ascii_alnum(ch) || ch == '-') {
          return Err("invalid character in email domain label")
        }
        j += 1
      }
      let lbl_len = j - lbl_start
      if lbl_len < 1 || lbl_len > 63 {
        return Err("email domain label length must be 1..63")
      }
      if chars[lbl_start] == '-' || chars[j - 1] == '-' {
        return Err("email domain label cannot begin or end with `-`")
      }
      if j < len {
        j += 1
        if j == len {
          return Err("trailing `.` in email domain")
        }
      }
    }
    Ok(())
  }
}

///|
fn fmt_is_uri_or_iri_unreserved(ch : Char, allow_iri : Bool) -> Bool {
  fmt_is_uri_unreserved(ch) || (allow_iri && fmt_is_ucschar(ch))
}

///|
fn fmt_scan_uri_segment(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  allow_iri : Bool,
  allow_colon : Bool,
  allow_at : Bool,
  allow_slash : Bool,
  allow_question : Bool,
  allow_iprivate : Bool,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  let mut i = start
  let mut ticks = 0
  while i < end {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let ch = chars[i]
    if ch == '%' {
      if !fmt_is_pct_encoded_at(chars, i, end) {
        return Err("invalid percent-encoding")
      }
      i += 3
    } else if fmt_is_uri_or_iri_unreserved(ch, allow_iri) ||
      fmt_is_uri_sub_delim(ch) ||
      (allow_colon && ch == ':') ||
      (allow_at && ch == '@') ||
      (allow_slash && ch == '/') ||
      (allow_question && ch == '?') ||
      (allow_iprivate && fmt_is_iprivate(ch)) {
      i += 1
    } else {
      return Err("invalid character `\{ch}` in URI/IRI")
    }
  }
  Ok(())
}

///|
fn fmt_validate_ip_literal(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  if start >= end {
    return Err("empty IP-literal")
  }
  if chars[start] == 'v' || chars[start] == 'V' {
    let mut i = start + 1
    while i < end && fmt_is_ascii_hex(chars[i]) {
      i += 1
    }
    if i == start + 1 || i >= end || chars[i] != '.' {
      return Err("invalid IPvFuture literal")
    }
    i += 1
    if i >= end {
      return Err("empty IPvFuture body")
    }
    let mut ticks = 0
    while i < end {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      let ch = chars[i]
      if !(fmt_is_uri_unreserved(ch) || fmt_is_uri_sub_delim(ch) || ch == ':') {
        return Err("invalid character in IPvFuture literal")
      }
      i += 1
    }
    Ok(())
  } else {
    validate_format_ipv6_chars(chars, start, end, budget)
  }
}

///|
fn fmt_validate_uri_authority(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  allow_iri : Bool,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  let mut at_idx : Int32 = -1
  for i in start..<end {
    if chars[i] == '@' {
      if at_idx >= 0 {
        return Err("multiple `@` characters in URI authority")
      }
      at_idx = i
    }
  }
  let host_start = if at_idx >= 0 {
    match
      fmt_scan_uri_segment(
        chars, start, at_idx, allow_iri, true, false, false, false, false, budget,
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    at_idx + 1
  } else {
    start
  }
  if host_start >= end {
    return Ok(())
  }
  if chars[host_start] == '[' {
    let mut close_idx : Int32 = -1
    for i in (host_start + 1)..<end {
      if chars[i] == ']' {
        close_idx = i
        break
      }
    }
    if close_idx < 0 {
      return Err("unclosed `[` in IP-literal host")
    }
    match fmt_validate_ip_literal(chars, host_start + 1, close_idx, budget) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    let rem_start = close_idx + 1
    if rem_start < end {
      if chars[rem_start] != ':' {
        return Err("unexpected character after IP-literal host")
      }
      for j in (rem_start + 1)..<end {
        if !fmt_is_ascii_digit(chars[j]) {
          return Err("invalid port digit in URI authority")
        }
      }
    }
    Ok(())
  } else {
    let mut colon_idx : Int32 = -1
    for i in host_start..<end {
      if chars[i] == ':' {
        colon_idx = i
        break
      }
    }
    let host_end = if colon_idx >= 0 { colon_idx } else { end }
    match
      fmt_scan_uri_segment(
        chars, host_start, host_end, allow_iri, false, false, false, false, false,
        budget,
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    if colon_idx >= 0 {
      for j in (colon_idx + 1)..<end {
        if !fmt_is_ascii_digit(chars[j]) {
          return Err("invalid port digit in URI authority")
        }
      }
    }
    Ok(())
  }
}

///|
/// Unified RFC 3986 (`uri`, `uri-reference`) & RFC 3987 (`iri`, `iri-reference`)
/// validator.
fn validate_format_uri_or_iri(
  s : String,
  require_scheme : Bool,
  allow_iri : Bool,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  let mut hash_idx : Int32 = -1
  let mut q_idx : Int32 = -1
  let mut ticks = 0
  for i in 0..<len {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let ch = chars[i]
    if ch == '#' && hash_idx < 0 {
      hash_idx = i
    } else if ch == '?' && q_idx < 0 && hash_idx < 0 {
      q_idx = i
    }
  }
  let before_hash_end = if hash_idx >= 0 { hash_idx } else { len }
  let before_query_end = if q_idx >= 0 { q_idx } else { before_hash_end }
  let mut colon_idx : Int32 = -1
  let mut slash_idx : Int32 = -1
  for i in 0..<before_query_end {
    let ch = chars[i]
    if ch == '/' && slash_idx < 0 {
      slash_idx = i
    } else if ch == ':' && colon_idx < 0 {
      colon_idx = i
    }
  }
  let has_scheme = colon_idx >= 0 && (slash_idx < 0 || colon_idx < slash_idx)
  if require_scheme && !has_scheme {
    return Err("missing scheme")
  }
  let hier_start : Int32 = if has_scheme {
    if colon_idx == 0 || !fmt_is_ascii_alpha(chars[0]) {
      return Err("invalid scheme")
    }
    for j in 1..<colon_idx {
      let ch = chars[j]
      if !(fmt_is_ascii_alnum(ch) || ch == '+' || ch == '-' || ch == '.') {
        return Err("invalid scheme character")
      }
    }
    colon_idx + 1
  } else {
    0
  }
  if before_query_end - hier_start >= 2 &&
    chars[hier_start] == '/' &&
    chars[hier_start + 1] == '/' {
    let mut auth_end = before_query_end
    for j in (hier_start + 2)..<before_query_end {
      if chars[j] == '/' {
        auth_end = j
        break
      }
    }
    match
      fmt_validate_uri_authority(
        chars,
        hier_start + 2,
        auth_end,
        allow_iri,
        budget,
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    match
      fmt_scan_uri_segment(
        chars, auth_end, before_query_end, allow_iri, true, true, true, false, false,
        budget,
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  } else {
    match
      fmt_scan_uri_segment(
        chars, hier_start, before_query_end, allow_iri, true, true, true, false,
        false, budget,
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  }
  if q_idx >= 0 {
    match
      fmt_scan_uri_segment(
        chars,
        q_idx + 1,
        before_hash_end,
        allow_iri,
        true,
        true,
        true,
        true,
        allow_iri,
        budget,
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  }
  if hash_idx >= 0 {
    match
      fmt_scan_uri_segment(
        chars,
        hash_idx + 1,
        len,
        allow_iri,
        true,
        true,
        true,
        true,
        false,
        budget,
      ) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn fmt_is_uri_template_literal(ch : Char) -> Bool {
  let c = ch.to_int()
  c == 0x21 ||
  (c >= 0x23 && c <= 0x24) ||
  (c >= 0x26 && c <= 0x3B) ||
  c == 0x3D ||
  (c >= 0x3F && c <= 0x5B) ||
  c == 0x5D ||
  c == 0x5F ||
  (c >= 0x61 && c <= 0x7A) ||
  c == 0x7E ||
  fmt_is_ucschar(ch) ||
  fmt_is_iprivate(ch)
}

///|
fn fmt_validate_uri_template_varspec(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  if start >= end {
    return Err("empty varspec in uri-template expression")
  }
  let mut i = start
  let mut ticks = 0
  let mut seg_has_char = false
  while i < end && chars[i] != ':' && chars[i] != '*' {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let ch = chars[i]
    if ch == '.' {
      if !seg_has_char {
        return Err("invalid `.` in uri-template varname")
      }
      seg_has_char = false
      i += 1
    } else if ch == '%' {
      if !fmt_is_pct_encoded_at(chars, i, end) {
        return Err("invalid percent-encoding in uri-template varname")
      }
      seg_has_char = true
      i += 3
    } else if fmt_is_ascii_alnum(ch) || ch == '_' {
      seg_has_char = true
      i += 1
    } else {
      return Err("invalid character in uri-template varname")
    }
  }
  if !seg_has_char {
    return Err("empty or trailing `.` in uri-template varname")
  }
  if i == end {
    return Ok(())
  }
  if chars[i] == '*' {
    if i + 1 != end {
      return Err("unexpected characters after `*` modifier in uri-template")
    }
    return Ok(())
  }
  if chars[i] == ':' {
    i += 1
    let dlen = end - i
    if dlen < 1 || dlen > 4 {
      return Err("uri-template prefix length must be 1..4 digits (1..9999)")
    }
    if chars[i] < '1' || chars[i] > '9' {
      return Err("uri-template prefix length must start with 1..9")
    }
    for j in (i + 1)..<end {
      if !fmt_is_ascii_digit(chars[j]) {
        return Err("invalid digit in uri-template prefix length")
      }
    }
    return Ok(())
  }
  Err("invalid uri-template varspec modifier")
}

///|
/// Validates an RFC 6570 URI Template.
fn validate_format_uri_template(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  let mut i = 0
  let mut ticks = 0
  while i < len {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    let ch = chars[i]
    if ch == '%' {
      if !fmt_is_pct_encoded_at(chars, i, len) {
        return Err("invalid percent-encoding in uri-template")
      }
      i += 3
    } else if ch == '}' {
      return Err("unmatched `}` in uri-template")
    } else if ch == '{' {
      i += 1
      let expr_start = i
      let mut close_idx : Int32 = -1
      while i < len {
        ticks += 1
        if ticks >= JSON_SCAN_STEP_STRIDE {
          ticks = 0
          fmt_charge_step(budget)
        }
        if chars[i] == '{' {
          return Err("nested `{` inside uri-template expression")
        }
        if chars[i] == '}' {
          close_idx = i
          break
        }
        i += 1
      }
      if close_idx < 0 {
        return Err("unclosed `{` in uri-template")
      }
      if close_idx == expr_start {
        return Err("empty `{}` expression in uri-template")
      }
      let mut cur = expr_start
      match chars[cur] {
        '+' | '#' | '.' | '/' | ';' | '?' | '&' => cur += 1
        _ => ()
      }
      if cur >= close_idx {
        return Err("missing variable-list in uri-template expression")
      }
      while cur < close_idx {
        let mut comma_idx = close_idx
        for j in cur..<close_idx {
          if chars[j] == ',' {
            comma_idx = j
            break
          }
        }
        match fmt_validate_uri_template_varspec(chars, cur, comma_idx, budget) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
        if comma_idx < close_idx {
          cur = comma_idx + 1
          if cur == close_idx {
            return Err("trailing `,` in uri-template expression")
          }
        } else {
          cur = close_idx
        }
      }
      i = close_idx + 1
    } else if fmt_is_uri_template_literal(ch) {
      i += 1
    } else {
      return Err("invalid character `\{ch}` in uri-template")
    }
  }
  Ok(())
}

///|
/// Validates an RFC 6901 JSON Pointer over `chars[start..<end]`.
fn validate_format_json_pointer_chars(
  chars : Array[Char],
  start : Int32,
  end : Int32,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  if start == end {
    return Ok(())
  }
  if chars[start] != '/' {
    return Err("non-empty json-pointer must start with `/`")
  }
  let mut i = start + 1
  let mut ticks = 0
  while i < end {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      fmt_charge_step(budget)
    }
    if chars[i] == '~' {
      if i + 1 >= end || (chars[i + 1] != '0' && chars[i + 1] != '1') {
        return Err("`~` in json-pointer must be followed by `0` or `1`")
      }
      i += 2
    } else {
      i += 1
    }
  }
  Ok(())
}

///|
/// Validates a Relative JSON Pointer (`0` or `[1-9][0-9]*` followed by `#` or
/// a valid RFC 6901 `json-pointer`).
fn validate_format_relative_json_pointer(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 {
    return Err("empty relative-json-pointer")
  }
  let mut i = 0
  if chars[0] == '0' {
    i = 1
  } else if chars[0] >= '1' && chars[0] <= '9' {
    i = 1
    let mut ticks = 0
    while i < len && fmt_is_ascii_digit(chars[i]) {
      ticks += 1
      if ticks >= JSON_SCAN_STEP_STRIDE {
        ticks = 0
        fmt_charge_step(budget)
      }
      i += 1
    }
  } else {
    return Err("relative-json-pointer must begin with non-negative integer")
  }
  if i < len && chars[i] == '#' {
    if i + 1 != len {
      return Err("unexpected characters after `#` in relative-json-pointer")
    }
    return Ok(())
  }
  validate_format_json_pointer_chars(chars, i, len, budget)
}

///|
priv enum RegexClassPrev {
  Start
  Literal(Int32)
  AfterRange
  ClassEscape
}

///|
priv struct FormatRegexParser {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut ticks : Int32
  mut num_captures : Int32
  mut max_backref : Int32
  declared_names : Map[String, Bool]
  referenced_names : Array[String]
  budget : @eval.EvalBudget
}

///|
fn FormatRegexParser::charge(
  self : FormatRegexParser,
) -> Unit raise SchemaError {
  self.ticks += 1
  if self.ticks >= JSON_SCAN_STEP_STRIDE {
    self.ticks = 0
    fmt_charge_step(self.budget)
  }
}

///|
fn fmt_is_ecma_binary_property(name : String) -> Bool {
  match name {
    "ASCII"
    | "ASCII_Hex_Digit"
    | "AHex"
    | "Alphabetic"
    | "Alpha"
    | "Any"
    | "Assigned"
    | "Bidi_Control"
    | "Bidi_C"
    | "Bidi_Mirrored"
    | "Bidi_M"
    | "Case_Ignorable"
    | "CI"
    | "Cased"
    | "Changes_When_Casefolded"
    | "CWCF"
    | "Changes_When_Casemapped"
    | "CWCM"
    | "Changes_When_Lowercased"
    | "CWL"
    | "Changes_When_NFKC_Casefolded"
    | "CWKCF"
    | "Changes_When_Titlecased"
    | "CWT"
    | "Changes_When_Uppercased"
    | "CWU"
    | "Dash"
    | "Default_Ignorable_Code_Point"
    | "DI"
    | "Deprecated"
    | "Dep"
    | "Diacritic"
    | "Dia"
    | "Emoji"
    | "Emoji_Component"
    | "EComp"
    | "Emoji_Modifier"
    | "EMod"
    | "Emoji_Modifier_Base"
    | "EBase"
    | "Emoji_Presentation"
    | "EPres"
    | "Extended_Pictographic"
    | "ExtPict"
    | "Extender"
    | "Ext"
    | "Grapheme_Base"
    | "Gr_Base"
    | "Grapheme_Extend"
    | "Gr_Ext"
    | "Hex_Digit"
    | "Hex"
    | "IDS_Binary_Operator"
    | "IDSB"
    | "IDS_Trinary_Operator"
    | "IDST"
    | "ID_Continue"
    | "IDC"
    | "ID_Start"
    | "IDS"
    | "Ideographic"
    | "Ideo"
    | "Join_Control"
    | "Join_C"
    | "Logical_Order_Exception"
    | "LOE"
    | "Lowercase"
    | "Lower"
    | "Math"
    | "Noncharacter_Code_Point"
    | "NChar"
    | "Pattern_Syntax"
    | "Pat_Syn"
    | "Pattern_White_Space"
    | "Pat_WS"
    | "Quotation_Mark"
    | "QMark"
    | "Radical"
    | "Regional_Indicator"
    | "RI"
    | "Sentence_Terminal"
    | "STerm"
    | "Soft_Dotted"
    | "SD"
    | "Terminal_Punctuation"
    | "Term"
    | "Unified_Ideograph"
    | "UIdeo"
    | "Uppercase"
    | "Upper"
    | "Variation_Selector"
    | "VS"
    | "White_Space"
    | "space"
    | "XID_Continue"
    | "XIDC"
    | "XID_Start"
    | "XIDS" => true
    _ => false
  }
}

///|
fn fmt_is_ecma_syntax_char(ch : Char) -> Bool {
  match ch {
    '^'
    | '$'
    | '\\'
    | '.'
    | '*'
    | '+'
    | '?'
    | '('
    | ')'
    | '['
    | ']'
    | '{'
    | '}'
    | '|' => true
    _ => false
  }
}

///|
fn FormatRegexParser::parse_hex_digits_exact(
  self : FormatRegexParser,
  count : Int32,
) -> Result[Int32, String] {
  if self.pos + count > self.len {
    return Err("incomplete hex escape in regex")
  }
  let mut val = 0
  for _ in 0..<count {
    match fmt_hex_val(self.chars[self.pos]) {
      Some(d) => {
        val = val * 16 + d
        self.pos += 1
      }
      None => return Err("invalid hex digit in regex escape")
    }
  }
  Ok(val)
}

///|
fn FormatRegexParser::parse_braced_unicode_escape(
  self : FormatRegexParser,
) -> Result[Int32, String] raise SchemaError {
  // Caller verified `chars[pos] == '{'`
  self.pos += 1
  let mut val = 0
  let mut digits = 0
  while self.pos < self.len {
    self.charge()
    let ch = self.chars[self.pos]
    if ch == '}' {
      if digits == 0 {
        return Err("empty `\\u{}` escape in regex")
      }
      self.pos += 1
      return Ok(val)
    }
    match fmt_hex_val(ch) {
      Some(d) => {
        digits += 1
        val = val * 16 + d
        if val > 0x10FFFF {
          return Err("Unicode code point in `\\u{...}` exceeds 0x10FFFF")
        }
        self.pos += 1
      }
      None => return Err("invalid hex digit in `\\u{...}` regex escape")
    }
  }
  Err("unclosed `\\u{...` escape in regex")
}

///|
fn FormatRegexParser::parse_unicode_escape_cp(
  self : FormatRegexParser,
) -> Result[Int32, String] raise SchemaError {
  if self.pos < self.len && self.chars[self.pos] == '{' {
    self.parse_braced_unicode_escape()
  } else {
    self.parse_hex_digits_exact(4)
  }
}

///|
fn FormatRegexParser::parse_unicode_property(
  self : FormatRegexParser,
) -> Result[Unit, String] raise SchemaError {
  if self.pos >= self.len || self.chars[self.pos] != '{' {
    return Err("`\\p` / `\\P` escape must be followed by `{...}`")
  }
  self.pos += 1
  let body = StringBuilder()
  let mut eq_count = 0
  let mut eq_idx : Int32 = -1
  let mut body_len = 0
  let mut closed = false
  while self.pos < self.len {
    self.charge()
    let ch = self.chars[self.pos]
    if ch == '}' {
      self.pos += 1
      closed = true
      break
    }
    if ch == '=' {
      eq_count += 1
      if eq_idx < 0 {
        eq_idx = body_len
      }
    } else if !(fmt_is_ascii_alnum(ch) || ch == '_') {
      return Err("invalid character `\{ch}` in Unicode property escape")
    }
    body.write_char(ch)
    body_len += 1
    self.pos += 1
  }
  if !closed {
    return Err("unclosed Unicode property escape `\\p{...`")
  }
  if body_len == 0 || eq_count > 1 {
    return Err("invalid Unicode property escape")
  }
  let s = body.to_string()
  if eq_count == 1 {
    let chars = s.to_array()
    let key = chars_slice_to_string(chars, 0, eq_idx)
    let value = chars_slice_to_string(chars, eq_idx + 1, body_len)
    match key {
      "General_Category" | "gc" =>
        if ecma_general_category_to_re2(value) is None {
          return Err("unknown Unicode General_Category `\{value}`")
        }
      "Script" | "sc" | "Script_Extensions" | "scx" =>
        if ecma_script_to_re2(value) is None {
          return Err("unknown Unicode Script `\{value}`")
        }
      _ => return Err("unknown Unicode property name `\{key}`")
    }
  } else if !fmt_is_ecma_binary_property(s) &&
    ecma_general_category_to_re2(s) is None {
    return Err("unknown Unicode property `\{s}`")
  }
  Ok(())
}

///|
fn FormatRegexParser::parse_group_name(
  self : FormatRegexParser,
) -> Result[String, String] raise SchemaError {
  let buf = StringBuilder()
  let mut first = true
  while self.pos < self.len {
    self.charge()
    let ch = self.chars[self.pos]
    if ch == '>' {
      if first {
        return Err("empty capture group name")
      }
      self.pos += 1
      return Ok(buf.to_string())
    }
    if ch == '\\' {
      if self.pos + 1 >= self.len || self.chars[self.pos + 1] != 'u' {
        return Err("invalid escape in capture group name")
      }
      self.pos += 2
      let cp = match self.parse_unicode_escape_cp() {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      let uch = Int32::unsafe_to_char(cp)
      let ok = if first {
        fmt_is_ascii_alpha(uch) ||
        uch == '_' ||
        uch == '$' ||
        (cp >= 0x80 && cp < 0xD800) ||
        cp > 0xDFFF
      } else {
        fmt_is_ascii_alnum(uch) ||
        uch == '_' ||
        uch == '$' ||
        cp == 0x200C ||
        cp == 0x200D ||
        (cp >= 0x80 && cp < 0xD800) ||
        cp > 0xDFFF
      }
      if !ok {
        return Err("invalid Unicode character in capture group name")
      }
      buf.write_char(uch)
    } else {
      let cp = ch.to_int()
      let ok = if first {
        fmt_is_ascii_alpha(ch) || ch == '_' || ch == '$' || cp >= 0x80
      } else {
        fmt_is_ascii_alnum(ch) ||
        ch == '_' ||
        ch == '$' ||
        cp == 0x200C ||
        cp == 0x200D ||
        cp >= 0x80
      }
      if !ok {
        return Err("invalid character `\{ch}` in capture group name")
      }
      buf.write_char(ch)
      self.pos += 1
    }
    first = false
  }
  Err("unclosed capture group name `<...`")
}

///|
fn FormatRegexParser::parse_char_class_atom(
  self : FormatRegexParser,
) -> Result[Int32?, String] raise SchemaError {
  self.charge()
  let ch = self.chars[self.pos]
  if ch != '\\' {
    self.pos += 1
    return Ok(Some(ch.to_int()))
  }
  if self.pos + 1 >= self.len {
    return Err("trailing `\\` inside character class")
  }
  let esc = self.chars[self.pos + 1]
  self.pos += 2
  match esc {
    'b' => Ok(Some(0x08))
    'f' => Ok(Some(0x0C))
    'n' => Ok(Some(0x0A))
    'r' => Ok(Some(0x0D))
    't' => Ok(Some(0x09))
    'v' => Ok(Some(0x0B))
    '0' =>
      if self.pos < self.len && fmt_is_ascii_digit(self.chars[self.pos]) {
        Err("octal escape `\\0...` is invalid in ECMA-262 regex")
      } else {
        Ok(Some(0))
      }
    'd' | 'D' | 's' | 'S' | 'w' | 'W' => Ok(None)
    'p' | 'P' => {
      match self.parse_unicode_property() {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
      Ok(None)
    }
    'c' => {
      if self.pos >= self.len || !fmt_is_ascii_alpha(self.chars[self.pos]) {
        return Err("invalid control escape `\\c` inside character class")
      }
      let c = self.chars[self.pos]
      self.pos += 1
      Ok(Some(c.to_int() % 32))
    }
    'x' =>
      match self.parse_hex_digits_exact(2) {
        Ok(v) => Ok(Some(v))
        Err(e) => Err(e)
      }
    'u' =>
      match self.parse_unicode_escape_cp() {
        Ok(v) => Ok(Some(v))
        Err(e) => Err(e)
      }
    '/' | '-' => Ok(Some(esc.to_int()))
    _ =>
      if fmt_is_ecma_syntax_char(esc) {
        Ok(Some(esc.to_int()))
      } else {
        Err("invalid escape `\\\{esc}` inside character class")
      }
  }
}

///|
fn FormatRegexParser::parse_char_class(
  self : FormatRegexParser,
) -> Result[Unit, String] raise SchemaError {
  self.pos += 1 // consume '['
  if self.pos < self.len && self.chars[self.pos] == '^' {
    self.pos += 1
  }
  let mut prev : RegexClassPrev = Start
  let mut pending_dash = false
  let mut range_lo = 0
  while self.pos < self.len {
    self.charge()
    let ch = self.chars[self.pos]
    if ch == ']' {
      self.pos += 1
      return Ok(())
    }
    if ch == '-' && !pending_dash {
      let at_end = self.pos + 1 < self.len && self.chars[self.pos + 1] == ']'
      if at_end {
        self.pos += 1
        prev = Literal('-'.to_int())
        continue
      }
      match prev {
        Start | AfterRange => {
          self.pos += 1
          prev = Literal('-'.to_int())
          continue
        }
        ClassEscape =>
          return Err("character class escape cannot be a range endpoint")
        Literal(lo) => {
          pending_dash = true
          range_lo = lo
          self.pos += 1
          continue
        }
      }
    }
    let atom_cp = match self.parse_char_class_atom() {
      Ok(cp) => cp
      Err(e) => return Err(e)
    }
    if pending_dash {
      match atom_cp {
        Some(hi) => {
          if range_lo > hi {
            return Err("character class range out of order")
          }
          pending_dash = false
          prev = AfterRange
        }
        None => return Err("character class escape cannot be a range endpoint")
      }
    } else {
      prev = match atom_cp {
        Some(cp) => Literal(cp)
        None => ClassEscape
      }
    }
  }
  Err("unclosed character class `[`")
}

///|
fn FormatRegexParser::parse_quantifier_digits(
  self : FormatRegexParser,
) -> BigInt? {
  let start = self.pos
  let mut val = 0N
  while self.pos < self.len && fmt_is_ascii_digit(self.chars[self.pos]) {
    val = val * 10N + BigInt::from_int(self.chars[self.pos].to_int() - 48)
    self.pos += 1
  }
  if self.pos == start {
    None
  } else {
    Some(val)
  }
}

///|
fn FormatRegexParser::parse_optional_quantifier(
  self : FormatRegexParser,
  allow_quantifier : Bool,
) -> Result[Unit, String] {
  if self.pos >= self.len {
    return Ok(())
  }
  let ch = self.chars[self.pos]
  match ch {
    '*' | '+' | '?' => {
      if !allow_quantifier {
        return Err("assertion cannot be quantified")
      }
      self.pos += 1
      if self.pos < self.len && self.chars[self.pos] == '?' {
        self.pos += 1
      }
      Ok(())
    }
    '{' => {
      if !allow_quantifier {
        return Err("assertion cannot be quantified")
      }
      self.pos += 1
      let min_v = match self.parse_quantifier_digits() {
        Some(n) => n
        None => return Err("invalid quantifier `{...}`")
      }
      if self.pos >= self.len {
        return Err("unclosed quantifier `{...`")
      }
      if self.chars[self.pos] == ',' {
        self.pos += 1
        if self.pos >= self.len {
          return Err("unclosed quantifier `{...`")
        }
        if self.chars[self.pos] == '}' {
          self.pos += 1
        } else {
          let max_v = match self.parse_quantifier_digits() {
            Some(m) => m
            None => return Err("invalid upper bound in quantifier `{n,m}`")
          }
          if max_v < min_v {
            return Err("quantifier numbers out of order")
          }
          if self.pos >= self.len || self.chars[self.pos] != '}' {
            return Err("unclosed quantifier `{...`")
          }
          self.pos += 1
        }
      } else if self.chars[self.pos] == '}' {
        self.pos += 1
      } else {
        return Err("invalid quantifier `{...}`")
      }
      if self.pos < self.len && self.chars[self.pos] == '?' {
        self.pos += 1
      }
      Ok(())
    }
    _ => Ok(())
  }
}

///|
/// Parses an escape outside `[...]`. Returns `true` if the escape is an
/// assertion (`\b` / `\B`), `false` if it is a quantifiable atom.
fn FormatRegexParser::parse_escape_outside(
  self : FormatRegexParser,
) -> Result[Bool, String] raise SchemaError {
  if self.pos + 1 >= self.len {
    return Err("trailing `\\` in regex")
  }
  let esc = self.chars[self.pos + 1]
  self.pos += 2
  match esc {
    'b' | 'B' => Ok(true)
    'd' | 'D' | 's' | 'S' | 'w' | 'W' | 'f' | 'n' | 'r' | 't' | 'v' => Ok(false)
    '0' =>
      if self.pos < self.len && fmt_is_ascii_digit(self.chars[self.pos]) {
        Err("octal escape `\\0...` is invalid in ECMA-262 regex")
      } else {
        Ok(false)
      }
    '1' | '2' | '3' | '4' | '5' | '6' | '7' | '8' | '9' => {
      let mut n = esc.to_int() - 48
      while self.pos < self.len && fmt_is_ascii_digit(self.chars[self.pos]) {
        let d = self.chars[self.pos].to_int() - 48
        if n <= 1_000_000 {
          n = n * 10 + d
        }
        self.pos += 1
      }
      if n > self.max_backref {
        self.max_backref = n
      }
      Ok(false)
    }
    'c' => {
      if self.pos >= self.len || !fmt_is_ascii_alpha(self.chars[self.pos]) {
        return Err("invalid control escape `\\c`")
      }
      self.pos += 1
      Ok(false)
    }
    'x' =>
      match self.parse_hex_digits_exact(2) {
        Ok(_) => Ok(false)
        Err(e) => Err(e)
      }
    'u' =>
      match self.parse_unicode_escape_cp() {
        Ok(_) => Ok(false)
        Err(e) => Err(e)
      }
    'p' | 'P' => {
      match self.parse_unicode_property() {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
      Ok(false)
    }
    'k' => {
      if self.pos >= self.len || self.chars[self.pos] != '<' {
        return Err("`\\k` must be followed by `<name>`")
      }
      self.pos += 1
      let name = match self.parse_group_name() {
        Ok(n) => n
        Err(e) => return Err(e)
      }
      self.referenced_names.push(name)
      Ok(false)
    }
    '/' => Ok(false)
    _ =>
      if fmt_is_ecma_syntax_char(esc) {
        Ok(false)
      } else {
        Err("invalid escape `\\\{esc}` in ECMA-262 regex")
      }
  }
}

///|
fn FormatRegexParser::parse_group(
  self : FormatRegexParser,
  depth : Int32,
) -> Result[Bool, String] raise SchemaError {
  if depth >= FORMAT_REGEX_MAX_DEPTH {
    return Err("regex nesting depth exceeds maximum of 128")
  }
  fmt_enter_depth(self.budget)
  defer self.budget.leave_depth()
  self.pos += 1 // consume '('
  let mut is_assertion = false
  if self.pos < self.len && self.chars[self.pos] == '?' {
    self.pos += 1
    if self.pos >= self.len {
      return Err("incomplete group `(?` in regex")
    }
    match self.chars[self.pos] {
      ':' => self.pos += 1
      '=' | '!' => {
        self.pos += 1
        is_assertion = true
      }
      '<' => {
        self.pos += 1
        if self.pos >= self.len {
          return Err("incomplete `(?<` group in regex")
        }
        if self.chars[self.pos] == '=' || self.chars[self.pos] == '!' {
          self.pos += 1
          is_assertion = true
        } else {
          let name = match self.parse_group_name() {
            Ok(n) => n
            Err(e) => return Err(e)
          }
          self.declared_names[name] = true
          self.num_captures += 1
        }
      }
      other => return Err("unsupported or invalid group `(?\{other}...`")
    }
  } else {
    self.num_captures += 1
  }
  match self.parse_disjunction(depth + 1) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  if self.pos >= self.len || self.chars[self.pos] != ')' {
    return Err("unclosed `(` group in regex")
  }
  self.pos += 1
  Ok(is_assertion)
}

///|
fn FormatRegexParser::parse_alternative(
  self : FormatRegexParser,
  depth : Int32,
) -> Result[Unit, String] raise SchemaError {
  while self.pos < self.len {
    self.charge()
    let ch = self.chars[self.pos]
    if ch == '|' || ch == ')' {
      break
    }
    if ch == '*' || ch == '+' || ch == '?' || ch == '{' {
      return Err("unattached quantifier `\{ch}` in regex")
    }
    if ch == ']' || ch == '}' {
      return Err("unescaped `\{ch}` in regex")
    }
    let is_assertion = match ch {
      '^' | '$' => {
        self.pos += 1
        true
      }
      '.' => {
        self.pos += 1
        false
      }
      '[' => {
        match self.parse_char_class() {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
        false
      }
      '(' =>
        match self.parse_group(depth) {
          Ok(a) => a
          Err(e) => return Err(e)
        }
      '\\' =>
        match self.parse_escape_outside() {
          Ok(a) => a
          Err(e) => return Err(e)
        }
      _ => {
        self.pos += 1
        false
      }
    }
    match self.parse_optional_quantifier(!is_assertion) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn FormatRegexParser::parse_disjunction(
  self : FormatRegexParser,
  depth : Int32,
) -> Result[Unit, String] raise SchemaError {
  while true {
    match self.parse_alternative(depth) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    if self.pos < self.len && self.chars[self.pos] == '|' {
      self.pos += 1
    } else {
      break
    }
  }
  Ok(())
}

///|
/// Validates ECMA-262 RegExp syntax with a recursive-descent parser (max depth
/// 128 under `EvalBudget`).
fn validate_format_regex(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  fmt_charge_step(budget)
  let chars = s.to_array()
  let parser : FormatRegexParser = {
    chars,
    len: chars.length(),
    pos: 0,
    ticks: 0,
    num_captures: 0,
    max_backref: 0,
    declared_names: Map([]),
    referenced_names: [],
    budget,
  }
  match parser.parse_disjunction(0) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  if parser.pos < parser.len {
    return Err("unexpected `\{parser.chars[parser.pos]}` in regex")
  }
  if parser.max_backref > parser.num_captures {
    return Err("numeric backreference exceeds number of capturing groups")
  }
  if !parser.declared_names.is_empty() {
    for name in parser.referenced_names {
      if !parser.declared_names.contains(name) {
        return Err(
          "named backreference `\\k<\{name}>` refers to undeclared group",
        )
      }
    }
  }
  Ok(())
}

///|
/// Validates string `value` against JSON Schema `format` `fmt_name` under
/// `dialect` and `budget`. Unknown formats (and `duration`/`uuid` under
/// Draft-07) pass as `Ok(())`.
fn validate_json_schema_format(
  fmt_name : String,
  value : String,
  dialect : JsonSchemaDialect,
  budget : @eval.EvalBudget,
) -> Result[Unit, String] raise SchemaError {
  match fmt_name {
    "date" => {
      fmt_charge_step(budget)
      let chars = value.to_array()
      validate_format_date_chars(chars, 0, chars.length())
    }
    "time" => {
      fmt_charge_step(budget)
      let chars = value.to_array()
      validate_format_time_chars(chars, 0, chars.length(), budget)
    }
    "date-time" => validate_format_date_time(value, budget)
    "duration" =>
      if dialect == Draft2020_12 {
        validate_format_duration(value, budget)
      } else {
        Ok(())
      }
    "uuid" =>
      if dialect == Draft2020_12 {
        validate_format_uuid(value, budget)
      } else {
        Ok(())
      }
    "ipv4" => {
      fmt_charge_step(budget)
      let chars = value.to_array()
      validate_format_ipv4_chars(chars, 0, chars.length())
    }
    "ipv6" => {
      let chars = value.to_array()
      validate_format_ipv6_chars(chars, 0, chars.length(), budget)
    }
    "hostname" => validate_format_hostname(value, budget)
    "idn-hostname" => validate_format_idn_hostname(value, budget)
    "idn-email" => validate_format_idn_email(value, budget)
    "email" => validate_format_email(value, budget)
    "uri" => validate_format_uri_or_iri(value, true, false, budget)
    "uri-reference" => validate_format_uri_or_iri(value, false, false, budget)
    "iri" => validate_format_uri_or_iri(value, true, true, budget)
    "iri-reference" => validate_format_uri_or_iri(value, false, true, budget)
    "uri-template" => validate_format_uri_template(value, budget)
    "json-pointer" => {
      fmt_charge_step(budget)
      let chars = value.to_array()
      validate_format_json_pointer_chars(chars, 0, chars.length(), budget)
    }
    "relative-json-pointer" =>
      validate_format_relative_json_pointer(value, budget)
    "regex" => validate_format_regex(value, budget)
    _ => Ok(())
  }
}
