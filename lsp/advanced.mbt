///|
/// LSP 3.17 TextEdit (`range` + `newText`).
#derive(Eq, Debug)
pub(all) struct LspTextEdit {
  range : LspRange
  new_text : String
}

///|
/// LSP 3.17 VersionedTextDocumentEdit entry inside `WorkspaceEdit.documentChanges`.
#derive(Eq, Debug)
pub(all) struct LspTextDocumentEdit {
  uri : String
  version : Int32?
  edits : Array[LspTextEdit]
}

///|
/// LSP 3.17 `WorkspaceEdit` holding both normalized `changes` and
/// `documentChanges`; `server.mbt` serializes whichever form the client supports.
#derive(Eq, Debug)
pub(all) struct LspWorkspaceEdit {
  changes : Array[(String, Array[LspTextEdit])]
  document_changes : Array[LspTextDocumentEdit]
}

///|
/// Result of `textDocument/prepareRename`.
#derive(Eq, Debug)
pub(all) struct LspPrepareRenameResult {
  range : LspRange
  placeholder : String
}

///|
/// Result entry of `workspace/symbol`.
#derive(Eq, Debug)
pub(all) struct LspWorkspaceSymbol {
  name : String
  kind : Int32
  location : LspLocation
  container_name : String
}

///|
/// Error category mapped to JSON-RPC codes by `server.mbt`.
#derive(Eq, Debug)
pub(all) enum LspRequestErrorKind {
  InvalidParams // -32602
  RequestFailed // -32803
  ContentModified // -32801
}

///|
/// Structured error returned by LSP advanced operations.
#derive(Eq, Debug)
pub(all) struct LspRequestError {
  kind : LspRequestErrorKind
  message : String
}

///|
const ADV_MAX_SCAN_DIRS : Int32 = 512

///|
const ADV_MAX_SCAN_FILES : Int32 = 512

///|
const ADV_MAX_DIR_ENTRIES : Int32 = 4096

///|
const ADV_MAX_EXTRA_IMPORT_DIRS : Int32 = 512

///|
const ADV_MAX_TOTAL_SOURCE_BYTES : Int64 = 16L * 1024L * 1024L

///|
const ADV_MAX_SCAN_READ_WORK_BYTES : Int64 = 32L * 1024L * 1024L

///|
const ADV_MAX_WORKSPACE_TOKENS : Int64 = 3_200_000L

///|
const ADV_MAX_WORKSPACE_AST_NODES : Int64 = 1_600_000L

///|
const MAX_WORKSPACE_SYMBOLS : Int32 = 200

///|
fn adv_err(kind : LspRequestErrorKind, message : String) -> LspRequestError {
  { kind, message, }
}

///|
fn adv_is_builtin_name(name : String) -> Bool {
  match name {
    "_"
    | "bool"
    | "int"
    | "float"
    | "string"
    | "bytes"
    | "number"
    | "uint"
    | "uint8"
    | "int8"
    | "uint16"
    | "int16"
    | "rune"
    | "uint32"
    | "int32"
    | "uint64"
    | "int64"
    | "uint128"
    | "int128"
    | "float32"
    | "float64"
    | "true"
    | "false"
    | "null"
    | "len"
    | "close"
    | "and"
    | "or"
    | "div"
    | "mod"
    | "quo"
    | "rem"
    | "matchN" => true
    _ => false
  }
}

///|
fn adv_utf8_byte_len(s : String) -> Int32 {
  let mut total : Int32 = 0
  let mut i : Int32 = 0
  let n : Int32 = s.length()
  while i < n {
    let (u8, u16, _) = decode_utf16_step(s, i)
    total += u8
    i += u16
  }
  total
}

///|
const ADV_MAX_BINDING_WORK_STEPS : Int32 = 2000000

///|
fn adv_effective_total_budget(limits : @eval.EvalLimits) -> Int64 {
  if limits.max_source_bytes <= 0 {
    0L
  } else {
    ADV_MAX_TOTAL_SOURCE_BYTES
  }
}

///|
fn adv_is_ident_tok(kind : @syntax.TokenKind) -> (String, @syntax.IdentKind)? {
  match kind {
    Ident(s) => Some((s, Regular))
    DefIdent(s) => Some((s, Def))
    HiddenIdent(s) => Some((s, Hidden))
    HiddenDefIdent(s) => Some((s, HiddenDef))
    _ => None
  }
}

///|
fn adv_tok_matches(
  kind : @syntax.TokenKind,
  name : String,
  ident_kind : @syntax.IdentKind,
) -> Bool {
  match (kind, ident_kind) {
    (Ident(s), Regular) => s == name
    (DefIdent(s), Def) => s == name
    (HiddenIdent(s), Hidden) => s == name
    (HiddenDefIdent(s), HiddenDef) => s == name
    _ => false
  }
}

///|
priv struct TokenIndex {
  tokens : Array[@syntax.Token]
}

///|
fn TokenIndex::from_tokens(raw : Array[@syntax.Token]) -> TokenIndex {
  let tokens : Array[@syntax.Token] = []
  for tok in raw {
    if tok.kind != Eof {
      tokens.push(tok)
    }
  }
  { tokens, }
}

///|
priv struct WorkspaceScanBudget {
  max_accepted_bytes : Int64
  max_read_work_bytes : Int64
  max_per_file_tokens : Int64
  max_workspace_tokens : Int64
  max_per_file_ast_nodes : Int32
  max_workspace_ast_nodes : Int64
  mut accepted_bytes : Int64
  mut read_work_bytes : Int64
  mut token_count : Int64
  mut ast_nodes : Int64
  mut dirs_scanned : Int32
  mut files_attempted : Int32
  mut truncated : Bool
}

///|
fn WorkspaceScanBudget::new(limits : @eval.EvalLimits) -> WorkspaceScanBudget {
  let max_accepted_bytes = adv_effective_total_budget(limits)
  let max_read_work_bytes : Int64 = if limits.max_source_bytes <= 0 {
    0L
  } else {
    let raw = max_accepted_bytes + limits.max_source_bytes.to_int64()
    if raw > ADV_MAX_SCAN_READ_WORK_BYTES {
      ADV_MAX_SCAN_READ_WORK_BYTES
    } else {
      raw
    }
  }
  let max_per_file_ast_nodes : Int32 = if limits.max_ast_nodes <= 0 {
    0
  } else {
    limits.max_ast_nodes
  }
  let max_workspace_ast_nodes : Int64 = if max_per_file_ast_nodes <= 0 {
    0L
  } else {
    let scaled = max_per_file_ast_nodes.to_int64() * 16L
    if scaled > ADV_MAX_WORKSPACE_AST_NODES {
      ADV_MAX_WORKSPACE_AST_NODES
    } else {
      scaled
    }
  }
  let max_per_file_tokens : Int64 = if max_per_file_ast_nodes <= 0 {
    0L
  } else {
    let scaled = max_per_file_ast_nodes.to_int64() * 4L
    if scaled > ADV_MAX_WORKSPACE_TOKENS {
      ADV_MAX_WORKSPACE_TOKENS
    } else {
      scaled
    }
  }
  let max_workspace_tokens : Int64 = if max_per_file_ast_nodes <= 0 {
    0L
  } else {
    let scaled = max_per_file_ast_nodes.to_int64() * 32L
    if scaled > ADV_MAX_WORKSPACE_TOKENS {
      ADV_MAX_WORKSPACE_TOKENS
    } else {
      scaled
    }
  }
  {
    max_accepted_bytes,
    max_read_work_bytes,
    max_per_file_tokens,
    max_workspace_tokens,
    max_per_file_ast_nodes,
    max_workspace_ast_nodes,
    accepted_bytes: 0L,
    read_work_bytes: 0L,
    token_count: 0L,
    ast_nodes: 0L,
    dirs_scanned: 0,
    files_attempted: 0,
    truncated: false,
  }
}

///|
priv enum IndexedDocUnitError {
  Syntax(String)
  SingleFileBudget(String)
  WorkspaceBudget(String)
}

///|
/// Two-layer bounded lex + parse for workspace snapshots:
/// 1. Pre-parse token ceiling (per-file & cumulative workspace) stops pathological
///    token-dense files BEFORE `@syntax.parse_file` allocates an AST.
/// 2. Post-parse AST node count via `@eval.count_file_ast_nodes` enforces exact
///    per-file (`limits.max_ast_nodes`) and cumulative workspace AST ceilings.
fn build_indexed_doc_unit_bounded(
  uri : String,
  norm_path : String,
  source : String,
  budget : WorkspaceScanBudget,
) -> Result[(TokenIndex, ParsedDocUnit, Int32, Int32), IndexedDocUnitError] {
  let (raw_tokens, comments) = match @syntax.tokenize_with_comments(source) {
    Ok(pair) => pair
    Err(le) => return Err(Syntax(@syntax.SyntaxError::Lex(le).message()))
  }
  let raw_tok_count : Int32 = raw_tokens.length()
  let tok_i64 = raw_tok_count.to_int64()
  if budget.max_workspace_tokens <= 0L ||
    budget.token_count + tok_i64 > budget.max_workspace_tokens {
    budget.truncated = true
    return Err(WorkspaceBudget("cumulative workspace token limit exceeded"))
  }
  if tok_i64 > budget.max_per_file_tokens {
    budget.token_count += tok_i64
    budget.truncated = true
    if budget.token_count >= budget.max_workspace_tokens {
      return Err(WorkspaceBudget("cumulative workspace token limit exceeded"))
    }
    return Err(SingleFileBudget("source file token count exceeds limit"))
  }
  budget.token_count += tok_i64

  let tokens = TokenIndex::from_tokens(raw_tokens)
  let unit = match
    build_parsed_doc_unit_from_lexed(
      uri, norm_path, source, raw_tokens, comments,
    ) {
    Ok(u) => u
    Err(se) => return Err(Syntax(se.message()))
  }

  let rem_ast_i64 = budget.max_workspace_ast_nodes - budget.ast_nodes
  let per_file_ast_i64 = budget.max_per_file_ast_nodes.to_int64()
  if budget.max_workspace_ast_nodes <= 0L || rem_ast_i64 <= 0L {
    budget.truncated = true
    return Err(WorkspaceBudget("cumulative workspace AST node limit exceeded"))
  }
  let capped_by_ws_ast = rem_ast_i64 < per_file_ast_i64
  let eff_ast_cap : Int32 = if capped_by_ws_ast {
    clamp_i64_to_i32(rem_ast_i64)
  } else {
    budget.max_per_file_ast_nodes
  }
  let ast_count = match @eval.count_file_ast_nodes(unit.ast, eff_ast_cap) {
    Ok(n) => {
      budget.ast_nodes += n.to_int64()
      n
    }
    Err(_) => {
      budget.truncated = true
      if capped_by_ws_ast {
        budget.ast_nodes = budget.max_workspace_ast_nodes
        return Err(
          WorkspaceBudget("cumulative workspace AST node limit exceeded"),
        )
      } else {
        budget.ast_nodes += per_file_ast_i64 + 1L
        if budget.ast_nodes >= budget.max_workspace_ast_nodes {
          return Err(
            WorkspaceBudget("cumulative workspace AST node limit exceeded"),
          )
        }
        return Err(
          SingleFileBudget(
            "source file AST node count exceeds max_ast_nodes limit",
          ),
        )
      }
    }
  }
  Ok((tokens, unit, raw_tok_count, ast_count))
}

///|
fn TokenIndex::lower_bound(self : TokenIndex, offset : Int32) -> Int32 {
  let mut lo : Int32 = 0
  let mut hi : Int32 = self.tokens.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if self.tokens[mid].span.start.offset < offset {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
/// Strictly half-open token lookup: `tok.span.start.offset <= offset < tok.span.end.offset`.
fn TokenIndex::token_at_offset(
  self : TokenIndex,
  offset : Int32,
) -> @syntax.Token? {
  let mut lo : Int32 = 0
  let mut hi : Int32 = self.tokens.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    let tok = self.tokens[mid]
    if offset < tok.span.start.offset {
      hi = mid
    } else if offset >= tok.span.end.offset {
      lo = mid + 1
    } else {
      return Some(tok)
    }
  }
  None
}

///|
fn TokenIndex::find_ident_in_span(
  self : TokenIndex,
  span : @syntax.Span,
  name : String,
  kind : @syntax.IdentKind,
) -> @syntax.Span? {
  let mut i = self.lower_bound(span.start.offset)
  let n = self.tokens.length()
  while i < n && self.tokens[i].span.start.offset < span.end.offset {
    let tok = self.tokens[i]
    if tok.span.end.offset <= span.end.offset &&
      adv_tok_matches(tok.kind, name, kind) {
      return Some(tok.span)
    }
    i += 1
  }
  None
}

///|
fn TokenIndex::find_ident_after_kw(
  self : TokenIndex,
  span : @syntax.Span,
  kw : @syntax.TokenKind,
  name : String,
) -> @syntax.Span? {
  let mut i = self.lower_bound(span.start.offset)
  let n = self.tokens.length()
  let mut saw_kw = false
  while i < n && self.tokens[i].span.start.offset < span.end.offset {
    let tok = self.tokens[i]
    if !saw_kw {
      if tok.kind == kw {
        saw_kw = true
      }
    } else {
      match tok.kind {
        Ident(s) if s == name => return Some(tok.span)
        _ => return None
      }
    }
    i += 1
  }
  None
}

///|
fn TokenIndex::find_alias_before_assign(
  self : TokenIndex,
  start_u8 : Int32,
  limit_u8 : Int32,
  alias_name : String,
) -> @syntax.Span? {
  let mut i = self.lower_bound(start_u8)
  let n = self.tokens.length()
  while i + 1 < n && self.tokens[i].span.start.offset < limit_u8 {
    let tok = self.tokens[i]
    let next_tok = self.tokens[i + 1]
    match (tok.kind, next_tok.kind) {
      (Ident(s), Assign) if s == alias_name => return Some(tok.span)
      _ => ()
    }
    i += 1
  }
  None
}

///|
fn TokenIndex::find_for_binder(
  self : TokenIndex,
  clause_span : @syntax.Span,
  name : String,
  want_second : Bool,
) -> @syntax.Span? {
  let mut i = self.lower_bound(clause_span.start.offset)
  let n = self.tokens.length()
  let mut saw_for = false
  let mut ident_idx : Int32 = 0
  while i < n && self.tokens[i].span.start.offset < clause_span.end.offset {
    let tok = self.tokens[i]
    if !saw_for {
      if tok.kind == For {
        saw_for = true
      }
    } else {
      match tok.kind {
        In => break
        Comma => ()
        Ident(s) => {
          if want_second {
            if ident_idx == 1 && s == name {
              return Some(tok.span)
            }
          } else if ident_idx == 0 && s == name {
            return Some(tok.span)
          }
          ident_idx += 1
        }
        _ => ()
      }
    }
    i += 1
  }
  None
}

///|
fn TokenIndex::find_selector_member(
  self : TokenIndex,
  base_end_u8 : Int32,
  sel_end_u8 : Int32,
  name : String,
  kind : @syntax.IdentKind,
) -> @syntax.Span? {
  let mut i = self.lower_bound(base_end_u8)
  let n = self.tokens.length()
  let mut saw_dot = false
  while i < n && self.tokens[i].span.end.offset <= sel_end_u8 {
    let tok = self.tokens[i]
    if !saw_dot {
      if tok.kind == Dot {
        saw_dot = true
      }
    } else if adv_tok_matches(tok.kind, name, kind) {
      return Some(tok.span)
    } else {
      return None
    }
    i += 1
  }
  None
}

///|
fn TokenIndex::find_import_alias(
  self : TokenIndex,
  spec_span : @syntax.Span,
  alias_name : String,
) -> @syntax.Span? {
  let mut i = self.lower_bound(spec_span.start.offset)
  let n = self.tokens.length()
  while i < n && self.tokens[i].span.start.offset < spec_span.end.offset {
    let tok = self.tokens[i]
    match tok.kind {
      Ident(s) if s == alias_name => return Some(tok.span)
      StringLit(_) => return None
      _ => ()
    }
    i += 1
  }
  None
}

///|
fn adv_join_path(dir : String, name : String) -> String {
  if dir == "." || dir.is_empty() {
    mod_normalize_path(name)
  } else if dir == "/" {
    mod_normalize_path("/" + name)
  } else {
    mod_normalize_path("\{dir}/\{name}")
  }
}

///|
fn adv_split_segments(norm_path : String) -> (String, Array[String]) {
  let norm = mod_normalize_path(norm_path)
  if norm == "." {
    return ("", [])
  }
  let chars = norm.to_array()
  let (root_prefix, rest_start) = if chars.length() >= 3 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    chars[2] == '/' {
    let p = StringBuilder()
    p.write_char(chars[0])
    p.write_string(":/")
    (p.to_string(), 3)
  } else if !chars.is_empty() && chars[0] == '/' {
    ("/", 1)
  } else {
    ("", 0)
  }
  let segs : Array[String] = []
  let mut buf = StringBuilder()
  for i in rest_start..<chars.length() {
    let ch = chars[i]
    if ch == '/' {
      let s = buf.to_string()
      if !s.is_empty() {
        segs.push(s)
      }
      buf = StringBuilder()
    } else {
      buf.write_char(ch)
    }
  }
  let tail = buf.to_string()
  if !tail.is_empty() {
    segs.push(tail)
  }
  (root_prefix, segs)
}

///|
fn adv_is_subpath_or_equal(root_dir : String, candidate : String) -> Bool {
  let (rp_a, segs_a) = adv_split_segments(root_dir)
  let (rp_b, segs_b) = adv_split_segments(candidate)
  let low_a = ascii_lower(rp_a)
  let low_b = ascii_lower(rp_b)
  if low_a != low_b {
    return false
  }
  if segs_a.length() > segs_b.length() {
    return false
  }
  let is_win_drive = low_a.length() == 3 && low_a.has_suffix(":/")
  for i in 0..<segs_a.length() {
    if is_win_drive {
      if ascii_lower(segs_a[i]) != ascii_lower(segs_b[i]) {
        return false
      }
    } else if segs_a[i] != segs_b[i] {
      return false
    }
  }
  true
}

///|
fn adv_should_skip_scan_dir(name : String) -> Bool {
  if name.has_prefix(".") || name == "cue.mod" {
    return true
  }
  match name {
    "node_modules" | "_build" | "target" => true
    _ => false
  }
}

///|
/// Matches `modsys.should_scan_cue_entry`: excludes dotfiles, dotdirs,
/// `_tool.cue` files, and paths inside `cue.mod`.
fn adv_is_scannable_cue_path(norm_path : String) -> Bool {
  let (_, segs) = adv_split_segments(norm_path)
  if segs.is_empty() {
    return false
  }
  for i in 0..<(segs.length() - 1) {
    let s = segs[i]
    if s.has_prefix(".") || s == "cue.mod" {
      return false
    }
  }
  let base = segs[segs.length() - 1]
  if base.has_prefix(".") || !base.has_suffix(".cue") {
    return false
  }
  if base.has_suffix("_tool.cue") {
    return false
  }
  true
}

///|
fn adv_is_cue_file_entry(name : String) -> Bool {
  if name.has_prefix(".") || !name.has_suffix(".cue") {
    return false
  }
  if name.has_suffix("_tool.cue") {
    return false
  }
  true
}

///|
fn relative_sub_segments(
  root_dir : String,
  target_dir : String,
) -> Array[String]? {
  let (rp_a, segs_a) = adv_split_segments(root_dir)
  let (rp_b, segs_b) = adv_split_segments(target_dir)
  if ascii_lower(rp_a) != ascii_lower(rp_b) {
    return None
  }
  if segs_a.length() > segs_b.length() {
    return None
  }
  for i in 0..<segs_a.length() {
    if segs_a[i] != segs_b[i] {
      return None
    }
  }
  let out : Array[String] = []
  for i in segs_a.length()..<segs_b.length() {
    out.push(segs_b[i])
  }
  Some(out)
}

///|
fn is_cue_mod_segs(segs : Array[String]) -> Bool {
  !segs.is_empty() && segs[0] == "cue.mod"
}

///|
priv struct SnapshotFile {
  uri : String
  norm_path : String
  dir : String
  in_workspace : Bool
  open_version : Int32?
  source : String
  unit : ParsedDocUnit
  tokens : TokenIndex
  raw_token_count : Int32
  ast_node_count : Int32
  manifest_root : String?
  import_prefix : String?
  pkg_name : String?
  pkg_key : String
  resolved_imports : Map[String, String]
}

///|
priv struct WorkspaceSnapshot {
  files : Array[SnapshotFile]
  file_by_uri : Map[String, Int32]
  file_errors : Array[(String, String)]
  dir_errors : Array[(String, String)]
  identity_conflicts : Array[(String, String, String)] // (norm_path, uri1, uri2)
  total_bytes : Int64
  scan_truncated : Bool
  complete : Bool
}

///|
fn fs_error_message(err : @modsys.FsError) -> String {
  match err {
    NotFound(m) => m
    TooLarge(a, b) => "file exceeds limit (\{a} > \{b})"
    InvalidUtf8(m) => m
    SymlinkRejected(m) => m
    PathEscape(m) => m
    IoFailure(m) => m
  }
}

///|
fn is_benign_missing_dir(err : @modsys.FsError) -> Bool {
  match err {
    NotFound(_) => true
    _ => false
  }
}

///|
fn find_enclosing_manifest(
  manifests : Map[String, @modsys.ModuleManifest?],
  dir : String,
) -> @modsys.ModuleManifest? {
  let mut cur : String? = Some(mod_normalize_path(dir))
  while true {
    match cur {
      Some(d) => {
        match manifests.get(d) {
          Some(Some(m)) => return Some(m)
          Some(None) => return None // Discovered-but-failed module root boundary: never fall through to parent module
          None => ()
        }
        cur = mod_parent_dir(d)
      }
      None => break
    }
  }
  None
}

///|
fn load_manifest_for_dir(
  overlay_fs : @modsys.ModuleFs,
  dir : String,
  mod_limits : @modsys.ModLimits,
  manifests : Map[String, @modsys.ModuleManifest?],
  manifest_checked : Map[String, Bool],
  manifest_roots_loaded : Map[String, Bool],
  open_paths : Map[String, Bool],
  dir_errors : Array[(String, String)],
  budget : WorkspaceScanBudget,
) -> @modsys.ModuleManifest? {
  let norm_dir = mod_normalize_path(dir)
  if manifest_checked.contains(norm_dir) {
    return find_enclosing_manifest(manifests, norm_dir)
  }
  manifest_checked.set(norm_dir, true)
  let raw_root = match @modsys.find_module_root(overlay_fs, norm_dir) {
    Ok(Some(r)) => r
    Ok(None) => return find_enclosing_manifest(manifests, norm_dir)
    Err(e) => {
      dir_errors.push((e.path, e.format()))
      manifests.set(norm_dir, None)
      return None
    }
  }
  let norm_root = mod_normalize_path(raw_root)
  if manifest_roots_loaded.contains(norm_root) {
    return match manifests.get(norm_root) {
      Some(Some(m)) => Some(m)
      _ => None
    }
  }
  manifest_roots_loaded.set(norm_root, true)
  // Record a failed-boundary sentinel first so any read/parse failure blocks
  // falling through to an enclosing parent module.
  manifests.set(norm_root, None)
  let mod_file = adv_join_path(
    adv_join_path(norm_root, "cue.mod"),
    "module.cue",
  )
  let per_file_max = mod_limits.eval_limits.max_source_bytes
  let is_open = open_paths.contains(mod_file)
  let source_opt : String? = if is_open {
    match (overlay_fs.read_file)(mod_file, per_file_max) {
      Ok(s) => Some(s)
      Err(e) => {
        dir_errors.push((mod_file, fs_error_message(e)))
        None
      }
    }
  } else {
    let rem_work = budget.max_read_work_bytes - budget.read_work_bytes
    if per_file_max < 0 ||
      rem_work < 0L ||
      (rem_work == 0L && budget.max_read_work_bytes > 0L) {
      budget.truncated = true
      dir_errors.push(
        (
          mod_file, "cumulative workspace read work budget exceeded while loading module manifest",
        ),
      )
      None
    } else {
      let capped_by_work = rem_work < per_file_max.to_int64()
      let read_limit_i64 = if capped_by_work {
        rem_work
      } else {
        per_file_max.to_int64()
      }
      let read_limit = clamp_i64_to_i32(read_limit_i64)
      match (overlay_fs.read_file)(mod_file, read_limit) {
        Ok(s) => {
          let u8_len = adv_utf8_byte_len(s).to_int64()
          budget.read_work_bytes += u8_len
          Some(s)
        }
        Err(TooLarge(actual, lim)) => {
          budget.read_work_bytes += read_limit_i64 + 1L
          if capped_by_work ||
            budget.read_work_bytes >= budget.max_read_work_bytes {
            budget.truncated = true
            dir_errors.push(
              (
                mod_file, "cumulative workspace read work budget exceeded while loading module manifest",
              ),
            )
          } else {
            dir_errors.push((mod_file, fs_error_message(TooLarge(actual, lim))))
          }
          None
        }
        Err(NotFound(msg)) | Err(SymlinkRejected(msg)) | Err(PathEscape(msg)) => {
          dir_errors.push((mod_file, msg))
          None
        }
        Err(InvalidUtf8(msg)) | Err(IoFailure(msg)) => {
          let charge = if read_limit_i64 > 0L { read_limit_i64 } else { 1L }
          budget.read_work_bytes += charge
          if budget.read_work_bytes >= budget.max_read_work_bytes {
            budget.truncated = true
          }
          dir_errors.push((mod_file, msg))
          None
        }
      }
    }
  }
  match source_opt {
    Some(source) =>
      match
        @modsys.parse_module_manifest(
          source,
          root_dir=norm_root,
          limits=mod_limits.eval_limits,
        ) {
        Ok(m) => manifests.set(norm_root, Some({ ..m, root_dir: norm_root, }))
        Err(e) => dir_errors.push((e.path, e.format()))
      }
    None => ()
  }
  find_enclosing_manifest(manifests, norm_dir)
}

///|
fn scan_single_readonly_dir(
  overlay_fs : @modsys.ModuleFs,
  dir : String,
  file_set : Map[String, Bool],
  dir_errors : Array[(String, String)],
  budget : WorkspaceScanBudget,
  existing_file_count~ : Int32 = 0,
) -> Unit {
  if budget.dirs_scanned >= ADV_MAX_SCAN_DIRS {
    budget.truncated = true
    return
  }
  budget.dirs_scanned += 1
  let nd = mod_normalize_path(dir)
  match (overlay_fs.path_kind)(nd) {
    Ok(Dir) => ()
    Ok(SymlinkOrSpecial) => {
      dir_errors.push((nd, "symlink directory rejected: \{nd}"))
      return
    }
    Ok(Missing) | Ok(File) => return
    Err(e) => {
      if !is_benign_missing_dir(e) {
        dir_errors.push((nd, fs_error_message(e)))
      }
      return
    }
  }
  match (overlay_fs.list_dir)(nd, ADV_MAX_DIR_ENTRIES) {
    Ok(entries) =>
      for entry in entries {
        if entry == "." || entry == ".." {
          continue
        }
        let child = adv_join_path(nd, entry)
        match (overlay_fs.path_kind)(child) {
          Ok(File) =>
            if adv_is_cue_file_entry(entry) {
              if !file_set.contains(child) {
                if existing_file_count + file_set.length() >= ADV_MAX_SCAN_FILES {
                  budget.truncated = true
                } else {
                  file_set.set(child, true)
                }
              }
            }
          Ok(SymlinkOrSpecial) =>
            if adv_is_cue_file_entry(entry) || !entry.has_prefix(".") {
              dir_errors.push((child, "symlink rejected during scan: \{child}"))
            }
          Ok(Dir) | Ok(Missing) => ()
          Err(e) => dir_errors.push((child, fs_error_message(e)))
        }
      }
    Err(TooLarge(_, _)) => {
      budget.truncated = true
      dir_errors.push(
        (nd, "directory entry count exceeds ADV_MAX_DIR_ENTRIES limit"),
      )
    }
    Err(e) =>
      if !is_benign_missing_dir(e) {
        dir_errors.push((nd, fs_error_message(e)))
      }
  }
}

///|
fn strip_pkg_qualifier(raw : String) -> (String, String?) {
  let chars = raw.to_array()
  let mut colon_idx : Int32 = -1
  for i, ch in chars {
    if ch == ':' {
      colon_idx = i
    }
  }
  if colon_idx >= 0 {
    (
      slice_chars(chars, 0, colon_idx),
      Some(slice_chars(chars, colon_idx + 1, chars.length())),
    )
  } else {
    (raw, None)
  }
}

///|
priv enum AdvParsedImport {
  ParsedImpStdlib
  ParsedImpPkg(String, String)
  ParsedImpInvalid(String)
}

///|
priv enum AdvFsImportResolve {
  FsImpDir(String)
  FsImpNotFound
  FsImpError(String)
}

///|
fn adv_is_valid_pkg_name(name : String) -> Bool {
  if name.is_empty() || name == "_" {
    return false
  }
  for ch in name {
    if ch.to_int() == 0 {
      return false
    }
  }
  match @syntax.tokenize(name) {
    Ok(tokens) =>
      if tokens.length() == 2 {
        match (tokens[0].kind, tokens[1].kind) {
          (Ident(id), Eof) => id == name && id != "_"
          _ => false
        }
      } else {
        false
      }
    Err(_) => false
  }
}

///|
fn adv_split_slash_segments(raw : String) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  for ch in raw {
    if ch == '/' {
      out.push(buf.to_string())
      buf.reset()
    } else {
      buf.write_char(ch)
    }
  }
  out.push(buf.to_string())
  out
}

