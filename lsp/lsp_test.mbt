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

///|
fn decode_sem_tokens_for_test(
  data : Array[Int32],
) -> Array[(Int32, Int32, Int32, Int32, Int32)] {
  let out : Array[(Int32, Int32, Int32, Int32, Int32)] = []
  let mut line : Int32 = 0
  let mut ch : Int32 = 0
  let mut i : Int32 = 0
  while i + 4 < data.length() {
    let dl = data[i]
    let ds = data[i + 1]
    let len = data[i + 2]
    let ty = data[i + 3]
    let mods = data[i + 4]
    line += dl
    ch = if dl == 0 { ch + ds } else { ds }
    out.push((line, ch, len, ty, mods))
    i += 5
  }
  out
}

///|
fn adv_test_apply_text_edits(
  orig : String,
  edits : Array[@lsp.JsonValue],
) -> String {
  let mut cur = orig
  let items = edits.map(fn(e) {
    let r = e.get("range").unwrap()
    let s = r.get("start").unwrap()
    let en = r.get("end").unwrap()
    let sl = s.get("line").unwrap().as_int32().unwrap()
    let sc = s.get("character").unwrap().as_int32().unwrap()
    let el = en.get("line").unwrap().as_int32().unwrap()
    let ec = en.get("character").unwrap().as_int32().unwrap()
    let nt = e.get("newText").unwrap().as_string().unwrap()
    (sl, sc, el, ec, nt)
  })
  items.sort_by(fn(a, b) { if a.0 != b.0 { b.0 - a.0 } else { b.1 - a.1 } })
  for item in items {
    let rng : @lsp.LspRange = {
      start: { line: item.0, character: item.1, },
      end: { line: item.2, character: item.3, },
    }
    cur = @lsp.apply_text_change(cur, Some(rng), item.4)
  }
  cur
}

///|
fn adv_verify_workspace_edit_parses(
  files : Map[String, String],
  edit_json : @lsp.JsonValue,
  use_doc_changes : Bool,
) -> Map[String, String] raise {
  let updated : Map[String, String] = Map([])
  for k, v in files {
    updated.set(k, v)
  }
  if use_doc_changes {
    assert_true(edit_json.get("changes") is None)
    let dcs = edit_json.get("documentChanges").unwrap().as_array().unwrap()
    for dc in dcs {
      let td = dc.get("textDocument").unwrap()
      let uri = td.get("uri").unwrap().as_string().unwrap()
      let edits = dc.get("edits").unwrap().as_array().unwrap()
      let prev = updated.get(uri).unwrap()
      updated.set(uri, adv_test_apply_text_edits(prev, edits))
    }
  } else {
    assert_true(edit_json.get("documentChanges") is None)
    let ch = edit_json.get("changes").unwrap().as_object().unwrap()
    for pair in ch {
      let uri = pair.0
      let edits = pair.1.as_array().unwrap()
      let prev = updated.get(uri).unwrap()
      updated.set(uri, adv_test_apply_text_edits(prev, edits))
    }
  }
  for _u, src in updated {
    match @syntax.parse_file(src) {
      Ok(_) => ()
      Err(se) =>
        fail("post-rename file failed to parse: \{se.message()}\n\{src}")
    }
  }
  updated
}

///|
test "lsp 3.17 capabilities negotiation and workspace roots" {
  // 1. Default `{}` capabilities -> renameProvider: true
  let srv1 = @lsp.LspServer::new()
  let r1 = parse_json_ok(
    srv1.handle_json(make_req(1, "initialize", @lsp.JsonValue::obj([])))[0],
  )
  let caps1 = r1.get("result").unwrap().get("capabilities").unwrap()
  assert_eq(caps1.get("workspaceSymbolProvider"), Some(JBool(true)))
  assert_eq(caps1.get("renameProvider"), Some(JBool(true)))
  let sem = caps1.get("semanticTokensProvider").unwrap()
  assert_eq(sem.get("range"), Some(JBool(true)))
  assert_eq(sem.get("full").unwrap().get("delta"), Some(JBool(false)))
  let legend = sem.get("legend").unwrap()
  assert_eq(legend.get("tokenTypes").unwrap().as_array().unwrap().length(), 12)
  assert_eq(
    legend.get("tokenModifiers").unwrap().as_array().unwrap().length(),
    4,
  )

  // 2. Client advertising prepareSupport: true & documentChanges: true
  let srv2 = @lsp.LspServer::new(root_uri="file:///old_cwd")
  let init2 = @lsp.JsonValue::obj([
    ("rootUri", JString("file:///new_root")),
    (
      "capabilities",
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("rename", @lsp.JsonValue::obj([("prepareSupport", JBool(true))])),
          ]),
        ),
        (
          "workspace",
          @lsp.JsonValue::obj([
            (
              "workspaceEdit",
              @lsp.JsonValue::obj([("documentChanges", JBool(true))]),
            ),
          ]),
        ),
      ]),
    ),
  ])
  let r2 = parse_json_ok(srv2.handle_json(make_req(1, "initialize", init2))[0])
  let caps2 = r2.get("result").unwrap().get("capabilities").unwrap()
  assert_eq(
    caps2.get("renameProvider"),
    Some(@lsp.JsonValue::obj([("prepareProvider", JBool(true))])),
  )
}

