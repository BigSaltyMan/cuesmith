///|
/// Stateful pure-MoonBit LSP 3.17 / JSON-RPC 2.0 server engine supporting
/// incremental document synchronization, multi-file `cue.mod` overlays,
/// and 11 core IDE capabilities across all 3 MoonBit targets.
pub struct LspServer {
  backing_fs : @modsys.ModuleFs?
  mut root_uri : String?
  workspace_roots : Array[String]
  limits : @eval.EvalLimits
  frame_reader : FrameReader
  mut initialized : Bool
  mut initialized_notified : Bool
  mut shutdown_requested : Bool
  mut exited : Bool
  mut client_prepare_rename : Bool
  mut client_document_changes : Bool
  docs : Array[OpenDoc]
}

///|
/// Creates a new `LspServer` with optional backing filesystem, workspace
/// `root_uri`, evaluation resource limits, and maximum frame byte limit.
pub fn LspServer::new(
  fs? : @modsys.ModuleFs,
  root_uri? : String,
  limits? : @eval.EvalLimits,
  max_frame_bytes? : Int32,
) -> LspServer {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let eff_max_frame = max_frame_bytes.unwrap_or(DEFAULT_MAX_FRAME_BYTES)
  let roots : Array[String] = []
  match root_uri {
    Some(u) if !u.is_empty() => roots.push(mod_normalize_path(uri_to_path(u)))
    _ => ()
  }
  {
    backing_fs: fs,
    root_uri,
    workspace_roots: roots,
    limits: eff_limits,
    frame_reader: FrameReader::new(max_frame_bytes=eff_max_frame),
    initialized: false,
    initialized_notified: false,
    shutdown_requested: false,
    exited: false,
    client_prepare_rename: false,
    client_document_changes: false,
    docs: [],
  }
}

///|
/// Returns `true` after the client has sent an `exit` notification.
pub fn LspServer::should_exit(self : LspServer) -> Bool {
  self.exited
}

///|
/// Returns `0` iff `shutdown` was received before `exit`, and `1` otherwise.
pub fn LspServer::exit_code(self : LspServer) -> Int32 {
  if self.exited && self.shutdown_requested {
    0
  } else {
    1
  }
}

///|
/// Returns the URIs of all currently open documents in deterministic order.
pub fn LspServer::open_document_uris(self : LspServer) -> Array[String] {
  self.docs.map(fn(d) { d.uri })
}

///|
fn json_rpc_result(id : JsonValue, result : JsonValue) -> String {
  JsonValue::obj([("jsonrpc", JString("2.0")), ("id", id), ("result", result)]).stringify()
}

///|
fn json_rpc_error(id : JsonValue, code : Int32, message : String) -> String {
  JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("id", id),
    (
      "error",
      JsonValue::obj([
        ("code", JsonValue::int(code)),
        ("message", JString(message)),
      ]),
    ),
  ]).stringify()
}

///|
fn json_rpc_notification(method_name : String, params : JsonValue) -> String {
  JsonValue::obj([
    ("jsonrpc", JString("2.0")),
    ("method", JString(method_name)),
    ("params", params),
  ]).stringify()
}

///|
fn pos_to_json(pos : LspPosition) -> JsonValue {
  JsonValue::obj([
    ("line", JsonValue::int(pos.line)),
    ("character", JsonValue::int(pos.character)),
  ])
}

///|
fn range_to_json(range : LspRange) -> JsonValue {
  JsonValue::obj([
    ("start", pos_to_json(range.start)),
    ("end", pos_to_json(range.end)),
  ])
}

///|
fn location_to_json(loc : LspLocation) -> JsonValue {
  JsonValue::obj([
    ("uri", JString(loc.uri)),
    ("range", range_to_json(loc.range)),
  ])
}

///|
fn diag_to_json(diag : LspDiagnostic) -> JsonValue {
  JsonValue::obj([
    ("range", range_to_json(diag.range)),
    ("severity", JsonValue::int(diag.severity)),
    ("source", JString(diag.source)),
    ("message", JString(diag.message)),
  ])
}

///|
fn symbol_to_json(sym : LspDocumentSymbol) -> JsonValue {
  let pairs : Array[(String, JsonValue)] = [
    ("name", JString(sym.name)),
    ("detail", JString(sym.detail)),
    ("kind", JsonValue::int(sym.kind)),
    ("range", range_to_json(sym.range)),
    ("selectionRange", range_to_json(sym.selection_range)),
  ]
  if !sym.children.is_empty() {
    pairs.push(("children", JArray(sym.children.map(symbol_to_json))))
  }
  JsonValue::obj(pairs)
}

///|
fn completion_item_to_json(item : LspCompletionItem) -> JsonValue {
  let pairs : Array[(String, JsonValue)] = [
    ("label", JString(item.label)),
    ("kind", JsonValue::int(item.kind)),
    ("detail", JString(item.detail)),
    ("insertText", JString(item.insert_text)),
    ("sortText", JString(item.sort_text)),
  ]
  if !item.documentation.is_empty() {
    pairs.push(
      (
        "documentation",
        JsonValue::obj([
          ("kind", JString("markdown")),
          ("value", JString(item.documentation)),
        ]),
      ),
    )
  }
  JsonValue::obj(pairs)
}

