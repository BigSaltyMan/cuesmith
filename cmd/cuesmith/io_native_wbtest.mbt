///|
extern "C" fn cuesmith_test_win_replace_recovery() -> Bytes = "cuesmith_test_win_replace_recovery"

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
