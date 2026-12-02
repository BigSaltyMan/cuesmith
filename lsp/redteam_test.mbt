///|
fn rt_bytes_from_ascii_and_raw(header : String, tail : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for ch in header {
    out.push(ch.to_int().to_byte())
  }
  for b in tail {
    out.push(b.to_byte())
  }
  Bytes::from_array(out)
}

///|
fn rt_repeat_str(s : String, n : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<n {
    buf.write_string(s)
  }
  buf.to_string()
}

///|
fn rt_did_change(
  server : @lsp.LspServer,
  uri : String,
  version : Int32,
  changes : Array[@lsp.JsonValue],
) -> Array[@lsp.JsonValue] raise {
  let raw = server.handle_json(
    make_notif(
      "textDocument/didChange",
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("uri", JString(uri)),
            ("version", @lsp.JsonValue::int(version)),
          ]),
        ),
        ("contentChanges", JArray(changes)),
      ]),
    ),
  )
  let out : Array[@lsp.JsonValue] = []
  for r in raw {
    out.push(parse_json_ok(r))
  }
  out
}

///|
fn rt_did_close(
  server : @lsp.LspServer,
  uri : String,
) -> Array[@lsp.JsonValue] raise {
  let raw = server.handle_json(
    make_notif(
      "textDocument/didClose",
      @lsp.JsonValue::obj([
        ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
      ]),
    ),
  )
  let out : Array[@lsp.JsonValue] = []
  for r in raw {
    out.push(parse_json_ok(r))
  }
  out
}

///|
fn rt_change_event(
  range_opt : @lsp.JsonValue?,
  new_text : String,
) -> @lsp.JsonValue {
  match range_opt {
    Some(r) => @lsp.JsonValue::obj([("range", r), ("text", JString(new_text))])
    None => @lsp.JsonValue::obj([("text", JString(new_text))])
  }
}

