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
fn rt_rename(
  srv : @lsp.LspServer,
  uri : String,
  line : Int32,
  col : Int32,
  new_name : String,
) -> @lsp.JsonValue raise {
  parse_json_ok(
    srv.handle_json(
      make_req(
        35,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", lsp_pos(line, col)),
          ("newName", JString(new_name)),
        ]),
      ),
    )[0],
  )
}

///|
fn rt_assert_rename_rejected(
  res : @lsp.JsonValue,
  reason : String,
) -> Unit raise {
  let err = res.get("error").unwrap()
  assert_eq(err.get("code"), Some(@lsp.JsonValue::int(-32803)))
  assert_true(err.get("message").unwrap().as_string().unwrap().contains(reason))
}

///|
test "lsp redteam R25-R27: opaque comprehension selectors and string indexes prevent partial rename" {
  let uri = "file:///ws/main.cue"
  for
    (expr, reason) in [
      ("[for item in [obj] {item.port}]", "unresolved selector '.port'"),
      ("[for _, item in [obj] {item.port}]", "unresolved selector '.port'"),
      ("[for item in [obj] {item[\"port\"]}]", "string index"),
      ("{for item in [obj] {value: item.port}}", "unresolved selector '.port'"),
    ] {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, "package p\nobj: {port: 1}\nx: \{expr}\n")
    rt_assert_rename_rejected(rt_rename(srv, uri, 1, 6, "listen"), reason)
  }
}

///|
test "lsp redteam R28: embedded struct bare reference is included in rename" {
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let uri = "file:///ws/main.cue"
  let _ = did_open(
    srv, uri, 1, "package p\nobj: {port: 1}\nx: {obj, y: port}\n",
  )
  let edits = rt_rename(srv, uri, 1, 6, "listen")
    .get("result")
    .unwrap()
    .get("changes")
    .unwrap()
    .get(uri)
    .unwrap()
    .as_array()
    .unwrap()
  assert_eq(edits.length(), 2)
  assert_eq(edits[1].get("range"), Some(lsp_range(2, 12, 2, 16)))
  assert_eq(edits[1].get("newText"), Some(JString("listen")))
}

///|
test "lsp redteam R29: conjunction with overlapping field rejects rename" {
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let uri = "file:///ws/main.cue"
  let _ = did_open(
    srv, uri, 1, "package p\nobj: {port: 1}\na: obj & {port: int}\n",
  )
  rt_assert_rename_rejected(
    rt_rename(srv, uri, 1, 6, "listen"),
    "multiple declarations",
  )
}

///|
test "lsp redteam R29: deep conjunction exceeds analysis safely" {
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let uri = "file:///ws/main.cue"
  let prefix = rt_repeat_str("{nested: ", 18)
  let suffix = rt_repeat_str("}", 18)
  let _ = did_open(
    srv,
    uri,
    1,
    "package p\nobj: \{prefix}{port: 1}\{suffix}\na: obj & \{prefix}{port: int}\{suffix}\n",
  )
  rt_assert_rename_rejected(
    rt_rename(srv, uri, 1, 5 + 18 * 9 + 1, "listen"),
    "nesting exceeds",
  )
}

///|
test "lsp redteam R30-R31: inherited struct preserves sibling field identity" {
  let child = "package p\nobj: {port: 1}\nx: obj.port\n"
  for members in ["", "common: int"] {
    let fs = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/advanced@v0\"\n"),
      ("/ws/root.cue", "package p\nobj: {\{members}}\n"),
      ("/ws/one/child.cue", child),
      ("/ws/two/child.cue", child),
    ]).to_module_fs()
    let srv = @lsp.LspServer::new(fs~)
    init_server(srv, root_uri="file:///ws")
    for dir in ["one", "two"] {
      let uri = "file:///ws/\{dir}/child.cue"
      let _ = did_open(srv, uri, 1, child)
      let res = rt_rename(srv, uri, 1, 6, "listen")
      let changes = res.get("result").unwrap().get("changes").unwrap()
      assert_eq(changes.as_object().unwrap().length(), 1)
      let edits = changes.get(uri).unwrap().as_array().unwrap()
      assert_eq(edits.length(), 2)
      assert_eq(edits[1].get("range"), Some(lsp_range(2, 7, 2, 11)))
    }
  }
}

///|
test "lsp redteam R32-R33: inherited quoted field rejects old and new name collisions" {
  let parent = "package p\nport: int\n"
  for quoted in ["port", "listen"] {
    let fs = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/advanced@v0\"\n"),
      ("/ws/root.cue", parent),
      ("/ws/child/extra.cue", "package p\n\"\{quoted}\": 1\n"),
    ]).to_module_fs()
    let srv = @lsp.LspServer::new(fs~)
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/root.cue"
    let _ = did_open(srv, uri, 1, parent)
    let res = rt_rename(srv, uri, 1, 0, "listen")
    rt_assert_rename_rejected(res, "quoted string label")
    if quoted == "listen" {
      assert_true(
        res
        .get("error")
        .unwrap()
        .get("message")
        .unwrap()
        .as_string()
        .unwrap()
        .contains("post-edit"),
      )
    }
  }
}

///|
test "lsp redteam R34: invalid imports avoid filesystem probes and unknown packages stay opaque" {
  let uri = "file:///ws/main.cue"
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/advanced@v0\"\n"),
  ]).to_module_fs()
  let touched : Array[String] = []
  let fs : @modsys.ModuleFs = {
    read_file: fn(path, max) {
      touched.push(path)
      (mem.read_file)(path, max)
    },
    list_dir: fn(path, max) {
      touched.push(path)
      (mem.list_dir)(path, max)
    },
    path_kind: fn(path) {
      touched.push(path)
      (mem.path_kind)(path)
    },
  }
  for
    (import_path, probe, reason) in [
      (
        "example.com/advanced/not-a-package:", "not-a-package", "invalid package qualifier",
      ),
      ("example.com/advanced/../../outside", "outside", "path traversal"),
    ] {
    let source = "package p\nimport \"\{import_path}\"\nlocal: 1\n"
    let srv = @lsp.LspServer::new(fs~)
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, source)
    touched.clear()
    rt_assert_rename_rejected(rt_rename(srv, uri, 2, 0, "renamed"), reason)
    assert_false(touched.any(fn(path) { path.contains(probe) }))
  }
  for import_path in ["list", "ext/unknown"] {
    let src = "package p\nimport pkg \"\{import_path}\"\nLen: 1\nx: pkg.Len\n"
    let external_srv = @lsp.LspServer::new()
    init_server(external_srv, root_uri="file:///ws")
    let _ = did_open(external_srv, uri, 1, src)
    let res = rt_rename(external_srv, uri, 2, 0, "renamed")
    if import_path == "list" {
      let edits = res
        .get("result")
        .unwrap()
        .get("changes")
        .unwrap()
        .get(uri)
        .unwrap()
        .as_array()
        .unwrap()
      assert_eq(edits.length(), 1)
    } else {
      rt_assert_rename_rejected(res, "unresolved selector '.Len'")
    }
  }
}

///|
test "lsp redteam R35: zero WorkspaceEdit output budget rejects actual rename" {
  let srv = @lsp.LspServer::new(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 0,
  })
  init_server(srv, root_uri="file:///ws")
  let uri = "file:///ws/main.cue"
  let _ = did_open(srv, uri, 1, "package p\nport: 1\n")
  rt_assert_rename_rejected(
    rt_rename(srv, uri, 1, 0, "listen"),
    "max_output_bytes",
  )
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

  // Direct public apply_text_change preserves safe reversed-range clamping without panicking
  assert_eq(
    @lsp.apply_text_change(
      "package main\nmsg: \"🚀a\"\n",
      Some({
        start: { line: 1, character: 8, },
        end: { line: 1, character: 5, },
      }),
      "!",
    ),
    "package main\nmsg: \"🚀!a\"\n",
  )

  // 40 incremental didChange edits including surrogate-pair splits and OOB range clamping
  let mut ver : Int32 = 2
  for i in 0..<10 {
    // Valid intra-line deletion inside line 1
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(1, 5, 1, 8)), "\"🚀"),
    ])
    ver += 1
    // Surrogate-pair boundary: `msg: "` is 6 UTF-16 chars, `🚀` occupies [6, 8)
    // Editing at character 7 (middle of surrogate pair) snaps safely to 6 without panicking or corrupting UTF-16
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(1, 7, 1, 7)), "x"),
    ])
    ver += 1
    // Out-of-bounds line and character clamping (non-reversed OOB range)
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(999, 999, 999, 999)), "// tail \{i}\n"),
    ])
    ver += 1
    // Multi-change batch in a single didChange notification
    let _ = rt_did_change(server, uri, ver, [
      rt_change_event(Some(lsp_range(0, 0, 0, 0)), "// h\n"),
      rt_change_event(Some(lsp_range(0, 0, 0, 5)), ""),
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

///|
test "lsp redteam: LSP 3.17 error codes, newName validation, and version mismatch" {
  let src = "package main\n\n#Svc: { port: int }\nsvc: #Svc & { port: 80 }\n"
  let uri = "file:///ws/main.cue"
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let _ = did_open(srv, uri, 5, src)

  // 1. workspace/symbol requires string `query` (-32602)
  for
    bad_params in [
      @lsp.JsonValue::obj([]),
      @lsp.JsonValue::obj([("query", JNull)]),
      @lsp.JsonValue::obj([("query", @lsp.JsonValue::int(42))]),
    ] {
    let r = parse_json_ok(
      srv.handle_json(make_req(2, "workspace/symbol", bad_params))[0],
    )
    assert_eq(
      r.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32602)),
    )
  }

  // 2. semanticTokens/range rejects reversed range (-32602)
  let r_rev = parse_json_ok(
    srv.handle_json(
      make_req(
        3,
        "textDocument/semanticTokens/range",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(3, 5, 2, 0)),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r_rev.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32602)),
  )

  // 3. rename invalid newName cases (-32602)
  for
    bad_name in [
      "", "_", "123", "let", "foo bar", "foo // comment", "#Other", "_hidden",
    ] {
    let r = parse_json_ok(
      srv.handle_json(
        make_req(
          4,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(2, 8)),
            ("newName", JString(bad_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      r.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32602)),
    )
  }

  // Wrong IdentKind for `#Svc` (regular name instead of `#...`) -> -32602
  let r_kind = parse_json_ok(
    srv.handle_json(
      make_req(
        5,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", lsp_pos(2, 1)),
          ("newName", JString("PlainName")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r_kind.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32602)),
  )

  // 4. textDocument.version mismatch -> -32801 ContentModified
  let r_ver = parse_json_ok(
    srv.handle_json(
      make_req(
        6,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(999)),
            ]),
          ),
          ("position", lsp_pos(2, 8)),
          ("newName", JString("listenPort")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r_ver.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32801)),
  )

  // 5. semanticTokens budget exceeded -> -32803 RequestFailed
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  }
  let srv_tight = @lsp.LspServer::new(limits=tight_limits)
  init_server(srv_tight, root_uri="file:///ws")
  let _ = did_open(srv_tight, uri, 1, src)
  let r_budget = parse_json_ok(
    srv_tight.handle_json(
      make_req(
        7,
        "textDocument/semanticTokens/full",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r_budget.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
}

///|
test "lsp redteam: variable capture, collision, and dynamic risk fail closed" {
  let uri = "file:///ws/cap.cue"
  let src = "package main\n\n" +
    "import \"strings\"\n" +
    "port: 80\n" +
    "size: 1\n" +
    "a: 1\n" +
    "b: 2\n" +
    "let p = \"abc\"\n" +
    "chkLen: len([p])\n" +
    "svcCaptureOuter: {\n" +
    "\tlisten: 90\n" +
    "\tv: port\n" +
    "}\n" +
    "svcCaptureInner: {\n" +
    "\tiPort: 8080\n" +
    "\tv: size\n" +
    "}\n" +
    "mergedStr: 80\n" +
    "\"mergedStr\": int\n" +
    "strSelObj: { f: 1 }\n" +
    "strSelUse: strSelObj.\"f\"\n" +
    "idxKey: \"g\"\n" +
    "dynIdxObj: { g: 1 }\n" +
    "dynIdxUse: dynIdxObj[idxKey]\n" +
    "dynLabelObj: {\n" +
    "\t(idxKey): 1\n" +
    "\th: 2\n" +
    "}\n" +
    "arr: [10, 20]\n" +
    "safeListIdx: arr[0]\n"

  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let _ = did_open(srv, uri, 1, src)

  let expect_rename_err = fn(
    line : Int32,
    col : Int32,
    new_name : String,
  ) -> Unit raise {
    let r = parse_json_ok(
      srv.handle_json(
        make_req(
          10,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      r.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
  }

  // 1. Inner binding `listen` would capture outer ref `v: port` if `port -> listen`
  expect_rename_err(3, 0, "listen")
  // 2. Inner field `iPort` would capture outer ref `v: size` if `iPort -> size`
  expect_rename_err(14, 1, "size")
  // 3. Sibling collision `a -> b`
  expect_rename_err(5, 0, "b")
  // 4. Shadowing builtin `len` used in scope (`let p = "abc"` -> `len`)
  expect_rename_err(7, 4, "len")
  // 5. Shadowing top-level import `strings`
  expect_rename_err(5, 0, "strings")
  // 6. Merged string field `"mergedStr"` alongside `mergedStr: 80`
  expect_rename_err(17, 0, "mergedOther")
  // 7. String selector `strSelObj."f"`
  expect_rename_err(19, 13, "fNew")
  // 8. Dynamic index `dynIdxObj[idxKey]`
  expect_rename_err(22, 13, "gNew")
  // 9. Dynamic label `(idxKey): 1` in same struct blocks field `h`
  expect_rename_err(26, 1, "hNew")

  // Meanwhile renaming `idxKey` referenced inside `(idxKey): 1` & `dynIdxObj[idxKey]` succeeds!
  let ok_key = parse_json_ok(
    srv.handle_json(
      make_req(
        20,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", lsp_pos(21, 0)),
          ("newName", JString("keyName")),
        ]),
      ),
    )[0],
  )
  assert_true(ok_key.get("result") is Some(_))

  // Builtin `int` cannot be renamed (neither prepareRename nor rename)
  let prep_bi = parse_json_ok(
    srv.handle_json(
      make_req(
        21,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", lsp_pos(18, 13)),
        ]),
      ),
    )[0],
  )
  assert_eq(prep_bi.get("result"), Some(JNull))
}

///|
test "lsp redteam: incomplete workspace (symlink / parse error) fails closed for rename, allows partial workspace/symbol" {
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/inc@v0\"\n"),
    ("/ws/valid/main.cue", "package valid\nport: 80\nref: port\n"),
    ("/ws/broken/bad.cue", "package broken\nx: {\n"),
  ])
  mem.add_symlink("/ws/valid/evil_link.cue")
  let srv = @lsp.LspServer::new(
    fs=mem.to_module_fs(),
    root_uri="file:///root_fallback",
  )
  // Explicit `workspaceFolders` overrides `LspServer::new(root_uri=...)`
  let init_params = @lsp.JsonValue::obj([
    (
      "workspaceFolders",
      JArray([@lsp.JsonValue::obj([("uri", JString("file:///ws"))])]),
    ),
  ])
  let _ = srv.handle_json(make_req(1, "initialize", init_params))
  let _ = srv.handle_json(make_notif("initialized", @lsp.JsonValue::obj([])))

  let uri_main = "file:///ws/valid/main.cue"
  let _ = did_open(srv, uri_main, 1, "package valid\nport: 80\nref: port\n")

  // `prepareRename` on package field fails closed (`null`) & `rename` returns -32803
  let prep = parse_json_ok(
    srv.handle_json(
      make_req(
        2,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_main))])),
          ("position", lsp_pos(1, 0)),
        ]),
      ),
    )[0],
  )
  assert_eq(prep.get("result"), Some(JNull))

  let ren = parse_json_ok(
    srv.handle_json(
      make_req(
        3,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_main))])),
          ("position", lsp_pos(1, 0)),
          ("newName", JString("listen")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    ren.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )

  // `workspace/symbol` still returns partial valid symbols from `/ws/valid/main.cue`!
  let syms = parse_json_ok(
    srv.handle_json(
      make_req(
        4,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString("port"))]),
      ),
    )[0],
  )
  assert_true(
    syms
    .get("result")
    .unwrap()
    .as_array()
    .unwrap()
    .any(fn(s) { s.get("name") == Some(JString("port")) }),
  )
}

///|
test "lsp redteam R01-R04: no panic on dynamic/pattern embedded structs and import-alias let conflicts" {
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/rt@v0\"\n"),
    ("/ws/sub/sub.cue", "package sub\nval: 1\n"),
  ])
  let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv, root_uri="file:///ws")

  // R01 & R02: dynamic label + pattern label containing `{a: "test"}.a`
  let dyn_uri = "file:///ws/dyn_struct.cue"
  let dyn_src = "package p\nx: 1\n({a: \"test\"}.a): 2\n[({a: \"test\"}).a]: 3\nok: x\n"
  let _ = did_open(srv, dyn_uri, 1, dyn_src)
  let prep1 = parse_json_ok(
    srv.handle_json(
      make_req(
        2,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(dyn_uri))])),
          ("position", lsp_pos(1, 0)),
        ]),
      ),
    )[0],
  )
  assert_eq(prep1.get("result"), Some(JNull))
  let ren1 = parse_json_ok(
    srv.handle_json(
      make_req(
        3,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(dyn_uri))])),
          ("position", lsp_pos(1, 0)),
          ("newName", JString("y")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    ren1.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )

  // R03 & R04: stdlib import alias `s` + local import alias `s` conflicting with `let s = 1`
  let imp1_uri = "file:///ws/imp_std.cue"
  let _ = did_open(
    srv, imp1_uri, 1, "package p\nimport s \"strings\"\nlet s = 1\ny: s\n",
  )
  let imp2_uri = "file:///ws/imp_loc.cue"
  let _ = did_open(
    srv, imp2_uri, 1, "package q\nimport s \"example.com/rt/sub\"\nlet s = 1\nz: s\n",
  )
  for u in [imp1_uri, imp2_uri] {
    let r = parse_json_ok(
      srv.handle_json(
        make_req(
          4,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(u))])),
            ("position", lsp_pos(2, 4)),
            ("newName", JString("s2")),
          ]),
        ),
      )[0],
    )
    assert_eq(
      r.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let err_msg = r
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    assert_true(err_msg.contains("conflicting"))
  }

  // Server remains completely healthy for unrelated valid requests afterward
  let clean_uri = "file:///ws/clean/good.cue"
  let _ = did_open(srv, clean_uri, 1, "package clean\ngood: 7\nref: good\n")
  let ok_ren = parse_json_ok(
    srv.handle_json(
      make_req(
        5,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(clean_uri))])),
          ("position", lsp_pos(1, 0)),
          ("newName", JString("better")),
        ]),
      ),
    )[0],
  )
  assert_true(ok_ren.get("result") is Some(_))
}

