///|
fn utf8_bytes(s : String) -> Bytes {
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
fn parse_json_ok(raw : String) -> @lsp.JsonValue raise {
  match @lsp.JsonValue::parse(raw) {
    Ok(v) => v
    Err(msg) => fail("expected valid JSON, got error: \{msg}\npayload: \{raw}")
  }
}

///|
fn make_req(
  id : Int32,
  method_name : String,
  params : @lsp.JsonValue,
) -> String {
  @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("id", @lsp.JsonValue::int(id)),
    ("method", JString(method_name)),
    ("params", params),
  ]).stringify()
}

///|
fn make_notif(method_name : String, params : @lsp.JsonValue) -> String {
  @lsp.JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("method", JString(method_name)),
    ("params", params),
  ]).stringify()
}

///|
fn init_server(server : @lsp.LspServer, root_uri? : String) -> Unit raise {
  let params = match root_uri {
    Some(u) => @lsp.JsonValue::obj([("rootUri", JString(u))])
    None => @lsp.JsonValue::obj([])
  }
  let resps = server.handle_json(make_req(1, "initialize", params))
  assert_eq(resps.length(), 1)
  let obj = parse_json_ok(resps[0])
  assert_true(obj.get("result") is Some(_))
  let _ = server.handle_json(make_notif("initialized", @lsp.JsonValue::obj([])))
}

///|
fn lsp_pos(line : Int32, character : Int32) -> @lsp.JsonValue {
  @lsp.JsonValue::obj([
    ("line", @lsp.JsonValue::int(line)),
    ("character", @lsp.JsonValue::int(character)),
  ])
}

///|
fn lsp_range(sl : Int32, sc : Int32, el : Int32, ec : Int32) -> @lsp.JsonValue {
  @lsp.JsonValue::obj([("start", lsp_pos(sl, sc)), ("end", lsp_pos(el, ec))])
}

///|
fn did_open(
  server : @lsp.LspServer,
  uri : String,
  version : Int32,
  text : String,
) -> Array[@lsp.JsonValue] raise {
  let raw = server.handle_json(
    make_notif(
      "textDocument/didOpen",
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("uri", JString(uri)),
            ("languageId", JString("cue")),
            ("version", @lsp.JsonValue::int(version)),
            ("text", JString(text)),
          ]),
        ),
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
fn find_diag_notification(
  notifs : Array[@lsp.JsonValue],
  uri : String,
) -> Array[@lsp.JsonValue]? {
  for n in notifs {
    if n.get("method") == Some(JString("textDocument/publishDiagnostics")) {
      match n.get("params") {
        Some(p) if p.get("uri") == Some(JString(uri)) =>
          match p.get("diagnostics") {
            Some(JArray(diags)) => return Some(diags)
            _ => ()
          }
        _ => ()
      }
    }
  }
  None
}

///|
test "position: UTF-16 emoji offsets, CRLF, clamping, and incremental edits" {
  // "a😀b\r\nc\n"
  // 'a' = 1 UTF-8, 1 UTF-16
  // '😀' (U+1F600) = 4 UTF-8, 2 UTF-16
  // 'b' = 1 UTF-8, 1 UTF-16
  // "\r\n" = 2 UTF-8, 2 UTF-16
  // 'c' = 1 UTF-8, 1 UTF-16
  let src = "a😀b\r\nc\n"
  let idx = @lsp.LineIndex::new(src)
  assert_eq(idx.line_count(), 3)
  assert_eq(idx.offset_to_position(0), { line: 0, character: 0, })
  assert_eq(idx.offset_to_position(1), { line: 0, character: 1, })
  // After emoji (1 + 4 = 5 UTF-8 bytes) -> UTF-16 character 3 (1 + 2)
  assert_eq(idx.offset_to_position(5), { line: 0, character: 3, })
  // 'b' end (6 bytes) -> character 4
  assert_eq(idx.offset_to_position(6), { line: 0, character: 4, })
  // Inside '\r' or '\n' clamps to character 4 on line 0
  assert_eq(idx.offset_to_position(7), { line: 0, character: 4, })
  // Line 1 'c' starts at byte 8
  assert_eq(idx.offset_to_position(8), { line: 1, character: 0, })
  // Out-of-range clamping never panics
  assert_eq(idx.offset_to_position(-10), { line: 0, character: 0, })
  assert_eq(idx.offset_to_position(9999), { line: 2, character: 0, })
  assert_eq(idx.position_to_offset({ line: 0, character: 3, }), 5)
  assert_eq(idx.position_to_offset({ line: 0, character: 99, }), 6)
  assert_eq(idx.position_to_offset({ line: -1, character: 0, }), 0)
  assert_eq(idx.position_to_offset({ line: 99, character: 0, }), 10)
  // Incremental edit replacing 'b' (char 3..4) after emoji with "🚀!"
  let edited = @lsp.apply_text_change(
    src,
    Some({ start: { line: 0, character: 3, }, end: { line: 0, character: 4, }, }),
    "🚀!",
  )
  assert_eq(edited, "a😀🚀!\r\nc\n")
  // Full replacement
  assert_eq(@lsp.apply_text_change(edited, None, "z: 1\n"), "z: 1\n")
  // AST Span -> LspRange with emoji before token on same line
  let cue_src = "msg: \"😀\", val: 42\n"
  let file = @syntax.parse_file(cue_src).unwrap()
  let cue_idx = @lsp.LineIndex::new(cue_src)
  match file.decls[1] {
    Field(labels, _, _, _) => {
      let r = cue_idx.span_to_range(labels[0].span)
      // `msg: "😀", ` has 11 UTF-16 code units before `val`
      assert_eq(r.start, { line: 0, character: 11, })
      assert_eq(r.end, { line: 0, character: 14, })
    }
    _ => fail("expected second field decl")
  }
}

///|
test "position: URI and path conversion across Windows, POSIX, localhost, and virtual URIs" {
  assert_eq(@lsp.uri_to_path("file:///D:/a/b.cue"), "D:/a/b.cue")
  assert_eq(@lsp.uri_to_path("file:///d%3A/a%20b/c.cue"), "d:/a b/c.cue")
  assert_eq(@lsp.uri_to_path("file:///tmp/a.cue"), "/tmp/a.cue")
  assert_eq(@lsp.uri_to_path("file://localhost/tmp/a.cue"), "/tmp/a.cue")
  assert_eq(@lsp.uri_to_path("file://localhost/D:/a/b.cue"), "D:/a/b.cue")
  assert_eq(
    @lsp.uri_to_path("inmemory:///workspace/app.cue"),
    "inmemory:///workspace/app.cue",
  )
  assert_eq(@lsp.path_to_uri("D:\\a\\b.cue"), "file:///D:/a/b.cue")
  assert_eq(@lsp.path_to_uri("/tmp/a b.cue"), "file:///tmp/a%20b.cue")
  assert_eq(
    @lsp.path_to_uri("inmemory:///workspace/app.cue"),
    "inmemory:///workspace/app.cue",
  )
}