///|
fn parse_and_validate_adv_import(raw_import : String) -> AdvParsedImport {
  if raw_import.is_empty() {
    return ParsedImpInvalid("empty import path")
  }
  for ch in raw_import {
    if ch.to_int() == 0 {
      return ParsedImpInvalid("import path contains NUL byte")
    }
    if ch == ' ' ||
      ch == '\t' ||
      ch == '\n' ||
      ch == '\r' ||
      ch.to_int() == 0x0B ||
      ch.to_int() == 0x0C {
      return ParsedImpInvalid("import path '\{raw_import}' contains whitespace")
    }
    if ch == '\\' {
      return ParsedImpInvalid(
        "import path '\{raw_import}' contains invalid backslash",
      )
    }
  }
  if raw_import == "." || raw_import.has_prefix("./") {
    return ParsedImpInvalid(
      "relative import path '\{raw_import}' is not supported",
    )
  }
  if raw_import == ".." || raw_import.has_prefix("../") {
    return ParsedImpInvalid(
      "path traversal '..' is not allowed in import '\{raw_import}'",
    )
  }
  if raw_import.has_prefix("/") || raw_import.has_suffix("/") {
    return ParsedImpInvalid("invalid import path '\{raw_import}'")
  }
  let chars = raw_import.to_array()
  let mut last_slash : Int32 = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  let mut colon_idx : Int32 = -1
  for i, ch in chars {
    if ch == ':' {
      if i < last_slash {
        return ParsedImpInvalid(
          "invalid ':' before final path segment in import '\{raw_import}'",
        )
      }
      if colon_idx >= 0 {
        return ParsedImpInvalid(
          "multiple ':' qualifiers in import '\{raw_import}'",
        )
      }
      colon_idx = i
    }
  }
  let (base_path, explicit_pkg) : (String, String?) = if colon_idx >= 0 {
    let b = slice_chars(chars, 0, colon_idx)
    let q = slice_chars(chars, colon_idx + 1, chars.length())
    if b.is_empty() || q.is_empty() {
      return ParsedImpInvalid(
        "invalid package qualifier in import '\{raw_import}'",
      )
    }
    if !adv_is_valid_pkg_name(q) {
      return ParsedImpInvalid(
        "invalid package qualifier '\{q}' in import '\{raw_import}'",
      )
    }
    (b, Some(q))
  } else {
    (raw_import, None)
  }
  for seg in adv_split_slash_segments(base_path) {
    if seg == ".." {
      return ParsedImpInvalid(
        "path traversal '..' is not allowed in import '\{raw_import}'",
      )
    }
    if seg.is_empty() || seg == "." || seg.contains(":") {
      return ParsedImpInvalid("invalid segment in import '\{raw_import}'")
    }
  }
  if @modsys.is_stdlib_import(base_path) {
    match explicit_pkg {
      Some(_) =>
        return ParsedImpInvalid(
          "standard library import '\{base_path}' cannot have a package qualifier",
        )
      None => return ParsedImpStdlib
    }
  }
  if base_path == "cue.mod" || base_path.has_prefix("cue.mod/") {
    return ParsedImpInvalid(
      "cannot import internal cue.mod path '\{raw_import}'",
    )
  }
  let target_pkg_name = match explicit_pkg {
    Some(q) => q
    None => last_segment_of(base_path)
  }
  if !adv_is_valid_pkg_name(target_pkg_name) {
    return ParsedImpInvalid("invalid package name in import '\{raw_import}'")
  }
  ParsedImpPkg(base_path, target_pkg_name)
}

///|
fn adv_verify_dir_segments_no_symlink(
  fs : @modsys.ModuleFs,
  base_dir : String,
  rel_segments : Array[String],
) -> Result[(String, @modsys.FsPathKind), String] {
  let mut cur = mod_normalize_path(base_dir)
  let base_kind = match (fs.path_kind)(cur) {
    Err(e) =>
      if is_benign_missing_dir(e) {
        return Ok((cur, @modsys.FsPathKind::Missing))
      } else {
        return Err(fs_error_message(e))
      }
    Ok(SymlinkOrSpecial) =>
      return Err("symlink or special file rejected at '\{cur}'")
    Ok(k) => k
  }
  let non_empty : Array[String] = []
  for seg in rel_segments {
    if !seg.is_empty() {
      non_empty.push(seg)
    }
  }
  if non_empty.is_empty() {
    return Ok((cur, base_kind))
  }
  match base_kind {
    Dir => ()
    File => return Ok((cur, Missing))
    Missing => return Ok((cur, Missing))
    SymlinkOrSpecial =>
      return Err("symlink or special file rejected at '\{cur}'")
  }
  let n = non_empty.length()
  for i in 0..<n {
    cur = adv_join_path(cur, non_empty[i])
    match (fs.path_kind)(cur) {
      Err(e) =>
        if is_benign_missing_dir(e) {
          return Ok((cur, Missing))
        } else {
          return Err(fs_error_message(e))
        }
      Ok(SymlinkOrSpecial) =>
        return Err("symlink or special file rejected at '\{cur}'")
      Ok(Dir) => if i == n - 1 { return Ok((cur, Dir)) }
      Ok(File) =>
        if i == n - 1 {
          return Ok((cur, File))
        } else {
          return Ok((cur, Missing))
        }
      Ok(Missing) => return Ok((cur, Missing))
    }
  }
  Ok((cur, Dir))
}

///|
fn resolve_import_dir_with_fs(
  fs : @modsys.ModuleFs,
  m : @modsys.ModuleManifest,
  base_path : String,
) -> AdvFsImportResolve {
  let norm_root = mod_normalize_path(m.root_dir)
  // 1. Local package inside this module if base_path matches import_prefix;
  //    if missing on disk/overlay, fall through to cue.mod/{pkg,gen,usr} (matching modsys)
  if !m.import_prefix.is_empty() && base_path == m.import_prefix {
    match adv_verify_dir_segments_no_symlink(fs, norm_root, []) {
      Err(msg) => return FsImpError(msg)
      Ok((d, Dir)) => return FsImpDir(d)
      Ok((d, File)) =>
        return FsImpError("import target '\{d}' is a file, not a directory")
      Ok((_, Missing | SymlinkOrSpecial)) => ()
    }
  } else if !m.import_prefix.is_empty() &&
    base_path.has_prefix(m.import_prefix + "/") {
    let bc = base_path.to_array()
    let pc = m.import_prefix.to_array()
    let rel = slice_chars(bc, pc.length() + 1, bc.length())
    let segs = adv_split_slash_segments(rel)
    if is_cue_mod_segs(segs) {
      return FsImpError("import '\{base_path}' escapes into cue.mod")
    }
    match adv_verify_dir_segments_no_symlink(fs, norm_root, segs) {
      Err(msg) => return FsImpError(msg)
      Ok((resolved, kind)) =>
        if !adv_is_subpath_or_equal(norm_root, resolved) {
          return FsImpError("import path escapes module root: \{base_path}")
        } else {
          match kind {
            Dir => return FsImpDir(resolved)
            File =>
              return FsImpError(
                "import target '\{resolved}' is a file, not a directory",
              )
            Missing | SymlinkOrSpecial => ()
          }
        }
    }
  }

  // 2. Vendored dependencies under cue.mod/{pkg,gen,usr}/<base_path>
  let cue_mod = adv_join_path(norm_root, "cue.mod")
  match (fs.path_kind)(cue_mod) {
    Err(e) =>
      if !is_benign_missing_dir(e) {
        return FsImpError(fs_error_message(e))
      }
    Ok(SymlinkOrSpecial) =>
      return FsImpError("symlink or special file rejected at '\{cue_mod}'")
    Ok(Dir) => {
      let base_segs = adv_split_slash_segments(base_path)
      for bucket in ["pkg", "gen", "usr"] {
        let bucket_root = adv_join_path(cue_mod, bucket)
        let segs : Array[String] = [bucket]
        for s in base_segs {
          segs.push(s)
        }
        match adv_verify_dir_segments_no_symlink(fs, cue_mod, segs) {
          Err(msg) => return FsImpError(msg)
          Ok((cand, kind)) =>
            if !adv_is_subpath_or_equal(bucket_root, cand) {
              return FsImpError(
                "vendored import path escapes cue.mod/\{bucket}: \{base_path}",
              )
            } else {
              match kind {
                Dir => return FsImpDir(cand)
                File =>
                  return FsImpError(
                    "vendored import target '\{cand}' is a file, not a directory",
                  )
                Missing | SymlinkOrSpecial => ()
              }
            }
        }
      }
    }
    Ok(_) => ()
  }
  FsImpNotFound
}

///|
fn is_in_explicit_workspace(
  norm_path : String,
  norm_roots : Array[String],
) -> Bool {
  for r in norm_roots {
    if adv_is_subpath_or_equal(r, norm_path) {
      return true
    }
  }
  false
}

///|
fn collect_candidate_cue_paths(
  overlay_fs : @modsys.ModuleFs,
  workspace_roots : Array[String],
  docs : Array[OpenDoc],
  mod_limits : @modsys.ModLimits,
  budget : WorkspaceScanBudget,
) -> (
  Array[String],
  Map[String, @modsys.ModuleManifest?],
  Array[String],
  Array[(String, String)],
  Array[(String, String, String)],
  Map[String, Bool],
) {
  let manifests : Map[String, @modsys.ModuleManifest?] = Map([])
  let manifest_checked : Map[String, Bool] = Map([])
  let manifest_roots_loaded : Map[String, Bool] = Map([])
  let dir_errors : Array[(String, String)] = []
  let identity_conflicts : Array[(String, String, String)] = []

  // Detect multiple open URIs normalizing to the exact same filesystem path
  let seen_open_paths : Map[String, OpenDoc] = Map([])
  let open_paths : Map[String, Bool] = Map([])
  for doc in docs {
    open_paths.set(doc.norm_path, true)
    match seen_open_paths.get(doc.norm_path) {
      Some(prev) =>
        if prev.uri != doc.uri {
          identity_conflicts.push((doc.norm_path, prev.uri, doc.uri))
        }
      None => seen_open_paths.set(doc.norm_path, doc)
    }
  }

  let eff_roots : Array[String] = []
  let eff_roots_seen : Map[String, Bool] = Map([])
  for r in workspace_roots {
    let nr = mod_normalize_path(r)
    if !nr.is_empty() && !eff_roots_seen.contains(nr) {
      eff_roots_seen.set(nr, true)
      eff_roots.push(nr)
    }
  }
  // If client gave no explicit workspace root, fall back only to each open doc's directory
  if eff_roots.is_empty() {
    for doc in docs {
      let pd = mod_parent_dir(doc.norm_path).unwrap_or(".")
      if !eff_roots_seen.contains(pd) {
        eff_roots_seen.set(pd, true)
        eff_roots.push(pd)
      }
    }
  }

  let file_set : Map[String, Bool] = Map([])
  let queue : Array[String] = []
  let queued_dirs : Map[String, Bool] = Map([])
  let scanned_dirs_seen : Map[String, Bool] = Map([])
  let push_ws_dir = fn(raw_d : String) {
    let d = mod_normalize_path(raw_d)
    if !queued_dirs.contains(d) {
      queued_dirs.set(d, true)
      queue.push(d)
    }
  }

  for r in eff_roots {
    let nr = mod_normalize_path(r)
    if !queued_dirs.contains(nr) {
      if queued_dirs.length() >= ADV_MAX_SCAN_DIRS {
        budget.truncated = true
        break
      }
      push_ws_dir(nr)
    }
    let _ = load_manifest_for_dir(
      overlay_fs, nr, mod_limits, manifests, manifest_checked, manifest_roots_loaded,
      open_paths, dir_errors, budget,
    )
    if budget.max_read_work_bytes > 0L &&
      budget.read_work_bytes >= budget.max_read_work_bytes {
      budget.truncated = true
      break
    }
  }

  for doc in docs {
    if adv_is_scannable_cue_path(doc.norm_path) {
      if file_set.length() >= ADV_MAX_SCAN_FILES &&
        !file_set.contains(doc.norm_path) {
        budget.truncated = true
      } else {
        file_set.set(doc.norm_path, true)
      }
    }
    let pd = mod_parent_dir(doc.norm_path).unwrap_or(".")
    let _ = load_manifest_for_dir(
      overlay_fs, pd, mod_limits, manifests, manifest_checked, manifest_roots_loaded,
      open_paths, dir_errors, budget,
    )
    // Open doc outside explicit workspace adds only its own package dir (non-recursive)
    if is_in_explicit_workspace(pd, eff_roots) {
      let npd = mod_normalize_path(pd)
      if !queued_dirs.contains(npd) {
        if queued_dirs.length() >= ADV_MAX_SCAN_DIRS {
          budget.truncated = true
        } else {
          push_ws_dir(npd)
        }
      }
    } else if !scanned_dirs_seen.contains(pd) {
      scanned_dirs_seen.set(pd, true)
      scan_single_readonly_dir(overlay_fs, pd, file_set, dir_errors, budget)
    }
  }

  // Recursive BFS strictly bounded to authorized workspace roots
  let mut head : Int32 = 0
  while head < queue.length() {
    if budget.dirs_scanned >= ADV_MAX_SCAN_DIRS {
      budget.truncated = true
      break
    }
    let dir = queue[head]
    head += 1
    if scanned_dirs_seen.contains(dir) {
      continue
    }
    scanned_dirs_seen.set(dir, true)
    budget.dirs_scanned += 1

    match (overlay_fs.path_kind)(dir) {
      Ok(Dir) => ()
      Ok(SymlinkOrSpecial) => {
        dir_errors.push((dir, "symlink directory rejected: \{dir}"))
        continue
      }
      Ok(Missing) | Ok(File) => continue
      Err(e) => {
        if !is_benign_missing_dir(e) {
          dir_errors.push((dir, fs_error_message(e)))
        }
        continue
      }
    }

    let _ = load_manifest_for_dir(
      overlay_fs, dir, mod_limits, manifests, manifest_checked, manifest_roots_loaded,
      open_paths, dir_errors, budget,
    )
    if budget.max_read_work_bytes > 0L &&
      budget.read_work_bytes >= budget.max_read_work_bytes {
      budget.truncated = true
      break
    }

    match (overlay_fs.list_dir)(dir, ADV_MAX_DIR_ENTRIES) {
      Ok(entries) =>
        for entry in entries {
          if entry == "." || entry == ".." {
            continue
          }
          let child = adv_join_path(dir, entry)
          match (overlay_fs.path_kind)(child) {
            Ok(Dir) =>
              if !adv_should_skip_scan_dir(entry) {
                let norm_child = mod_normalize_path(child)
                if !queued_dirs.contains(norm_child) {
                  if queued_dirs.length() >= ADV_MAX_SCAN_DIRS {
                    budget.truncated = true
                  } else {
                    push_ws_dir(norm_child)
                  }
                }
              }
            Ok(File) =>
              if adv_is_cue_file_entry(entry) {
                if !file_set.contains(child) {
                  if file_set.length() >= ADV_MAX_SCAN_FILES {
                    budget.truncated = true
                  } else {
                    file_set.set(child, true)
                  }
                }
              }
            Ok(SymlinkOrSpecial) =>
              if adv_is_cue_file_entry(entry) || !entry.has_prefix(".") {
                dir_errors.push(
                  (child, "symlink rejected during scan: \{child}"),
                )
              }
            Ok(Missing) => ()
            Err(e) => dir_errors.push((child, fs_error_message(e)))
          }
        }
      Err(TooLarge(_, _)) => {
        budget.truncated = true
        dir_errors.push(
          (dir, "directory entry count exceeds ADV_MAX_DIR_ENTRIES limit"),
        )
      }
      Err(e) =>
        if !is_benign_missing_dir(e) {
          dir_errors.push((dir, fs_error_message(e)))
        }
    }
  }

  // Read-only context expansion: for every discovered directory inside a module,
  // inspect ancestor directories up to `m.root_dir` NON-RECURSIVELY (never scanning
  // unrelated sibling directories!) so same-package ancestor unification is preserved.
  let dir_seeds : Array[String] = []
  let dir_seeds_seen : Map[String, Bool] = Map([])
  for p, _ in file_set {
    let pd = mod_parent_dir(p).unwrap_or(".")
    if !dir_seeds_seen.contains(pd) {
      dir_seeds_seen.set(pd, true)
      dir_seeds.push(pd)
    }
  }
  let mut anc_dir_cap_hit = false
  for d in dir_seeds {
    if anc_dir_cap_hit {
      break
    }
    match find_enclosing_manifest(manifests, d) {
      Some(m) => {
        let nm = mod_normalize_path(m.root_dir)
        match relative_sub_segments(nm, d) {
          Some(segs) if !is_cue_mod_segs(segs) && !segs.is_empty() => {
            let mut cur = nm
            for s in segs {
              if !scanned_dirs_seen.contains(cur) {
                if budget.dirs_scanned >= ADV_MAX_SCAN_DIRS {
                  budget.truncated = true
                  anc_dir_cap_hit = true
                  break
                }
                scanned_dirs_seen.set(cur, true)
                scan_single_readonly_dir(
                  overlay_fs, cur, file_set, dir_errors, budget,
                )
              }
              cur = adv_join_path(cur, s)
            }
          }
          _ => ()
        }
      }
      None => ()
    }
  }

  let paths : Array[String] = []
  for p, _ in file_set {
    paths.push(p)
  }
  paths.sort()
  (
    paths, manifests, eff_roots, dir_errors, identity_conflicts, scanned_dirs_seen,
  )
}

///|
fn build_workspace_snapshot(
  docs : Array[OpenDoc],
  backing_fs : @modsys.ModuleFs?,
  workspace_roots : Array[String],
  limits : @eval.EvalLimits,
) -> WorkspaceSnapshot {
  let overlay_fs = build_overlay_fs(docs, backing_fs)
  let mod_limits : @modsys.ModLimits = {
    ..@modsys.ModLimits::default(),
    eval_limits: limits,
  }
  let budget = WorkspaceScanBudget::new(limits)
  let (
    initial_paths,
    manifests,
    eff_roots,
    dir_errors,
    identity_conflicts,
    scanned_dirs_seen,
  ) = collect_candidate_cue_paths(
    overlay_fs, workspace_roots, docs, mod_limits, budget,
  )

  let open_by_path : Map[String, OpenDoc] = Map([])
  let conflicted_paths : Map[String, Bool] = Map([])
  for c in identity_conflicts {
    conflicted_paths.set(c.0, true)
  }
  for doc in docs {
    if !conflicted_paths.contains(doc.norm_path) {
      open_by_path.set(doc.norm_path, doc)
    }
  }

  let files : Array[SnapshotFile] = []
  let file_errors : Array[(String, String)] = []
  let loaded_paths : Map[String, Bool] = Map([])
  let per_file_max = limits.max_source_bytes
  let extra_imp_dirs_seen : Map[String, Bool] = Map([])

  // Queue allows loading read-only imported local packages / cue.mod/pkg deps on demand
  let path_queue = initial_paths.copy()
  let queued_paths : Map[String, Bool] = Map([])
  for path in path_queue {
    queued_paths.set(path, true)
  }
  let mut p_head : Int32 = 0

  while p_head < path_queue.length() {
    let p = path_queue[p_head]
    p_head += 1
    if loaded_paths.contains(p) || conflicted_paths.contains(p) {
      continue
    }
    if budget.files_attempted >= ADV_MAX_SCAN_FILES {
      budget.truncated = true
      break
    }
    budget.files_attempted += 1
    loaded_paths.set(p, true)

    let open_doc = open_by_path.get(p)
    let (uri, open_version, source) : (String, Int32?, String) = match
      open_doc {
      Some(d) => {
        // Open documents are already in memory: debit accepted_bytes only, NOT read_work_bytes.
        let u8_len = adv_utf8_byte_len(d.text).to_int64()
        if per_file_max < 0 || u8_len > per_file_max.to_int64() {
          file_errors.push((p, "source file exceeds max_source_bytes limit"))
          budget.truncated = true
          if per_file_max <= 0 {
            break
          }
          continue
        }
        if budget.accepted_bytes + u8_len > budget.max_accepted_bytes {
          file_errors.push((p, "cumulative workspace bytes limit exceeded"))
          budget.truncated = true
          break
        }
        budget.accepted_bytes += u8_len
        (d.uri, Some(d.version), d.text)
      }
      None => {
        let u = resolve_uri_for_path(docs, p)
        let rem = budget.max_accepted_bytes - budget.accepted_bytes
        let rem_work = budget.max_read_work_bytes - budget.read_work_bytes
        if per_file_max < 0 ||
          rem < 0L ||
          rem_work < 0L ||
          (rem_work == 0L && budget.max_read_work_bytes > 0L) {
          file_errors.push((p, "cumulative workspace bytes limit exceeded"))
          budget.truncated = true
          break
        }
        let capped_by_rem = rem < per_file_max.to_int64()
        let mut read_limit_i64 = if capped_by_rem {
          rem
        } else {
          per_file_max.to_int64()
        }
        let capped_by_work = rem_work < read_limit_i64
        if capped_by_work {
          read_limit_i64 = rem_work
        }
        let read_limit = clamp_i64_to_i32(read_limit_i64)
        match (overlay_fs.read_file)(p, read_limit) {
          Ok(s) => {
            let u8_len = adv_utf8_byte_len(s).to_int64()
            budget.read_work_bytes += u8_len
            if u8_len > per_file_max.to_int64() {
              file_errors.push(
                (p, "source file exceeds max_source_bytes limit"),
              )
              budget.truncated = true
              if budget.read_work_bytes >= budget.max_read_work_bytes {
                break
              }
              continue
            }
            if budget.accepted_bytes + u8_len > budget.max_accepted_bytes {
              file_errors.push((p, "cumulative workspace bytes limit exceeded"))
              budget.truncated = true
              break
            }
            budget.accepted_bytes += u8_len
            (u, None, s)
          }
          Err(TooLarge(actual, lim)) => {
            budget.read_work_bytes += read_limit_i64 + 1L
            if capped_by_rem || capped_by_work {
              file_errors.push((p, "cumulative workspace bytes limit exceeded"))
              budget.truncated = true
              break
            }
            file_errors.push((p, fs_error_message(TooLarge(actual, lim))))
            if budget.read_work_bytes >= budget.max_read_work_bytes {
              budget.truncated = true
              break
            }
            continue
          }
          Err(NotFound(msg))
          | Err(SymlinkRejected(msg))
          | Err(PathEscape(msg)) => {
            file_errors.push((p, msg))
            continue
          }
          Err(InvalidUtf8(msg)) | Err(IoFailure(msg)) => {
            let charge = if read_limit_i64 > 0L { read_limit_i64 } else { 1L }
            budget.read_work_bytes += charge
            file_errors.push((p, msg))
            if budget.read_work_bytes >= budget.max_read_work_bytes {
              budget.truncated = true
              break
            }
            continue
          }
        }
      }
    }

    let (tokens, unit, raw_token_count, ast_node_count) = match
      build_indexed_doc_unit_bounded(uri, p, source, budget) {
      Ok(quad) => quad
      Err(Syntax(msg)) => {
        file_errors.push((p, msg))
        continue
      }
      Err(SingleFileBudget(msg)) => {
        file_errors.push((p, msg))
        continue
      }
      Err(WorkspaceBudget(msg)) => {
        file_errors.push((p, msg))
        break
      }
    }

    let dir = mod_parent_dir(p).unwrap_or(".")
    let man = find_enclosing_manifest(manifests, dir)
    let resolved_imports : Map[String, String] = Map([])
    let (manifest_root, import_prefix) = match man {
      Some(m) => {
        // Validate every import strictly BEFORE any FS access, then mirror modsys
        // local -> cue.mod/{pkg,gen,usr} resolution with per-segment probing (C5)
        for imp in unit.ast.imports {
          for spec in imp.specs {
            match parse_and_validate_adv_import(spec.path) {
              ParsedImpStdlib => ()
              ParsedImpInvalid(reason) => file_errors.push((p, reason))
              ParsedImpPkg(base_path, target_pkg_name) =>
                match resolve_import_dir_with_fs(overlay_fs, m, base_path) {
                  FsImpDir(imp_dir) => {
                    resolved_imports.set(
                      spec.path,
                      "pkg:\{imp_dir}::\{target_pkg_name}",
                    )
                    if !extra_imp_dirs_seen.contains(imp_dir) &&
                      !scanned_dirs_seen.contains(imp_dir) {
                      if extra_imp_dirs_seen.length() >=
                        ADV_MAX_EXTRA_IMPORT_DIRS ||
                        budget.dirs_scanned >= ADV_MAX_SCAN_DIRS {
                        budget.truncated = true
                      } else {
                        extra_imp_dirs_seen.set(imp_dir, true)
                        scanned_dirs_seen.set(imp_dir, true)
                        let tmp_set : Map[String, Bool] = Map([])
                        scan_single_readonly_dir(
                          overlay_fs,
                          imp_dir,
                          tmp_set,
                          dir_errors,
                          budget,
                          existing_file_count=path_queue.length(),
                        )
                        let new_paths : Array[String] = []
                        for np, _ in tmp_set {
                          if !queued_paths.contains(np) {
                            new_paths.push(np)
                          }
                        }
                        new_paths.sort()
                        for np in new_paths {
                          if path_queue.length() >= ADV_MAX_SCAN_FILES {
                            budget.truncated = true
                            break
                          }
                          queued_paths.set(np, true)
                          path_queue.push(np)
                        }
                      }
                    }
                  }
                  FsImpNotFound => ()
                  FsImpError(reason) => dir_errors.push((p, reason))
                }
            }
          }
        }
        (Some(m.root_dir), Some(m.import_prefix))
      }
      None => {
        for imp in unit.ast.imports {
          for spec in imp.specs {
            match parse_and_validate_adv_import(spec.path) {
              ParsedImpInvalid(reason) => file_errors.push((p, reason))
              _ => ()
            }
          }
        }
        (None, None)
      }
    }
    let pkg_name = match unit.ast.package_clause {
      Some(pc) => Some(pc.name)
      None => None
    }
    let pkg_key = match pkg_name {
      Some(pn) => "pkg:\{dir}::\{pn}"
      None => "anon:\{p}"
    }
    let in_ws = adv_is_scannable_cue_path(p) &&
      is_in_explicit_workspace(p, eff_roots)
    files.push({
      uri,
      norm_path: p,
      dir,
      in_workspace: in_ws,
      open_version,
      source,
      unit,
      tokens,
      raw_token_count,
      ast_node_count,
      manifest_root,
      import_prefix,
      pkg_name,
      pkg_key,
      resolved_imports,
    })
  }

  files.sort_by(fn(a, b) {
    let pc = a.norm_path.compare(b.norm_path)
    if pc != 0 {
      pc
    } else {
      a.uri.compare(b.uri)
    }
  })

  let file_by_uri : Map[String, Int32] = Map([])
  for i, f in files {
    file_by_uri.set(f.uri, i)
  }
  let complete = !budget.truncated &&
    dir_errors.is_empty() &&
    file_errors.is_empty() &&
    identity_conflicts.is_empty()
  {
    files,
    file_by_uri,
    file_errors,
    dir_errors,
    identity_conflicts,
    total_bytes: budget.accepted_bytes,
    scan_truncated: budget.truncated,
    complete,
  }
}

///|
/// Builds the post-edit virtual snapshot strictly from frozen `before_snap`
/// without re-scanning or re-reading live disk (B7), enforcing the same
/// `WorkspaceScanBudget` byte, token, and AST node ceilings.
fn rebuild_snapshot_from_frozen(
  before_snap : WorkspaceSnapshot,
  modified_by_norm_path : Map[String, String],
  limits : @eval.EvalLimits,
) -> (WorkspaceSnapshot, Array[(String, String)]) {
  let files : Array[SnapshotFile] = []
  let file_errors : Array[(String, String)] = before_snap.file_errors.copy()
  let budget = WorkspaceScanBudget::new(limits)
  budget.truncated = before_snap.scan_truncated
  let per_file_max = limits.max_source_bytes.to_int64()

  for bf in before_snap.files {
    match modified_by_norm_path.get(bf.norm_path) {
      Some(new_src) => {
        let u8_len = adv_utf8_byte_len(new_src).to_int64()
        if per_file_max < 0L ||
          u8_len > per_file_max ||
          budget.accepted_bytes + u8_len > budget.max_accepted_bytes {
          file_errors.push(
            (bf.norm_path, "post-edit source exceeds resource limit"),
          )
          budget.truncated = true
          break
        }
        budget.accepted_bytes += u8_len
        let (tokens, unit, raw_token_count, ast_node_count) = match
          build_indexed_doc_unit_bounded(bf.uri, bf.norm_path, new_src, budget) {
          Ok(quad) => quad
          Err(Syntax(msg)) => {
            file_errors.push((bf.norm_path, msg))
            continue
          }
          Err(SingleFileBudget(msg)) | Err(WorkspaceBudget(msg)) => {
            file_errors.push((bf.norm_path, msg))
            budget.truncated = true
            break
          }
        }
        let pkg_name = match unit.ast.package_clause {
          Some(pc) => Some(pc.name)
          None => None
        }
        let pkg_key = match pkg_name {
          Some(pn) => "pkg:\{bf.dir}::\{pn}"
          None => "anon:\{bf.norm_path}"
        }
        files.push({
          ..bf,
          source: new_src,
          unit,
          tokens,
          raw_token_count,
          ast_node_count,
          pkg_name,
          pkg_key,
        })
      }
      None => {
        let u8_len = adv_utf8_byte_len(bf.source).to_int64()
        if per_file_max < 0L ||
          u8_len > per_file_max ||
          budget.accepted_bytes + u8_len > budget.max_accepted_bytes {
          file_errors.push(
            (bf.norm_path, "post-edit source exceeds resource limit"),
          )
          budget.truncated = true
          break
        }
        let tok_i64 = bf.raw_token_count.to_int64()
        let ast_i64 = bf.ast_node_count.to_int64()
        if budget.token_count + tok_i64 > budget.max_workspace_tokens ||
          budget.ast_nodes + ast_i64 > budget.max_workspace_ast_nodes {
          file_errors.push(
            (bf.norm_path, "post-edit workspace AST/token limit exceeded"),
          )
          budget.truncated = true
          break
        }
        budget.accepted_bytes += u8_len
        budget.token_count += tok_i64
        budget.ast_nodes += ast_i64
        files.push(bf)
      }
    }
  }

  let file_by_uri : Map[String, Int32] = Map([])
  for i, f in files {
    file_by_uri.set(f.uri, i)
  }
  let complete = !budget.truncated &&
    before_snap.dir_errors.is_empty() &&
    file_errors.is_empty() &&
    before_snap.identity_conflicts.is_empty()
  (
    {
      files,
      file_by_uri,
      file_errors,
      dir_errors: before_snap.dir_errors,
      identity_conflicts: before_snap.identity_conflicts,
      total_bytes: budget.accepted_bytes,
      scan_truncated: budget.truncated,
      complete,
    },
    file_errors,
  )
}

///|
#derive(Eq)
priv enum BindingKind {
  BPackageField
  BStructField
  BLet
  BAlias
  BPatternAlias
  BCompForKey
  BCompForVal
  BCompLet
  BImportAlias
}

///|
#derive(Eq)
priv enum OccRole {
  Decl
  Ref
}

///|
priv struct Occurrence {
  file_idx : Int32
  file_uri : String
  span : @syntax.Span
  binding_id : Int32?
  name : String
  role : OccRole
  is_implicit_import : Bool
}

///|
priv struct BindingInfo {
  id : Int32
  name : String
  ident_kind : @syntax.IdentKind
  kind : BindingKind
  scope_id : Int32
  member_scope : Int32?
  file_uri : String
  unsafe_reason : String?
  is_opaque_binding : Bool
  is_stdlib_import : Bool
  for_iter_src : (String, Int32, @syntax.Expr)?
}

