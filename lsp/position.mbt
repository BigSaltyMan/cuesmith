///|
/// Zero-based line and UTF-16 code unit character offset in an LSP text document.
#derive(Eq, Debug)
pub(all) struct LspPosition {
  line : Int32
  character : Int32
}

///|
/// Half-open LSP range `[start, end)`.
#derive(Eq, Debug)
pub(all) struct LspRange {
  start : LspPosition
  end : LspPosition
}

///|
/// Line and UTF-8/UTF-16 offset index for a single CUE document.
pub struct LineIndex {
  source : String
  total_utf8 : Int32
  total_utf16 : Int32
  line_start_utf8 : Array[Int32]
  line_end_utf8 : Array[Int32]
  line_start_utf16 : Array[Int32]
  line_end_utf16 : Array[Int32]
}

///|
fn is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_high_surrogate_cu(cu : Int32) -> Bool {
  cu >= 0xD800 && cu <= 0xDBFF
}

///|
fn is_low_surrogate_cu(cu : Int32) -> Bool {
  cu >= 0xDC00 && cu <= 0xDFFF
}

///|
fn utf8_len_of_codepoint(cp : Int32) -> Int32 {
  if cp <= 0x7F {
    1
  } else if cp <= 0x7FF {
    2
  } else if cp <= 0xFFFF {
    3
  } else {
    4
  }
}

///|
/// Reads one Unicode scalar (UTF-8 byte length, UTF-16 code unit count, scalar value)
/// starting at UTF-16 index `u16_idx` in `s`.
fn decode_utf16_step(s : String, u16_idx : Int32) -> (Int32, Int32, Int32) {
  let len = s.length()
  let cu0 = s.code_unit_at(u16_idx).to_int()
  if is_high_surrogate_cu(cu0) && u16_idx + 1 < len {
    let cu1 = s.code_unit_at(u16_idx + 1).to_int()
    if is_low_surrogate_cu(cu1) {
      let cp = 0x10000 + ((cu0 - 0xD800) << 10) + (cu1 - 0xDC00)
      return (4, 2, cp)
    }
  }
  (utf8_len_of_codepoint(cu0), 1, cu0)
}

///|
/// Builds a `LineIndex` for `source`, indexing `\n` and `\r\n` line breaks
/// and mapping between UTF-8 byte offsets and LSP UTF-16 positions.
pub fn LineIndex::new(source : String) -> LineIndex {
  let len_u16 = source.length()
  let line_start_utf8 : Array[Int32] = [0]
  let line_end_utf8 : Array[Int32] = []
  let line_start_utf16 : Array[Int32] = [0]
  let line_end_utf16 : Array[Int32] = []
  let mut utf8_off : Int32 = 0
  let mut u16_off : Int32 = 0
  let mut last_was_cr = false
  let mut prev_u8 : Int32 = 0
  let mut prev_u16 : Int32 = 0
  while u16_off < len_u16 {
    let (step_u8, step_u16, cp) = decode_utf16_step(source, u16_off)
    if cp == 10 {
      // '\n': if immediately preceded by '\r', exclude '\r' from line content
      let end_u8 = if last_was_cr { prev_u8 } else { utf8_off }
      let end_u16 = if last_was_cr { prev_u16 } else { u16_off }
      line_end_utf8.push(end_u8)
      line_end_utf16.push(end_u16)
      utf8_off += step_u8
      u16_off += step_u16
      line_start_utf8.push(utf8_off)
      line_start_utf16.push(u16_off)
      last_was_cr = false
    } else {
      last_was_cr = cp == 13
      prev_u8 = utf8_off
      prev_u16 = u16_off
      utf8_off += step_u8
      u16_off += step_u16
    }
  }
  line_end_utf8.push(utf8_off)
  line_end_utf16.push(u16_off)
  {
    source,
    total_utf8: utf8_off,
    total_utf16: u16_off,
    line_start_utf8,
    line_end_utf8,
    line_start_utf16,
    line_end_utf16,
  }
}