///|
test "jsonrpc: FrameReader 1-byte chunks, split UTF-8, and error cases" {
  let payload = "{\"msg\":\"😀\"}"
  let frame = @lsp.encode_frame(payload)
  let reader = @lsp.FrameReader::new()
  assert_false(reader.has_pending())
  let collected : Array[String] = []
  for i in 0..<frame.length() {
    let single = Bytes::from_array([frame[i]])
    let out = reader.push_bytes(single).unwrap()
    for p in out {
      collected.push(p)
    }
    if i + 1 < frame.length() {
      assert_true(reader.has_pending())
    }
  }
  assert_false(reader.has_pending())
  assert_eq(collected, [payload])
  // Case-insensitive header + extra header + multiple frames in one push
  let f2 = utf8_bytes(
    "Content-Type: application/vscode-jsonrpc; charset=utf-8\r\ncontent-length: 2\r\n\r\n{}Content-Length: 2\r\n\r\n[]",
  )
  assert_eq(@lsp.FrameReader::new().push_bytes(f2), Ok(["{}", "[]"]))
  // Missing Content-Length
  let r_missing = @lsp.FrameReader::new().push_bytes(
    utf8_bytes("X-Foo: bar\r\n\r\n"),
  )
  assert_eq(r_missing, Err(@lsp.LspTransportError::MissingContentLength))
  // Header too large
  let r_hdr = @lsp.FrameReader::new(max_header_bytes=16).push_bytes(
    utf8_bytes("Content-Length: 12345678901234567890\r\n\r\n"),
  )
  assert_true(r_hdr is Err(@lsp.LspTransportError::HeaderTooLarge(_)))
  // Negative / non-digit / overflow / conflicting Content-Length
  assert_true(
    @lsp.FrameReader::new().push_bytes(utf8_bytes("Content-Length: -1\r\n\r\n"))
    is Err(@lsp.LspTransportError::InvalidHeader(_)),
  )
  assert_true(
    @lsp.FrameReader::new().push_bytes(
      utf8_bytes("Content-Length: abc\r\n\r\n"),
    )
    is Err(@lsp.LspTransportError::InvalidHeader(_)),
  )
  assert_true(
    @lsp.FrameReader::new().push_bytes(
      utf8_bytes("Content-Length: 99999999999999999999\r\n\r\n"),
    )
    is Err(@lsp.LspTransportError::InvalidHeader(_)),
  )
  assert_true(
    @lsp.FrameReader::new().push_bytes(
      utf8_bytes("Content-Length: 2\r\nContent-Length: 3\r\n\r\n{}"),
    )
    is Err(@lsp.LspTransportError::InvalidHeader(_)),
  )
  // FrameTooLarge
  assert_eq(
    @lsp.FrameReader::new(max_frame_bytes=10).push_bytes(
      utf8_bytes("Content-Length: 11\r\n\r\n"),
    ),
    Err(@lsp.LspTransportError::FrameTooLarge(11, 10)),
  )
  // Invalid UTF-8 payload
  let bad_utf8 : Array[Byte] = []
  let hdr = utf8_bytes("Content-Length: 2\r\n\r\n")
  for i in 0..<hdr.length() {
    bad_utf8.push(hdr[i])
  }
  bad_utf8.push((0xFF).to_byte())
  bad_utf8.push((0xFE).to_byte())
  assert_true(
    @lsp.FrameReader::new().push_bytes(Bytes::from_array(bad_utf8))
    is Err(@lsp.LspTransportError::InvalidUtf8(_)),
  )
}

///|
test "jsonrpc: strict RFC 8259 JSON parser, surrogates, depth limit, and escaping" {
  // Surrogate pair unescaping and round-trip escaping
  let parsed = @lsp.JsonValue::parse("{\"emoji\":\"\\uD83D\\uDE00\\n\\t\\\"\"}").unwrap()
  assert_eq(parsed.get("emoji"), Some(JString("😀\n\t\"")))
  let roundtrip = @lsp.JsonValue::parse(parsed.stringify()).unwrap()
  assert_eq(roundtrip, parsed)
  // Unpaired surrogates & invalid escapes rejected
  assert_true(@lsp.JsonValue::parse("\"\\uD83D\"") is Err(_))
  assert_true(@lsp.JsonValue::parse("\"\\uDE00\"") is Err(_))
  assert_true(@lsp.JsonValue::parse("\"\\x41\"") is Err(_))
  assert_true(@lsp.JsonValue::parse("[1,]") is Err(_))
  assert_true(@lsp.JsonValue::parse("01") is Err(_))
  assert_true(@lsp.JsonValue::parse("1.") is Err(_))
  assert_true(@lsp.JsonValue::parse("1 2") is Err(_))
  // Nesting depth == 64 succeeds, 65 fails
  let open64 = StringBuilder()
  let close64 = StringBuilder()
  for _ in 0..<64 {
    open64.write_char('[')
    close64.write_char(']')
  }
  let ok64 = open64.to_string() + close64.to_string()
  assert_true(@lsp.JsonValue::parse(ok64) is Ok(_))
  let fail65 = "[" + ok64 + "]"
  assert_true(@lsp.JsonValue::parse(fail65) is Err(_))
}

