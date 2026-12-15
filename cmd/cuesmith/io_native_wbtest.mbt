///|
extern "C" fn cuesmith_test_win_replace_recovery() -> Bytes = "cuesmith_test_win_replace_recovery"

///|
extern "C" fn wb_cuesmith_is_windows() -> Int32 = "cuesmith_test_is_windows"

///|
test "io_native: windows ReplaceFileW rollback and backup preservation" {
  let raw = cuesmith_test_win_replace_recovery()
  assert_true(raw.length() > 0)
  let msg = match decode_utf8_strict(raw, 1) {
    Ok(s) => s
    Err(e) => fail("failed to decode native test payload as UTF-8: \{e}")
  }
  if raw[0].to_int() != 0 {
    fail("windows replace-failure recovery test failed: \{msg}")
  }
  if msg != "skipped on non-Windows" {
    assert_true(msg.contains("original file preserved at "))
    assert_true(msg.contains("original file may be located at "))
    assert_true(msg.contains(".cuesmith_bak_test_"))
    assert_true(
      msg.contains(
        "foreign_wbak_untouched: failed to replace target file atomically",
      ),
    )
    assert_true(
      msg.contains(
        "swapped_wbak_unknown: failed to replace target file atomically; original file may be located at ",
      ),
    )
    assert_true(
      msg.contains(
        "handle_ops_verified: rollback_rename toctou_rename toctou_delete verified_delete replace_cleanup rollback_fail_swapped_wbak_unknown",
      ),
    )
  }
}

///|
#borrow(path)
extern "C" fn wb_cuesmith_path_kind(path : Bytes) -> Int32 = "cuesmith_path_kind"

///|
#borrow(path)
extern "C" fn wb_cuesmith_list_dir(path : Bytes, max_entries : Int32) -> Bytes = "cuesmith_list_dir"

///|
extern "C" fn wb_cuesmith_getcwd() -> Bytes = "cuesmith_getcwd"

///|
#borrow(path)
extern "C" fn wb_cuesmith_read_file_nofollow(
  path : Bytes,
  max_bytes : Int32,
) -> Bytes = "cuesmith_read_file_nofollow"

///|
fn wb_split_nul_entries(raw : Bytes) -> Array[String] raise Error {
  let out : Array[String] = []
  if raw.length() <= 1 {
    return out
  }
  let mut start = 1
  let mut i = 1
  while i < raw.length() {
    if raw[i] == b'\x00' {
      let slice = Bytes::from_array(
        Array::makei(i - start, fn(j) { raw[start + j] }),
      )
      match decode_utf8_strict(slice, 0) {
        Ok(name) => out.push(name)
        Err(e) => fail("invalid UTF-8 dir entry: \{e}")
      }
      start = i + 1
    }
    i += 1
  }
  if start == raw.length() {
    fail("unexpected trailing NUL byte in directory listing")
  }
  let tail = Bytes::from_array(
    Array::makei(raw.length() - start, fn(j) { raw[start + j] }),
  )
  match decode_utf8_strict(tail, 0) {
    Ok(name) => out.push(name)
    Err(e) => fail("invalid UTF-8 dir entry: \{e}")
  }
  out
}