///|
priv struct AdvImplicitImport {
  pkg_scope : Int32?
  is_stdlib : Bool
}

///|
priv struct AdvCompBody {
  file_uri : String
  body_lex_sc : Int32
  body_expr : @syntax.Expr
}

///|
priv struct AdvListSource {
  file_uri : String
  lex_sc : Int32
  elems : Array[@syntax.Expr]
  ellipsis : @syntax.Expr?
  comp_bodies : Array[AdvCompBody]
}

///|
/// Separates structural field identity (`fields` / `member_scope`) from block-level
/// lexical bindings (`locals`, linked `linked_member_sc`, and comprehension `parent`).
priv struct ScopeNode {
  parent : Int32?
  linked_member_sc : Int32?
  anc_scopes : Array[Int32]
  child_scopes : Array[Int32]
  fields : Map[String, Int32]
  string_fields : Map[String, Bool]
  string_field_scopes : Map[String, Array[Int32]]
  locals : Map[String, Int32]
  implicit_imports : Map[String, AdvImplicitImport]
  inherited_exprs : Array[(String, Int32, @syntax.Expr)]
  embed_exprs : Array[(String, Int32, @syntax.Expr)]
  list_elems : Array[(String, Int32, Array[@syntax.Expr])] // static list literal bindings for `arr[0].port`
  mut shorthand_steps : Int32
  mut has_dynamic_label : Bool
}

///|
priv struct RiskInfo {
  unsafe_reason : String
  target_scope : Int32?
  target_field_name : String?
}

///|
priv struct BindingWorkBudget {
  mut used : Int32
  mut exhausted : Bool
}

///|
fn pack_i32_pair(a : Int32, b : Int32) -> Int64 {
  ((a.to_int64() & 0xFFFFFFFFL) << 32) | (b.to_int64() & 0xFFFFFFFFL)
}

///|
fn BindingWorkBudget::new() -> BindingWorkBudget {
  { used: 0, exhausted: false, }
}

///|
priv struct BindingIndex {
  scopes : Array[ScopeNode]
  bindings : Array[BindingInfo]
  binding_redirect : Array[Int32]
  occurrences : Array[Occurrence]
  occ_by_binding : Array[Array[Int32]]
  pkg_scopes : Map[String, Int32]
  file_scopes : Map[String, Int32]
  file_pkg_scopes : Map[String, Int32]
  pkg_member_specializations : Map[String, Int32]
  scope_pkg : Map[Int32, Int32]
  conjunctions : Array[(String, Int32, @syntax.Expr)]
  risks : Array[RiskInfo]
  index_errors : Array[String]
  embed_scopes_cache : Map[Int64, (Array[Int32], Bool)]
  embed_fields_cache : Map[Int64, Map[String, Array[Int32]]]
  work_budget : BindingWorkBudget
  mut unification_truncated : Bool
}

///|
fn local_key(file_uri : String, name : String) -> String {
  "\{file_uri}::\{name}"
}

///|
fn ast_key(tag : String, uri : String, span : @syntax.Span) -> String {
  "\{tag}:\{uri}:\{span.start.offset}:\{span.end.offset}"
}

///|
fn BindingIndex::new(work_budget? : BindingWorkBudget) -> BindingIndex {
  let eff_budget = match work_budget {
    Some(b) => b
    None => BindingWorkBudget::new()
  }
  {
    scopes: [],
    bindings: [],
    binding_redirect: [],
    occurrences: [],
    occ_by_binding: [],
    pkg_scopes: Map([]),
    file_scopes: Map([]),
    file_pkg_scopes: Map([]),
    pkg_member_specializations: Map([]),
    scope_pkg: Map([]),
    conjunctions: [],
    risks: [],
    index_errors: [],
    embed_scopes_cache: Map([]),
    embed_fields_cache: Map([]),
    work_budget: eff_budget,
    unification_truncated: eff_budget.exhausted,
  }
}

///|
fn BindingIndex::consume_work(self : BindingIndex, cost : Int32) -> Bool {
  if self.unification_truncated || self.work_budget.exhausted {
    self.unification_truncated = true
    return false
  }
  if cost <= 0 {
    return true
  }
  if self.work_budget.used > ADV_MAX_BINDING_WORK_STEPS - cost {
    self.work_budget.exhausted = true
    self.unification_truncated = true
    return false
  }
  self.work_budget.used += cost
  true
}

///|
fn BindingIndex::add_scope(
  self : BindingIndex,
  parent : Int32?,
  linked_member_sc : Int32?,
) -> Int32 {
  let id : Int32 = self.scopes.length()
  self.scopes.push({
    parent,
    linked_member_sc,
    anc_scopes: [],
    child_scopes: [],
    fields: Map([]),
    string_fields: Map([]),
    string_field_scopes: Map([]),
    locals: Map([]),
    implicit_imports: Map([]),
    inherited_exprs: [],
    embed_exprs: [],
    list_elems: [],
    shorthand_steps: 0,
    has_dynamic_label: false,
  })
  id
}

///|
fn BindingIndex::add_binding(
  self : BindingIndex,
  name : String,
  ident_kind : @syntax.IdentKind,
  kind : BindingKind,
  scope_id : Int32,
  with_member_scope : Bool,
  file_uri : String,
) -> (Int32, Int32?) {
  let id : Int32 = self.bindings.length()
  let member_scope : Int32? = if with_member_scope {
    Some(self.add_scope(None, None))
  } else {
    None
  }
  self.bindings.push({
    id,
    name,
    ident_kind,
    kind,
    scope_id,
    member_scope,
    file_uri,
    unsafe_reason: None,
    is_opaque_binding: false,
    is_stdlib_import: false,
    for_iter_src: None,
  })
  self.binding_redirect.push(id)
  self.occ_by_binding.push([])
  (id, member_scope)
}

///|
fn BindingIndex::canonical_bid(self : BindingIndex, bid : Int32) -> Int32 {
  let n = self.binding_redirect.length()
  if bid < 0 || bid >= n {
    self.unification_truncated = true
    return bid
  }
  let first_next = self.binding_redirect[bid]
  if first_next == bid {
    return bid
  }
  if first_next >= 0 &&
    first_next < n &&
    self.binding_redirect[first_next] == first_next {
    return first_next
  }
  // General multi-hop walk: validate bounds & acyclicity BEFORE compressing paths.
  let path : Array[Int32] = []
  let seen : Map[Int32, Bool] = Map([])
  let mut cur = bid
  let mut found_root : Int32? = None
  for _ in 0..<=n {
    if cur < 0 || cur >= n {
      self.unification_truncated = true
      return cur
    }
    let next = self.binding_redirect[cur]
    if next == cur {
      found_root = Some(cur)
      break
    }
    if seen.contains(cur) {
      self.unification_truncated = true
      return cur
    }
    if !self.consume_work(1) {
      return cur
    }
    seen.set(cur, true)
    path.push(cur)
    cur = next
  }
  match found_root {
    Some(root) => {
      for node in path {
        self.binding_redirect[node] = root
      }
      root
    }
    None => {
      self.unification_truncated = true
      cur
    }
  }
}

///|
fn BindingIndex::mark_unsafe(
  self : BindingIndex,
  bid : Int32,
  reason : String,
) -> Unit {
  let cbid = self.canonical_bid(bid)
  if cbid < 0 || cbid >= self.bindings.length() {
    return
  }
  let b = self.bindings[cbid]
  if b.unsafe_reason is None {
    self.bindings[cbid] = { ..b, unsafe_reason: Some(reason), }
  }
}

///|
fn BindingIndex::add_occ(
  self : BindingIndex,
  file_idx : Int32,
  file_uri : String,
  span : @syntax.Span,
  binding_id : Int32?,
  name : String,
  role : OccRole,
  is_implicit_import : Bool,
) -> Int32 {
  let idx : Int32 = self.occurrences.length()
  let cbid_opt = binding_id.map(fn(id) { self.canonical_bid(id) })
  self.occurrences.push({
    file_idx,
    file_uri,
    span,
    binding_id: cbid_opt,
    name,
    role,
    is_implicit_import,
  })
  match cbid_opt {
    Some(bid) => self.occ_by_binding[bid].push(idx)
    None => ()
  }
  idx
}

///|
fn BindingIndex::get_or_create_field_binding(
  self : BindingIndex,
  member_sc : Int32,
  name : String,
  ident_kind : @syntax.IdentKind,
  is_pkg_level : Bool,
  file_uri : String,
) -> (Int32, Int32) {
  let sc = self.scopes[member_sc]
  match sc.fields.get(name) {
    Some(raw_bid) => {
      let bid = self.canonical_bid(raw_bid)
      match self.bindings[bid].member_scope {
        Some(ms) => (bid, ms)
        None => {
          let ms = self.add_scope(None, None)
          let prev = self.bindings[bid]
          self.bindings[bid] = { ..prev, member_scope: Some(ms), }
          (bid, ms)
        }
      }
    }
    None => {
      let kind : BindingKind = if is_pkg_level {
        BPackageField
      } else {
        BStructField
      }
      let (bid, ms_opt) = self.add_binding(
        name, ident_kind, kind, member_sc, true, file_uri,
      )
      sc.fields.set(name, bid)
      let ms = match ms_opt {
        Some(s) => s
        None => self.add_scope(None, None)
      }
      (bid, ms)
    }
  }
}

///|
/// Registers a lexical local binding (`let`, alias, comprehension var, import alias).
/// Never silently reuses an incompatible binding kind (eliminating B10 panics).
fn BindingIndex::allocate_local_binding(
  self : BindingIndex,
  lex_sc : Int32,
  name : String,
  ident_kind : @syntax.IdentKind,
  kind : BindingKind,
  with_member_scope : Bool,
  file_uri : String,
) -> (Int32, Int32?) {
  let sc = self.scopes[lex_sc]
  let lkey = local_key(file_uri, name)
  let existing_bid = sc.locals.get(lkey)
  let (bid, ms_opt) = self.add_binding(
    name, ident_kind, kind, lex_sc, with_member_scope, file_uri,
  )
  match existing_bid {
    Some(prev_id) => {
      let msg = "conflicting local declaration '\{name}' in \{file_uri}"
      self.index_errors.push(msg)
      let prev = self.bindings[prev_id]
      self.bindings[prev_id] = { ..prev, unsafe_reason: Some(msg), }
      let cur = self.bindings[bid]
      self.bindings[bid] = { ..cur, unsafe_reason: Some(msg), }
    }
    None => sc.locals.set(lkey, bid)
  }
  (bid, ms_opt)
}

///|
fn BindingIndex::specialize_member_scope(
  self : BindingIndex,
  ctx_pkg_sc : Int32,
  ms : Int32,
) -> Int32 {
  if ctx_pkg_sc < 0 || ctx_pkg_sc >= self.scopes.length() {
    return ms
  }
  match self.pkg_member_specializations.get("\{ctx_pkg_sc}::\{ms}") {
    Some(spec) => return spec
    None => ()
  }
  let anc_list = self.scopes[ctx_pkg_sc].anc_scopes
  if anc_list.is_empty() {
    return ms
  }
  let visited : Map[Int32, Bool] = Map([(ctx_pkg_sc, true)])
  let queue : Array[Int32] = []
  for a in anc_list {
    if !visited.contains(a) {
      visited.set(a, true)
      queue.push(a)
    }
  }
  let mut head : Int32 = 0
  while head < queue.length() {
    if !self.consume_work(1) {
      return ms
    }
    let anc = queue[head]
    head += 1
    match self.pkg_member_specializations.get("\{anc}::\{ms}") {
      Some(spec) => return spec
      None => ()
    }
    for pa in self.scopes[anc].anc_scopes {
      if !visited.contains(pa) {
        visited.set(pa, true)
        queue.push(pa)
      }
    }
  }
  ms
}

///|
fn collect_scope_ancestors(idx : BindingIndex, root_sc : Int32) -> Array[Int32] {
  let root_ancs = idx.scopes[root_sc].anc_scopes
  if root_ancs.is_empty() {
    return []
  }
  let out : Array[Int32] = []
  let visited : Map[Int32, Bool] = Map([(root_sc, true)])
  let queue : Array[Int32] = [root_sc]
  let mut head : Int32 = 0
  while head < queue.length() {
    if !idx.consume_work(1) {
      return out
    }
    let cur = queue[head]
    head += 1
    for a in idx.scopes[cur].anc_scopes {
      if !visited.contains(a) {
        visited.set(a, true)
        out.push(a)
        queue.push(a)
      }
    }
  }
  out
}

///|
/// Collects upward `anc_scopes` and downward `child_scopes` without walking
/// upward-then-downward into sibling subpackages (C3 + C4).
fn collect_scope_inheritance_family(
  idx : BindingIndex,
  root_sc : Int32,
) -> Array[Int32] {
  if !idx.consume_work(1) {
    return [root_sc]
  }
  let root = idx.scopes[root_sc]
  if root.anc_scopes.is_empty() && root.child_scopes.is_empty() {
    return [root_sc]
  }
  let out : Array[Int32] = [root_sc]
  let seen : Map[Int32, Bool] = Map([(root_sc, true)])
  let up_q : Array[Int32] = [root_sc]
  let mut up_head : Int32 = 0
  while up_head < up_q.length() {
    if !idx.consume_work(1) {
      return out
    }
    let cur = up_q[up_head]
    up_head += 1
    for a in idx.scopes[cur].anc_scopes {
      if !seen.contains(a) {
        seen.set(a, true)
        out.push(a)
        up_q.push(a)
      }
    }
  }
  let down_q : Array[Int32] = [root_sc]
  let mut down_head : Int32 = 0
  while down_head < down_q.length() {
    if !idx.consume_work(1) {
      return out
    }
    let cur = down_q[down_head]
    down_head += 1
    for c in idx.scopes[cur].child_scopes {
      if !seen.contains(c) {
        seen.set(c, true)
        out.push(c)
        down_q.push(c)
      }
    }
  }
  out
}

///|
fn BindingIndex::lookup_field_in_pkg_chain(
  self : BindingIndex,
  member_sc : Int32,
  name : String,
) -> Int32? {
  let root_sc = self.scopes[member_sc]
  match root_sc.fields.get(name) {
    Some(bid) => return Some(self.canonical_bid(bid))
    None => ()
  }
  if root_sc.anc_scopes.is_empty() {
    return None
  }
  let visited : Map[Int32, Bool] = Map([(member_sc, true)])
  let queue : Array[Int32] = []
  for anc_sc_id in root_sc.anc_scopes {
    if !visited.contains(anc_sc_id) {
      visited.set(anc_sc_id, true)
      queue.push(anc_sc_id)
    }
  }
  let mut head : Int32 = 0
  while head < queue.length() {
    if !self.consume_work(1) {
      return None
    }
    let cur = queue[head]
    head += 1
    let sc = self.scopes[cur]
    match sc.fields.get(name) {
      Some(bid) => return Some(self.canonical_bid(bid))
      None => ()
    }
    for anc_sc_id in sc.anc_scopes {
      if !visited.contains(anc_sc_id) {
        visited.set(anc_sc_id, true)
        queue.push(anc_sc_id)
      }
    }
  }
  None
}

///|
/// Walks lexical scopes innermost-out (`lex_sc -> parent -> ...`).
/// At each lexical scope, checks `locals` (for `file_uri`), `fields` (if any),
/// `linked_member_sc` (and ancestor package fields), and `implicit_imports` on `file_sc`.
fn BindingIndex::lookup_lexical(
  self : BindingIndex,
  start_lex_sc : Int32,
  file_sc : Int32,
  file_uri : String,
  name : String,
) -> Int32? {
  let lkey = local_key(file_uri, name)
  let ctx_pkg_sc = self.file_pkg_scopes.get(file_uri).unwrap_or(-1)
  let mut cur : Int32? = Some(start_lex_sc)
  let mut hops : Int32 = 0
  while true {
    match cur {
      Some(sc_id) => {
        hops += 1
        if hops > 1 && !self.consume_work(1) {
          return None
        }
        let sc = self.scopes[sc_id]
        match sc.locals.get(lkey) {
          Some(bid) => return Some(self.canonical_bid(bid))
          None => ()
        }
        match sc.fields.get(name) {
          Some(bid) => return Some(self.canonical_bid(bid))
          None => ()
        }
        if sc_id == file_sc && sc.implicit_imports.contains(name) {
          return None
        }
        match sc.linked_member_sc {
          Some(raw_msc) => {
            let msc = self.specialize_member_scope(ctx_pkg_sc, raw_msc)
            match self.lookup_field_in_pkg_chain(msc, name) {
              Some(bid) => return Some(bid)
              None => ()
            }
          }
          None => ()
        }
        cur = sc.parent
      }
      None => break
    }
  }
  None
}

///|
fn BindingIndex::is_implicit_import_ref(
  self : BindingIndex,
  start_lex_sc : Int32,
  file_sc : Int32,
  file_uri : String,
  name : String,
) -> (Bool, AdvImplicitImport?) {
  if file_sc < 0 ||
    file_sc >= self.scopes.length() ||
    !self.scopes[file_sc].implicit_imports.contains(name) {
    return (false, None)
  }
  let lkey = local_key(file_uri, name)
  let ctx_pkg_sc = self.file_pkg_scopes.get(file_uri).unwrap_or(-1)
  let mut cur : Int32? = Some(start_lex_sc)
  let mut hops : Int32 = 0
  while true {
    match cur {
      Some(sc_id) => {
        hops += 1
        if hops > 1 && !self.consume_work(1) {
          return (false, None)
        }
        let sc = self.scopes[sc_id]
        if sc.locals.contains(lkey) || sc.fields.contains(name) {
          return (false, None)
        }
        if sc_id == file_sc {
          match sc.implicit_imports.get(name) {
            Some(imp_info) => return (true, Some(imp_info))
            None => ()
          }
        }
        match sc.linked_member_sc {
          Some(raw_msc) => {
            let msc = self.specialize_member_scope(ctx_pkg_sc, raw_msc)
            if self.lookup_field_in_pkg_chain(msc, name) is Some(_) {
              return (false, None)
            }
          }
          None => ()
        }
        cur = sc.parent
      }
      None => break
    }
  }
  (false, None)
}

///|
priv struct Pass1Result {
  index : BindingIndex
  scope_map : Map[String, Int32]
}

///|
fn flatten_and_chain_same_scope(expr : @syntax.Expr) -> Array[@syntax.Expr] {
  let terms : Array[@syntax.Expr] = []
  let stack : Array[@syntax.Expr] = [expr]
  while !stack.is_empty() {
    let cur = stack.pop().unwrap()
    match cur {
      Binary(And, l, r, _) => {
        stack.push(r)
        stack.push(l)
      }
      Paren(inner, _) => stack.push(inner)
      _ => terms.push(cur)
    }
  }
  terms
}

///|
fn flatten_and_chain_unwrap_alias(expr : @syntax.Expr) -> Array[@syntax.Expr] {
  let terms : Array[@syntax.Expr] = []
  let stack : Array[@syntax.Expr] = [expr]
  while !stack.is_empty() {
    let cur = stack.pop().unwrap()
    match cur {
      Binary(And, l, r, _) => {
        stack.push(r)
        stack.push(l)
      }
      Paren(inner, _) | Alias(_, inner, _) => stack.push(inner)
      _ => terms.push(cur)
    }
  }
  terms
}

///|
fn flatten_non_and_binary_chain(expr : @syntax.Expr) -> Array[@syntax.Expr] {
  let terms : Array[@syntax.Expr] = []
  let stack : Array[@syntax.Expr] = [expr]
  while !stack.is_empty() {
    let cur = stack.pop().unwrap()
    match cur {
      Binary(op, l, r, _) if op != And => {
        stack.push(r)
        stack.push(l)
      }
      _ => terms.push(cur)
    }
  }
  terms
}

///|
fn pass1_collect_decls(
  idx : BindingIndex,
  scope_map : Map[String, Int32],
  f : SnapshotFile,
  lex_sc : Int32,
  member_sc : Int32,
  is_pkg_level : Bool,
  is_comp_body : Bool,
  decls : Array[@syntax.Decl],
  dedup_and_chains~ : Bool = true,
) -> Unit {
  for di, decl in decls {
    if idx.unification_truncated || (di % 4 == 0 && !idx.consume_work(1)) {
      return
    }
    match decl {
      Field(labels, rhs, _, dspan) => {
        scope_map.set(ast_key("decl", f.uri, dspan), lex_sc)
        let mut cur_member_sc = member_sc
        let mut cur_lex_sc = lex_sc
        let mut cur_pkg_level = is_pkg_level
        let mut cur_comp_body = is_comp_body
        let mut last_field_alias_bid : Int32? = None
        let n = labels.length()
        for li in 0..<n {
          if li > 0 && !idx.consume_work(1) {
            return
          }
          let fl = labels[li]
          scope_map.set(ast_key("fl", f.uri, fl.span), cur_lex_sc)

          let mut cur_alias_bid : Int32? = None
          match fl.alias_name {
            Some(aname) => {
              let (aid, _) = idx.allocate_local_binding(
                cur_lex_sc,
                aname,
                Regular,
                BAlias,
                true,
                f.uri,
              )
              cur_alias_bid = Some(aid)
              match
                f.tokens.find_alias_before_assign(
                  fl.span.start.offset,
                  fl.label.span().start.offset,
                  aname,
                ) {
                Some(aspan) =>
                  ignore(
                    idx.add_occ(-1, f.uri, aspan, Some(aid), aname, Decl, false),
                  )
                None => ()
              }
            }
            None => ()
          }
          if li == n - 1 {
            last_field_alias_bid = cur_alias_bid
          }

          // Walk dynamic/pattern label expressions BEFORE binding `Pattern` alias (B1)
          match fl.label {
            Ident(name, ikind, lspan) => {
              let (bid, next_ms) = idx.get_or_create_field_binding(
                cur_member_sc,
                name,
                ikind,
                cur_pkg_level,
                f.uri,
              )
              if cur_comp_body {
                idx.scopes[lex_sc].fields.set(name, bid)
              }
              match cur_alias_bid {
                Some(aid) => {
                  // Field alias `X=foo:` shares `foo`'s member_scope so `X.sub` resolves!
                  let prev = idx.bindings[aid]
                  idx.bindings[aid] = { ..prev, member_scope: Some(next_ms), }
                }
                None => ()
              }
              match f.tokens.find_ident_in_span(lspan, name, ikind) {
                Some(tspan) =>
                  ignore(
                    idx.add_occ(-1, f.uri, tspan, Some(bid), name, Decl, false),
                  )
                None => ()
              }
              let step_lex = idx.add_scope(Some(cur_lex_sc), Some(next_ms))
              cur_member_sc = next_ms
              cur_lex_sc = step_lex
              cur_pkg_level = false
              cur_comp_body = false
            }
            StringLit(sval, _) => {
              idx.scopes[cur_member_sc].string_fields.set(sval, true)
              let next_ms = idx.add_scope(None, None)
              match idx.scopes[cur_member_sc].string_field_scopes.get(sval) {
                Some(arr) => arr.push(next_ms)
                None =>
                  idx.scopes[cur_member_sc].string_field_scopes.set(sval, [
                    next_ms,
                  ])
              }
              let step_lex = idx.add_scope(Some(cur_lex_sc), Some(next_ms))
              cur_member_sc = next_ms
              cur_lex_sc = step_lex
              cur_pkg_level = false
              cur_comp_body = false
            }
            Pattern(pat_alias, pat_expr, pspan) => {
              pass1_collect_expr(
                idx,
                scope_map,
                f,
                cur_lex_sc,
                cur_member_sc,
                pat_expr,
                false,
                dedup_and_chains~,
              )
              if idx.unification_truncated {
                return
              }
              let next_ms = idx.add_scope(None, None)
              let pat_lex = idx.add_scope(Some(cur_lex_sc), Some(next_ms))
              match pat_alias {
                Some(pname) => {
                  let (pid, _) = idx.allocate_local_binding(
                    pat_lex,
                    pname,
                    Regular,
                    BPatternAlias,
                    false,
                    f.uri,
                  )
                  let pb = idx.bindings[pid]
                  idx.bindings[pid] = { ..pb, is_opaque_binding: true, }
                  match
                    f.tokens.find_alias_before_assign(
                      pspan.start.offset,
                      pat_expr.span().start.offset,
                      pname,
                    ) {
                    Some(aspan) =>
                      ignore(
                        idx.add_occ(
                          -1,
                          f.uri,
                          aspan,
                          Some(pid),
                          pname,
                          Decl,
                          false,
                        ),
                      )
                    None => ()
                  }
                }
                None => ()
              }
              cur_member_sc = next_ms
              cur_lex_sc = pat_lex
              cur_pkg_level = false
              cur_comp_body = false
            }
            DynamicExpr(dyn_expr, _) => {
              idx.scopes[cur_member_sc].has_dynamic_label = true
              pass1_collect_expr(
                idx,
                scope_map,
                f,
                cur_lex_sc,
                cur_member_sc,
                dyn_expr,
                false,
                dedup_and_chains~,
              )
              if idx.unification_truncated {
                return
              }
              let next_ms = idx.add_scope(None, None)
              cur_member_sc = next_ms
              cur_lex_sc = idx.add_scope(Some(cur_lex_sc), Some(next_ms))
              cur_pkg_level = false
              cur_comp_body = false
            }
            DynamicInterp(parts, _) => {
              idx.scopes[cur_member_sc].has_dynamic_label = true
              for p in parts {
                if idx.unification_truncated {
                  return
                }
                if p is Expr(e) {
                  pass1_collect_expr(
                    idx,
                    scope_map,
                    f,
                    cur_lex_sc,
                    cur_member_sc,
                    e,
                    false,
                    dedup_and_chains~,
                  )
                }
              }
              let next_ms = idx.add_scope(None, None)
              cur_member_sc = next_ms
              cur_lex_sc = idx.add_scope(Some(cur_lex_sc), Some(next_ms))
              cur_pkg_level = false
              cur_comp_body = false
            }
          }
          scope_map.set(ast_key("fl_next", f.uri, fl.span), cur_lex_sc)
          if li < n - 1 {
            idx.scopes[cur_member_sc].shorthand_steps += 1
          }
        }
        scope_map.set(ast_key("rhs", f.uri, rhs.span()), cur_lex_sc)
        if !record_list_expr_on_scope(
            idx.scopes[cur_member_sc],
            f.uri,
            cur_lex_sc,
            rhs,
          ) {
          idx.scopes[cur_member_sc].inherited_exprs.push(
            (f.uri, cur_lex_sc, rhs),
          )
        }
        if is_conjunction_rhs(rhs) {
          idx.scopes[cur_member_sc].embed_exprs.push((f.uri, cur_lex_sc, rhs))
        }
        match last_field_alias_bid {
          Some(aid) =>
            if idx.bindings[aid].member_scope is Some(ams) &&
              ams != cur_member_sc {
              if !record_list_expr_on_scope(
                  idx.scopes[ams],
                  f.uri,
                  cur_lex_sc,
                  rhs,
                ) {
                idx.scopes[ams].inherited_exprs.push((f.uri, cur_lex_sc, rhs))
              }
              if is_conjunction_rhs(rhs) {
                idx.scopes[ams].embed_exprs.push((f.uri, cur_lex_sc, rhs))
              }
            }
          None => ()
        }
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          cur_lex_sc,
          cur_member_sc,
          rhs,
          true,
          dedup_and_chains~,
        )
      }
      Let(name, rhs, lspan) => {
        scope_map.set(ast_key("decl", f.uri, lspan), lex_sc)
        let (bid, ms_opt) = idx.allocate_local_binding(
          lex_sc,
          name,
          Regular,
          BLet,
          true,
          f.uri,
        )
        let let_ms = match ms_opt {
          Some(s) => s
          None => idx.add_scope(None, None)
        }
        scope_map.set(ast_key("let_ms", f.uri, lspan), let_ms)
        if !record_list_expr_on_scope(idx.scopes[let_ms], f.uri, lex_sc, rhs) {
          idx.scopes[let_ms].inherited_exprs.push((f.uri, lex_sc, rhs))
        }
        if is_conjunction_rhs(rhs) {
          idx.scopes[let_ms].embed_exprs.push((f.uri, lex_sc, rhs))
        }
        match f.tokens.find_ident_after_kw(lspan, Let, name) {
          Some(tspan) =>
            ignore(idx.add_occ(-1, f.uri, tspan, Some(bid), name, Decl, false))
          None => ()
        }
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          let_ms,
          rhs,
          true,
          dedup_and_chains~,
        )
      }
      Embed(expr, _, dspan) => {
        scope_map.set(ast_key("decl", f.uri, dspan), lex_sc)
        idx.scopes[member_sc].inherited_exprs.push((f.uri, lex_sc, expr))
        idx.scopes[member_sc].embed_exprs.push((f.uri, lex_sc, expr))
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          member_sc,
          expr,
          true,
          dedup_and_chains~,
        )
      }
      Comprehension(clauses, body, cspan) => {
        scope_map.set(ast_key("decl", f.uri, cspan), lex_sc)
        let body_parent = pass1_collect_clauses(
          idx,
          scope_map,
          f,
          lex_sc,
          clauses,
          dedup_and_chains~,
        )
        if idx.unification_truncated {
          return
        }
        // `comp_body_lex` keeps `clause_sc` ABOVE outer `member_sc` in lexical lookup (B2 Scene B)
        let body_lex_sc = idx.add_scope(Some(body_parent), None)
        scope_map.set(ast_key("comp_body", f.uri, cspan), body_lex_sc)
        pass1_collect_decls(
          idx,
          scope_map,
          f,
          body_lex_sc,
          member_sc,
          is_pkg_level,
          true,
          body,
          dedup_and_chains~,
        )
      }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
}

///|
fn record_list_expr_on_scope(
  sc : ScopeNode,
  file_uri : String,
  eval_lex_sc : Int32,
  expr : @syntax.Expr,
) -> Bool {
  match expr {
    Paren(inner, _) | Alias(_, inner, _) =>
      record_list_expr_on_scope(sc, file_uri, eval_lex_sc, inner)
    List(elems, None, _, _) => {
      let arr : Array[@syntax.Expr] = []
      for elem in elems {
        match elem {
          Expr(e) => arr.push(e)
          Comprehension(_, _, _) => return false
        }
      }
      sc.list_elems.push((file_uri, eval_lex_sc, arr))
      true
    }
    _ => false
  }
}