///|
test "lsp semantic tokens: legend, builtins/shadowing, multiline CRLF, range property" {
  let src = "package app\r\n" +
    "import \"strings\"\r\n" +
    "// header comment\r\n" +
    "let int = 1\r\n" +
    "#Def: {\r\n" +
    "\t_#Priv: \"\"\"\r\n" +
    "\ta 😀\r\n" +
    "\tb\r\n" +
    "\t\"\"\"\r\n" +
    "\tx: int\r\n" +
    "\ty: string\r\n" +
    "\tz?: bool\r\n" +
    "\tr: strings.ToUpper(#Def)\r\n" +
    "}\r\n"
  let uri = "file:///ws/sem.cue"
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let _ = did_open(srv, uri, 1, src)

  let full_resp = parse_json_ok(
    srv.handle_json(
      make_req(
        10,
        "textDocument/semanticTokens/full",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )[0],
  )
  let raw_data = full_resp
    .get("result")
    .unwrap()
    .get("data")
    .unwrap()
    .as_array()
    .unwrap()
    .map(fn(v) { v.as_int32().unwrap() })
  let decoded = decode_sem_tokens_for_test(raw_data)
  assert_true(!decoded.is_empty())

  // Line 3: `let int = 1` -> `int` is shadowed (`defaultLibrary` bit 8 must be 0!)
  let shadowed_int = decoded.filter(fn(t) { t.0 == 3 && t.1 == 4 })
  assert_eq(shadowed_int.length(), 1)
  assert_eq(shadowed_int[0].3, 4) // variable
  assert_eq(shadowed_int[0].4 & 8, 0) // NOT defaultLibrary

  // Line 9: `x: int` -> reference to shadowed `let int`, NOT defaultLibrary
  let ref_shadowed = decoded.filter(fn(t) { t.0 == 9 && t.1 == 4 })
  assert_eq(ref_shadowed.length(), 1)
  assert_eq(ref_shadowed[0].4 & 8, 0)

  // Line 10: `y: string` -> real builtin `string` MUST have TOK_TYPE (1) & defaultLibrary (bit 8)
  let real_builtin = decoded.filter(fn(t) { t.0 == 10 && t.1 == 4 })
  assert_eq(real_builtin.length(), 1)
  assert_eq(real_builtin[0].3, 1)
  assert_eq(real_builtin[0].4 & 8, 8)

  // Line 4: `#Def` token length is 4 (`#` included!) with type=2 (struct), declaration|definition|readonly (7)
  let def_tok = decoded.filter(fn(t) { t.0 == 4 && t.1 == 0 })
  assert_eq(def_tok.length(), 1)
  assert_eq(def_tok[0].2, 4)
  assert_eq(def_tok[0].3, 2)
  assert_eq(def_tok[0].4, 7)

  // Line 5: `_#Priv` length is 6 (`_#` included), multiline string on line 6 has CRLF excluded
  let hdef_tok = decoded.filter(fn(t) { t.0 == 5 && t.1 == 1 })
  assert_eq(hdef_tok.length(), 1)
  assert_eq(hdef_tok[0].2, 6)
  let str_line6 = decoded.filter(fn(t) { t.0 == 6 && t.3 == 7 })
  assert_eq(str_line6.length(), 1)
  assert_eq(str_line6[0].2, 5) // `\ta 😀` = 1+1+1+2 = 5 UTF-16 units (no `\r\n`)

  // Property check across multiple ranges: decode(range) == filter_intersecting(decode(full), range)
  let ranges : Array[@lsp.LspRange] = [
    { start: { line: 4, character: 2, }, end: { line: 10, character: 7, }, },
    { start: { line: 5, character: 9, }, end: { line: 7, character: 2, }, },
    { start: { line: 0, character: 0, }, end: { line: 0, character: 0, }, },
  ]
  for ri, r in ranges {
    let r_resp = parse_json_ok(
      srv.handle_json(
        make_req(
          20 + ri,
          "textDocument/semanticTokens/range",
          @lsp.JsonValue::obj([
            ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
            (
              "range",
              lsp_range(
                r.start.line,
                r.start.character,
                r.end.line,
                r.end.character,
              ),
            ),
          ]),
        ),
      )[0],
    )
    let r_raw = r_resp
      .get("result")
      .unwrap()
      .get("data")
      .unwrap()
      .as_array()
      .unwrap()
      .map(fn(v) { v.as_int32().unwrap() })
    let r_decoded = decode_sem_tokens_for_test(r_raw)
    let expected = decoded.filter(fn(t) {
      let tl = t.0
      let ts = t.1
      let te = t.1 + t.2
      let after_start = tl > r.start.line ||
        (tl == r.start.line && te > r.start.character)
      let before_end = tl < r.end.line ||
        (tl == r.end.line && ts < r.end.character)
      after_start && before_end
    })
    assert_eq(r_decoded, expected)
  }

  // Lex error returns empty data array, not RPC error
  let bad_uri = "file:///ws/bad_lex.cue"
  let _ = did_open(srv, bad_uri, 1, "a: \"unterminated\n")
  let bad_resp = parse_json_ok(
    srv.handle_json(
      make_req(
        30,
        "textDocument/semanticTokens/full",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(bad_uri))])),
        ]),
      ),
    )[0],
  )
  assert_eq(bad_resp.get("result").unwrap().get("data"), Some(JArray([])))
}

