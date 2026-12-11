///|
/// Windows-1252 C1 numeric character reference replacement table (0x80..0x9F)
/// per WHATWG HTML Living Standard (`#numeric-character-reference-end-state`:
/// https://html.spec.whatwg.org/multipage/parsing.html#numeric-character-reference-end-state).
///
/// Third-Party Notices:
/// 1. `html_win1252_table` below is derived from the WHATWG HTML Living Standard
///    (Copyright © WHATWG (Apple, Google, Mozilla, Microsoft), licensed under the
///    BSD 3-Clause License when incorporated into source code; see `NOTICE` and
///    `LICENSES/WHATWG-BSD-3-Clause.txt`).
/// 2. `html_unescape_entity` below is adapted from the Go standard library
///    `src/html/escape.go` (`unescapeEntity`, Go 1.23.4; Copyright 2010 The Go
///    Authors, licensed under the BSD 3-Clause License; see `NOTICE` and
///    `LICENSES/Go-BSD-3-Clause.txt`).
/// The remaining helper and wrapper code in `builtins/html.mbt` is licensed
/// under Apache-2.0.
let html_win1252_table : FixedArray[Int32] = [
  0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030,
  0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F, 0x0090, 0x2018, 0x2019, 0x201C,
  0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D,
  0x017E, 0x0178,
]

///|
fn html_is_ascii_alnum(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z')
}

///|
fn html_str_cmp(a : String, b : String) -> Int32 {
  let la = a.length()
  let lb = b.length()
  let n = if la < lb { la } else { lb }
  for i in 0..<n {
    let ca = a.code_unit_at(i).to_int()
    let cb = b.code_unit_at(i).to_int()
    if ca < cb {
      return -1
    } else if ca > cb {
      return 1
    }
  }
  if la < lb {
    -1
  } else if la > lb {
    1
  } else {
    0
  }
}

///|
fn html_lookup_entity(name : String) -> (Int32, Int32)? {
  let mut lo = 0
  let mut hi = html_entity_table.length() - 1
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    let (key, cp1, cp2) = html_entity_table[mid]
    let cmp = html_str_cmp(key, name)
    if cmp == 0 {
      return Some((cp1, cp2))
    } else if cmp < 0 {
      lo = mid + 1
    } else {
      hi = mid - 1
    }
  }
  None
}

///|
fn html_slice_string(chars : Array[Char], start : Int32, end : Int32) -> String {
  let sb = StringBuilder()
  for i in start..<end {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn html_unescape_entity(
  chars : Array[Char],
  start : Int32,
) -> (Int32, Int32, Int32)? {
  let len = chars.length() - start
  let mut i = 1
  if i >= len {
    return None
  }
  if chars[start + i] == '#' {
    if len <= 3 {
      return None
    }
    i += 1
    let c0 = chars[start + i]
    let mut hex = false
    if c0 == 'x' || c0 == 'X' {
      hex = true
      i += 1
    }
    let mut x : Int32 = 0
    while i < len {
      let c = chars[start + i]
      i += 1
      if hex {
        if c >= '0' && c <= '9' {
          x = 16 * x + (c.to_int() - 48)
          continue
        } else if c >= 'a' && c <= 'f' {
          x = 16 * x + (c.to_int() - 87)
          continue
        } else if c >= 'A' && c <= 'F' {
          x = 16 * x + (c.to_int() - 55)
          continue
        }
      } else if c >= '0' && c <= '9' {
        x = 10 * x + (c.to_int() - 48)
        continue
      }
      if c != ';' {
        i -= 1
      }
      break
    }
    if i <= 3 {
      return None
    }
    if x >= 0x80 && x <= 0x9F {
      x = html_win1252_table[x - 0x80]
    } else if x == 0 || (x >= 0xD800 && x <= 0xDFFF) || x > 0x10FFFF {
      x = 0xFFFD
    }
    return Some((start + i, x, 0))
  }
  // Named entity: scan ASCII alphanumeric up to html_max_entity_len and optional ';'
  while i < len && i < html_max_entity_len + 1 {
    let c = chars[start + i]
    i += 1
    if !html_is_ascii_alnum(c) {
      if c != ';' {
        i -= 1
      }
      break
    }
  }
  let name_len = i - 1
  if name_len <= 0 {
    return None
  }
  let full_name = html_slice_string(chars, start + 1, start + i)
  match html_lookup_entity(full_name) {
    Some((cp1, cp2)) => return Some((start + i, cp1, cp2))
    None => ()
  }
  // Fall back to longest semicolonless prefix match.
  let mut end_idx = start + i - 1
  while end_idx > start + 1 {
    let prefix = html_slice_string(chars, start + 1, end_idx)
    match html_lookup_entity(prefix) {
      Some((cp1, cp2)) => return Some((end_idx, cp1, cp2))
      None => ()
    }
    end_idx -= 1
  }
  None
}

///|
fn html_escape_string(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let sb = StringBuilder()
  let mut out_bytes = 0
  let mut step_counter = 0
  for ch in s {
    step_counter += 1
    if step_counter % 64 == 0 {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
    }
    match ch {
      '&' => {
        out_bytes += 5
        sb.write_string("&amp;")
      }
      '\'' => {
        out_bytes += 5
        sb.write_string("&#39;")
      }
      '<' => {
        out_bytes += 4
        sb.write_string("&lt;")
      }
      '>' => {
        out_bytes += 4
        sb.write_string("&gt;")
      }
      '"' => {
        out_bytes += 5
        sb.write_string("&#34;")
      }
      _ => {
        out_bytes += enc_utf8_char_byte_len(ch)
        sb.write_char(ch)
      }
    }
    match budget.check_output_bytes(out_bytes) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
  }
  Ok(sb.to_string())
}

///|
fn html_unescape_string(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let chars = s.to_array()
  let n = chars.length()
  let sb = StringBuilder()
  let mut out_bytes = 0
  let mut i = 0
  let mut step_counter = 0
  while i < n {
    step_counter += 1
    if step_counter % 64 == 0 {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
    }
    let ch = chars[i]
    if ch == '&' {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      match html_unescape_entity(chars, i) {
        Some((next_i, cp1, cp2)) => {
          let c1 = Int32::unsafe_to_char(cp1)
          sb.write_char(c1)
          out_bytes += enc_utf8_char_byte_len(c1)
          if cp2 != 0 {
            let c2 = Int32::unsafe_to_char(cp2)
            sb.write_char(c2)
            out_bytes += enc_utf8_char_byte_len(c2)
          }
          i = next_i
        }
        None => {
          sb.write_char('&')
          out_bytes += 1
          i += 1
        }
      }
    } else {
      sb.write_char(ch)
      out_bytes += enc_utf8_char_byte_len(ch)
      i += 1
    }
    match budget.check_output_bytes(out_bytes) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
  }
  Ok(sb.to_string())
}

///|
/// Evaluates a call to a CUE `html` standard library function (`Escape`, `Unescape`).
fn eval_html_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match mth_scan_args_limit(args) {
    Some(rl) => return Some(rl)
    None => ()
  }
  match fn_name {
    "Escape" | "Unescape" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "html.\{fn_name} expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match enc_expect_string("html.\{fn_name}", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match budget.check_source_bytes(enc_utf8_string_byte_len(s)) {
        Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let res = if fn_name == "Escape" {
        html_escape_string(s, budget)
      } else {
        html_unescape_string(s, budget)
      }
      match res {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    _ => None
  }
}