///|
test "lsp redteam R11, R12, R14, R15, R16, R17, R18, R23: safety boundaries, conflicts, TOCTOU & budgets" {
  // R11 (multi-source `c: a & b; x: c.port`) & R12 (post-edit `"other": 2`)
  let srv1 = @lsp.LspServer::new()
  init_server(srv1, root_uri="file:///ws")
  let u1 = "file:///ws/r11_12.cue"
  let s1 = "package p\n" +
    "a: { port: 1 }\n" +
    "b: { port: int }\n" +
    "c: a & b\n" +
    "x: c.port\n" +
    "f: 1\n" +
    "\"other\": 2\n" +
    "y: f\n"
  let _ = did_open(srv1, u1, 1, s1)

  // Baseline valid rename on `f -> safeNew` succeeds BEFORE testing `"other"`
  let ok_base = parse_json_ok(
    srv1.handle_json(
      make_req(
        2,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u1))])),
          ("position", lsp_pos(5, 0)),
          ("newName", JString("safeNew")),
        ]),
      ),
    )[0],
  )
  assert_true(ok_base.get("result") is Some(_))

  // R12: `f -> other` hits existing `"other": 2` -> -32803
  let r12 = parse_json_ok(
    srv1.handle_json(
      make_req(
        3,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u1))])),
          ("position", lsp_pos(5, 0)),
          ("newName", JString("other")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r12.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
  assert_true(
    r12
    .get("error")
    .unwrap()
    .get("message")
    .unwrap()
    .as_string()
    .unwrap()
    .contains("other"),
  )

  // R11: `a.port` -> -32803 because `c.port` merges multiple independent sources
  let r11 = parse_json_ok(
    srv1.handle_json(
      make_req(
        4,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u1))])),
          ("position", lsp_pos(1, 5)),
          ("newName", JString("listen")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r11.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
  assert_true(
    r11
    .get("error")
    .unwrap()
    .get("message")
    .unwrap()
    .as_string()
    .unwrap()
    .contains("merges multiple"),
  )

  // R14 & R15: Explicit `rootUri = file:///ws/sub` excludes sibling dir, dotfile, `_tool.cue`, and `cue.mod/pkg`
  let mem2 = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/b@v0\"\n"),
    ("/ws/cue.mod/pkg/ext/lib/lib.cue", "package lib\nvendorSym: 1\n"),
    ("/ws/unrelated/sib.cue", "package sib\nsiblingSym: 1\n"),
    ("/ws/sub/ok.cue", "package p\nport: 80\nx: port\n"),
    ("/ws/sub/.extra.cue", "package p\nport: int\n"),
    ("/ws/sub/ok_tool.cue", "package p\ntoolRef: port\n"),
  ])
  let srv2 = @lsp.LspServer::new(
    fs=mem2.to_module_fs(),
    root_uri="file:///ws/sub",
  )
  init_server(srv2, root_uri="file:///ws/sub")
  let u_sub = "file:///ws/sub/ok.cue"
  let _ = did_open(srv2, u_sub, 1, "package p\nport: 80\nx: port\n")

  let ws_all = parse_json_ok(
    srv2.handle_json(
      make_req(
        5,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString(""))]),
      ),
    )[0],
  )
  let ws_names = ws_all
    .get("result")
    .unwrap()
    .as_array()
    .unwrap()
    .map(fn(s) { s.get("name").unwrap().as_string().unwrap() })
  assert_true(ws_names.contains("port"))
  assert_true(!ws_names.contains("siblingSym"))
  assert_true(!ws_names.contains("vendorSym"))
  assert_true(!ws_names.contains("toolRef"))

  let r15_ren = parse_json_ok(
    srv2.handle_json(
      make_req(
        6,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u_sub))])),
          ("position", lsp_pos(1, 0)),
          ("newName", JString("listen")),
        ]),
      ),
    )[0],
  )
  let ch15 = r15_ren
    .get("result")
    .unwrap()
    .get("changes")
    .unwrap()
    .as_object()
    .unwrap()
  assert_eq(ch15.length(), 1)
  assert_eq(ch15[0].0, u_sub)

  // R16: Duplicate open URI normalizing to same path (`a.cue` + `%61.cue`) refuses BOTH!
  let srv3 = @lsp.LspServer::new()
  init_server(srv3, root_uri="file:///ws")
  let ua1 = "file:///ws/a.cue"
  let ua2 = "file:///ws/%61.cue"
  let _ = did_open(srv3, ua1, 1, "package p\nport: 1\nx: port\n")
  let _ = did_open(srv3, ua2, 2, "package p\nport: 2\ny: port\n")
  for dup_u in [ua1, ua2] {
    let r16 = parse_json_ok(
      srv3.handle_json(
        make_req(
          7,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(dup_u))])),
            ("position", lsp_pos(1, 0)),
            ("newName", JString("listen")),
          ]),
        ),
      )[0],
    )
    assert_eq(
      r16.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
  }

  // R17: Custom ModuleFs mutating closed disk file between initial read and pre-commit TOCTOU check -> -32801
  let closed_reads : Ref[Int32] = { val: 0, }
  let dyn_fs : @modsys.ModuleFs = {
    read_file: fn(path, _max) {
      let np = @lsp.mod_normalize_path(path)
      if np == "/ws/cue.mod/module.cue" {
        Ok("module: \"example.com/toctou@v0\"\n")
      } else if np == "/ws/schema/s.cue" {
        closed_reads.val += 1
        if closed_reads.val <= 1 {
          Ok("package schema\n#Port: int\n")
        } else {
          Ok("package schema\n#Port: string\n")
        }
      } else {
        Err(@modsys.FsError::NotFound(np))
      }
    },
    list_dir: fn(path, _max) {
      let np = @lsp.mod_normalize_path(path)
      if np == "/ws" {
        Ok(["cue.mod", "schema", "app"])
      } else if np == "/ws/cue.mod" {
        Ok(["module.cue"])
      } else if np == "/ws/schema" {
        Ok(["s.cue"])
      } else if np == "/ws/app" {
        Ok(["main.cue"])
      } else {
        Err(@modsys.FsError::NotFound(np))
      }
    },
    path_kind: fn(path) {
      let np = @lsp.mod_normalize_path(path)
      if np == "/ws" ||
        np == "/ws/cue.mod" ||
        np == "/ws/schema" ||
        np == "/ws/app" {
        Ok(Dir)
      } else if np == "/ws/cue.mod/module.cue" ||
        np == "/ws/schema/s.cue" ||
        np == "/ws/app/main.cue" {
        Ok(File)
      } else {
        Ok(Missing)
      }
    },
  }
  let srv4 = @lsp.LspServer::new(fs=dyn_fs, root_uri="file:///ws")
  init_server(srv4, root_uri="file:///ws")
  let um4 = "file:///ws/app/main.cue"
  let _ = did_open(
    srv4, um4, 1, "package app\nimport \"example.com/toctou/schema\"\np: schema.#Port\n",
  )
  closed_reads.val = 0
  let r17 = parse_json_ok(
    srv4.handle_json(
      make_req(
        8,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(um4))])),
          ("position", lsp_pos(2, 10)),
          ("newName", JString("#TcpPort")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r17.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32801)),
  )

  // R18: Small budget rejects large amplification upfront (-32803)
  let tight_ren : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 300,
  }
  let srv5 = @lsp.LspServer::new(limits=tight_ren)
  init_server(srv5, root_uri="file:///ws")
  let u5 = "file:///ws/big_ren.cue"
  let _ = did_open(
    srv5, u5, 1, "package p\na: 1\nx1: a\nx2: a\nx3: a\nx4: a\nx5: a\n",
  )
  let r18 = parse_json_ok(
    srv5.handle_json(
      make_req(
        9,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u5))])),
          ("position", lsp_pos(1, 0)),
          ("newName", JString("veryLongReplacementFieldName")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    r18.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )

  // R23: semanticTokens/full exceeds tight max_output_bytes, while narrow range succeeds!
  let sem_lim : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 120, // allows 5 tokens (120 / 24)
  }
  let srv6 = @lsp.LspServer::new(limits=sem_lim)
  init_server(srv6, root_uri="file:///ws")
  let u6 = "file:///ws/sem_budget.cue"
  let _ = did_open(srv6, u6, 1, "package p\na: 1\nb: 2\nc: 3\nd: 4\n")
  let full6 = parse_json_ok(
    srv6.handle_json(
      make_req(
        10,
        "textDocument/semanticTokens/full",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u6))])),
        ]),
      ),
    )[0],
  )
  assert_eq(
    full6.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
  let rng6 = parse_json_ok(
    srv6.handle_json(
      make_req(
        11,
        "textDocument/semanticTokens/range",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u6))])),
          ("range", lsp_range(1, 0, 2, 0)),
        ]),
      ),
    )[0],
  )
  assert_eq(
    rng6
    .get("result")
    .unwrap()
    .get("data")
    .unwrap()
    .as_array()
    .unwrap()
    .length(),
    10,
  )

  // R23 zero budget rejects non-empty output
  let zero_srv = @lsp.LspServer::new(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 0,
  })
  init_server(zero_srv, root_uri="file:///ws")
  let _ = did_open(zero_srv, u6, 1, "package p\na: 1\n")
  let z_rng = parse_json_ok(
    zero_srv.handle_json(
      make_req(
        12,
        "textDocument/semanticTokens/range",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u6))])),
          ("range", lsp_range(0, 0, 2, 0)),
        ]),
      ),
    )[0],
  )
  assert_eq(
    z_rng.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
}

///|
test "lsp redteam R25-R27, R29, R32-R35: comprehension iterators, unification, ancestor strings, import boundary & zero budget" {
  let expect_err = fn(
    srv : @lsp.LspServer,
    id : Int32,
    uri : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  // R25, R26, R27: comprehension iterators (`for item in [obj]`) never leave partial broken edits
  let srv1 = @lsp.LspServer::new()
  init_server(srv1, root_uri="file:///ws")
  let u25 = "file:///ws/r25.cue"
  let _ = did_open(
    srv1, u25, 1, "package p\nobj: { port: 80 }\nres: { for item in [obj] { x: item.port } }\n",
  )
  expect_err(srv1, 2, u25, 1, 7, "listen", "unresolved selector")

  let srv2 = @lsp.LspServer::new()
  init_server(srv2, root_uri="file:///ws")
  let u26 = "file:///ws/r26.cue"
  let _ = did_open(
    srv2, u26, 1, "package p\nobj: { port: 80 }\nx: [for item in [obj] { item.port }]\n",
  )
  expect_err(srv2, 3, u26, 1, 7, "listen", "unresolved selector")

  let srv3 = @lsp.LspServer::new()
  init_server(srv3, root_uri="file:///ws")
  let u27 = "file:///ws/r27.cue"
  let _ = did_open(
    srv3, u27, 1, "package p\nobj: { port: 80 }\nx: [for item in [obj] { item[\"port\"] }]\n",
  )
  expect_err(srv3, 4, u27, 1, 7, "listen", "string index")

  // R29: pre-edit and post-edit `&` field unification must NOT split constraints
  let srv4 = @lsp.LspServer::new()
  init_server(srv4, root_uri="file:///ws")
  let u29a = "file:///ws/r29a.cue"
  let _ = did_open(
    srv4, u29a, 1, "package p\nobj: { port: 80 }\na: obj & { port: int }\n",
  )
  expect_err(srv4, 5, u29a, 1, 7, "xyz", "unified")

  let srv5 = @lsp.LspServer::new()
  init_server(srv5, root_uri="file:///ws")
  let u29b = "file:///ws/r29b.cue"
  let _ = did_open(
    srv5, u29b, 1, "package p\nobj: { port: 80 }\na: obj & { xyz: int }\n",
  )
  expect_err(srv5, 6, u29b, 1, 7, "xyz", "unified")

  // R32 & R33: string field risk propagates across ancestor/child packages (both oldName and newName)
  let mem32 = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/str32@v0\"\n"),
    ("/ws/a.cue", "package p\nport: int\n"),
    ("/ws/sub/b.cue", "package p\n\"port\": 80\nx: port\n"),
  ])
  let srv32 = @lsp.LspServer::new(
    fs=mem32.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(srv32, root_uri="file:///ws")
  let _ = did_open(srv32, "file:///ws/a.cue", 1, "package p\nport: int\n")
  expect_err(
    srv32, 7, "file:///ws/a.cue", 1, 0, "newport", "quoted string label",
  )

  let mem33 = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/str33@v0\"\n"),
    ("/ws/a.cue", "package p\nport: int\n"),
    ("/ws/sub/b.cue", "package p\n\"newport\": 80\n"),
  ])
  let srv33 = @lsp.LspServer::new(
    fs=mem33.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(srv33, root_uri="file:///ws")
  let _ = did_open(srv33, "file:///ws/a.cue", 1, "package p\nport: int\n")
  expect_err(
    srv33, 8, "file:///ws/a.cue", 1, 0, "newport", "quoted string label",
  )

  // R34: recording ModuleFs proves ZERO unauthorized FS calls on illegal imports,
  // and unresolved non-stdlib imports stay opaque (NOT treated as stdlib)
  let fs_calls : Array[String] = []
  let rec_fs : @modsys.ModuleFs = {
    read_file: fn(path, _max) {
      let np = @lsp.mod_normalize_path(path)
      fs_calls.push("read:\{path}->\{np}")
      if np == "/ws/cue.mod/module.cue" {
        Ok("module: \"example.com/r34@v0\"\n")
      } else {
        Err(@modsys.FsError::NotFound(np))
      }
    },
    list_dir: fn(path, _max) {
      let np = @lsp.mod_normalize_path(path)
      fs_calls.push("list:\{path}->\{np}")
      if np == "/ws" {
        Ok(["cue.mod", "app"])
      } else if np == "/ws/cue.mod" {
        Ok(["module.cue"])
      } else if np == "/ws/app" {
        Ok(["bad.cue"])
      } else {
        Err(@modsys.FsError::NotFound(np))
      }
    },
    path_kind: fn(path) {
      let np = @lsp.mod_normalize_path(path)
      fs_calls.push("kind:\{path}->\{np}")
      if np == "/ws" ||
        np == "/ws/cue.mod" ||
        np == "/ws/cue.mod/pkg" ||
        np == "/ws/app" {
        Ok(Dir)
      } else if np == "/ws/cue.mod/module.cue" || np == "/ws/app/bad.cue" {
        Ok(File)
      } else {
        Ok(Missing)
      }
    },
  }
  let srv34 = @lsp.LspServer::new(fs=rec_fs, root_uri="file:///ws")
  init_server(srv34, root_uri="file:///ws")
  let bad_src = "package app\nimport bad \"example.com/r34/../../outside\"\nimport win \"a\\\\b\"\nimport q \"strings:bad\"\nimport cm \"cue.mod/pkg/x\"\nport: 1\n"
  let _ = did_open(srv34, "file:///ws/app/bad.cue", 1, bad_src)
  expect_err(
    srv34, 9, "file:///ws/app/bad.cue", 5, 0, "port2", "incomplete workspace",
  )
  for entry in fs_calls {
    assert_true(
      !entry.contains("outside") &&
      !entry.contains("..") &&
      !entry.contains("\\") &&
      !entry.contains("strings") &&
      !entry.contains("/cue.mod/pkg/x"),
    )
  }

  // Unresolved non-stdlib external import must NOT be classified as stdlib
  let ext_src = "package app\nimport ext \"example.com/missing/pkg\"\na: ext & { port: 1 }\n"
  let mem34b = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/r34b@v0\"\n"),
    ("/ws/app/ext.cue", ext_src),
  ])
  let srv34b = @lsp.LspServer::new(
    fs=mem34b.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(srv34b, root_uri="file:///ws")
  let _ = did_open(srv34b, "file:///ws/app/ext.cue", 1, ext_src)
  expect_err(srv34b, 10, "file:///ws/app/ext.cue", 2, 11, "port2", "opaque")

  // R35: max_output_bytes == 0 rejects non-empty rename (while allowing same-name no-op),
  // and tiny positive budget rejects with explicit `max_output_bytes` reason
  let zero_srv = @lsp.LspServer::new(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 0,
  })
  init_server(zero_srv, root_uri="file:///ws")
  let u35 = "file:///ws/r35.cue"
  let _ = did_open(zero_srv, u35, 1, "package p\na: 1\n")
  expect_err(zero_srv, 11, u35, 1, 0, "b", "max_output_bytes")

  let noop_r35 = parse_json_ok(
    zero_srv.handle_json(
      make_req(
        12,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u35))])),
          ("position", lsp_pos(1, 0)),
          ("newName", JString("a")),
        ]),
      ),
    )[0],
  )
  assert_true(noop_r35.get("result") is Some(_))

  let tiny_srv = @lsp.LspServer::new(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 120,
  })
  init_server(tiny_srv, root_uri="file:///ws")
  let _ = did_open(tiny_srv, u35, 1, "package p\na: 1\n")
  expect_err(tiny_srv, 13, u35, 1, 0, "b", "max_output_bytes")
}