///|
test "lsp prepareRename and rename: scoping, compound paths, aliases, comprehensions, closed files" {
  let mod_cue = "module: \"example.com/ren@v0\"\n"
  let schema_src = "package schema\n\n" +
    "#Service: {\n" +
    "\tname: string\n" +
    "\tport: int\n" +
    "}\n"
  let app_a_src = "package app\n\n" +
    "import s \"example.com/ren/schema\"\n\n" +
    "let localPort = 8080\n" +
    "app: s.#Service & {\n" +
    "\tname: \"api\"\n" +
    "\tport: localPort\n" +
    "\tdesc: \"http://:\\(port)\"\n" +
    "}\n" +
    "nested: a: b: c: 1\n" +
    "val: nested.a.b.c\n" +
    "dyn: [K=string]: (K): int\n" +
    "comp: [for k, v in {x: 1} { (k): v }]\n" +
    "outerPort: 80\n" +
    "innerShadow: {\n" +
    "\touterPort: 90\n" +
    "\tused: outerPort\n" +
    "}\n"
  let app_b_src = "package app\n\n" +
    "let localPort = 7070\n" +
    "app: tag: localPort\n" +
    "other: app.tag + outerPort\n"

  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", mod_cue),
    ("/ws/schema/service.cue", schema_src),
    ("/ws/app/a.cue", app_a_src),
    ("/ws/app/b.cue", app_b_src),
  ])
  let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  let init_params = @lsp.JsonValue::obj([
    ("rootUri", JString("file:///ws")),
    (
      "capabilities",
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("rename", @lsp.JsonValue::obj([("prepareSupport", JBool(true))])),
          ]),
        ),
        (
          "workspace",
          @lsp.JsonValue::obj([
            (
              "workspaceEdit",
              @lsp.JsonValue::obj([("documentChanges", JBool(true))]),
            ),
          ]),
        ),
      ]),
    ),
  ])
  let _ = srv.handle_json(make_req(1, "initialize", init_params))
  let _ = srv.handle_json(make_notif("initialized", @lsp.JsonValue::obj([])))

  let uri_a = "file:///ws/app/a.cue"
  let uri_b = "file:///ws/app/b.cue"
  let uri_schema = "file:///ws/schema/service.cue"
  // Leave `schema/service.cue` CLOSED on disk! Open only a.cue and b.cue.
  let _ = did_open(srv, uri_a, 2, app_a_src)
  let _ = did_open(srv, uri_b, 3, app_b_src)

  let disk_map : Map[String, String] = Map([
    (uri_schema, schema_src),
    (uri_a, app_a_src),
    (uri_b, app_b_src),
  ])

  // 1. Half-open span on `let localPort = 8080` (line 4: `let localPort`):
  //    Cursor on `let` (col 0) -> null; cursor on `localPort` end (col 13) -> null; col 4 -> valid!
  let prep_let_kw = parse_json_ok(
    srv.handle_json(
      make_req(
        2,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(4, 1)),
        ]),
      ),
    )[0],
  )
  assert_eq(prep_let_kw.get("result"), Some(JNull))

  let prep_let_end = parse_json_ok(
    srv.handle_json(
      make_req(
        3,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(4, 13)),
        ]),
      ),
    )[0],
  )
  assert_eq(prep_let_end.get("result"), Some(JNull))

  let prep_let_ok = parse_json_ok(
    srv.handle_json(
      make_req(
        4,
        "textDocument/prepareRename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(4, 4)),
        ]),
      ),
    )[0],
  )
  assert_eq(
    prep_let_ok.get("result").unwrap().get("placeholder"),
    Some(JString("localPort")),
  )

  // Renaming file-private `localPort` in a.cue -> a_local MUST NOT touch b.cue!
  let ren_let = parse_json_ok(
    srv.handle_json(
      make_req(
        5,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(4, 4)),
          ("newName", JString("basePort")),
        ]),
      ),
    )[0],
  )
  let edit_let = ren_let.get("result").unwrap()
  let dcs_let = edit_let.get("documentChanges").unwrap().as_array().unwrap()
  assert_eq(dcs_let.length(), 1)
  assert_eq(
    dcs_let[0].get("textDocument").unwrap().get("uri"),
    Some(JString(uri_a)),
  )
  let after_let = adv_verify_workspace_edit_parses(disk_map, edit_let, true)
  assert_true(after_let.get(uri_a).unwrap().contains("let basePort = 8080"))
  assert_true(after_let.get(uri_a).unwrap().contains("port: basePort"))
  assert_eq(after_let.get(uri_b).unwrap(), app_b_src)

  // 2. Rename cross-package `#Service` from `app/a.cue` -> updates open a.cue (v2) AND closed disk schema/service.cue (version: null)!
  // Line 5: `app: s.#Service & {` -> `#Service` at col 7
  let ren_def = parse_json_ok(
    srv.handle_json(
      make_req(
        6,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(5, 7)),
          ("newName", JString("#SvcConfig")),
        ]),
      ),
    )[0],
  )
  let edit_def = ren_def.get("result").unwrap()
  let dcs_def = edit_def.get("documentChanges").unwrap().as_array().unwrap()
  assert_eq(dcs_def.length(), 2)
  let schema_entry = dcs_def.filter(fn(d) {
      d.get("textDocument").unwrap().get("uri") == Some(JString(uri_schema))
    })[0]
  assert_eq(
    schema_entry.get("textDocument").unwrap().get("version"),
    Some(JNull),
  )
  let after_def = adv_verify_workspace_edit_parses(disk_map, edit_def, true)
  assert_true(after_def.get(uri_schema).unwrap().contains("#SvcConfig: {"))
  assert_true(after_def.get(uri_a).unwrap().contains("s.#SvcConfig & {"))

  // 3. Compound path segment `b` in `nested: a: b: c: 1` (line 10, col 11) updates both `b` decl & `nested.a.b.c`!
  let ren_comp = parse_json_ok(
    srv.handle_json(
      make_req(
        7,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(10, 11)),
          ("newName", JString("mid")),
        ]),
      ),
    )[0],
  )
  let after_comp = adv_verify_workspace_edit_parses(
    disk_map,
    ren_comp.get("result").unwrap(),
    true,
  )
  assert_true(after_comp.get(uri_a).unwrap().contains("nested: a: mid: c: 1"))
  assert_true(after_comp.get(uri_a).unwrap().contains("val: nested.a.mid.c"))

  // 4. Explicit import alias `s` in `import s "example.com/ren/schema"` (line 2, col 7) renames both import & `s.#Service`
  let ren_imp = parse_json_ok(
    srv.handle_json(
      make_req(
        8,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(2, 7)),
          ("newName", JString("sc")),
        ]),
      ),
    )[0],
  )
  let after_imp = adv_verify_workspace_edit_parses(
    disk_map,
    ren_imp.get("result").unwrap(),
    true,
  )
  assert_true(
    after_imp
    .get(uri_a)
    .unwrap()
    .contains("import sc \"example.com/ren/schema\""),
  )
  assert_true(after_imp.get(uri_a).unwrap().contains("app: sc.#Service & {"))

  // 5. Same-package `outerPort` in `a.cue` + `b.cue` does NOT rename shadowed inner `innerShadow.outerPort`!
  // Line 14: `outerPort: 80`
  let ren_outer = parse_json_ok(
    srv.handle_json(
      make_req(
        9,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(14, 0)),
          ("newName", JString("publicPort")),
        ]),
      ),
    )[0],
  )
  let after_outer = adv_verify_workspace_edit_parses(
    disk_map,
    ren_outer.get("result").unwrap(),
    true,
  )
  assert_true(after_outer.get(uri_a).unwrap().contains("publicPort: 80"))
  assert_true(
    after_outer
    .get(uri_a)
    .unwrap()
    .contains("\touterPort: 90\n\tused: outerPort"),
  )
  assert_true(
    after_outer.get(uri_b).unwrap().contains("other: app.tag + publicPort"),
  )

  // 6. Pattern alias `[K=string]: (K): int` (line 12, col 6): renames K -> Key
  let ren_pat = parse_json_ok(
    srv.handle_json(
      make_req(
        10,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(12, 6)),
          ("newName", JString("Key")),
        ]),
      ),
    )[0],
  )
  let after_pat = adv_verify_workspace_edit_parses(
    disk_map,
    ren_pat.get("result").unwrap(),
    true,
  )
  assert_true(
    after_pat.get(uri_a).unwrap().contains("dyn: [Key=string]: (Key): int"),
  )

  // 7. Identical name -> empty edits no-op
  let ren_noop = parse_json_ok(
    srv.handle_json(
      make_req(
        11,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(14, 0)),
          ("newName", JString("outerPort")),
        ]),
      ),
    )[0],
  )
  assert_eq(
    ren_noop.get("result").unwrap().get("documentChanges"),
    Some(JArray([])),
  )
}