///|
fn parse_lsp_position(val : JsonValue) -> LspPosition? {
  let line = match val.get("line") {
    Some(v) =>
      match v.as_int32() {
        Some(n) if n >= 0 => n
        _ => return None
      }
    None => return None
  }
  let character = match val.get("character") {
    Some(v) =>
      match v.as_int32() {
        Some(n) if n >= 0 => n
        _ => return None
      }
    None => return None
  }
  Some({ line, character, })
}

///|
fn parse_lsp_range(val : JsonValue) -> LspRange? {
  let start = match val.get("start") {
    Some(v) =>
      match parse_lsp_position(v) {
        Some(p) => p
        None => return None
      }
    None => return None
  }
  let end = match val.get("end") {
    Some(v) =>
      match parse_lsp_position(v) {
        Some(p) => p
        None => return None
      }
    None => return None
  }
  Some({ start, end, })
}

///|
fn parse_strict_lsp_range(val : JsonValue) -> LspRange? {
  match parse_lsp_range(val) {
    Some(r) => if pos_le(r.start, r.end) { Some(r) } else { None }
    None => None
  }
}

///|
fn parse_text_document_uri(params : JsonValue) -> String? {
  match params.get("textDocument") {
    Some(td) =>
      match td.get("uri") {
        Some(u) => u.as_string()
        None => None
      }
    None => None
  }
}

///|
fn LspServer::find_doc_index(self : LspServer, uri : String) -> Int32? {
  for i, doc in self.docs {
    if doc.uri == uri {
      return Some(i)
    }
  }
  None
}

///|
fn LspServer::find_doc(self : LspServer, uri : String) -> OpenDoc? {
  match self.find_doc_index(uri) {
    Some(i) => Some(self.docs[i])
    None => None
  }
}

///|
const LSP_MAX_OPEN_DOCS : Int32 = 64

///|
const LSP_MAX_TOTAL_OPEN_BYTES : Int64 = 16L * 1024L * 1024L

///|
const LSP_MAX_CONTENT_CHANGES : Int32 = 1024

///|
const LSP_MAX_CHANGE_WORK_BYTES : Int64 = 32L * 1024L * 1024L

///|
fn lsp_utf8_byte_len64(s : String) -> Int64 {
  let mut total : Int64 = 0L
  let mut i : Int32 = 0
  let n : Int32 = s.length()
  while i < n {
    let (u8, u16, _) = decode_utf16_step(s, i)
    total += u8.to_int64()
    i += u16
  }
  total
}

///|
fn LspServer::other_open_docs_bytes(
  self : LspServer,
  exclude_uri : String,
) -> Int64 {
  let mut total : Int64 = 0L
  for doc in self.docs {
    if doc.uri != exclude_uri {
      total += lsp_utf8_byte_len64(doc.text)
    }
  }
  total
}

///|
fn LspServer::check_doc_budget(
  self : LspServer,
  uri : String,
  candidate_text : String,
) -> Result[Unit, String] {
  let doc_bytes = lsp_utf8_byte_len64(candidate_text)
  let single_limit = self.limits.max_source_bytes.to_int64()
  if doc_bytes > single_limit {
    return Err(
      "document '\{uri}' size (\{doc_bytes} UTF-8 bytes) exceeds max_source_bytes (\{single_limit})",
    )
  }
  let is_existing = self.find_doc_index(uri) is Some(_)
  let next_count = if is_existing {
    self.docs.length()
  } else {
    self.docs.length() + 1
  }
  if next_count > LSP_MAX_OPEN_DOCS {
    return Err(
      "open document count (\{next_count}) exceeds limit (\{LSP_MAX_OPEN_DOCS})",
    )
  }
  let total_bytes = self.other_open_docs_bytes(uri) + doc_bytes
  if total_bytes > LSP_MAX_TOTAL_OPEN_BYTES {
    return Err(
      "cumulative open document bytes (\{total_bytes}) exceed limit (\{LSP_MAX_TOTAL_OPEN_BYTES})",
    )
  }
  Ok(())
}

///|
fn is_reversed_lsp_range(r : LspRange) -> Bool {
  r.start.line > r.end.line ||
  (r.start.line == r.end.line && r.start.character > r.end.character)
}

///|
fn LspServer::terminate_invalid_session(
  self : LspServer,
  reason : String,
) -> Array[String] {
  self.docs.clear()
  self.exited = true
  self.shutdown_requested = false
  let msg = "CueSmith LSP session terminated: \{reason}. Re-initialize the LSP session to resynchronize open documents."
  [
    json_rpc_notification(
      "window/showMessage",
      JsonValue::obj([("type", JsonValue::int(1)), ("message", JString(msg))]),
    ),
  ]
}

///|
fn LspServer::upsert_doc(
  self : LspServer,
  uri : String,
  version : Int32,
  text : String,
) -> OpenDoc {
  let path = uri_to_path(uri)
  let norm_path = mod_normalize_path(path)
  let doc : OpenDoc = {
    uri,
    path,
    norm_path,
    version,
    text,
    line_index: LineIndex::new(text),
  }
  match self.find_doc_index(uri) {
    Some(i) => self.docs[i] = doc
    None => self.docs.push(doc)
  }
  doc
}

///|
fn LspServer::remove_doc(self : LspServer, uri : String) -> Bool {
  match self.find_doc_index(uri) {
    Some(idx) => {
      let next : Array[OpenDoc] = []
      for i, d in self.docs {
        if i != idx {
          next.push(d)
        }
      }
      self.docs.clear()
      for d in next {
        self.docs.push(d)
      }
      true
    }
    None => false
  }
}