///|
test "lsp redteam: malformed framing attacks against FrameReader and feed_bytes" {
  // 1. Negative Content-Length: -5
  let r_neg = @lsp.FrameReader::new()
  match r_neg.push_bytes(utf8_bytes("Content-Length: -5\r\n\r\n")) {
    Err(InvalidHeader(_)) => ()
    Err(e) => fail("expected InvalidHeader for -5, got \{e.format()}")
    Ok(_) => fail("expected InvalidHeader for -5, got Ok")
  }
  assert_false(r_neg.has_pending())

  // 2. Overflow Content-Length: 99999999999999999999
  let r_ovf = @lsp.FrameReader::new()
  match
    r_ovf.push_bytes(utf8_bytes("Content-Length: 99999999999999999999\r\n\r\n")) {
    Err(InvalidHeader(_)) => ()
    Err(e) => fail("expected InvalidHeader for overflow, got \{e.format()}")
    Ok(_) => fail("expected InvalidHeader for overflow, got Ok")
  }
  assert_false(r_ovf.has_pending())

  // 3. Non-digit Content-Length: 10abc, +10, empty
  for bad_val in ["10abc", "+10", "  ", "10 20"] {
    let r = @lsp.FrameReader::new()
    match r.push_bytes(utf8_bytes("Content-Length: \{bad_val}\r\n\r\n")) {
      Err(InvalidHeader(_)) => ()
      Err(e) =>
        fail("expected InvalidHeader for `\{bad_val}`, got \{e.format()}")
      Ok(_) => fail("expected InvalidHeader for `\{bad_val}`, got Ok")
    }
    assert_false(r.has_pending())
  }

  // 4. Duplicate conflicting Content-Length
  let r_dup = @lsp.FrameReader::new()
  match
    r_dup.push_bytes(
      utf8_bytes("Content-Length: 2\r\nContent-Length: 4\r\n\r\n{}"),
    ) {
    Err(InvalidHeader(_)) => ()
    Err(e) =>
      fail(
        "expected InvalidHeader for duplicate conflicting, got \{e.format()}",
      )
    Ok(_) => fail("expected InvalidHeader for duplicate conflicting, got Ok")
  }
  assert_false(r_dup.has_pending())

  // 5. Missing Content-Length
  let r_miss = @lsp.FrameReader::new()
  match
    r_miss.push_bytes(
      utf8_bytes("Content-Type: application/vscode-jsonrpc\r\n\r\n{}"),
    ) {
    Err(MissingContentLength) => ()
    Err(e) => fail("expected MissingContentLength, got \{e.format()}")
    Ok(_) => fail("expected MissingContentLength, got Ok")
  }
  assert_false(r_miss.has_pending())

  // 6. Oversized > max_frame_bytes
  let r_big_frame = @lsp.FrameReader::new(max_frame_bytes=64)
  match r_big_frame.push_bytes(utf8_bytes("Content-Length: 65\r\n\r\n")) {
    Err(FrameTooLarge(65, 64)) => ()
    Err(e) => fail("expected FrameTooLarge(65, 64), got \{e.format()}")
    Ok(_) => fail("expected FrameTooLarge(65, 64), got Ok")
  }
  assert_false(r_big_frame.has_pending())

  // 7. Header > DEFAULT_MAX_HEADER_BYTES without \r\n\r\n (and with \r\n\r\n)
  let r_hdr_unterm = @lsp.FrameReader::new()
  let huge_hdr = "X-Pad: " + rt_repeat_str("A", @lsp.DEFAULT_MAX_HEADER_BYTES)
  match r_hdr_unterm.push_bytes(utf8_bytes(huge_hdr)) {
    Err(HeaderTooLarge(_)) => ()
    Err(e) =>
      fail("expected HeaderTooLarge without terminator, got \{e.format()}")
    Ok(_) => fail("expected HeaderTooLarge without terminator, got Ok")
  }
  assert_false(r_hdr_unterm.has_pending())

  let r_hdr_term = @lsp.FrameReader::new()
  let huge_hdr_term = "Content-Length: 2\r\nX-Pad: " +
    rt_repeat_str("B", @lsp.DEFAULT_MAX_HEADER_BYTES) +
    "\r\n\r\n{}"
  match r_hdr_term.push_bytes(utf8_bytes(huge_hdr_term)) {
    Err(HeaderTooLarge(_)) => ()
    Err(e) => fail("expected HeaderTooLarge with terminator, got \{e.format()}")
    Ok(_) => fail("expected HeaderTooLarge with terminator, got Ok")
  }
  assert_false(r_hdr_term.has_pending())

  // 8. Invalid UTF-8 payload bytes fail closed with InvalidUtf8
  let invalid_utf8_cases : Array[(String, Array[Int32])] = [
    ("Content-Length: 2\r\n\r\n", [0xC0, 0xAF]), // overlong 2-byte '/'
    ("Content-Length: 3\r\n\r\n", [0xE0, 0x80, 0xAF]), // overlong 3-byte '/'
    ("Content-Length: 3\r\n\r\n", [0xED, 0xA0, 0x80]), // UTF-16 surrogate U+D800
    ("Content-Length: 3\r\n\r\n", [0xF0, 0x9F, 0x9A]), // truncated 4-byte emoji
    ("Content-Length: 1\r\n\r\n", [0xFF]), // illegal byte 0xFF
  ]
  for pair in invalid_utf8_cases {
    let r = @lsp.FrameReader::new()
    let raw = rt_bytes_from_ascii_and_raw(pair.0, pair.1)
    match r.push_bytes(raw) {
      Err(InvalidUtf8(_)) => ()
      Err(e) => fail("expected InvalidUtf8, got \{e.format()}")
      Ok(_) => fail("expected InvalidUtf8, got Ok")
    }
    assert_false(r.has_pending())

    // Also verify LspServer::feed_bytes propagates InvalidUtf8 cleanly
    let srv = @lsp.LspServer::new()
    match srv.feed_bytes(raw) {
      Err(InvalidUtf8(_)) => ()
      Err(e) => fail("expected feed_bytes InvalidUtf8, got \{e.format()}")
      Ok(_) => fail("expected feed_bytes InvalidUtf8, got Ok")
    }
  }
}