///|
test "lsp workspace/symbol: raw names, Package=4, global sort & 200 cap" {
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/syms@v0\"\n"),
    (
      "/ws/disk_only.cue", "package mypkg\nportHint?: int\nreqName!: string\nlet secretVar = 1\nexactMatch: 2\n",
    ),
  ])
  let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv, root_uri="file:///ws")

  // Query "port" finds normalized raw name `portHint` (no trailing `?`), plus `mypkg` with Package kind 4
  let r_port = parse_json_ok(
    srv.handle_json(
      make_req(
        2,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString("port"))]),
      ),
    )[0],
  )
  let items = r_port.get("result").unwrap().as_array().unwrap()
  assert_true(items.any(fn(s) { s.get("name") == Some(JString("portHint")) }))

  let r_pkg = parse_json_ok(
    srv.handle_json(
      make_req(
        3,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString("mypkg"))]),
      ),
    )[0],
  )
  let pkg_items = r_pkg.get("result").unwrap().as_array().unwrap()
  assert_true(
    pkg_items.any(fn(s) {
      s.get("name") == Some(JString("mypkg")) &&
      s.get("kind") == Some(@lsp.JsonValue::int(4))
    }),
  )

  // Open another file with >205 symbols AND an exact match in `z_last.cue`: global sort puts exact match FIRST despite being last alphabetically!
  let buf = StringBuilder()
  buf.write_string("package big\n")
  for i in 0..<210 {
    buf.write_string("zzField\{i}: \{i}\n")
  }
  let _ = did_open(srv, "file:///ws/a_first.cue", 1, buf.to_string())
  let _ = did_open(
    srv, "file:///ws/z_last.cue", 1, "package zzz\nzzField: 999\n",
  )

  let r_all = parse_json_ok(
    srv.handle_json(
      make_req(
        4,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString(""))]),
      ),
    )[0],
  )
  assert_eq(r_all.get("result").unwrap().as_array().unwrap().length(), 200)

  let r_best = parse_json_ok(
    srv.handle_json(
      make_req(
        5,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString("zzField"))]),
      ),
    )[0],
  )
  let best = r_best.get("result").unwrap().as_array().unwrap()
  assert_eq(best.length(), 200)
  assert_eq(best[0].get("name"), Some(JString("zzField")))
  assert_eq(
    best[0].get("location").unwrap().get("uri"),
    Some(JString("file:///ws/z_last.cue")),
  )
}

///|
test "lsp 3.17 R05-R10, R13, R19, R20, R24, NB1: scoping, selectors, ancestor merge, eval preservation" {
  // R05 + R06 + R07 + R08 + R09 + R10 + R24 + NB1
  let src = "package app\n\n" +
    "a: {\n" +
    "\tlet x = 1\n" +
    "\tv: x\n" +
    "}\n" +
    "a: {\n" +
    "\tlet x = 2\n" +
    "\tw: x\n" +
    "}\n" +
    "outerX: 99\n" +
    "c1: { for outerX in [1] { value: outerX } }\n" +
    "c2: { for _ in [1] { let z = 5\n\tcval: z } }\n" +
    "c3: [for k, v in {m: 7} { \"\\(k)\": v }]\n" +
    "obj: { port: 80 }\n" +
    "arr: [obj]\n" +
    "fromArr: arr[0].port\n" +
    "A=al: obj\n" +
    "fromAlias: A.port\n" +
    "emoji: \"😀\" // 😀 utf16 test\n" +
    "multiLen: 1 + 2\n" +
    "sumMulti: multiLen + multiLen + 0\n" +
    "len: 42\n" +
    "useLen: len\n"

  let uri = "file:///ws/main.cue"
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let _ = did_open(srv, uri, 1, src)
  let base_map : Map[String, String] = Map([(uri, src)])

  let do_rename = fn(
    id : Int32,
    line : Int32,
    col : Int32,
    new_name : String,
  ) -> Map[String, String] raise {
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
    assert_true(resp.get("result") is Some(_))
    adv_verify_workspace_edit_parses(
      base_map,
      resp.get("result").unwrap(),
      false,
    )
  }

  // R05: Renaming first merged `a`'s `let x = 1` (line 3 col 5) ONLY touches lines 3-4, NOT lines 7-8!
  let after_r05 = do_rename(2, 3, 5, "x1").get(uri).unwrap()
  assert_true(after_r05.contains("\tlet x1 = 1\n\tv: x1\n"))
  assert_true(after_r05.contains("\tlet x = 2\n\tw: x\n"))
  assert_eq(@codec.export_json([after_r05]), @codec.export_json([src]))

  // R06: Renaming `outerX` (line 10 col 0) -> `xyz` preserves `c1.value == 1`, NOT 99!
  let after_r06 = do_rename(3, 10, 0, "xyz").get(uri).unwrap()
  assert_true(after_r06.contains("xyz: 99\n"))
  assert_true(after_r06.contains("for outerX in [1] { value: outerX }"))
  let j06 = match @codec.export_json([after_r06]) {
    Ok(s) => s
    Err(_) => fail("eval after R06 failed")
  }
  assert_true(j06.contains("\"value\":1"))

  // R07: Renaming `for outerX` binder (line 11 col 10) updates binder & `value: outerX` without touching line 10
  let after_r07 = do_rename(4, 11, 10, "item").get(uri).unwrap()
  assert_true(after_r07.contains("outerX: 99\n"))
  assert_true(after_r07.contains("for item in [1] { value: item }"))
  assert_eq(@codec.export_json([after_r07]), @codec.export_json([src]))

  // R08a: Comprehension body `let z = 5` (line 12 col 25) updates decl & `cval: z`
  let after_r08a = do_rename(5, 12, 25, "zLocal").get(uri).unwrap()
  assert_true(after_r08a.contains("let zLocal = 5\n\tcval: zLocal"))
  assert_eq(@codec.export_json([after_r08a]), @codec.export_json([src]))

  // R08b: List comprehension binder `v` (line 14 col 12) updates binder & `"\\(k)": v`
  let after_r08b = do_rename(6, 14, 12, "val").get(uri).unwrap()
  assert_true(after_r08b.contains("for k, val in {m: 7} { \"\\(k)\": val }"))
  assert_eq(@codec.export_json([after_r08b]), @codec.export_json([src]))

  // R09 + R10: Renaming `obj.port` (line 15 col 7) updates BOTH `arr[0].port` AND `A.port`!
  let after_r09 = do_rename(7, 15, 7, "listen").get(uri).unwrap()
  assert_true(after_r09.contains("obj: { listen: 80 }"))
  assert_true(after_r09.contains("fromArr: arr[0].listen"))
  assert_true(after_r09.contains("fromAlias: A.listen"))
  let j09 = match @codec.export_json([after_r09]) {
    Ok(s) => s
    Err(_) => fail("eval after R09 failed")
  }
  assert_true(
    j09.contains("\"listen\":80") &&
    j09.contains("\"fromArr\":80") &&
    j09.contains("\"fromAlias\":80") &&
    !j09.contains("\"port\""),
  )

  // R24: Emoji on earlier line + multiple variable-length edits (`multiLen` -> `longerMetricName`) on line 21-22
  let after_r24 = do_rename(8, 21, 0, "longerMetricName").get(uri).unwrap()
  assert_true(after_r24.contains("longerMetricName: 1 + 2"))
  assert_true(
    after_r24.contains("sumMulti: longerMetricName + longerMetricName + 0"),
  )
  let j24 = match @codec.export_json([after_r24]) {
    Ok(s) => s
    Err(_) => fail("eval after R24 failed")
  }
  assert_true(j24.contains("\"sumMulti\":6"))

  // NB1: User-declared `len: 42; useLen: len` CAN be renamed cleanly
  let after_nb1 = do_rename(9, 23, 0, "userLen").get(uri).unwrap()
  assert_true(after_nb1.contains("userLen: 42\nuseLen: userLen"))
  let jnb1 = match @codec.export_json([after_nb1]) {
    Ok(s) => s
    Err(_) => fail("eval after NB1 failed")
  }
  assert_true(jnb1.contains("\"useLen\":42"))
}