///|
/// Returns the number of lines indexed by `self` (always `>= 1`).
pub fn LineIndex::line_count(self : LineIndex) -> Int32 {
  self.line_start_utf8.length()
}

///|
/// Converts a 0-based UTF-8 byte `offset` into an `LspPosition`, clamping
/// out-of-range offsets safely without panicking.
pub fn LineIndex::offset_to_position(
  self : LineIndex,
  offset : Int32,
) -> LspPosition {
  let clamped_off = if offset < 0 {
    0
  } else if offset > self.total_utf8 {
    self.total_utf8
  } else {
    offset
  }
  let mut lo : Int32 = 0
  let mut hi : Int32 = self.line_start_utf8.length() - 1
  while lo < hi {
    let mid = lo + (hi - lo + 1) / 2
    if self.line_start_utf8[mid] <= clamped_off {
      lo = mid
    } else {
      hi = mid - 1
    }
  }
  let line = lo
  let line_end_u8 = self.line_end_utf8[line]
  let target_u8 = if clamped_off > line_end_u8 {
    line_end_u8
  } else {
    clamped_off
  }
  let mut cur_u8 = self.line_start_utf8[line]
  let mut cur_u16 = self.line_start_utf16[line]
  let line_start_u16 = cur_u16
  let line_end_u16 = self.line_end_utf16[line]
  while cur_u16 < line_end_u16 && cur_u8 < target_u8 {
    let (step_u8, step_u16, _) = decode_utf16_step(self.source, cur_u16)
    if cur_u8 + step_u8 > target_u8 {
      break
    }
    cur_u8 += step_u8
    cur_u16 += step_u16
  }
  { line, character: cur_u16 - line_start_u16, }
}

///|
/// Converts an `LspPosition` into a clamped UTF-16 code unit offset in `self.source`,
/// never splitting a surrogate pair.
pub fn LineIndex::position_to_utf16_offset(
  self : LineIndex,
  pos : LspPosition,
) -> Int32 {
  if pos.line < 0 {
    return 0
  }
  let nlines = self.line_start_utf16.length()
  if pos.line >= nlines {
    return self.total_utf16
  }
  let start_u16 = self.line_start_utf16[pos.line]
  let end_u16 = self.line_end_utf16[pos.line]
  if pos.character <= 0 {
    return start_u16
  }
  let max_char = end_u16 - start_u16
  let rel = if pos.character >= max_char { max_char } else { pos.character }
  let mut u16_off = start_u16 + rel
  if u16_off > start_u16 &&
    u16_off < self.total_utf16 &&
    is_low_surrogate_cu(self.source.code_unit_at(u16_off).to_int()) &&
    is_high_surrogate_cu(self.source.code_unit_at(u16_off - 1).to_int()) {
    u16_off -= 1
  }
  u16_off
}

///|
/// Converts an `LspPosition` into a clamped 0-based UTF-8 byte offset in `self.source`.
pub fn LineIndex::position_to_offset(
  self : LineIndex,
  pos : LspPosition,
) -> Int32 {
  if pos.line < 0 {
    return 0
  }
  let nlines = self.line_start_utf8.length()
  if pos.line >= nlines {
    return self.total_utf8
  }
  let target_u16 = self.position_to_utf16_offset(pos)
  let mut cur_u8 = self.line_start_utf8[pos.line]
  let mut cur_u16 = self.line_start_utf16[pos.line]
  while cur_u16 < target_u16 {
    let (step_u8, step_u16, _) = decode_utf16_step(self.source, cur_u16)
    if cur_u16 + step_u16 > target_u16 {
      break
    }
    cur_u8 += step_u8
    cur_u16 += step_u16
  }
  cur_u8
}

///|
/// Monotonic cursor mapping ascending UTF-8 byte offsets within `self.source`
/// to `LspPosition` in O(source_len + queries) total time, plus helpers for
/// per-line UTF-16 lengths without quadratic rescanning on long lines.
priv struct Utf16Cursor {
  idx : LineIndex
  mut line : Int32
  mut cur_u8 : Int32
  mut cur_u16 : Int32
}