///|
test "lsp redteam R37 & R39: list-element `&` unification & modsys-equivalent cue.mod/{pkg,gen,usr} resolution" {
  let expect_err_code = fn(
    srv : @lsp.LspServer,
    id : Int32,
    uri : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  // R37: `&` unification inside list elements must reject BOTH pre-edit and post-edit collisions
  let srv37a = @lsp.LspServer::new()
  init_server(srv37a, root_uri="file:///ws")
  let u37a = "file:///ws/r37a.cue"
  let _ = did_open(
    srv37a, u37a, 1, "package p\nobj: { port: 80 }\na: [obj & { port: int }]\n",
  )
  expect_err_code(srv37a, 2, u37a, 1, 7, "newport", "unified")

  let srv37b = @lsp.LspServer::new()
  init_server(srv37b, root_uri="file:///ws")
  let u37b = "file:///ws/r37b.cue"
  let _ = did_open(
    srv37b, u37b, 1, "package p\nobj: { port: 80 }\na: [obj & { newport: int }]\n",
  )
  expect_err_code(srv37b, 3, u37b, 1, 7, "newport", "unified")

  // R39a: cue.mod/{pkg,gen,usr} buckets resolve `lib.obj.port` cleanly (and reject as outside-workspace, NOT unresolved!)
  for bucket in ["pkg", "gen", "usr"] {
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/r39@v0\"\n"),
      (
        "/ws/cue.mod/\{bucket}/example.com/lib/lib.cue",
        "package lib\nobj: { port: 80 }\n",
      ),
      (
        "/ws/app/main.cue", "package app\nimport \"example.com/lib\"\nx: lib.obj.port\n",
      ),
    ])
    let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let main_src = "package app\nimport \"example.com/lib\"\nx: lib.obj.port\n"
    let _ = did_open(srv, "file:///ws/app/main.cue", 1, main_src)
    expect_err_code(
      srv, 4, "file:///ws/app/main.cue", 2, 11, "p2", "outside workspace root",
    )
  }

  // R39b: Same-module local path missing on disk falls back to cue.mod/gen/example.com/r39fb/sub
  let mem_fb = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/r39fb@v0\"\n"),
    (
      "/ws/cue.mod/gen/example.com/r39fb/sub/sub.cue", "package sub\nobj: { port: 80 }\n",
    ),
    (
      "/ws/app/main.cue", "package app\nimport \"example.com/r39fb/sub\"\nx: sub.obj.port\n",
    ),
  ])
  let srv_fb = @lsp.LspServer::new(
    fs=mem_fb.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(srv_fb, root_uri="file:///ws")
  let fb_src = "package app\nimport \"example.com/r39fb/sub\"\nx: sub.obj.port\n"
  let _ = did_open(srv_fb, "file:///ws/app/main.cue", 1, fb_src)
  expect_err_code(
    srv_fb, 5, "file:///ws/app/main.cue", 2, 11, "p2", "outside workspace root",
  )

  // R39c: Per-segment symlink check halts BEFORE probing deeper child segments or list_dir
  let calls39 : Array[String] = []
  let sym_fs : @modsys.ModuleFs = {
    read_file: fn(path, _max) {
      let np = @lsp.mod_normalize_path(path)
      calls39.push("read:\{np}")
      if np == "/ws/cue.mod/module.cue" {
        Ok("module: \"example.com/r39sym@v0\"\n")
      } else {
        Err(@modsys.FsError::NotFound(np))
      }
    },
    list_dir: fn(path, _max) {
      let np = @lsp.mod_normalize_path(path)
      calls39.push("list:\{np}")
      if np == "/ws" {
        Ok(["cue.mod", "app"])
      } else if np == "/ws/cue.mod" {
        Ok(["module.cue", "pkg"])
      } else if np == "/ws/app" {
        Ok(["main.cue"])
      } else {
        Err(@modsys.FsError::NotFound(np))
      }
    },
    path_kind: fn(path) {
      let np = @lsp.mod_normalize_path(path)
      calls39.push("kind:\{np}")
      if np == "/ws" ||
        np == "/ws/cue.mod" ||
        np == "/ws/cue.mod/pkg" ||
        np == "/ws/app" {
        Ok(Dir)
      } else if np == "/ws/cue.mod/pkg/example.com" {
        Ok(SymlinkOrSpecial)
      } else if np == "/ws/cue.mod/module.cue" || np == "/ws/app/main.cue" {
        Ok(File)
      } else {
        Ok(Missing)
      }
    },
  }
  let srv_sym = @lsp.LspServer::new(fs=sym_fs, root_uri="file:///ws")
  init_server(srv_sym, root_uri="file:///ws")
  let sym_src = "package app\nimport \"example.com/lib\"\nport: 1\n"
  let _ = did_open(srv_sym, "file:///ws/app/main.cue", 1, sym_src)
  calls39.clear()
  expect_err_code(
    srv_sym, 6, "file:///ws/app/main.cue", 2, 0, "p2", "incomplete workspace",
  )
  assert_true(calls39.contains("kind:/ws/cue.mod/pkg"))
  assert_true(calls39.contains("kind:/ws/cue.mod/pkg/example.com"))
  for c in calls39 {
    assert_true(
      !c.contains("/example.com/lib") &&
      !c.has_prefix("list:/ws/cue.mod/pkg/example.com"),
    )
  }
}

///|
test "lsp redteam R40 & R41: nested ref conjunctions/embeds & order-independent visited keys" {
  let expect_err_code = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  // R40a: Nested reference through `base: { cfg: obj }` in list-element conjunction (old-name split)
  expect_err_code(
    2, "file:///ws/r40a.cue", "package p\nobj: { port: 80 }\nbase: { cfg: obj }\na: [base & { cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R40b: Nested reference through `base: { cfg: obj }` in list-element conjunction (new-name merge)
  expect_err_code(
    3, "file:///ws/r40b.cue", "package p\nobj: { port: 80 }\nbase: { cfg: obj }\na: [base & { cfg: { newport: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R40c: Nested reference through `Embed` (`base`) combined with `cfg: { port: int }`
  expect_err_code(
    4, "file:///ws/r40c.cue", "package p\nobj: { port: 80 }\nbase: { cfg: obj }\nx: {\n\tbase\n\tcfg: { port: int }\n}\n",
    1, 7, "newport", "unified",
  )

  // R40d: Negative control — disjoint sibling field in `base & { other: 1 }` MUST still allow safe rename
  let srv40d = @lsp.LspServer::new()
  init_server(srv40d, root_uri="file:///ws")
  let u40d = "file:///ws/r40d.cue"
  let src40d = "package p\nobj: { port: 80 }\nbase: { cfg: obj }\na: [base & { other: 1 }]\n"
  let _ = did_open(srv40d, u40d, 1, src40d)
  let resp40d = parse_json_ok(
    srv40d.handle_json(
      make_req(
        5,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(u40d))])),
          ("position", lsp_pos(1, 7)),
          ("newName", JString("newport")),
        ]),
      ),
    )[0],
  )
  assert_true(resp40d.get("result") is Some(_))

  // R41a: List order `[other, port]` MUST reject `obj.cfg.port -> newport`
  expect_err_code(
    6, "file:///ws/r41a.cue", "package p\nobj: { cfg: { port: 80 } }\na: [\n\tobj & { cfg: { other: 3 } },\n\tobj & { cfg: { port: int } },\n]\n",
    1, 14, "newport", "unified",
  )

  // R41b: Reversed list order `[port, other]` MUST agree with `[other, port]`
  expect_err_code(
    7, "file:///ws/r41b.cue", "package p\nobj: { cfg: { port: 80 } }\na: [\n\tobj & { cfg: { port: int } },\n\tobj & { cfg: { other: 3 } },\n]\n",
    1, 14, "newport", "unified",
  )

  // R41c & R41d: Both orders with new-name collision MUST reject cleanly
  expect_err_code(
    8, "file:///ws/r41c.cue", "package p\nobj: { cfg: { port: 80 } }\na: [\n\tobj & { cfg: { other: 3 } },\n\tobj & { cfg: { newport: int } },\n]\n",
    1, 14, "newport", "unified",
  )
  expect_err_code(
    9, "file:///ws/r41d.cue", "package p\nobj: { cfg: { port: 80 } }\na: [\n\tobj & { cfg: { newport: int } },\n\tobj & { cfg: { other: 3 } },\n]\n",
    1, 14, "newport", "unified",
  )
}