///|
test "lsp 3.17 R13: ancestor and child same-package merged field closure" {
  let anc_src = "package p\n\nport: int\n"
  let sub_src = "package p\n\nport: 80\nx: port\n"
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", "module: \"example.com/anc@v0\"\n"),
    ("/ws/a.cue", anc_src),
    ("/ws/sub/b.cue", sub_src),
  ])
  let srv = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv, root_uri="file:///ws")
  let uri_a = "file:///ws/a.cue"
  let uri_b = "file:///ws/sub/b.cue"
  let _ = did_open(srv, uri_a, 1, anc_src)

  let ren = parse_json_ok(
    srv.handle_json(
      make_req(
        2,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_a))])),
          ("position", lsp_pos(2, 0)),
          ("newName", JString("listen")),
        ]),
      ),
    )[0],
  )
  let edit = ren.get("result").unwrap()
  let after = adv_verify_workspace_edit_parses(
    Map([(uri_a, anc_src), (uri_b, sub_src)]),
    edit,
    false,
  )
  let new_a = after.get(uri_a).unwrap()
  let new_b = after.get(uri_b).unwrap()
  assert_true(new_a.contains("listen: int"))
  assert_true(new_b.contains("listen: 80\nx: listen\n"))
  let j = match @codec.export_json([new_a, new_b]) {
    Ok(s) => s
    Err(_) => fail("unified ancestor+child eval failed")
  }
  assert_true(j.contains("\"listen\":80") && j.contains("\"x\":80"))
}

///|
test "lsp 3.17 R19 & R20: semanticTokens top-level field alias & workspace/symbol exact spans" {
  let uri = "file:///ws/tok_sym.cue"
  let src = "package app\nlet      port = 1\nlen=field: 4\nx: len\nfoo: port\n"
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let _ = did_open(srv, uri, 1, src)

  // R19: `x: len` (line 3 col 3) refers to top-level alias `len=field`, must NOT have defaultLibrary (bit 8)
  let sem_resp = parse_json_ok(
    srv.handle_json(
      make_req(
        2,
        "textDocument/semanticTokens/full",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
        ]),
      ),
    )[0],
  )
  let decoded = decode_sem_tokens_for_test(
    sem_resp
    .get("result")
    .unwrap()
    .get("data")
    .unwrap()
    .as_array()
    .unwrap()
    .map(fn(v) { v.as_int32().unwrap() }),
  )
  let ref_len = decoded.filter(fn(t) { t.0 == 3 && t.1 == 3 })
  assert_eq(ref_len.length(), 1)
  assert_eq(ref_len[0].3, 4) // variable
  assert_eq(ref_len[0].4 & 8, 0) // NOT defaultLibrary

  // R20: `app` exact span [0,8]..[0,11] & `port` exact span [1,9]..[1,13], qualified `app.port` matches!
  let syms_resp = parse_json_ok(
    srv.handle_json(
      make_req(
        3,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString("app.port"))]),
      ),
    )[0],
  )
  let items = syms_resp.get("result").unwrap().as_array().unwrap()
  assert_true(!items.is_empty())
  let port_sym = items[0]
  assert_eq(port_sym.get("name"), Some(JString("port")))
  assert_eq(port_sym.get("containerName"), Some(JString("app")))
  let pr = port_sym.get("location").unwrap().get("range").unwrap()
  assert_eq(pr.get("start").unwrap().get("line"), Some(@lsp.JsonValue::int(1)))
  assert_eq(
    pr.get("start").unwrap().get("character"),
    Some(@lsp.JsonValue::int(9)),
  )
  assert_eq(
    pr.get("end").unwrap().get("character"),
    Some(@lsp.JsonValue::int(13)),
  )

  let pkg_resp = parse_json_ok(
    srv.handle_json(
      make_req(
        4,
        "workspace/symbol",
        @lsp.JsonValue::obj([("query", JString("app"))]),
      ),
    )[0],
  )
  let pkg_sym = pkg_resp
    .get("result")
    .unwrap()
    .as_array()
    .unwrap()
    .filter(fn(s) { s.get("kind") == Some(@lsp.JsonValue::int(4)) })[0]
  let pkg_r = pkg_sym.get("location").unwrap().get("range").unwrap()
  assert_eq(
    pkg_r.get("start").unwrap().get("character"),
    Some(@lsp.JsonValue::int(8)),
  )
  assert_eq(
    pkg_r.get("end").unwrap().get("character"),
    Some(@lsp.JsonValue::int(11)),
  )
}