///|
fn pass1_collect_clauses(
  idx : BindingIndex,
  scope_map : Map[String, Int32],
  f : SnapshotFile,
  parent_lex_sc : Int32,
  clauses : Array[@syntax.Clause],
  dedup_and_chains~ : Bool = true,
) -> Int32 {
  let mut cur = parent_lex_sc
  for clause in clauses {
    if !idx.consume_work(1) {
      return cur
    }
    match clause {
      For(k_opt, v_name, src, cspan) => {
        scope_map.set(ast_key("clause_in", f.uri, cspan), cur)
        let dummy_ms = idx.add_scope(None, None)
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          cur,
          dummy_ms,
          src,
          false,
          dedup_and_chains~,
        )
        if idx.unification_truncated {
          return cur
        }
        let next_sc = idx.add_scope(Some(cur), None)
        scope_map.set(ast_key("clause_out", f.uri, cspan), next_sc)
        match k_opt {
          Some(kname) => {
            if kname != "_" {
              let (kid, _) = idx.allocate_local_binding(
                next_sc,
                kname,
                Regular,
                BCompForKey,
                false,
                f.uri,
              )
              let kb = idx.bindings[kid]
              idx.bindings[kid] = { ..kb, is_opaque_binding: true, }
              match f.tokens.find_for_binder(cspan, kname, false) {
                Some(tspan) =>
                  ignore(
                    idx.add_occ(-1, f.uri, tspan, Some(kid), kname, Decl, false),
                  )
                None => ()
              }
            }
            if v_name != "_" {
              let (vid, _) = idx.allocate_local_binding(
                next_sc,
                v_name,
                Regular,
                BCompForVal,
                false,
                f.uri,
              )
              let vb = idx.bindings[vid]
              idx.bindings[vid] = {
                ..vb,
                is_opaque_binding: true,
                for_iter_src: Some((f.uri, cur, src)),
              }
              match f.tokens.find_for_binder(cspan, v_name, true) {
                Some(tspan) =>
                  ignore(
                    idx.add_occ(
                      -1,
                      f.uri,
                      tspan,
                      Some(vid),
                      v_name,
                      Decl,
                      false,
                    ),
                  )
                None => ()
              }
            }
          }
          None =>
            if v_name != "_" {
              let (vid, _) = idx.allocate_local_binding(
                next_sc,
                v_name,
                Regular,
                BCompForVal,
                false,
                f.uri,
              )
              let vb = idx.bindings[vid]
              idx.bindings[vid] = {
                ..vb,
                is_opaque_binding: true,
                for_iter_src: Some((f.uri, cur, src)),
              }
              match f.tokens.find_for_binder(cspan, v_name, false) {
                Some(tspan) =>
                  ignore(
                    idx.add_occ(
                      -1,
                      f.uri,
                      tspan,
                      Some(vid),
                      v_name,
                      Decl,
                      false,
                    ),
                  )
                None => ()
              }
            }
        }
        cur = next_sc
      }
      If(cond, cspan) => {
        scope_map.set(ast_key("clause_in", f.uri, cspan), cur)
        let dummy_ms = idx.add_scope(None, None)
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          cur,
          dummy_ms,
          cond,
          false,
          dedup_and_chains~,
        )
        if idx.unification_truncated {
          return cur
        }
      }
      Let(name, rhs, cspan) => {
        scope_map.set(ast_key("clause_in", f.uri, cspan), cur)
        let dummy_ms = idx.add_scope(None, None)
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          cur,
          dummy_ms,
          rhs,
          false,
          dedup_and_chains~,
        )
        if idx.unification_truncated {
          return cur
        }
        let next_sc = idx.add_scope(Some(cur), None)
        scope_map.set(ast_key("clause_out", f.uri, cspan), next_sc)
        if name != "_" {
          let (bid, ms_opt) = idx.allocate_local_binding(
            next_sc,
            name,
            Regular,
            BCompLet,
            true,
            f.uri,
          )
          if ms_opt is Some(lms) {
            if !record_list_expr_on_scope(idx.scopes[lms], f.uri, cur, rhs) {
              idx.scopes[lms].inherited_exprs.push((f.uri, cur, rhs))
            }
            if is_conjunction_rhs(rhs) {
              idx.scopes[lms].embed_exprs.push((f.uri, cur, rhs))
            }
          }
          match f.tokens.find_ident_after_kw(cspan, Let, name) {
            Some(tspan) =>
              ignore(
                idx.add_occ(-1, f.uri, tspan, Some(bid), name, Decl, false),
              )
            None => ()
          }
        }
        cur = next_sc
      }
    }
  }
  cur
}

///|
fn pass1_collect_expr(
  idx : BindingIndex,
  scope_map : Map[String, Int32],
  f : SnapshotFile,
  lex_sc : Int32,
  target_member_sc : Int32,
  expr : @syntax.Expr,
  attach_struct_to_member : Bool,
  dedup_and_chains~ : Bool = true,
) -> Unit {
  if idx.unification_truncated {
    return
  }
  match expr {
    Struct(decls, sspan) => {
      // Every struct literal gets its OWN fresh lexical scope (for `let` & aliases),
      // while attaching fields to shared `target_member_sc` if `attach_struct_to_member`.
      let eff_ms = if attach_struct_to_member {
        target_member_sc
      } else {
        idx.add_scope(None, None)
      }
      let struct_lex_sc = idx.add_scope(Some(lex_sc), Some(eff_ms))
      scope_map.set(ast_key("struct_lex", f.uri, sspan), struct_lex_sc)
      scope_map.set(ast_key("struct_ms", f.uri, sspan), eff_ms)
      pass1_collect_decls(
        idx,
        scope_map,
        f,
        struct_lex_sc,
        eff_ms,
        false,
        false,
        decls,
        dedup_and_chains~,
      )
    }
    Alias(name, inner, aspan) => {
      if !idx.consume_work(1) {
        return
      }
      let sc = idx.add_scope(Some(lex_sc), None)
      scope_map.set(ast_key("alias", f.uri, aspan), sc)
      if name != "_" {
        let (aid, ms_opt) = idx.allocate_local_binding(
          sc,
          name,
          Regular,
          BAlias,
          true,
          f.uri,
        )
        if ms_opt is Some(ams) {
          if !record_list_expr_on_scope(idx.scopes[ams], f.uri, sc, inner) {
            idx.scopes[ams].inherited_exprs.push((f.uri, sc, inner))
          }
          if is_conjunction_rhs(inner) {
            idx.scopes[ams].embed_exprs.push((f.uri, sc, inner))
          }
        }
        match
          f.tokens.find_alias_before_assign(
            aspan.start.offset,
            inner.span().start.offset,
            name,
          ) {
          Some(tspan) =>
            ignore(idx.add_occ(-1, f.uri, tspan, Some(aid), name, Decl, false))
          None => ()
        }
      }
      // Alias introduces a new lexical scope `sc`: nested conjunctions must register independently.
      pass1_collect_expr(
        idx,
        scope_map,
        f,
        sc,
        target_member_sc,
        inner,
        attach_struct_to_member,
        dedup_and_chains~,
      )
    }
    Paren(inner, _) =>
      pass1_collect_expr(
        idx,
        scope_map,
        f,
        lex_sc,
        target_member_sc,
        inner,
        attach_struct_to_member,
        dedup_and_chains~,
      )
    Binary(And, l, r, _) =>
      if dedup_and_chains {
        // Register ONLY the maximal contiguous same-scope `&` chain root once,
        // flattening direct `And`/`Paren` children iteratively to avoid O(N^2)
        // conjunction re-checking and deep recursion while resetting on every
        // structural/scope boundary (`Struct`, `List`, `Alias`, `Selector`, `Index`, etc.).
        idx.conjunctions.push((f.uri, lex_sc, expr))
        let terms = flatten_and_chain_same_scope(expr)
        if terms.length() >= 8 && !idx.consume_work(terms.length() / 8) {
          return
        }
        for term in terms {
          if idx.unification_truncated {
            return
          }
          pass1_collect_expr(
            idx,
            scope_map,
            f,
            lex_sc,
            target_member_sc,
            term,
            attach_struct_to_member,
            dedup_and_chains~,
          )
        }
      } else {
        idx.conjunctions.push((f.uri, lex_sc, expr))
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          target_member_sc,
          l,
          attach_struct_to_member,
          dedup_and_chains~,
        )
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          target_member_sc,
          r,
          attach_struct_to_member,
          dedup_and_chains~,
        )
      }
    Unary(_, inner, _) | Selector(inner, _, _) =>
      pass1_collect_expr(
        idx,
        scope_map,
        f,
        lex_sc,
        target_member_sc,
        inner,
        false,
        dedup_and_chains~,
      )
    Binary(_, _, _, _) => {
      let terms = flatten_non_and_binary_chain(expr)
      if terms.length() >= 8 && !idx.consume_work(terms.length() / 8) {
        return
      }
      for term in terms {
        if idx.unification_truncated {
          return
        }
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          target_member_sc,
          term,
          false,
          dedup_and_chains~,
        )
      }
    }
    Index(base, key, _) => {
      pass1_collect_expr(
        idx,
        scope_map,
        f,
        lex_sc,
        target_member_sc,
        base,
        false,
        dedup_and_chains~,
      )
      pass1_collect_expr(
        idx,
        scope_map,
        f,
        lex_sc,
        target_member_sc,
        key,
        false,
        dedup_and_chains~,
      )
    }
    Slice(base, lo, hi, _) => {
      pass1_collect_expr(
        idx,
        scope_map,
        f,
        lex_sc,
        target_member_sc,
        base,
        false,
        dedup_and_chains~,
      )
      if lo is Some(e) {
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          target_member_sc,
          e,
          false,
          dedup_and_chains~,
        )
      }
      if hi is Some(e) {
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          target_member_sc,
          e,
          false,
          dedup_and_chains~,
        )
      }
    }
    Call(callee, args, _) => {
      if args.length() >= 8 && !idx.consume_work(args.length() / 8) {
        return
      }
      pass1_collect_expr(
        idx,
        scope_map,
        f,
        lex_sc,
        target_member_sc,
        callee,
        false,
        dedup_and_chains~,
      )
      for a in args {
        if idx.unification_truncated {
          return
        }
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          target_member_sc,
          a,
          false,
          dedup_and_chains~,
        )
      }
    }
    List(elems, ellipsis, _, _) => {
      if elems.length() >= 8 && !idx.consume_work(elems.length() / 8) {
        return
      }
      for elem in elems {
        if idx.unification_truncated {
          return
        }
        match elem {
          Expr(e) =>
            pass1_collect_expr(
              idx,
              scope_map,
              f,
              lex_sc,
              target_member_sc,
              e,
              false,
              dedup_and_chains~,
            )
          Comprehension(clauses, body, cspan) => {
            scope_map.set(ast_key("list_comp", f.uri, cspan), lex_sc)
            let body_sc = pass1_collect_clauses(
              idx,
              scope_map,
              f,
              lex_sc,
              clauses,
              dedup_and_chains~,
            )
            if idx.unification_truncated {
              return
            }
            scope_map.set(ast_key("list_comp_body", f.uri, cspan), body_sc)
            pass1_collect_expr(
              idx,
              scope_map,
              f,
              body_sc,
              target_member_sc,
              body,
              false,
              dedup_and_chains~,
            )
          }
        }
      }
      if ellipsis is Some(e) {
        pass1_collect_expr(
          idx,
          scope_map,
          f,
          lex_sc,
          target_member_sc,
          e,
          false,
          dedup_and_chains~,
        )
      }
    }
    StringInterp(parts, _) => {
      if parts.length() >= 8 && !idx.consume_work(parts.length() / 8) {
        return
      }
      for part in parts {
        if idx.unification_truncated {
          return
        }
        if part is Expr(e) {
          pass1_collect_expr(
            idx,
            scope_map,
            f,
            lex_sc,
            target_member_sc,
            e,
            false,
            dedup_and_chains~,
          )
        }
      }
    }
    BytesInterp(parts, _) => {
      if parts.length() >= 8 && !idx.consume_work(parts.length() / 8) {
        return
      }
      for part in parts {
        if idx.unification_truncated {
          return
        }
        if part is Expr(e) {
          pass1_collect_expr(
            idx,
            scope_map,
            f,
            lex_sc,
            target_member_sc,
            e,
            false,
            dedup_and_chains~,
          )
        }
      }
    }
    _ => ()
  }
}

///|
fn parse_nonneg_int_lit(raw : String) -> Int32? {
  if raw.is_empty() {
    return None
  }
  let mut val : Int64 = 0L
  for ch in raw {
    if ch == '_' {
      continue
    }
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    val = val * 10L + (c - 48).to_int64()
    if val > 2147483647L {
      return None
    }
  }
  Some(val.to_int())
}

///|
const MAX_TARGET_RESOLVE_DEPTH : Int32 = 32

///|
const TARGET_RESOLVE_BUDGET : Int32 = 2048

///|
priv struct TargetResolveBudget {
  mut remaining : Int32
}

///|
priv struct ExprTargetScopes {
  scopes : Array[Int32]
  has_opaque_base : Bool
  is_stdlib_base : Bool
}

///|
fn empty_targets(is_opaque : Bool) -> ExprTargetScopes {
  { scopes: [], has_opaque_base: is_opaque, is_stdlib_base: false, }
}

///|
fn unwrap_paren_alias(expr : @syntax.Expr) -> @syntax.Expr {
  match expr {
    Paren(inner, _) | Alias(_, inner, _) => unwrap_paren_alias(inner)
    _ => expr
  }
}

///|
fn is_conjunction_rhs(expr : @syntax.Expr) -> Bool {
  match unwrap_paren_alias(expr) {
    Binary(And, _, _, _) => true
    _ => false
  }
}

///|
fn is_scalar_builtin_type_name(name : String) -> Bool {
  match name {
    "int"
    | "string"
    | "bool"
    | "bytes"
    | "number"
    | "float"
    | "rune"
    | "uint"
    | "uint8"
    | "int8"
    | "uint16"
    | "int16"
    | "uint32"
    | "int32"
    | "uint64"
    | "int64"
    | "uint128"
    | "int128"
    | "float32"
    | "float64" => true
    _ => false
  }
}

///|
fn is_known_non_struct_expr(expr : @syntax.Expr) -> Bool {
  match unwrap_paren_alias(expr) {
    Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bool(_, _)
    | Null(_)
    | Bottom(_) => true
    Unary(_, inner, _) => is_known_non_struct_expr(inner)
    _ => false
  }
}

///|
fn unwrap_default_expr(expr : @syntax.Expr) -> @syntax.Expr {
  match expr {
    Paren(inner, _) | Alias(_, inner, _) | Unary(Default, inner, _) =>
      unwrap_default_expr(inner)
    _ => expr
  }
}