///|
test "lsp redteam R43 & R44: StringLit middle-layer unification & nested list corresponding-element unification" {
  let expect_err_code = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  let rename_and_eval = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
  ) -> String raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    let res = match resp.get("result") {
      Some(r) => r
      None => {
        let emsg = resp
          .get("error")
          .unwrap()
          .get("message")
          .unwrap()
          .as_string()
          .unwrap()
        fail("id=\{id} unexpected rename error: \{emsg}")
      }
    }
    let after = adv_verify_workspace_edit_parses(Map([(uri, src)]), res, false)
    after.get(uri).unwrap()
  }

  // R43a: cfg + "cfg" old-name split
  expect_err_code(
    2, "file:///ws/r43a.cue", "package p\nobj: { port: 80 }\nbase: { cfg: obj }\na: [base & { \"cfg\": { port: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R43b: "cfg" + cfg old-name split
  expect_err_code(
    3, "file:///ws/r43b.cue", "package p\nobj: { port: 80 }\nbase: { \"cfg\": obj }\na: [base & { cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R43c: "cfg" + "cfg" old-name split
  expect_err_code(
    4, "file:///ws/r43c.cue", "package p\nobj: { port: 80 }\nbase: { \"cfg\": obj }\na: [base & { \"cfg\": { port: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R43d: cfg + "cfg" new-name merge
  expect_err_code(
    5, "file:///ws/r43d.cue", "package p\nobj: { port: 80 }\nbase: { cfg: obj }\na: [base & { \"cfg\": { newport: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R43e: "cfg" + "cfg" new-name merge
  expect_err_code(
    6, "file:///ws/r43e.cue", "package p\nobj: { port: 80 }\nbase: { \"cfg\": obj }\na: [base & { \"cfg\": { newport: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R43f: Same-struct `cfg: obj` and `"cfg": { port: int }`
  expect_err_code(
    7, "file:///ws/r43f.cue", "package p\nobj: { port: 80 }\ncfg: obj\n\"cfg\": { port: int }\n",
    1, 7, "newport", "unified",
  )

  // R43g: Negative control — `"cfg"` + `"cfg"` with disjoint inner field `other: 1` MUST succeed & preserve eval
  let updated43g = rename_and_eval(
    8, "file:///ws/r43g.cue", "package p\nobj: { port: 80 }\nbase: { \"cfg\": obj }\na: [base & { \"cfg\": { other: 1 } }]\n",
    1, 7, "newport",
  )
  let j43g = match @codec.export_json([updated43g]) {
    Ok(s) => s
    Err(_) => fail("eval R43g failed")
  }
  assert_true(
    j43g.contains("\"newport\":80") &&
    j43g.contains("\"other\":1") &&
    !j43g.contains("\"port\""),
  )

  // R44a: Nested fixed list old-name split (`base: { cfg: [obj] }`, `a: [base & { cfg: [{ port: int }] }]`)
  expect_err_code(
    9, "file:///ws/r44a.cue", "package p\nobj: { port: 80 }\nbase: { cfg: [obj] }\na: [base & { cfg: [{ port: int }] }]\n",
    1, 7, "newport", "unified",
  )

  // R44b: Nested fixed list new-name merge (`[{ newport: int }]`)
  expect_err_code(
    10, "file:///ws/r44b.cue", "package p\nobj: { port: 80 }\nbase: { cfg: [obj] }\na: [base & { cfg: [{ newport: int }] }]\n",
    1, 7, "newport", "unified",
  )

  // R44c: Nested list-of-lists, top-level list `&`, open list ellipsis, and opaque comprehension list MUST all reject
  expect_err_code(
    11, "file:///ws/r44c1.cue", "package p\nobj: { port: 80 }\nbase: { cfg: [[obj]] }\na: [base & { cfg: [[{ port: int }]] }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    12, "file:///ws/r44c2.cue", "package p\nobj: { port: 80 }\na: [obj] & [{ port: int }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    13, "file:///ws/r44c3.cue", "package p\nobj: { port: 80 }\nbase: { cfg: [obj] }\na: [base & { cfg: [...{ port: int }] }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    14, "file:///ws/r44c4.cue", "package p\nxs: [1]\nobj: { port: 80 }\nbase: { cfg: [obj] }\na: [base & { cfg: [for _ in xs { port: int }] }]\n",
    2, 7, "newport", "unified",
  )

  // R44d: No-conflict list element (`[{ other: 1 }]`) MUST succeed & preserve eval
  let updated44d = rename_and_eval(
    15, "file:///ws/r44d.cue", "package p\nobj: { port: 80 }\nbase: { cfg: [obj] }\na: [base & { cfg: [{ other: 1 }] }]\n",
    1, 7, "newport",
  )
  let j44d = match @codec.export_json([updated44d]) {
    Ok(s) => s
    Err(_) => fail("eval R44d failed")
  }
  assert_true(
    j44d.contains("\"newport\":80") &&
    j44d.contains("\"other\":1") &&
    !j44d.contains("\"port\""),
  )

  // R44e: Independent indices `[obj0, obj1]` vs `[{ other: 1 }, { port: int }]`:
  //   index 0 (`obj0.port -> p0`) MUST succeed and NOT touch `obj1.port`;
  //   index 1 (`obj1.port -> p1`) MUST reject (`-32803`).
  let src44e = "package p\nobj0: { port: 80 }\nobj1: { port: 90 }\nbase: { cfg: [obj0, obj1] }\na: [base & { cfg: [{ other: 1 }, { port: int }] }]\n"
  let updated44e = rename_and_eval(
    16, "file:///ws/r44e.cue", src44e, 1, 8, "p0",
  )
  assert_true(
    updated44e.contains("obj0: { p0: 80 }") &&
    updated44e.contains("obj1: { port: 90 }"),
  )
  let j44e = match @codec.export_json([updated44e]) {
    Ok(s) => s
    Err(_) => fail("eval R44e failed")
  }
  assert_true(
    j44e.contains("\"p0\":80") &&
    j44e.contains("\"other\":1") &&
    j44e.contains("\"port\":90"),
  )
  expect_err_code(17, "file:///ws/r44e.cue", src44e, 2, 8, "p1", "unified")
}

///|
test "lsp redteam R45 & R46: repeated regular-field implicit unification & comprehension target sources" {
  let expect_err_code = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  let rename_and_eval = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
  ) -> String raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    let res = match resp.get("result") {
      Some(r) => r
      None => {
        let emsg = resp
          .get("error")
          .unwrap()
          .get("message")
          .unwrap()
          .as_string()
          .unwrap()
        fail("id=\{id} unexpected rename error: \{emsg}")
      }
    }
    let after = adv_verify_workspace_edit_parses(Map([(uri, src)]), res, false)
    after.get(uri).unwrap()
  }

  // R45a: Fixed list + open list repeated declarations (both orders + new-name collision)
  expect_err_code(
    2, "file:///ws/r45a1.cue", "package p\nobj: { port: 80 }\na: [obj]\na: [...{ port: int }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    3, "file:///ws/r45a2.cue", "package p\nobj: { port: 80 }\na: [...{ port: int }]\na: [obj]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    4, "file:///ws/r45a3.cue", "package p\nobj: { port: 80 }\na: [obj]\na: [...{ newport: int }]\n",
    1, 7, "newport", "unified",
  )

  // R45b: List via identifier reference + fixed list repeated declarations (old & new name)
  expect_err_code(
    5, "file:///ws/r45b1.cue", "package p\nobj: { port: 80 }\nitems: [obj]\na: items\na: [{ port: int }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    6, "file:///ws/r45b2.cue", "package p\nobj: { port: 80 }\nitems: [obj]\na: items\na: [{ newport: int }]\n",
    1, 7, "newport", "unified",
  )

  // R45c: Struct ref + struct literal repeated declarations (both orders + new-name collision)
  expect_err_code(
    7, "file:///ws/r45c1.cue", "package p\nobj: { port: 80 }\na: obj\na: { port: int }\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    8, "file:///ws/r45c2.cue", "package p\nobj: { port: 80 }\na: { port: int }\na: obj\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    9, "file:///ws/r45c3.cue", "package p\nobj: { port: 80 }\na: obj\na: { newport: int }\n",
    1, 7, "newport", "unified",
  )

  // R45d: Direct repeated struct literals sharing one binding MUST still rename BOTH together
  let updated45d = rename_and_eval(
    10, "file:///ws/r45d.cue", "package p\na: { port: 80 }\na: { port: int }\n",
    1, 5, "newport",
  )
  assert_true(
    updated45d.contains("a: { newport: 80 }") &&
    updated45d.contains("a: { newport: int }"),
  )
  let j45d = match @codec.export_json([updated45d]) {
    Ok(s) => s
    Err(_) => fail("eval R45d failed")
  }
  assert_true(j45d.contains("\"newport\":80") && !j45d.contains("\"port\""))

  // R45e: Disjoint repeated declarations negative controls MUST succeed & preserve eval
  let updated45e1 = rename_and_eval(
    11, "file:///ws/r45e1.cue", "package p\nobj: { port: 80 }\na: obj\na: { other: 1 }\n",
    1, 7, "newport",
  )
  let j45e1 = match @codec.export_json([updated45e1]) {
    Ok(s) => s
    Err(_) => fail("eval R45e1 failed")
  }
  assert_true(
    j45e1.contains("\"newport\":80") &&
    j45e1.contains("\"other\":1") &&
    !j45e1.contains("\"port\""),
  )
  let updated45e2 = rename_and_eval(
    12, "file:///ws/r45e2.cue", "package p\nobj: { port: 80 }\na: [obj]\na: [{ other: 1 }]\n",
    1, 7, "newport",
  )
  let j45e2 = match @codec.export_json([updated45e2]) {
    Ok(s) => s
    Err(_) => fail("eval R45e2 failed")
  }
  assert_true(
    j45e2.contains("\"newport\":80") &&
    j45e2.contains("\"other\":1") &&
    !j45e2.contains("\"port\""),
  )

  // R46a-c: Comprehension list supplying target object (both `&` sides + new-name collision)
  expect_err_code(
    13, "file:///ws/r46a.cue", "package p\nxs: [1]\nobj: { port: 80 }\na: [for _ in xs { obj }] & [{ port: int }]\n",
    2, 7, "newport", "unified",
  )
  expect_err_code(
    14, "file:///ws/r46b.cue", "package p\nxs: [1]\nobj: { port: 80 }\na: [{ port: int }] & [for _ in xs { obj }]\n",
    2, 7, "newport", "unified",
  )
  expect_err_code(
    15, "file:///ws/r46c.cue", "package p\nxs: [1]\nobj: { port: 80 }\na: [for _ in xs { obj }] & [{ newport: int }]\n",
    2, 7, "newport", "unified",
  )

  // R46d: Nested field comprehension list + repeated comprehension list field
  expect_err_code(
    16, "file:///ws/r46d1.cue", "package p\nxs: [1]\nobj: { port: 80 }\nbase: { cfg: [for _ in xs { obj }] }\na: [base & { cfg: [{ port: int }] }]\n",
    2, 7, "newport", "unified",
  )
  expect_err_code(
    17, "file:///ws/r46d2.cue", "package p\nxs: [1]\nobj: { port: 80 }\na: [for _ in xs { obj }]\na: [{ port: int }]\n",
    2, 7, "newport", "unified",
  )

  // R46e: Iterator-forwarded comprehension `[for x in xs { x }] & [{ port: int }]`
  expect_err_code(
    18, "file:///ws/r46e.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs { x }] & [{ port: int }]\n",
    1, 7, "newport", "unified",
  )

  // R46f: Negative controls — unrelated sibling & standalone non-unified comprehension MUST succeed
  let updated46f1 = rename_and_eval(
    19, "file:///ws/r46f1.cue", "package p\nxs: [1]\nother: { port: 90 }\nobj: { port: 80 }\na: [for _ in xs { obj }] & [{ port: int }]\n",
    2, 9, "otherport",
  )
  let j46f1 = match @codec.export_json([updated46f1]) {
    Ok(s) => s
    Err(_) => fail("eval R46f1 failed")
  }
  assert_true(
    j46f1.contains("\"otherport\":90") && j46f1.contains("\"port\":80"),
  )
  let updated46f2 = rename_and_eval(
    20, "file:///ws/r46f2.cue", "package p\nxs: [1]\nobj: { port: 80 }\na: [for _ in xs { obj }]\n",
    2, 7, "newport",
  )
  let j46f2 = match @codec.export_json([updated46f2]) {
    Ok(s) => s
    Err(_) => fail("eval R46f2 failed")
  }
  assert_true(j46f2.contains("\"newport\":80") && !j46f2.contains("\"port\""))
}

///|
test "lsp redteam R47-R49: field shorthand repeated decls, wrapped comp vars & struct iteration" {
  let expect_err_code = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  let rename_and_eval = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
  ) -> String raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    let res = match resp.get("result") {
      Some(r) => r
      None => {
        let emsg = resp
          .get("error")
          .unwrap()
          .get("message")
          .unwrap()
          .as_string()
          .unwrap()
        fail("id=\{id} unexpected rename error: \{emsg}")
      }
    }
    let after = adv_verify_workspace_edit_parses(Map([(uri, src)]), res, false)
    after.get(uri).unwrap()
  }

  // R47a: Field shorthand repeated declaration (`a: obj; a: port: int`, swapped, newport)
  expect_err_code(
    2, "file:///ws/r47a1.cue", "package p\nobj: { port: 80 }\na: obj\na: port: int\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    3, "file:///ws/r47a2.cue", "package p\nobj: { port: 80 }\na: port: int\na: obj\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    4, "file:///ws/r47a3.cue", "package p\nobj: { port: 80 }\na: obj\na: newport: int\n",
    1, 7, "newport", "unified",
  )

  // R47b: Deep field shorthand (`a: obj; a: cfg: port: int` and `a: { cfg: obj }; a: cfg: port: int`)
  expect_err_code(
    5, "file:///ws/r47b1.cue", "package p\nobj: { cfg: { port: 80 } }\na: obj\na: cfg: port: int\n",
    1, 14, "newport", "unified",
  )
  expect_err_code(
    6, "file:///ws/r47b2.cue", "package p\nobj: { port: 80 }\na: { cfg: obj }\na: cfg: port: int\n",
    1, 7, "newport", "unified",
  )

  // R47c: Direct repeated same-binding shorthand (`a: { port: 80 }; a: port: int`) MUST rename both!
  let updated47c = rename_and_eval(
    7, "file:///ws/r47c.cue", "package p\na: { port: 80 }\na: port: int\n", 1, 5,
    "newport",
  )
  assert_true(
    updated47c.contains("a: { newport: 80 }") &&
    updated47c.contains("a: newport: int"),
  )
  let j47c = match @codec.export_json([updated47c]) {
    Ok(s) => s
    Err(_) => fail("eval R47c failed")
  }
  assert_true(j47c.contains("\"newport\":80") && !j47c.contains("\"port\""))

  // R47d: Disjoint shorthand negative control (`a: obj; a: other: 1`) MUST succeed & preserve eval
  let updated47d = rename_and_eval(
    8, "file:///ws/r47d.cue", "package p\nobj: { port: 80 }\na: obj\na: other: 1\n",
    1, 7, "newport",
  )
  let j47d = match @codec.export_json([updated47d]) {
    Ok(s) => s
    Err(_) => fail("eval R47d failed")
  }
  assert_true(
    j47d.contains("\"newport\":80") &&
    j47d.contains("\"other\":1") &&
    !j47d.contains("\"port\""),
  )

  // R48a-c: Comprehension body wrapping iteration variable (`{ cfg: x }`) both orders + newport
  expect_err_code(
    9, "file:///ws/r48a.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs { cfg: x }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    10, "file:///ws/r48b.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [{ cfg: { port: int } }] & [for x in xs { cfg: x }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    11, "file:///ws/r48c.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs { cfg: x }] & [{ cfg: { newport: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R48d: Multi-level wrapper + comprehension `let` + struct comprehension `{ for x in xs { cfg: x } }`
  expect_err_code(
    12, "file:///ws/r48d1.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs, let y = x { outer: { inner: y } }] & [{ outer: { inner: { port: int } } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    13, "file:///ws/r48d2.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: { for x in xs { cfg: x } } & { cfg: { port: int } }\n",
    1, 7, "newport", "unified",
  )

  // R48e: Independent sibling field alongside wrapped comprehension MUST succeed
  let updated48e = rename_and_eval(
    14, "file:///ws/r48e.cue", "package p\nother: { port: 90 }\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs { cfg: x }] & [{ cfg: { port: int } }]\n",
    1, 9, "otherport",
  )
  let j48e = match @codec.export_json([updated48e]) {
    Ok(s) => s
    Err(_) => fail("eval R48e failed")
  }
  assert_true(j48e.contains("\"otherport\":90") && j48e.contains("\"port\":80"))

  // R49a-b: Struct iteration source (`xs: { first: obj }`, both `&` orders + newport)
  expect_err_code(
    15, "file:///ws/r49a.cue", "package p\nobj: { port: 80 }\nxs: { first: obj }\na: [for x in xs { x }] & [{ port: int }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    16, "file:///ws/r49b1.cue", "package p\nobj: { port: 80 }\nxs: { first: obj }\na: [{ port: int }] & [for x in xs { x }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    17, "file:///ws/r49b2.cue", "package p\nobj: { port: 80 }\nxs: { first: obj }\na: [for x in xs { x }] & [{ newport: int }]\n",
    1, 7, "newport", "unified",
  )

  // R49c: String-labeled struct field + `for k, v in xs` wrapped body
  expect_err_code(
    18, "file:///ws/r49c1.cue", "package p\nobj: { port: 80 }\nxs: { \"first\": obj }\na: [for k, v in xs { v }] & [{ port: int }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    19, "file:///ws/r49c2.cue", "package p\nobj: { port: 80 }\nxs: { \"first\": obj }\na: [for k, v in xs { cfg: v }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R49d: Key-only loop (`for k, _ in xs`) negative control MUST succeed & preserve eval
  let updated49d = rename_and_eval(
    20, "file:///ws/r49d.cue", "package p\nobj: { port: 80 }\nxs: { first: obj }\na: [for k, _ in xs { label: k }] & [{ label: string }]\n",
    1, 7, "newport",
  )
  let j49d = match @codec.export_json([updated49d]) {
    Ok(s) => s
    Err(_) => fail("eval R49d failed")
  }
  assert_true(
    j49d.contains("\"newport\":80") &&
    j49d.contains("\"label\":\"first\"") &&
    !j49d.contains("\"port\""),
  )

  // R49e: Independent sibling alongside struct iteration MUST succeed
  let updated49e = rename_and_eval(
    21, "file:///ws/r49e.cue", "package p\nother: { port: 90 }\nobj: { port: 80 }\nxs: { first: obj }\na: [for k, v in xs { v }] & [{ port: int }]\n",
    1, 9, "otherport",
  )
  let j49e = match @codec.export_json([updated49e]) {
    Ok(s) => s
    Err(_) => fail("eval R49e failed")
  }
  assert_true(j49e.contains("\"otherport\":90") && j49e.contains("\"port\":80"))
}

///|
test "lsp redteam R50-R51: comprehension index expressions & string-key indexing" {
  let expect_err_code = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  let rename_and_eval = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
  ) -> String raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    let res = match resp.get("result") {
      Some(r) => r
      None => {
        let emsg = resp
          .get("error")
          .unwrap()
          .get("message")
          .unwrap()
          .as_string()
          .unwrap()
        fail("id=\{id} unexpected rename error: \{emsg}")
      }
    }
    let after = adv_verify_workspace_edit_parses(Map([(uri, src)]), res, false)
    after.get(uri).unwrap()
  }

  // R50a-b: `[x][0]` inside comprehension (`port` and `newport` collisions)
  expect_err_code(
    2, "file:///ws/r50a.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs { cfg: [x][0] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    3, "file:///ws/r50b.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs { cfg: [x][0] }] & [{ cfg: { newport: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R50c-d: Nested list iteration `xs: [[obj]]; a: [for x in xs { cfg: x[0] }]` (`port` and `newport`)
  expect_err_code(
    4, "file:///ws/r50c.cue", "package p\nobj: { port: 80 }\nxs: [[obj]]\na: [for x in xs { cfg: x[0] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    5, "file:///ws/r50d.cue", "package p\nobj: { port: 80 }\nxs: [[obj]]\na: [for x in xs { cfg: x[0] }] & [{ cfg: { newport: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R50e: Nested `for`, struct-held list iteration, comprehension-list indexing & dynamic index
  expect_err_code(
    6, "file:///ws/r50e1.cue", "package p\nobj: { port: 80 }\nxs: [[obj]]\na: [for x in xs for y in x { cfg: y }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    7, "file:///ws/r50e2.cue", "package p\nobj: { port: 80 }\nxs: { first: [obj] }\na: [for x in xs { cfg: x[0] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    8, "file:///ws/r50e3.cue", "package p\nobj: { port: 80 }\nxs: [obj]\na: [for x in xs { x }][0] & { port: int }\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    9, "file:///ws/r50e4.cue", "package p\nobj: { port: 80 }\nxs: [obj]\ni: 0\na: xs[i] & { port: int }\n",
    1, 7, "newport", "unified",
  )

  // R50f: Negative controls MUST succeed and preserve eval
  let updated50f1 = rename_and_eval(
    10, "file:///ws/r50f1.cue", "package p\nother: { port: 90 }\nobj: { port: 80 }\nxs: [[obj]]\na: [for x in xs { cfg: x[0] }] & [{ cfg: { port: int } }]\n",
    1, 9, "otherport",
  )
  let j50f1 = match @codec.export_json([updated50f1]) {
    Ok(s) => s
    Err(_) => fail("eval R50f1 failed")
  }
  assert_true(
    j50f1.contains("\"otherport\":90") && j50f1.contains("\"port\":80"),
  )
  let updated50f2 = rename_and_eval(
    11, "file:///ws/r50f2.cue", "package p\nother: { port: 90 }\nobj: { port: 80 }\nxs: [other, obj]\na: xs[1] & { port: int }\n",
    1, 9, "otherport",
  )
  let j50f2 = match @codec.export_json([updated50f2]) {
    Ok(s) => s
    Err(_) => fail("eval R50f2 failed")
  }
  assert_true(
    j50f2.contains("\"otherport\":90") && j50f2.contains("\"port\":80"),
  )

  // R51a-b: Static string index `x["first"]` (`port` and `newport` collisions)
  expect_err_code(
    12, "file:///ws/r51a.cue", "package p\nobj: { port: 80 }\nxs: [{ first: obj }]\na: [for x in xs { cfg: x[\"first\"] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    13, "file:///ws/r51b.cue", "package p\nobj: { port: 80 }\nxs: [{ first: obj }]\na: [for x in xs { cfg: x[\"first\"] }] & [{ cfg: { newport: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R51c: String-labeled field, nested string index, parenthesized key & dynamic string key
  expect_err_code(
    14, "file:///ws/r51c1.cue", "package p\nobj: { port: 80 }\nxs: [{ \"first\": obj }]\na: [for x in xs { cfg: x[\"first\"] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    15, "file:///ws/r51c2.cue", "package p\nobj: { port: 80 }\nxs: [{ \"first\": obj }]\na: [for x in xs { cfg: x.first }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    22, "file:///ws/r51c2b.cue", "package p\nobj: { port: 80 }\nxs: [{ first: obj }]\na: [for x in xs { cfg: x.\"first\" }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    16, "file:///ws/r51c3.cue", "package p\nobj: { port: 80 }\nxs: [{ \"first\": { \"second\": obj } }]\na: [for x in xs { cfg: x[\"first\"][\"second\"] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    17, "file:///ws/r51c4.cue", "package p\nobj: { port: 80 }\nxs: [{ first: obj }]\na: [for x in xs { cfg: x[(\"first\")] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    18, "file:///ws/r51c5.cue", "package p\nobj: { port: 80 }\nxs: [{ first: obj }]\nk: \"first\"\na: [for x in xs { cfg: x[k] }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R51d: Equivalence check with `x.first`
  expect_err_code(
    19, "file:///ws/r51d.cue", "package p\nobj: { port: 80 }\nxs: [{ first: obj }]\na: [for x in xs { cfg: x.first }] & [{ cfg: { port: int } }]\n",
    1, 7, "newport", "unified",
  )

  // R51e: Negative controls (`other` in sibling field `second` and unrelated binding)
  let updated51e1 = rename_and_eval(
    20, "file:///ws/r51e1.cue", "package p\nother: { port: 90 }\nobj: { port: 80 }\nxs: [{ first: obj, second: other }]\na: [for x in xs { cfg: x[\"first\"] }] & [{ cfg: { port: int } }]\n",
    1, 9, "otherport",
  )
  let j51e1 = match @codec.export_json([updated51e1]) {
    Ok(s) => s
    Err(_) => fail("eval R51e1 failed")
  }
  assert_true(
    j51e1.contains("\"otherport\":90") && j51e1.contains("\"port\":80"),
  )
  let updated51e2 = rename_and_eval(
    21, "file:///ws/r51e2.cue", "package p\nother: { port: 90 }\nobj: { port: 80 }\nxs: [{ first: obj }]\na: [for x in xs { cfg: x[\"first\"] }] & [{ cfg: { port: int } }]\n",
    1, 9, "otherport",
  )
  let j51e2 = match @codec.export_json([updated51e2]) {
    Ok(s) => s
    Err(_) => fail("eval R51e2 failed")
  }
  assert_true(
    j51e2.contains("\"otherport\":90") && j51e2.contains("\"port\":80"),
  )
}

///|
test "lsp redteam R52: shared base object across conjunction branches (B10)" {
  let expect_err_code = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
    needle : String,
  ) raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
    let msg = resp
      .get("error")
      .unwrap()
      .get("message")
      .unwrap()
      .as_string()
      .unwrap()
    if !msg.contains(needle) {
      fail("id=\{id} expected '\{needle}' in '\{msg}'")
    }
  }

  let rename_and_eval = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
  ) -> String raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    let res = match resp.get("result") {
      Some(r) => r
      None => {
        let emsg = resp
          .get("error")
          .unwrap()
          .get("message")
          .unwrap()
          .as_string()
          .unwrap()
        fail("id=\{id} unexpected rename error: \{emsg}")
      }
    }
    let after = adv_verify_workspace_edit_parses(Map([(uri, src)]), res, false)
    after.get(uri).unwrap()
  }

  // R52a-c: Shared base object (`xs.first & xs.second` & swapped) for `port` and `newport`
  expect_err_code(
    2, "file:///ws/r52a.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { port: int } }\na: xs.first & xs.second\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    3, "file:///ws/r52b.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { newport: int } }\na: xs.first & xs.second\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    4, "file:///ws/r52c1.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { port: int } }\na: xs.second & xs.first\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    5, "file:///ws/r52c2.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { newport: int } }\na: xs.second & xs.first\n",
    1, 7, "newport", "unified",
  )

  // R52d-e: String index & mixed selector/index across conjunction
  expect_err_code(
    6, "file:///ws/r52d1.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { port: int } }\na: xs[\"first\"] & xs[\"second\"]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    7, "file:///ws/r52d2.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { newport: int } }\na: xs[\"second\"] & xs[\"first\"]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    8, "file:///ws/r52e1.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { port: int } }\na: xs.first & xs[\"second\"]\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    9, "file:///ws/r52e2.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { port: int } }\na: xs[\"second\"] & xs.first\n",
    1, 7, "newport", "unified",
  )

  // R52f: Deeper shared base, repeated field decls, indirect base reuse & shared list index
  expect_err_code(
    10, "file:///ws/r52f1.cue", "package p\nobj: { port: 80 }\nxs: { group: { first: obj, second: { port: int } } }\na: xs.group.first & xs.group.second\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    11, "file:///ws/r52f2.cue", "package p\nobj: { port: 80 }\nxs: { group: { first: obj, second: { newport: int } } }\na: xs.group.first & xs.group.second\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    12, "file:///ws/r52f3.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { port: int } }\na: xs.first\na: xs.second\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    13, "file:///ws/r52f4.cue", "package p\nobj: { port: 80 }\nxs: { other: obj, group: { first: xs.other } }\na: xs.group.first & { port: int }\n",
    1, 7, "newport", "unified",
  )
  expect_err_code(
    14, "file:///ws/r52f5.cue", "package p\nobj: { port: 80 }\nxs: [obj, { port: int }]\na: xs[0] & xs[1]\n",
    1, 7, "newport", "unified",
  )

  // R52g-h: Negative controls (`second: { other: 1 }` and `xs.first & xs.first`) MUST succeed & preserve eval
  let updated52g = rename_and_eval(
    15, "file:///ws/r52g.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second: { other: 1 } }\na: xs.first & xs.second\n",
    1, 7, "newport",
  )
  let j52g = match @codec.export_json([updated52g]) {
    Ok(s) => s
    Err(_) => fail("eval R52g failed")
  }
  assert_true(
    j52g.contains("\"newport\":80") &&
    j52g.contains("\"other\":1") &&
    !j52g.contains("\"port\""),
  )

  let updated52h = rename_and_eval(
    16, "file:///ws/r52h.cue", "package p\nobj: { port: 80 }\nxs: { first: obj }\na: xs.first & xs.first\n",
    1, 7, "newport",
  )
  let j52h = match @codec.export_json([updated52h]) {
    Ok(s) => s
    Err(_) => fail("eval R52h failed")
  }
  assert_true(j52h.contains("\"newport\":80") && !j52h.contains("\"port\""))

  // R52i: Mutual cycle & 16-level diamond DAG resilience (must safely reject without hanging)
  expect_err_code(
    17, "file:///ws/r52i1.cue", "package p\na: b & { port: 80 }\nb: a\n", 1, 9, "newport",
    "unified",
  )
  let dag = StringBuilder()
  dag.write_string("package p\nc0: { port: 80 }\n")
  for k in 1..<17 {
    dag.write_string("c\{k}: c\{k - 1} & c\{k - 1}\n")
  }
  expect_err_code(
    18,
    "file:///ws/r52i2.cue",
    dag.to_string(),
    1,
    6,
    "newport",
    "unification",
  )
}