///|
fn Utf16Cursor::new(idx : LineIndex) -> Utf16Cursor {
  let first_u8 = if idx.line_start_utf8.is_empty() {
    0
  } else {
    idx.line_start_utf8[0]
  }
  let first_u16 = if idx.line_start_utf16.is_empty() {
    0
  } else {
    idx.line_start_utf16[0]
  }
  { idx, line: 0, cur_u8: first_u8, cur_u16: first_u16, }
}

///|
fn Utf16Cursor::advance_to(self : Utf16Cursor, offset : Int32) -> LspPosition {
  let clamped = if offset < 0 {
    0
  } else if offset > self.idx.total_utf8 {
    self.idx.total_utf8
  } else {
    offset
  }
  let last_line = self.idx.line_start_utf8.length() - 1
  if clamped < self.cur_u8 {
    return self.idx.offset_to_position(clamped)
  }
  // Advance line index monotonically when `clamped` belongs to a later line
  if self.line < last_line && self.idx.line_start_utf8[self.line + 1] <= clamped {
    let mut lo = self.line
    let mut hi = last_line
    while lo < hi {
      let mid = lo + (hi - lo + 1) / 2
      if self.idx.line_start_utf8[mid] <= clamped {
        lo = mid
      } else {
        hi = mid - 1
      }
    }
    self.line = lo
    self.cur_u8 = self.idx.line_start_utf8[lo]
    self.cur_u16 = self.idx.line_start_utf16[lo]
  }
  let line_end_u8 = self.idx.line_end_utf8[self.line]
  let target_u8 = if clamped > line_end_u8 { line_end_u8 } else { clamped }
  let line_start_u16 = self.idx.line_start_utf16[self.line]
  let line_end_u16 = self.idx.line_end_utf16[self.line]
  while self.cur_u16 < line_end_u16 && self.cur_u8 < target_u8 {
    let (step_u8, step_u16, _) = decode_utf16_step(
      self.idx.source,
      self.cur_u16,
    )
    if self.cur_u8 + step_u8 > target_u8 {
      break
    }
    self.cur_u8 += step_u8
    self.cur_u16 += step_u16
  }
  { line: self.line, character: self.cur_u16 - line_start_u16, }
}

///|
fn LineIndex::line_utf16_length(self : LineIndex, line : Int32) -> Int32 {
  if line < 0 || line >= self.line_start_utf16.length() {
    return 0
  }
  self.line_end_utf16[line] - self.line_start_utf16[line]
}

///|
/// Converts a `@syntax.Span` (UTF-8 byte offsets) to an `LspRange` (UTF-16 positions).
pub fn LineIndex::span_to_range(
  self : LineIndex,
  span : @syntax.Span,
) -> LspRange {
  let start = self.offset_to_position(span.start.offset)
  let end_off = if span.end.offset < span.start.offset {
    span.start.offset
  } else {
    span.end.offset
  }
  let end = self.offset_to_position(end_off)
  { start, end, }
}

///|
fn write_utf16_slice(
  buf : StringBuilder,
  s : String,
  start_u16 : Int32,
  end_u16 : Int32,
) -> Unit {
  let len = s.length()
  let s_clamp = if start_u16 < 0 {
    0
  } else if start_u16 > len {
    len
  } else {
    start_u16
  }
  let e_clamp = if end_u16 < s_clamp {
    s_clamp
  } else if end_u16 > len {
    len
  } else {
    end_u16
  }
  let mut i = s_clamp
  while i < e_clamp {
    let cu0 = s.code_unit_at(i).to_int()
    if is_high_surrogate_cu(cu0) && i + 1 < e_clamp {
      let cu1 = s.code_unit_at(i + 1).to_int()
      if is_low_surrogate_cu(cu1) {
        let cp = 0x10000 + ((cu0 - 0xD800) << 10) + (cu1 - 0xDC00)
        buf.write_char(Int32::unsafe_to_char(cp))
        i += 2
        continue
      }
    }
    if !is_high_surrogate_cu(cu0) && !is_low_surrogate_cu(cu0) {
      buf.write_char(Int32::unsafe_to_char(cu0))
    }
    i += 1
  }
}