///|
test "server: JSON-RPC lifecycle, error codes, and byte framing round-trip" {
  let s1 = @lsp.LspServer::new()
  // Request before initialize -> -32002
  let pre_init = parse_json_ok(
    s1.handle_json(make_req(1, "textDocument/hover", @lsp.JsonValue::obj([])))[0],
  )
  assert_eq(
    pre_init.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32002)),
  )
  // Parse error -> -32700
  let parse_err = parse_json_ok(s1.handle_json("{bad")[0])
  assert_eq(
    parse_err.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32700)),
  )
  // Invalid Request -> -32600
  let inv_req = parse_json_ok(s1.handle_json("{\"id\":1}")[0])
  assert_eq(
    inv_req.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32600)),
  )
  // Exit without shutdown -> exit_code 1
  assert_false(s1.should_exit())
  let _ = s1.handle_json(make_notif("exit", @lsp.JsonValue::obj([])))
  assert_true(s1.should_exit())
  assert_eq(s1.exit_code(), 1)
  // Proper lifecycle via feed_bytes
  let s2 = @lsp.LspServer::new()
  let init_frame = @lsp.encode_frame(
    make_req(1, "initialize", @lsp.JsonValue::obj([])),
  )
  let out_frames = s2.feed_bytes(init_frame).unwrap()
  assert_eq(out_frames.length(), 1)
  // Unknown notification produces no output; unknown request -> -32601
  assert_eq(s2.handle_json(make_notif("$/setTrace", @lsp.JsonValue::obj([]))), [])
  let meth_nf = parse_json_ok(
    s2.handle_json(make_req(2, "workspace/unknown", @lsp.JsonValue::obj([])))[0],
  )
  assert_eq(
    meth_nf.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32601)),
  )
  // Invalid params -> -32602
  let inv_params = parse_json_ok(
    s2.handle_json(make_req(3, "textDocument/hover", @lsp.JsonValue::obj([])))[0],
  )
  assert_eq(
    inv_params.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32602)),
  )
  // Shutdown then post-shutdown request -> -32600, then exit -> 0
  let shut_resp = parse_json_ok(
    s2.handle_json(make_req(4, "shutdown", @lsp.JsonValue::obj([])))[0],
  )
  assert_eq(shut_resp.get("result"), Some(JNull))
  let post_shut = parse_json_ok(
    s2.handle_json(
      make_req(5, "textDocument/formatting", @lsp.JsonValue::obj([])),
    )[0],
  )
  assert_eq(
    post_shut.get("error").unwrap().get("code"),
    Some(@lsp.JsonValue::int(-32600)),
  )
  let _ = s2.handle_json(make_notif("exit", @lsp.JsonValue::obj([])))
  assert_true(s2.should_exit())
  assert_eq(s2.exit_code(), 0)
}

///|
test "capabilities: publishDiagnostics, incremental didChange, sibling re-publish, didClose, and overlay symlink guard" {
  let fs = @modsys.MemoryFs::new()
  fs.add_file("/ws/schema.cue", "package app\n#Cfg: { port: int }\n")
  fs.add_symlink("/ws/evil")
  let server = @lsp.LspServer::new(fs=fs.to_module_fs(), root_uri="file:///ws")
  init_server(server, root_uri="file:///ws")
  let uri_a = "file:///ws/schema.cue"
  let uri_b = "file:///ws/data.cue"
  let diags_a = did_open(server, uri_a, 1, "package app\n#Cfg: { port: int }\n")
  assert_eq(find_diag_notification(diags_a, uri_a), Some([]))
  // Open data.cue with conflict against #Cfg
  let diags_b = did_open(
    server, uri_b, 1, "package app\ncfg: #Cfg & { port: \"bad\" }\n",
  )
  let b_list = find_diag_notification(diags_b, uri_b).unwrap()
  assert_true(!b_list.is_empty())
  assert_eq(server.open_document_uris(), [uri_a, uri_b])
  // Unsaved overlay edit on schema.cue relaxes port to int | string -> re-publishes data.cue clean!
  let chg_raw = server.handle_json(
    make_notif(
      "textDocument/didChange",
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("uri", JString(uri_a)),
            ("version", @lsp.JsonValue::int(2)),
          ]),
        ),
        (
          "contentChanges",
          JArray([
            @lsp.JsonValue::obj([
              ("range", lsp_range(1, 14, 1, 17)),
              ("text", JString("int | string")),
            ]),
          ]),
        ),
      ]),
    ),
  )
  let chg_notifs : Array[@lsp.JsonValue] = []
  for r in chg_raw {
    chg_notifs.push(parse_json_ok(r))
  }
  assert_eq(find_diag_notification(chg_notifs, uri_b), Some([]))
  // Symlink guard preserved in overlay FS
  let overlay = @lsp.build_overlay_fs([], Some(fs.to_module_fs()))
  assert_eq(
    (overlay.path_kind)("/ws/evil"),
    Ok(@modsys.FsPathKind::SymlinkOrSpecial),
  )
  // Close data.cue clears diagnostics
  let close_raw = server.handle_json(
    make_notif(
      "textDocument/didClose",
      @lsp.JsonValue::obj([
        ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_b))])),
      ]),
    ),
  )
  let close_notifs : Array[@lsp.JsonValue] = []
  for r in close_raw {
    close_notifs.push(parse_json_ok(r))
  }
  assert_eq(find_diag_notification(close_notifs, uri_b), Some([]))
  assert_eq(server.open_document_uris(), [uri_a])
}