///|
test "lsp redteam R53: dynamic-index self-recursion bounded & service recovery (B11)" {
  let expect_err_code_on_srv = fn(
    srv : @lsp.LspServer,
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
  ) raise {
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          id,
          "textDocument/rename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, col)),
            ("newName", JString(new_name)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      resp.get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32803)),
    )
  }

  let expect_err_fresh = fn(
    id : Int32,
    uri : String,
    src : String,
    line : Int32,
    col : Int32,
    new_name : String,
  ) raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    expect_err_code_on_srv(srv, id, uri, src, line, col, new_name)
  }

  // Repro 1: optional field self-recursion via dynamic index `xs[k]`
  let srv_rec = @lsp.LspServer::new()
  init_server(srv_rec, root_uri="file:///ws")
  expect_err_code_on_srv(
    srv_rec, 2, "file:///ws/r53_opt.cue", "package p\nobj: { port: 80 }\nk: \"first\"\nxs: { first: obj, second?: xs[k] }\na: xs[k] & { port: int }\n",
    1, 7, "newport",
  )

  // Repro 6: same LspServer instance must remain healthy for subsequent valid renames
  let ok_uri = "file:///ws/r53_ok.cue"
  let ok_src = "package q\nobj: { port: 80 }\nx: obj.port\n"
  let _ = did_open(srv_rec, ok_uri, 1, ok_src)
  let ok_resp = parse_json_ok(
    srv_rec.handle_json(
      make_req(
        3,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(ok_uri))])),
          ("position", lsp_pos(1, 7)),
          ("newName", JString("newport")),
        ]),
      ),
    )[0],
  )
  let ok_res = match ok_resp.get("result") {
    Some(r) => r
    None => fail("R53 recovery rename failed after bounded dynamic recursion")
  }
  let after = adv_verify_workspace_edit_parses(
    Map([(ok_uri, ok_src)]),
    ok_res,
    false,
  )
  let j_ok = match @codec.export_json([after.get(ok_uri).unwrap()]) {
    Ok(s) => s
    Err(_) => fail("eval R53 recovery failed")
  }
  assert_true(
    j_ok.contains("\"newport\":80") &&
    j_ok.contains("\"x\":80") &&
    !j_ok.contains("\"port\""),
  )

  // Repro 2-5: regular, def, hidden, static control, and embed cycle via xs[k]
  expect_err_fresh(
    4, "file:///ws/r53_reg.cue", "package p\nobj: { port: 80 }\nk: \"first\"\nxs: { first: obj, second: xs[k] }\na: xs[k] & { port: int }\n",
    1, 7, "newport",
  )
  expect_err_fresh(
    5, "file:///ws/r53_def.cue", "package p\nobj: { port: 80 }\nk: \"first\"\nxs: { first: obj, #second: xs[k] }\na: xs[k] & { port: int }\n",
    1, 7, "newport",
  )
  expect_err_fresh(
    6, "file:///ws/r53_hid.cue", "package p\nobj: { port: 80 }\nk: \"first\"\nxs: { first: obj, _second: xs[k] }\na: xs[k] & { port: int }\n",
    1, 7, "newport",
  )
  expect_err_fresh(
    7, "file:///ws/r53_static.cue", "package p\nobj: { port: 80 }\nxs: { first: obj, second?: xs[\"first\"] }\na: xs[\"first\"] & { port: int }\n",
    1, 7, "newport",
  )
  expect_err_fresh(
    8, "file:///ws/r53_embed.cue", "package p\nobj: { port: 80 }\nk: \"first\"\nxs: { first: obj, second: { xs[k] } }\na: xs[k] & { port: int }\n",
    1, 7, "newport",
  )
}

///|
fn rt_assert_session_terminated(
  srv : @lsp.LspServer,
  raw_msgs : Array[String],
  expected_substr : String,
) -> Unit raise {
  assert_true(srv.should_exit())
  assert_eq(srv.exit_code(), 1)
  assert_eq(srv.open_document_uris().length(), 0)
  assert_eq(raw_msgs.length(), 1)
  let notif = parse_json_ok(raw_msgs[0])
  assert_eq(notif.get("method"), Some(JString("window/showMessage")))
  let params = notif.get("params").unwrap()
  assert_eq(params.get("type"), Some(@lsp.JsonValue::int(1)))
  let msg = params.get("message").unwrap().as_string().unwrap()
  assert_true(msg.contains(expected_substr))
  // Subsequent requests on the terminated server must fail closed (-32600)
  let after_fmt = parse_json_ok(
    srv.handle_json(
      make_req(
        999,
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([("uri", JString("file:///ws/d0.cue"))]),
          ),
        ]),
      ),
    )[0],
  )
  assert_eq(
    after_fmt.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32600)),
  )
}

///|
test "lsp redteam B3.1: flat JSON object linear parsing, duplicate-key order, and node count cap" {
  // 1. 10,000 distinct keys + duplicate key overwrite preserves first-seen key order
  let obj_buf = StringBuilder()
  obj_buf.write_char('{')
  for i in 0..<10000 {
    if i > 0 {
      obj_buf.write_char(',')
    }
    obj_buf.write_string("\"k\{i}\":\{i}")
  }
  obj_buf.write_string(",\"k0\":424242,\"k5000\":999999}")
  let parsed = match @lsp.JsonValue::parse(obj_buf.to_string()) {
    Ok(v) => v
    Err(msg) => fail("10k-key JSON object should parse: \{msg}")
  }
  match parsed {
    JObject(pairs) => {
      assert_eq(pairs.length(), 10000)
      assert_eq(pairs[0].0, "k0")
      assert_eq(pairs[0].1, JNumber("424242"))
      assert_eq(pairs[5000].0, "k5000")
      assert_eq(pairs[5000].1, JNumber("999999"))
      assert_eq(pairs[9999].0, "k9999")
      assert_eq(pairs[9999].1, JNumber("9999"))
    }
    _ => fail("expected JObject")
  }

  // 2. Flat array exceeding MAX_JSON_NODES (262144) -> Err + JSON-RPC -32700
  let arr_buf = StringBuilder()
  arr_buf.write_char('[')
  for i in 0..<262144 {
    if i > 0 {
      arr_buf.write_char(',')
    }
    arr_buf.write_char('0')
  }
  arr_buf.write_char(']')
  let arr_json = arr_buf.to_string()
  match @lsp.JsonValue::parse(arr_json) {
    Ok(_) => fail("expected node count limit rejection on 262144-element array")
    Err(msg) => assert_true(msg.contains("JSON value count exceeds limit"))
  }
  let srv = @lsp.LspServer::new()
  let rpc_err = parse_json_ok(srv.handle_json(arr_json)[0])
  assert_eq(
    rpc_err.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32700)),
  )

  // 3. Duplicate-key object exceeding MAX_JSON_NODES must still charge overwritten values
  let dup_buf = StringBuilder()
  dup_buf.write_char('{')
  for i in 0..<262144 {
    if i > 0 {
      dup_buf.write_char(',')
    }
    dup_buf.write_string("\"a\":0")
  }
  dup_buf.write_char('}')
  match @lsp.JsonValue::parse(dup_buf.to_string()) {
    Ok(_) =>
      fail("expected node count limit rejection on 262144 duplicate-key object")
    Err(msg) => assert_true(msg.contains("JSON value count exceeds limit"))
  }
}

///|
test "lsp redteam B3.2: open-doc count, single-doc, cumulative bytes, didChange, and didSave budgets fail-closed" {
  // Case 1: Open document count limit (64), replacement & close-then-open allowed, 65th fails closed
  {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    for i in 0..<64 {
      let _ = did_open(
        srv,
        "file:///ws/d\{i}.cue",
        1,
        "package p\nv\{i}: \{i}\n",
      )
      assert_false(srv.should_exit())
    }
    assert_eq(srv.open_document_uris().length(), 64)
    // Replacing an existing open doc keeps count at 64
    let _ = did_open(srv, "file:///ws/d0.cue", 2, "package p\nv0: 100\n")
    assert_false(srv.should_exit())
    assert_eq(srv.open_document_uris().length(), 64)
    // Closing one doc and opening a new one keeps count at 64
    let _ = srv.handle_json(
      make_notif(
        "textDocument/didClose",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([("uri", JString("file:///ws/d0.cue"))]),
          ),
        ]),
      ),
    )
    assert_eq(srv.open_document_uris().length(), 63)
    let _ = did_open(srv, "file:///ws/d64.cue", 1, "package p\nv64: 64\n")
    assert_false(srv.should_exit())
    assert_eq(srv.open_document_uris().length(), 64)
    // Opening 65th distinct doc fails closed without keeping stale buffers
    let term_raw = srv.handle_json(
      make_notif(
        "textDocument/didOpen",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString("file:///ws/d65.cue")),
              ("languageId", JString("cue")),
              ("version", @lsp.JsonValue::int(1)),
              ("text", JString("package p\nv65: 65\n")),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, term_raw, "open document count")
  }

  // Case 2: didOpen / didChange (full, incremental, mid-batch peak) / didSave exceeding max_source_bytes
  let small_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 256,
  }
  let over_256 = "a: \"" + rt_repeat_str("x", 260) + "\"\n"
  {
    let srv = @lsp.LspServer::new(limits=small_limits)
    init_server(srv, root_uri="file:///ws")
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didOpen",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString("file:///ws/d0.cue")),
              ("languageId", JString("cue")),
              ("version", @lsp.JsonValue::int(1)),
              ("text", JString(over_256)),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "max_source_bytes")
  }
  // didChange mid-batch intermediate expansion (>256 bytes on step 1, shrunk on step 2)
  {
    let srv = @lsp.LspServer::new(limits=small_limits)
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/d0.cue"
    let base = "a: \"" + rt_repeat_str("x", 180) + "\"\n"
    let _ = did_open(srv, uri, 1, base)
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          (
            "contentChanges",
            JArray([
              @lsp.JsonValue::obj([
                ("range", lsp_range(0, 4, 0, 4)),
                ("text", JString(rt_repeat_str("y", 100))),
              ]),
              @lsp.JsonValue::obj([("text", JString("a: 1\n"))]),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "max_source_bytes")
  }
  // didSave with oversized text on existing open doc
  {
    let srv = @lsp.LspServer::new(limits=small_limits)
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/d0.cue"
    let _ = did_open(srv, uri, 1, "a: 1\n")
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didSave",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("text", JString(over_256)),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "max_source_bytes")
  }
  // didSave with text on a 65th unopened doc when 64 docs are already open is ignored (non-open URI)
  {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    for i in 0..<64 {
      let _ = did_open(srv, "file:///ws/s\{i}.cue", 1, "v\{i}: \{i}\n")
    }
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didSave",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([("uri", JString("file:///ws/s64.cue"))]),
          ),
          ("text", JString("v64: 64\n")),
        ]),
      ),
    )
    assert_true(raw.is_empty())
    assert_false(srv.should_exit())
    assert_eq(srv.open_document_uris().length(), 64)
  }

  // Case 3: didChange > 1024 contentChanges fails closed
  {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/d0.cue"
    let _ = did_open(srv, uri, 1, "a: 1\n")
    let changes : Array[@lsp.JsonValue] = []
    for _ in 0..<1025 {
      changes.push(
        @lsp.JsonValue::obj([
          ("range", lsp_range(0, 0, 0, 0)),
          ("text", JString("")),
        ]),
      )
    }
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          ("contentChanges", JArray(changes)),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "contentChanges count")
  }

  // Case 4: didChange cumulative processed work > 32 MiB without exceeding single-doc or 1024 changes
  {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/d0.cue"
    let doc_512k = "// " + rt_repeat_str("a", 524280) + "\na: 1\n"
    let _ = did_open(srv, uri, 1, doc_512k)
    let changes : Array[@lsp.JsonValue] = []
    for _ in 0..<70 {
      changes.push(
        @lsp.JsonValue::obj([
          ("range", lsp_range(0, 0, 0, 0)),
          ("text", JString("")),
        ]),
      )
    }
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          ("contentChanges", JArray(changes)),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "cumulative processed bytes")
  }

  // Case 5: Cumulative open document bytes > 16 MiB (16 x 1 MiB ok + replace ok, 17th fails closed)
  {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let one_mib = "// " + rt_repeat_str("b", 1048567) + "\na: 1\n"
    assert_eq(one_mib.length(), 1048576)
    for i in 0..<16 {
      let _ = did_open(srv, "file:///ws/m\{i}.cue", 1, one_mib)
      assert_false(srv.should_exit())
    }
    // Replacing an existing 1 MiB doc subtracts old bytes first -> still 16 MiB -> ok
    let _ = did_open(srv, "file:///ws/m15.cue", 2, one_mib)
    assert_false(srv.should_exit())
    // Opening a 17th small doc pushes cumulative bytes over 16 MiB -> fails closed
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didOpen",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString("file:///ws/m16.cue")),
              ("languageId", JString("cue")),
              ("version", @lsp.JsonValue::int(1)),
              ("text", JString("x: 1\n")),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "cumulative open document bytes")
  }

  // Case 6: Pipelined feed_bytes chunk stops immediately on session termination
  {
    let srv = @lsp.LspServer::new(limits=small_limits)
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/d0.cue"
    let _ = did_open(srv, uri, 1, "a: 1\n")
    let f1 = @lsp.encode_frame(
      make_notif(
        "textDocument/didOpen",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("languageId", JString("cue")),
              ("version", @lsp.JsonValue::int(2)),
              ("text", JString(over_256)),
            ]),
          ),
        ]),
      ),
    )
    let f2 = @lsp.encode_frame(
      make_req(
        10,
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )
    let combined : Array[Byte] = []
    for b in f1 {
      combined.push(b)
    }
    for b in f2 {
      combined.push(b)
    }
    let frames = srv.feed_bytes(Bytes::from_array(combined)).unwrap()
    // Only the window/showMessage frame is emitted; pipelined formatting is NOT answered
    assert_eq(frames.length(), 1)
    assert_true(srv.should_exit())
    assert_eq(srv.exit_code(), 1)
  }

  // Case 7: Fresh LspServer recovers cleanly
  let fresh = @lsp.LspServer::new()
  init_server(fresh, root_uri="file:///ws")
  let _ = did_open(fresh, "file:///ws/ok.cue", 1, "a: 1\n")
  assert_false(fresh.should_exit())
  assert_eq(fresh.open_document_uris().length(), 1)
}