///|
fn publish_diagnostics_payload(
  uri : String,
  diags : Array[LspDiagnostic],
  version : Int32?,
) -> String {
  let pairs : Array[(String, JsonValue)] = [
    ("uri", JString(uri)),
    ("diagnostics", JArray(diags.map(diag_to_json))),
  ]
  match version {
    Some(v) => pairs.push(("version", JsonValue::int(v)))
    None => ()
  }
  json_rpc_notification(
    "textDocument/publishDiagnostics",
    JsonValue::obj(pairs),
  )
}

///|
fn LspServer::collect_diagnostics_notifications(
  self : LspServer,
  primary_doc : OpenDoc?,
  cleared_uri : String?,
) -> Array[String] {
  let by_uri : Map[String, Array[LspDiagnostic]] = Map([])
  let uri_order : Array[String] = []
  let record_uri = fn(uri : String, diags : Array[LspDiagnostic]) {
    if !by_uri.contains(uri) {
      uri_order.push(uri)
      by_uri.set(uri, diags.copy())
    } else {
      let existing = by_uri.get(uri).unwrap()
      for d in diags {
        if !existing.contains(d) {
          existing.push(d)
        }
      }
    }
  }
  match cleared_uri {
    Some(cu) => {
      uri_order.push(cu)
      by_uri.set(cu, [])
    }
    None => ()
  }
  match primary_doc {
    Some(doc) => {
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      for pair in analyzed.diagnostics_by_uri {
        record_uri(pair.0, pair.1)
      }
    }
    None => ()
  }
  // Re-analyze all other open docs (siblings / importers) so diagnostics stay fresh
  for other in self.docs {
    match primary_doc {
      Some(p) if p.uri == other.uri => continue
      _ => ()
    }
    let analyzed = analyze_document(
      other,
      self.docs,
      self.backing_fs,
      self.limits,
    )
    for pair in analyzed.diagnostics_by_uri {
      if pair.0 == other.uri {
        // Ensure open doc always gets its own authoritative diagnostic list
        if !by_uri.contains(other.uri) {
          uri_order.push(other.uri)
        }
        by_uri.set(other.uri, pair.1)
      } else {
        record_uri(pair.0, pair.1)
      }
    }
  }
  let out : Array[String] = []
  for u in uri_order {
    let diags = by_uri.get(u).unwrap_or([])
    let ver = match self.find_doc(u) {
      Some(d) => Some(d.version)
      None => None
    }
    out.push(publish_diagnostics_payload(u, diags, ver))
  }
  out
}

///|
fn text_edit_to_json(edit : LspTextEdit) -> JsonValue {
  JsonValue::obj([
    ("range", range_to_json(edit.range)),
    ("newText", JString(edit.new_text)),
  ])
}

///|
fn workspace_edit_to_json(
  edit : LspWorkspaceEdit,
  use_document_changes : Bool,
) -> JsonValue {
  if use_document_changes {
    let doc_edits = edit.document_changes.map(fn(de) {
      let ver_json : JsonValue = match de.version {
        Some(v) => JsonValue::int(v)
        None => JNull
      }
      JsonValue::obj([
        (
          "textDocument",
          JsonValue::obj([("uri", JString(de.uri)), ("version", ver_json)]),
        ),
        ("edits", JArray(de.edits.map(text_edit_to_json))),
      ])
    })
    JsonValue::obj([("documentChanges", JArray(doc_edits))])
  } else {
    let change_pairs = edit.changes.map(fn(pair) {
      (pair.0, JArray(pair.1.map(text_edit_to_json)))
    })
    JsonValue::obj([("changes", JsonValue::obj(change_pairs))])
  }
}

///|
fn workspace_symbol_to_json(sym : LspWorkspaceSymbol) -> JsonValue {
  let pairs : Array[(String, JsonValue)] = [
    ("name", JString(sym.name)),
    ("kind", JsonValue::int(sym.kind)),
    ("location", location_to_json(sym.location)),
  ]
  if !sym.container_name.is_empty() {
    pairs.push(("containerName", JString(sym.container_name)))
  }
  JsonValue::obj(pairs)
}

///|
fn LspServer::effective_workspace_roots(self : LspServer) -> Array[String] {
  if !self.workspace_roots.is_empty() {
    return self.workspace_roots
  }
  match self.root_uri {
    Some(u) if !u.is_empty() => [mod_normalize_path(uri_to_path(u))]
    _ => []
  }
}

