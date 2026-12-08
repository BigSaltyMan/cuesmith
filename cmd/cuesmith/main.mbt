///|
extern "C" fn cuesmith_init_stdio() -> Unit = "cuesmith_init_stdio"

///|
#borrow(path)
extern "C" fn cuesmith_read_file(path : Bytes, max_bytes : Int32) -> Bytes = "cuesmith_read_file"

///|
extern "C" fn cuesmith_read_stdin(max_bytes : Int32) -> Bytes = "cuesmith_read_stdin"

///|
extern "C" fn cuesmith_read_stdin_chunk(max_bytes : Int32) -> Bytes = "cuesmith_read_stdin_chunk"

///|
#borrow(path, data)
extern "C" fn cuesmith_write_file_atomic(path : Bytes, data : Bytes) -> Bytes = "cuesmith_write_file_atomic"

///|
#borrow(data)
extern "C" fn cuesmith_write_stdout(data : Bytes) -> Int32 = "cuesmith_write_stdout"

///|
#borrow(data)
extern "C" fn cuesmith_write_stderr(data : Bytes) -> Int32 = "cuesmith_write_stderr"

///|
extern "C" fn cuesmith_exit(code : Int32) -> Unit = "cuesmith_exit"

///|
#borrow(path)
extern "C" fn cuesmith_path_kind(path : Bytes) -> Int32 = "cuesmith_path_kind"

///|
#borrow(path)
extern "C" fn cuesmith_list_dir(path : Bytes, max_entries : Int32) -> Bytes = "cuesmith_list_dir"

///|
extern "C" fn cuesmith_getcwd() -> Bytes = "cuesmith_getcwd"

///|
#borrow(path)
extern "C" fn cuesmith_read_file_nofollow(
  path : Bytes,
  max_bytes : Int32,
) -> Bytes = "cuesmith_read_file_nofollow"

///|
fn has_nul_byte(s : String) -> Bool {
  for ch in s {
    if ch == '\u{0000}' {
      return true
    }
  }
  false
}