///|
test "io_native: path_kind, getcwd, list_dir, and read_file_nofollow" {
  let cwd_raw = wb_cuesmith_getcwd()
  assert_true(cwd_raw.length() > 1)
  assert_eq(cwd_raw[0].to_int(), 0)
  let cwd = match decode_utf8_strict(cwd_raw, 1) {
    Ok(s) => s
    Err(e) => fail("getcwd returned invalid UTF-8: \{e}")
  }
  assert_true(cwd.length() > 0)
  assert_eq(wb_cuesmith_path_kind(encode_utf8(cwd)), 2)

  // path_kind: invalid inputs, missing, file, dir
  assert_eq(wb_cuesmith_path_kind(b""), 4)
  assert_eq(wb_cuesmith_path_kind(encode_utf8("bad\u0000path")), 4)
  assert_eq(wb_cuesmith_path_kind(Bytes::from_array([b'\xff', b'\xfe'])), 4)
  assert_eq(
    wb_cuesmith_path_kind(encode_utf8("missing_cuesmith_wbtest_path.cue")),
    0,
  )
  assert_eq(wb_cuesmith_path_kind(encode_utf8("cmd/cuesmith/io_native.c")), 1)
  assert_eq(wb_cuesmith_path_kind(encode_utf8("cmd/cuesmith")), 2)

  // list_dir: normal directory listing + overflow + error cases
  let dir_raw = wb_cuesmith_list_dir(encode_utf8("cmd/cuesmith"), 64)
  assert_true(dir_raw.length() > 1)
  assert_eq(dir_raw[0].to_int(), 0)
  let entries = wb_split_nul_entries(dir_raw)
  assert_true(entries.contains("io_native.c"))
  assert_true(entries.contains("io_native_wbtest.mbt"))
  assert_true(entries.contains("main.mbt"))
  assert_true(entries.contains("moon.pkg"))
  assert_false(entries.contains("."))
  assert_false(entries.contains(".."))

  let dir_overflow = wb_cuesmith_list_dir(encode_utf8("cmd/cuesmith"), 1)
  assert_true(dir_overflow.length() >= 1)
  assert_eq(dir_overflow[0].to_int(), 2)

  let dir_zero = wb_cuesmith_list_dir(encode_utf8("cmd/cuesmith"), 0)
  assert_eq(dir_zero[0].to_int(), 3)

  let dir_on_file = wb_cuesmith_list_dir(
    encode_utf8("cmd/cuesmith/io_native.c"),
    16,
  )
  assert_eq(dir_on_file[0].to_int(), 3)

  let dir_missing = wb_cuesmith_list_dir(
    encode_utf8("missing_cuesmith_wbtest_dir"),
    16,
  )
  assert_eq(dir_missing[0].to_int(), 1)

  let dir_empty_path = wb_cuesmith_list_dir(b"", 16)
  assert_eq(dir_empty_path[0].to_int(), 3)

  // read_file_nofollow: success, too large, directory, missing, invalid path
  let file_raw = wb_cuesmith_read_file_nofollow(
    encode_utf8("cmd/cuesmith/moon.pkg"),
    65536,
  )
  assert_eq(file_raw[0].to_int(), 0)
  let file_text = match decode_utf8_strict(file_raw, 1) {
    Ok(s) => s
    Err(e) => fail("read_file_nofollow returned invalid UTF-8: \{e}")
  }
  assert_true(file_text.contains("io_native.c"))

  let file_too_large = wb_cuesmith_read_file_nofollow(
    encode_utf8("cmd/cuesmith/moon.pkg"),
    4,
  )
  assert_eq(file_too_large[0].to_int(), 2)

  let file_dir = wb_cuesmith_read_file_nofollow(
    encode_utf8("cmd/cuesmith"),
    65536,
  )
  assert_eq(file_dir[0].to_int(), 3)
  match decode_utf8_strict(file_dir, 1) {
    Ok(msg) => assert_eq(msg, "path is a directory")
    Err(e) => fail("invalid UTF-8 error message for dir: \{e}")
  }

  // Special / device file rejection (NUL on Windows, /dev/null on POSIX)
  if wb_cuesmith_is_windows() != 0 {
    let dev_raw = wb_cuesmith_read_file_nofollow(encode_utf8("NUL"), 65536)
    assert_eq(dev_raw[0].to_int(), 3)
    match decode_utf8_strict(dev_raw, 1) {
      Ok(msg) => assert_eq(msg, "special file not allowed")
      Err(e) => fail("invalid UTF-8 error message for NUL: \{e}")
    }
  } else {
    let dev_raw = wb_cuesmith_read_file_nofollow(
      encode_utf8("/dev/null"),
      65536,
    )
    assert_eq(dev_raw[0].to_int(), 3)
    match decode_utf8_strict(dev_raw, 1) {
      Ok(msg) => assert_eq(msg, "path is not a regular file")
      Err(e) => fail("invalid UTF-8 error message for /dev/null: \{e}")
    }
  }

  let file_missing = wb_cuesmith_read_file_nofollow(
    encode_utf8("missing_cuesmith_wbtest_file.cue"),
    65536,
  )
  assert_eq(file_missing[0].to_int(), 1)

  let file_empty = wb_cuesmith_read_file_nofollow(b"", 65536)
  assert_eq(file_empty[0].to_int(), 3)

  let file_nul = wb_cuesmith_read_file_nofollow(
    encode_utf8("bad\u0000file"),
    65536,
  )
  assert_eq(file_nul[0].to_int(), 3)
}

///|
extern "C" fn wb_cuesmith_read_stdin_chunk(max_bytes : Int32) -> Bytes = "cuesmith_read_stdin_chunk"

///|
test "io_native: read_stdin_chunk rejects non-positive max_bytes" {
  let zero = wb_cuesmith_read_stdin_chunk(0)
  assert_true(zero.length() > 1)
  assert_eq(zero[0].to_int(), 3)
  match decode_utf8_strict(zero, 1) {
    Ok(msg) => assert_eq(msg, "invalid max_bytes")
    Err(e) => fail("invalid UTF-8 error message: \{e}")
  }

  let neg = wb_cuesmith_read_stdin_chunk(-1)
  assert_true(neg.length() > 1)
  assert_eq(neg[0].to_int(), 3)
  match decode_utf8_strict(neg, 1) {
    Ok(msg) => assert_eq(msg, "invalid max_bytes")
    Err(e) => fail("invalid UTF-8 error message: \{e}")
  }
}