///|
/// Applies either a full (`range == None`) or incremental (`range == Some(r)`)
/// LSP `TextDocumentContentChangeEvent` to `source`.
pub fn apply_text_change(
  source : String,
  range : LspRange?,
  new_text : String,
) -> String {
  match range {
    None => new_text
    Some(r) => {
      let idx = LineIndex::new(source)
      let start_u16 = idx.position_to_utf16_offset(r.start)
      let raw_end_u16 = idx.position_to_utf16_offset(r.end)
      let end_u16 = if raw_end_u16 < start_u16 {
        start_u16
      } else {
        raw_end_u16
      }
      let buf = StringBuilder()
      write_utf16_slice(buf, source, 0, start_u16)
      buf.write_string(new_text)
      write_utf16_slice(buf, source, end_u16, idx.total_utf16)
      buf.to_string()
    }
  }
}

///|
fn hex_val(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - 48)
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 97 + 10)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 65 + 10)
  } else {
    None
  }
}

///|
fn hex_upper(n : Int32) -> Char {
  let d = n & 0xF
  if d < 10 {
    Int32::unsafe_to_char(48 + d)
  } else {
    Int32::unsafe_to_char(65 + d - 10)
  }
}

///|
fn decode_utf8_bytes_lenient(bytes : Array[Byte]) -> String {
  let buf = StringBuilder()
  let len = bytes.length()
  let mut i = 0
  while i < len {
    let b0 = bytes[i].to_int()
    if b0 <= 0x7F {
      buf.write_char(Int32::unsafe_to_char(b0))
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF && i + 1 < len {
      let b1 = bytes[i + 1].to_int()
      if (b1 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
        buf.write_char(Int32::unsafe_to_char(cp))
        i += 2
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else if b0 >= 0xE0 && b0 <= 0xEF && i + 2 < len {
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
        if cp >= 0x800 && !(cp >= 0xD800 && cp <= 0xDFFF) {
          buf.write_char(Int32::unsafe_to_char(cp))
        } else {
          buf.write_char('\u{FFFD}')
        }
        i += 3
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else if b0 >= 0xF0 && b0 <= 0xF4 && i + 3 < len {
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      let b3 = bytes[i + 3].to_int()
      if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x07) << 18) |
          ((b1 & 0x3F) << 12) |
          ((b2 & 0x3F) << 6) |
          (b3 & 0x3F)
        if cp >= 0x10000 && cp <= 0x10FFFF {
          buf.write_char(Int32::unsafe_to_char(cp))
        } else {
          buf.write_char('\u{FFFD}')
        }
        i += 4
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else {
      buf.write_char('\u{FFFD}')
      i += 1
    }
  }
  buf.to_string()
}

///|
fn percent_decode(s : String) -> String {
  let chars = s.to_array()
  let len = chars.length()
  let raw : Array[Byte] = []
  let mut i = 0
  while i < len {
    let ch = chars[i]
    if ch == '%' && i + 2 < len {
      match (hex_val(chars[i + 1]), hex_val(chars[i + 2])) {
        (Some(hi), Some(lo)) => {
          raw.push(((hi << 4) | lo).to_byte())
          i += 3
          continue
        }
        _ => ()
      }
    }
    let cp = ch.to_int()
    if cp <= 0x7F {
      raw.push(cp.to_byte())
    } else if cp <= 0x7FF {
      raw.push((0xC0 | (cp >> 6)).to_byte())
      raw.push((0x80 | (cp & 0x3F)).to_byte())
    } else if cp <= 0xFFFF {
      raw.push((0xE0 | (cp >> 12)).to_byte())
      raw.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      raw.push((0x80 | (cp & 0x3F)).to_byte())
    } else {
      raw.push((0xF0 | (cp >> 18)).to_byte())
      raw.push((0x80 | ((cp >> 12) & 0x3F)).to_byte())
      raw.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      raw.push((0x80 | (cp & 0x3F)).to_byte())
    }
    i += 1
  }
  decode_utf8_bytes_lenient(raw)
}

///|
fn is_unreserved_uri_path_char(ch : Char) -> Bool {
  is_ascii_alpha(ch) ||
  is_ascii_digit(ch) ||
  ch == '-' ||
  ch == '.' ||
  ch == '_' ||
  ch == '~' ||
  ch == '/' ||
  ch == ':'
}

///|
fn percent_encode_path(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    if is_unreserved_uri_path_char(ch) {
      buf.write_char(ch)
    } else {
      let cp = ch.to_int()
      let bytes : Array[Int32] = if cp <= 0x7F {
        [cp]
      } else if cp <= 0x7FF {
        [0xC0 | (cp >> 6), 0x80 | (cp & 0x3F)]
      } else if cp <= 0xFFFF {
        [0xE0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F)]
      } else {
        [
          0xF0 | (cp >> 18),
          0x80 | ((cp >> 12) & 0x3F),
          0x80 | ((cp >> 6) & 0x3F),
          0x80 | (cp & 0x3F),
        ]
      }
      for b in bytes {
        buf.write_char('%')
        buf.write_char(hex_upper(b >> 4))
        buf.write_char(hex_upper(b & 0xF))
      }
    }
  }
  buf.to_string()
}

///|
fn normalize_slashes(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    if ch == '\\' {
      buf.write_char('/')
    } else {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn slice_chars(chars : Array[Char], start : Int32, end : Int32) -> String {
  let buf = StringBuilder()
  let mut i = start
  while i < end && i < chars.length() {
    buf.write_char(chars[i])
    i += 1
  }
  buf.to_string()
}

///|
/// Converts a `file://` URI (or virtual URI / path) into a normalized filesystem
/// or virtual path using forward slashes.
///
/// Virtual non-`file://` URIs (such as `inmemory:///...`) are passed through
/// cleanly unchanged.
pub fn uri_to_path(uri : String) -> String {
  if uri.has_prefix("file://") {
    let chars = uri.to_array()
    let mut rest = slice_chars(chars, 7, chars.length())
    if rest == "localhost" {
      rest = "/"
    } else if rest.has_prefix("localhost/") {
      let rchars = rest.to_array()
      rest = slice_chars(rchars, 9, rchars.length())
    }
    let decoded = normalize_slashes(percent_decode(rest))
    let dchars = decoded.to_array()
    if dchars.length() >= 3 &&
      dchars[0] == '/' &&
      is_ascii_alpha(dchars[1]) &&
      dchars[2] == ':' &&
      (dchars.length() == 3 || dchars[3] == '/') {
      return slice_chars(dchars, 1, dchars.length())
    }
    return decoded
  }
  if uri.contains("://") || uri.has_prefix("untitled:") {
    return uri
  }
  normalize_slashes(uri)
}

///|
/// Converts a filesystem path (or passes through an existing URI) into a
/// normalized `file://` URI.
pub fn path_to_uri(path : String) -> String {
  if path.contains("://") || path.has_prefix("untitled:") {
    return path
  }
  let norm = normalize_slashes(path)
  let chars = norm.to_array()
  if chars.length() >= 2 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    (chars.length() == 2 || chars[2] == '/') {
    return "file:///" + percent_encode_path(norm)
  }
  if norm.has_prefix("/") {
    return "file://" + percent_encode_path(norm)
  }
  let trimmed = if norm.has_prefix("./") {
    slice_chars(chars, 2, chars.length())
  } else {
    norm
  }
  "file:///" + percent_encode_path(trimmed)
}
