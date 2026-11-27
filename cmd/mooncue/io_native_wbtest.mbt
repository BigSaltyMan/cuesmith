///|
extern "C" fn mooncue_test_win_replace_recovery() -> Bytes = "mooncue_test_win_replace_recovery"

///|
test "io_native: windows ReplaceFileW rollback and backup preservation" {
  let raw = mooncue_test_win_replace_recovery()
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
    assert_true(msg.contains(".mooncue_bak_test_"))
  }
}
