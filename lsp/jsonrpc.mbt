///|
/// Default maximum JSON-RPC payload size in bytes (4 MiB).
pub const DEFAULT_MAX_FRAME_BYTES : Int32 = 4194304

///|
/// Default maximum LSP header block size in bytes (8 KiB).
pub const DEFAULT_MAX_HEADER_BYTES : Int32 = 8192

///|
/// Maximum nesting depth accepted by the strict RFC 8259 JSON parser.
pub const MAX_JSON_DEPTH : Int32 = 64

///|
const MAX_JSON_NODES : Int32 = 262144

///|
/// Transport-level framing and UTF-8 decoding errors for LSP over byte streams.
#derive(Eq, Debug)
pub(all) enum LspTransportError {
  HeaderTooLarge(Int32)
  InvalidHeader(String)
  MissingContentLength
  FrameTooLarge(Int32, Int32)
  InvalidUtf8(String)
}

///|
/// Formats `self` as a human-readable transport error description.
pub fn LspTransportError::format(self : LspTransportError) -> String {
  match self {
    HeaderTooLarge(actual) => "LSP header size (\{actual} bytes) exceeds limit"
    InvalidHeader(msg) => "invalid LSP header: \{msg}"
    MissingContentLength => "missing Content-Length header"
    FrameTooLarge(actual, limit) =>
      "LSP frame size (\{actual} bytes) exceeds limit (\{limit} bytes)"
    InvalidUtf8(msg) => "invalid UTF-8 in LSP frame: \{msg}"
  }
}

///|
/// Incremental `Content-Length` frame reader supporting arbitrary chunk sizes,
/// split UTF-8 sequences, and bounded header/frame limits.
pub struct FrameReader {
  max_frame_bytes : Int32
  max_header_bytes : Int32
  mut buf : Array[Byte]
}

///|
/// Creates a new `FrameReader` with optional frame and header byte limits.
pub fn FrameReader::new(
  max_frame_bytes~ : Int32 = DEFAULT_MAX_FRAME_BYTES,
  max_header_bytes~ : Int32 = DEFAULT_MAX_HEADER_BYTES,
) -> FrameReader {
  let eff_frame = if max_frame_bytes < 0 { 0 } else { max_frame_bytes }
  let eff_header = if max_header_bytes < 0 { 0 } else { max_header_bytes }
  { max_frame_bytes: eff_frame, max_header_bytes: eff_header, buf: [], }
}

///|
/// Returns `true` if `self` currently holds unconsumed bytes of a partial frame.
pub fn FrameReader::has_pending(self : FrameReader) -> Bool {
  !self.buf.is_empty()
}

///|
fn find_header_terminator(buf : Array[Byte], start : Int32) -> Int32? {
  let len = buf.length()
  let mut i = start
  while i + 3 < len {
    if buf[i].to_int() == 13 &&
      buf[i + 1].to_int() == 10 &&
      buf[i + 2].to_int() == 13 &&
      buf[i + 3].to_int() == 10 {
      return Some(i)
    }
    i += 1
  }
  None
}