///|
test "capabilities: hover, documentSymbol, formatting, and codeAction (Trim redundant fields)" {
  let server = @lsp.LspServer::new()
  init_server(server)
  let uri = "inmemory:///service.cue"
  let src =
    #|// Server configuration
    #|#Server: {
    #|	host: string
    #|	// Listening TCP port
    #|	port: int | *8080
    #|	tls: {
    #|		enabled: bool | *false
    #|	}
    #|}
    #|api: #Server & {
    #|	host: "api.internal"
    #|	port: 8080
    #|	tls: {
    #|		enabled: false
    #|	}
    #|}
  let _ = did_open(server, uri, 1, src)
  // 1. Hover on `port` in `#Server` (line 4, col 2) -> value + default + doc comment
  let hover_resp = parse_json_ok(
    server.handle_json(
      make_req(
        2,
        "textDocument/hover",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", lsp_pos(4, 2)),
        ]),
      ),
    )[0],
  )
  let hover_md = hover_resp
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  assert_true(hover_md.contains("Listening TCP port"))
  assert_true(hover_md.contains("8080"))
  // 2. documentSymbol tree and selectionRange strictly inside range
  let sym_resp = parse_json_ok(
    server.handle_json(
      make_req(
        3,
        "textDocument/documentSymbol",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )[0],
  )
  let syms = sym_resp.get("result").unwrap().as_array().unwrap()
  assert_eq(syms.length(), 2)
  assert_eq(syms[0].get("name"), Some(JString("#Server")))
  let server_children = syms[0].get("children").unwrap().as_array().unwrap()
  assert_eq(server_children.length(), 3)
  let outer_r = syms[0].get("range").unwrap()
  let sel_r = syms[0].get("selectionRange").unwrap()
  assert_true(
    outer_r.get("start").unwrap().get("line").unwrap().as_int32().unwrap() <=
    sel_r.get("start").unwrap().get("line").unwrap().as_int32().unwrap(),
  )
  // 3. codeAction offers Trim redundant fields (and Format if unformatted)
  let ca_resp = parse_json_ok(
    server.handle_json(
      make_req(
        4,
        "textDocument/codeAction",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(0, 0, 15, 0)),
          ("context", @lsp.JsonValue::obj([("diagnostics", JArray([]))])),
        ]),
      ),
    )[0],
  )
  let actions = ca_resp.get("result").unwrap().as_array().unwrap()
  let mut trimmed_text : String? = None
  for act in actions {
    if act.get("title") == Some(JString("Trim redundant fields")) {
      let edits = act
        .get("edit")
        .unwrap()
        .get("changes")
        .unwrap()
        .get(uri)
        .unwrap()
        .as_array()
        .unwrap()
      trimmed_text = edits[0].get("newText").unwrap().as_string()
    }
  }
  assert_true(trimmed_text is Some(_))
  let t_src = trimmed_text.unwrap()
  assert_false(t_src.contains("port: 8080"))
  assert_false(t_src.contains("enabled: false"))
  assert_true(t_src.contains("api.internal"))
  // 4. formatting on unformatted CUE produces edit; on already-formatted produces []
  let unfmt_uri = "inmemory:///unfmt.cue"
  let _ = did_open(server, unfmt_uri, 1, "a:   1\nb:2\n")
  let fmt_resp = parse_json_ok(
    server.handle_json(
      make_req(
        5,
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(unfmt_uri))])),
          (
            "options",
            @lsp.JsonValue::obj([
              ("tabSize", @lsp.JsonValue::int(4)),
              ("insertSpaces", JBool(false)),
            ]),
          ),
        ]),
      ),
    )[0],
  )
  let fmt_edits = fmt_resp.get("result").unwrap().as_array().unwrap()
  assert_eq(fmt_edits.length(), 1)
  let clean_fmt = fmt_edits[0].get("newText").unwrap().as_string().unwrap()
  let _ = did_open(server, unfmt_uri, 2, clean_fmt)
  let fmt_resp2 = parse_json_ok(
    server.handle_json(
      make_req(
        6,
        "textDocument/formatting",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(unfmt_uri))])),
          ("options", @lsp.JsonValue::obj([])),
        ]),
      ),
    )[0],
  )
  assert_eq(fmt_resp2.get("result"), Some(JArray([])))
}

///|
test "capabilities: cross-package cue.mod definition, references, hover, and completion" {
  let fs = @modsys.MemoryFs::new()
  fs.add_file("/mod/cue.mod/module.cue", "module: \"example.com/demo\"\n")
  fs.add_file(
    "/mod/schema/schema.cue", "package schema\n\n// Canonical service contract\n#Service: {\n\tname!: string\n\tport?: int | *8080\n}\n",
  )
  fs.add_file(
    "/mod/app/main.cue", "package app\n\nimport (\n\t\"strings\"\n\t\"example.com/demo/schema\"\n)\n\nsvc: schema.#Service & {\n\t\n}\ncheck: strings.HasPrefix(\"api-v1\", \"api-\")\n",
  )
  let server = @lsp.LspServer::new(fs=fs.to_module_fs(), root_uri="file:///mod")
  init_server(server, root_uri="file:///mod")
  let schema_uri = "file:///mod/schema/schema.cue"
  let main_uri = "file:///mod/app/main.cue"
  let main_src = "package app\n\nimport (\n\t\"strings\"\n\t\"example.com/demo/schema\"\n)\n\nsvc: schema.#Service & {\n\t\n}\ncheck: strings.HasPrefix(\"api-v1\", \"api-\")\n"
  let _ = did_open(server, main_uri, 1, main_src)
  // 1. Definition on `schema.#Service` (line 7, char 14 -> inside `#Service`)
  let def_resp = parse_json_ok(
    server.handle_json(
      make_req(
        2,
        "textDocument/definition",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(main_uri))])),
          ("position", lsp_pos(7, 14)),
        ]),
      ),
    )[0],
  )
  let defs = def_resp.get("result").unwrap().as_array().unwrap()
  assert_eq(defs.length(), 1)
  assert_eq(defs[0].get("uri"), Some(JString(schema_uri)))
  assert_eq(
    defs[0].get("range").unwrap().get("start").unwrap().get("line"),
    Some(@lsp.JsonValue::int(3)),
  )
  // 2. Cross-package hover on `schema.#Service`
  let hov_resp = parse_json_ok(
    server.handle_json(
      make_req(
        3,
        "textDocument/hover",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(main_uri))])),
          ("position", lsp_pos(7, 14)),
        ]),
      ),
    )[0],
  )
  let hov_md = hov_resp
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  assert_true(hov_md.contains("Canonical service contract"))
  // 3. References on `#Service` in schema.cue (open it and query references)
  let _ = did_open(
    server, schema_uri, 1, "package schema\n\n// Canonical service contract\n#Service: {\n\tname!: string\n\tport?: int | *8080\n}\n",
  )
  let refs_incl = parse_json_ok(
    server.handle_json(
      make_req(
        4,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(schema_uri))])),
          ("position", lsp_pos(3, 2)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(true))]),
          ),
        ]),
      ),
    )[0],
  )
  let refs_excl = parse_json_ok(
    server.handle_json(
      make_req(
        5,
        "textDocument/references",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(schema_uri))])),
          ("position", lsp_pos(3, 2)),
          (
            "context",
            @lsp.JsonValue::obj([("includeDeclaration", JBool(false))]),
          ),
        ]),
      ),
    )[0],
  )
  let incl_arr = refs_incl.get("result").unwrap().as_array().unwrap()
  let excl_arr = refs_excl.get("result").unwrap().as_array().unwrap()
  assert_eq(incl_arr.length(), 2)
  assert_eq(excl_arr.length(), 1)
  assert_eq(excl_arr[0].get("uri"), Some(JString(main_uri)))
  // 4. Completion inside `svc: schema.#Service & {\n\t\n}` (line 8, char 1) -> unfilled `name` (!) & `port` (?)
  let comp_schema = parse_json_ok(
    server.handle_json(
      make_req(
        6,
        "textDocument/completion",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(main_uri))])),
          ("position", lsp_pos(8, 1)),
        ]),
      ),
    )[0],
  )
  let schema_items = comp_schema
    .get("result")
    .unwrap()
    .get("items")
    .unwrap()
    .as_array()
    .unwrap()
  let mut saw_name_req = false
  let mut saw_port_opt = false
  for item in schema_items {
    let lbl = item.get("label").unwrap().as_string().unwrap()
    let det = item.get("detail").unwrap().as_string().unwrap()
    if lbl == "name" && det.contains("!") {
      saw_name_req = true
    }
    if lbl == "port" && det.contains("?") {
      saw_port_opt = true
    }
  }
  assert_true(saw_name_req)
  assert_true(saw_port_opt)
  // 5. Stdlib completion `strings.` and user package completion `schema.`
  let comp_uri = "file:///mod/app/comp.cue"
  let _ = did_open(
    server, comp_uri, 1, "package app\n\nimport (\n\t\"strings\"\n\t\"example.com/demo/schema\"\n)\n\na: strings.\nb: schema.\n",
  )
  let comp_std = parse_json_ok(
    server.handle_json(
      make_req(
        7,
        "textDocument/completion",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(comp_uri))])),
          ("position", lsp_pos(7, 11)),
        ]),
      ),
    )[0],
  )
  let std_items = comp_std
    .get("result")
    .unwrap()
    .get("items")
    .unwrap()
    .as_array()
    .unwrap()
  assert_eq(std_items.length(), 34) // exact 34 strings symbols
  let mut has_prefix = false
  for item in std_items {
    if item.get("label") == Some(JString("HasPrefix")) {
      has_prefix = true
    }
  }
  assert_true(has_prefix)
  let comp_pkg = parse_json_ok(
    server.handle_json(
      make_req(
        8,
        "textDocument/completion",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(comp_uri))])),
          ("position", lsp_pos(8, 10)),
        ]),
      ),
    )[0],
  )
  let pkg_items = comp_pkg
    .get("result")
    .unwrap()
    .get("items")
    .unwrap()
    .as_array()
    .unwrap()
  let mut has_service = false
  for item in pkg_items {
    if item.get("label") == Some(JString("#Service")) {
      has_service = true
    }
  }
  assert_true(has_service)
}