///|
test "lsp redteam B1/B2 (Round 2): malformed didChange and JSON resource limit with open docs fail-closed without stale edits" {
  let uri = "file:///ws/main.cue"
  let v1 = "a:1\nb:a\n"

  // Helper to open v1 on a fresh server
  let open_v1 = fn() -> @lsp.LspServer raise {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(srv, uri, 1, v1)
    srv
  }

  // B1.1a: First change valid, second change missing `text`
  {
    let srv = open_v1()
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          (
            "contentChanges",
            JArray([
              @lsp.JsonValue::obj([("text", JString("x:2\ny:x\n"))]),
              @lsp.JsonValue::obj([]),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "invalid didChange")
  }

  // B1.1b: First change valid, second change has non-string `text: 123`
  {
    let srv = open_v1()
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          (
            "contentChanges",
            JArray([
              @lsp.JsonValue::obj([("text", JString("x:2\ny:x\n"))]),
              @lsp.JsonValue::obj([("text", @lsp.JsonValue::int(123))]),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "invalid didChange")
  }

  // B1.2: First change valid, second change has malformed `range`
  {
    let srv = open_v1()
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          (
            "contentChanges",
            JArray([
              @lsp.JsonValue::obj([("text", JString("x:2\ny:x\n"))]),
              @lsp.JsonValue::obj([
                ("range", @lsp.JsonValue::obj([("start", JString("bad"))])),
                ("text", JString("z: 3\n")),
              ]),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "malformed contentChange range")
  }

  // B1.3: Reversed `range` (both cross-line and same-line reversed)
  for bad_rng in [lsp_range(1, 0, 0, 1), lsp_range(0, 3, 0, 1)] {
    let srv = open_v1()
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          (
            "contentChanges",
            JArray([
              @lsp.JsonValue::obj([("range", bad_rng), ("text", JString("z"))]),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "range start exceeds end")
  }

  // B1.4: Non-array `contentChanges` & missing `contentChanges`
  for
    bad_params in [
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("uri", JString(uri)),
            ("version", @lsp.JsonValue::int(2)),
          ]),
        ),
        ("contentChanges", JString("not-an-array")),
      ]),
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("uri", JString(uri)),
            ("version", @lsp.JsonValue::int(2)),
          ]),
        ),
      ]),
    ] {
    let srv = open_v1()
    let raw = srv.handle_json(make_notif("textDocument/didChange", bad_params))
    rt_assert_session_terminated(srv, raw, "contentChanges")
  }

  // B1.5: Malformed non-string `text` in `didSave` on an open doc
  {
    let srv = open_v1()
    let raw = srv.handle_json(
      make_notif(
        "textDocument/didSave",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("text", @lsp.JsonValue::int(42)),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, raw, "invalid didSave")
  }

  // B1.6: Pipelined feed_bytes chunk `[malformed didChange, formatting]` emits ONLY showMessage, no stale edits
  {
    let srv = open_v1()
    let f1 = @lsp.encode_frame(
      make_notif(
        "textDocument/didChange",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString(uri)),
              ("version", @lsp.JsonValue::int(2)),
            ]),
          ),
          (
            "contentChanges",
            JArray([
              @lsp.JsonValue::obj([("text", JString("x:2\ny:x\n"))]),
              @lsp.JsonValue::obj([("text", @lsp.JsonValue::int(123))]),
            ]),
          ),
        ]),
      ),
    )
    let f2 = @lsp.encode_frame(
      make_req(
        11,
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )
    let combined : Array[Byte] = []
    for b in f1 {
      combined.push(b)
    }
    for b in f2 {
      combined.push(b)
    }
    let frames = srv.feed_bytes(Bytes::from_array(combined)).unwrap()
    assert_eq(frames.length(), 1)
    assert_true(srv.should_exit())
    assert_eq(srv.exit_code(), 1)
  }

  // B2.1: Ordinary JSON syntax error with open docs returns -32700 and keeps session alive
  {
    let srv = open_v1()
    let raw = srv.handle_json("{bad-json")
    assert_eq(raw.length(), 1)
    assert_eq(
      parse_json_ok(raw[0]).get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32700)),
    )
    assert_false(srv.should_exit())
    assert_eq(srv.open_document_uris().length(), 1)
  }

  // B2.2: JSON node-count bomb (array + duplicate-key object) & depth bomb with open doc terminate session fail-closed
  let arr_buf = StringBuilder()
  arr_buf.write_char('[')
  for i in 0..<262144 {
    if i > 0 {
      arr_buf.write_char(',')
    }
    arr_buf.write_char('0')
  }
  arr_buf.write_char(']')
  let dup_buf = StringBuilder()
  dup_buf.write_char('{')
  for i in 0..<262144 {
    if i > 0 {
      dup_buf.write_char(',')
    }
    dup_buf.write_string("\"a\":0")
  }
  dup_buf.write_char('}')
  let depth_bomb = rt_repeat_str("[", @lsp.MAX_JSON_DEPTH + 1) +
    rt_repeat_str("]", @lsp.MAX_JSON_DEPTH + 1)

  for bomb in [arr_buf.to_string(), dup_buf.to_string(), depth_bomb] {
    let srv = open_v1()
    let raw = srv.handle_json(bomb)
    assert_eq(raw.length(), 2)
    assert_eq(
      parse_json_ok(raw[0]).get("error").unwrap().get("code"),
      Some(@lsp.JsonValue::int(-32700)),
    )
    rt_assert_session_terminated(srv, [raw[1]], "JSON resource limit")
  }

  // B2.3: Pipelined feed_bytes `[node-count bomb while open, formatting]` emits ONLY [-32700, showMessage]
  {
    let srv = open_v1()
    let f1 = @lsp.encode_frame(arr_buf.to_string())
    let f2 = @lsp.encode_frame(
      make_req(
        12,
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )
    let combined : Array[Byte] = []
    for b in f1 {
      combined.push(b)
    }
    for b in f2 {
      combined.push(b)
    }
    let frames = srv.feed_bytes(Bytes::from_array(combined)).unwrap()
    assert_eq(frames.length(), 2)
    assert_true(srv.should_exit())
    assert_eq(srv.exit_code(), 1)
  }

  // Recovery: fresh instance opens and formats cleanly
  let fresh = open_v1()
  let fmt = parse_json_ok(
    fresh.handle_json(
      make_req(
        13,
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )[0],
  )
  assert_true(fmt.get("result") is Some(_))
}

///|
test "lsp redteam Batch 2 (B1): decoupled 16 MiB workspace budget vs per-file max_source_bytes" {
  // Helper: deterministic real CUE comment + binding payload of target byte size
  let pad_line = "// " + rt_repeat_str("x", 96) + "\n" // 100 bytes
  let make_padded_cue = fn(
    pkg : String,
    body : String,
    pad_lines : Int32,
  ) -> String {
    let buf = StringBuilder()
    buf.write_string("package \{pkg}\n")
    buf.write_string(body)
    for _ in 0..<pad_lines {
      buf.write_string(pad_line)
    }
    buf.to_string()
  }

  // 1. Multiple valid files totaling > 1 MiB (4 x ~300 KiB = ~1.2 MiB): rename MUST succeed!
  {
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/bigws\"\n"),
      ("/ws/app/a.cue", make_padded_cue("app", "#Svc: { port: int }\n", 3000)),
      (
        "/ws/app/b.cue",
        make_padded_cue("app", "b: #Svc & { port: 80 }\n", 3000),
      ),
      (
        "/ws/app/c.cue",
        make_padded_cue("app", "c: #Svc & { port: 81 }\n", 3000),
      ),
      (
        "/ws/app/d.cue",
        make_padded_cue("app", "d: #Svc & { port: 82 }\n", 3000),
      ),
    ])
    let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let a_uri = "file:///ws/app/a.cue"
    let _ = did_open(
      srv,
      a_uri,
      1,
      make_padded_cue("app", "#Svc: { port: int }\n", 3000),
    )
    let prep = parse_json_ok(
      srv.handle_json(
        make_req(
          2,
          "textDocument/prepareRename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(a_uri))])),
            ("position", lsp_pos(1, 0)),
          ]),
        ),
      )[0],
    )
    assert_eq(
      prep.get("result").unwrap().get("placeholder"),
      Some(JString("#Svc")),
    )
    let ren = rt_rename(srv, a_uri, 1, 0, "#Service")
    let changes = ren.get("result").unwrap().get("changes").unwrap()
    for fname in ["a.cue", "b.cue", "c.cue", "d.cue"] {
      let edits = changes
        .get("file:///ws/app/\{fname}")
        .unwrap()
        .as_array()
        .unwrap()
      assert_eq(edits.length(), 1)
    }
  }

  // 2. Single file exceeding 1 MiB (max_source_bytes) -> rejected fail-closed
  {
    let big_file = make_padded_cue("app", "b: #Svc & { port: 80 }\n", 10600)
    assert_true(big_file.length() > 1048576)
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/bigsingle\"\n"),
      ("/ws/app/a.cue", "package app\n#Svc: { port: int }\n"),
      ("/ws/app/oversized.cue", big_file),
    ])
    let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let a_uri = "file:///ws/app/a.cue"
    let _ = did_open(srv, a_uri, 1, "package app\n#Svc: { port: int }\n")
    rt_assert_rename_rejected(
      rt_rename(srv, a_uri, 1, 0, "#Service"),
      "incomplete workspace",
    )
  }

  // 3. Cumulative workspace exceeding 16 MiB (17 files x ~1 MiB, each <= 1 MiB) -> rejected with no partial edits
  {
    let chunk_1m = make_padded_cue("app", "v_pad: 1\n", 10400) // ~1,040,021 bytes < 1 MiB
    assert_true(chunk_1m.length() > 1000000 && chunk_1m.length() <= 1048576)
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/over16m\"\n"),
      ("/ws/app/a.cue", "package app\n#Svc: { port: int }\n"),
    ]
    for i in 0..<17 {
      files.push(
        (
          "/ws/app/f\{i}.cue",
          make_padded_cue("app", "v\{i}: #Svc & { port: \{80 + i} }\n", 10400),
        ),
      )
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let a_uri = "file:///ws/app/a.cue"
    let _ = did_open(srv, a_uri, 1, "package app\n#Svc: { port: int }\n")
    let prep = parse_json_ok(
      srv.handle_json(
        make_req(
          3,
          "textDocument/prepareRename",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(a_uri))])),
            ("position", lsp_pos(1, 0)),
          ]),
        ),
      )[0],
    )
    assert_eq(prep.get("result"), Some(JNull))
    rt_assert_rename_rejected(
      rt_rename(srv, a_uri, 1, 0, "#Service"),
      "workspace scan truncated at resource limit",
    )
  }

  // 4. Valid BEFORE edit (<= 16 MiB), exceeds 16 MiB AFTER rename expansion -> rejected fail-closed
  // 16 files x 1,048,500 bytes = 16,776,000 bytes (only 1,216 bytes below 16 MiB = 16,777,216!)
  {
    let pad_10484 = make_padded_cue("app", "", 10484) // 12 + 1,048,400 = 1,048,412 bytes
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/post16m\"\n"),
    ]
    for i in 0..<15 {
      files.push(("/ws/app/fill_\{i}.cue", pad_10484 + "f\{i}: 1\n"))
    }
    // 16th file: ~1,048,300 bytes with 100 occurrences of `p` -> renaming `p` -> `very_long_renamed_identifier`
    // adds 100 * 27 = 2,700 bytes (> 1,216 headroom, while file itself stays <= 1 MiB or triggers total budget!)
    // Actually keep 16th file slightly smaller so single-file stays <= 1 MiB and TOTAL crosses 16 MiB!
    let target_buf = StringBuilder()
    target_buf.write_string("package app\np: 1\n")
    for j in 0..<100 {
      target_buf.write_string("r\{j}: p\n")
    }
    // target_buf is ~700 bytes; add 10,450 lines (1,045,000 bytes) -> ~1,045,700 bytes (2,876 bytes below 1 MiB!)
    for _ in 0..<10450 {
      target_buf.write_string(pad_line)
    }
    let target_src = target_buf.to_string()
    assert_true(target_src.length() < 1048576)
    // Add 17th tiny filler file of 3,500 bytes so total is ~16,776,000 (within ~1,200 bytes of 16 MiB!)
    files.push(("/ws/app/target.cue", target_src))
    let filler_needed = 16 * 1024 * 1024 -
      15 * (pad_10484.length() + 7) -
      target_src.length() -
      600
    assert_true(filler_needed > 200 && filler_needed < 50000)
    let filler_lines = (filler_needed - 20) / 100
    files.push(
      ("/ws/app/cap.cue", make_padded_cue("app", "z: 1\n", filler_lines)),
    )

    let mem = @modsys.MemoryFs::from_files(files)
    let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let t_uri = "file:///ws/app/target.cue"
    let _ = did_open(srv, t_uri, 1, target_src)
    rt_assert_rename_rejected(
      rt_rename(srv, t_uri, 1, 0, "very_long_renamed_identifier"),
      "post-edit cumulative workspace size exceeds limit",
    )
  }

  // 5. Custom smaller single-file limit (512 bytes): two 400-byte files succeed (800 > 512), one 600-byte file rejects
  {
    let custom_limits : @eval.EvalLimits = {
      ..@eval.EvalLimits::default(),
      max_source_bytes: 512,
    }
    let src_a = make_padded_cue("app", "#Svc: { port: int }\n", 3) // ~332 bytes <= 512
    let src_b = make_padded_cue("app", "b: #Svc & { port: 80 }\n", 3) // ~335 bytes <= 512
    assert_true(src_a.length() + src_b.length() > 512)
    let mem_ok = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/custom\"\n"),
      ("/ws/app/a.cue", src_a),
      ("/ws/app/b.cue", src_b),
    ])
    let srv_ok = @lsp.LspServer::new(
      fs=mem_ok.to_module_fs(),
      root_uri="file:///ws",
      limits=custom_limits,
    )
    init_server(srv_ok, root_uri="file:///ws")
    let _ = did_open(srv_ok, "file:///ws/app/a.cue", 1, src_a)
    let ren_ok = rt_rename(srv_ok, "file:///ws/app/a.cue", 1, 0, "#Service")
    assert_true(ren_ok.get("result") is Some(_))

    // Adding a 600-byte file (> 512) must fail closed
    let mem_bad = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/custom\"\n"),
      ("/ws/app/a.cue", src_a),
      ("/ws/app/big.cue", make_padded_cue("app", "c: 1\n", 6)),
    ])
    let srv_bad = @lsp.LspServer::new(
      fs=mem_bad.to_module_fs(),
      root_uri="file:///ws",
      limits=custom_limits,
    )
    init_server(srv_bad, root_uri="file:///ws")
    let _ = did_open(srv_bad, "file:///ws/app/a.cue", 1, src_a)
    rt_assert_rename_rejected(
      rt_rename(srv_bad, "file:///ws/app/a.cue", 1, 0, "#Service"),
      "incomplete workspace",
    )
  }

  // 6. Zero and negative max_source_bytes budgets reject non-empty workspace fail-closed
  // (direct prepare_rename_at_position / rename_at_position also tested in advanced_wbtest.mbt)
  for bad_max in [0, -1] {
    let bad_limits : @eval.EvalLimits = {
      ..@eval.EvalLimits::default(),
      max_source_bytes: bad_max,
    }
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/zero\"\n"),
      ("/ws/app/a.cue", "package app\nport: 80\n"),
    ])
    let srv = @lsp.LspServer::new(
      fs=mem.to_module_fs(),
      root_uri="file:///ws",
      limits=bad_limits,
    )
    init_server(srv, root_uri="file:///ws")
    let open_raw = srv.handle_json(
      make_notif(
        "textDocument/didOpen",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([
              ("uri", JString("file:///ws/app/a.cue")),
              ("languageId", JString("cue")),
              ("version", @lsp.JsonValue::int(1)),
              ("text", JString("package app\nport: 80\n")),
            ]),
          ),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, open_raw, "max_source_bytes")
  }
}

///|
test "lsp redteam Batch 2 (B4): pure documentSymbol skips backing FS/eval and references skips build/node_modules & caps dirs" {
  // 1. documentSymbol works purely from single-file AST even with a backing-FS symlink trap and broken import
  {
    let mem = @modsys.MemoryFs::from_files([
      ("/ws/cue.mod/module.cue", "module: \"example.com/dsym\"\n"),
      ("/ws/app/trap.cue", "package app\nleak: 1\n"),
    ])
    mem.add_symlink("/ws/app/trap.cue")
    let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/app/main.cue"
    let src = "package app\nimport \"missing.example/nonexistent\"\n#Svc: {\n\tport: int\n}\n"
    let _ = did_open(srv, uri, 1, src)
    let resp = parse_json_ok(
      srv.handle_json(
        make_req(
          2,
          "textDocument/documentSymbol",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ]),
        ),
      )[0],
    )
    let syms = resp.get("result").unwrap().as_array().unwrap()
    assert_eq(syms.length(), 1)
    assert_eq(syms[0].get("name"), Some(JString("#Svc")))
    // Syntax-error fallback still returns empty array []
    let bad_uri = "file:///ws/app/bad.cue"
    let _ = did_open(srv, bad_uri, 1, "package app\n#Broken: {\n")
    let bad_resp = parse_json_ok(
      srv.handle_json(
        make_req(
          3,
          "textDocument/documentSymbol",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(bad_uri))])),
          ]),
        ),
      )[0],
    )
    assert_eq(bad_resp.get("result"), Some(JArray([])))
  }

  // 2a. references skips node_modules / _build / target auto-discovery cleanly
  let clean_files : Array[(String, String)] = [
    ("/ws/cue.mod/module.cue", "module: \"example.com/refws\"\n"),
    ("/ws/app/main.cue", "package app\n#Target: { port: int }\n"),
    ("/ws/app/use.cue", "package app\nreal_use: #Target & { port: 80 }\n"),
    ("/ws/node_modules/pkg/ignored.cue", "package app\nnm: #Target\n"),
    ("/ws/_build/out/ignored.cue", "package app\nbld: #Target\n"),
    ("/ws/target/debug/ignored.cue", "package app\ntgt: #Target\n"),
  ]
  let clean_mem = @modsys.MemoryFs::from_files(clean_files)
  let clean_srv = @lsp.LspServer::new(
    fs=clean_mem.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(clean_srv, root_uri="file:///ws")
  let main_uri = "file:///ws/app/main.cue"
  let _ = did_open(
    clean_srv, main_uri, 1, "package app\n#Target: { port: int }\n",
  )
  let clean_refs_resp = parse_json_ok(
    clean_srv.handle_json(
      make_req(
        4,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(main_uri))])),
          ("position", lsp_pos(1, 0)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  let locs = clean_refs_resp.get("result").unwrap().as_array().unwrap()
  let uris : Array[String] = []
  for loc in locs {
    uris.push(loc.get("uri").unwrap().as_string().unwrap())
  }
  assert_true(uris.contains("file:///ws/app/main.cue"))
  assert_true(uris.contains("file:///ws/app/use.cue"))
  assert_false(uris.contains("file:///ws/node_modules/pkg/ignored.cue"))
  assert_false(uris.contains("file:///ws/_build/out/ignored.cue"))
  assert_false(uris.contains("file:///ws/target/debug/ignored.cue"))

  // 2b. references fails closed (-32803) when workspace dir scan exceeds ADV_MAX_SCAN_DIRS (600 > 512)
  let flood_files : Array[(String, String)] = [
    ("/ws/cue.mod/module.cue", "module: \"example.com/refws\"\n"),
    ("/ws/app/main.cue", "package app\n#Target: { port: int }\n"),
    ("/ws/app/use.cue", "package app\nreal_use: #Target & { port: 80 }\n"),
  ]
  for i in 0..<600 {
    flood_files.push(("/ws/z_empty_\{i}/readme.txt", "no cue files"))
  }
  let flood_mem = @modsys.MemoryFs::from_files(flood_files)
  let flood_srv = @lsp.LspServer::new(
    fs=flood_mem.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(flood_srv, root_uri="file:///ws")
  let _ = did_open(
    flood_srv, main_uri, 1, "package app\n#Target: { port: int }\n",
  )
  let flood_resp = parse_json_ok(
    flood_srv.handle_json(
      make_req(
        4,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(main_uri))])),
          ("position", lsp_pos(1, 0)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  let flood_err = flood_resp.get("error").unwrap()
  assert_eq(flood_err.get("code"), Some(@lsp.JsonValue::int(-32803)))

  // 3. Real list-unification work-budget exhaustion via LspServer JSON-RPC returns null / -32803 without partial edits
  let buf = StringBuilder()
  buf.write_string("package app\nport: 8080\n")
  for _ in 0..<300 {
    buf.write_string("a: [...int]\n")
  }
  buf.write_string("a: [")
  for i in 0..<7000 {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_char('1')
  }
  buf.write_string("]\n")
  let heavy_src = buf.to_string()
  assert_true(heavy_src.length() < 1048576)
  let heavy_srv = @lsp.LspServer::new()
  init_server(heavy_srv, root_uri="file:///ws")
  let heavy_uri = "file:///ws/app/list_bomb.cue"
  let _ = did_open(heavy_srv, heavy_uri, 1, heavy_src)
  let heavy_prep = parse_json_ok(
    heavy_srv.handle_json(
      make_req(
        5,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(heavy_uri))])),
          ("position", lsp_pos(1, 0)),
        ]),
      ),
    )[0],
  )
  assert_eq(heavy_prep.get("result"), Some(JNull))
  rt_assert_rename_rejected(
    rt_rename(heavy_srv, heavy_uri, 1, 0, "listen"),
    "rename analysis work budget exceeded",
  )
}