///|
fn LspServer::apply_initialize_params(
  self : LspServer,
  params : JsonValue,
) -> Unit {
  self.client_prepare_rename = false
  self.client_document_changes = false
  match params.get("capabilities") {
    Some(caps) => {
      match caps.get("textDocument") {
        Some(td) =>
          match td.get("rename") {
            Some(r) =>
              match r.get("prepareSupport") {
                Some(JBool(true)) => self.client_prepare_rename = true
                _ => ()
              }
            None => ()
          }
        None => ()
      }
      match caps.get("workspace") {
        Some(ws) =>
          match ws.get("workspaceEdit") {
            Some(we) =>
              match we.get("documentChanges") {
                Some(JBool(true)) => self.client_document_changes = true
                _ => ()
              }
            None => ()
          }
        None => ()
      }
    }
    None => ()
  }

  let explicit_roots : Array[String] = []
  let mut first_uri : String? = None
  match params.get("workspaceFolders") {
    Some(JArray(folders)) =>
      for folder in folders {
        match folder.get("uri") {
          Some(JString(u)) if !u.is_empty() => {
            if first_uri is None {
              first_uri = Some(u)
            }
            explicit_roots.push(mod_normalize_path(uri_to_path(u)))
          }
          _ => ()
        }
      }
    _ => ()
  }
  if explicit_roots.is_empty() {
    match params.get("rootUri") {
      Some(JString(u)) if !u.is_empty() => {
        first_uri = Some(u)
        explicit_roots.push(mod_normalize_path(uri_to_path(u)))
      }
      _ =>
        match params.get("rootPath") {
          Some(JString(p)) if !p.is_empty() => {
            first_uri = Some(path_to_uri(p))
            explicit_roots.push(mod_normalize_path(p))
          }
          _ => ()
        }
    }
  }
  if !explicit_roots.is_empty() {
    self.workspace_roots.clear()
    for r in explicit_roots {
      if !self.workspace_roots.contains(r) {
        self.workspace_roots.push(r)
      }
    }
    if first_uri is Some(u) {
      self.root_uri = Some(u)
    }
  }
}

///|
fn initialize_result_json(server : LspServer) -> JsonValue {
  let rename_cap : JsonValue = if server.client_prepare_rename {
    JsonValue::obj([("prepareProvider", JBool(true))])
  } else {
    JBool(true)
  }
  let semantic_legend = JsonValue::obj([
    ("tokenTypes", JArray(semantic_token_types().map(fn(s) { JString(s) }))),
    (
      "tokenModifiers",
      JArray(semantic_token_modifiers().map(fn(s) { JString(s) })),
    ),
  ])
  let capabilities = JsonValue::obj([
    (
      "textDocumentSync",
      JsonValue::obj([
        ("openClose", JBool(true)),
        ("change", JsonValue::int(2)), // Incremental
        ("save", JsonValue::obj([("includeText", JBool(true))])),
      ]),
    ),
    ("hoverProvider", JBool(true)),
    ("definitionProvider", JBool(true)),
    ("referencesProvider", JBool(true)),
    ("documentSymbolProvider", JBool(true)),
    ("workspaceSymbolProvider", JBool(true)),
    (
      "completionProvider",
      JsonValue::obj([
        ("triggerCharacters", JArray([JString("."), JString("#")])),
        ("resolveProvider", JBool(false)),
      ]),
    ),
    ("documentFormattingProvider", JBool(true)),
    ("codeActionProvider", JBool(true)),
    ("inlayHintProvider", JBool(true)),
    ("renameProvider", rename_cap),
    (
      "semanticTokensProvider",
      JsonValue::obj([
        ("legend", semantic_legend),
        ("range", JBool(true)),
        ("full", JsonValue::obj([("delta", JBool(false))])),
      ]),
    ),
  ])
  JsonValue::obj([
    ("capabilities", capabilities),
    (
      "serverInfo",
      JsonValue::obj([
        ("name", JString("cuesmith-lsp")),
        ("version", JString("0.3.3")),
      ]),
    ),
  ])
}

///|
fn is_valid_jsonrpc_id(val : JsonValue) -> Bool {
  match val {
    JNull | JString(_) | JNumber(_) => true
    _ => false
  }
}

///|
fn full_document_range(doc : OpenDoc) -> LspRange {
  let end_pos = doc.line_index.offset_to_position(doc.line_index.total_utf8)
  { start: { line: 0, character: 0, }, end: end_pos, }
}

///|
fn code_action_only_allows(params : JsonValue, kind : String) -> Bool {
  match params.get("context") {
    Some(ctx) =>
      match ctx.get("only") {
        Some(JArray(allowed)) if !allowed.is_empty() => {
          for item in allowed {
            match item.as_string() {
              Some(prefix) =>
                if kind == prefix || kind.has_prefix(prefix + ".") {
                  return true
                }
              None => ()
            }
          }
          false
        }
        _ => true
      }
    None => true
  }
}

///|
fn make_document_code_action(
  title : String,
  kind : String,
  uri : String,
  range : LspRange,
  new_text : String,
) -> JsonValue {
  JsonValue::obj([
    ("title", JString(title)),
    ("kind", JString(kind)),
    (
      "edit",
      JsonValue::obj([
        (
          "changes",
          JsonValue::obj([
            (
              uri,
              JArray([
                JsonValue::obj([
                  ("range", range_to_json(range)),
                  ("newText", JString(new_text)),
                ]),
              ]),
            ),
          ]),
        ),
      ]),
    ),
  ])
}