///|
test "lsp 3.17 R28: embedded struct bare reference rename & eval preservation" {
  let uri = "file:///ws/embed_bare.cue"
  // Standard negative: bare `port` is not visible through an embedded field.
  let bare = "package app\nobj: { port: 80 }\nx: { obj, y: port }\n"
  match @codec.export_json([bare]) {
    Ok(_) => fail("bare embedded field reference must reject")
    Err(errs) => {
      assert_true(errs.length() > 0)
      assert_eq(errs[0].kind, @eval.UndefinedRef)
      assert_eq(errs[0].path, ["x", "y"])
    }
  }
  // Legal nearby positive: selector reference remains legal and must survive rename.
  let src = "package app\nobj: { port: 80 }\nx: { obj, y: obj.port }\n"
  let srv = @lsp.LspServer::new()
  init_server(srv, root_uri="file:///ws")
  let _ = did_open(srv, uri, 1, src)
  let ren = parse_json_ok(
    srv.handle_json(
      make_req(
        2,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri))])),
          ("position", lsp_pos(1, 7)),
          ("newName", JString("listen")),
        ]),
      ),
    )[0],
  )
  let edit = ren.get("result").unwrap()
  let after = adv_verify_workspace_edit_parses(Map([(uri, src)]), edit, false)
  let updated = after.get(uri).unwrap()
  assert_true(updated.contains("obj: { listen: 80 }"))
  assert_true(updated.contains("x: { obj, y: obj.listen }"))
  let j = match @codec.export_json([updated]) {
    Ok(s) => s
    Err(_) => fail("eval after R28 failed")
  }
  assert_true(j.contains("\"listen\":80") && j.contains("\"y\":80"))
}

///|
test "lsp 3.17 R30 & R31: ancestor/child isolation across sibling subpackages" {
  // R30: ancestor `obj: {}` must NOT leak left sibling `obj.port` into right sibling `obj.port`
  let mod_cue = "module: \"example.com/sib@v0\"\n"
  let root_src = "package p\nobj: {}\n"
  let left_src = "package p\nobj: { port: 1 }\nx: obj.port\n"
  let right_src = "package p\nobj: { port: 2 }\ny: obj.port\n"
  let mem30 = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", mod_cue),
    ("/ws/root.cue", root_src),
    ("/ws/left/a.cue", left_src),
    ("/ws/right/b.cue", right_src),
  ])
  let srv30 = @lsp.LspServer::new(
    fs=mem30.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(srv30, root_uri="file:///ws")
  let uri_l = "file:///ws/left/a.cue"
  let uri_r = "file:///ws/right/b.cue"
  let uri_root = "file:///ws/root.cue"
  let _ = did_open(srv30, uri_l, 1, left_src)

  let ren30 = parse_json_ok(
    srv30.handle_json(
      make_req(
        2,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_l))])),
          ("position", lsp_pos(1, 7)),
          ("newName", JString("newport")),
        ]),
      ),
    )[0],
  )
  let edit30 = ren30.get("result").unwrap()
  let after30 = adv_verify_workspace_edit_parses(
    Map([(uri_root, root_src), (uri_l, left_src), (uri_r, right_src)]),
    edit30,
    false,
  )
  let new_left30 = after30.get(uri_l).unwrap()
  assert_true(
    new_left30.contains("obj: { newport: 1 }") &&
    new_left30.contains("x: obj.newport"),
  )
  // Sibling `right/b.cue` and `root.cue` MUST remain completely untouched!
  assert_eq(after30.get(uri_r).unwrap(), right_src)
  assert_eq(after30.get(uri_root).unwrap(), root_src)
  let j30_l = match @codec.export_json([root_src, new_left30]) {
    Ok(s) => s
    Err(_) => fail("eval R30 left failed")
  }
  assert_true(j30_l.contains("\"newport\":1") && j30_l.contains("\"x\":1"))
  let j30_r = match @codec.export_json([root_src, right_src]) {
    Ok(s) => s
    Err(_) => fail("eval R30 right failed")
  }
  assert_true(j30_r.contains("\"port\":2") && j30_r.contains("\"y\":2"))

  // R31: ancestor `obj: { common: 3 }`: sibling `port` stays isolated, while ancestor `common` updates all 3
  let mod31 = "module: \"example.com/sib2@v0\"\n"
  let root31 = "package p\nobj: { common: 3 }\n"
  let left31 = "package p\nobj: { common: 3, port: 1 }\nlx: obj.common + obj.port\n"
  let right31 = "package p\nobj: { common: int, port: 2 }\nrx: obj.common + obj.port\n"
  let mem31 = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", mod31),
    ("/ws/root.cue", root31),
    ("/ws/left/a.cue", left31),
    ("/ws/right/b.cue", right31),
  ])
  let srv31 = @lsp.LspServer::new(
    fs=mem31.to_module_fs(),
    root_uri="file:///ws",
  )
  init_server(srv31, root_uri="file:///ws")
  let _ = did_open(srv31, uri_root, 1, root31)
  let _ = did_open(srv31, uri_l, 1, left31)

  // Step 1: rename left `port` -> `lport` (touches ONLY left/a.cue)
  let ren31_port = parse_json_ok(
    srv31.handle_json(
      make_req(
        3,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_l))])),
          ("position", lsp_pos(1, 18)),
          ("newName", JString("lport")),
        ]),
      ),
    )[0],
  )
  let edit31_port = ren31_port.get("result").unwrap()
  let after31_port = adv_verify_workspace_edit_parses(
    Map([(uri_root, root31), (uri_l, left31), (uri_r, right31)]),
    edit31_port,
    false,
  )
  let left31_after_port = after31_port.get(uri_l).unwrap()
  assert_true(
    left31_after_port.contains("obj: { common: 3, lport: 1 }") &&
    left31_after_port.contains("lx: obj.common + obj.lport"),
  )
  assert_eq(after31_port.get(uri_r).unwrap(), right31)
  assert_eq(after31_port.get(uri_root).unwrap(), root31)

  // Sync updated left/a.cue into open document, then rename ancestor `common` -> `shared` across all 3 files!
  let _ = srv31.handle_json(
    make_notif(
      "textDocument/didChange",
      @lsp.JsonValue::obj([
        (
          "textDocument",
          @lsp.JsonValue::obj([
            ("uri", JString(uri_l)),
            ("version", @lsp.JsonValue::int(2)),
          ]),
        ),
        (
          "contentChanges",
          JArray([@lsp.JsonValue::obj([("text", JString(left31_after_port))])]),
        ),
      ]),
    ),
  )
  let ren31_common = parse_json_ok(
    srv31.handle_json(
      make_req(
        4,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_root))])),
          ("position", lsp_pos(1, 7)),
          ("newName", JString("shared")),
        ]),
      ),
    )[0],
  )
  let edit31_common = ren31_common.get("result").unwrap()
  let after31_all = adv_verify_workspace_edit_parses(
    Map([(uri_root, root31), (uri_l, left31_after_port), (uri_r, right31)]),
    edit31_common,
    false,
  )
  let final_root31 = after31_all.get(uri_root).unwrap()
  let final_left31 = after31_all.get(uri_l).unwrap()
  let final_right31 = after31_all.get(uri_r).unwrap()
  assert_true(final_root31.contains("obj: { shared: 3 }"))
  assert_true(
    final_left31.contains("obj: { shared: 3, lport: 1 }") &&
    final_left31.contains("lx: obj.shared + obj.lport"),
  )
  assert_true(
    final_right31.contains("obj: { shared: int, port: 2 }") &&
    final_right31.contains("rx: obj.shared + obj.port"),
  )
  let j31_l = match @codec.export_json([final_root31, final_left31]) {
    Ok(s) => s
    Err(_) => fail("eval R31 left after shared rename failed")
  }
  assert_true(j31_l.contains("\"shared\":3") && j31_l.contains("\"lx\":4"))
  let j31_r = match @codec.export_json([final_root31, final_right31]) {
    Ok(s) => s
    Err(_) => fail("eval R31 right after shared rename failed")
  }
  assert_true(j31_r.contains("\"shared\":3") && j31_r.contains("\"rx\":5"))
}