///|
fn decode_utf8_slice_strict(
  buf : Array[Byte],
  start : Int32,
  end : Int32,
) -> Result[String, String] {
  let out = StringBuilder()
  let mut i = start
  while i < end {
    let b0 = buf[i].to_int()
    if b0 <= 0x7F {
      out.write_char(Int32::unsafe_to_char(b0))
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= end {
        return Err("truncated 2-byte UTF-8 sequence")
      }
      let b1 = buf[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte")
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      out.write_char(Int32::unsafe_to_char(cp))
      i += 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= end {
        return Err("truncated 3-byte UTF-8 sequence")
      }
      let b1 = buf[i + 1].to_int()
      let b2 = buf[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte")
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      if cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF) {
        return Err("overlong or surrogate UTF-8 code point")
      }
      out.write_char(Int32::unsafe_to_char(cp))
      i += 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= end {
        return Err("truncated 4-byte UTF-8 sequence")
      }
      let b1 = buf[i + 1].to_int()
      let b2 = buf[i + 2].to_int()
      let b3 = buf[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte")
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      if cp < 0x10000 || cp > 0x10FFFF {
        return Err("overlong or out-of-range UTF-8 code point")
      }
      out.write_char(Int32::unsafe_to_char(cp))
      i += 4
    } else {
      return Err("illegal UTF-8 leading byte")
    }
  }
  Ok(out.to_string())
}

///|
fn trim_ascii_ows(s : String) -> String {
  let chars = s.to_array()
  let len = chars.length()
  let mut start : Int32 = 0
  while start < len && (chars[start] == ' ' || chars[start] == '\t') {
    start += 1
  }
  let mut end = len
  while end > start && (chars[end - 1] == ' ' || chars[end - 1] == '\t') {
    end -= 1
  }
  let buf = StringBuilder()
  let mut i = start
  while i < end {
    buf.write_char(chars[i])
    i += 1
  }
  buf.to_string()
}

///|
fn ascii_lower(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    if ch >= 'A' && ch <= 'Z' {
      buf.write_char(Int32::unsafe_to_char(ch.to_int() + 32))
    } else {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn parse_content_length_value(
  raw : String,
  max_frame_bytes : Int32,
) -> Result[Int32, LspTransportError] {
  let trimmed = trim_ascii_ows(raw)
  if trimmed.is_empty() {
    return Err(InvalidHeader("empty Content-Length"))
  }
  let mut acc : Int64 = 0L
  for ch in trimmed {
    if ch < '0' || ch > '9' {
      return Err(InvalidHeader("non-digit character in Content-Length"))
    }
    let digit = (ch.to_int() - 48).to_int64()
    acc = acc * 10L + digit
    if acc > 2147483647L {
      return Err(InvalidHeader("Content-Length overflow"))
    }
  }
  let len_i32 = acc.to_int()
  if len_i32 > max_frame_bytes {
    return Err(FrameTooLarge(len_i32, max_frame_bytes))
  }
  Ok(len_i32)
}

///|
fn parse_lsp_headers(
  buf : Array[Byte],
  start : Int32,
  end : Int32,
  max_frame_bytes : Int32,
) -> Result[Int32, LspTransportError] {
  let header_str = match decode_utf8_slice_strict(buf, start, end) {
    Ok(s) => s
    Err(msg) => return Err(InvalidHeader(msg))
  }
  let lines : Array[String] = []
  let line_buf = StringBuilder()
  let chars = header_str.to_array()
  let hlen = chars.length()
  let mut i : Int32 = 0
  while i < hlen {
    let ch = chars[i]
    if ch == '\u{0000}' {
      return Err(InvalidHeader("NUL byte in header"))
    }
    if ch == '\r' {
      if i + 1 < hlen && chars[i + 1] == '\n' {
        lines.push(line_buf.to_string())
        line_buf.reset()
        i += 2
        continue
      }
      return Err(InvalidHeader("bare CR in header"))
    }
    if ch == '\n' {
      return Err(InvalidHeader("bare LF in header"))
    }
    line_buf.write_char(ch)
    i += 1
  }
  lines.push(line_buf.to_string())
  let mut content_length : Int32? = None
  for line in lines {
    if line.is_empty() {
      continue
    }
    let lchars = line.to_array()
    let mut colon_idx : Int32 = -1
    for j, c in lchars {
      if c == ':' {
        colon_idx = j
        break
      }
    }
    if colon_idx <= 0 {
      return Err(InvalidHeader("malformed header line"))
    }
    let name_buf = StringBuilder()
    for j in 0..<colon_idx {
      let c = lchars[j]
      if c == ' ' || c == '\t' {
        return Err(InvalidHeader("whitespace in header name"))
      }
      name_buf.write_char(c)
    }
    let val_buf = StringBuilder()
    for j in (colon_idx + 1)..<lchars.length() {
      val_buf.write_char(lchars[j])
    }
    let key = ascii_lower(name_buf.to_string())
    let val = val_buf.to_string()
    if key == "content-length" {
      let parsed = match parse_content_length_value(val, max_frame_bytes) {
        Ok(n) => n
        Err(e) => return Err(e)
      }
      match content_length {
        Some(prev) =>
          if prev != parsed {
            return Err(InvalidHeader("conflicting Content-Length headers"))
          }
        None => content_length = Some(parsed)
      }
    }
  }
  match content_length {
    Some(n) => Ok(n)
    None => Err(MissingContentLength)
  }
}

///|
fn compact_buffer(buf : Array[Byte], consumed : Int32) -> Array[Byte] {
  if consumed <= 0 {
    return buf
  }
  let len = buf.length()
  if consumed >= len {
    return []
  }
  let next : Array[Byte] = []
  for i in consumed..<len {
    next.push(buf[i])
  }
  next
}

///|
/// Appends `chunk` to `self` and returns all complete decoded JSON-RPC
/// frame payloads received so far.
pub fn FrameReader::push_bytes(
  self : FrameReader,
  chunk : Bytes,
) -> Result[Array[String], LspTransportError] {
  for i in 0..<chunk.length() {
    self.buf.push(chunk[i])
  }
  let frames : Array[String] = []
  let mut pos : Int32 = 0
  let total = self.buf.length()
  while pos < total {
    match find_header_terminator(self.buf, pos) {
      None => {
        let pending_len = total - pos
        // Allow up to max_header_bytes + 4 while waiting for final \r\n\r\n
        if pending_len > self.max_header_bytes + 4 {
          self.buf = []
          return Err(HeaderTooLarge(pending_len))
        }
        break
      }
      Some(hdr_end) => {
        let hdr_len = hdr_end - pos
        if hdr_len > self.max_header_bytes {
          self.buf = []
          return Err(HeaderTooLarge(hdr_len))
        }
        let body_len = match
          parse_lsp_headers(self.buf, pos, hdr_end, self.max_frame_bytes) {
          Ok(n) => n
          Err(e) => {
            self.buf = []
            return Err(e)
          }
        }
        let body_start = hdr_end + 4
        if total - body_start < body_len {
          break
        }
        let body_end = body_start + body_len
        match decode_utf8_slice_strict(self.buf, body_start, body_end) {
          Ok(payload) => frames.push(payload)
          Err(msg) => {
            self.buf = []
            return Err(InvalidUtf8(msg))
          }
        }
        pos = body_end
      }
    }
  }
  self.buf = compact_buffer(self.buf, pos)
  Ok(frames)
}

///|
fn append_utf8_string(out : Array[Byte], s : String) -> Unit {
  for ch in s {
    let cp = ch.to_int()
    if cp <= 0x7F {
      out.push(cp.to_byte())
    } else if cp <= 0x7FF {
      out.push((0xC0 | (cp >> 6)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else if cp <= 0xFFFF {
      out.push((0xE0 | (cp >> 12)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    } else {
      out.push((0xF0 | (cp >> 18)).to_byte())
      out.push((0x80 | ((cp >> 12) & 0x3F)).to_byte())
      out.push((0x80 | ((cp >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (cp & 0x3F)).to_byte())
    }
  }
}

///|
/// Encodes a JSON-RPC UTF-8 payload with a `Content-Length` LSP frame header.
pub fn encode_frame(payload : String) -> Bytes {
  let body : Array[Byte] = []
  append_utf8_string(body, payload)
  let header = "Content-Length: \{body.length()}\r\n\r\n"
  let out : Array[Byte] = []
  append_utf8_string(out, header)
  for b in body {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
/// Strict RFC 8259 JSON value representation.
#derive(Eq, Debug)
pub(all) enum JsonValue {
  JNull
  JBool(Bool)
  JNumber(String)
  JString(String)
  JArray(Array[JsonValue])
  JObject(Array[(String, JsonValue)])
}

///|
/// Constructs a JSON integer value.
pub fn JsonValue::int(n : Int32) -> JsonValue {
  JNumber(n.to_string())
}

///|
/// Constructs a JSON object from ordered key-value pairs.
pub fn JsonValue::obj(pairs : Array[(String, JsonValue)]) -> JsonValue {
  JObject(pairs)
}

///|
/// Looks up `key` in a `JObject`, returning `None` for non-objects or missing keys.
pub fn JsonValue::get(self : JsonValue, key : String) -> JsonValue? {
  match self {
    JObject(pairs) => {
      let mut i = pairs.length() - 1
      while i >= 0 {
        if pairs[i].0 == key {
          return Some(pairs[i].1)
        }
        i -= 1
      }
      None
    }
    _ => None
  }
}

///|
/// Extracts the underlying pairs if `self` is a `JObject`.
pub fn JsonValue::as_object(self : JsonValue) -> Array[(String, JsonValue)]? {
  match self {
    JObject(pairs) => Some(pairs)
    _ => None
  }
}

///|
/// Extracts the underlying elements if `self` is a `JArray`.
pub fn JsonValue::as_array(self : JsonValue) -> Array[JsonValue]? {
  match self {
    JArray(items) => Some(items)
    _ => None
  }
}

///|
/// Extracts the string if `self` is a `JString`.
pub fn JsonValue::as_string(self : JsonValue) -> String? {
  match self {
    JString(s) => Some(s)
    _ => None
  }
}

///|
/// Extracts the boolean if `self` is a `JBool`.
pub fn JsonValue::as_bool(self : JsonValue) -> Bool? {
  match self {
    JBool(b) => Some(b)
    _ => None
  }
}

///|
/// Parses a `JNumber` as an exact `Int32` if it is a decimal integer within range.
pub fn JsonValue::as_int32(self : JsonValue) -> Int32? {
  match self {
    JNumber(raw) => {
      let chars = raw.to_array()
      if chars.is_empty() {
        return None
      }
      let mut i : Int32 = 0
      let mut neg = false
      if chars[0] == '-' {
        neg = true
        i = 1
      }
      if i >= chars.length() {
        return None
      }
      let mut acc : Int64 = 0L
      while i < chars.length() {
        let ch = chars[i]
        if ch < '0' || ch > '9' {
          return None
        }
        acc = acc * 10L + (ch.to_int() - 48).to_int64()
        if neg {
          if acc > 2147483648L {
            return None
          }
        } else if acc > 2147483647L {
          return None
        }
        i += 1
      }
      if neg {
        Some((-acc).to_int())
      } else {
        Some(acc.to_int())
      }
    }
    _ => None
  }
}

///|
priv struct JsonParser {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut nodes : Int32
}

///|
priv suberror JsonParseError {
  JsonParseError(String)
  JsonResourceError(String)
}

///|
priv enum JsonParseFailure {
  SyntaxFailure(String)
  ResourceFailure(String)
}

///|
fn JsonParser::skip_ws(self : JsonParser) -> Unit {
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      self.pos += 1
    } else {
      break
    }
  }
}

///|
fn JsonParser::parse_hex4(self : JsonParser) -> Int32 raise JsonParseError {
  if self.pos + 4 > self.len {
    raise JsonParseError("truncated \\uXXXX escape")
  }
  let mut acc : Int32 = 0
  for _ in 0..<4 {
    let ch = self.chars[self.pos]
    self.pos += 1
    let d = match hex_val(ch) {
      Some(v) => v
      None => raise JsonParseError("invalid hex digit in \\uXXXX escape")
    }
    acc = (acc << 4) | d
  }
  acc
}

///|
fn JsonParser::parse_string(self : JsonParser) -> String raise JsonParseError {
  if self.pos >= self.len || self.chars[self.pos] != '"' {
    raise JsonParseError("expected '\"'")
  }
  self.pos += 1
  let buf = StringBuilder()
  while self.pos < self.len {
    let ch = self.chars[self.pos]
    if ch == '"' {
      self.pos += 1
      return buf.to_string()
    }
    let code = ch.to_int()
    if code < 0x20 {
      raise JsonParseError("unescaped control character in JSON string")
    }
    if ch == '\\' {
      self.pos += 1
      if self.pos >= self.len {
        raise JsonParseError("unterminated escape sequence in JSON string")
      }
      let esc = self.chars[self.pos]
      self.pos += 1
      match esc {
        '"' => buf.write_char('"')
        '\\' => buf.write_char('\\')
        '/' => buf.write_char('/')
        'b' => buf.write_char('\u{08}')
        'f' => buf.write_char('\u{0c}')
        'n' => buf.write_char('\n')
        'r' => buf.write_char('\r')
        't' => buf.write_char('\t')
        'u' => {
          let u1 = self.parse_hex4()
          if u1 >= 0xD800 && u1 <= 0xDBFF {
            if self.pos + 2 > self.len ||
              self.chars[self.pos] != '\\' ||
              self.chars[self.pos + 1] != 'u' {
              raise JsonParseError("unpaired high surrogate in JSON string")
            }
            self.pos += 2
            let u2 = self.parse_hex4()
            if u2 < 0xDC00 || u2 > 0xDFFF {
              raise JsonParseError("invalid low surrogate in JSON string")
            }
            let cp = 0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00)
            buf.write_char(Int32::unsafe_to_char(cp))
          } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
            raise JsonParseError("unpaired low surrogate in JSON string")
          } else {
            buf.write_char(Int32::unsafe_to_char(u1))
          }
        }
        _ => raise JsonParseError("invalid JSON escape sequence")
      }
    } else {
      self.pos += 1
      buf.write_char(ch)
    }
  }
  raise JsonParseError("unterminated JSON string")
}

///|
fn JsonParser::parse_number(self : JsonParser) -> String raise JsonParseError {
  let start = self.pos
  if self.pos < self.len && self.chars[self.pos] == '-' {
    self.pos += 1
  }
  if self.pos >= self.len {
    raise JsonParseError("expected digit in JSON number")
  }
  let first = self.chars[self.pos]
  if first == '0' {
    self.pos += 1
    if self.pos < self.len && is_ascii_digit(self.chars[self.pos]) {
      raise JsonParseError("leading zero in JSON number")
    }
  } else if first >= '1' && first <= '9' {
    self.pos += 1
    while self.pos < self.len && is_ascii_digit(self.chars[self.pos]) {
      self.pos += 1
    }
  } else {
    raise JsonParseError("invalid JSON number")
  }
  if self.pos < self.len && self.chars[self.pos] == '.' {
    self.pos += 1
    if self.pos >= self.len || !is_ascii_digit(self.chars[self.pos]) {
      raise JsonParseError("expected fractional digits in JSON number")
    }
    while self.pos < self.len && is_ascii_digit(self.chars[self.pos]) {
      self.pos += 1
    }
  }
  if self.pos < self.len &&
    (self.chars[self.pos] == 'e' || self.chars[self.pos] == 'E') {
    self.pos += 1
    if self.pos < self.len &&
      (self.chars[self.pos] == '+' || self.chars[self.pos] == '-') {
      self.pos += 1
    }
    if self.pos >= self.len || !is_ascii_digit(self.chars[self.pos]) {
      raise JsonParseError("expected exponent digits in JSON number")
    }
    while self.pos < self.len && is_ascii_digit(self.chars[self.pos]) {
      self.pos += 1
    }
  }
  slice_chars(self.chars, start, self.pos)
}

///|
fn JsonParser::expect_literal(
  self : JsonParser,
  lit : String,
) -> Unit raise JsonParseError {
  for expected in lit {
    if self.pos >= self.len || self.chars[self.pos] != expected {
      raise JsonParseError("invalid JSON literal")
    }
    self.pos += 1
  }
}

///|
fn JsonParser::parse_value(
  self : JsonParser,
  depth : Int32,
) -> JsonValue raise JsonParseError {
  self.nodes += 1
  if self.nodes > MAX_JSON_NODES {
    raise JsonResourceError(
      "JSON value count exceeds limit (\{MAX_JSON_NODES})",
    )
  }
  self.skip_ws()
  if self.pos >= self.len {
    raise JsonParseError("unexpected end of JSON input")
  }
  let ch = self.chars[self.pos]
  match ch {
    'n' => {
      self.expect_literal("null")
      JNull
    }
    't' => {
      self.expect_literal("true")
      JBool(true)
    }
    'f' => {
      self.expect_literal("false")
      JBool(false)
    }
    '"' => JString(self.parse_string())
    '[' => {
      let next_depth = depth + 1
      if next_depth > MAX_JSON_DEPTH {
        raise JsonResourceError(
          "JSON nesting depth exceeds limit (\{MAX_JSON_DEPTH})",
        )
      }
      self.pos += 1
      self.skip_ws()
      let items : Array[JsonValue] = []
      if self.pos < self.len && self.chars[self.pos] == ']' {
        self.pos += 1
        return JArray(items)
      }
      while true {
        let item = self.parse_value(next_depth)
        items.push(item)
        self.skip_ws()
        if self.pos >= self.len {
          raise JsonParseError("unterminated JSON array")
        }
        let sep = self.chars[self.pos]
        if sep == ',' {
          self.pos += 1
        } else if sep == ']' {
          self.pos += 1
          break
        } else {
          raise JsonParseError("expected ',' or ']' in JSON array")
        }
      }
      JArray(items)
    }
    '{' => {
      let next_depth = depth + 1
      if next_depth > MAX_JSON_DEPTH {
        raise JsonResourceError(
          "JSON nesting depth exceeds limit (\{MAX_JSON_DEPTH})",
        )
      }
      self.pos += 1
      self.skip_ws()
      let pairs : Array[(String, JsonValue)] = []
      let positions : Map[String, Int32] = Map([])
      if self.pos < self.len && self.chars[self.pos] == '}' {
        self.pos += 1
        return JObject(pairs)
      }
      while true {
        self.skip_ws()
        let key = self.parse_string()
        self.skip_ws()
        if self.pos >= self.len || self.chars[self.pos] != ':' {
          raise JsonParseError("expected ':' after JSON object key")
        }
        self.pos += 1
        let val = self.parse_value(next_depth)
        match positions.get(key) {
          Some(idx) => pairs[idx] = (key, val)
          None => {
            positions.set(key, pairs.length())
            pairs.push((key, val))
          }
        }
        self.skip_ws()
        if self.pos >= self.len {
          raise JsonParseError("unterminated JSON object")
        }
        let sep = self.chars[self.pos]
        if sep == ',' {
          self.pos += 1
        } else if sep == '}' {
          self.pos += 1
          break
        } else {
          raise JsonParseError("expected ',' or '}' in JSON object")
        }
      }
      JObject(pairs)
    }
    '-' | '0' | '1' | '2' | '3' | '4' | '5' | '6' | '7' | '8' | '9' =>
      JNumber(self.parse_number())
    _ => raise JsonParseError("unexpected character in JSON input")
  }
}

///|
fn parse_json_classified(input : String) -> Result[JsonValue, JsonParseFailure] {
  let chars = input.to_array()
  let parser : JsonParser = { chars, len: chars.length(), pos: 0, nodes: 0, }
  let val = parser.parse_value(0) catch {
    JsonParseError(msg) => return Err(SyntaxFailure(msg))
    JsonResourceError(msg) => return Err(ResourceFailure(msg))
  }
  parser.skip_ws()
  if parser.pos < parser.len {
    return Err(SyntaxFailure("trailing characters after JSON root value"))
  }
  Ok(val)
}

///|
/// Parses a strict RFC 8259 JSON document with bounded nesting depth (`<= 64`)
/// and bounded value node count.
pub fn JsonValue::parse(input : String) -> Result[JsonValue, String] {
  match parse_json_classified(input) {
    Ok(v) => Ok(v)
    Err(SyntaxFailure(msg)) | Err(ResourceFailure(msg)) => Err(msg)
  }
}

///|
fn hex_lower(n : Int32) -> Char {
  let d = n & 0xF
  if d < 10 {
    Int32::unsafe_to_char(48 + d)
  } else {
    Int32::unsafe_to_char(97 + d - 10)
  }
}

///|
fn write_json_escaped_string(buf : StringBuilder, s : String) -> Unit {
  buf.write_char('"')
  for ch in s {
    match ch {
      '"' => buf.write_string("\\\"")
      '\\' => buf.write_string("\\\\")
      '\u{08}' => buf.write_string("\\b")
      '\u{0c}' => buf.write_string("\\f")
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      _ => {
        let code = ch.to_int()
        if code < 0x20 {
          buf.write_string("\\u00")
          buf.write_char(hex_lower(code >> 4))
          buf.write_char(hex_lower(code))
        } else {
          buf.write_char(ch)
        }
      }
    }
  }
  buf.write_char('"')
}

///|
fn write_json_value(buf : StringBuilder, val : JsonValue) -> Unit {
  match val {
    JNull => buf.write_string("null")
    JBool(true) => buf.write_string("true")
    JBool(false) => buf.write_string("false")
    JNumber(raw) => buf.write_string(raw)
    JString(s) => write_json_escaped_string(buf, s)
    JArray(items) => {
      buf.write_char('[')
      for i, item in items {
        if i > 0 {
          buf.write_char(',')
        }
        write_json_value(buf, item)
      }
      buf.write_char(']')
    }
    JObject(pairs) => {
      buf.write_char('{')
      for i, pair in pairs {
        if i > 0 {
          buf.write_char(',')
        }
        write_json_escaped_string(buf, pair.0)
        buf.write_char(':')
        write_json_value(buf, pair.1)
      }
      buf.write_char('}')
    }
  }
}

///|
/// Serializes `self` into compact RFC 8259 JSON text.
pub fn JsonValue::stringify(self : JsonValue) -> String {
  let buf = StringBuilder()
  write_json_value(buf, self)
  buf.to_string()
}