///|
fn LspServer::handle_notification(
  self : LspServer,
  method_name : String,
  params : JsonValue,
) -> Array[String] {
  if self.exited {
    return []
  }
  if method_name == "exit" {
    self.exited = true
    return []
  }
  if !self.initialized || self.shutdown_requested {
    return []
  }
  match method_name {
    "initialized" => {
      self.initialized_notified = true
      []
    }
    "textDocument/didOpen" => {
      let td = match params.get("textDocument") {
        Some(v) => v
        None => return []
      }
      let uri = match td.get("uri") {
        Some(v) =>
          match v.as_string() {
            Some(s) => s
            None => return []
          }
        None => return []
      }
      let text = match td.get("text") {
        Some(v) =>
          match v.as_string() {
            Some(s) => s
            None => return []
          }
        None => return []
      }
      let version = match td.get("version") {
        Some(v) => v.as_int32().unwrap_or(0)
        None => 0
      }
      match self.check_doc_budget(uri, text) {
        Ok(_) => ()
        Err(reason) =>
          return self.terminate_invalid_session("resource limit: \{reason}")
      }
      let doc = self.upsert_doc(uri, version, text)
      self.collect_diagnostics_notifications(Some(doc), None)
    }
    "textDocument/didChange" => {
      let td = match params.get("textDocument") {
        Some(v) => v
        None => return []
      }
      let uri = match td.get("uri") {
        Some(v) =>
          match v.as_string() {
            Some(s) => s
            None => return []
          }
        None => return []
      }
      let existing = match self.find_doc(uri) {
        Some(d) => d
        None => return []
      }
      let version = match td.get("version") {
        Some(v) => v.as_int32().unwrap_or(existing.version)
        None => existing.version
      }
      let changes = match params.get("contentChanges") {
        Some(v) =>
          match v.as_array() {
            Some(arr) => arr
            None =>
              return self.terminate_invalid_session(
                "invalid didChange for '\{uri}': contentChanges must be an array",
              )
          }
        None =>
          return self.terminate_invalid_session(
            "invalid didChange for '\{uri}': missing contentChanges array",
          )
      }
      if changes.length() > LSP_MAX_CONTENT_CHANGES {
        return self.terminate_invalid_session(
          "resource limit: didChange contentChanges count (\{changes.length()}) exceeds limit (\{LSP_MAX_CONTENT_CHANGES})",
        )
      }
      let single_limit = self.limits.max_source_bytes.to_int64()
      let other_bytes = self.other_open_docs_bytes(uri)
      let mut cur_text = existing.text
      let mut cur_bytes = lsp_utf8_byte_len64(cur_text)
      let mut work_bytes : Int64 = 0L
      for ch in changes {
        let new_text = match ch.get("text") {
          Some(v) =>
            match v.as_string() {
              Some(s) => s
              None =>
                return self.terminate_invalid_session(
                  "invalid didChange for '\{uri}': contentChange 'text' must be a string",
                )
            }
          None =>
            return self.terminate_invalid_session(
              "invalid didChange for '\{uri}': contentChange missing 'text'",
            )
        }
        let range_opt = match ch.get("range") {
          Some(JNull) | None => None
          Some(rv) =>
            match parse_lsp_range(rv) {
              Some(r) =>
                if is_reversed_lsp_range(r) {
                  return self.terminate_invalid_session(
                    "invalid didChange for '\{uri}': contentChange range start exceeds end",
                  )
                } else {
                  Some(r)
                }
              None =>
                return self.terminate_invalid_session(
                  "invalid didChange for '\{uri}': malformed contentChange range",
                )
            }
        }
        let new_bytes = lsp_utf8_byte_len64(new_text)
        if new_bytes > single_limit {
          return self.terminate_invalid_session(
            "resource limit: document '\{uri}' change text (\{new_bytes} UTF-8 bytes) exceeds max_source_bytes (\{single_limit})",
          )
        }
        match range_opt {
          None => {
            work_bytes += new_bytes
            if work_bytes > LSP_MAX_CHANGE_WORK_BYTES {
              return self.terminate_invalid_session(
                "resource limit: didChange cumulative processed bytes (\{work_bytes}) exceed limit (\{LSP_MAX_CHANGE_WORK_BYTES})",
              )
            }
            if other_bytes + new_bytes > LSP_MAX_TOTAL_OPEN_BYTES {
              return self.terminate_invalid_session(
                "resource limit: cumulative open document bytes (\{other_bytes + new_bytes}) exceed limit (\{LSP_MAX_TOTAL_OPEN_BYTES})",
              )
            }
            cur_text = new_text
            cur_bytes = new_bytes
          }
          Some(_) => {
            work_bytes += cur_bytes + new_bytes
            if work_bytes > LSP_MAX_CHANGE_WORK_BYTES {
              return self.terminate_invalid_session(
                "resource limit: didChange cumulative processed bytes (\{work_bytes}) exceed limit (\{LSP_MAX_CHANGE_WORK_BYTES})",
              )
            }
            let next_text = apply_text_change(cur_text, range_opt, new_text)
            let next_bytes = lsp_utf8_byte_len64(next_text)
            if next_bytes > single_limit {
              return self.terminate_invalid_session(
                "resource limit: document '\{uri}' size (\{next_bytes} UTF-8 bytes) exceeds max_source_bytes (\{single_limit})",
              )
            }
            if other_bytes + next_bytes > LSP_MAX_TOTAL_OPEN_BYTES {
              return self.terminate_invalid_session(
                "resource limit: cumulative open document bytes (\{other_bytes + next_bytes}) exceed limit (\{LSP_MAX_TOTAL_OPEN_BYTES})",
              )
            }
            cur_text = next_text
            cur_bytes = next_bytes
          }
        }
      }
      match self.check_doc_budget(uri, cur_text) {
        Ok(_) => ()
        Err(reason) =>
          return self.terminate_invalid_session("resource limit: \{reason}")
      }
      let doc = self.upsert_doc(uri, version, cur_text)
      self.collect_diagnostics_notifications(Some(doc), None)
    }
    "textDocument/didSave" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return []
      }
      let doc = match (params.get("text"), self.find_doc(uri)) {
        (Some(JNull), Some(d)) => d
        (Some(JNull), None) => return []
        (Some(tv), existing) =>
          match tv.as_string() {
            Some(new_text) => {
              match self.check_doc_budget(uri, new_text) {
                Ok(_) => ()
                Err(reason) =>
                  return self.terminate_invalid_session(
                    "resource limit: \{reason}",
                  )
              }
              let ver = match existing {
                Some(d) => d.version
                None => 0
              }
              self.upsert_doc(uri, ver, new_text)
            }
            None =>
              match existing {
                Some(_) =>
                  return self.terminate_invalid_session(
                    "invalid didSave for '\{uri}': 'text' must be a string",
                  )
                None => return []
              }
          }
        (None, Some(d)) => d
        (None, None) => return []
      }
      self.collect_diagnostics_notifications(Some(doc), None)
    }
    "textDocument/didClose" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return []
      }
      let _ = self.remove_doc(uri)
      self.collect_diagnostics_notifications(None, Some(uri))
    }
    _ => []
  }
}