///|
fn collect_list_expr_targets(
  idx : BindingIndex,
  p1 : Pass1Result,
  file_uri : String,
  lex_sc : Int32,
  file_sc : Int32,
  expr : @syntax.Expr,
  list_idx : Int32,
  visited : Map[Int32, Bool],
  expand_for_vals~ : Bool = false,
  rdepth~ : Int32 = 0,
  budget~ : TargetResolveBudget? = None,
) -> ExprTargetScopes {
  if !idx.consume_work(1) {
    return empty_targets(true)
  }
  let eff_budget = match budget {
    Some(b) => b
    None => { remaining: TARGET_RESOLVE_BUDGET, }
  }
  if rdepth > MAX_TARGET_RESOLVE_DEPTH || eff_budget.remaining <= 0 {
    if expand_for_vals {
      idx.unification_truncated = true
    }
    return empty_targets(true)
  }
  eff_budget.remaining -= 1
  let out : Array[Int32] = []
  let mut is_opaque = false
  let ctx_pkg_sc = idx.file_pkg_scopes.get(file_uri).unwrap_or(-1)
  if !expand_for_vals {
    match unwrap_paren_alias(expr) {
      List(elems, None, _, _) =>
        if list_idx >= 0 && list_idx < elems.length() {
          match elems[list_idx] {
            Expr(el) =>
              return resolve_expr_targets(
                idx,
                p1,
                ctx_pkg_sc,
                file_uri,
                lex_sc,
                file_sc,
                el,
                visited.copy(),
                rdepth=rdepth + 1,
                budget=Some(eff_budget),
              )
            Comprehension(_, _, _) => return empty_targets(true)
          }
        } else {
          return empty_targets(true)
        }
      _ => ()
    }

    let base_targets = resolve_expr_targets(
      idx,
      p1,
      ctx_pkg_sc,
      file_uri,
      lex_sc,
      file_sc,
      expr,
      visited.copy(),
      rdepth=rdepth + 1,
      budget=Some(eff_budget),
    )
    if base_targets.has_opaque_base {
      is_opaque = true
    }
    for bs in base_targets.scopes {
      let sc = idx.scopes[bs]
      for le_triple in sc.list_elems {
        let el_uri = le_triple.0
        let el_lex = le_triple.1
        let elems = le_triple.2
        let el_fsc = idx.file_scopes.get(el_uri).unwrap_or(file_sc)
        let el_pkg_sc = idx.file_pkg_scopes.get(el_uri).unwrap_or(ctx_pkg_sc)
        if list_idx >= 0 && list_idx < elems.length() {
          let sub = resolve_expr_targets(
            idx,
            p1,
            el_pkg_sc,
            el_uri,
            el_lex,
            el_fsc,
            elems[list_idx],
            visited.copy(),
            rdepth=rdepth + 1,
            budget=Some(eff_budget),
          )
          for s in sub.scopes {
            if !out.contains(s) {
              out.push(s)
            }
          }
          if sub.has_opaque_base {
            is_opaque = true
          }
        } else {
          is_opaque = true
        }
      }
    }
    if out.is_empty() {
      is_opaque = true
    }
    return { scopes: out, has_opaque_base: is_opaque, is_stdlib_base: false, }
  }

  let collect_elem_expr = fn(
    el_uri : String,
    el_lex : Int32,
    el_fsc : Int32,
    el_pkg : Int32,
    el_expr : @syntax.Expr,
  ) {
    if is_known_non_struct_expr(el_expr) {
      return
    }
    match unwrap_paren_alias(el_expr) {
      Ident(tname, _, _) if is_scalar_builtin_type_name(tname) &&
        idx.lookup_lexical(el_lex, el_fsc, el_uri, tname) is None => return
      _ => ()
    }
    let nested_lists : Array[AdvListSource] = []
    match try_extract_literal_list(p1, el_uri, el_lex, el_expr, nested_lists) {
      Some(_) => {
        is_opaque = true
        for nls in nested_lists {
          expand_iter_list_source(
            idx,
            p1,
            nls,
            0,
            out,
            visited.copy(),
            rdepth=rdepth + 1,
            budget=Some(eff_budget),
          )
        }
      }
      None => {
        let sub = resolve_expr_targets(
          idx,
          p1,
          el_pkg,
          el_uri,
          el_lex,
          el_fsc,
          el_expr,
          visited.copy(),
          expand_for_vals=true,
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
        for s in sub.scopes {
          if !out.contains(s) {
            out.push(s)
          }
        }
        if sub.has_opaque_base {
          is_opaque = true
        }
      }
    }
  }

  let collect_from_list_source = fn(ls : AdvListSource) {
    let el_fsc = idx.file_scopes.get(ls.file_uri).unwrap_or(file_sc)
    let el_pkg = idx.file_pkg_scopes.get(ls.file_uri).unwrap_or(ctx_pkg_sc)
    if ls.comp_bodies.is_empty() {
      if list_idx >= 0 && list_idx < ls.elems.length() {
        collect_elem_expr(
          ls.file_uri,
          ls.lex_sc,
          el_fsc,
          el_pkg,
          ls.elems[list_idx],
        )
      } else if list_idx >= ls.elems.length() {
        match ls.ellipsis {
          Some(ell) => {
            is_opaque = true
            collect_elem_expr(ls.file_uri, ls.lex_sc, el_fsc, el_pkg, ell)
          }
          None => is_opaque = true
        }
      } else {
        is_opaque = true
      }
    } else {
      is_opaque = true
      for e in ls.elems {
        collect_elem_expr(ls.file_uri, ls.lex_sc, el_fsc, el_pkg, e)
      }
      if ls.ellipsis is Some(ell) {
        collect_elem_expr(ls.file_uri, ls.lex_sc, el_fsc, el_pkg, ell)
      }
      for cb in ls.comp_bodies {
        let cb_fsc = idx.file_scopes.get(cb.file_uri).unwrap_or(el_fsc)
        let cb_pkg = idx.file_pkg_scopes.get(cb.file_uri).unwrap_or(el_pkg)
        collect_elem_expr(
          cb.file_uri,
          cb.body_lex_sc,
          cb_fsc,
          cb_pkg,
          cb.body_expr,
        )
      }
    }
  }

  let unwrapped = unwrap_default_expr(expr)
  match unwrapped {
    List(_, _, _, _) => {
      let direct_lists : Array[AdvListSource] = []
      ignore(
        try_extract_literal_list(p1, file_uri, lex_sc, unwrapped, direct_lists),
      )
      for ls in direct_lists {
        collect_from_list_source(ls)
      }
      return {
        scopes: out,
        has_opaque_base: is_opaque || out.is_empty(),
        is_stdlib_base: false,
      }
    }
    Binary(And, _, _, _) => {
      let terms = flatten_and_chain_same_scope(unwrapped)
      let out_seen : Map[Int32, Bool] = Map([])
      let mut any_opaque = false
      for term in terms {
        if idx.unification_truncated {
          return empty_targets(true)
        }
        let tr = collect_list_expr_targets(
          idx,
          p1,
          file_uri,
          lex_sc,
          file_sc,
          term,
          list_idx,
          visited.copy(),
          expand_for_vals=true,
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
        for s in tr.scopes {
          if !out_seen.contains(s) {
            out_seen.set(s, true)
            out.push(s)
          }
        }
        if tr.has_opaque_base {
          any_opaque = true
        }
      }
      return {
        scopes: out,
        has_opaque_base: any_opaque || out.is_empty(),
        is_stdlib_base: false,
      }
    }
    Binary(Or, l, r, _) => {
      let lr = collect_list_expr_targets(
        idx,
        p1,
        file_uri,
        lex_sc,
        file_sc,
        l,
        list_idx,
        visited.copy(),
        expand_for_vals=true,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
      let rr = collect_list_expr_targets(
        idx,
        p1,
        file_uri,
        lex_sc,
        file_sc,
        r,
        list_idx,
        visited.copy(),
        expand_for_vals=true,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
      for s in lr.scopes {
        if !out.contains(s) {
          out.push(s)
        }
      }
      for s in rr.scopes {
        if !out.contains(s) {
          out.push(s)
        }
      }
      return { scopes: out, has_opaque_base: true, is_stdlib_base: false, }
    }
    _ => ()
  }

  let base_targets = resolve_expr_targets(
    idx,
    p1,
    ctx_pkg_sc,
    file_uri,
    lex_sc,
    file_sc,
    unwrapped,
    visited.copy(),
    expand_for_vals=true,
    rdepth=rdepth + 1,
    budget=Some(eff_budget),
  )
  if base_targets.has_opaque_base {
    is_opaque = true
  }
  for bs in base_targets.scopes {
    let cand_scs : Array[Int32] = [bs]
    for anc in collect_scope_ancestors(idx, bs) {
      if !cand_scs.contains(anc) {
        cand_scs.push(anc)
      }
    }
    let bs_pkg = idx.scope_pkg.get(bs).unwrap_or(ctx_pkg_sc)
    let (emb_scs, emb_op) = collect_embed_member_scopes(
      idx,
      p1,
      bs_pkg,
      bs,
      visited.copy(),
      expand_for_vals=true,
      rdepth=rdepth + 1,
      budget=Some(eff_budget),
    )
    if emb_op {
      is_opaque = true
    }
    for esc in emb_scs {
      if !cand_scs.contains(esc) {
        cand_scs.push(esc)
      }
      for eanc in collect_scope_ancestors(idx, esc) {
        if !cand_scs.contains(eanc) {
          cand_scs.push(eanc)
        }
      }
    }
    let bs_lists : Array[AdvListSource] = []
    for csc in cand_scs {
      if collect_scope_list_sources(idx, p1, csc, bs_lists) {
        is_opaque = true
      }
    }
    if !bs_lists.is_empty() {
      for ls in bs_lists {
        collect_from_list_source(ls)
      }
    } else if base_targets.has_opaque_base {
      if !out.contains(bs) {
        out.push(bs)
      }
      is_opaque = true
    }
  }
  if out.is_empty() {
    is_opaque = true
  }
  { scopes: out, has_opaque_base: is_opaque, is_stdlib_base: false, }
}

///|
/// Collects structural scopes inherited via `Embed` / `&` unification for `root_ms`
/// (excluding `root_ms` itself), plus whether any opaque/dynamic dependency exists (C2).
fn collect_embed_member_scopes(
  idx : BindingIndex,
  p1 : Pass1Result,
  ctx_pkg_sc : Int32,
  root_ms : Int32,
  visited : Map[Int32, Bool],
  expand_for_vals~ : Bool = false,
  rdepth~ : Int32 = 0,
  budget~ : TargetResolveBudget? = None,
) -> (Array[Int32], Bool) {
  if !idx.consume_work(1) {
    return ([], true)
  }
  let eff_budget = match budget {
    Some(b) => b
    None => { remaining: TARGET_RESOLVE_BUDGET, }
  }
  if rdepth > MAX_TARGET_RESOLVE_DEPTH || eff_budget.remaining <= 0 {
    if expand_for_vals {
      idx.unification_truncated = true
    }
    return ([], true)
  }
  eff_budget.remaining -= 1
  let s_guard = -(root_ms + 10)
  if visited.contains(s_guard) {
    return ([], expand_for_vals)
  }
  let next_vis = visited.copy()
  next_vis.set(s_guard, true)
  let out : Array[Int32] = []
  let out_seen : Map[Int32, Bool] = Map([])
  let mut has_opaque = false
  let chain : Array[Int32] = [root_ms]
  for anc in collect_scope_ancestors(idx, root_ms) {
    chain.push(anc)
  }
  for sc_id in chain {
    if idx.unification_truncated {
      return ([], true)
    }
    for triple in idx.scopes[sc_id].embed_exprs {
      if idx.unification_truncated {
        return ([], true)
      }
      let el_uri = triple.0
      let el_lex = triple.1
      let el_expr = triple.2
      if is_known_non_struct_expr(el_expr) {
        continue
      }
      let el_fsc = idx.file_scopes.get(el_uri).unwrap_or(-1)
      let el_pkg = idx.file_pkg_scopes.get(el_uri).unwrap_or(ctx_pkg_sc)
      match unwrap_paren_alias(el_expr) {
        Ident(tname, _, _) if is_scalar_builtin_type_name(tname) &&
          idx.lookup_lexical(el_lex, el_fsc, el_uri, tname) is None => continue
        _ => ()
      }
      let sub = resolve_expr_targets(
        idx,
        p1,
        el_pkg,
        el_uri,
        el_lex,
        el_fsc,
        el_expr,
        next_vis.copy(),
        expand_for_vals~,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
      for s in sub.scopes {
        if s != root_ms && !out_seen.contains(s) {
          out_seen.set(s, true)
          out.push(s)
        }
      }
      if sub.has_opaque_base {
        has_opaque = true
      }
    }
  }
  (out, has_opaque)
}

///|
fn expand_iter_list_source(
  idx : BindingIndex,
  p1 : Pass1Result,
  ls : AdvListSource,
  ldepth : Int32,
  out : Array[Int32],
  visited : Map[Int32, Bool],
  rdepth~ : Int32 = 0,
  budget~ : TargetResolveBudget? = None,
) -> Unit {
  if !idx.consume_work(1) {
    return
  }
  let eff_budget = match budget {
    Some(b) => b
    None => { remaining: TARGET_RESOLVE_BUDGET, }
  }
  if ldepth > 16 ||
    rdepth > MAX_TARGET_RESOLVE_DEPTH ||
    eff_budget.remaining <= 0 {
    idx.unification_truncated = true
    return
  }
  eff_budget.remaining -= 1
  let el_fsc = idx.file_scopes.get(ls.file_uri).unwrap_or(-1)
  let el_pkg = idx.file_pkg_scopes.get(ls.file_uri).unwrap_or(-1)
  let handle_expr = fn(e_uri : String, e_lex : Int32, e_expr : @syntax.Expr) {
    if is_known_non_struct_expr(e_expr) {
      return
    }
    let nested : Array[AdvListSource] = []
    match try_extract_literal_list(p1, e_uri, e_lex, e_expr, nested) {
      Some(_) =>
        for nls in nested {
          expand_iter_list_source(
            idx,
            p1,
            nls,
            ldepth + 1,
            out,
            visited.copy(),
            rdepth=rdepth + 1,
            budget=Some(eff_budget),
          )
        }
      None => {
        let efsc = idx.file_scopes.get(e_uri).unwrap_or(el_fsc)
        let epkg = idx.file_pkg_scopes.get(e_uri).unwrap_or(el_pkg)
        match unwrap_paren_alias(e_expr) {
          Ident(tname, _, _) if is_scalar_builtin_type_name(tname) &&
            idx.lookup_lexical(e_lex, efsc, e_uri, tname) is None => return
          _ => ()
        }
        let sub = resolve_expr_targets(
          idx,
          p1,
          epkg,
          e_uri,
          e_lex,
          efsc,
          e_expr,
          visited.copy(),
          expand_for_vals=true,
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
        for s in sub.scopes {
          if !out.contains(s) {
            out.push(s)
          }
        }
      }
    }
  }
  for e in ls.elems {
    handle_expr(ls.file_uri, ls.lex_sc, e)
  }
  if ls.ellipsis is Some(ell) {
    handle_expr(ls.file_uri, ls.lex_sc, ell)
  }
  for cb in ls.comp_bodies {
    handle_expr(cb.file_uri, cb.body_lex_sc, cb.body_expr)
  }
}

///|
fn expand_for_iter_source(
  idx : BindingIndex,
  p1 : Pass1Result,
  cur_ctx_pkg : Int32,
  src_uri : String,
  src_lex : Int32,
  src_expr : @syntax.Expr,
  out : Array[Int32],
  visited : Map[Int32, Bool],
  rdepth~ : Int32 = 0,
  budget~ : TargetResolveBudget? = None,
) -> Unit {
  if !idx.consume_work(1) {
    return
  }
  let eff_budget = match budget {
    Some(b) => b
    None => { remaining: TARGET_RESOLVE_BUDGET, }
  }
  if rdepth > MAX_TARGET_RESOLVE_DEPTH || eff_budget.remaining <= 0 {
    idx.unification_truncated = true
    return
  }
  eff_budget.remaining -= 1
  let direct_lists : Array[AdvListSource] = []
  match try_extract_literal_list(p1, src_uri, src_lex, src_expr, direct_lists) {
    Some(_) =>
      for ls in direct_lists {
        expand_iter_list_source(
          idx,
          p1,
          ls,
          0,
          out,
          visited.copy(),
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
      }
    None => {
      let sfsc = idx.file_scopes.get(src_uri).unwrap_or(-1)
      let spkg = idx.file_pkg_scopes.get(src_uri).unwrap_or(cur_ctx_pkg)
      let sres = resolve_expr_targets(
        idx,
        p1,
        spkg,
        src_uri,
        src_lex,
        sfsc,
        src_expr,
        visited.copy(),
        expand_for_vals=true,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
      let seen_fsc : Map[Int32, Bool] = Map([])
      let seen_field_ms : Map[Int32, Bool] = Map([])
      let expand_member_ms = fn(raw_ms : Int32, pkg_ctx : Int32) {
        let eff_ms = idx.specialize_member_scope(pkg_ctx, raw_ms)
        for ms in collect_scope_inheritance_family(idx, eff_ms) {
          if seen_field_ms.contains(ms) {
            continue
          }
          seen_field_ms.set(ms, true)
          let ms_guard = -1000000000 - ms
          if visited.contains(ms_guard) {
            continue
          }
          let ms_vis = visited.copy()
          ms_vis.set(ms_guard, true)
          if !out.contains(ms) {
            out.push(ms)
          }
          let ms_lists : Array[AdvListSource] = []
          ignore(collect_scope_list_sources(idx, p1, ms, ms_lists))
          for ls in ms_lists {
            expand_iter_list_source(
              idx,
              p1,
              ls,
              0,
              out,
              ms_vis.copy(),
              rdepth=rdepth + 1,
              budget=Some(eff_budget),
            )
          }
          let sc = idx.scopes[ms]
          let sub_scopes : Array[Int32] = []
          let sub_seen : Map[Int32, Bool] = Map([])
          ignore(
            expand_expr_targets_filtered(
              idx,
              p1,
              sc.inherited_exprs,
              pkg_ctx,
              sub_scopes,
              sub_seen,
              None,
              None,
              visited=Some(ms_vis.copy()),
              rdepth=rdepth + 1,
              budget=Some(eff_budget),
            ),
          )
          ignore(
            expand_expr_targets_filtered(
              idx,
              p1,
              sc.embed_exprs,
              pkg_ctx,
              sub_scopes,
              sub_seen,
              None,
              None,
              visited=Some(ms_vis.copy()),
              rdepth=rdepth + 1,
              budget=Some(eff_budget),
            ),
          )
          for ss in sub_scopes {
            if !out.contains(ss) {
              out.push(ss)
            }
          }
        }
      }
      for s in sres.scopes {
        let mut has_any_list = false
        for fsc_id in collect_scope_inheritance_family(idx, s) {
          if seen_fsc.contains(fsc_id) {
            continue
          }
          seen_fsc.set(fsc_id, true)
          let fsc = idx.scopes[fsc_id]
          let fsc_pkg = idx.scope_pkg.get(fsc_id).unwrap_or(spkg)
          let f_lists : Array[AdvListSource] = []
          ignore(collect_scope_list_sources(idx, p1, fsc_id, f_lists))
          if !f_lists.is_empty() {
            has_any_list = true
          }
          for ls in f_lists {
            expand_iter_list_source(
              idx,
              p1,
              ls,
              0,
              out,
              visited.copy(),
              rdepth=rdepth + 1,
              budget=Some(eff_budget),
            )
          }
          for _, raw_fbid in fsc.fields {
            let fbid = idx.canonical_bid(raw_fbid)
            match idx.bindings[fbid].member_scope {
              Some(fms) => expand_member_ms(fms, fsc_pkg)
              None => ()
            }
          }
          for _, sms_arr in fsc.string_field_scopes {
            for sms in sms_arr {
              expand_member_ms(sms, fsc_pkg)
            }
          }
        }
        if sres.has_opaque_base && !has_any_list && !out.contains(s) {
          out.push(s)
        }
      }
    }
  }
}

///|
/// Resolves `expr` to structural target scopes while explicitly tracking
/// whether any opaque / unresolved base (`arr[i]`, `fn()`, `a | b`, `for item`) is present.
fn resolve_expr_targets(
  idx : BindingIndex,
  p1 : Pass1Result,
  context_pkg_sc : Int32,
  file_uri : String,
  lex_sc : Int32,
  file_sc : Int32,
  expr : @syntax.Expr,
  visited : Map[Int32, Bool],
  expand_for_vals~ : Bool = false,
  rdepth~ : Int32 = 0,
  budget~ : TargetResolveBudget? = None,
) -> ExprTargetScopes {
  if !idx.consume_work(1) {
    return empty_targets(true)
  }
  let eff_budget = match budget {
    Some(b) => b
    None => { remaining: TARGET_RESOLVE_BUDGET, }
  }
  if rdepth > MAX_TARGET_RESOLVE_DEPTH || eff_budget.remaining <= 0 {
    if expand_for_vals {
      idx.unification_truncated = true
    }
    return empty_targets(true)
  }
  eff_budget.remaining -= 1
  let out : Array[Int32] = []
  let mut is_opaque = false
  let collect_from_binding = fn(bid_raw : Int32, cur_ctx_pkg : Int32) {
    let bid = idx.canonical_bid(bid_raw)
    if visited.contains(bid) {
      if expand_for_vals {
        is_opaque = true
      }
      return
    }
    let next_vis = visited.copy()
    next_vis.set(bid, true)
    let b = idx.bindings[bid]
    if b.is_opaque_binding {
      is_opaque = true
      if expand_for_vals {
        match b.for_iter_src {
          Some((src_uri, src_lex, src_expr)) =>
            expand_for_iter_source(
              idx,
              p1,
              cur_ctx_pkg,
              src_uri,
              src_lex,
              src_expr,
              out,
              next_vis.copy(),
              rdepth=rdepth + 1,
              budget=Some(eff_budget),
            )
          None => ()
        }
      }
      return
    }
    match b.member_scope {
      Some(raw_ms) => {
        let ms = idx.specialize_member_scope(cur_ctx_pkg, raw_ms)
        if !out.contains(ms) {
          out.push(ms)
        }
        let b_fsc = idx.file_scopes.get(b.file_uri).unwrap_or(file_sc)
        let b_pkg_sc = idx.file_pkg_scopes
          .get(b.file_uri)
          .unwrap_or(cur_ctx_pkg)
        let ms_chain : Array[Int32] = [ms]
        for anc in collect_scope_ancestors(idx, ms) {
          ms_chain.push(anc)
        }
        for chain_sc in ms_chain {
          for triple in idx.scopes[chain_sc].inherited_exprs {
            if is_known_non_struct_expr(triple.2) {
              continue
            }
            let sub_fsc = idx.file_scopes.get(triple.0).unwrap_or(b_fsc)
            let sub_pkg = idx.file_pkg_scopes.get(triple.0).unwrap_or(b_pkg_sc)
            match unwrap_paren_alias(triple.2) {
              Ident(tname, _, _) if is_scalar_builtin_type_name(tname) &&
                idx.lookup_lexical(triple.1, sub_fsc, triple.0, tname) is None =>
                continue
              _ => ()
            }
            let sub = resolve_expr_targets(
              idx,
              p1,
              sub_pkg,
              triple.0,
              triple.1,
              sub_fsc,
              triple.2,
              next_vis.copy(),
              expand_for_vals~,
              rdepth=rdepth + 1,
              budget=Some(eff_budget),
            )
            for inherited_ms in sub.scopes {
              if !out.contains(inherited_ms) {
                out.push(inherited_ms)
              }
            }
            if sub.has_opaque_base {
              is_opaque = true
            }
          }
        }
      }
      None => is_opaque = true
    }
  }
  let collect_from_scope_ms = fn(raw_ms : Int32, cur_ctx_pkg : Int32) {
    let ms = idx.specialize_member_scope(cur_ctx_pkg, raw_ms)
    let sc_guard = -1000000000 - ms
    if visited.contains(sc_guard) {
      if expand_for_vals {
        is_opaque = true
      }
      return
    }
    let next_vis = visited.copy()
    next_vis.set(sc_guard, true)
    if !out.contains(ms) {
      out.push(ms)
    }
    let ms_chain : Array[Int32] = [ms]
    for anc in collect_scope_ancestors(idx, ms) {
      ms_chain.push(anc)
    }
    for chain_sc in ms_chain {
      for triple in idx.scopes[chain_sc].inherited_exprs {
        if is_known_non_struct_expr(triple.2) {
          continue
        }
        let sub_fsc = idx.file_scopes.get(triple.0).unwrap_or(file_sc)
        let sub_pkg = idx.file_pkg_scopes.get(triple.0).unwrap_or(cur_ctx_pkg)
        match unwrap_paren_alias(triple.2) {
          Ident(tname, _, _) if is_scalar_builtin_type_name(tname) &&
            idx.lookup_lexical(triple.1, sub_fsc, triple.0, tname) is None =>
            continue
          _ => ()
        }
        let sub = resolve_expr_targets(
          idx,
          p1,
          sub_pkg,
          triple.0,
          triple.1,
          sub_fsc,
          triple.2,
          next_vis.copy(),
          expand_for_vals~,
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
        for inherited_ms in sub.scopes {
          if !out.contains(inherited_ms) {
            out.push(inherited_ms)
          }
        }
        if sub.has_opaque_base {
          is_opaque = true
        }
      }
    }
  }
  let collect_named_member = fn(
    base : @syntax.Expr,
    mem : String,
    include_string_fields : Bool,
  ) -> Bool {
    let base_res = resolve_expr_targets(
      idx,
      p1,
      context_pkg_sc,
      file_uri,
      lex_sc,
      file_sc,
      base,
      visited.copy(),
      expand_for_vals~,
      rdepth=rdepth + 1,
      budget=Some(eff_budget),
    )
    if base_res.is_stdlib_base {
      return true
    }
    if base_res.has_opaque_base {
      is_opaque = true
    }
    for bsc in base_res.scopes {
      let member_base_scs : Array[Int32] = [bsc]
      if expand_for_vals {
        let bsc_pkg = idx.scope_pkg.get(bsc).unwrap_or(context_pkg_sc)
        let (emb_scs, emb_op) = collect_embed_member_scopes(
          idx,
          p1,
          bsc_pkg,
          bsc,
          visited.copy(),
          expand_for_vals=true,
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
        if emb_op {
          is_opaque = true
        }
        for esc in emb_scs {
          if !member_base_scs.contains(esc) {
            member_base_scs.push(esc)
          }
        }
      }
      for mbsc in member_base_scs {
        let eff_ctx = idx.scope_pkg.get(mbsc).unwrap_or(context_pkg_sc)
        match idx.lookup_field_in_pkg_chain(mbsc, mem) {
          Some(bid) => collect_from_binding(bid, eff_ctx)
          None => ()
        }
        if include_string_fields {
          let up_chain : Array[Int32] = [mbsc]
          for anc in collect_scope_ancestors(idx, mbsc) {
            if !up_chain.contains(anc) {
              up_chain.push(anc)
            }
          }
          for asc in up_chain {
            match idx.scopes[asc].string_field_scopes.get(mem) {
              Some(sms_arr) => {
                let asc_ctx = idx.scope_pkg.get(asc).unwrap_or(eff_ctx)
                for sms in sms_arr {
                  collect_from_scope_ms(sms, asc_ctx)
                }
              }
              None => ()
            }
          }
        }
      }
    }
    false
  }
  match expr {
    Ident(name, _, _) =>
      match idx.lookup_lexical(lex_sc, file_sc, file_uri, name) {
        Some(bid_raw) => {
          let bid = idx.canonical_bid(bid_raw)
          let b = idx.bindings[bid]
          if b.kind == BImportAlias {
            if b.is_stdlib_import {
              return {
                scopes: [],
                has_opaque_base: false,
                is_stdlib_base: true,
              }
            }
            if b.is_opaque_binding || b.member_scope is None {
              return empty_targets(true)
            }
          }
          collect_from_binding(bid, context_pkg_sc)
        }
        None => {
          let (is_imp, imp_info_opt) = idx.is_implicit_import_ref(
            lex_sc, file_sc, file_uri, name,
          )
          if is_imp {
            match imp_info_opt {
              Some(imp) =>
                if imp.is_stdlib {
                  return {
                    scopes: [],
                    has_opaque_base: false,
                    is_stdlib_base: true,
                  }
                } else {
                  match imp.pkg_scope {
                    Some(psc) =>
                      out.push(idx.specialize_member_scope(context_pkg_sc, psc))
                    None => return empty_targets(true)
                  }
                }
              None => return empty_targets(true)
            }
          } else {
            // Check bare embedded fields visible in enclosing `linked_member_sc`
            let mut found_embed_bid : Int32? = None
            let mut embed_opaque = false
            let mut cur_sc : Int32? = Some(lex_sc)
            while cur_sc is Some(sc_id) {
              let sc = idx.scopes[sc_id]
              match sc.linked_member_sc {
                Some(raw_msc) => {
                  let msc = idx.specialize_member_scope(context_pkg_sc, raw_msc)
                  let msc_node = idx.scopes[msc]
                  if !msc_node.embed_exprs.is_empty() ||
                    !msc_node.anc_scopes.is_empty() {
                    let (inh_scopes, inh_opaque) = collect_embed_member_scopes(
                      idx,
                      p1,
                      context_pkg_sc,
                      msc,
                      visited.copy(),
                      expand_for_vals~,
                      rdepth=rdepth + 1,
                      budget=Some(eff_budget),
                    )
                    let cands : Array[Int32] = []
                    let cands_seen : Map[Int32, Bool] = Map([])
                    for isc in inh_scopes {
                      if !idx.consume_work(1) {
                        return empty_targets(true)
                      }
                      match idx.lookup_field_in_pkg_chain(isc, name) {
                        Some(eb) =>
                          if !cands_seen.contains(eb) {
                            cands_seen.set(eb, true)
                            cands.push(eb)
                          }
                        None => ()
                      }
                    }
                    if inh_opaque || cands.length() > 1 {
                      embed_opaque = true
                      break
                    }
                    if cands.length() == 1 {
                      found_embed_bid = Some(cands[0])
                      break
                    }
                  }
                }
                None => ()
              }
              cur_sc = sc.parent
            }
            match found_embed_bid {
              Some(ebid) if !embed_opaque =>
                collect_from_binding(ebid, context_pkg_sc)
              _ => is_opaque = true
            }
          }
        }
      }
    Selector(base, Ident(mem, _), _) =>
      if collect_named_member(base, mem, expand_for_vals) {
        return { scopes: [], has_opaque_base: false, is_stdlib_base: true, }
      }
    Selector(base, StringLit(mem), _) =>
      if expand_for_vals {
        if collect_named_member(base, mem, true) {
          return { scopes: [], has_opaque_base: false, is_stdlib_base: true, }
        }
      } else {
        is_opaque = true
      }
    Struct(_, sspan) =>
      match p1.scope_map.get(ast_key("struct_ms", file_uri, sspan)) {
        Some(sc) => if !out.contains(sc) { out.push(sc) }
        None => is_opaque = true
      }
    Index(base, key, _) =>
      match unwrap_paren_alias(key) {
        Int(raw, _) =>
          match parse_nonneg_int_lit(raw) {
            Some(li) =>
              return collect_list_expr_targets(
                idx,
                p1,
                file_uri,
                lex_sc,
                file_sc,
                base,
                li,
                visited.copy(),
                expand_for_vals~,
                rdepth=rdepth + 1,
                budget=Some(eff_budget),
              )
            None => {
              is_opaque = true
              if expand_for_vals {
                expand_for_iter_source(
                  idx,
                  p1,
                  context_pkg_sc,
                  file_uri,
                  lex_sc,
                  base,
                  out,
                  visited.copy(),
                  rdepth=rdepth + 1,
                  budget=Some(eff_budget),
                )
              }
            }
          }
        String(sval, _) if expand_for_vals =>
          if collect_named_member(base, sval, true) {
            return { scopes: [], has_opaque_base: false, is_stdlib_base: true, }
          }
        _ => {
          is_opaque = true
          if expand_for_vals {
            expand_for_iter_source(
              idx,
              p1,
              context_pkg_sc,
              file_uri,
              lex_sc,
              base,
              out,
              visited.copy(),
              rdepth=rdepth + 1,
              budget=Some(eff_budget),
            )
          }
        }
      }
    Slice(base, _, _, _) => {
      is_opaque = true
      if expand_for_vals {
        expand_for_iter_source(
          idx,
          p1,
          context_pkg_sc,
          file_uri,
          lex_sc,
          base,
          out,
          visited.copy(),
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
      }
    }
    Unary(Default, inner, _) if expand_for_vals =>
      return resolve_expr_targets(
        idx,
        p1,
        context_pkg_sc,
        file_uri,
        lex_sc,
        file_sc,
        inner,
        visited.copy(),
        expand_for_vals~,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
    Binary(And, _, _, _) => {
      let terms = flatten_and_chain_same_scope(expr)
      let out_seen : Map[Int32, Bool] = Map([])
      for term in terms {
        if idx.unification_truncated {
          return empty_targets(true)
        }
        if is_known_non_struct_expr(term) {
          is_opaque = true
          continue
        }
        let tr = resolve_expr_targets(
          idx,
          p1,
          context_pkg_sc,
          file_uri,
          lex_sc,
          file_sc,
          term,
          visited.copy(),
          expand_for_vals~,
          rdepth=rdepth + 1,
          budget=Some(eff_budget),
        )
        for sc in tr.scopes {
          if !out_seen.contains(sc) {
            out_seen.set(sc, true)
            out.push(sc)
          }
        }
        if tr.has_opaque_base {
          is_opaque = true
        }
      }
    }
    Binary(Or, l, r, _) => {
      let lr = resolve_expr_targets(
        idx,
        p1,
        context_pkg_sc,
        file_uri,
        lex_sc,
        file_sc,
        l,
        visited.copy(),
        expand_for_vals~,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
      let rr = resolve_expr_targets(
        idx,
        p1,
        context_pkg_sc,
        file_uri,
        lex_sc,
        file_sc,
        r,
        visited.copy(),
        expand_for_vals~,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
      for sc in lr.scopes {
        if !out.contains(sc) {
          out.push(sc)
        }
      }
      for sc in rr.scopes {
        if !out.contains(sc) {
          out.push(sc)
        }
      }
      is_opaque = true
    }
    Paren(inner, _) | Alias(_, inner, _) =>
      return resolve_expr_targets(
        idx,
        p1,
        context_pkg_sc,
        file_uri,
        lex_sc,
        file_sc,
        inner,
        visited.copy(),
        expand_for_vals~,
        rdepth=rdepth + 1,
        budget=Some(eff_budget),
      )
    _ => is_opaque = true
  }
  { scopes: out, has_opaque_base: is_opaque, is_stdlib_base: false, }
}

///|
fn pass2_resolve_decls(
  p1 : Pass1Result,
  f_idx : Int32,
  f : SnapshotFile,
  file_sc : Int32,
  decls : Array[@syntax.Decl],
) -> Unit {
  for di, decl in decls {
    if p1.index.unification_truncated ||
      (di % 4 == 0 && !p1.index.consume_work(1)) {
      return
    }
    match decl {
      Field(labels, rhs, _, dspan) => {
        let start_sc = match p1.scope_map.get(ast_key("decl", f.uri, dspan)) {
          Some(s) => s
          None => {
            p1.index.index_errors.push(
              "missing decl scope at \{f.uri}:\{dspan.start.offset}",
            )
            continue
          }
        }
        let mut cur_sc = start_sc
        for li, fl in labels {
          if li > 0 && !p1.index.consume_work(1) {
            return
          }
          let label_sc = p1.scope_map
            .get(ast_key("fl", f.uri, fl.span))
            .unwrap_or(cur_sc)
          match fl.label {
            Pattern(_, pat_expr, _) | DynamicExpr(pat_expr, _) =>
              pass2_resolve_expr(p1, f_idx, f, label_sc, file_sc, pat_expr)
            DynamicInterp(parts, _) =>
              for p in parts {
                if p1.index.unification_truncated {
                  return
                }
                if p is Expr(e) {
                  pass2_resolve_expr(p1, f_idx, f, label_sc, file_sc, e)
                }
              }
            Ident(_, _, _) | StringLit(_, _) => ()
          }
          if p1.index.unification_truncated {
            return
          }
          cur_sc = p1.scope_map
            .get(ast_key("fl_next", f.uri, fl.span))
            .unwrap_or(cur_sc)
        }
        let rhs_sc = p1.scope_map
          .get(ast_key("rhs", f.uri, rhs.span()))
          .unwrap_or(cur_sc)
        pass2_resolve_expr(p1, f_idx, f, rhs_sc, file_sc, rhs)
      }
      Let(_, rhs, lspan) =>
        match p1.scope_map.get(ast_key("decl", f.uri, lspan)) {
          Some(sc) => pass2_resolve_expr(p1, f_idx, f, sc, file_sc, rhs)
          None =>
            p1.index.index_errors.push(
              "missing let scope at \{f.uri}:\{lspan.start.offset}",
            )
        }
      Embed(expr, _, dspan) =>
        match p1.scope_map.get(ast_key("decl", f.uri, dspan)) {
          Some(sc) => pass2_resolve_expr(p1, f_idx, f, sc, file_sc, expr)
          None =>
            p1.index.index_errors.push(
              "missing embed scope at \{f.uri}:\{dspan.start.offset}",
            )
        }
      Comprehension(clauses, body, _) => {
        pass2_resolve_clauses(p1, f_idx, f, file_sc, clauses)
        if p1.index.unification_truncated {
          return
        }
        pass2_resolve_decls(p1, f_idx, f, file_sc, body)
      }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
}

///|
fn pass2_resolve_clauses(
  p1 : Pass1Result,
  f_idx : Int32,
  f : SnapshotFile,
  file_sc : Int32,
  clauses : Array[@syntax.Clause],
) -> Unit {
  for clause in clauses {
    if !p1.index.consume_work(1) {
      return
    }
    match clause {
      For(_, _, src, cspan) =>
        match p1.scope_map.get(ast_key("clause_in", f.uri, cspan)) {
          Some(sc) => pass2_resolve_expr(p1, f_idx, f, sc, file_sc, src)
          None =>
            p1.index.index_errors.push(
              "missing for clause scope at \{f.uri}:\{cspan.start.offset}",
            )
        }
      If(cond, cspan) =>
        match p1.scope_map.get(ast_key("clause_in", f.uri, cspan)) {
          Some(sc) => pass2_resolve_expr(p1, f_idx, f, sc, file_sc, cond)
          None =>
            p1.index.index_errors.push(
              "missing if clause scope at \{f.uri}:\{cspan.start.offset}",
            )
        }
      Let(_, rhs, cspan) =>
        match p1.scope_map.get(ast_key("clause_in", f.uri, cspan)) {
          Some(sc) => pass2_resolve_expr(p1, f_idx, f, sc, file_sc, rhs)
          None =>
            p1.index.index_errors.push(
              "missing let clause scope at \{f.uri}:\{cspan.start.offset}",
            )
        }
    }
  }
}

///|
fn resolve_bare_ident_with_embeds(
  p1 : Pass1Result,
  ctx_pkg_sc : Int32,
  start_lex_sc : Int32,
  file_sc : Int32,
  file_uri : String,
  name : String,
) -> (Int32?, Bool) {
  let lkey = local_key(file_uri, name)
  let mut cur : Int32? = Some(start_lex_sc)
  let mut saw_opaque_embed = false
  let mut hops : Int32 = 0
  while true {
    match cur {
      Some(sc_id) => {
        hops += 1
        if hops > 1 && !p1.index.consume_work(1) {
          return (None, false)
        }
        let sc = p1.index.scopes[sc_id]
        match sc.locals.get(lkey) {
          Some(bid) => {
            let cbid = p1.index.canonical_bid(bid)
            let cb = p1.index.bindings[cbid]
            if saw_opaque_embed &&
              (cb.kind == BPackageField || cb.kind == BStructField) {
              p1.index.mark_unsafe(
                cbid,
                "identifier '\{name}' may be shadowed by opaque/dynamic embedding",
              )
            }
            return (Some(cbid), false)
          }
          None => ()
        }
        match sc.fields.get(name) {
          Some(bid) => {
            let cbid = p1.index.canonical_bid(bid)
            if saw_opaque_embed {
              p1.index.mark_unsafe(
                cbid,
                "identifier '\{name}' may be shadowed by opaque/dynamic embedding",
              )
            }
            return (Some(cbid), false)
          }
          None => ()
        }
        if sc_id == file_sc && sc.implicit_imports.contains(name) {
          return (None, true)
        }
        match sc.linked_member_sc {
          Some(raw_msc) => {
            let msc = p1.index.specialize_member_scope(ctx_pkg_sc, raw_msc)
            match p1.index.lookup_field_in_pkg_chain(msc, name) {
              Some(bid) => {
                if saw_opaque_embed {
                  p1.index.mark_unsafe(
                    bid,
                    "identifier '\{name}' may be shadowed by opaque/dynamic embedding",
                  )
                }
                return (Some(bid), false)
              }
              None => ()
            }
            let msc_node = p1.index.scopes[msc]
            if !msc_node.embed_exprs.is_empty() ||
              !msc_node.anc_scopes.is_empty() {
              let cache_key = pack_i32_pair(ctx_pkg_sc, msc)
              let (inh_scopes, inh_opaque) = match
                p1.index.embed_scopes_cache.get(cache_key) {
                Some(cached) => cached
                None => {
                  let computed = collect_embed_member_scopes(
                    p1.index,
                    p1,
                    ctx_pkg_sc,
                    msc,
                    Map([]),
                  )
                  if !p1.index.unification_truncated {
                    p1.index.embed_scopes_cache.set(cache_key, computed)
                  }
                  computed
                }
              }
              if p1.index.unification_truncated {
                return (None, false)
              }
              if !inh_scopes.is_empty() || inh_opaque {
                let cand_bids : Array[Int32] = if inh_scopes.length() > 8 {
                  let field_map = match
                    p1.index.embed_fields_cache.get(cache_key) {
                    Some(fm) => fm
                    None => {
                      let fm : Map[String, Array[Int32]] = Map([])
                      let fm_seen : Map[String, Map[Int32, Bool]] = Map([])
                      for isc in inh_scopes {
                        if !p1.index.consume_work(1) {
                          return (None, false)
                        }
                        let chain : Array[Int32] = [isc]
                        for anc in collect_scope_ancestors(p1.index, isc) {
                          chain.push(anc)
                        }
                        if p1.index.unification_truncated {
                          return (None, false)
                        }
                        let seen_in_isc : Map[String, Bool] = Map([])
                        for csc in chain {
                          let csc_fields = p1.index.scopes[csc].fields
                          if !p1.index.consume_work(1 + csc_fields.length()) {
                            return (None, false)
                          }
                          for fname, raw_bid in csc_fields {
                            if !seen_in_isc.contains(fname) {
                              seen_in_isc.set(fname, true)
                              let bid = p1.index.canonical_bid(raw_bid)
                              if p1.index.unification_truncated {
                                return (None, false)
                              }
                              match fm_seen.get(fname) {
                                Some(seen_bids) =>
                                  if !seen_bids.contains(bid) {
                                    seen_bids.set(bid, true)
                                    match fm.get(fname) {
                                      Some(arr) => arr.push(bid)
                                      None => fm.set(fname, [bid])
                                    }
                                  }
                                None => {
                                  fm_seen.set(fname, Map([(bid, true)]))
                                  fm.set(fname, [bid])
                                }
                              }
                            }
                          }
                        }
                      }
                      if p1.index.unification_truncated {
                        return (None, false)
                      }
                      p1.index.embed_fields_cache.set(cache_key, fm)
                      fm
                    }
                  }
                  field_map.get(name).unwrap_or([])
                } else {
                  let out_cands : Array[Int32] = []
                  let out_cands_seen : Map[Int32, Bool] = Map([])
                  for isc in inh_scopes {
                    if p1.index.unification_truncated {
                      return (None, false)
                    }
                    match p1.index.lookup_field_in_pkg_chain(isc, name) {
                      Some(bid) =>
                        if !out_cands_seen.contains(bid) {
                          out_cands_seen.set(bid, true)
                          out_cands.push(bid)
                        }
                      None => ()
                    }
                  }
                  if p1.index.unification_truncated {
                    return (None, false)
                  }
                  out_cands
                }
                if cand_bids.length() == 1 && !inh_opaque {
                  return (Some(cand_bids[0]), false)
                } else if cand_bids.length() > 1 {
                  if !p1.index.consume_work(cand_bids.length()) {
                    return (None, false)
                  }
                  for cbid in cand_bids {
                    p1.index.mark_unsafe(
                      cbid,
                      "bare identifier '\{name}' merges multiple embedded declarations",
                    )
                  }
                  return (None, false)
                } else if inh_opaque {
                  if !cand_bids.is_empty() &&
                    !p1.index.consume_work(cand_bids.length()) {
                    return (None, false)
                  }
                  for cbid in cand_bids {
                    p1.index.mark_unsafe(
                      cbid,
                      "bare identifier '\{name}' inside struct with opaque embedding",
                    )
                  }
                  saw_opaque_embed = true
                }
              }
            }
          }
          None => ()
        }
        cur = sc.parent
      }
      None => break
    }
  }
  if saw_opaque_embed && !adv_is_builtin_name(name) {
    p1.index.risks.push({
      unsafe_reason: "bare identifier '\{name}' inside struct with opaque/dynamic embedding",
      target_scope: None,
      target_field_name: Some(name),
    })
  }
  (None, false)
}

///|
fn pass2_resolve_expr(
  p1 : Pass1Result,
  f_idx : Int32,
  f : SnapshotFile,
  lex_sc : Int32,
  file_sc : Int32,
  expr : @syntax.Expr,
) -> Unit {
  if p1.index.unification_truncated {
    return
  }
  let ctx_pkg_sc = p1.index.file_pkg_scopes.get(f.uri).unwrap_or(-1)
  match expr {
    Ident(name, ikind, span) => {
      if !p1.index.consume_work(1) {
        return
      }
      let (resolved_opt, is_imp) = resolve_bare_ident_with_embeds(
        p1,
        ctx_pkg_sc,
        lex_sc,
        file_sc,
        f.uri,
        name,
      )
      match resolved_opt {
        Some(bid) =>
          match f.tokens.find_ident_in_span(span, name, ikind) {
            Some(tspan) =>
              ignore(
                p1.index.add_occ(
                  f_idx,
                  f.uri,
                  tspan,
                  Some(bid),
                  name,
                  Ref,
                  false,
                ),
              )
            None => ()
          }
        None =>
          match f.tokens.find_ident_in_span(span, name, ikind) {
            Some(tspan) =>
              ignore(
                p1.index.add_occ(f_idx, f.uri, tspan, None, name, Ref, is_imp),
              )
            None => ()
          }
      }
    }
    Selector(base, sel, sspan) => {
      if !p1.index.consume_work(1) {
        return
      }
      pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, base)
      if p1.index.unification_truncated {
        return
      }
      match sel {
        Ident(mem, ikind) => {
          let visited : Map[Int32, Bool] = Map([])
          let base_res = resolve_expr_targets(
            p1.index,
            p1,
            ctx_pkg_sc,
            f.uri,
            lex_sc,
            file_sc,
            base,
            visited,
          )
          let cand_bids : Array[Int32] = []
          for bsc in base_res.scopes {
            match p1.index.lookup_field_in_pkg_chain(bsc, mem) {
              Some(bid) => if !cand_bids.contains(bid) { cand_bids.push(bid) }
              None => ()
            }
          }
          // Strictly distinguish single proven member vs multi-source ambiguity vs opaque base (B3)
          let resolved_bid : Int32? = if cand_bids.length() == 1 &&
            !base_res.has_opaque_base {
            Some(cand_bids[0])
          } else {
            if cand_bids.length() > 1 {
              for cbid in cand_bids {
                p1.index.mark_unsafe(
                  cbid,
                  "selector member '\{mem}' merges multiple independent declarations",
                )
              }
            } else if base_res.has_opaque_base && !base_res.is_stdlib_base {
              for cbid in cand_bids {
                p1.index.mark_unsafe(
                  cbid,
                  "selector member '\{mem}' depends on opaque/dynamic base",
                )
              }
              p1.index.risks.push({
                unsafe_reason: "unresolved selector '.\{mem}' may reference renamed field",
                target_scope: None,
                target_field_name: Some(mem),
              })
            }
            None
          }
          match
            f.tokens.find_selector_member(
              base.span().end.offset,
              sspan.end.offset,
              mem,
              ikind,
            ) {
            Some(tspan) =>
              ignore(
                p1.index.add_occ(
                  f_idx,
                  f.uri,
                  tspan,
                  resolved_bid,
                  mem,
                  Ref,
                  false,
                ),
              )
            None => ()
          }
        }
        StringLit(sval) => {
          let visited : Map[Int32, Bool] = Map([])
          let base_res = resolve_expr_targets(
            p1.index,
            p1,
            ctx_pkg_sc,
            f.uri,
            lex_sc,
            file_sc,
            base,
            visited,
          )
          if base_res.scopes.is_empty() || base_res.has_opaque_base {
            p1.index.risks.push({
              unsafe_reason: "string selector \"\{sval}\" may access renamed field",
              target_scope: None,
              target_field_name: Some(sval),
            })
          } else {
            for bsc in base_res.scopes {
              p1.index.risks.push({
                unsafe_reason: "string selector \"\{sval}\" accesses target field",
                target_scope: Some(bsc),
                target_field_name: Some(sval),
              })
            }
          }
        }
      }
    }
    Struct(decls, _) => pass2_resolve_decls(p1, f_idx, f, file_sc, decls)
    Alias(_, inner, aspan) => {
      let sc = p1.scope_map
        .get(ast_key("alias", f.uri, aspan))
        .unwrap_or(lex_sc)
      pass2_resolve_expr(p1, f_idx, f, sc, file_sc, inner)
    }
    Unary(_, inner, _) | Paren(inner, _) =>
      pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, inner)
    Binary(And, _, _, _) => {
      let terms = flatten_and_chain_same_scope(expr)
      if terms.length() >= 8 && !p1.index.consume_work(terms.length() / 8) {
        return
      }
      for term in terms {
        if p1.index.unification_truncated {
          return
        }
        pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, term)
      }
    }
    Binary(_, _, _, _) => {
      let terms = flatten_non_and_binary_chain(expr)
      if terms.length() >= 8 && !p1.index.consume_work(terms.length() / 8) {
        return
      }
      for term in terms {
        if p1.index.unification_truncated {
          return
        }
        pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, term)
      }
    }
    Index(base, key, _) => {
      pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, base)
      pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, key)
      if p1.index.unification_truncated {
        return
      }
      match key {
        Int(_, _) => ()
        String(sval, _) => {
          let visited : Map[Int32, Bool] = Map([])
          let base_res = resolve_expr_targets(
            p1.index,
            p1,
            ctx_pkg_sc,
            f.uri,
            lex_sc,
            file_sc,
            base,
            visited,
          )
          if base_res.scopes.is_empty() || base_res.has_opaque_base {
            p1.index.risks.push({
              unsafe_reason: "string index [\"\{sval}\"] may access renamed field",
              target_scope: None,
              target_field_name: Some(sval),
            })
          } else {
            for bsc in base_res.scopes {
              p1.index.risks.push({
                unsafe_reason: "string index [\"\{sval}\"] accesses target field",
                target_scope: Some(bsc),
                target_field_name: Some(sval),
              })
            }
          }
        }
        _ => {
          let visited : Map[Int32, Bool] = Map([])
          let base_res = resolve_expr_targets(
            p1.index,
            p1,
            ctx_pkg_sc,
            f.uri,
            lex_sc,
            file_sc,
            base,
            visited,
          )
          if base_res.scopes.is_empty() || base_res.has_opaque_base {
            p1.index.risks.push({
              unsafe_reason: "dynamic index expression may alias renamed field",
              target_scope: None,
              target_field_name: None,
            })
          } else {
            for bsc in base_res.scopes {
              p1.index.risks.push({
                unsafe_reason: "dynamic index expression accesses struct field",
                target_scope: Some(bsc),
                target_field_name: None,
              })
            }
          }
        }
      }
    }
    Slice(base, lo, hi, _) => {
      pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, base)
      if lo is Some(e) {
        pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, e)
      }
      if hi is Some(e) {
        pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, e)
      }
    }
    Call(callee, args, _) => {
      if args.length() >= 8 && !p1.index.consume_work(args.length() / 8) {
        return
      }
      pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, callee)
      for a in args {
        if p1.index.unification_truncated {
          return
        }
        pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, a)
      }
    }
    List(elems, ellipsis, _, _) => {
      if elems.length() >= 8 && !p1.index.consume_work(elems.length() / 8) {
        return
      }
      for elem in elems {
        if p1.index.unification_truncated {
          return
        }
        match elem {
          Expr(e) => pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, e)
          Comprehension(clauses, body, cspan) => {
            pass2_resolve_clauses(p1, f_idx, f, file_sc, clauses)
            if p1.index.unification_truncated {
              return
            }
            let body_sc = p1.scope_map
              .get(ast_key("list_comp_body", f.uri, cspan))
              .unwrap_or(lex_sc)
            pass2_resolve_expr(p1, f_idx, f, body_sc, file_sc, body)
          }
        }
      }
      if ellipsis is Some(e) {
        pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, e)
      }
    }
    StringInterp(parts, _) => {
      if parts.length() >= 8 && !p1.index.consume_work(parts.length() / 8) {
        return
      }
      for part in parts {
        if p1.index.unification_truncated {
          return
        }
        if part is Expr(e) {
          pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, e)
        }
      }
    }
    BytesInterp(parts, _) => {
      if parts.length() >= 8 && !p1.index.consume_work(parts.length() / 8) {
        return
      }
      for part in parts {
        if p1.index.unification_truncated {
          return
        }
        if part is Expr(e) {
          pass2_resolve_expr(p1, f_idx, f, lex_sc, file_sc, e)
        }
      }
    }
    _ => ()
  }
}

///|
/// Unifies overlapping declarations between ancestor and child same-package scopes
/// WITHOUT writing child-only fields back into the shared ancestor scope or rewriting
/// lexical links across branches (supporting arbitrary N-level depth, fixing C3 + N3).
fn wire_ancestor_member_scopes(
  idx : BindingIndex,
  anc_pkg_sc : Int32,
  child_pkg_sc : Int32,
  anc_sc_id : Int32,
  child_sc_id : Int32,
  visited_pairs : Map[String, Bool],
  depth~ : Int32 = 0,
) -> Unit {
  if !idx.consume_work(1) {
    return
  }
  if depth > 64 {
    idx.unification_truncated = true
    return
  }
  if anc_sc_id == child_sc_id {
    return
  }
  match idx.scope_pkg.get(child_sc_id) {
    Some(p) if p == child_pkg_sc => ()
    _ => return
  }
  let pkey = "\{anc_pkg_sc}:\{child_pkg_sc}:\{anc_sc_id}:\{child_sc_id}"
  if visited_pairs.contains(pkey) {
    return
  }
  visited_pairs.set(pkey, true)

  let all_anc_scopes : Array[Int32] = [anc_sc_id]
  for a in collect_scope_ancestors(idx, anc_sc_id) {
    if !all_anc_scopes.contains(a) {
      all_anc_scopes.push(a)
    }
  }
  if idx.unification_truncated {
    return
  }
  let child_sc = idx.scopes[child_sc_id]
  for a_sc in all_anc_scopes {
    if !idx.consume_work(1) {
      return
    }
    if a_sc == child_sc_id {
      continue
    }
    let anc_sc = idx.scopes[a_sc]
    if !child_sc.anc_scopes.contains(a_sc) {
      child_sc.anc_scopes.push(a_sc)
    }
    if !anc_sc.child_scopes.contains(child_sc_id) {
      anc_sc.child_scopes.push(child_sc_id)
    }
    idx.pkg_member_specializations.set("\{child_pkg_sc}::\{a_sc}", child_sc_id)
  }

  let child_fields : Array[(String, Int32)] = []
  for sub_name, sub_bid in child_sc.fields {
    child_fields.push((sub_name, sub_bid))
  }
  for pair in child_fields {
    if !idx.consume_work(1) {
      return
    }
    let fname = pair.0
    let raw_sub_bid = pair.1
    let eff_child_sub_ms : Int32? = match
      idx.bindings[raw_sub_bid].member_scope {
      Some(rms) =>
        if idx.scope_pkg.get(rms) == Some(child_pkg_sc) {
          Some(rms)
        } else {
          let spec = idx.specialize_member_scope(child_pkg_sc, rms)
          if idx.scope_pkg.get(spec) == Some(child_pkg_sc) {
            Some(spec)
          } else {
            None
          }
        }
      None => None
    }
    for a_sc in all_anc_scopes {
      if !idx.consume_work(1) {
        return
      }
      match idx.scopes[a_sc].fields.get(fname) {
        Some(raw_anc_bid) => {
          let anc_bid = idx.canonical_bid(raw_anc_bid)
          let child_bid = idx.canonical_bid(raw_sub_bid)
          if idx.unification_truncated {
            return
          }
          if anc_bid != child_bid &&
            anc_bid >= 0 &&
            anc_bid < idx.binding_redirect.length() &&
            child_bid >= 0 &&
            child_bid < idx.binding_redirect.length() {
            let moved = idx.occ_by_binding[child_bid].copy()
            if !idx.consume_work(moved.length()) {
              return
            }
            idx.occ_by_binding[child_bid].clear()
            for oi in moved {
              let occ = idx.occurrences[oi]
              idx.occurrences[oi] = { ..occ, binding_id: Some(anc_bid), }
              idx.occ_by_binding[anc_bid].push(oi)
            }
            idx.binding_redirect[child_bid] = anc_bid
            child_sc.fields.set(fname, anc_bid)
          }
          match (idx.bindings[anc_bid].member_scope, eff_child_sub_ms) {
            (Some(raw_sub_ams), Some(cms)) => {
              let eff_sub_ams = idx.specialize_member_scope(
                anc_pkg_sc, raw_sub_ams,
              )
              if eff_sub_ams != cms {
                wire_ancestor_member_scopes(
                  idx,
                  anc_pkg_sc,
                  child_pkg_sc,
                  eff_sub_ams,
                  cms,
                  visited_pairs,
                  depth=depth + 1,
                )
              }
              if raw_sub_ams != eff_sub_ams && raw_sub_ams != cms {
                wire_ancestor_member_scopes(
                  idx,
                  anc_pkg_sc,
                  child_pkg_sc,
                  raw_sub_ams,
                  cms,
                  visited_pairs,
                  depth=depth + 1,
                )
              }
            }
            _ => ()
          }
        }
        None => ()
      }
    }
  }
}

///|
/// If `expr` (unwrapping parens/aliases) is a `List(...)` literal, extracts it into `out_lists`
/// (preserving comprehension bodies and `for` source lists) and returns `Some(has_comprehension)`.
/// Returns `None` if `expr` is not directly a list literal.
fn try_extract_literal_list(
  p1 : Pass1Result,
  file_uri : String,
  lex_sc : Int32,
  expr : @syntax.Expr,
  out_lists : Array[AdvListSource],
) -> Bool? {
  match unwrap_paren_alias(expr) {
    List(elems, ellipsis, _, _) => {
      let arr : Array[@syntax.Expr] = []
      let comp_bodies : Array[AdvCompBody] = []
      for elem in elems {
        match elem {
          Expr(e) => arr.push(e)
          Comprehension(clauses, body, cspan) => {
            let body_lex_sc = p1.scope_map
              .get(ast_key("list_comp_body", file_uri, cspan))
              .unwrap_or(lex_sc)
            ignore(clauses)
            comp_bodies.push({ file_uri, body_lex_sc, body_expr: body, })
          }
        }
      }
      out_lists.push({ file_uri, lex_sc, elems: arr, ellipsis, comp_bodies, })
      Some(!comp_bodies.is_empty())
    }
    _ => None
  }
}

///|
fn collect_scope_list_sources(
  idx : BindingIndex,
  p1 : Pass1Result,
  sc_id : Int32,
  out_lists : Array[AdvListSource],
) -> Bool {
  let sc = idx.scopes[sc_id]
  if !idx.consume_work(1 + sc.list_elems.length() + sc.inherited_exprs.length()) {
    return true
  }
  let mut has_opaque = false
  for le in sc.list_elems {
    out_lists.push({
      file_uri: le.0,
      lex_sc: le.1,
      elems: le.2,
      ellipsis: None,
      comp_bodies: [],
    })
  }
  for triple in sc.inherited_exprs {
    match
      try_extract_literal_list(p1, triple.0, triple.1, triple.2, out_lists) {
      Some(true) => has_opaque = true
      Some(false) | None => ()
    }
  }
  has_opaque
}

///|
fn expand_expr_targets_filtered(
  idx : BindingIndex,
  p1 : Pass1Result,
  exprs : Array[(String, Int32, @syntax.Expr)],
  ctx_pkg : Int32,
  out : Array[Int32],
  out_seen : Map[Int32, Bool],
  skip_anc_root : Int32?,
  skip_anc_set : Map[Int32, Bool]?,
  visited~ : Map[Int32, Bool]? = None,
  rdepth~ : Int32 = 0,
  budget~ : TargetResolveBudget? = None,
) -> Bool {
  if !idx.consume_work(1) {
    return true
  }
  let eff_budget = match budget {
    Some(b) => b
    None => { remaining: TARGET_RESOLVE_BUDGET, }
  }
  if rdepth > MAX_TARGET_RESOLVE_DEPTH || eff_budget.remaining <= 0 {
    idx.unification_truncated = true
    return true
  }
  eff_budget.remaining -= 1
  let base_vis = match visited {
    Some(v) => v
    None => Map([])
  }
  let mut is_opaque = false
  for triple in exprs {
    if idx.unification_truncated {
      return true
    }
    let el_uri = triple.0
    let el_lex = triple.1
    let el_expr = triple.2
    if is_known_non_struct_expr(el_expr) {
      continue
    }
    match unwrap_paren_alias(el_expr) {
      List(elems, _, _, _) => {
        let mut has_comp = false
        for elem in elems {
          if elem is Comprehension(_, _, _) {
            has_comp = true
            break
          }
        }
        if has_comp {
          is_opaque = true
        }
        continue
      }
      _ => ()
    }
    let el_fsc = idx.file_scopes.get(el_uri).unwrap_or(-1)
    let el_pkg = idx.file_pkg_scopes.get(el_uri).unwrap_or(ctx_pkg)
    match unwrap_paren_alias(el_expr) {
      Ident(tname, _, _) if is_scalar_builtin_type_name(tname) &&
        idx.lookup_lexical(el_lex, el_fsc, el_uri, tname) is None => continue
      _ => ()
    }
    let sub = resolve_expr_targets(
      idx,
      p1,
      el_pkg,
      el_uri,
      el_lex,
      el_fsc,
      el_expr,
      base_vis.copy(),
      expand_for_vals=true,
      rdepth=rdepth + 1,
      budget=Some(eff_budget),
    )
    for s in sub.scopes {
      match (skip_anc_root, skip_anc_set) {
        (Some(root_id), Some(anc_set)) if s != root_id && anc_set.contains(s) =>
          ()
        _ =>
          if !out_seen.contains(s) {
            out_seen.set(s, true)
            out.push(s)
          }
      }
    }
    if sub.has_opaque_base {
      is_opaque = true
    }
  }
  is_opaque
}

///|
fn collect_scope_effective_scopes(
  idx : BindingIndex,
  p1 : Pass1Result,
  raw_sub_ms : Int32,
  ctx_pkg : Int32,
  out : Array[Int32],
  out_seen : Map[Int32, Bool],
) -> Bool {
  let eff_sub_ms = idx.specialize_member_scope(ctx_pkg, raw_sub_ms)
  let fam = collect_scope_inheritance_family(idx, eff_sub_ms)
  let mut is_opaque = false
  for ms in fam {
    if idx.unification_truncated {
      return true
    }
    if !out_seen.contains(ms) {
      out_seen.set(ms, true)
      out.push(ms)
    }
    let sc = idx.scopes[ms]
    if expand_expr_targets_filtered(
        idx,
        p1,
        sc.inherited_exprs,
        ctx_pkg,
        out,
        out_seen,
        None,
        None,
      ) {
      is_opaque = true
    }
    if expand_expr_targets_filtered(
        idx,
        p1,
        sc.embed_exprs,
        ctx_pkg,
        out,
        out_seen,
        None,
        None,
      ) {
      is_opaque = true
    }
  }
  is_opaque
}

///|
fn collect_scope_upward_effective_scopes(
  idx : BindingIndex,
  p1 : Pass1Result,
  sc_id : Int32,
  out : Array[Int32],
  out_seen : Map[Int32, Bool],
) -> Bool {
  let upward_chain : Array[Int32] = [sc_id]
  let upward_set : Map[Int32, Bool] = Map([(sc_id, true)])
  for anc in collect_scope_ancestors(idx, sc_id) {
    if !upward_set.contains(anc) {
      upward_set.set(anc, true)
      upward_chain.push(anc)
    }
  }
  if !out_seen.contains(sc_id) {
    out_seen.set(sc_id, true)
    out.push(sc_id)
  }
  let ctx_pkg = idx.scope_pkg.get(sc_id).unwrap_or(-1)
  let mut is_opaque = false
  for ms in upward_chain {
    if idx.unification_truncated {
      return true
    }
    let sc = idx.scopes[ms]
    if expand_expr_targets_filtered(
        idx,
        p1,
        sc.inherited_exprs,
        ctx_pkg,
        out,
        out_seen,
        Some(sc_id),
        Some(upward_set),
      ) {
      is_opaque = true
    }
    if expand_expr_targets_filtered(
        idx,
        p1,
        sc.embed_exprs,
        ctx_pkg,
        out,
        out_seen,
        Some(sc_id),
        Some(upward_set),
      ) {
      is_opaque = true
    }
  }
  is_opaque
}

///|
fn collect_binding_effective_scopes(
  idx : BindingIndex,
  p1 : Pass1Result,
  cbid : Int32,
  ctx_pkg : Int32,
  out : Array[Int32],
  out_seen : Map[Int32, Bool],
) -> Bool {
  let b = idx.bindings[cbid]
  if b.is_opaque_binding {
    return true
  }
  match b.member_scope {
    None => false
    Some(raw_sub_ms) =>
      collect_scope_effective_scopes(
        idx, p1, raw_sub_ms, ctx_pkg, out, out_seen,
      )
  }
}

///|
fn check_unified_list_sources_safety(
  idx : BindingIndex,
  p1 : Pass1Result,
  list_sources : Array[AdvListSource],
  has_opaque : Bool,
  depth : Int32,
  visited : Map[String, Bool],
) -> Unit {
  if !idx.consume_work(1) {
    return
  }
  if depth > 16 {
    idx.unification_truncated = true
    return
  }
  if list_sources.is_empty() || (list_sources.length() <= 1 && !has_opaque) {
    return
  }
  let item_keys : Array[String] = []
  let seen_item_keys : Map[String, Bool] = Map([])
  let dedup_lists : Array[AdvListSource] = []
  for ls in list_sources {
    let ls_cost = 1 + ls.elems.length() + ls.comp_bodies.length()
    if !idx.consume_work(ls_cost) {
      return
    }
    let eb = StringBuilder()
    eb.write_string("\{ls.file_uri}@\{ls.lex_sc}[")
    for j, e in ls.elems {
      if j > 0 {
        eb.write_char(',')
      }
      let sp = e.span()
      eb.write_string("\{sp.start.offset}-\{sp.end.offset}")
    }
    for j, cb in ls.comp_bodies {
      if !ls.elems.is_empty() || j > 0 {
        eb.write_char(',')
      }
      let csp = cb.body_expr.span()
      eb.write_string("C\{csp.start.offset}-\{csp.end.offset}")
    }
    eb.write_char(']')
    match ls.ellipsis {
      Some(ell) => {
        let esp = ell.span()
        eb.write_string("..\{esp.start.offset}-\{esp.end.offset}")
      }
      None => ()
    }
    let ik = eb.to_string()
    if !seen_item_keys.contains(ik) {
      seen_item_keys.set(ik, true)
      item_keys.push(ik)
      dedup_lists.push(ls)
    }
  }
  if dedup_lists.is_empty() || (dedup_lists.length() <= 1 && !has_opaque) {
    return
  }
  let sorted_keys = item_keys.copy()
  sorted_keys.sort()
  let lkey_buf = StringBuilder()
  lkey_buf.write_string(if has_opaque { "L1:" } else { "L0:" })
  for i, k in sorted_keys {
    if i > 0 {
      lkey_buf.write_char('|')
    }
    lkey_buf.write_string(k)
  }
  let lkey = lkey_buf.to_string()
  if visited.contains(lkey) {
    return
  }
  visited.set(lkey, true)

  let check_aligned_slot = fn(
    slot_exprs : Array[(String, Int32, @syntax.Expr)],
    force_opaque : Bool,
  ) {
    if idx.unification_truncated {
      return
    }
    let slot_op = has_opaque || force_opaque
    if slot_exprs.length() <= 1 && !slot_op {
      return
    }
    if !idx.consume_work(slot_exprs.length()) {
      return
    }
    let elem_scopes : Array[Int32] = []
    let seen_elem_scopes : Map[Int32, Bool] = Map([])
    let elem_lists : Array[AdvListSource] = []
    let mut elem_opaque = slot_op
    let seen_sub_fsc : Map[Int32, Bool] = Map([])
    for triple in slot_exprs {
      if idx.unification_truncated {
        return
      }
      let el_uri = triple.0
      let el_lex = triple.1
      let el_expr = triple.2
      if is_known_non_struct_expr(el_expr) {
        continue
      }
      let el_fsc = idx.file_scopes.get(el_uri).unwrap_or(-1)
      let el_pkg = idx.file_pkg_scopes.get(el_uri).unwrap_or(-1)
      match unwrap_paren_alias(el_expr) {
        Ident(tname, _, _) if is_scalar_builtin_type_name(tname) &&
          idx.lookup_lexical(el_lex, el_fsc, el_uri, tname) is None => continue
        _ => ()
      }
      match try_extract_literal_list(p1, el_uri, el_lex, el_expr, elem_lists) {
        Some(true) => elem_opaque = true
        Some(false) => ()
        None => {
          let sub = resolve_expr_targets(
            idx,
            p1,
            el_pkg,
            el_uri,
            el_lex,
            el_fsc,
            el_expr,
            Map([]),
            expand_for_vals=true,
          )
          if idx.unification_truncated {
            return
          }
          if sub.has_opaque_base {
            elem_opaque = true
          }
          for s in sub.scopes {
            if !seen_elem_scopes.contains(s) {
              seen_elem_scopes.set(s, true)
              elem_scopes.push(s)
            }
            for fsc_id in collect_scope_inheritance_family(idx, s) {
              if idx.unification_truncated {
                return
              }
              if !seen_sub_fsc.contains(fsc_id) {
                seen_sub_fsc.set(fsc_id, true)
                if collect_scope_list_sources(idx, p1, fsc_id, elem_lists) {
                  elem_opaque = true
                }
              }
            }
          }
        }
      }
    }
    if idx.unification_truncated {
      return
    }
    if !elem_scopes.is_empty() && (elem_scopes.length() > 1 || elem_opaque) {
      check_unified_member_scopes_safety(
        idx,
        p1,
        elem_scopes,
        elem_opaque,
        depth + 1,
        visited,
      )
      if idx.unification_truncated {
        return
      }
    }
    if !elem_lists.is_empty() && (elem_lists.length() > 1 || elem_opaque) {
      check_unified_list_sources_safety(
        idx,
        p1,
        elem_lists,
        elem_opaque,
        depth + 1,
        visited,
      )
    }
  }

  let mut any_comp = has_opaque
  for ls in dedup_lists {
    if !ls.comp_bodies.is_empty() {
      any_comp = true
      break
    }
  }
  if any_comp {
    let all_slot_exprs : Array[(String, Int32, @syntax.Expr)] = []
    for ls in dedup_lists {
      if !idx.consume_work(1 + ls.elems.length() + ls.comp_bodies.length()) {
        return
      }
      for e in ls.elems {
        all_slot_exprs.push((ls.file_uri, ls.lex_sc, e))
      }
      if ls.ellipsis is Some(ell) {
        all_slot_exprs.push((ls.file_uri, ls.lex_sc, ell))
      }
      for cb in ls.comp_bodies {
        all_slot_exprs.push((cb.file_uri, cb.body_lex_sc, cb.body_expr))
      }
    }
    check_aligned_slot(all_slot_exprs, true)
  } else {
    let mut max_fixed_len : Int32 = 0
    for ls in dedup_lists {
      if ls.elems.length() > max_fixed_len {
        max_fixed_len = ls.elems.length()
      }
    }
    for i in 0..<max_fixed_len {
      if !idx.consume_work(dedup_lists.length()) {
        return
      }
      let slot_exprs : Array[(String, Int32, @syntax.Expr)] = []
      for ls in dedup_lists {
        if i < ls.elems.length() {
          slot_exprs.push((ls.file_uri, ls.lex_sc, ls.elems[i]))
        } else if ls.ellipsis is Some(ell) {
          slot_exprs.push((ls.file_uri, ls.lex_sc, ell))
        }
      }
      check_aligned_slot(slot_exprs, false)
      if idx.unification_truncated {
        return
      }
    }
    if !idx.consume_work(dedup_lists.length()) {
      return
    }
    let ell_exprs : Array[(String, Int32, @syntax.Expr)] = []
    for ls in dedup_lists {
      if ls.ellipsis is Some(ell) {
        ell_exprs.push((ls.file_uri, ls.lex_sc, ell))
      }
    }
    if ell_exprs.length() > 1 || (!ell_exprs.is_empty() && has_opaque) {
      check_aligned_slot(ell_exprs, false)
    }
  }
}

///|
fn check_unified_member_scopes_safety(
  idx : BindingIndex,
  p1 : Pass1Result,
  all_scopes : Array[Int32],
  has_opaque : Bool,
  depth : Int32,
  visited : Map[String, Bool],
) -> Unit {
  if !idx.consume_work(1 + all_scopes.length()) {
    return
  }
  if depth > 16 {
    idx.unification_truncated = true
    return
  }
  let canon_scopes : Array[Int32] = []
  let seen_canon : Map[Int32, Bool] = Map([])
  for sc_id in all_scopes {
    if !seen_canon.contains(sc_id) {
      seen_canon.set(sc_id, true)
      canon_scopes.push(sc_id)
    }
  }
  if canon_scopes.is_empty() {
    return
  }
  canon_scopes.sort_by(fn(a, b) { a - b })
  let key_buf = StringBuilder()
  key_buf.write_string(if has_opaque { "1:" } else { "0:" })
  for i, sc_id in canon_scopes {
    if i > 0 {
      key_buf.write_char(',')
    }
    key_buf.write_string("\{sc_id}")
  }
  let state_key = key_buf.to_string()
  if visited.contains(state_key) {
    return
  }
  visited.set(state_key, true)

  let mut any_has_dyn = false
  let members_by_name : Map[String, Array[Int32]] = Map([])
  let members_seen_by_name : Map[String, Map[Int32, Bool]] = Map([])
  let member_entries_by_name : Map[String, Array[(Int32, Int32)]] = Map([])
  let member_entries_seen_by_name : Map[String, Map[Int64, Bool]] = Map([])
  let string_scopes_by_name : Map[String, Array[(Int32, Int32)]] = Map([])
  let string_scopes_seen_by_name : Map[String, Map[Int64, Bool]] = Map([])
  let all_field_names : Map[String, Bool] = Map([])
  let string_names : Map[String, Bool] = Map([])
  let scope_lists : Array[AdvListSource] = []
  let mut scope_list_opaque = has_opaque
  let seen_fsc : Map[Int32, Bool] = Map([])

  for sc_id in canon_scopes {
    if idx.unification_truncated {
      return
    }
    let fam = collect_scope_inheritance_family(idx, sc_id)
    for fsc_id in fam {
      if idx.unification_truncated {
        return
      }
      if seen_fsc.contains(fsc_id) {
        continue
      }
      seen_fsc.set(fsc_id, true)
      let fsc = idx.scopes[fsc_id]
      if !idx.consume_work(
          1 +
          fsc.fields.length() +
          fsc.string_fields.length() +
          fsc.string_field_scopes.length(),
        ) {
        return
      }
      let fsc_pkg = idx.scope_pkg.get(fsc_id).unwrap_or(-1)
      if fsc.has_dynamic_label {
        any_has_dyn = true
      }
      if collect_scope_list_sources(idx, p1, fsc_id, scope_lists) {
        scope_list_opaque = true
      }
      for sk, _ in fsc.string_fields {
        string_names.set(sk, true)
      }
      for sval, sms_arr in fsc.string_field_scopes {
        all_field_names.set(sval, true)
        if !idx.consume_work(sms_arr.length()) {
          return
        }
        let s_seen = match string_scopes_seen_by_name.get(sval) {
          Some(m) => m
          None => {
            let m : Map[Int64, Bool] = Map([])
            string_scopes_seen_by_name.set(sval, m)
            m
          }
        }
        for sms in sms_arr {
          let pair_key = pack_i32_pair(sms, fsc_pkg)
          if !s_seen.contains(pair_key) {
            s_seen.set(pair_key, true)
            let entry = (sms, fsc_pkg)
            match string_scopes_by_name.get(sval) {
              Some(arr) => arr.push(entry)
              None => string_scopes_by_name.set(sval, [entry])
            }
          }
        }
      }
      for fname, raw_bid in fsc.fields {
        all_field_names.set(fname, true)
        let cbid = idx.canonical_bid(raw_bid)
        let m_seen = match members_seen_by_name.get(fname) {
          Some(m) => m
          None => {
            let m : Map[Int32, Bool] = Map([])
            members_seen_by_name.set(fname, m)
            m
          }
        }
        if !m_seen.contains(cbid) {
          m_seen.set(cbid, true)
          match members_by_name.get(fname) {
            Some(arr) => arr.push(cbid)
            None => members_by_name.set(fname, [cbid])
          }
        }
        let me_seen = match member_entries_seen_by_name.get(fname) {
          Some(m) => m
          None => {
            let m : Map[Int64, Bool] = Map([])
            member_entries_seen_by_name.set(fname, m)
            m
          }
        }
        let entry_key = pack_i32_pair(cbid, fsc_pkg)
        if !me_seen.contains(entry_key) {
          me_seen.set(entry_key, true)
          let entry = (cbid, fsc_pkg)
          match member_entries_by_name.get(fname) {
            Some(arr) => arr.push(entry)
            None => member_entries_by_name.set(fname, [entry])
          }
        }
      }
    }
  }
  if any_has_dyn {
    scope_list_opaque = true
  }
  if !scope_lists.is_empty() && (scope_lists.length() > 1 || scope_list_opaque) {
    check_unified_list_sources_safety(
      idx,
      p1,
      scope_lists,
      scope_list_opaque,
      depth + 1,
      visited,
    )
    if idx.unification_truncated {
      return
    }
  }
  if all_field_names.is_empty() && !has_opaque && !any_has_dyn {
    return
  }
  for fname, _ in all_field_names {
    if !idx.consume_work(1) {
      return
    }
    let bids = members_by_name.get(fname).unwrap_or([])
    let str_entries = string_scopes_by_name.get(fname).unwrap_or([])
    let total_sources = bids.length() + str_entries.length()
    if bids.length() > 1 {
      for b in bids {
        idx.mark_unsafe(
          b,
          "cannot safely rename field '\{fname}' unified across multiple declarations",
        )
      }
    }
    if total_sources > 1 || any_has_dyn || has_opaque {
      let nested_scopes : Array[Int32] = []
      let nested_seen : Map[Int32, Bool] = Map([])
      let mut nested_opaque = has_opaque || any_has_dyn
      for entry in member_entries_by_name.get(fname).unwrap_or([]) {
        if idx.unification_truncated {
          return
        }
        if collect_binding_effective_scopes(
            idx,
            p1,
            entry.0,
            entry.1,
            nested_scopes,
            nested_seen,
          ) {
          nested_opaque = true
        }
      }
      for sentry in str_entries {
        if idx.unification_truncated {
          return
        }
        if collect_scope_effective_scopes(
            idx,
            p1,
            sentry.0,
            sentry.1,
            nested_scopes,
            nested_seen,
          ) {
          nested_opaque = true
        }
      }
      if idx.unification_truncated {
        return
      }
      if !nested_scopes.is_empty() &&
        (nested_scopes.length() > 1 || nested_opaque) {
        check_unified_member_scopes_safety(
          idx,
          p1,
          nested_scopes,
          nested_opaque,
          depth + 1,
          visited,
        )
        if idx.unification_truncated {
          return
        }
      }
    }
    if string_names.contains(fname) {
      for b in bids {
        idx.mark_unsafe(
          b,
          "cannot safely rename field '\{fname}' merged with quoted string label via unification",
        )
      }
    }
    if any_has_dyn {
      for b in bids {
        idx.mark_unsafe(
          b,
          "cannot safely rename field '\{fname}' unified with struct containing dynamic field labels",
        )
      }
    }
    if has_opaque {
      for b in bids {
        idx.mark_unsafe(
          b,
          "cannot safely rename field '\{fname}' unified with opaque/dynamic expression",
        )
      }
    }
  }
}

///|
fn expr_may_contain_list_conjunct(expr : @syntax.Expr) -> Bool {
  for term in flatten_and_chain_unwrap_alias(expr) {
    if !is_known_non_struct_expr(term) {
      match term {
        Ident(name, _, _) if is_scalar_builtin_type_name(name) => ()
        _ => return true
      }
    }
  }
  false
}

///|
fn collect_conjunction_list_sources(
  idx : BindingIndex,
  p1 : Pass1Result,
  c_pkg : Int32,
  c_uri : String,
  c_lex_sc : Int32,
  c_fsc : Int32,
  expr : @syntax.Expr,
  out_lists : Array[AdvListSource],
  seen_fsc : Map[Int32, Bool],
) -> Bool {
  let terms = flatten_and_chain_unwrap_alias(expr)
  let mut op = false
  let term_budget : TargetResolveBudget = { remaining: TARGET_RESOLVE_BUDGET, }
  for term in terms {
    if !idx.consume_work(1) {
      return true
    }
    if term_budget.remaining <= 0 {
      idx.unification_truncated = true
      return true
    }
    term_budget.remaining -= 1
    if is_known_non_struct_expr(term) {
      op = true
      continue
    }
    match try_extract_literal_list(p1, c_uri, c_lex_sc, term, out_lists) {
      Some(is_comp) => if is_comp { op = true }
      None => {
        let res = resolve_expr_targets(
          idx,
          p1,
          c_pkg,
          c_uri,
          c_lex_sc,
          c_fsc,
          term,
          Map([]),
          expand_for_vals=true,
          budget=Some(term_budget),
        )
        if idx.unification_truncated {
          return true
        }
        if res.has_opaque_base {
          op = true
        }
        for s in res.scopes {
          if idx.unification_truncated {
            return true
          }
          for fsc_id in collect_scope_inheritance_family(idx, s) {
            if idx.unification_truncated {
              return true
            }
            if !seen_fsc.contains(fsc_id) {
              seen_fsc.set(fsc_id, true)
              if collect_scope_list_sources(idx, p1, fsc_id, out_lists) {
                op = true
              }
            }
          }
        }
      }
    }
  }
  op
}

///|
fn build_binding_index(
  snapshot : WorkspaceSnapshot,
  work_budget? : BindingWorkBudget,
  dedup_and_chains~ : Bool = true,
) -> BindingIndex {
  let idx = BindingIndex::new(work_budget?)
  let p1 : Pass1Result = { index: idx, scope_map: Map([]), }

  // Create canonical package scopes
  for f in snapshot.files {
    if !idx.consume_work(1) {
      return idx
    }
    if !idx.pkg_scopes.contains(f.pkg_key) {
      let sc = idx.add_scope(None, None)
      idx.pkg_scopes.set(f.pkg_key, sc)
      idx.scope_pkg.set(sc, sc)
    }
  }

  // Wire ancestor same-package inheritance inside each module (nearest-to-furthest)
  let pkg_depths : Array[(Int32, Int32)] = []
  let seen_pkg_depths : Map[Int32, Bool] = Map([])
  for f in snapshot.files {
    if !idx.consume_work(1) {
      return idx
    }
    match (f.pkg_name, f.manifest_root) {
      (Some(pn), Some(mroot)) =>
        match idx.pkg_scopes.get(f.pkg_key) {
          Some(f_sc) =>
            match relative_sub_segments(mroot, f.dir) {
              Some(segs) if !is_cue_mod_segs(segs) => {
                if !seen_pkg_depths.contains(f_sc) {
                  seen_pkg_depths.set(f_sc, true)
                  pkg_depths.push((f_sc, segs.length()))
                }
                if !segs.is_empty() {
                  let anc_paths : Array[String] = []
                  let mut cur_anc = mod_normalize_path(mroot)
                  for s in segs {
                    anc_paths.push(cur_anc)
                    cur_anc = adv_join_path(cur_anc, s)
                  }
                  let mut ai : Int32 = anc_paths.length() - 1
                  while ai >= 0 {
                    if !idx.consume_work(1) {
                      return idx
                    }
                    let anc_key = "pkg:\{anc_paths[ai]}::\{pn}"
                    match idx.pkg_scopes.get(anc_key) {
                      Some(asc) =>
                        if asc != f_sc {
                          if !idx.scopes[f_sc].anc_scopes.contains(asc) {
                            idx.scopes[f_sc].anc_scopes.push(asc)
                          }
                          if !idx.scopes[asc].child_scopes.contains(f_sc) {
                            idx.scopes[asc].child_scopes.push(f_sc)
                          }
                        }
                      None => ()
                    }
                    ai -= 1
                  }
                }
              }
              _ => ()
            }
          None => ()
        }
      _ => ()
    }
  }
  pkg_depths.sort_by(fn(a, b) { a.1 - b.1 })

  // Pass 1: collect package fields in `pkg_sc`, file-private `let` & imports in `file_sc`
  let manifests_by_root : Map[String, @modsys.ModuleManifest] = Map([])
  for f in snapshot.files {
    match (f.manifest_root, f.import_prefix) {
      (Some(mr), Some(ip)) =>
        manifests_by_root.set(mr, {
          root_dir: mr,
          raw_module: ip,
          import_prefix: ip,
          major_version: None,
          language_version: None,
        })
      _ => ()
    }
  }

  for fi, f in snapshot.files {
    if idx.unification_truncated || !idx.consume_work(1) {
      return idx
    }
    let pkg_sc = match idx.pkg_scopes.get(f.pkg_key) {
      Some(s) => s
      None => continue
    }
    let scope_start : Int32 = idx.scopes.length()
    let file_sc = idx.add_scope(None, Some(pkg_sc))
    idx.file_scopes.set(f.uri, file_sc)
    idx.file_pkg_scopes.set(f.uri, pkg_sc)

    for imp in f.unit.ast.imports {
      for spec in imp.specs {
        if !idx.consume_work(1) {
          return idx
        }
        let (is_stdlib, imp_pkg_sc) : (Bool, Int32?) = match
          parse_and_validate_adv_import(spec.path) {
          ParsedImpStdlib => (true, None)
          ParsedImpInvalid(_) => (false, None)
          ParsedImpPkg(_, _) =>
            match f.resolved_imports.get(spec.path) {
              Some(imp_pkg_key) => (false, idx.pkg_scopes.get(imp_pkg_key))
              None => (false, None)
            }
        }
        match spec.alias_name {
          Some(aname) => {
            let (bid, _) = idx.allocate_local_binding(
              file_sc,
              aname,
              Regular,
              BImportAlias,
              false,
              f.uri,
            )
            let next_b = idx.bindings[bid]
            let is_opaque_imp = !is_stdlib && imp_pkg_sc is None
            idx.bindings[bid] = {
              ..next_b,
              member_scope: imp_pkg_sc,
              is_stdlib_import: is_stdlib,
              is_opaque_binding: is_opaque_imp,
            }
            match f.tokens.find_import_alias(spec.span, aname) {
              Some(tspan) =>
                ignore(
                  idx.add_occ(fi, f.uri, tspan, Some(bid), aname, Decl, false),
                )
              None => ()
            }
          }
          None => {
            let (base_p, expl_p) = strip_pkg_qualifier(spec.path)
            let eff_name = match expl_p {
              Some(p) => p
              None => last_segment_of(base_p)
            }
            if !eff_name.is_empty() {
              idx.scopes[file_sc].implicit_imports.set(eff_name, {
                pkg_scope: imp_pkg_sc,
                is_stdlib,
              })
            }
          }
        }
      }
    }

    pass1_collect_decls(
      idx,
      p1.scope_map,
      f,
      file_sc,
      pkg_sc,
      true,
      false,
      f.unit.ast.decls,
      dedup_and_chains~,
    )
    if idx.unification_truncated {
      return idx
    }
    for si in scope_start..<idx.scopes.length() {
      idx.scope_pkg.set(si, pkg_sc)
    }
  }

  // Fix file_idx for Pass 1 declarations
  let uri_to_fidx : Map[String, Int32] = Map([])
  for fi, f in snapshot.files {
    uri_to_fidx.set(f.uri, fi)
  }
  if !idx.consume_work(1 + idx.occurrences.length() / 8) {
    return idx
  }
  for oi, occ in idx.occurrences {
    if occ.file_idx < 0 {
      match uri_to_fidx.get(occ.file_uri) {
        Some(fi) => idx.occurrences[oi] = { ..occ, file_idx: fi, }
        None => ()
      }
    }
  }

  // Wire overlapping ancestor/child same-package declarations shallowest-to-deepest (C3 + N3)
  let visited_merges : Map[String, Bool] = Map([])
  for pair_d in pkg_depths {
    if idx.unification_truncated || !idx.consume_work(1) {
      return idx
    }
    let sc_idx = pair_d.0
    let sc = idx.scopes[sc_idx]
    if sc.anc_scopes.is_empty() {
      continue
    }
    let own_pairs : Array[(String, Int32)] = []
    for k, v in sc.fields {
      own_pairs.push((k, v))
    }
    // Nearest-to-furthest ancestor order; preserve original child member_scope
    // across all ancestor hops (fixing 3-level cross-layer merge, C3)
    for pair in own_pairs {
      if idx.unification_truncated || !idx.consume_work(1) {
        return idx
      }
      let fname = pair.0
      let raw_child_bid = pair.1
      let raw_child_ms = idx.bindings[raw_child_bid].member_scope
      for anc_sc_id in sc.anc_scopes {
        if idx.unification_truncated || !idx.consume_work(1) {
          return idx
        }
        let child_bid = idx.canonical_bid(raw_child_bid)
        if idx.unification_truncated {
          return idx
        }
        match idx.scopes[anc_sc_id].fields.get(fname) {
          Some(raw_anc_bid) => {
            let anc_bid = idx.canonical_bid(raw_anc_bid)
            if idx.unification_truncated {
              return idx
            }
            if anc_bid != child_bid &&
              anc_bid >= 0 &&
              anc_bid < idx.binding_redirect.length() &&
              child_bid >= 0 &&
              child_bid < idx.binding_redirect.length() {
              let moved = idx.occ_by_binding[child_bid].copy()
              if !idx.consume_work(moved.length()) {
                return idx
              }
              idx.occ_by_binding[child_bid].clear()
              for oi in moved {
                let occ = idx.occurrences[oi]
                idx.occurrences[oi] = { ..occ, binding_id: Some(anc_bid), }
                idx.occ_by_binding[anc_bid].push(oi)
              }
              idx.binding_redirect[child_bid] = anc_bid
              sc.fields.set(fname, anc_bid)
            }
            match (idx.bindings[anc_bid].member_scope, raw_child_ms) {
              (Some(raw_ams), Some(cms)) => {
                let eff_ams = idx.specialize_member_scope(anc_sc_id, raw_ams)
                if eff_ams != cms {
                  wire_ancestor_member_scopes(
                    idx, anc_sc_id, sc_idx, eff_ams, cms, visited_merges,
                  )
                }
                if raw_ams != eff_ams && raw_ams != cms {
                  wire_ancestor_member_scopes(
                    idx, anc_sc_id, sc_idx, raw_ams, cms, visited_merges,
                  )
                }
              }
              _ => ()
            }
          }
          None => ()
        }
      }
    }
  }

  // Pass 2: resolve identifier references & selector members across all files
  for fi, f in snapshot.files {
    if idx.unification_truncated || !idx.consume_work(1) {
      return idx
    }
    match idx.file_scopes.get(f.uri) {
      Some(file_sc) => pass2_resolve_decls(p1, fi, f, file_sc, f.unit.ast.decls)
      None => ()
    }
  }

  // C2 Scenario B: check implicit `&` and `Embed` unification member sets across scopes
  let unified_visited : Map[String, Bool] = Map([])
  for sc_id in 0..<idx.scopes.length() {
    if idx.unification_truncated {
      break
    }
    if sc_id % 8 == 0 && !idx.consume_work(1) {
      break
    }
    let sc = idx.scopes[sc_id]
    if sc.embed_exprs.is_empty() {
      continue
    }
    let (inh_scopes, has_opaque) = collect_embed_member_scopes(
      idx,
      p1,
      -1,
      sc_id,
      Map([]),
      expand_for_vals=true,
    )
    if idx.unification_truncated {
      break
    }
    if !sc.fields.is_empty() ||
      !sc.string_fields.is_empty() ||
      sc.has_dynamic_label ||
      inh_scopes.length() > 1 ||
      has_opaque {
      let scopes_to_check : Array[Int32] = [sc_id]
      let seen_to_check : Map[Int32, Bool] = Map([(sc_id, true)])
      for isc in inh_scopes {
        if !seen_to_check.contains(isc) {
          seen_to_check.set(isc, true)
          scopes_to_check.push(isc)
        }
      }
      check_unified_member_scopes_safety(
        idx, p1, scopes_to_check, has_opaque, 0, unified_visited,
      )
    }
  }

  // B4 + B5 + B6: Check scopes with string_field_scopes or multiple RHS declarations across
  // their upward package chain (covering mixed list/open-list/ref/shorthand/struct repeated
  // declarations while keeping direct repeated same-binding struct literals safe & isolated).
  for sc_id in 0..<idx.scopes.length() {
    if idx.unification_truncated {
      break
    }
    if sc_id % 8 == 0 && !idx.consume_work(1) {
      break
    }
    let sc = idx.scopes[sc_id]
    let mut total_rhs : Int32 = sc.list_elems.length() +
      sc.inherited_exprs.length() +
      sc.shorthand_steps
    for anc_id in collect_scope_ancestors(idx, sc_id) {
      if idx.unification_truncated {
        break
      }
      let asc = idx.scopes[anc_id]
      total_rhs += asc.list_elems.length() +
        asc.inherited_exprs.length() +
        asc.shorthand_steps
    }
    if idx.unification_truncated {
      break
    }
    if !sc.string_field_scopes.is_empty() || total_rhs > 1 {
      let eff_scopes : Array[Int32] = []
      let eff_seen : Map[Int32, Bool] = Map([])
      let is_op = collect_scope_upward_effective_scopes(
        idx, p1, sc_id, eff_scopes, eff_seen,
      )
      if idx.unification_truncated {
        break
      }
      if !sc.string_field_scopes.is_empty() ||
        eff_scopes.length() > 1 ||
        is_op ||
        total_rhs > 1 {
        check_unified_member_scopes_safety(
          idx, p1, eff_scopes, is_op, 0, unified_visited,
        )
      }
    }
  }

  // C2 Scenario C: check general `Binary(And, ...)` conjunctions in arbitrary expression positions
  // (e.g. list elements `a: [obj & { port: int }]` and list conjunctions `[obj] & [{ port: int }]`)
  for conj in idx.conjunctions {
    if idx.unification_truncated || !idx.consume_work(1) {
      break
    }
    let c_uri = conj.0
    let c_lex_sc = conj.1
    let c_expr = conj.2
    let c_fsc = idx.file_scopes.get(c_uri).unwrap_or(-1)
    let c_pkg = idx.file_pkg_scopes.get(c_uri).unwrap_or(-1)
    let res = resolve_expr_targets(
      idx,
      p1,
      c_pkg,
      c_uri,
      c_lex_sc,
      c_fsc,
      c_expr,
      Map([]),
      expand_for_vals=true,
    )
    if idx.unification_truncated {
      break
    }
    if !res.scopes.is_empty() &&
      (res.scopes.length() > 1 || res.has_opaque_base) {
      check_unified_member_scopes_safety(
        idx,
        p1,
        res.scopes,
        res.has_opaque_base,
        0,
        unified_visited,
      )
    }
    if idx.unification_truncated {
      break
    }
    // Fast skip for scalar-only conjunctions (e.g. `int & >=50 & <=30000`) that
    // resolved to zero scopes and contain no list literal or resolvable ref.
    let conj_lists : Array[AdvListSource] = []
    let conj_list_opaque = if res.scopes.is_empty() &&
      !expr_may_contain_list_conjunct(c_expr) {
      false
    } else {
      collect_conjunction_list_sources(
        idx,
        p1,
        c_pkg,
        c_uri,
        c_lex_sc,
        c_fsc,
        c_expr,
        conj_lists,
        Map([]),
      )
    }
    if idx.unification_truncated {
      break
    }
    if !conj_lists.is_empty() && (conj_lists.length() > 1 || conj_list_opaque) {
      check_unified_list_sources_safety(
        idx, p1, conj_lists, conj_list_opaque, 0, unified_visited,
      )
    }
  }

  if !idx.unification_truncated {
    attach_binding_risks(idx)
  }
  idx
}

///|
priv struct ScopeFamilySummary {
  first_dynamic_pos : Int32
  string_field_scopes : Array[Int32]
  min_scope_any_risk : Int32?
  scope_named_risk_scopes : Array[Int32]
}

///|
fn min_opt_i32(a : Int32?, b : Int32?) -> Int32? {
  match (a, b) {
    (Some(x), Some(y)) => Some(if x < y { x } else { y })
    (Some(x), None) => Some(x)
    (None, Some(y)) => Some(y)
    (None, None) => None
  }
}

///|
/// Attaches quoted-string, dynamic-label, and `idx.risks` safety reasons to
/// canonical package/struct field bindings across each scope's inheritance
/// family (C4).
///
/// Semantically identical to the original linear scan over `idx.risks`:
/// - `idx.risks` is pre-indexed once into 4 disjoint buckets storing the
///   minimum original risk index `ri` per key so earliest-risk precedence is
///   preserved.
/// - `ScopeFamilySummary` is built lazily on first eligible canonical field
///   binding per distinct `b.scope_id`, stops collecting string-field scopes
///   after `first_dynamic_pos`, and skips risk-bucket summary work whenever
///   `first_dynamic_pos >= 0` (since dynamic-label rejection always exits
///   before `idx.risks` lookup).
fn attach_binding_risks(idx : BindingIndex) -> Unit {
  let mut global_any : Int32? = None
  let by_name_any_scope : Map[String, Int32] = Map([])
  let by_scope_any_name : Map[Int32, Int32] = Map([])
  let by_scope_and_name : Map[Int32, Map[String, Int32]] = Map([])

  for ri in 0..<idx.risks.length() {
    if !idx.consume_work(1) {
      return
    }
    let risk = idx.risks[ri]
    match (risk.target_scope, risk.target_field_name) {
      (None, None) => if global_any is None { global_any = Some(ri) }
      (None, Some(tn)) =>
        if !by_name_any_scope.contains(tn) {
          by_name_any_scope.set(tn, ri)
        }
      (Some(ts), None) =>
        if !by_scope_any_name.contains(ts) {
          by_scope_any_name.set(ts, ri)
        }
      (Some(ts), Some(tn)) =>
        match by_scope_and_name.get(ts) {
          Some(inner) => if !inner.contains(tn) { inner.set(tn, ri) }
          None => by_scope_and_name.set(ts, Map([(tn, ri)]))
        }
    }
  }

  let family_cache : Map[Int32, ScopeFamilySummary] = Map([])

  for bi in 0..<idx.bindings.length() {
    if idx.unification_truncated || (bi % 4 == 0 && !idx.consume_work(1)) {
      return
    }
    let b = idx.bindings[bi]
    if idx.canonical_bid(bi) != bi || b.unsafe_reason is Some(_) {
      continue
    }
    if idx.unification_truncated {
      return
    }
    if b.kind == BPackageField || b.kind == BStructField {
      let summary = match family_cache.get(b.scope_id) {
        Some(s) => s
        None => {
          let b_sc = idx.scopes[b.scope_id]
          let built : ScopeFamilySummary = if b_sc.anc_scopes.is_empty() &&
            b_sc.child_scopes.is_empty() {
            let string_field_scopes : Array[Int32] = if !b_sc.string_fields.is_empty() {
              [b.scope_id]
            } else {
              []
            }
            let first_dynamic_pos : Int32 = if b_sc.has_dynamic_label {
              0
            } else {
              -1
            }
            let min_scope_any_risk : Int32? = if first_dynamic_pos < 0 {
              by_scope_any_name.get(b.scope_id)
            } else {
              None
            }
            let scope_named_risk_scopes : Array[Int32] = if first_dynamic_pos <
              0 &&
              by_scope_and_name.contains(b.scope_id) {
              [b.scope_id]
            } else {
              []
            }
            {
              first_dynamic_pos,
              string_field_scopes,
              min_scope_any_risk,
              scope_named_risk_scopes,
            }
          } else {
            let fam = collect_scope_inheritance_family(idx, b.scope_id)
            if idx.unification_truncated {
              return
            }
            let mut first_dynamic_pos : Int32 = -1
            let string_field_scopes : Array[Int32] = []
            for pos in 0..<fam.length() {
              if !idx.consume_work(1) {
                return
              }
              let fam_sc_id = fam[pos]
              let fsc = idx.scopes[fam_sc_id]
              if !fsc.string_fields.is_empty() {
                string_field_scopes.push(fam_sc_id)
              }
              if fsc.has_dynamic_label {
                first_dynamic_pos = pos
                break
              }
            }
            let mut min_scope_any_risk : Int32? = None
            let scope_named_risk_scopes : Array[Int32] = []
            if first_dynamic_pos < 0 {
              for fam_sc_id in fam {
                if !idx.consume_work(1) {
                  return
                }
                min_scope_any_risk = min_opt_i32(
                  min_scope_any_risk,
                  by_scope_any_name.get(fam_sc_id),
                )
                if by_scope_and_name.contains(fam_sc_id) {
                  scope_named_risk_scopes.push(fam_sc_id)
                }
              }
            }
            {
              first_dynamic_pos,
              string_field_scopes,
              min_scope_any_risk,
              scope_named_risk_scopes,
            }
          }
          family_cache.set(b.scope_id, built)
          built
        }
      }

      let mut tainted = false
      for fam_sc_id in summary.string_field_scopes {
        if !idx.consume_work(1) {
          return
        }
        if idx.scopes[fam_sc_id].string_fields.contains(b.name) {
          idx.mark_unsafe(
            bi,
            "cannot safely rename field '\{b.name}' merged with quoted string label",
          )
          tainted = true
          break
        }
      }
      if tainted {
        continue
      }
      if summary.first_dynamic_pos >= 0 {
        idx.mark_unsafe(
          bi,
          "cannot safely rename field '\{b.name}' in struct with dynamic field labels",
        )
        continue
      }

      let mut best_ri = min_opt_i32(global_any, by_name_any_scope.get(b.name))
      best_ri = min_opt_i32(best_ri, summary.min_scope_any_risk)
      for fam_sc_id in summary.scope_named_risk_scopes {
        if !idx.consume_work(1) {
          return
        }
        match by_scope_and_name.get(fam_sc_id) {
          Some(inner) => best_ri = min_opt_i32(best_ri, inner.get(b.name))
          None => ()
        }
      }
      match best_ri {
        Some(ri) => idx.mark_unsafe(bi, idx.risks[ri].unsafe_reason)
        None => ()
      }
    }
  }
}

///|
fn validate_new_name(
  new_name : String,
  target_kind : @syntax.IdentKind,
) -> Result[Unit, String] {
  if new_name.is_empty() {
    return Err("newName must not be empty")
  }
  if new_name == "_" {
    return Err("cannot rename to blank identifier '_'")
  }
  let (tokens, comments) = match @syntax.tokenize_with_comments(new_name) {
    Ok(res) => res
    Err(le) =>
      return Err(
        "invalid identifier '\{new_name}': \{@syntax.SyntaxError::Lex(le).message()}",
      )
  }
  if !comments.is_empty() {
    return Err("newName must not contain comments")
  }
  if tokens.length() != 2 || tokens[1].kind != Eof {
    return Err("newName must be a single CUE identifier")
  }
  let tok = tokens[0]
  if tok.lexeme != new_name ||
    tok.span.start.offset != 0 ||
    tok.span.end.offset != adv_utf8_byte_len(new_name) {
    return Err("newName must not contain leading or trailing whitespace")
  }
  match (tok.kind, target_kind) {
    (Ident(_), Regular)
    | (DefIdent(_), Def)
    | (HiddenIdent(_), Hidden)
    | (HiddenDefIdent(_), HiddenDef) => Ok(())
    _ => Err("newName '\{new_name}' does not match target identifier kind")
  }
}

///|
fn is_file_private_binding(b : BindingInfo) -> Bool {
  match b.kind {
    BLet
    | BAlias
    | BPatternAlias
    | BCompForKey
    | BCompForVal
    | BCompLet
    | BImportAlias => true
    BPackageField | BStructField => false
  }
}

///|
fn find_occurrence_at_cursor(
  snapshot : WorkspaceSnapshot,
  idx : BindingIndex,
  uri : String,
  pos : LspPosition,
) -> (SnapshotFile, @syntax.Token, Occurrence)? {
  let fi = match snapshot.file_by_uri.get(uri) {
    Some(i) => i
    None => return None
  }
  let f = snapshot.files[fi]
  let byte_off = f.unit.line_index.position_to_offset(pos)
  let tok = match f.tokens.token_at_offset(byte_off) {
    Some(t) => t
    None => return None
  }
  if adv_is_ident_tok(tok.kind) is None {
    return None
  }
  for occ in idx.occurrences {
    if occ.file_idx == fi &&
      occ.span.start.offset <= byte_off &&
      byte_off < occ.span.end.offset {
      return Some((f, tok, occ))
    }
  }
  None
}

///|
fn check_rename_target_safety(
  snapshot : WorkspaceSnapshot,
  idx : BindingIndex,
  uri : String,
  pos : LspPosition,
) -> Result[(SnapshotFile, Occurrence, BindingInfo), LspRequestError] {
  let norm_uri_path = mod_normalize_path(uri_to_path(uri))
  for c in snapshot.identity_conflicts {
    if c.0 == norm_uri_path || c.1 == uri || c.2 == uri {
      return Err(
        adv_err(
          RequestFailed,
          "duplicate open documents conflict at normalized path '\{c.0}'",
        ),
      )
    }
  }

  for err_msg in idx.index_errors {
    if err_msg.has_prefix("missing ") {
      return Err(
        adv_err(RequestFailed, "internal binding index error: \{err_msg}"),
      )
    }
  }
  if idx.work_budget.exhausted {
    return Err(adv_err(RequestFailed, "rename analysis work budget exceeded"))
  }
  if idx.unification_truncated {
    return Err(
      adv_err(
        RequestFailed,
        "struct unification nesting exceeds rename analysis limit",
      ),
    )
  }

  let target_fidx = match snapshot.file_by_uri.get(uri) {
    Some(fi) => fi
    None => {
      for pair in snapshot.file_errors {
        if pair.0 == norm_uri_path {
          return Err(
            adv_err(
              RequestFailed,
              "cannot rename inside file with errors: \{pair.1}",
            ),
          )
        }
      }
      return Err(
        adv_err(RequestFailed, "target document not found in workspace"),
      )
    }
  }

  if !snapshot.files[target_fidx].in_workspace {
    return Err(
      adv_err(
        RequestFailed,
        "cannot rename excluded or outside-workspace file: \{norm_uri_path}",
      ),
    )
  }

  let (f, _tok, occ) = match
    find_occurrence_at_cursor(snapshot, idx, uri, pos) {
    Some(res) => res
    None =>
      return Err(
        adv_err(RequestFailed, "cursor is not on a renameable identifier"),
      )
  }

  if occ.is_implicit_import {
    return Err(
      adv_err(
        RequestFailed,
        "cannot rename implicit import alias; declare an explicit import alias first",
      ),
    )
  }

  // NB1: only reject predeclared/builtin names when unresolved (`binding_id == None`).
  let bid = match occ.binding_id {
    Some(id) => id
    None =>
      if adv_is_builtin_name(occ.name) {
        return Err(
          adv_err(RequestFailed, "cannot rename built-in symbol '\{occ.name}'"),
        )
      } else {
        return Err(
          adv_err(
            RequestFailed,
            "cannot safely rename unresolved identifier '\{occ.name}'",
          ),
        )
      }
  }

  let b = idx.bindings[bid]

  if !is_file_private_binding(b) && !snapshot.complete {
    let reason = if !snapshot.identity_conflicts.is_empty() {
      "duplicate open URI conflict at \{snapshot.identity_conflicts[0].0}"
    } else if snapshot.scan_truncated {
      "workspace scan truncated at resource limit"
    } else if !snapshot.dir_errors.is_empty() {
      snapshot.dir_errors[0].1
    } else if !snapshot.file_errors.is_empty() {
      snapshot.file_errors[0].1
    } else {
      "incomplete workspace scan"
    }
    return Err(
      adv_err(
        RequestFailed,
        "cannot rename safely with incomplete workspace: \{reason}",
      ),
    )
  }

  match b.unsafe_reason {
    Some(r) => return Err(adv_err(RequestFailed, r))
    None => ()
  }

  let occs = idx.occ_by_binding[bid]
  if occs.is_empty() {
    return Err(adv_err(RequestFailed, "no occurrences found for symbol"))
  }

  // B6: ensure all target occurrences reside in editable workspace files
  for oi in occs {
    let sf = snapshot.files[idx.occurrences[oi].file_idx]
    if !sf.in_workspace {
      return Err(
        adv_err(
          RequestFailed,
          "cannot rename symbol with occurrences outside workspace root: \{sf.norm_path}",
        ),
      )
    }
  }

  Ok((f, occ, b))
}

///|
/// LSP 3.17 `textDocument/prepareRename`.
/// Returns `None` (`null`) when the cursor is not on a valid renameable target
/// or workspace completeness/safety preconditions fail.
/// Single-file reads enforce `limits.max_source_bytes` (default 1 MiB);
/// cumulative workspace source reads enforce a separate 16 MiB budget
/// (or 0 when `limits.max_source_bytes <= 0`).
pub fn prepare_rename_at_position(
  doc : OpenDoc,
  docs : Array[OpenDoc],
  backing_fs : @modsys.ModuleFs?,
  workspace_roots : Array[String],
  pos : LspPosition,
  limits : @eval.EvalLimits,
) -> LspPrepareRenameResult? {
  let snapshot = build_workspace_snapshot(
    docs, backing_fs, workspace_roots, limits,
  )
  let work_budget = BindingWorkBudget::new()
  let idx = build_binding_index(snapshot, work_budget~)
  match check_rename_target_safety(snapshot, idx, doc.uri, pos) {
    Ok((f, occ, _b)) =>
      Some({
        range: f.unit.line_index.span_to_range(occ.span),
        placeholder: occ.name,
      })
    Err(_) => None
  }
}

///|
fn check_rename_amplification_budget(
  snapshot : WorkspaceSnapshot,
  edits_by_fidx : Map[Int32, Array[(Int32, Int32)]],
  old_name : String,
  new_name : String,
  limits : @eval.EvalLimits,
) -> Result[Unit, String] {
  let old_u8 = adv_utf8_byte_len(old_name).to_int64()
  let new_u8 = adv_utf8_byte_len(new_name).to_int64()
  let delta = new_u8 - old_u8
  let per_file_max = limits.max_source_bytes.to_int64()
  let total_budget = adv_effective_total_budget(limits)
  let max_out_bytes = limits.max_output_bytes.to_int64()

  let mut total_delta : Int64 = 0L
  let mut est_json_bytes : Int64 = 64L
  for fi, spans in edits_by_fidx {
    let sf = snapshot.files[fi]
    let k = spans.length().to_int64()
    let f_delta = k * delta
    let orig_bytes = adv_utf8_byte_len(sf.source).to_int64()
    if orig_bytes + f_delta > per_file_max {
      return Err("post-edit file size exceeds max_source_bytes limit")
    }
    total_delta += f_delta
    est_json_bytes += 2L * adv_utf8_byte_len(sf.uri).to_int64() +
      192L +
      k * (2L * new_u8 + 256L)
  }
  if snapshot.total_bytes + total_delta > total_budget {
    return Err("post-edit cumulative workspace size exceeds limit")
  }
  if max_out_bytes <= 0L || est_json_bytes > max_out_bytes {
    return Err("rename WorkspaceEdit output exceeds max_output_bytes limit")
  }
  Ok(())
}

///|
fn apply_edits_sorted_asc(
  source : String,
  line_index : LineIndex,
  ordered_spans : Array[(Int32, Int32)], // sorted ascending by (start_u8, end_u8)
  new_name : String,
) -> Result[(String, Array[LspTextEdit]), String] {
  for i in 1..<ordered_spans.length() {
    if ordered_spans[i].0 < ordered_spans[i - 1].1 {
      return Err("overlapping rename edits detected")
    }
  }
  // Batch range conversion using monotonic O(N) Utf16Cursor (B9.2)
  let cursor = Utf16Cursor::new(line_index)
  let text_edits : Array[LspTextEdit] = []
  let buf = StringBuilder()
  let mut cur_u16 : Int32 = 0
  for sp in ordered_spans {
    let start_pos = cursor.advance_to(sp.0)
    let end_pos = cursor.advance_to(sp.1)
    let range : LspRange = { start: start_pos, end: end_pos, }
    text_edits.push({ range, new_text: new_name, })
    let s_u16 = line_index.position_to_utf16_offset(start_pos)
    let e_u16 = line_index.position_to_utf16_offset(end_pos)
    if s_u16 < cur_u16 || e_u16 < s_u16 {
      return Err("non-monotonic UTF-16 rename edit span")
    }
    write_utf16_slice(buf, source, cur_u16, s_u16)
    buf.write_string(new_name)
    cur_u16 = e_u16
  }
  write_utf16_slice(buf, source, cur_u16, source.length())
  Ok((buf.to_string(), text_edits))
}

///|
fn check_enclosing_import_alias_conflict(
  idx : BindingIndex,
  target_b : BindingInfo,
  target_occ_indices : Array[Int32],
  new_name : String,
) -> String? {
  let checked_files : Map[Int32, Bool] = Map([])
  for oi in target_occ_indices {
    let occ = idx.occurrences[oi]
    let fi = occ.file_idx
    if checked_files.contains(fi) {
      continue
    }
    checked_files.set(fi, true)
    let fsc = match idx.file_scopes.get(occ.file_uri) {
      Some(s) => s
      None => continue
    }
    let psc = idx.file_pkg_scopes.get(occ.file_uri).unwrap_or(-1)
    if target_b.scope_id != fsc && target_b.scope_id != psc {
      continue
    }
    let sc = idx.scopes[fsc]
    let lkey = local_key(occ.file_uri, new_name)
    match sc.locals.get(lkey) {
      Some(existing_bid) =>
        if idx.bindings[existing_bid].kind == BImportAlias {
          return Some(
            "newName '\{new_name}' shadows import alias in \{occ.file_uri}",
          )
        }
      None => ()
    }
    if sc.implicit_imports.contains(new_name) {
      return Some(
        "newName '\{new_name}' shadows implicit import '\{new_name}' in \{occ.file_uri}",
      )
    }
  }
  None
}

///|
fn lower_bound_int32(sorted : Array[Int32], target : Int32) -> Int32 {
  let mut lo : Int32 = 0
  let mut hi : Int32 = sorted.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if sorted[mid] < target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
fn verify_virtual_post_edit(
  limits : @eval.EvalLimits,
  before_snap : WorkspaceSnapshot,
  before_idx : BindingIndex,
  target_bid : Int32,
  new_name : String,
  target_occ_set : Map[Int32, Bool],
  edit_spans_by_fidx : Map[Int32, Array[(Int32, Int32)]],
  virtual_sources_by_path : Map[String, String],
) -> Result[Unit, String] {
  let (after_snap, after_file_errors) = rebuild_snapshot_from_frozen(
    before_snap, virtual_sources_by_path, limits,
  )
  for bf in before_snap.files {
    if after_snap.file_by_uri.get(bf.uri) is None {
      return Err("post-edit file failed to parse or disappeared: \{bf.uri}")
    }
  }
  for err_pair in after_file_errors {
    if virtual_sources_by_path.contains(err_pair.0) {
      return Err("post-edit syntax error in \{err_pair.0}: \{err_pair.1}")
    }
  }

  let after_idx = build_binding_index(
    after_snap,
    work_budget=before_idx.work_budget,
  )
  if after_idx.work_budget.exhausted {
    return Err("post-edit rename analysis work budget exceeded")
  }
  if after_idx.unification_truncated {
    return Err(
      "post-edit struct unification nesting exceeds rename analysis limit",
    )
  }
  let before_err_counts : Map[String, Int32] = Map([])
  for be in before_idx.index_errors {
    before_err_counts.set(be, before_err_counts.get(be).unwrap_or(0) + 1)
  }
  let modified_uris : Map[String, Bool] = Map([])
  for fi, _ in edit_spans_by_fidx {
    modified_uris.set(before_snap.files[fi].uri, true)
  }
  let after_err_counts : Map[String, Int32] = Map([])
  for ae in after_idx.index_errors {
    let cur = after_err_counts.get(ae).unwrap_or(0) + 1
    after_err_counts.set(ae, cur)
    let mut mentions_modified = false
    for mu, _ in modified_uris {
      if ae.contains(mu) {
        mentions_modified = true
        break
      }
    }
    if mentions_modified ||
      ae.has_prefix("missing ") ||
      cur > before_err_counts.get(ae).unwrap_or(0) {
      return Err("post-edit binding conflict: \{ae}")
    }
  }

  let old_u8_len = adv_utf8_byte_len(before_idx.bindings[target_bid].name)
  let new_u8_len = adv_utf8_byte_len(new_name)
  let delta_len = new_u8_len - old_u8_len

  let sorted_edit_offsets_by_uri : Map[String, Array[Int32]] = Map([])
  for fi, spans in edit_spans_by_fidx {
    let u = before_snap.files[fi].uri
    let offs = spans.map(fn(sp) { sp.0 })
    sorted_edit_offsets_by_uri.set(u, offs)
  }

  // O(log E) binary search offset shift (eliminating quadratic O(N * E), B9.2)
  let compute_shift = fn(u : String, old_off : Int32) -> Int32 {
    match sorted_edit_offsets_by_uri.get(u) {
      Some(offs) => lower_bound_int32(offs, old_off) * delta_len
      None => 0
    }
  }

  let after_occ_map : Map[String, Int32] = Map([])
  for ai, aocc in after_idx.occurrences {
    let key = "\{aocc.file_uri}:\{aocc.span.start.offset}:\{aocc.span.end.offset}"
    after_occ_map.set(key, ai)
  }

  let mut after_target_bid : Int32? = None
  for oi, bocc in before_idx.occurrences {
    if !target_occ_set.contains(oi) {
      continue
    }
    let shift = compute_shift(bocc.file_uri, bocc.span.start.offset)
    let new_start = bocc.span.start.offset + shift
    let new_end = new_start + new_u8_len
    let key = "\{bocc.file_uri}:\{new_start}:\{new_end}"
    let ai = match after_occ_map.get(key) {
      Some(idx) => idx
      None =>
        return Err(
          "post-edit target occurrence missing at \{bocc.file_uri}:\{new_start}",
        )
    }
    let aocc = after_idx.occurrences[ai]
    let abid = match aocc.binding_id {
      Some(id) => id
      None => return Err("post-edit target occurrence became unresolved")
    }
    match after_target_bid {
      Some(expected) =>
        if abid != expected {
          return Err("rename split target binding into multiple bindings")
        }
      None => after_target_bid = Some(abid)
    }
  }

  let final_target_bid = match after_target_bid {
    Some(id) => id
    None => return Err("failed to resolve post-edit target binding")
  }

  // B4: Check post-edit target name AND newly triggered `unsafe_reason` (e.g. `"other": 2`)!
  let final_target = after_idx.bindings[final_target_bid]
  if final_target.name != new_name {
    return Err("post-edit target resolved to an unexpected name")
  }
  match final_target.unsafe_reason {
    Some(reason) => return Err("unsafe post-edit target: \{reason}")
    None => ()
  }

  if after_idx.occ_by_binding[final_target_bid].length() !=
    target_occ_set.length() {
    return Err("rename collides or merges with existing binding '\{new_name}'")
  }

  // Strict binding preservation bijection for every non-target occurrence
  let old_to_new : Map[Int32, Int32] = Map([])
  let new_to_old : Map[Int32, Int32] = Map([])

  for oi, bocc in before_idx.occurrences {
    if target_occ_set.contains(oi) {
      continue
    }
    let shift = compute_shift(bocc.file_uri, bocc.span.start.offset)
    let mapped_start = bocc.span.start.offset + shift
    let mapped_end = bocc.span.end.offset + shift
    let key = "\{bocc.file_uri}:\{mapped_start}:\{mapped_end}"
    let ai = match after_occ_map.get(key) {
      Some(idx) => idx
      None =>
        return Err(
          "post-edit binding structure changed near \{bocc.file_uri}:\{mapped_start}",
        )
    }
    let aocc = after_idx.occurrences[ai]
    if aocc.role != bocc.role {
      return Err("rename changed declaration/reference role of '\{bocc.name}'")
    }
    match (bocc.binding_id, aocc.binding_id) {
      (None, None) => ()
      (None, Some(_)) =>
        return Err(
          "rename captured previously builtin or unresolved reference '\{bocc.name}'",
        )
      (Some(_), None) =>
        return Err(
          "rename unlinked or shadowed existing reference '\{bocc.name}'",
        )
      (Some(old_b), Some(new_b)) => {
        if new_b == final_target_bid {
          return Err("rename merged distinct symbol into '\{new_name}'")
        }
        match old_to_new.get(old_b) {
          Some(prev_new) =>
            if prev_new != new_b {
              return Err("rename split or captured binding of '\{bocc.name}'")
            }
          None => old_to_new.set(old_b, new_b)
        }
        match new_to_old.get(new_b) {
          Some(prev_old) =>
            if prev_old != old_b {
              return Err("rename collided distinct binding with '\{bocc.name}'")
            }
          None => new_to_old.set(new_b, old_b)
        }
      }
    }
  }

  Ok(())
}

///|
/// LSP 3.17 `textDocument/rename`.
/// Validates target safety, amplification budgets, identifier syntax & kind,
/// and frozen-snapshot virtual re-parse binding preservation before returning edits.
pub fn rename_at_position(
  doc : OpenDoc,
  docs : Array[OpenDoc],
  backing_fs : @modsys.ModuleFs?,
  workspace_roots : Array[String],
  pos : LspPosition,
  new_name : String,
  limits : @eval.EvalLimits,
) -> Result[LspWorkspaceEdit, LspRequestError] {
  let snapshot = build_workspace_snapshot(
    docs, backing_fs, workspace_roots, limits,
  )
  let work_budget = BindingWorkBudget::new()
  let idx = build_binding_index(snapshot, work_budget~)
  match find_occurrence_at_cursor(snapshot, idx, doc.uri, pos) {
    Some((_, tok, _)) =>
      match adv_is_ident_tok(tok.kind) {
        Some((_, tkind)) =>
          match validate_new_name(new_name, tkind) {
            Ok(_) => ()
            Err(msg) => return Err(adv_err(InvalidParams, msg))
          }
        None => ()
      }
    None => ()
  }
  let (_f, _occ, b) = match
    check_rename_target_safety(snapshot, idx, doc.uri, pos) {
    Ok(res) => res
    Err(e) => return Err(e)
  }

  match validate_new_name(new_name, b.ident_kind) {
    Ok(_) => ()
    Err(msg) => return Err(adv_err(InvalidParams, msg))
  }

  if new_name == b.name {
    return Ok({ changes: [], document_changes: [], })
  }

  let raw_occ_indices = idx.occ_by_binding[b.id]
  match
    check_enclosing_import_alias_conflict(idx, b, raw_occ_indices, new_name) {
    Some(msg) => return Err(adv_err(RequestFailed, msg))
    None => ()
  }

  let seen_edits : Map[String, Bool] = Map([])
  let spans_by_fidx : Map[Int32, Array[(Int32, Int32)]] = Map([])
  let target_occ_set : Map[Int32, Bool] = Map([])

  for oi in raw_occ_indices {
    target_occ_set.set(oi, true)
    let o = idx.occurrences[oi]
    let dkey = "\{o.file_idx}:\{o.span.start.offset}:\{o.span.end.offset}"
    if seen_edits.contains(dkey) {
      continue
    }
    seen_edits.set(dkey, true)
    match spans_by_fidx.get(o.file_idx) {
      Some(arr) => arr.push((o.span.start.offset, o.span.end.offset))
      None =>
        spans_by_fidx.set(o.file_idx, [(o.span.start.offset, o.span.end.offset)])
    }
  }

  let file_indices : Array[Int32] = []
  for fi, spans in spans_by_fidx {
    spans.sort_by(fn(x, y) { if x.0 != y.0 { x.0 - y.0 } else { x.1 - y.1 } })
    file_indices.push(fi)
  }
  file_indices.sort_by(fn(a, b_idx) {
    snapshot.files[a].uri.compare(snapshot.files[b_idx].uri)
  })

  // B9.1: Check predicted amplification & JSON response budgets BEFORE virtual string copies!
  match
    check_rename_amplification_budget(
      snapshot,
      spans_by_fidx,
      b.name,
      new_name,
      limits,
    ) {
    Ok(_) => ()
    Err(msg) => return Err(adv_err(RequestFailed, msg))
  }

  let virtual_sources_by_path : Map[String, String] = Map([])
  let changes : Array[(String, Array[LspTextEdit])] = []
  let document_changes : Array[LspTextDocumentEdit] = []
  for fi in file_indices {
    let sf = snapshot.files[fi]
    let spans = spans_by_fidx.get(fi).unwrap()
    match
      apply_edits_sorted_asc(sf.source, sf.unit.line_index, spans, new_name) {
      Ok((updated_src, text_edits)) => {
        virtual_sources_by_path.set(sf.norm_path, updated_src)
        changes.push((sf.uri, text_edits))
        document_changes.push({
          uri: sf.uri,
          version: sf.open_version,
          edits: text_edits,
        })
      }
      Err(msg) => return Err(adv_err(RequestFailed, msg))
    }
  }

  match
    verify_virtual_post_edit(
      limits,
      snapshot,
      idx,
      b.id,
      new_name,
      target_occ_set,
      spans_by_fidx,
      virtual_sources_by_path,
    ) {
    Ok(_) => ()
    Err(msg) => return Err(adv_err(RequestFailed, msg))
  }

  // B7.6: Final disk TOCTOU freshness check on modified closed backing files
  match backing_fs {
    Some(bfs) =>
      for fi in file_indices {
        let sf = snapshot.files[fi]
        if sf.open_version is None {
          match (bfs.read_file)(sf.norm_path, limits.max_source_bytes) {
            Ok(disk_now) =>
              if disk_now != sf.source {
                return Err(
                  adv_err(
                    ContentModified,
                    "backing file modified on disk during rename: \{sf.norm_path}",
                  ),
                )
              }
            Err(_) =>
              return Err(
                adv_err(
                  ContentModified,
                  "backing file changed or unreadable during rename: \{sf.norm_path}",
                ),
              )
          }
        }
      }
    None => ()
  }

  Ok({ changes, document_changes, })
}

///|
fn find_substr_index(haystack : String, needle : String) -> Int32? {
  let h = haystack.to_array()
  let n = needle.to_array()
  if n.is_empty() {
    return Some(0)
  }
  if n.length() > h.length() {
    return None
  }
  let limit = h.length() - n.length()
  for i in 0..<=limit {
    let mut ok = true
    for j in 0..<n.length() {
      if h[i + j] != n[j] {
        ok = false
        break
      }
    }
    if ok {
      return Some(i)
    }
  }
  None
}

///|
fn fuzzy_subseq_span(haystack : String, needle : String) -> Int32? {
  let h = haystack.to_array()
  let n = needle.to_array()
  if n.is_empty() {
    return Some(0)
  }
  let mut j : Int32 = 0
  let mut first : Int32 = -1
  let mut last : Int32 = 0
  for i in 0..<h.length() {
    if j < n.length() && h[i] == n[j] {
      if first < 0 {
        first = i
      }
      last = i
      j += 1
      if j == n.length() {
        return Some(last - first)
      }
    }
  }
  None
}

///|
fn score_workspace_symbol(
  sym : LspWorkspaceSymbol,
  qualified_name : String,
  query : String,
  lower_q : String,
) -> (Int32, Int32)? {
  if query.is_empty() {
    return Some((0, 0))
  }
  if sym.name == query {
    return Some((0, 0))
  }
  let lower_name = ascii_lower(sym.name)
  if lower_name == lower_q {
    return Some((1, 0))
  }
  if lower_name.has_prefix(lower_q) {
    return Some((2, 0))
  }
  match find_substr_index(lower_name, lower_q) {
    Some(idx) => return Some((3, idx))
    None => ()
  }
  let lower_qual = ascii_lower(qualified_name)
  match find_substr_index(lower_qual, lower_q) {
    Some(idx) => return Some((4, idx))
    None => ()
  }
  match fuzzy_subseq_span(lower_name, lower_q) {
    Some(span) => return Some((5, span))
    None => ()
  }
  match fuzzy_subseq_span(lower_qual, lower_q) {
    Some(span) => Some((6, span))
    None => None
  }
}

///|
priv struct ScoredWorkspaceSymbol {
  rank : Int32
  match_span : Int32
  qualified_name : String
  sym : LspWorkspaceSymbol
}

///|
fn compare_scored_workspace_symbol(
  a : ScoredWorkspaceSymbol,
  b : ScoredWorkspaceSymbol,
) -> Int32 {
  if a.rank != b.rank {
    return a.rank - b.rank
  }
  if a.match_span != b.match_span {
    return a.match_span - b.match_span
  }
  let qc = a.qualified_name.compare(b.qualified_name)
  if qc != 0 {
    return qc
  }
  let uc = a.sym.location.uri.compare(b.sym.location.uri)
  if uc != 0 {
    return uc
  }
  let al = a.sym.location.range.start.line
  let bl = b.sym.location.range.start.line
  if al != bl {
    return al - bl
  }
  a.sym.location.range.start.character - b.sym.location.range.start.character
}

///|
/// NB4: Maintains at most `MAX_WORKSPACE_SYMBOLS` (200) best globally ranked candidates
/// in sorted order so memory stays bounded regardless of total workspace symbol count.
fn insert_bounded_workspace_symbol(
  top : Array[ScoredWorkspaceSymbol],
  cand : ScoredWorkspaceSymbol,
) -> Unit {
  let n = top.length()
  if n >= MAX_WORKSPACE_SYMBOLS &&
    compare_scored_workspace_symbol(cand, top[n - 1]) >= 0 {
    return
  }
  let mut lo : Int32 = 0
  let mut hi : Int32 = n
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if compare_scored_workspace_symbol(top[mid], cand) <= 0 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  if n < MAX_WORKSPACE_SYMBOLS {
    top.push(cand)
    let mut i = top.length() - 1
    while i > lo {
      top[i] = top[i - 1]
      i -= 1
    }
    top[lo] = cand
  } else {
    let mut i = n - 1
    while i > lo {
      top[i] = top[i - 1]
      i -= 1
    }
    top[lo] = cand
  }
}

///|
fn infer_ws_expr_kind(expr : @syntax.Expr) -> Int32 {
  let stack : Array[@syntax.Expr] = [expr]
  let mut fallback : Int32 = 8 // Field
  while !stack.is_empty() {
    let cur = stack.pop().unwrap()
    match cur {
      Struct(_, _) => return 23 // Struct
      List(_, _, _, _) => fallback = 18 // Array
      String(_, _) | StringInterp(_, _) => fallback = 15 // String
      Int(_, _) | Float(_, _) => fallback = 16 // Number
      Bool(_, _) => fallback = 17 // Boolean
      Binary(And, l, r, _) => {
        stack.push(r)
        stack.push(l)
      }
      Paren(inner, _) | Alias(_, inner, _) => stack.push(inner)
      _ => fallback = 8
    }
  }
  fallback
}

///|
fn collect_workspace_symbols_in_expr(
  f : SnapshotFile,
  container_prefix : String,
  expr : @syntax.Expr,
  query : String,
  lower_q : String,
  top : Array[ScoredWorkspaceSymbol],
) -> Unit {
  let stack : Array[@syntax.Expr] = [expr]
  while !stack.is_empty() {
    let cur = stack.pop().unwrap()
    match cur {
      Struct(decls, _) =>
        collect_workspace_symbols_in_decls(
          f, container_prefix, decls, query, lower_q, top,
        )
      Binary(_, l, r, _) => {
        stack.push(r)
        stack.push(l)
      }
      Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
        stack.push(inner)
      _ => ()
    }
  }
}

///|
/// NB2: Emits raw normalized names (`port` without `?`/`!`, `let` without `"let "`),
/// exact TokenIndex spans (for `package app` and `let      port`), and package-qualified
/// names (`app.port`, `app.#Service`).
fn collect_workspace_symbols_in_decls(
  f : SnapshotFile,
  container_prefix : String,
  decls : Array[@syntax.Decl],
  query : String,
  lower_q : String,
  top : Array[ScoredWorkspaceSymbol],
) -> Unit {
  for decl in decls {
    match decl {
      Field(labels, rhs, _, _) => {
        let mut cur_prefix = container_prefix
        let last_idx = labels.length() - 1
        for li, fl in labels {
          let (raw_name, sym_kind, exact_span) : (String, Int32, @syntax.Span) = match
            fl.label {
            Ident(name, ikind, lspan) => {
              let k : Int32 = match ikind {
                Def | HiddenDef => 23
                Hidden => 8
                Regular =>
                  if li < last_idx {
                    23
                  } else {
                    infer_ws_expr_kind(rhs)
                  }
              }
              let sp = f.tokens
                .find_ident_in_span(lspan, name, ikind)
                .unwrap_or(lspan)
              (name, k, sp)
            }
            StringLit(sval, lspan) =>
              (
                sval,
                if li < last_idx {
                  23
                } else {
                  infer_ws_expr_kind(rhs)
                },
                lspan,
              )
            _ => continue
          }
          let qual = if cur_prefix.is_empty() {
            raw_name
          } else {
            "\{cur_prefix}.\{raw_name}"
          }
          let ws : LspWorkspaceSymbol = {
            name: raw_name,
            kind: sym_kind,
            location: {
              uri: f.uri,
              range: f.unit.line_index.span_to_range(exact_span),
            },
            container_name: cur_prefix,
          }
          match score_workspace_symbol(ws, qual, query, lower_q) {
            Some((rank, match_span)) =>
              insert_bounded_workspace_symbol(top, {
                rank,
                match_span,
                qualified_name: qual,
                sym: ws,
              })
            None => ()
          }
          cur_prefix = qual
        }
        collect_workspace_symbols_in_expr(
          f, cur_prefix, rhs, query, lower_q, top,
        )
      }
      Let(name, rhs, lspan) => {
        let tok_span = f.tokens
          .find_ident_after_kw(lspan, Let, name)
          .unwrap_or(lspan)
        let qual = if container_prefix.is_empty() {
          name
        } else {
          "\{container_prefix}.\{name}"
        }
        let ws : LspWorkspaceSymbol = {
          name,
          kind: 13, // Variable
          location: {
            uri: f.uri,
            range: f.unit.line_index.span_to_range(tok_span),
          },
          container_name: container_prefix,
        }
        match score_workspace_symbol(ws, qual, query, lower_q) {
          Some((rank, match_span)) =>
            insert_bounded_workspace_symbol(top, {
              rank,
              match_span,
              qualified_name: qual,
              sym: ws,
            })
          None => ()
        }
        collect_workspace_symbols_in_expr(f, qual, rhs, query, lower_q, top)
      }
      Embed(expr, _, _) =>
        collect_workspace_symbols_in_expr(
          f, container_prefix, expr, query, lower_q, top,
        )
      Comprehension(_, body, _) =>
        collect_workspace_symbols_in_decls(
          f, container_prefix, body, query, lower_q, top,
        )
      Ellipsis(_) | Attribute(_) => ()
    }
  }
}

///|
/// LSP 3.17 `workspace/symbol`.
/// Bounded workspace discovery keeping at most 200 globally ranked results
/// across authorized workspace files only.
pub fn workspace_symbols(
  query : String,
  docs : Array[OpenDoc],
  backing_fs : @modsys.ModuleFs?,
  workspace_roots : Array[String],
  limits : @eval.EvalLimits,
) -> Array[LspWorkspaceSymbol] {
  let snapshot = build_workspace_snapshot(
    docs, backing_fs, workspace_roots, limits,
  )
  let lower_q = ascii_lower(query)
  let top : Array[ScoredWorkspaceSymbol] = []

  for f in snapshot.files {
    if !f.in_workspace {
      continue
    }
    let pkg_prefix = match f.unit.ast.package_clause {
      Some(pc) => {
        let pc_span = f.tokens
          .find_ident_after_kw(pc.span, Package, pc.name)
          .unwrap_or(pc.span)
        let pkg_ws : LspWorkspaceSymbol = {
          name: pc.name,
          kind: 4, // Package
          location: {
            uri: f.uri,
            range: f.unit.line_index.span_to_range(pc_span),
          },
          container_name: "",
        }
        match score_workspace_symbol(pkg_ws, pc.name, query, lower_q) {
          Some((rank, match_span)) =>
            insert_bounded_workspace_symbol(top, {
              rank,
              match_span,
              qualified_name: pc.name,
              sym: pkg_ws,
            })
          None => ()
        }
        pc.name
      }
      None => ""
    }
    collect_workspace_symbols_in_decls(
      f,
      pkg_prefix,
      f.unit.ast.decls,
      query,
      lower_q,
      top,
    )
  }

  top.map(fn(item) { item.sym })
}