///|
test "lsp server utf16 conflict diagnostic path span" {
  let server = @lsp.LspServer::new()
  init_server(server)
  let uri = "file:///utf16_conflict.cue"
  let notifs = did_open(
    server, uri, 1, "// Rocket conflict\n#Tag: \"🚀\", bad: 1 & 2\n",
  )
  let diags = find_diag_notification(notifs, uri).unwrap()
  assert_eq(diags.length(), 1)
  let r = diags[0].get("range").unwrap()
  let start = r.get("start").unwrap()
  assert_eq(start.get("line").unwrap().as_int32(), Some(1))
  assert_eq(start.get("character").unwrap().as_int32(), Some(12))
}

///|
test "lsp server inlay hints capability, range filtering, and validation" {
  let server = @lsp.LspServer::new()
  let init_resp = parse_json_ok(
    server.handle_json(make_req(1, "initialize", @lsp.JsonValue::obj([])))[0],
  )
  let caps = init_resp.get("result").unwrap().get("capabilities").unwrap()
  assert_eq(caps.get("inlayHintProvider"), Some(JBool(true)))
  let _ = server.handle_json(make_notif("initialized", @lsp.JsonValue::obj([])))
  let uri = "file:///inlay_demo.cue"
  let src = "package demo\n\nbase: 8000\n#Cfg: { port: int, host: *\"localhost\" | string }\nsvc: {\n\tport: base + 80\n\tretry: *3 | int\n\tplain: \"raw\"\n}\n"
  let _ = did_open(server, uri, 1, src)
  let full = parse_json_ok(
    server.handle_json(
      make_req(
        2,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(0, 0, 20, 0)),
        ]),
      ),
    )[0],
  )
  let hints = full.get("result").unwrap().as_array().unwrap()
  let labels : Array[String] = []
  let lines : Array[Int32] = []
  for h in hints {
    labels.push(h.get("label").unwrap().as_string().unwrap())
    lines.push(
      h.get("position").unwrap().get("line").unwrap().as_int32().unwrap(),
    )
    assert_eq(h.get("kind").unwrap().as_int32(), Some(1))
    assert_eq(h.get("paddingLeft"), Some(JBool(true)))
  }
  assert_eq(labels.length(), 2)
  assert_true(labels.contains(": 8080"))
  assert_true(labels.contains("= 3"))
  // Plain literal `plain: "raw"`, top-level `base: 8000`, and `#Cfg` def fields are omitted
  assert_true(!lines.contains(2))
  assert_true(!lines.contains(3))
  assert_true(!lines.contains(7))
  // Narrow range covering only line 6 (`retry`)
  let narrowed = parse_json_ok(
    server.handle_json(
      make_req(
        3,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(6, 0, 6, 30)),
        ]),
      ),
    )[0],
  )
  let narrow_hints = narrowed.get("result").unwrap().as_array().unwrap()
  assert_eq(narrow_hints.length(), 1)
  assert_eq(narrow_hints[0].get("label"), Some(JString("= 3")))
  // Missing/invalid range returns -32602
  let bad = parse_json_ok(
    server.handle_json(
      make_req(
        4,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )[0],
  )
  assert_eq(
    bad.get("error").unwrap().get("code").unwrap().as_int32(),
    Some(-32602),
  )
  // Range ending mid-label (before label end col 5 on line 5 `port:`) omits that hint
  let mid_label = parse_json_ok(
    server.handle_json(
      make_req(
        5,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(5, 0, 5, 3)),
        ]),
      ),
    )[0],
  )
  assert_eq(mid_label.get("result").unwrap().as_array().unwrap().length(), 0)
  // Right-exclusive end boundary & empty range: line 5 `port` has label_range.end at character 5
  let exact_end = parse_json_ok(
    server.handle_json(
      make_req(
        6,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(5, 0, 5, 5)),
        ]),
      ),
    )[0],
  )
  assert_eq(exact_end.get("result").unwrap().as_array().unwrap().length(), 0)
  let empty_rng = parse_json_ok(
    server.handle_json(
      make_req(
        7,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(5, 5, 5, 5)),
        ]),
      ),
    )[0],
  )
  assert_eq(empty_rng.get("result").unwrap().as_array().unwrap().length(), 0)
  let past_end = parse_json_ok(
    server.handle_json(
      make_req(
        8,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("range", lsp_range(5, 5, 5, 6)),
        ]),
      ),
    )[0],
  )
  assert_eq(past_end.get("result").unwrap().as_array().unwrap().length(), 1)
  // Large repeated list value hits bounded preview budget and safely omits hint without blowing up
  let huge_uri = "file:///inlay_huge.cue"
  let huge_src = "package demo\n\n_chunk: \"abcdefghijklmnopqrstuvwxyz012345\"\nhuge: [_chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk, _chunk]\nok: 1 + 2\n"
  let _ = did_open(server, huge_uri, 1, huge_src)
  let huge_resp = parse_json_ok(
    server.handle_json(
      make_req(
        9,
        "textDocument/inlayHint",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(huge_uri))])),
          ("range", lsp_range(0, 0, 10, 0)),
        ]),
      ),
    )[0],
  )
  let huge_hints = huge_resp.get("result").unwrap().as_array().unwrap()
  assert_eq(huge_hints.length(), 1)
  assert_eq(huge_hints[0].get("label"), Some(JString(": 3")))
}