///|
test "lsp redteam: Batch 1A FrameReader incremental chunks, canonical headers, and multi-frame chunks" {
  // 1. Multi-frame combined chunk whose total length exceeds single max_frame_bytes
  let p1 = "{\"a\":\"" + rt_repeat_str("x", 40) + "\"}"
  let p2 = "{\"b\":\"" + rt_repeat_str("y", 40) + "\"}"
  let f1 = @lsp.encode_frame(p1)
  let f2 = @lsp.encode_frame(p2)
  let combined_arr : Array[Byte] = []
  for i in 0..<f1.length() {
    combined_arr.push(f1[i])
  }
  for i in 0..<f2.length() {
    combined_arr.push(f2[i])
  }
  let combined = Bytes::from_array(combined_arr)
  assert_true(combined.length() > 64)
  let r_multi = @lsp.FrameReader::new(max_frame_bytes=64)
  assert_eq(r_multi.push_bytes(combined), Ok([p1, p2]))
  assert_false(r_multi.has_pending())

  // 2. Frame 1 complete + Frame 2 incomplete body in one chunk, followed by remainder
  let split_at = f1.length() + 22
  let part_a = Bytes::from_array(Array::makei(split_at, fn(i) { combined[i] }))
  let part_b = Bytes::from_array(
    Array::makei(combined.length() - split_at, fn(i) { combined[split_at + i] }),
  )
  let r_split = @lsp.FrameReader::new(max_frame_bytes=64)
  assert_eq(r_split.push_bytes(part_a), Ok([p1]))
  assert_true(r_split.has_pending())
  assert_eq(r_split.push_bytes(part_b), Ok([p2]))
  assert_false(r_split.has_pending())

  // 3. Minimal custom max_header_bytes=16 with "content-length:1\r\n\r\n" split before body
  let r_tiny = @lsp.FrameReader::new(max_header_bytes=16, max_frame_bytes=16)
  assert_eq(r_tiny.push_bytes(utf8_bytes("content-length:1\r\n\r\n")), Ok([]))
  assert_true(r_tiny.has_pending())
  assert_eq(r_tiny.push_bytes(utf8_bytes("9")), Ok(["9"]))
  assert_false(r_tiny.has_pending())

  // 4. Duplicate identical Content-Length split across chunks succeeds; conflicting fails
  let r_same_dup = @lsp.FrameReader::new()
  assert_eq(
    r_same_dup.push_bytes(
      utf8_bytes("Content-Length: 2\r\ncontent-length: 2\r\n\r\n"),
    ),
    Ok([]),
  )
  assert_eq(r_same_dup.push_bytes(utf8_bytes("{}")), Ok(["{}"]))
  let r_conflict = @lsp.FrameReader::new()
  assert_true(
    r_conflict.push_bytes(
      utf8_bytes("Content-Length: 2\r\ncontent-length: 3\r\n\r\n"),
    )
    is Err(InvalidHeader(_)),
  )

  // 5. Large padded header (~8 KiB) + multi-KB UTF-8 body dripped in small chunks
  let pad_hdr = "X-Pad: " +
    rt_repeat_str("P", 7800) +
    "\r\nContent-Length: 1024\r\n\r\n"
  let body_utf8 = "\"" + rt_repeat_str("中", 340) + "aa\""
  assert_eq(utf8_bytes(body_utf8).length(), 1024)
  let full_bytes_arr : Array[Byte] = []
  let phb = utf8_bytes(pad_hdr)
  let bdy = utf8_bytes(body_utf8)
  for i in 0..<phb.length() {
    full_bytes_arr.push(phb[i])
  }
  for i in 0..<bdy.length() {
    full_bytes_arr.push(bdy[i])
  }
  let full_bytes = Bytes::from_array(full_bytes_arr)
  let oneshot = @lsp.FrameReader::new().push_bytes(full_bytes).unwrap()
  assert_eq(oneshot, [body_utf8])
  let r_drip = @lsp.FrameReader::new()
  let drip_out : Array[String] = []
  let mut idx : Int32 = 0
  while idx < full_bytes.length() {
    let end = if idx + 7 < full_bytes.length() {
      idx + 7
    } else {
      full_bytes.length()
    }
    let slice = Bytes::from_array(
      Array::makei(end - idx, fn(j) { full_bytes[idx + j] }),
    )
    let got = r_drip.push_bytes(slice).unwrap()
    for g in got {
      drip_out.push(g)
    }
    idx = end
  }
  assert_eq(drip_out, oneshot)
  assert_false(r_drip.has_pending())

  // 6. Oversized garbage chunk rejected without buffering full chunk
  let r_junk = @lsp.FrameReader::new(max_header_bytes=32, max_frame_bytes=64)
  assert_true(
    r_junk.push_bytes(utf8_bytes(rt_repeat_str("Z", 10000)))
    is Err(HeaderTooLarge(_)),
  )
  assert_false(r_junk.has_pending())
}

///|
test "lsp redteam: Batch 1A references root confinement, zero out-of-root FS reads, multi-root, and 16 MiB cap" {
  // 1. Strict zero out-of-root FS access (including /app vs /app2 prefix trap)
  let base_mem = @modsys.MemoryFs::from_files([
    ("/app/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    ("/app/schema/s.cue", "package schema\n#Svc: { port: int }\n"),
    (
      "/app/svc/main.cue", "package svc\nimport \"example.com/app/schema\"\nx: schema.#Svc\n",
    ),
    ("/app2/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    (
      "/app2/leak/leak.cue", "package leak\nimport \"example.com/app/schema\"\ny: schema.#Svc\n",
    ),
    ("/outside/cue.mod/module.cue", "module: \"example.com/outside\"\n"),
    ("/outside/secret.cue", "package secret\ns: 1\n"),
  ])
  let base_fs = base_mem.to_module_fs()
  let out_of_root_hits : Array[String] = []
  let is_under_app = fn(p : String) -> Bool {
    let np = @lsp.mod_normalize_path(p)
    np == "/app" || np.has_prefix("/app/")
  }
  let counting_fs : @modsys.ModuleFs = {
    read_file: fn(p, max_b) {
      if !is_under_app(p) {
        out_of_root_hits.push("read:" + p)
      }
      (base_fs.read_file)(p, max_b)
    },
    list_dir: fn(p, max_e) {
      if !is_under_app(p) {
        out_of_root_hits.push("list:" + p)
      }
      (base_fs.list_dir)(p, max_e)
    },
    path_kind: fn(p) {
      if !is_under_app(p) {
        out_of_root_hits.push("kind:" + p)
      }
      (base_fs.path_kind)(p)
    },
  }
  let srv = @lsp.LspServer::new(fs=counting_fs, root_uri="file:///app")
  init_server(srv, root_uri="file:///app")
  let schema_uri = "file:///app/schema/s.cue"
  let _ = did_open(srv, schema_uri, 1, "package schema\n#Svc: { port: int }\n")
  let resp = parse_json_ok(
    srv.handle_json(
      make_req(
        10,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(schema_uri))])),
          ("position", lsp_pos(1, 1)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  let locs = resp.get("result").unwrap().as_array().unwrap()
  let uris = locs.map(fn(l) { l.get("uri").unwrap().as_string().unwrap() })
  assert_true(uris.contains("file:///app/schema/s.cue"))
  assert_true(uris.contains("file:///app/svc/main.cue"))
  assert_false(uris.contains("file:///app2/leak/leak.cue"))
  assert_eq(out_of_root_hits, [])

  // 2. Multi-root workspace: target doc in root2 searches root2's module (not docs[0] in root1)
  let mr_mem = @modsys.MemoryFs::from_files([
    ("/ws1/cue.mod/module.cue", "module: \"example.com/one\"\n"),
    ("/ws1/a/a.cue", "package a\n#X: int\n"),
    ("/ws2/cue.mod/module.cue", "module: \"example.com/two\"\n"),
    ("/ws2/schema/s.cue", "package schema\n#Item: { id: int }\n"),
    (
      "/ws2/app/use.cue", "package app\nimport \"example.com/two/schema\"\nv: schema.#Item\n",
    ),
  ])
  let mr_srv = @lsp.LspServer::new(fs=mr_mem.to_module_fs())
  let _ = mr_srv.handle_json(
    make_req(
      1,
      "initialize",
      @lsp.JsonValue::obj([
        (
          "workspaceFolders",
          @lsp.JsonValue::JArray([
            @lsp.JsonValue::obj([
              ("uri", JString("file:///ws1")),
              ("name", JString("ws1")),
            ]),
            @lsp.JsonValue::obj([
              ("uri", JString("file:///ws2")),
              ("name", JString("ws2")),
            ]),
          ]),
        ),
      ]),
    ),
  )
  let _ = mr_srv.handle_json(
    @lsp.JsonValue::obj([
      ("jsonrpc", JString("2.0")),
      ("method", JString("initialized")),
      ("params", @lsp.JsonValue::obj([])),
    ]).stringify(),
  )
  // Open ws1 doc FIRST, then ws2 doc SECOND, then query references on ws2 doc
  let _ = did_open(mr_srv, "file:///ws1/a/a.cue", 1, "package a\n#X: int\n")
  let ws2_schema_uri = "file:///ws2/schema/s.cue"
  let _ = did_open(
    mr_srv, ws2_schema_uri, 1, "package schema\n#Item: { id: int }\n",
  )
  let mr_resp = parse_json_ok(
    mr_srv.handle_json(
      make_req(
        11,
        "textDocument/references",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([("uri", JString(ws2_schema_uri))]),
          ),
          ("position", lsp_pos(1, 1)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  let mr_uris = mr_resp
    .get("result")
    .unwrap()
    .as_array()
    .unwrap()
    .map(fn(l) { l.get("uri").unwrap().as_string().unwrap() })
  assert_true(mr_uris.contains("file:///ws2/schema/s.cue"))
  assert_true(mr_uris.contains("file:///ws2/app/use.cue"))

  // 3. Explicit mismatched root (target outside workspace_roots) never touches out-of-root sibling dirs
  let ext_hits : Array[String] = []
  let ext_mem = @modsys.MemoryFs::from_files([
    ("/allowed/cue.mod/module.cue", "module: \"example.com/allowed\"\n"),
    ("/other/cue.mod/module.cue", "module: \"example.com/other\"\n"),
    ("/other/sub/a.cue", "package sub\n#Local: int\n"),
    ("/other/sub/secret.txt", "top-secret"),
    ("/other/sub/child/nested.cue", "package child\nc: 1\n"),
    ("/other/sibling/b.cue", "package sibling\ns: 1\n"),
  ])
  let ext_base = ext_mem.to_module_fs()
  let ext_fs : @modsys.ModuleFs = {
    read_file: fn(p, max_b) {
      let np = @lsp.mod_normalize_path(p)
      if np.has_prefix("/other/sibling") ||
        np == "/other/cue.mod/module.cue" ||
        np == "/other/sub/secret.txt" ||
        np.has_prefix("/other/sub/child") {
        ext_hits.push("read:" + np)
      }
      (ext_base.read_file)(p, max_b)
    },
    list_dir: fn(p, max_e) {
      let np = @lsp.mod_normalize_path(p)
      if np == "/other" ||
        np.has_prefix("/other/sibling") ||
        np.has_prefix("/other/sub/child") {
        ext_hits.push("list:" + np)
      }
      (ext_base.list_dir)(p, max_e)
    },
    path_kind: fn(p) {
      let np = @lsp.mod_normalize_path(p)
      if np == "/other/cue.mod" ||
        np.has_prefix("/other/sibling") ||
        np == "/other/sub/secret.txt" ||
        np.has_prefix("/other/sub/child") {
        ext_hits.push("kind:" + np)
      }
      (ext_base.path_kind)(p)
    },
  }
  let ext_srv = @lsp.LspServer::new(fs=ext_fs, root_uri="file:///allowed")
  init_server(ext_srv, root_uri="file:///allowed")
  let ext_uri = "file:///other/sub/a.cue"
  let _ = did_open(ext_srv, ext_uri, 1, "package sub\n#Local: int\n")
  ext_hits.clear()
  let ext_resp = parse_json_ok(
    ext_srv.handle_json(
      make_req(
        12,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(ext_uri))])),
          ("position", lsp_pos(1, 1)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  assert_true(ext_resp.get("result") is Some(_))
  assert_eq(ext_hits, [])

  // 4. Windows drive-case root confinement (C:/Work/App vs c:/work/app/schema/s.cue) (N3: assert cross-file ref!)
  let win_mem = @modsys.MemoryFs::from_files([
    ("C:/Work/App/cue.mod/module.cue", "module: \"example.com/win\"\n"),
    ("C:/Work/App/schema/s.cue", "package schema\n#W: int\n"),
    (
      "C:/Work/App/app/u.cue", "package app\nimport \"example.com/win/schema\"\nw: schema.#W\n",
    ),
  ])
  let win_base = win_mem.to_module_fs()
  // Normalize lookup keys case-insensitively on drive paths to simulate Windows FS
  let win_norm_key = fn(p : String) -> String {
    let np = @lsp.mod_normalize_path(p)
    if np.has_prefix("c:/work/app") {
      "C:/Work/App" + np[11:].to_owned()
    } else {
      np
    }
  }
  let win_fs : @modsys.ModuleFs = {
    read_file: fn(p, max_b) { (win_base.read_file)(win_norm_key(p), max_b) },
    list_dir: fn(p, max_e) { (win_base.list_dir)(win_norm_key(p), max_e) },
    path_kind: fn(p) { (win_base.path_kind)(win_norm_key(p)) },
  }
  let win_srv = @lsp.LspServer::new(fs=win_fs, root_uri="file:///C:/Work/App")
  init_server(win_srv, root_uri="file:///C:/Work/App")
  let win_schema_uri = "file:///c:/work/app/schema/s.cue"
  let _ = did_open(win_srv, win_schema_uri, 1, "package schema\n#W: int\n")
  let win_incl = parse_json_ok(
    win_srv.handle_json(
      make_req(
        13,
        "textDocument/references",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([("uri", JString(win_schema_uri))]),
          ),
          ("position", lsp_pos(1, 1)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  let win_incl_uris = win_incl
    .get("result")
    .unwrap()
    .as_array()
    .unwrap()
    .map(fn(l) { l.get("uri").unwrap().as_string().unwrap() })
  assert_eq(win_incl_uris.length(), 2)
  assert_true(win_incl_uris.contains("file:///c:/work/app/schema/s.cue"))
  assert_true(win_incl_uris.any(fn(u) { u.has_suffix("/app/u.cue") }))
  let win_excl = parse_json_ok(
    win_srv.handle_json(
      make_req(
        130,
        "textDocument/references",
        @lsp.JsonValue::obj([
          (
            "textDocument",
            @lsp.JsonValue::obj([("uri", JString(win_schema_uri))]),
          ),
          ("position", lsp_pos(1, 1)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(false))]),
          ),
        ]),
      ),
    )[0],
  )
  let win_excl_uris = win_excl
    .get("result")
    .unwrap()
    .as_array()
    .unwrap()
    .map(fn(l) { l.get("uri").unwrap().as_string().unwrap() })
  assert_eq(win_excl_uris.length(), 1)
  assert_true(win_excl_uris[0].has_suffix("/app/u.cue"))

  // 4b. Multi-root selector references (B2): different AND identical module prefixes, both open orders,
  // with BOTH roots' `app/use.cue` open simultaneously so cross-root open docs cannot bleed across modules
  for same_prefix in [false, true] {
    let mod1 = if same_prefix {
      "example.com/shared"
    } else {
      "example.com/one"
    }
    let mod2 = if same_prefix {
      "example.com/shared"
    } else {
      "example.com/two"
    }
    let r1_use_src = "package app\nimport \"\{mod1}/schema\"\nv: schema.#Item\n"
    let r2_use_src = "package app\nimport \"\{mod2}/schema\"\nv: schema.#Item\n"
    let sel_mem = @modsys.MemoryFs::from_files([
      ("/r1/cue.mod/module.cue", "module: \"\{mod1}\"\n"),
      ("/r1/schema/s.cue", "package schema\n#Item: { wrong: string }\n"),
      ("/r1/app/use.cue", r1_use_src),
      ("/r2/cue.mod/module.cue", "module: \"\{mod2}\"\n"),
      ("/r2/schema/s.cue", "package schema\n#Item: { id: int }\n"),
      ("/r2/app/use.cue", r2_use_src),
    ])
    for r1_first in [true, false] {
      let sel_srv = @lsp.LspServer::new(fs=sel_mem.to_module_fs())
      let _ = sel_srv.handle_json(
        make_req(
          1,
          "initialize",
          @lsp.JsonValue::obj([
            (
              "workspaceFolders",
              @lsp.JsonValue::JArray([
                @lsp.JsonValue::obj([
                  ("uri", JString("file:///r1")),
                  ("name", JString("r1")),
                ]),
                @lsp.JsonValue::obj([
                  ("uri", JString("file:///r2")),
                  ("name", JString("r2")),
                ]),
              ]),
            ),
          ]),
        ),
      )
      let _ = sel_srv.handle_json(
        @lsp.JsonValue::obj([
          ("jsonrpc", JString("2.0")),
          ("method", JString("initialized")),
          ("params", @lsp.JsonValue::obj([])),
        ]).stringify(),
      )
      let r1_use_uri = "file:///r1/app/use.cue"
      let r2_use_uri = "file:///r2/app/use.cue"
      if r1_first {
        let _ = did_open(sel_srv, r1_use_uri, 1, r1_use_src)
        let _ = did_open(sel_srv, r2_use_uri, 1, r2_use_src)
      } else {
        let _ = did_open(sel_srv, r2_use_uri, 1, r2_use_src)
        let _ = did_open(sel_srv, r1_use_uri, 1, r1_use_src)
      }
      // Query references on `#Item` inside `/r2/app/use.cue` (includeDeclaration = true -> exact 2 in /r2)
      let sel_incl = parse_json_ok(
        sel_srv.handle_json(
          make_req(
            131,
            "textDocument/references",
            @lsp.JsonValue::obj([
              (
                "textDocument",
                @lsp.JsonValue::obj([("uri", JString(r2_use_uri))]),
              ),
              ("position", lsp_pos(2, 11)),
              (
                "context",
                @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
              ),
            ]),
          ),
        )[0],
      )
      let incl_uris = sel_incl
        .get("result")
        .unwrap()
        .as_array()
        .unwrap()
        .map(fn(l) { l.get("uri").unwrap().as_string().unwrap() })
      assert_eq(incl_uris.length(), 2)
      assert_true(incl_uris.contains("file:///r2/schema/s.cue"))
      assert_true(incl_uris.contains("file:///r2/app/use.cue"))
      assert_false(incl_uris.any(fn(u) { u.has_prefix("file:///r1/") }))

      // Query with includeDeclaration = false -> exact 1 in /r2, zero /r1
      let sel_excl = parse_json_ok(
        sel_srv.handle_json(
          make_req(
            132,
            "textDocument/references",
            @lsp.JsonValue::obj([
              (
                "textDocument",
                @lsp.JsonValue::obj([("uri", JString(r2_use_uri))]),
              ),
              ("position", lsp_pos(2, 11)),
              (
                "context",
                @lsp.JsonValue::obj([("includeDeclaration", JBool(false))]),
              ),
            ]),
          ),
        )[0],
      )
      let excl_uris = sel_excl
        .get("result")
        .unwrap()
        .as_array()
        .unwrap()
        .map(fn(l) { l.get("uri").unwrap().as_string().unwrap() })
      assert_eq(excl_uris.length(), 1)
      assert_eq(excl_uris[0], "file:///r2/app/use.cue")
    }
  }

  // 4c. Nested `cue.mod` parity between open and closed files (B4):
  // (i) Subdir with `cue.mod/pkg/` only (no `module.cue`) stays in parent module -> returned whether open or closed
  // (ii) Genuine nested module (`cue.mod/module.cue`, even same module prefix) -> excluded whether open or closed
  let nest_use_ok_src = "package app\nimport \"example.com/parent/schema\"\nv: schema.#Item\n"
  let nest_submod_src = "package sub\nimport \"example.com/parent/schema\"\nv: schema.#Item\n"
  let nest_schema_src = "package schema\n#Item: { id: int }\n"
  let nest_mem = @modsys.MemoryFs::from_files([
    ("/nws/cue.mod/module.cue", "module: \"example.com/parent\"\n"),
    ("/nws/schema/s.cue", nest_schema_src),
    ("/nws/app/cue.mod/pkg/placeholder.txt", "not a module manifest"),
    ("/nws/app/use.cue", nest_use_ok_src),
    ("/nws/submod/cue.mod/module.cue", "module: \"example.com/parent\"\n"),
    ("/nws/submod/use.cue", nest_submod_src),
  ])
  for open_consumers in [false, true] {
    let n_srv = @lsp.LspServer::new(
      fs=nest_mem.to_module_fs(),
      root_uri="file:///nws",
    )
    init_server(n_srv, root_uri="file:///nws")
    let n_schema_uri = "file:///nws/schema/s.cue"
    let _ = did_open(n_srv, n_schema_uri, 1, nest_schema_src)
    if open_consumers {
      let _ = did_open(n_srv, "file:///nws/app/use.cue", 1, nest_use_ok_src)
      let _ = did_open(n_srv, "file:///nws/submod/use.cue", 1, nest_submod_src)
    }
    let n_resp = parse_json_ok(
      n_srv.handle_json(
        make_req(
          133,
          "textDocument/references",
          @lsp.JsonValue::obj([
            (
              "textDocument",
              @lsp.JsonValue::obj([("uri", JString(n_schema_uri))]),
            ),
            ("position", lsp_pos(1, 1)),
            (
              "context",
              @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
            ),
          ]),
        ),
      )[0],
    )
    let n_uris = n_resp
      .get("result")
      .unwrap()
      .as_array()
      .unwrap()
      .map(fn(l) { l.get("uri").unwrap().as_string().unwrap() })
    assert_eq(n_uris.length(), 2)
    assert_true(n_uris.contains("file:///nws/schema/s.cue"))
    assert_true(n_uris.contains("file:///nws/app/use.cue"))
    assert_false(n_uris.contains("file:///nws/submod/use.cue"))
  }

  // 5a. >16 MiB cumulative workspace budget during post-analysis scan triggers -32803 and stops reading immediately
  let big_pad = rt_repeat_str("a", 950000)
  let big_content = "package p\n// " + big_pad + "\nv: 1\n"
  let read_count : Ref[Int32] = { val: 0, }
  let read_bytes_total : Ref[Int64] = { val: 0L, }
  let big_files : Array[(String, String)] = [
    ("/big/cue.mod/module.cue", "module: \"example.com/big\"\n"),
    ("/big/schema/s.cue", "package schema\n#Big: int\n"),
  ]
  for i in 0..<40 {
    big_files.push(("/big/p\{i}/f.cue", big_content))
  }
  let big_mem = @modsys.MemoryFs::from_files(big_files)
  let big_base = big_mem.to_module_fs()
  let big_fs : @modsys.ModuleFs = {
    read_file: fn(p, max_b) {
      read_count.val += 1
      let r = (big_base.read_file)(p, max_b)
      match r {
        Ok(s) => read_bytes_total.val += s.length().to_int64()
        Err(_) => ()
      }
      r
    },
    list_dir: big_base.list_dir,
    path_kind: big_base.path_kind,
  }
  let big_srv = @lsp.LspServer::new(fs=big_fs, root_uri="file:///big")
  init_server(big_srv, root_uri="file:///big")
  let big_uri = "file:///big/schema/s.cue"
  let _ = did_open(big_srv, big_uri, 1, "package schema\n#Big: int\n")
  read_count.val = 0
  read_bytes_total.val = 0L
  let big_resp = parse_json_ok(
    big_srv.handle_json(
      make_req(
        14,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(big_uri))])),
          ("position", lsp_pos(1, 1)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  assert_eq(
    big_resp.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
  assert_true(read_count.val <= 22)
  assert_true(read_bytes_total.val <= 17L * 1024L * 1024L)

  // 5b. B1: Budget exhaustion DURING analyze_document + build_dep_parsed_units (multi-dep request)
  let dep_pad = rt_repeat_str("d", 900000)
  let dep_files : Array[(String, String)] = [
    ("/depbig/cue.mod/module.cue", "module: \"example.com/depbig\"\n"),
  ]
  let imp_buf = StringBuilder()
  imp_buf.write_string("package app\nimport (\n")
  for i in 0..<22 {
    dep_files.push(
      ("/depbig/d\{i}/f.cue", "package d\{i}\n// " + dep_pad + "\n#T: int\n"),
    )
    imp_buf.write_string("\t\"example.com/depbig/d\{i}\"\n")
  }
  imp_buf.write_string(")\n#Local: int\n")
  for i in 0..<22 {
    imp_buf.write_string("u\{i}: d\{i}.#T\n")
  }
  let dep_app_src = imp_buf.to_string()
  dep_files.push(("/depbig/app/main.cue", dep_app_src))
  let dep_mem = @modsys.MemoryFs::from_files(dep_files)
  let dep_base = dep_mem.to_module_fs()
  let dep_read_bytes : Ref[Int64] = { val: 0L, }
  let dep_fs : @modsys.ModuleFs = {
    read_file: fn(p, max_b) {
      let r = (dep_base.read_file)(p, max_b)
      match r {
        Ok(s) => dep_read_bytes.val += s.length().to_int64()
        Err(_) => ()
      }
      r
    },
    list_dir: dep_base.list_dir,
    path_kind: dep_base.path_kind,
  }
  let dep_srv = @lsp.LspServer::new(fs=dep_fs, root_uri="file:///depbig")
  init_server(dep_srv, root_uri="file:///depbig")
  let dep_app_uri = "file:///depbig/app/main.cue"
  let _ = did_open(dep_srv, dep_app_uri, 1, dep_app_src)
  dep_read_bytes.val = 0L
  let dep_resp = parse_json_ok(
    dep_srv.handle_json(
      make_req(
        15,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(dep_app_uri))])),
          ("position", lsp_pos(25, 1)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  assert_eq(
    dep_resp.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
  // Full request (analyze_document + build_dep_parsed_units + scan) strictly bounded to <= 16 MiB + 1 file
  assert_true(dep_read_bytes.val <= 17L * 1024L * 1024L)
}

///|
test "lsp redteam: Batch 1A doc-comment indexing equivalence and dense file linear behavior" {
  let src =
    #|package docs
    #|
    #|// Line one
    #|// Line two
    #|top: 1 // trailing comment not standalone
    #|
    #|// Separated by blank line
    #|
    #|// Attached to nested
    #|outer: {
    #|	// Inner field doc
    #|	inner: 2
    #|	// Let binding doc
    #|	let helper = 3
    #|	use: helper
    #|}
  let srv = @lsp.LspServer::new()
  init_server(srv)
  let uri = "file:///docs.cue"
  let _ = did_open(srv, uri, 1, src)
  let hover_at = fn(line : Int32, ch : Int32) -> String raise Error {
    let r = parse_json_ok(
      srv.handle_json(
        make_req(
          20,
          "textDocument/hover",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            ("position", lsp_pos(line, ch)),
          ]),
        ),
      )[0],
    )
    r
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  }
  let h_top = hover_at(4, 1)
  assert_true(h_top.contains("Line one\nLine two"))
  assert_false(h_top.contains("trailing comment"))
  let h_outer = hover_at(9, 1)
  assert_true(h_outer.contains("Attached to nested"))
  assert_false(h_outer.contains("Separated by blank line"))
  let h_inner = hover_at(11, 2)
  assert_true(h_inner.contains("Inner field doc"))
  let h_let = hover_at(14, 7)
  assert_true(h_let.contains("Let binding doc"))

  // Multi-file same-package same-line-number isolation (comments in file A do not bleed into file B)
  let mf_mem = @modsys.MemoryFs::from_files([
    ("/mf/cue.mod/module.cue", "module: \"example.com/mf\"\n"),
    ("/mf/p/a.cue", "package p\n// Alpha doc\nalpha: 1\n"),
    ("/mf/p/b.cue", "package p\n// Beta doc\nbeta: 2\n"),
  ])
  let mf_srv = @lsp.LspServer::new(
    fs=mf_mem.to_module_fs(),
    root_uri="file:///mf",
  )
  init_server(mf_srv, root_uri="file:///mf")
  let _ = did_open(
    mf_srv, "file:///mf/p/a.cue", 1, "package p\n// Alpha doc\nalpha: 1\n",
  )
  let _ = did_open(
    mf_srv, "file:///mf/p/b.cue", 1, "package p\n// Beta doc\nbeta: 2\n",
  )
  let ha = parse_json_ok(
      mf_srv.handle_json(
        make_req(
          22,
          "textDocument/hover",
          @lsp.JsonValue::obj([
            (
              "textDocument",
              @lsp.JsonValue::obj([("uri", JString("file:///mf/p/a.cue"))]),
            ),
            ("position", lsp_pos(2, 1)),
          ]),
        ),
      )[0],
    )
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  let hb = parse_json_ok(
      mf_srv.handle_json(
        make_req(
          23,
          "textDocument/hover",
          @lsp.JsonValue::obj([
            (
              "textDocument",
              @lsp.JsonValue::obj([("uri", JString("file:///mf/p/b.cue"))]),
            ),
            ("position", lsp_pos(2, 1)),
          ]),
        ),
      )[0],
    )
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  assert_true(ha.contains("Alpha doc"))
  assert_false(ha.contains("Beta doc"))
  assert_true(hb.contains("Beta doc"))
  assert_false(hb.contains("Alpha doc"))

  // Dense file: 1500 standalone comments + 1500 fields (would be 2.25M scans under O(N^2))
  let dense = StringBuilder()
  dense.write_string("package dense\n")
  for i in 0..<1500 {
    dense.write_string("// doc_\{i}\nf_\{i}: \{i}\n")
  }
  let dense_uri = "file:///dense.cue"
  let _ = did_open(srv, dense_uri, 1, dense.to_string())
  let h_last = parse_json_ok(
    srv.handle_json(
      make_req(
        21,
        "textDocument/hover",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(dense_uri))])),
          ("position", lsp_pos(3000, 1)),
        ]),
      ),
    )[0],
  )
  let last_md = h_last
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  assert_true(last_md.contains("doc_1499"))
}