///|
fn ascii_lower(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 65 && c <= 90 {
      buf.write_char((c + 32).to_char().unwrap())
    } else {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn encode_utf8(s : String) -> Bytes {
  let out : Array[Byte] = []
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
  Bytes::from_array(out)
}

///|
fn hex_nibble_lower(n : Int32) -> Char {
  match n & 0xF {
    0 => '0'
    1 => '1'
    2 => '2'
    3 => '3'
    4 => '4'
    5 => '5'
    6 => '6'
    7 => '7'
    8 => '8'
    9 => '9'
    10 => 'a'
    11 => 'b'
    12 => 'c'
    13 => 'd'
    14 => 'e'
    _ => 'f'
  }
}

///|
fn byte_to_hex_lower(b : Int32) -> String {
  let buf = StringBuilder()
  buf.write_char(hex_nibble_lower(b >> 4))
  buf.write_char(hex_nibble_lower(b))
  buf.to_string()
}

///|
fn decode_utf8_strict_range(
  bytes : Bytes,
  start : Int32,
  end : Int32,
) -> Result[String, String] {
  let buf = StringBuilder()
  let mut i = start
  while i < end {
    let b0 = bytes[i].to_int()
    if b0 < 0x80 {
      buf.write_char(b0.to_char().unwrap())
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= end {
        return Err("truncated 2-byte UTF-8 sequence at offset \{i - start}")
      }
      let b1 = bytes[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at offset \{i + 1 - start}")
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= end {
        return Err("truncated 3-byte UTF-8 sequence at offset \{i - start}")
      }
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at offset \{i - start}")
      }
      if b0 == 0xE0 && b1 < 0xA0 {
        return Err("overlong 3-byte UTF-8 sequence at offset \{i - start}")
      }
      if b0 == 0xED && b1 >= 0xA0 {
        return Err("UTF-8 surrogate code point at offset \{i - start}")
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= end {
        return Err("truncated 4-byte UTF-8 sequence at offset \{i - start}")
      }
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      let b3 = bytes[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at offset \{i - start}")
      }
      if b0 == 0xF0 && b1 < 0x90 {
        return Err("overlong 4-byte UTF-8 sequence at offset \{i - start}")
      }
      if b0 == 0xF4 && b1 > 0x8F {
        return Err("UTF-8 code point out of range at offset \{i - start}")
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 4
    } else {
      let hex = byte_to_hex_lower(b0)
      return Err("invalid UTF-8 leading byte 0x\{hex} at offset \{i - start}")
    }
  }
  Ok(buf.to_string())
}

///|
fn decode_utf8_strict(bytes : Bytes, start : Int32) -> Result[String, String] {
  decode_utf8_strict_range(bytes, start, bytes.length())
}

///|
fn decode_error_msg(bytes : Bytes) -> String {
  match decode_utf8_strict(bytes, 1) {
    Ok(s) => s
    Err(_) => "OS I/O error"
  }
}

///|
fn handle_read_result(
  raw : Bytes,
  max_bytes : Int32,
) -> Result[String, @cli.CliIoError] {
  if raw.length() == 0 {
    return Err(IoFailure("empty native I/O response"))
  }
  match raw[0].to_int() {
    0 =>
      match decode_utf8_strict(raw, 1) {
        Ok(text) => Ok(text)
        Err(msg) => Err(InvalidUtf8(msg, raw.length() - 1))
      }
    1 => Err(NotFound(decode_error_msg(raw)))
    2 => {
      let actual = if max_bytes < 0 {
        0
      } else if max_bytes < 2147483647 {
        max_bytes + 1
      } else {
        max_bytes
      }
      Err(TooLarge(actual, max_bytes))
    }
    _ => Err(IoFailure(decode_error_msg(raw)))
  }
}

///|
fn handle_write_result(raw : Bytes) -> Result[Unit, @cli.CliIoError] {
  if raw.length() == 0 {
    return Err(IoFailure("empty native I/O response"))
  }
  match raw[0].to_int() {
    0 => Ok(())
    _ => Err(IoFailure(decode_error_msg(raw)))
  }
}

///|
fn native_cli_io() -> @cli.CliIo {
  {
    read_file: fn(path, max_bytes) {
      let raw = cuesmith_read_file(encode_utf8(path), max_bytes)
      handle_read_result(raw, max_bytes)
    },
    write_file_atomic: fn(path, content) {
      let raw = cuesmith_write_file_atomic(
        encode_utf8(path),
        encode_utf8(content),
      )
      handle_write_result(raw)
    },
    read_stdin: fn(max_bytes) {
      let raw = cuesmith_read_stdin(max_bytes)
      handle_read_result(raw, max_bytes)
    },
    write_stdout: fn(text) {
      if cuesmith_write_stdout(encode_utf8(text)) == 0 {
        Ok(())
      } else {
        Err(IoFailure("failed to write to stdout"))
      }
    },
    write_stderr: fn(text) {
      if cuesmith_write_stderr(encode_utf8(text)) == 0 {
        Ok(())
      } else {
        Err(IoFailure("failed to write to stderr"))
      }
    },
  }
}

///|
fn native_lsp_stdio() -> @cli.LspStdio {
  {
    read_chunk: fn(max_bytes) {
      let raw = cuesmith_read_stdin_chunk(max_bytes)
      if raw.length() == 0 {
        return Err(IoFailure("empty native I/O response"))
      }
      match raw[0].to_int() {
        0 =>
          if raw.length() == 1 {
            Ok(b"")
          } else {
            Ok(
              Bytes::from_array(
                Array::makei(raw.length() - 1, fn(i) { raw[i + 1] }),
              ),
            )
          }
        _ => Err(IoFailure(decode_error_msg(raw)))
      }
    },
    write_bytes: fn(data) {
      if cuesmith_write_stdout(data) == 0 {
        Ok(())
      } else {
        Err(IoFailure("failed to write LSP response to stdout"))
      }
    },
  }
}

///|
fn map_fs_io_failure(msg : String) -> @modsys.FsError {
  let lower = ascii_lower(msg)
  if lower.contains("symlink") || lower.contains("reparse") {
    SymlinkRejected(msg)
  } else {
    IoFailure(msg)
  }
}

///|
fn map_too_large(max_limit : Int32) -> @modsys.FsError {
  let actual = if max_limit < 0 {
    0
  } else if max_limit < 2147483647 {
    max_limit + 1
  } else {
    max_limit
  }
  TooLarge(actual, max_limit)
}

///|
fn decode_dir_entries(raw : Bytes) -> Result[Array[String], @modsys.FsError] {
  let out : Array[String] = []
  if raw.length() <= 1 {
    return Ok(out)
  }
  let mut start = 1
  let mut i = 1
  while i < raw.length() {
    if raw[i] == b'\x00' {
      if i == start {
        return Err(IoFailure("empty directory entry in native listing"))
      }
      match decode_utf8_strict_range(raw, start, i) {
        Ok(name) => out.push(name)
        Err(msg) => return Err(InvalidUtf8(msg))
      }
      start = i + 1
    }
    i += 1
  }
  if start >= raw.length() {
    return Err(IoFailure("unexpected trailing NUL byte in directory listing"))
  }
  match decode_utf8_strict_range(raw, start, raw.length()) {
    Ok(name) => out.push(name)
    Err(msg) => return Err(InvalidUtf8(msg))
  }
  Ok(out)
}

///|
fn handle_mod_read_result(
  raw : Bytes,
  max_bytes : Int32,
) -> Result[String, @modsys.FsError] {
  if raw.length() == 0 {
    return Err(IoFailure("empty native I/O response"))
  }
  match raw[0].to_int() {
    0 =>
      match decode_utf8_strict(raw, 1) {
        Ok(text) => Ok(text)
        Err(msg) => Err(InvalidUtf8(msg))
      }
    1 => Err(NotFound(decode_error_msg(raw)))
    2 => Err(map_too_large(max_bytes))
    _ => Err(map_fs_io_failure(decode_error_msg(raw)))
  }
}

///|
fn handle_mod_list_dir_result(
  raw : Bytes,
  max_entries : Int32,
) -> Result[Array[String], @modsys.FsError] {
  if raw.length() == 0 {
    return Err(IoFailure("empty native I/O response"))
  }
  match raw[0].to_int() {
    0 => decode_dir_entries(raw)
    1 => Err(NotFound(decode_error_msg(raw)))
    2 => Err(map_too_large(max_entries))
    _ => Err(map_fs_io_failure(decode_error_msg(raw)))
  }
}

///|
fn native_cwd() -> String {
  let raw = cuesmith_getcwd()
  if raw.length() > 1 && raw[0].to_int() == 0 {
    match decode_utf8_strict(raw, 1) {
      Ok(path) => if path.is_empty() { "." } else { path }
      Err(_) => "."
    }
  } else {
    "."
  }
}

///|
fn native_module_fs() -> @modsys.ModuleFs {
  {
    read_file: fn(path, max_bytes) {
      if has_nul_byte(path) {
        return Err(PathEscape("path contains NUL byte"))
      }
      let raw = cuesmith_read_file_nofollow(encode_utf8(path), max_bytes)
      handle_mod_read_result(raw, max_bytes)
    },
    list_dir: fn(path, max_entries) {
      if has_nul_byte(path) {
        return Err(PathEscape("path contains NUL byte"))
      }
      let raw = cuesmith_list_dir(encode_utf8(path), max_entries)
      handle_mod_list_dir_result(raw, max_entries)
    },
    path_kind: fn(path) {
      if has_nul_byte(path) {
        return Err(PathEscape("path contains NUL byte"))
      }
      match cuesmith_path_kind(encode_utf8(path)) {
        0 => Ok(Missing)
        1 => Ok(File)
        2 => Ok(Dir)
        3 => Ok(SymlinkOrSpecial)
        _ => Err(IoFailure("failed to stat path '\{path}'"))
      }
    },
  }
}

///|
fn native_read_bytes() -> (String, Int32) -> Result[Bytes, @modsys.FsError] {
  fn(path : String, max_bytes : Int32) -> Result[Bytes, @modsys.FsError] {
    if has_nul_byte(path) {
      return Err(PathEscape("path contains NUL byte"))
    }
    let raw = cuesmith_read_file_nofollow(encode_utf8(path), max_bytes)
    if raw.length() == 0 {
      return Err(IoFailure("empty native I/O response"))
    }
    match raw[0].to_int() {
      0 =>
        if raw.length() == 1 {
          Ok(b"")
        } else {
          Ok(
            Bytes::from_array(
              Array::makei(raw.length() - 1, fn(i) { raw[i + 1] }),
            ),
          )
        }
      1 => Err(NotFound(decode_error_msg(raw)))
      2 => Err(map_too_large(max_bytes))
      _ => Err(map_fs_io_failure(decode_error_msg(raw)))
    }
  }
}

///|
fn main {
  cuesmith_init_stdio()
  let all_args = @env.args()
  let sub_args : Array[String] = []
  for i in 1..<all_args.length() {
    sub_args.push(all_args[i])
  }
  let code = @cli.run_cli_with_bytes(
    sub_args,
    native_cli_io(),
    fs=native_module_fs(),
    read_bytes=native_read_bytes(),
    cwd=native_cwd(),
    lsp_stdio=native_lsp_stdio(),
  )
  cuesmith_exit(code)
}