///|
test "lsp 3.17 R38: 3-level same-package cross-layer member unification & sibling isolation" {
  let mod_cue = "module: \"example.com/tri@v0\"\n"
  let root_src = "package p\nobj: { port: int }\n"
  let mid_src = "package p\nobj: { mid: 1 }\n"
  let leaf_src = "package p\nobj: { port: 80, leafOnly: 2 }\n"
  let other_src = "package p\nobj: { leafOnly: 9 }\n"
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", mod_cue),
    ("/ws/root.cue", root_src),
    ("/ws/mid/m.cue", mid_src),
    ("/ws/mid/leaf/l.cue", leaf_src),
    ("/ws/other/o.cue", other_src),
  ])
  let uri_root = "file:///ws/root.cue"
  let uri_mid = "file:///ws/mid/m.cue"
  let uri_leaf = "file:///ws/mid/leaf/l.cue"
  let uri_other = "file:///ws/other/o.cue"

  // Case A: Initiate rename from root -> updates BOTH root AND mid/leaf, preserving other/o.cue
  let srv_a = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv_a, root_uri="file:///ws")
  let _ = did_open(srv_a, uri_root, 1, root_src)
  let _ = did_open(srv_a, uri_leaf, 1, leaf_src)
  let ren_a = parse_json_ok(
    srv_a.handle_json(
      make_req(
        2,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_root))])),
          ("position", lsp_pos(1, 7)),
          ("newName", JString("newport")),
        ]),
      ),
    )[0],
  )
  let edit_a = ren_a.get("result").unwrap()
  let after_a = adv_verify_workspace_edit_parses(
    Map([
      (uri_root, root_src),
      (uri_mid, mid_src),
      (uri_leaf, leaf_src),
      (uri_other, other_src),
    ]),
    edit_a,
    false,
  )
  let root_a = after_a.get(uri_root).unwrap()
  let leaf_a = after_a.get(uri_leaf).unwrap()
  assert_true(root_a.contains("obj: { newport: int }"))
  assert_true(leaf_a.contains("obj: { newport: 80, leafOnly: 2 }"))
  assert_eq(after_a.get(uri_mid).unwrap(), mid_src)
  assert_eq(after_a.get(uri_other).unwrap(), other_src)
  let ja = match @codec.export_json([root_a, mid_src, leaf_a]) {
    Ok(s) => s
    Err(_) => fail("eval R38 root->leaf failed")
  }
  assert_true(
    ja.contains("\"newport\":80") &&
    ja.contains("\"mid\":1") &&
    !ja.contains("\"port\""),
  )

  // Case B: Initiate rename from leaf -> updates BOTH leaf AND root!
  let srv_b = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv_b, root_uri="file:///ws")
  let _ = did_open(srv_b, uri_leaf, 1, leaf_src)
  let ren_b = parse_json_ok(
    srv_b.handle_json(
      make_req(
        3,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_leaf))])),
          ("position", lsp_pos(1, 7)),
          ("newName", JString("leafport")),
        ]),
      ),
    )[0],
  )
  let edit_b = ren_b.get("result").unwrap()
  let after_b = adv_verify_workspace_edit_parses(
    Map([
      (uri_root, root_src),
      (uri_mid, mid_src),
      (uri_leaf, leaf_src),
      (uri_other, other_src),
    ]),
    edit_b,
    false,
  )
  let root_b = after_b.get(uri_root).unwrap()
  let leaf_b = after_b.get(uri_leaf).unwrap()
  assert_true(root_b.contains("obj: { leafport: int }"))
  assert_true(leaf_b.contains("obj: { leafport: 80, leafOnly: 2 }"))
  let jb = match @codec.export_json([root_b, mid_src, leaf_b]) {
    Ok(s) => s
    Err(_) => fail("eval R38 leaf->root failed")
  }
  assert_true(jb.contains("\"leafport\":80") && !jb.contains("\"port\""))

  // Case C: Sibling isolation preserved — renaming `leafOnly` inside `mid/leaf` never touches `other/o.cue`
  let ren_c = parse_json_ok(
    srv_b.handle_json(
      make_req(
        4,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_leaf))])),
          ("position", lsp_pos(1, 17)),
          ("newName", JString("leafPriv")),
        ]),
      ),
    )[0],
  )
  let edit_c = ren_c.get("result").unwrap()
  let after_c = adv_verify_workspace_edit_parses(
    Map([
      (uri_root, root_src),
      (uri_mid, mid_src),
      (uri_leaf, leaf_src),
      (uri_other, other_src),
    ]),
    edit_c,
    false,
  )
  assert_true(after_c.get(uri_leaf).unwrap().contains("leafPriv: 2"))
  assert_eq(after_c.get(uri_other).unwrap(), other_src)
}