///|
test "lsp redteam: Batch 1B workspace scan stop-on-overflow, dense-AST rejection, long And-chain rename, and nested And preservation" {
  // 1. 30-file >16 MiB workspace: rename rejects -32803 AND backing FS spy proves <= 17 reads!
  {
    let chunk = "// " + rt_repeat_str("a", 1048560) + "\npackage app\n"
    let files : Array[(String, String)] = [
      ("/ws/cue.mod/module.cue", "module: \"example.com/rt1b\"\n"),
      ("/ws/app/a.cue", "package app\n#Svc: { port: int }\n"),
    ]
    for i in 0..<30 {
      let tag = if i < 10 { "0\{i}" } else { "\{i}" }
      files.push(("/ws/app/f_\{tag}.cue", chunk))
    }
    let mem = @modsys.MemoryFs::from_files(files)
    let base_fs = mem.to_module_fs()
    let app_reads : Ref[Int32] = { val: 0, }
    let spy_fs : @modsys.ModuleFs = {
      read_file: fn(p, lim) {
        if p.has_prefix("/ws/app/") {
          app_reads.val += 1
        }
        (base_fs.read_file)(p, lim)
      },
      list_dir: base_fs.list_dir,
      path_kind: base_fs.path_kind,
    }
    let srv = @lsp.LspServer::new(fs=spy_fs, root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let _ = did_open(
      srv, "file:///ws/app/a.cue", 1, "package app\n#Svc: { port: int }\n",
    )
    rt_assert_rename_rejected(
      rt_rename(srv, "file:///ws/app/a.cue", 1, 0, "#Service"),
      "workspace scan truncated",
    )
    assert_true(app_reads.val <= 17)
  }

  // 2. Long 120-term `&` chain: unrelated `port` renames cleanly, while unified `shared`
  //    across s0 and s119 is STILL rejected fail-closed!
  {
    let buf = StringBuilder()
    buf.write_string("package app\nport: 8080\ns0: { shared: 1, u0: 0 }\n")
    for i in 1..<119 {
      buf.write_string("s\{i}: { u\{i}: \{i} }\n")
    }
    buf.write_string("s119: { shared: 1, u119: 119 }\nmerged: s0")
    for i in 1..<120 {
      buf.write_string(" & s\{i}")
    }
    buf.write_char('\n')
    let src = buf.to_string()
    let srv = @lsp.LspServer::new(root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/chain.cue"
    let _ = did_open(srv, uri, 1, src)
    // Unrelated `port` (line 1, col 0) renames cleanly
    let ok_res = rt_rename(srv, uri, 1, 0, "listen_port")
    assert_true(ok_res.get("result") is Some(_))
    // Unified `shared` inside s0 (line 2, col 6) is STILL rejected!
    rt_assert_rename_rejected(
      rt_rename(srv, uri, 2, 6, "common"),
      "unified across multiple declarations",
    )
  }

  // 3. Nested `&` inside Struct RHS, List element, and Alias scope still rejects unsafe field rename
  {
    let nested_src =
      #|package app
      #|a: { p1: int }
      #|b: { p1: int }
      #|c: { p2: int }
      #|d: { p2: int }
      #|e: { p3: int }
      #|f: { p3: int }
      #|outer_struct: c & { inner: a & b }
      #|outer_list: [c & d] & [{ p2: int }]
      #|outer_alias: a & (X=(e & f))
      #|
    let srv = @lsp.LspServer::new(root_uri="file:///ws")
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/nested.cue"
    let _ = did_open(srv, uri, 1, nested_src)
    rt_assert_rename_rejected(
      rt_rename(srv, uri, 1, 5, "q1"),
      "unified across multiple declarations",
    )
    rt_assert_rename_rejected(
      rt_rename(srv, uri, 3, 5, "q2"),
      "unified across multiple declarations",
    )
    rt_assert_rename_rejected(
      rt_rename(srv, uri, 5, 5, "q3"),
      "unified across multiple declarations",
    )
  }

  // 4. Dense AST workspace exceeding custom max_ast_nodes rejects rename fail-closed (-32803)
  let tiny_ast : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 80,
  }
  let dense = StringBuilder()
  dense.write_string("package app\nport: 80\n")
  for i in 0..<40 {
    dense.write_string("d\{i}: \{i}\n")
  }
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/denseast\"\n"),
    ("/ws/app/a.cue", "package app\nport: 80\n"),
    ("/ws/app/b.cue", dense.to_string()),
  ])
  let srv = @lsp.LspServer::new(
    fs=mem.to_module_fs(),
    root_uri="file:///ws",
    limits=tiny_ast,
  )
  init_server(srv, root_uri="file:///ws")
  let _ = did_open(srv, "file:///ws/app/a.cue", 1, "package app\nport: 80\n")
  rt_assert_rename_rejected(
    rt_rename(srv, "file:///ws/app/a.cue", 1, 0, "listen"),
    "incomplete workspace",
  )

  // 5. B3: Malformed module.cue syntax error (`module: {`) fails closed via LspServer
  //    (prepareRename -> null, rename -> -32803).
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: {\n"),
    ("/ws/app/a.cue", "package app\n#Svc: { port: int }\n"),
  ])
  let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv, root_uri="file:///ws")
  let a_uri = "file:///ws/app/a.cue"
  let _ = did_open(srv, a_uri, 1, "package app\n#Svc: { port: int }\n")
  let prep = parse_json_ok(
    srv.handle_json(
      make_req(
        101,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(a_uri))])),
          ("position", lsp_pos(1, 0)),
        ]),
      ),
    )[0],
  )
  assert_eq(prep.get("result"), Some(JNull))
  rt_assert_rename_rejected(
    rt_rename(srv, a_uri, 1, 0, "#Service"),
    "incomplete workspace",
  )
}

///|
test "lsp redteam v0.3.4 Batch 1C: didSave non-open ignore and bounded formatting/codeAction" {
  // 1. didSave on non-open URI with valid text, oversized text, or non-string text is ignored
  {
    let small_limits : @eval.EvalLimits = {
      ..@eval.EvalLimits::default(),
      max_source_bytes: 64,
    }
    let srv = @lsp.LspServer::new(limits=small_limits)
    init_server(srv, root_uri="file:///ws")
    let open_uri = "file:///ws/open.cue"
    let ghost_uri = "file:///ws/ghost.cue"
    let _ = did_open(srv, open_uri, 1, "a: 1\n")
    for
      tv in [
        @lsp.JsonValue::JString("x: 1\n"),
        @lsp.JsonValue::JString(rt_repeat_str("x", 128)),
        @lsp.JsonValue::int(123),
      ] {
      let raw = srv.handle_json(
        make_notif(
          "textDocument/didSave",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(ghost_uri))])),
            ("text", tv),
          ]),
        ),
      )
      assert_true(raw.is_empty())
      assert_false(srv.should_exit())
      assert_eq(srv.open_document_uris(), [open_uri])
    }
  }

  // 2. didSave on open URI: valid text updates content, null/omitted text preserves doc, invalid text terminates
  {
    let srv = @lsp.LspServer::new()
    init_server(srv, root_uri="file:///ws")
    let uri = "file:///ws/a.cue"
    let _ = did_open(srv, uri, 3, "a: 1\n")
    let upd = srv.handle_json(
      make_notif(
        "textDocument/didSave",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("text", JString("a: 1 & \"bad\"\n")),
        ]),
      ),
    )
    assert_false(srv.should_exit())
    assert_true(!upd.is_empty() && upd[0].contains("publishDiagnostics"))
    let nul_res = srv.handle_json(
      make_notif(
        "textDocument/didSave",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("text", JNull),
        ]),
      ),
    )
    assert_false(srv.should_exit())
    assert_true(!nul_res.is_empty())
    let omit_res = srv.handle_json(
      make_notif(
        "textDocument/didSave",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )
    assert_false(srv.should_exit())
    assert_true(!omit_res.is_empty())
    let bad_type = srv.handle_json(
      make_notif(
        "textDocument/didSave",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("text", @lsp.JsonValue::int(42)),
        ]),
      ),
    )
    rt_assert_session_terminated(srv, bad_type, "'text' must be a string")
  }

  // 3. Bounded formatting & codeAction enforce limits.max_output_bytes
  let tight_out : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 4096,
    max_output_bytes: 20,
  }
  let srv = @lsp.LspServer::new(limits=tight_out)
  init_server(srv, root_uri="file:///ws")
  let uri = "file:///ws/fmt.cue"
  // Compact 22-byte source that expands to > 20 bytes when formatted
  let _ = did_open(srv, uri, 1, "a:1,b:2,c:3,d:4,e:5\n")
  let fmt_raw = srv.handle_json(
    make_req(
      70,
      "textDocument/formatting",
      @lsp.JsonValue::obj([
        ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
      ]),
    ),
  )
  let fmt_msg = parse_json_ok(fmt_raw[0])
  assert_eq(
    fmt_msg.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32803)),
  )
  assert_false(srv.should_exit())
  let ca_raw = srv.handle_json(
    make_req(
      71,
      "textDocument/codeAction",
      @lsp.JsonValue::obj([
        ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ("range", lsp_range(0, 0, 0, 1)),
        ("context", @lsp.JsonValue::obj([("diagnostics", JArray([]))])),
      ]),
    ),
  )
  assert_true(!ca_raw[0].contains("Format CUE document"))
  assert_false(srv.should_exit())
}