///|
test "capabilities: Wave 10 stdlib hover and completion for crypto, uuid, html, and math/bits" {
  let server = @lsp.LspServer::new()
  init_server(server)
  let comp_uri = "inmemory:///wave10_comp.cue"
  let comp_src =
    #|package app
    #|
    #|import (
    #|	"crypto/md5"
    #|	"crypto/sha1"
    #|	"crypto/sha256"
    #|	"crypto/sha512"
    #|	"crypto/hmac"
    #|	"uuid"
    #|	"html"
    #|	"math/bits"
    #|)
    #|
    #|c_md5: md5.
    #|c_sha1: sha1.
    #|c_sha256: sha256.
    #|c_sha512: sha512.
    #|c_hmac: hmac.
    #|c_uuid: uuid.
    #|c_html: html.
    #|c_bits: bits.
  let hover_uri = "inmemory:///wave10_hover.cue"
  let hover_src =
    #|package app
    #|
    #|import (
    #|	"crypto/md5"
    #|	"crypto/sha1"
    #|	"crypto/sha256"
    #|	"crypto/sha512"
    #|	"crypto/hmac"
    #|	"uuid"
    #|	"html"
    #|	"math/bits"
    #|)
    #|
    #|h_sha256: sha256.Sum256("abc")
    #|h_uuid: uuid.Parse("6ba7b810-9dad-11d1-80b4-00c04fd430c8")
    #|h_html: html.Escape("<a>")
    #|h_bits: bits.Xor(12, 10)
    #|h_md5: md5.Sum("abc")
    #|h_sha1: sha1.Sum("abc")
    #|h_sha512: sha512.Sum512("abc")
    #|h_hmac: hmac.Sign("SHA256", "key", "msg")
  let _ = did_open(server, comp_uri, 1, comp_src)
  let _ = did_open(server, hover_uri, 1, hover_src)
  fn get_comp_labels(
    req_id : Int32,
    line : Int32,
    ch : Int32,
  ) -> Array[String] raise {
    let resp = parse_json_ok(
      server.handle_json(
        make_req(
          req_id,
          "textDocument/completion",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(comp_uri))])),
            ("position", lsp_pos(line, ch)),
          ]),
        ),
      )[0],
    )
    let items = resp
      .get("result")
      .unwrap()
      .get("items")
      .unwrap()
      .as_array()
      .unwrap()
    let labels : Array[String] = []
    for item in items {
      labels.push(item.get("label").unwrap().as_string().unwrap())
    }
    labels
  }
  fn get_hover_md(req_id : Int32, line : Int32, ch : Int32) -> String raise {
    let resp = parse_json_ok(
      server.handle_json(
        make_req(
          req_id,
          "textDocument/hover",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(hover_uri))])),
            ("position", lsp_pos(line, ch)),
          ]),
        ),
      )[0],
    )
    resp
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  }
  let md5_labels = get_comp_labels(2, 13, 11)
  assert_eq(md5_labels.length(), 3)
  assert_true(md5_labels.contains("Size"))
  assert_true(md5_labels.contains("BlockSize"))
  assert_true(md5_labels.contains("Sum"))
  let sha1_labels = get_comp_labels(3, 14, 13)
  assert_eq(sha1_labels.length(), 3)
  assert_true(sha1_labels.contains("Sum"))
  let sha256_labels = get_comp_labels(4, 15, 17)
  assert_eq(sha256_labels.length(), 5)
  assert_true(sha256_labels.contains("Size224"))
  assert_true(sha256_labels.contains("Sum256"))
  assert_true(sha256_labels.contains("Sum224"))
  let sha512_labels = get_comp_labels(5, 16, 17)
  assert_eq(sha512_labels.length(), 9)
  assert_true(sha512_labels.contains("BlockSize"))
  assert_true(sha512_labels.contains("Sum512_256"))
  let hmac_labels = get_comp_labels(6, 17, 13)
  assert_eq(hmac_labels.length(), 9)
  assert_true(hmac_labels.contains("Sign"))
  assert_true(hmac_labels.contains("SHA256"))
  let uuid_labels = get_comp_labels(7, 18, 13)
  assert_eq(uuid_labels.length(), 12)
  assert_true(uuid_labels.contains("Valid"))
  assert_true(uuid_labels.contains("Parse"))
  assert_true(uuid_labels.contains("ToString"))
  assert_true(uuid_labels.contains("FromInt"))
  assert_true(uuid_labels.contains("ns"))
  assert_true(uuid_labels.contains("variants"))
  let html_labels = get_comp_labels(8, 19, 13)
  assert_eq(html_labels, ["Escape", "Unescape"])
  let bits_labels = get_comp_labels(9, 20, 13)
  assert_eq(bits_labels.length(), 10)
  assert_true(bits_labels.contains("Xor"))
  assert_true(bits_labels.contains("Clear"))
  assert_true(bits_labels.contains("OnesCount"))
  assert_true(bits_labels.contains("Set"))
  assert_true(get_hover_md(10, 13, 18).contains("crypto/sha256.Sum256"))
  assert_true(get_hover_md(11, 14, 14).contains("uuid.Parse"))
  assert_true(get_hover_md(12, 15, 14).contains("html.Escape"))
  assert_true(get_hover_md(13, 16, 14).contains("math/bits.Xor"))
  assert_true(get_hover_md(14, 17, 12).contains("crypto/md5.Sum"))
  assert_true(get_hover_md(15, 18, 14).contains("crypto/sha1.Sum"))
  assert_true(get_hover_md(16, 19, 18).contains("crypto/sha512.Sum512"))
  assert_true(get_hover_md(17, 20, 14).contains("crypto/hmac.Sign"))
}