///|
fn LspServer::handle_request(
  self : LspServer,
  id : JsonValue,
  method_name : String,
  params : JsonValue,
) -> Array[String] {
  if self.exited {
    return [
      json_rpc_error(
        id, -32600, "server session has terminated; re-initialize a new LSP session",
      ),
    ]
  }
  if self.shutdown_requested {
    return [json_rpc_error(id, -32600, "server has received shutdown request")]
  }
  if method_name == "initialize" {
    if self.initialized {
      return [json_rpc_error(id, -32600, "server is already initialized")]
    }
    self.apply_initialize_params(params)
    self.initialized = true
    return [json_rpc_result(id, initialize_result_json(self))]
  }
  if !self.initialized {
    return [json_rpc_error(id, -32002, "server not initialized")]
  }
  if method_name == "shutdown" {
    self.shutdown_requested = true
    return [json_rpc_result(id, JNull)]
  }
  match method_name {
    "textDocument/hover" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let pos = match params.get("position") {
        Some(pv) =>
          match parse_lsp_position(pv) {
            Some(p) => p
            None => return [json_rpc_error(id, -32602, "invalid position")]
          }
        None => return [json_rpc_error(id, -32602, "missing position")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JNull)]
      }
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      match hover_at_position(doc, analyzed, pos, self.limits) {
        Some(md) =>
          [
            json_rpc_result(
              id,
              JsonValue::obj([
                (
                  "contents",
                  JsonValue::obj([
                    ("kind", JString("markdown")),
                    ("value", JString(md)),
                  ]),
                ),
              ]),
            ),
          ]
        None => [json_rpc_result(id, JNull)]
      }
    }
    "textDocument/definition" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let pos = match params.get("position") {
        Some(pv) =>
          match parse_lsp_position(pv) {
            Some(p) => p
            None => return [json_rpc_error(id, -32602, "invalid position")]
          }
        None => return [json_rpc_error(id, -32602, "missing position")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JArray([]))]
      }
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      let locs = definition_at_position(doc, analyzed, pos)
      [json_rpc_result(id, JArray(locs.map(location_to_json)))]
    }
    "textDocument/references" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let pos = match params.get("position") {
        Some(pv) =>
          match parse_lsp_position(pv) {
            Some(p) => p
            None => return [json_rpc_error(id, -32602, "invalid position")]
          }
        None => return [json_rpc_error(id, -32602, "missing position")]
      }
      let include_decl = match params.get("context") {
        Some(ctx) =>
          match ctx.get("includeDeclaration") {
            Some(JBool(b)) => b
            Some(_) =>
              return [
                json_rpc_error(id, -32602, "invalid context.includeDeclaration"),
              ]
            None => true
          }
        None => true
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JArray([]))]
      }
      let ws_roots = self.effective_workspace_roots()
      let req_budget = RefRequestBudget::new(self.limits)
      let budgeted_fs = wrap_backing_fs_for_refs(
        self.backing_fs,
        ws_roots,
        doc.norm_path,
        req_budget,
      )
      let analyzed = analyze_document(doc, self.docs, budgeted_fs, self.limits)
      if req_budget.exhausted {
        return [
          json_rpc_error(
            id, -32803, "references workspace scan exceeded resource budget",
          ),
        ]
      }
      match
        references_at_position_checked(
          doc,
          self.docs,
          budgeted_fs,
          analyzed,
          pos,
          include_decl,
          ws_roots,
          self.limits,
          req_budget,
        ) {
        Ok(locs) => [json_rpc_result(id, JArray(locs.map(location_to_json)))]
        Err(req_err) => {
          let code : Int32 = match req_err.kind {
            InvalidParams => -32602
            RequestFailed => -32803
            ContentModified => -32801
          }
          [json_rpc_error(id, code, req_err.message)]
        }
      }
    }
    "textDocument/documentSymbol" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JArray([]))]
      }
      match @syntax.parse_file(doc.text) {
        Ok(ast) => {
          let unit : ParsedDocUnit = {
            uri: doc.uri,
            norm_path: doc.norm_path,
            source: doc.text,
            line_index: doc.line_index,
            ast,
            comments: [],
            code_lines: Map([]),
            imports: [],
          }
          let syms = document_symbols(unit)
          [json_rpc_result(id, JArray(syms.map(symbol_to_json)))]
        }
        Err(_) => [json_rpc_result(id, JArray([]))]
      }
    }
    "textDocument/completion" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let pos = match params.get("position") {
        Some(pv) =>
          match parse_lsp_position(pv) {
            Some(p) => p
            None => return [json_rpc_error(id, -32602, "invalid position")]
          }
        None => return [json_rpc_error(id, -32602, "missing position")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None =>
          return [
            json_rpc_result(
              id,
              JsonValue::obj([
                ("isIncomplete", JBool(false)),
                ("items", JArray([])),
              ]),
            ),
          ]
      }
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      let items = completions_at_position(doc, analyzed, pos, self.limits)
      [
        json_rpc_result(
          id,
          JsonValue::obj([
            ("isIncomplete", JBool(false)),
            ("items", JArray(items.map(completion_item_to_json))),
          ]),
        ),
      ]
    }
    "textDocument/formatting" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JArray([]))]
      }
      match compute_format_replacement(doc) {
        Some(formatted) => {
          let full_range = full_document_range(doc)
          [
            json_rpc_result(
              id,
              JArray([
                JsonValue::obj([
                  ("range", range_to_json(full_range)),
                  ("newText", JString(formatted)),
                ]),
              ]),
            ),
          ]
        }
        None => [json_rpc_result(id, JArray([]))]
      }
    }
    "textDocument/codeAction" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JArray([]))]
      }
      let full_range = full_document_range(doc)
      let actions : Array[JsonValue] = []
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      if code_action_only_allows(params, "quickfix") {
        match compute_trim_replacement(doc, analyzed, self.limits) {
          Some(trimmed) =>
            actions.push(
              make_document_code_action(
                "Trim redundant fields",
                "quickfix",
                doc.uri,
                full_range,
                trimmed,
              ),
            )
          None => ()
        }
        match compute_format_replacement(doc) {
          Some(formatted) =>
            actions.push(
              make_document_code_action(
                "Format CUE document",
                "quickfix",
                doc.uri,
                full_range,
                formatted,
              ),
            )
          None => ()
        }
      }
      [json_rpc_result(id, JArray(actions))]
    }
    "textDocument/inlayHint" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let range = match params.get("range") {
        Some(rv) =>
          match parse_lsp_range(rv) {
            Some(r) => r
            None => return [json_rpc_error(id, -32602, "invalid range")]
          }
        None => return [json_rpc_error(id, -32602, "missing range")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JArray([]))]
      }
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      let hints = inlay_hints_in_range(doc, analyzed, range, self.limits)
      [json_rpc_result(id, JArray(hints.map(inlay_hint_to_json)))]
    }
    "workspace/symbol" => {
      let query = match params.get("query") {
        Some(v) =>
          match v.as_string() {
            Some(s) => s
            None =>
              return [json_rpc_error(id, -32602, "query must be a string")]
          }
        None => return [json_rpc_error(id, -32602, "missing query")]
      }
      let syms = workspace_symbols(
        query,
        self.docs,
        self.backing_fs,
        self.effective_workspace_roots(),
        self.limits,
      )
      [json_rpc_result(id, JArray(syms.map(workspace_symbol_to_json)))]
    }
    "textDocument/prepareRename" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let pos = match params.get("position") {
        Some(pv) =>
          match parse_lsp_position(pv) {
            Some(p) => p
            None => return [json_rpc_error(id, -32602, "invalid position")]
          }
        None => return [json_rpc_error(id, -32602, "missing position")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None => return [json_rpc_result(id, JNull)]
      }
      match
        prepare_rename_at_position(
          doc,
          self.docs,
          self.backing_fs,
          self.effective_workspace_roots(),
          pos,
          self.limits,
        ) {
        Some(res) =>
          [
            json_rpc_result(
              id,
              JsonValue::obj([
                ("range", range_to_json(res.range)),
                ("placeholder", JString(res.placeholder)),
              ]),
            ),
          ]
        None => [json_rpc_result(id, JNull)]
      }
    }
    "textDocument/rename" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let pos = match params.get("position") {
        Some(pv) =>
          match parse_lsp_position(pv) {
            Some(p) => p
            None => return [json_rpc_error(id, -32602, "invalid position")]
          }
        None => return [json_rpc_error(id, -32602, "missing position")]
      }
      let new_name = match params.get("newName") {
        Some(nv) =>
          match nv.as_string() {
            Some(s) => s
            None =>
              return [json_rpc_error(id, -32602, "newName must be a string")]
          }
        None => return [json_rpc_error(id, -32602, "missing newName")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None =>
          return [
            json_rpc_error(id, -32803, "target document is not open: \{uri}"),
          ]
      }
      match params.get("textDocument") {
        Some(td) =>
          match td.get("version") {
            Some(JNull) | None => ()
            Some(vv) =>
              match vv.as_int32() {
                Some(v) =>
                  if v != doc.version {
                    return [
                      json_rpc_error(
                        id,
                        -32801,
                        "document version mismatch: expected \{doc.version}, got \{v}",
                      ),
                    ]
                  }
                None =>
                  return [
                    json_rpc_error(
                      id, -32602, "textDocument.version must be an integer",
                    ),
                  ]
              }
          }
        None => ()
      }
      match
        rename_at_position(
          doc,
          self.docs,
          self.backing_fs,
          self.effective_workspace_roots(),
          pos,
          new_name,
          self.limits,
        ) {
        Ok(edit) =>
          [
            json_rpc_result(
              id,
              workspace_edit_to_json(edit, self.client_document_changes),
            ),
          ]
        Err(err) => {
          let code : Int32 = match err.kind {
            InvalidParams => -32602
            ContentModified => -32801
            RequestFailed => -32803
          }
          [json_rpc_error(id, code, err.message)]
        }
      }
    }
    "textDocument/semanticTokens/full" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None =>
          return [json_rpc_result(id, JsonValue::obj([("data", JArray([]))]))]
      }
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      match semantic_tokens_full(doc, analyzed, limits=self.limits) {
        Ok(data) =>
          [
            json_rpc_result(
              id,
              JsonValue::obj([("data", JArray(data.map(JsonValue::int)))]),
            ),
          ]
        Err(msg) => [json_rpc_error(id, -32803, msg)]
      }
    }
    "textDocument/semanticTokens/range" => {
      let uri = match parse_text_document_uri(params) {
        Some(u) => u
        None => return [json_rpc_error(id, -32602, "missing textDocument.uri")]
      }
      let range = match params.get("range") {
        Some(rv) =>
          match parse_strict_lsp_range(rv) {
            Some(r) => r
            None =>
              return [json_rpc_error(id, -32602, "invalid or reversed range")]
          }
        None => return [json_rpc_error(id, -32602, "missing range")]
      }
      let doc = match self.find_doc(uri) {
        Some(d) => d
        None =>
          return [json_rpc_result(id, JsonValue::obj([("data", JArray([]))]))]
      }
      let analyzed = analyze_document(
        doc,
        self.docs,
        self.backing_fs,
        self.limits,
      )
      match semantic_tokens_range(doc, analyzed, range, limits=self.limits) {
        Ok(data) =>
          [
            json_rpc_result(
              id,
              JsonValue::obj([("data", JArray(data.map(JsonValue::int)))]),
            ),
          ]
        Err(msg) => [json_rpc_error(id, -32803, msg)]
      }
    }
    _ => [json_rpc_error(id, -32601, "method not found: \{method_name}")]
  }
}