///|
test "lsp redteam: pathological JSON depth, surrogates, and invalid escapes return -32700 without panic" {
  let server = @lsp.LspServer::new()
  init_server(server)

  // 1. Nesting depth > MAX_JSON_DEPTH (64): '[' * 80 + ']' * 80
  let deep_arr = rt_repeat_str("[", 80) + rt_repeat_str("]", 80)
  let deep_arr_resps = server.handle_json(deep_arr)
  assert_eq(deep_arr_resps.length(), 1)
  let deep_arr_json = parse_json_ok(deep_arr_resps[0])
  assert_eq(
    deep_arr_json.get("error").unwrap().get("code").unwrap().as_int32(),
    Some(-32700),
  )

  // Deeply nested JSON-RPC object > MAX_JSON_DEPTH
  let deep_obj = rt_repeat_str("{\"a\":", 70) + "1" + rt_repeat_str("}", 70)
  let deep_obj_resps = server.handle_json(deep_obj)
  assert_eq(deep_obj_resps.length(), 1)
  let deep_obj_json = parse_json_ok(deep_obj_resps[0])
  assert_eq(
    deep_obj_json.get("error").unwrap().get("code").unwrap().as_int32(),
    Some(-32700),
  )

  // Exact boundary check on JsonValue::parse: 64 succeeds, 65 fails
  let ok_64 = rt_repeat_str("[", @lsp.MAX_JSON_DEPTH) +
    rt_repeat_str("]", @lsp.MAX_JSON_DEPTH)
  assert_true(@lsp.JsonValue::parse(ok_64) is Ok(_))
  let bad_65 = rt_repeat_str("[", @lsp.MAX_JSON_DEPTH + 1) +
    rt_repeat_str("]", @lsp.MAX_JSON_DEPTH + 1)
  assert_true(@lsp.JsonValue::parse(bad_65) is Err(_))

  // 2. Lone UTF-16 surrogates & invalid escapes -> -32700 ParseError, zero panics
  let bad_json_payloads = [
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\\uD800\"}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\\uDC00\"}",
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\\uD800\\u0041\"}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\\q\"}",
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\\u12\"}", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\\uZZZZ\"}",
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"unterminated\\", "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ctrl\u{01}\"}",
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"shutdown\"} trailing",
  ]
  for payload in bad_json_payloads {
    let resps = server.handle_json(payload)
    assert_eq(resps.length(), 1)
    let resp_json = parse_json_ok(resps[0])
    assert_eq(
      resp_json.get("error").unwrap().get("code").unwrap().as_int32(),
      Some(-32700),
    )
  }

  // Invalid JSON-RPC envelope shapes return -32600 cleanly
  for
    bad_rpc in [
      "[]", "{\"jsonrpc\":\"1.0\",\"id\":1,\"method\":\"shutdown\"}", "{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"shutdown\"}",
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\"}",
    ] {
    let resps = server.handle_json(bad_rpc)
    assert_eq(resps.length(), 1)
    let resp_json = parse_json_ok(resps[0])
    assert_eq(
      resp_json.get("error").unwrap().get("code").unwrap().as_int32(),
      Some(-32600),
    )
  }
}

///|
test "lsp redteam: high-frequency incremental edit burst, surrogate-pair boundaries, and open/close churn" {
  let server = @lsp.LspServer::new()
  init_server(server)
  let uri = "file:///burst.cue"
  let _ = did_open(server, uri, 1, "package main\nmsg: \"🚀a\"\n")

  // 35 incremental didChange edits including surrogate-pair splits, reversed ranges, and OOB ranges
  let mut ver : Int32 = 2
  for i in 0..<10 {
    // Reversed range inside line 1 (start > end) -> treated safely as insertion at start
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(1, 8, 1, 5)), ""),
    ])
    ver += 1
    // Surrogate-pair boundary: `msg: "` is 6 UTF-16 chars, `🚀` occupies [6, 8)
    // Editing at character 7 (middle of surrogate pair) snaps safely to 6 without panicking or corrupting UTF-16
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(1, 7, 1, 7)), "x"),
    ])
    ver += 1
    // Out-of-bounds line and character clamping + reversed multiline range
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(999, 999, 1, 0)), "// tail \{i}\n"),
    ])
    ver += 1
    // Multi-change batch in a single didChange notification
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(0, 0, 0, 0)), "// h\n"),
      rt_change_event(Some(lsp_range(0, 5, 0, 0)), ""),
    ])
    ver += 1
  }

  // Rapid didOpen / didClose churn across multiple documents
  for i in 0..<15 {
    let tmp_uri = "file:///churn_\{i}.cue"
    let _ = did_open(server, tmp_uri, 1, "package main\nfield_\{i}: \{i}\n")
    let close_notifs = rt_did_close(server, tmp_uri)
    assert_eq(find_diag_notification(close_notifs, tmp_uri), Some([]))
  }
  assert_eq(server.open_document_uris(), [uri])

  // Recover burst document with clean valid CUE and verify 0 diagnostics
  let final_notifs = rt_did_change(server, uri, ver, [
    rt_change_event(None, "package main\nemoji: \"🚀\"\nok: 1\n"),
  ])
  assert_eq(find_diag_notification(final_notifs, uri), Some([]))
}