///|
test "lsp 3.17 R42: 3-level cross-layer nested member obj.cfg.port bidirectional rename & sibling isolation" {
  let mod_cue = "module: \"example.com/tri2@v0\"\n"
  let root_src = "package p\nobj: { cfg: {} }\n"
  let mid_src = "package p\nobj: { cfg: { port: int } }\nmref: obj.cfg.port\n"
  let leaf_src = "package p\nobj: { cfg: { port: 80 } }\nlref: obj.cfg.port\n"
  let other_src = "package p\nobj: { cfg: { port: 99 } }\noref: obj.cfg.port\n"
  let mem = @modsys.MemoryFs::from_files([
    ("/ws/cue.mod/module.cue", mod_cue),
    ("/ws/a.cue", root_src),
    ("/ws/mid/a.cue", mid_src),
    ("/ws/mid/leaf/a.cue", leaf_src),
    ("/ws/other/a.cue", other_src),
  ])
  let uri_root = "file:///ws/a.cue"
  let uri_mid = "file:///ws/mid/a.cue"
  let uri_leaf = "file:///ws/mid/leaf/a.cue"
  let uri_other = "file:///ws/other/a.cue"

  // Case A: Initiate rename from mid/a.cue -> updates BOTH mid AND mid/leaf (including mref & lref), leaving root & other intact
  let srv_a = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv_a, root_uri="file:///ws")
  let _ = did_open(srv_a, uri_mid, 1, mid_src)
  let _ = did_open(srv_a, uri_leaf, 1, leaf_src)
  let ren_a = parse_json_ok(
    srv_a.handle_json(
      make_req(
        2,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_mid))])),
          ("position", lsp_pos(1, 14)),
          ("newName", JString("newport")),
        ]),
      ),
    )[0],
  )
  let res_a = match ren_a.get("result") {
    Some(r) => r
    None => {
      let emsg = ren_a
        .get("error")
        .unwrap()
        .get("message")
        .unwrap()
        .as_string()
        .unwrap()
      fail("R42 Case A failed: \{emsg}")
    }
  }
  let after_a = adv_verify_workspace_edit_parses(
    Map([
      (uri_root, root_src),
      (uri_mid, mid_src),
      (uri_leaf, leaf_src),
      (uri_other, other_src),
    ]),
    res_a,
    false,
  )
  let mid_a = after_a.get(uri_mid).unwrap()
  let leaf_a = after_a.get(uri_leaf).unwrap()
  assert_true(
    mid_a.contains("obj: { cfg: { newport: int } }") &&
    mid_a.contains("mref: obj.cfg.newport"),
  )
  assert_true(
    leaf_a.contains("obj: { cfg: { newport: 80 } }") &&
    leaf_a.contains("lref: obj.cfg.newport"),
  )
  assert_eq(after_a.get(uri_root).unwrap(), root_src)
  assert_eq(after_a.get(uri_other).unwrap(), other_src)
  let ja = match @codec.export_json([root_src, mid_a, leaf_a]) {
    Ok(s) => s
    Err(_) => fail("eval R42 mid->leaf failed")
  }
  assert_true(
    ja.contains("\"newport\":80") &&
    ja.contains("\"mref\":80") &&
    ja.contains("\"lref\":80") &&
    !ja.contains("\"port\""),
  )

  // Case B: Initiate rename from mid/leaf/a.cue -> updates BOTH mid/leaf AND mid!
  let srv_b = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv_b, root_uri="file:///ws")
  let _ = did_open(srv_b, uri_leaf, 1, leaf_src)
  let ren_b = parse_json_ok(
    srv_b.handle_json(
      make_req(
        3,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_leaf))])),
          ("position", lsp_pos(1, 14)),
          ("newName", JString("leafport")),
        ]),
      ),
    )[0],
  )
  let after_b = adv_verify_workspace_edit_parses(
    Map([
      (uri_root, root_src),
      (uri_mid, mid_src),
      (uri_leaf, leaf_src),
      (uri_other, other_src),
    ]),
    ren_b.get("result").unwrap(),
    false,
  )
  let mid_b = after_b.get(uri_mid).unwrap()
  let leaf_b = after_b.get(uri_leaf).unwrap()
  assert_true(
    mid_b.contains("obj: { cfg: { leafport: int } }") &&
    mid_b.contains("mref: obj.cfg.leafport"),
  )
  assert_true(
    leaf_b.contains("obj: { cfg: { leafport: 80 } }") &&
    leaf_b.contains("lref: obj.cfg.leafport"),
  )
  assert_eq(after_b.get(uri_root).unwrap(), root_src)
  assert_eq(after_b.get(uri_other).unwrap(), other_src)
  let jb = match @codec.export_json([root_src, mid_b, leaf_b]) {
    Ok(s) => s
    Err(_) => fail("eval R42 leaf->mid failed")
  }
  assert_true(
    jb.contains("\"leafport\":80") &&
    jb.contains("\"mref\":80") &&
    jb.contains("\"lref\":80") &&
    !jb.contains("\"port\""),
  )

  // Case C: Sibling branch isolation — renaming `other/a.cue`'s `obj.cfg.port` touches ONLY `other/a.cue`
  let srv_c = @lsp.LspServer::new(fs=mem.to_module_fs(), root_uri="file:///ws")
  init_server(srv_c, root_uri="file:///ws")
  let _ = did_open(srv_c, uri_other, 1, other_src)
  let ren_c = parse_json_ok(
    srv_c.handle_json(
      make_req(
        4,
        "textDocument/rename",
        @lsp.JsonValue::obj([
          ("textDocument", @lsp.JsonValue::obj([("uri", JString(uri_other))])),
          ("position", lsp_pos(1, 14)),
          ("newName", JString("otherport")),
        ]),
      ),
    )[0],
  )
  let after_c = adv_verify_workspace_edit_parses(
    Map([
      (uri_root, root_src),
      (uri_mid, mid_src),
      (uri_leaf, leaf_src),
      (uri_other, other_src),
    ]),
    ren_c.get("result").unwrap(),
    false,
  )
  let other_c = after_c.get(uri_other).unwrap()
  assert_true(
    other_c.contains("obj: { cfg: { otherport: 99 } }") &&
    other_c.contains("oref: obj.cfg.otherport"),
  )
  assert_eq(after_c.get(uri_root).unwrap(), root_src)
  assert_eq(after_c.get(uri_mid).unwrap(), mid_src)
  assert_eq(after_c.get(uri_leaf).unwrap(), leaf_src)
}