///|
test "capabilities: Wave 12 stdlib hover and completion across all 22 packages" {
  let server = @lsp.LspServer::new()
  init_server(server)
  let comp_uri = "inmemory:///wave11_comp.cue"
  let comp_src =
    #|package app
    #|
    #|import (
    #|	"strings"
    #|	"list"
    #|	"math"
    #|	"math/bits"
    #|	"regexp"
    #|	"encoding/json"
    #|	"encoding/yaml"
    #|	"encoding/base64"
    #|	"encoding/hex"
    #|	"net"
    #|	"time"
    #|	"strconv"
    #|	"path"
    #|	"crypto/hmac"
    #|	"uuid"
    #|)
    #|
    #|c_str: strings.
    #|c_list: list.
    #|c_math: math.
    #|c_bits: bits.
    #|c_re: regexp.
    #|c_json: json.
    #|c_yaml: yaml.
    #|c_b64: base64.
    #|c_hex: hex.
    #|c_net: net.
    #|c_time: time.
    #|c_sc: strconv.
    #|c_path: path.
    #|c_hmac: hmac.
    #|c_uuid: uuid.
    #|c_ns: uuid.ns.
    #|c_var: uuid.variants.
  let hover_uri = "inmemory:///wave11_hover.cue"
  let hover_src =
    #|package app
    #|
    #|import (
    #|	"strings"
    #|	"list"
    #|	"math"
    #|	"math/bits"
    #|	"regexp"
    #|	"encoding/json"
    #|	"encoding/yaml"
    #|	"encoding/hex"
    #|	"net"
    #|	"time"
    #|	"strconv"
    #|	"path"
    #|	"crypto/hmac"
    #|	"uuid"
    #|)
    #|
    #|h_str: strings.ByteAt("hi", 0)
    #|h_list: list.Range(0, 3, 1)
    #|h_math: math.Atan2(1, 1)
    #|h_bits: bits.OnesCount(7)
    #|h_re1: regexp.QuoteMeta("[a]")
    #|h_re2: regexp.FindAll("[0-9]+", "a1b2", -1)
    #|h_json: json.Compact("{\"a\": 1}")
    #|h_yaml: yaml.ValidatePartial("a: 1", {a: int})
    #|h_hex: hex.Dump('hi')
    #|h_net: net.JoinHostPort("127.0.0.1", "80")
    #|h_time: time.Unix(0, 0)
    #|h_sc: strconv.QuoteRune(97)
    #|h_path: path.Plan9
    #|h_hmac: hmac.SHA256
    #|h_uuid: uuid.ToString(uuid.ns.DNS)
    #|h_var: uuid.variants.RFC4122
    #|h_re3: regexp.FindSubmatch("a(b)", "ab")
    #|h_re4: regexp.FindAllSubmatch("a(b)", "ab", -1)
    #|h_re5: regexp.FindNamedSubmatch("(?P<g>a)", "a")
    #|h_re6: regexp.FindAllNamedSubmatch("(?P<g>a)", "a", -1)
    #|h_re7: regexp.ReplaceAll("a(b)", "ab", "$1")
  let _ = did_open(server, comp_uri, 1, comp_src)
  let _ = did_open(server, hover_uri, 1, hover_src)
  fn get_comp_labels(
    req_id : Int32,
    line : Int32,
    ch : Int32,
  ) -> Array[String] raise {
    let resp = parse_json_ok(
      server.handle_json(
        make_req(
          req_id,
          "textDocument/completion",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(comp_uri))])),
            ("position", lsp_pos(line, ch)),
          ]),
        ),
      )[0],
    )
    let items = resp
      .get("result")
      .unwrap()
      .get("items")
      .unwrap()
      .as_array()
      .unwrap()
    let labels : Array[String] = []
    for item in items {
      labels.push(item.get("label").unwrap().as_string().unwrap())
    }
    labels
  }
  fn get_hover_md(req_id : Int32, line : Int32, ch : Int32) -> String raise {
    let resp = parse_json_ok(
      server.handle_json(
        make_req(
          req_id,
          "textDocument/hover",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(hover_uri))])),
            ("position", lsp_pos(line, ch)),
          ]),
        ),
      )[0],
    )
    resp
    .get("result")
    .unwrap()
    .get("contents")
    .unwrap()
    .get("value")
    .unwrap()
    .as_string()
    .unwrap()
  }
  let str_labels = get_comp_labels(100, 20, 15)
  assert_eq(str_labels.length(), 34)
  assert_true(str_labels.contains("ByteAt"))
  assert_true(str_labels.contains("ToCamel"))
  assert_true(str_labels.contains("SliceRunes"))
  assert_true(str_labels.contains("Index"))
  let list_labels = get_comp_labels(101, 21, 13)
  assert_eq(list_labels.length(), 26)
  assert_true(list_labels.contains("Comparer"))
  assert_true(list_labels.contains("Drop"))
  assert_true(list_labels.contains("Range"))
  assert_true(list_labels.contains("SortStable"))
  assert_true(list_labels.contains("IsSortedStrings"))
  let math_labels = get_comp_labels(102, 22, 13)
  assert_eq(math_labels.length(), 76)
  assert_true(math_labels.contains("MaxExp"))
  assert_true(math_labels.contains("ToNearestEven"))
  assert_true(math_labels.contains("SqrtE"))
  assert_true(math_labels.contains("Atan2"))
  assert_true(math_labels.contains("Jacobi"))
  assert_true(math_labels.contains("Signbit"))
  let bits_labels = get_comp_labels(103, 23, 13)
  assert_eq(bits_labels.length(), 10)
  assert_true(bits_labels.contains("OnesCount"))
  // regexp must expose all 11 CUE v0.12.1 items (including the 5 capture-group functions)
  let re_labels = get_comp_labels(104, 24, 13)
  assert_eq(re_labels.length(), 11)
  assert_true(re_labels.contains("QuoteMeta"))
  assert_true(re_labels.contains("FindAll"))
  assert_true(re_labels.contains("ReplaceAllLiteral"))
  assert_true(re_labels.contains("FindSubmatch"))
  assert_true(re_labels.contains("FindAllSubmatch"))
  assert_true(re_labels.contains("FindNamedSubmatch"))
  assert_true(re_labels.contains("FindAllNamedSubmatch"))
  assert_true(re_labels.contains("ReplaceAll"))
  let json_labels = get_comp_labels(105, 25, 13)
  assert_eq(json_labels.length(), 9)
  assert_true(json_labels.contains("Valid"))
  assert_true(json_labels.contains("Compact"))
  assert_true(json_labels.contains("HTMLEscape"))
  assert_true(json_labels.contains("MarshalStream"))
  assert_true(json_labels.contains("UnmarshalStream"))
  let yaml_labels = get_comp_labels(106, 26, 13)
  assert_eq(yaml_labels.length(), 6)
  assert_true(yaml_labels.contains("MarshalStream"))
  assert_true(yaml_labels.contains("UnmarshalStream"))
  assert_true(yaml_labels.contains("ValidatePartial"))
  let b64_labels = get_comp_labels(107, 27, 14)
  assert_eq(b64_labels.length(), 4)
  assert_true(b64_labels.contains("EncodedLen"))
  assert_true(b64_labels.contains("DecodedLen"))
  let hex_labels = get_comp_labels(108, 28, 11)
  assert_eq(hex_labels.length(), 5)
  assert_true(hex_labels.contains("EncodedLen"))
  assert_true(hex_labels.contains("DecodedLen"))
  assert_true(hex_labels.contains("Dump"))
  let net_labels = get_comp_labels(109, 29, 11)
  assert_eq(net_labels.length(), 26)
  assert_true(net_labels.contains("IPv4len"))
  assert_true(net_labels.contains("SplitHostPort"))
  assert_true(net_labels.contains("LoopbackIP"))
  assert_true(net_labels.contains("URL"))
  assert_true(net_labels.contains("AbsURL"))
  let time_labels = get_comp_labels(110, 30, 13)
  assert_true(time_labels.length() >= 47)
  assert_true(time_labels.contains("Nanosecond"))
  assert_true(time_labels.contains("FormatDuration"))
  assert_true(time_labels.contains("RFC3339Date"))
  assert_true(time_labels.contains("Kitchen24"))
  assert_true(time_labels.contains("January"))
  assert_true(time_labels.contains("Sunday"))
  assert_true(time_labels.contains("FormatString"))
  assert_true(time_labels.contains("Unix"))
  assert_true(time_labels.contains("Split"))
  let sc_labels = get_comp_labels(111, 31, 14)
  assert_true(sc_labels.length() >= 19)
  assert_true(sc_labels.contains("IntSize"))
  assert_true(sc_labels.contains("QuoteToGraphic"))
  assert_true(sc_labels.contains("QuoteRune"))
  assert_true(sc_labels.contains("QuoteRuneToASCII"))
  assert_true(sc_labels.contains("QuoteRuneToGraphic"))
  let path_labels = get_comp_labels(112, 32, 13)
  assert_eq(path_labels.length(), 17)
  assert_true(path_labels.contains("Plan9"))
  let hmac_labels = get_comp_labels(113, 33, 13)
  assert_eq(hmac_labels.length(), 9)
  assert_true(hmac_labels.contains("MD5"))
  assert_true(hmac_labels.contains("SHA512_256"))
  let uuid_labels = get_comp_labels(114, 34, 13)
  assert_eq(uuid_labels.length(), 12)
  assert_true(uuid_labels.contains("ToString"))
  assert_true(uuid_labels.contains("ns"))
  assert_true(uuid_labels.contains("variants"))
  let ns_labels = get_comp_labels(115, 35, 14)
  assert_eq(ns_labels, ["DNS", "URL", "OID", "X500", "Nil"])
  let var_labels = get_comp_labels(116, 36, 21)
  assert_eq(var_labels, [
    "Future", "Invalid", "Microsoft", "RFC4122", "Reserved",
  ])
  assert_true(get_hover_md(200, 19, 16).contains("strings.ByteAt"))
  assert_true(get_hover_md(201, 20, 14).contains("list.Range"))
  assert_true(get_hover_md(202, 21, 14).contains("math.Atan2"))
  assert_true(get_hover_md(203, 22, 14).contains("math/bits.OnesCount"))
  assert_true(get_hover_md(204, 23, 15).contains("regexp.QuoteMeta"))
  assert_true(get_hover_md(205, 24, 15).contains("regexp.FindAll"))
  assert_true(get_hover_md(206, 25, 14).contains("encoding/json.Compact"))
  assert_true(
    get_hover_md(207, 26, 14).contains("encoding/yaml.ValidatePartial"),
  )
  assert_true(get_hover_md(208, 27, 12).contains("encoding/hex.Dump"))
  assert_true(get_hover_md(209, 28, 12).contains("net.JoinHostPort"))
  assert_true(get_hover_md(210, 29, 14).contains("time.Unix"))
  assert_true(get_hover_md(211, 30, 15).contains("strconv.QuoteRune"))
  assert_true(get_hover_md(212, 31, 14).contains("path.Plan9"))
  assert_true(get_hover_md(213, 32, 14).contains("crypto/hmac.SHA256"))
  assert_true(get_hover_md(214, 33, 14).contains("uuid.ToString"))
  assert_true(get_hover_md(215, 33, 31).contains("uuid.ns.DNS"))
  assert_true(get_hover_md(216, 34, 22).contains("uuid.variants.RFC4122"))
  assert_true(
    get_hover_md(217, 35, 15).contains(
      "regexp.FindSubmatch(pattern: string, s: string) -> list[string]",
    ),
  )
  assert_true(
    get_hover_md(218, 36, 15).contains(
      "regexp.FindAllSubmatch(pattern: string, s: string, n: int) -> list[list[string]]",
    ),
  )
  assert_true(
    get_hover_md(219, 37, 15).contains(
      "regexp.FindNamedSubmatch(pattern: string, s: string) -> struct",
    ),
  )
  assert_true(
    get_hover_md(220, 38, 15).contains(
      "regexp.FindAllNamedSubmatch(pattern: string, s: string, n: int) -> list[struct]",
    ),
  )
  assert_true(
    get_hover_md(221, 39, 15).contains(
      "regexp.ReplaceAll(pattern: string, s: string, repl: string) -> string",
    ),
  )
}