///|
test "lsp redteam: adversarial CUE stress across LSP queries recovers cleanly on valid edit" {
  let bounded_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2000,
    max_depth: 32,
    max_disjunction_branches: 32,
  }
  let server = @lsp.LspServer::new(limits=bounded_limits)
  init_server(server)

  let uri = "file:///adv.cue"
  let adv_cases : Array[(String, @lsp.JsonValue)] = [
    // 1. Disjunction bomb exceeding max_disjunction_branches
    (
      "package main\nd: (1|2) & (1|2) & (1|2) & (1|2) & (1|2) & (1|2) & (1|2)\nx: d\n",
      lsp_pos(2, 0),
    ),
    // 2. Mutual cycle
    ("package main\na: b + 1\nb: a + 1\n", lsp_pos(1, 0)),
    // 3. Deeply nested braces exceeding parser depth
    (
      "package main\n" +
      rt_repeat_str("{ a: ", 150) +
      "1" +
      rt_repeat_str(" }", 150) +
      "\n",
      lsp_pos(1, 2),
    ),
    // 4. ReDoS-style regex pattern evaluated via linear-time Thompson NFA
    (
      "package main\ns: =~\"^(a+)+b$\"\nv: s & \"aaaaaaaaaaaaaaaaaaaaaaaa!\"\n",
      lsp_pos(2, 0),
    ),
  ]

  let mut req_id : Int32 = 10
  for idx, pair in adv_cases {
    let src = pair.0
    let pos = pair.1
    let open_notifs = did_open(server, uri, idx + 1, src)
    assert_true(find_diag_notification(open_notifs, uri) is Some(_))

    // Query hover, documentSymbol, completion, formatting, codeAction -> zero panics, valid JSON-RPC responses
    let queries : Array[(String, @lsp.JsonValue)] = [
      (
        "textDocument/hover",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", pos),
        ]),
      ),
      (
        "textDocument/documentSymbol",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
      (
        "textDocument/completion",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", pos),
        ]),
      ),
      (
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
      (
        "textDocument/codeAction",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(0, 0, 1, 0)),
          ("context", @lsp.JsonValue::obj([("diagnostics", JArray([]))])),
        ]),
      ),
    ]
    for q in queries {
      let resps = server.handle_json(make_req(req_id, q.0, q.1))
      req_id += 1
      assert_eq(resps.length(), 1)
      let json = parse_json_ok(resps[0])
      assert_true(json.get("result") is Some(_))
    }
  }

  // Follow-up valid edit MUST recover with clean [] diagnostics
  let rec_notifs = rt_did_change(server, uri, 100, [
    rt_change_event(None, "package main\n\n// recovered\nx: 42\n"),
  ])
  assert_eq(find_diag_notification(rec_notifs, uri), Some([]))

  // Verify hover works cleanly after recovery
  let hov_resps = server.handle_json(
    make_req(
      req_id,
      "textDocument/hover",
      @lsp.JsonValue::obj([
        ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ("position", lsp_pos(3, 0)),
      ]),
    ),
  )
  assert_eq(hov_resps.length(), 1)
  let hov_json = parse_json_ok(hov_resps[0])
  let hov_val = hov_json
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  assert_true(hov_val.contains("42"))
}

///|
test "lsp redteam: overlay ModuleFs rejects symlinks in backing ModuleFs fail-closed" {
  // Case 1: Symlinked .cue sibling inside backing ModuleFs package dir
  let mem1 = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/ws\"\n"),
    ("/ws/app/main.cue", "package app\nx: 1\n"),
    ("/ws/app/evil.cue", "package app\nsecret: \"leak\"\n"),
  ])
  mem1.add_symlink("/ws/app/evil.cue")
  let srv1 = @lsp.LspServer::new(fs=mem1.to_module_fs(), root_uri="file:///ws")
  init_server(srv1, root_uri="file:///ws")

  let main_uri = "file:///ws/app/main.cue"
  let notifs1 = did_open(srv1, main_uri, 1, "package app\nx: 1\n")
  let diags1 = find_diag_notification(notifs1, main_uri).unwrap()
  assert_true(!diags1.is_empty())
  let msg1 = diags1[0].get("message").unwrap().as_string().unwrap()
  assert_true(msg1.contains("symlink"))

  // Even if client also opens the symlinked path itself in the overlay, backing symlink is still rejected
  let evil_uri = "file:///ws/app/evil.cue"
  let notifs1b = did_open(srv1, evil_uri, 1, "package app\nx: 2\n")
  let diags1b = find_diag_notification(notifs1b, evil_uri).unwrap()
  assert_true(!diags1b.is_empty())
  let msg1b = diags1b[0].get("message").unwrap().as_string().unwrap()
  assert_true(msg1b.contains("symlink"))

  // Case 2: Symlinked vendor package in cue.mod/pkg/... inside backing ModuleFs
  let mem2 = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/ws\"\n"),
    ("/ws/cue.mod/pkg/vendor.org/lib/lib.cue", "package lib\nv: 1\n"),
  ])
  mem2.add_symlink("/ws/cue.mod/pkg/vendor.org/lib")
  let srv2 = @lsp.LspServer::new(fs=mem2.to_module_fs(), root_uri="file:///ws")
  init_server(srv2, root_uri="file:///ws")

  let vend_user_uri = "file:///ws/app/use_vendor.cue"
  let notifs2 = did_open(
    srv2, vend_user_uri, 1, "package app\nimport \"vendor.org/lib\"\nx: lib.v\n",
  )
  let diags2 = find_diag_notification(notifs2, vend_user_uri).unwrap()
  assert_true(!diags2.is_empty())
  let msg2 = diags2[0].get("message").unwrap().as_string().unwrap()
  assert_true(msg2.contains("symlink"))
}