///|
fn inlay_hint_to_json(hint : LspInlayHint) -> JsonValue {
  JsonValue::obj([
    ("position", pos_to_json(hint.position)),
    ("label", JString(hint.label)),
    ("kind", JsonValue::int(hint.kind)),
    ("paddingLeft", JBool(hint.padding_left)),
    ("paddingRight", JBool(hint.padding_right)),
  ])
}

///|
/// Processes a single decoded JSON-RPC 2.0 payload string and returns all
/// JSON-RPC response and notification strings to send back to the client.
pub fn LspServer::handle_json(
  self : LspServer,
  payload : String,
) -> Array[String] {
  let root = match parse_json_classified(payload) {
    Ok(v) => v
    Err(SyntaxFailure(msg)) =>
      return [json_rpc_error(JNull, -32700, "parse error: \{msg}")]
    Err(ResourceFailure(msg)) => {
      let err_resp = json_rpc_error(JNull, -32700, "parse error: \{msg}")
      if self.docs.is_empty() {
        return [err_resp]
      }
      let out : Array[String] = [err_resp]
      for notif in self.terminate_invalid_session("JSON resource limit: \{msg}") {
        out.push(notif)
      }
      return out
    }
  }
  match root {
    JObject(_) => ()
    _ => return [json_rpc_error(JNull, -32600, "invalid JSON-RPC request")]
  }
  let has_id = root.get("id") is Some(_)
  let id_val = match root.get("id") {
    Some(v) =>
      if is_valid_jsonrpc_id(v) {
        v
      } else {
        return [json_rpc_error(JNull, -32600, "invalid request id")]
      }
    None => JNull
  }
  match root.get("jsonrpc") {
    Some(JString("2.0")) => ()
    _ =>
      return [
        json_rpc_error(
          if has_id {
            id_val
          } else {
            JNull
          },
          -32600,
          "invalid or missing jsonrpc version",
        ),
      ]
  }
  let method_name = match root.get("method") {
    Some(JString(m)) if !m.is_empty() => m
    _ =>
      return [
        json_rpc_error(
          if has_id {
            id_val
          } else {
            JNull
          },
          -32600,
          "invalid or missing method",
        ),
      ]
  }
  let params = root.get("params").unwrap_or(JObject([]))
  if has_id && id_val != JNull {
    self.handle_request(id_val, method_name, params)
  } else if has_id {
    // Request explicitly sent with `"id": null`
    self.handle_request(JNull, method_name, params)
  } else {
    self.handle_notification(method_name, params)
  }
}

///|
/// Feeds raw incoming transport bytes into the frame reader, processes every
/// complete JSON-RPC frame through `handle_json`, and returns framed response bytes.
pub fn LspServer::feed_bytes(
  self : LspServer,
  chunk : Bytes,
) -> Result[Array[Bytes], LspTransportError] {
  let payloads = match self.frame_reader.push_bytes(chunk) {
    Ok(ps) => ps
    Err(e) => return Err(e)
  }
  let out : Array[Bytes] = []
  for payload in payloads {
    if self.exited {
      break
    }
    let responses = self.handle_json(payload)
    for resp in responses {
      out.push(encode_frame(resp))
    }
  }
  Ok(out)
}
