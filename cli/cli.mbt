///|
/// Maximum number of input files accepted in a single CLI invocation.
pub const MAX_CLI_FILES : Int32 = 256

///|
/// Structured IO error returned by `CliIo` host callbacks.
#derive(Eq, Debug)
pub(all) enum CliIoError {
  NotFound(String)
  TooLarge(Int32, Int32)
  InvalidUtf8(String, Int32)
  IoFailure(String)
}

///|
/// Pure target-agnostic IO interface for the CueSmith CLI.
///
/// `read_file` and `read_stdin` receive the caller's remaining byte budget so
/// host implementations can stop reading early before loading oversized inputs.
pub(all) struct CliIo {
  read_file : (String, Int32) -> Result[String, CliIoError]
  write_file_atomic : (String, String) -> Result[Unit, CliIoError]
  read_stdin : (Int32) -> Result[String, CliIoError]
  write_stdout : (String) -> Result[Unit, CliIoError]
  write_stderr : (String) -> Result[Unit, CliIoError]
}

///|
/// Pure target-agnostic byte-stream stdio interface for `cuesmith lsp`.
pub(all) struct LspStdio {
  read_chunk : (Int32) -> Result[Bytes, CliIoError]
  write_bytes : (Bytes) -> Result[Unit, CliIoError]
}

///|
#derive(Eq)
priv enum InputKind {
  Cue
  Json
  Yaml
}

///|
#derive(Eq)
priv enum OutputFormat {
  OutCue
  OutJson
  OutYaml
}

///|
#derive(Eq)
priv enum DiffReportFormat {
  DiffText
  DiffJson
  DiffSarif
  DiffMarkdown
}

///|
#derive(Eq)
priv enum GraphFormat {
  GraphMermaid
  GraphDot
  GraphJson
}

///|
priv struct InputSpec {
  kind : InputKind
  path : String
  is_stdin : Bool
  display : String
}

///|
priv struct PackageTarget {
  raw : String
  dir_part : String
  pkg_qual : String?
}

///|
priv struct ClassifiedInputs {
  pkg_target : PackageTarget?
  file_specs : Array[InputSpec]
}

///|
priv enum ModFailKind {
  DirectTargetIo(String)
  ModuleErrors(Array[@modsys.ModError], Int32)
}

///|
priv struct LoadedInput {
  spec : InputSpec
  content : String
}

///|
priv struct TaggedError {
  file : String
  err : @eval.CueError
}

///|
priv struct VetError {
  file : String
  path : Array[String]
  kind : String
  message : String
  span : @syntax.Span?
  text_line : String
}

///|
priv struct ByteBudget {
  mut remaining : Int64
  limit : Int64
}

///|
fn clamp_int64_to_int(v : Int64) -> Int32 {
  if v > 2147483647L {
    2147483647
  } else if v < -2147483648L {
    -2147483648
  } else {
    v.to_int()
  }
}

///|
fn ByteBudget::new(limit : Int32) -> ByteBudget {
  let lim = if limit < 0 { 0L } else { limit.to_int64() }
  { remaining: lim, limit: lim, }
}

///|
fn ByteBudget::remaining_int(self : ByteBudget) -> Int32 {
  if self.remaining <= 0L {
    0
  } else {
    clamp_int64_to_int(self.remaining)
  }
}

///|
fn utf8_char_len(ch : Char) -> Int64 {
  let code = ch.to_int()
  if code <= 0x7F {
    1L
  } else if code <= 0x7FF {
    2L
  } else if code <= 0xFFFF {
    3L
  } else {
    4L
  }
}

///|
fn utf8_byte_len(s : String) -> Int64 {
  let mut n = 0L
  for ch in s {
    n += utf8_char_len(ch)
  }
  n
}

///|
fn ByteBudget::consume_text(
  self : ByteBudget,
  text : String,
) -> Result[Unit, @eval.CueError] {
  let n = utf8_byte_len(text)
  if n > self.remaining {
    let used = self.limit - self.remaining
    let actual = if used > 2147483647L - n {
      2147483647
    } else {
      (used + n).to_int()
    }
    self.remaining = 0L
    Err(
      @eval.CueError::new(
        ResourceLimit,
        @eval.LimitError::SourceBytesExceeded(
          actual,
          clamp_int64_to_int(self.limit),
        ).message(),
      ),
    )
  } else {
    self.remaining -= n
    Ok(())
  }
}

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
fn is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn split_slash_segments(s : String) -> Array[String] {
  let out : Array[String] = []
  let buf = StringBuilder()
  for ch in s {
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
fn normalize_slashes(path : String) -> String {
  let buf = StringBuilder()
  for ch in path {
    if ch == '\\' {
      buf.write_char('/')
    } else {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn is_absolute_path(path : String) -> Bool {
  let chars = path.to_array()
  if chars.is_empty() {
    return false
  }
  if chars[0] == '/' || chars[0] == '\\' {
    return true
  }
  chars.length() >= 3 &&
  is_ascii_alpha(chars[0]) &&
  chars[1] == ':' &&
  (chars[2] == '/' || chars[2] == '\\')
}

///|
fn normalize_path(path : String, slash_only~ : Bool = false) -> String {
  let slash = if slash_only { path } else { normalize_slashes(path) }
  if slash.is_empty() {
    return "."
  }
  let chars = slash.to_array()
  let (prefix, rest_start) = if !slash_only &&
    chars.length() >= 2 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    (chars.length() == 2 || chars[2] == '/') {
    let p = StringBuilder()
    p.write_char(chars[0])
    p.write_string(":/")
    let start = if chars.length() >= 3 { 3 } else { 2 }
    (p.to_string(), start)
  } else if chars[0] == '/' {
    ("/", 1)
  } else {
    ("", 0)
  }
  let rest_buf = StringBuilder()
  for i in rest_start..<chars.length() {
    rest_buf.write_char(chars[i])
  }
  let raw_segs = split_slash_segments(rest_buf.to_string())
  let stack : Array[String] = []
  for seg in raw_segs {
    if seg.is_empty() || seg == "." {
      continue
    }
    if seg == ".." {
      if !stack.is_empty() && stack[stack.length() - 1] != ".." {
        let _ = stack.pop()
      } else if prefix.is_empty() {
        stack.push("..")
      }
    } else {
      stack.push(seg)
    }
  }
  if prefix.is_empty() {
    if stack.is_empty() {
      "."
    } else {
      stack.join("/")
    }
  } else if stack.is_empty() {
    prefix
  } else {
    let joined = stack.join("/")
    "\{prefix}\{joined}"
  }
}

///|
fn join_path(base : String, child : String) -> String {
  let nb = normalize_path(base)
  let nc = normalize_slashes(child)
  if nc.is_empty() || nc == "." {
    return nb
  }
  if nb == "." {
    normalize_path(nc)
  } else if nb.has_suffix("/") {
    normalize_path("\{nb}\{nc}")
  } else {
    normalize_path("\{nb}/\{nc}")
  }
}

///|
fn path_starts_with_dotdot(norm_path : String) -> Bool {
  norm_path == ".." || norm_path.has_prefix("../")
}

///|
fn resolve_against_cwd(cwd : String, dir_part : String) -> String {
  if is_absolute_path(dir_part) {
    normalize_path(dir_part)
  } else {
    join_path(cwd, dir_part)
  }
}

///|
fn format_fs_error(target : String, err : @modsys.FsError) -> String {
  match err {
    NotFound(msg) => "\{target}: file not found: \{msg}"
    TooLarge(actual, limit) =>
      "\{target}: " +
      @eval.LimitError::SourceBytesExceeded(actual, limit).message()
    InvalidUtf8(msg) => "\{target}: invalid UTF-8: \{msg}"
    SymlinkRejected(msg) => "\{target}: symlink rejected: \{msg}"
    PathEscape(msg) => "\{target}: path escape: \{msg}"
    IoFailure(msg) => "\{target}: IO error: \{msg}"
  }
}

///|
fn mod_error_kind_name(kind : @modsys.ModErrorKind) -> String {
  match kind {
    IoError => "IoError"
    ParseError => "SyntaxError"
    ResourceLimit => "ResourceLimit"
    PackageNotFound => "UndefinedRef"
    ImportCycle => "CycleError"
    InvalidPath => "InvalidPath"
    PathEscape => "PathEscape"
    SymlinkRejected => "SymlinkRejected"
    InvalidManifest => "InvalidManifest"
    AmbiguousPackage => "AmbiguousPackage"
    EmptyPackage => "EmptyPackage"
    PackageMismatch => "PackageMismatch"
    InvalidImport => "InvalidImport"
    EvalError => "InvalidOp"
  }
}

///|
fn vet_error_from_mod(err : @modsys.ModError) -> VetError {
  {
    file: err.path,
    path: [],
    kind: mod_error_kind_name(err.kind),
    message: err.message,
    span: err.span,
    text_line: err.format(),
  }
}

///|
fn write_mod_errors_stderr(io : CliIo, errs : Array[@modsys.ModError]) -> Bool {
  let mut ok = true
  for err in errs {
    if !write_stderr_line(io, err.format()) {
      ok = false
    }
  }
  ok
}

///|
fn mod_errors_exit_code(errs : Array[@modsys.ModError]) -> Int32 {
  for err in errs {
    match err.kind {
      IoError | SymlinkRejected => return 2
      // Host/CLI argument or ModuleFs path escapes (`span is None`) exit 2,
      // while in-source CUE language errors such as `@embed(file="../...")` or
      // `import "../..."` (`span is Some(_)`) exit 1 matching `cue v0.12.1`.
      PathEscape => if err.span is None { return 2 }
      _ => ()
    }
  }
  1
}

///|
fn remaining_mod_limits(
  limits : @eval.EvalLimits,
  budget : ByteBudget,
) -> @modsys.ModLimits {
  {
    ..@modsys.ModLimits::default(),
    eval_limits: { ..limits, max_source_bytes: budget.remaining_int(), },
  }
}

///|
fn strip_known_prefix(raw : String) -> (InputKind?, String) {
  if raw.has_prefix("cue:") {
    (Some(Cue), raw.clamped_view(start=4).to_owned())
  } else if raw.has_prefix("json:") {
    (Some(Json), raw.clamped_view(start=5).to_owned())
  } else if raw.has_prefix("yaml:") {
    (Some(Yaml), raw.clamped_view(start=5).to_owned())
  } else {
    (None, raw)
  }
}

///|
fn classify_input(raw : String) -> Result[InputSpec, String] {
  if has_nul_byte(raw) {
    return Err("invalid path containing NUL byte")
  }
  let (prefix_kind, path) = strip_known_prefix(raw)
  if path.is_empty() {
    return Err("empty file path in argument '\{raw}'")
  }
  match prefix_kind {
    Some(kind) => {
      let is_stdin = path == "-"
      let display = if is_stdin { raw } else { path }
      Ok({ kind, path, is_stdin, display, })
    }
    None =>
      if path == "-" {
        Ok({ kind: Cue, path: "-", is_stdin: true, display: "<stdin>", })
      } else {
        let lower = ascii_lower(path)
        if lower.has_suffix(".cue") {
          Ok({ kind: Cue, path, is_stdin: false, display: path, })
        } else if lower.has_suffix(".json") {
          Ok({ kind: Json, path, is_stdin: false, display: path, })
        } else if lower.has_suffix(".yaml") || lower.has_suffix(".yml") {
          Ok({ kind: Yaml, path, is_stdin: false, display: path, })
        } else {
          Err("unsupported file extension for '\{raw}'")
        }
      }
  }
}

///|
fn write_stderr_line(io : CliIo, line : String) -> Bool {
  match (io.write_stderr)(line + "\n") {
    Ok(_) => true
    Err(_) => false
  }
}

///|
fn exit_with_stderr(io : CliIo, line : String, code : Int32) -> Int32 {
  if write_stderr_line(io, line) {
    code
  } else {
    2
  }
}

///|
fn write_stdout_checked(io : CliIo, text : String) -> Int32 {
  match (io.write_stdout)(text) {
    Ok(_) => 0
    Err(err) => {
      let _ = write_stderr_line(io, format_io_error("stdout", err))
      2
    }
  }
}

///|
fn format_io_error(target : String, err : CliIoError) -> String {
  match err {
    NotFound(msg) => "\{target}: file not found: \{msg}"
    TooLarge(actual, limit) =>
      "\{target}: " +
      @eval.LimitError::SourceBytesExceeded(actual, limit).message()
    InvalidUtf8(msg, _) => "\{target}: invalid UTF-8: \{msg}"
    IoFailure(msg) => "\{target}: IO error: \{msg}"
  }
}

///|
fn io_error_exit_code(err : CliIoError) -> Int32 {
  match err {
    TooLarge(_, _) | InvalidUtf8(_, _) => 1
    NotFound(_) | IoFailure(_) => 2
  }
}

///|
fn vet_error_from_tagged(te : TaggedError) -> VetError {
  {
    file: te.file,
    path: te.err.path,
    kind: error_kind_name(te.err.kind),
    message: te.err.message,
    span: te.err.span,
    text_line: format_tagged_error(te),
  }
}

///|
fn vet_error_from_io(file : String, err : CliIoError) -> VetError {
  let (kind, message) = match err {
    TooLarge(actual, limit) =>
      (
        "ResourceLimit",
        @eval.LimitError::SourceBytesExceeded(actual, limit).message(),
      )
    InvalidUtf8(msg, _) => ("SyntaxError", "invalid UTF-8: \{msg}")
    NotFound(msg) => ("IoError", "file not found: \{msg}")
    IoFailure(msg) => ("IoError", "IO error: \{msg}")
  }
  {
    file,
    path: [],
    kind,
    message,
    span: None,
    text_line: format_io_error(file, err),
  }
}

///|
fn read_input_with_budget(
  spec : InputSpec,
  io : CliIo,
  budget : ByteBudget,
) -> Result[LoadedInput, (Int32, CliIoError)] {
  let rem = budget.remaining_int()
  let raw_res = if spec.is_stdin {
    (io.read_stdin)(rem)
  } else {
    (io.read_file)(spec.path, rem)
  }
  match raw_res {
    Err(io_err) => {
      match io_err {
        TooLarge(_, _) => budget.remaining = 0L
        InvalidUtf8(_, bytes_read) => {
          let consumed = if bytes_read > 0 { bytes_read.to_int64() } else { 0L }
          if consumed >= budget.remaining {
            budget.remaining = 0L
          } else {
            budget.remaining -= consumed
          }
        }
        _ => ()
      }
      Err((io_error_exit_code(io_err), io_err))
    }
    Ok(content) => {
      let bytes = utf8_byte_len(content)
      if bytes > budget.remaining {
        let used = budget.limit - budget.remaining
        let actual = if used > 2147483647L - bytes {
          2147483647
        } else {
          (used + bytes).to_int()
        }
        budget.remaining = 0L
        Err((1, TooLarge(actual, clamp_int64_to_int(budget.limit))))
      } else {
        budget.remaining -= bytes
        Ok({ spec, content, })
      }
    }
  }
}

///|
fn error_kind_name(kind : @eval.CueErrorKind) -> String {
  match kind {
    SyntaxError => "SyntaxError"
    TypeConflict => "TypeConflict"
    ValueConflict => "ValueConflict"
    BoundsConflict => "BoundsConflict"
    RegexConflict => "RegexConflict"
    FieldNotAllowed => "FieldNotAllowed"
    MissingRequired => "MissingRequired"
    Incomplete => "Incomplete"
    AmbiguousDefault => "AmbiguousDefault"
    CycleError => "CycleError"
    UndefinedRef => "UndefinedRef"
    InvalidOp => "InvalidOp"
    ResourceLimit => "ResourceLimit"
    InvalidArg => "InvalidArg"
  }
}

///|
fn format_tagged_error(te : TaggedError) -> String {
  let body = te.err.format()
  if te.file.is_empty() {
    body
  } else {
    "\{te.file}: \{body}"
  }
}

///|
fn write_cue_errors_stderr(io : CliIo, errs : Array[TaggedError]) -> Bool {
  let mut ok = true
  for te in errs {
    if !write_stderr_line(io, format_tagged_error(te)) {
      ok = false
    }
  }
  ok
}

///|
fn write_vet_errors_stderr(io : CliIo, errs : Array[VetError]) -> Bool {
  let mut ok = true
  for ve in errs {
    if !write_stderr_line(io, ve.text_line) {
      ok = false
    }
  }
  ok
}

///|
fn hex_digit_lower(n : Int32) -> Char {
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
priv struct CliBoundedWriter {
  buf : StringBuilder
  max_bytes : Int64
  mut used_bytes : Int64
  mut exceeded : Bool
}

///|
fn CliBoundedWriter::new(max_output_bytes : Int32) -> CliBoundedWriter {
  let max_bytes = max_output_bytes.to_int64()
  { buf: StringBuilder(), max_bytes, used_bytes: 0L, exceeded: max_bytes < 0L, }
}

///|
fn CliBoundedWriter::write_char(self : CliBoundedWriter, ch : Char) -> Unit {
  if self.exceeded {
    return
  }
  self.used_bytes += utf8_char_len(ch)
  if self.used_bytes > self.max_bytes {
    self.exceeded = true
    return
  }
  self.buf.write_char(ch)
}

///|
fn CliBoundedWriter::write_string(self : CliBoundedWriter, s : String) -> Unit {
  if self.exceeded {
    return
  }
  for ch in s {
    self.used_bytes += utf8_char_len(ch)
    if self.used_bytes > self.max_bytes {
      self.exceeded = true
      return
    }
  }
  self.buf.write_string(s)
}

///|
fn CliBoundedWriter::finish(
  self : CliBoundedWriter,
  limit_bytes : Int32,
) -> Result[String, @eval.LimitError] {
  if self.exceeded {
    let reported = if self.used_bytes > 2_147_483_647L {
      2_147_483_647
    } else {
      self.used_bytes.to_int()
    }
    Err(@eval.LimitError::OutputBytesExceeded(reported, limit_bytes))
  } else {
    Ok(self.buf.to_string())
  }
}

///|
fn emit_bounded_limit_err(io : CliIo, limit_err : @eval.LimitError) -> Int32 {
  let err = @eval.CueError::new(ResourceLimit, limit_err.message())
  exit_with_stderr(io, err.format(), 1)
}

///|
fn exit_limit_delta(
  io : CliIo,
  used_bytes : Int64,
  add_bytes : Int64,
  limit_bytes : Int32,
) -> Int32 {
  let reported = if add_bytes <= 2_147_483_647L - used_bytes {
    (used_bytes + add_bytes).to_int()
  } else {
    2_147_483_647
  }
  emit_bounded_limit_err(
    io,
    @eval.LimitError::OutputBytesExceeded(reported, limit_bytes),
  )
}

///|
fn write_json_escaped(w : CliBoundedWriter, s : String) -> Unit {
  if w.exceeded {
    return
  }
  w.write_char('"')
  for ch in s {
    if w.exceeded {
      return
    }
    match ch {
      '"' => w.write_string("\\\"")
      '\\' => w.write_string("\\\\")
      '\u{08}' => w.write_string("\\b")
      '\u{0c}' => w.write_string("\\f")
      '\n' => w.write_string("\\n")
      '\r' => w.write_string("\\r")
      '\t' => w.write_string("\\t")
      _ => {
        let code = ch.to_int()
        if code < 0x20 {
          w.write_string("\\u00")
          w.write_char(hex_digit_lower(code >> 4))
          w.write_char(hex_digit_lower(code))
        } else {
          w.write_char(ch)
        }
      }
    }
  }
  w.write_char('"')
}

///|
fn format_vet_json_bounded(
  errs : Array[VetError],
  max_output_bytes : Int32,
) -> Result[String, @eval.LimitError] {
  let w = CliBoundedWriter::new(max_output_bytes)
  w.write_string("{\"ok\":")
  w.write_string(if errs.is_empty() { "true" } else { "false" })
  w.write_string(",\"errors\":[")
  for i, ve in errs {
    if w.exceeded {
      break
    }
    if i > 0 {
      w.write_char(',')
    }
    w.write_string("{\"file\":")
    write_json_escaped(w, ve.file)
    w.write_string(",\"path\":[")
    for j, seg in ve.path {
      if w.exceeded {
        break
      }
      if j > 0 {
        w.write_char(',')
      }
      write_json_escaped(w, seg)
    }
    w.write_string("],\"kind\":")
    write_json_escaped(w, ve.kind)
    w.write_string(",\"message\":")
    write_json_escaped(w, ve.message)
    match ve.span {
      Some(sp) => {
        w.write_string(",\"line\":")
        w.write_string(sp.start.line.to_string())
        w.write_string(",\"column\":")
        w.write_string(sp.start.column.to_string())
      }
      None => ()
    }
    w.write_char('}')
  }
  w.write_string("]}\n")
  w.finish(max_output_bytes)
}

///|
fn parse_nonneg_int(s : String) -> Int32? {
  if s.is_empty() {
    return None
  }
  let mut acc = 0
  for ch in s {
    if ch < '0' || ch > '9' {
      return None
    }
    let digit = ch.to_int() - 48
    if acc > (2147483647 - digit) / 10 {
      return None
    }
    acc = acc * 10 + digit
  }
  Some(acc)
}

///|
fn parse_output_format(s : String) -> OutputFormat? {
  match s {
    "cue" => Some(OutCue)
    "json" => Some(OutJson)
    "yaml" => Some(OutYaml)
    _ => None
  }
}

///|
fn parse_diff_report_format(s : String) -> DiffReportFormat? {
  match s {
    "text" => Some(DiffText)
    "json" => Some(DiffJson)
    "sarif" => Some(DiffSarif)
    "markdown" => Some(DiffMarkdown)
    _ => None
  }
}

///|
fn parse_graph_format(s : String) -> GraphFormat? {
  match s {
    "mermaid" => Some(GraphMermaid)
    "dot" => Some(GraphDot)
    "json" => Some(GraphJson)
    _ => None
  }
}

///|
fn parse_diff_schema_format(s : String) -> @compat.SchemaFormat? {
  match s {
    "auto" => Some(Auto)
    "cue" => Some(Cue)
    "json-schema" => Some(JsonSchema)
    "openapi" => Some(OpenApi)
    _ => None
  }
}

///|
fn parse_tag_arg(raw : String) -> Result[(String, String?), String] {
  let (k, v_opt) = split_flag_eq(raw)
  if k.is_empty() {
    Err("invalid tag '\{raw}': empty tag key")
  } else {
    Ok((k, v_opt))
  }
}

///|
fn split_flag_eq(arg : String) -> (String, String?) {
  let chars = arg.to_array()
  for i, ch in chars {
    if ch == '=' {
      let left = StringBuilder()
      for j in 0..<i {
        left.write_char(chars[j])
      }
      let right = StringBuilder()
      for j in (i + 1)..<chars.length() {
        right.write_char(chars[j])
      }
      return (left.to_string(), Some(right.to_string()))
    }
  }
  (arg, None)
}

///|
fn main_help_text() -> String {
  let help =
    #|Usage: cuesmith <command> [flags] [files|dir...]
    #|
    #|Commands:
    #|  eval           Evaluate CUE files, packages, or stdin
    #|  vet            Validate CUE, JSON, or YAML inputs against schemas
    #|  export         Export unified CUE/JSON/YAML data or packages as JSON, YAML, or CUE
    #|  def            Print evaluated CUE definitions and constraints
    #|  fmt            Format CUE source files or stdin
    #|  trim           Remove redundant concrete fields from CUE files or packages
    #|  import-schema  Import a JSON Schema document into a CUE definition
    #|  export-schema  Export CUE definitions or packages as JSON Schema Draft 2020-12
    #|  diff-schema    Compare two schemas (CUE, JSON Schema, OpenAPI) for compatibility
    #|  graph          Render package dependency graph as Mermaid, DOT, or JSON
    #|  lsp            Run the CUE Language Server over stdio
    #|  version        Print version information
    #|  help           Show help information
    #|
  help
}

///|
fn subcommand_help_text_opt(subcmd : String) -> String? {
  match subcmd {
    "eval" =>
      Some(
        (
          #|Usage: cuesmith eval [-c|--concrete] [-e|--expression EXPR] [-t|--inject TAG] [--out cue|json|yaml] [--indent N] [files|dir...]
          #|
        ),
      )
    "vet" =>
      Some(
        (
          #|Usage: cuesmith vet [-d|--schema EXPR] [--schema-format auto|cue|json-schema|openapi] [--schema-resource URI=PATH] [--schema-resource-map FILE.json] [--content-assertion] [--format-assertion] [-t|--inject TAG] [--json] [files|dir...]
          #|
        ),
      )
    "export" =>
      Some(
        (
          #|Usage: cuesmith export [-e|--expression EXPR] [-t|--inject TAG] [--out json|yaml|cue] [--indent N] [files|dir...]
          #|
        ),
      )
    "def" =>
      Some(
        (
          #|Usage: cuesmith def [-e|--expression EXPR] [-t|--inject TAG] [files|dir...]
          #|
        ),
      )
    "fmt" =>
      Some(
        (
          #|Usage: cuesmith fmt [--check] [-w|--write] [files...]
          #|
        ),
      )
    "trim" =>
      Some(
        (
          #|Usage: cuesmith trim [--diff] [--check] [-w|--write] [files|dir...]
          #|
        ),
      )
    "import-schema" =>
      Some(
        (
          #|Usage: cuesmith import-schema [-d|--def NAME] [-o|--out FILE] [--schema-resource URI=PATH] [--schema-resource-map FILE.json] <SCHEMA.json | ->
          #|
        ),
      )
    "export-schema" =>
      Some(
        (
          #|Usage: cuesmith export-schema [-d|--def NAME] [--indent N] [-o|--out FILE] <FILES|DIR...>
          #|
        ),
      )
    "diff-schema" =>
      Some(
        (
          #|Usage: cuesmith diff-schema [-d|--def NAME] [--format text|json|sarif|markdown] [--old-format auto|cue|json-schema|openapi] [--new-format auto|cue|json-schema|openapi] [--fail-on-breaking] [--indent N] [-o|--out FILE] <OLD> <NEW>
          #|
        ),
      )
    "graph" =>
      Some(
        (
          #|Usage: cuesmith graph [--format mermaid|dot|json] [--include-stdlib] [--indent N] [-o|--out FILE] <DIR[:PKG]>
          #|
        ),
      )
    "lsp" =>
      Some(
        (
          #|Usage: cuesmith lsp
          #|
        ),
      )
    "version" =>
      Some(
        (
          #|Usage: cuesmith version
          #|
        ),
      )
    "help" =>
      Some(
        (
          #|Usage: cuesmith help [command]
          #|
        ),
      )
    _ => None
  }
}

///|
fn subcommand_help_text(subcmd : String) -> String {
  subcommand_help_text_opt(subcmd).unwrap_or(main_help_text())
}

///|
fn expr_to_file(expr : @syntax.Expr) -> @syntax.File {
  match expr {
    @syntax.Expr::Struct(decls, span) =>
      { pre_package_attrs: [], package_clause: None, imports: [], decls, span, }
    _ => {
      let span = expr.span()
      {
        pre_package_attrs: [],
        package_clause: None,
        imports: [],
        decls: [@syntax.Decl::Embed(expr, [], span)],
        span,
      }
    }
  }
}

///|
fn has_explicit_rel_dir_prefix(dir_part : String) -> Bool {
  dir_part == "." ||
  dir_part == "./" ||
  dir_part == ".\\" ||
  dir_part.has_prefix("./") ||
  dir_part.has_prefix("../") ||
  dir_part.has_prefix(".\\") ||
  dir_part.has_prefix("..\\")
}

///|
fn parse_package_arg_opt(
  raw : String,
  fs : @modsys.ModuleFs?,
  cwd : String,
) -> Result[PackageTarget?, (Int32, String)] {
  let mfs = match fs {
    Some(f) => f
    None => return Ok(None)
  }
  if raw.is_empty() || has_nul_byte(raw) {
    return Ok(None)
  }
  let (prefix_kind, _) = strip_known_prefix(raw)
  if prefix_kind is Some(_) || raw == "-" {
    return Ok(None)
  }
  let lower = ascii_lower(raw)
  if lower.has_suffix(".cue") ||
    lower.has_suffix(".json") ||
    lower.has_suffix(".yaml") ||
    lower.has_suffix(".yml") {
    return Ok(None)
  }
  let (dir_part, pkg_qual) = match @modsys.parse_package_target(raw) {
    Ok(pair) => pair
    Err(err) => return Err((2, err.format()))
  }
  if has_explicit_rel_dir_prefix(dir_part) || pkg_qual is Some(_) {
    return Ok(Some({ raw, dir_part, pkg_qual, }))
  }
  if has_nul_byte(cwd) {
    return Err((2, "cwd contains NUL byte"))
  }
  let resolved = resolve_against_cwd(cwd, dir_part)
  match (mfs.path_kind)(resolved) {
    Ok(Dir) | Ok(SymlinkOrSpecial) => Ok(Some({ raw, dir_part, pkg_qual, }))
    Ok(File) | Ok(Missing) => Ok(None)
    Err(fs_err) => Err((2, format_fs_error(raw, fs_err)))
  }
}

///|
fn validate_and_classify_cli_inputs(
  raw_files : Array[String],
  allow_non_cue : Bool,
  cmd_name : String,
  fs : @modsys.ModuleFs?,
  cwd : String,
) -> Result[ClassifiedInputs, (Int32, String)] {
  if raw_files.length() > MAX_CLI_FILES {
    return Err(
      (
        1,
        "input file count (\{raw_files.length()}) exceeds limit (\{MAX_CLI_FILES})",
      ),
    )
  }
  let specs : Array[InputSpec] = []
  let mut pkg_target : PackageTarget? = None
  let mut seen_stdin = false
  for raw in raw_files {
    match parse_package_arg_opt(raw, fs, cwd) {
      Err((code, msg)) => return Err((code, msg))
      Ok(Some(pkg)) => {
        if pkg_target is Some(_) {
          return Err(
            (2, "at most one package directory target can be specified"),
          )
        }
        pkg_target = Some(pkg)
        continue
      }
      Ok(None) => ()
    }
    let spec = match classify_input(raw) {
      Ok(s) => s
      Err(msg) => return Err((2, msg))
    }
    if spec.is_stdin {
      if seen_stdin {
        return Err((2, "stdin cannot be specified more than once"))
      }
      seen_stdin = true
    }
    if !allow_non_cue && spec.kind != Cue {
      return Err((2, "\{cmd_name} only accepts CUE inputs, got '\{raw}'"))
    }
    specs.push(spec)
  }
  if pkg_target is Some(_) {
    for spec in specs {
      if spec.kind == Cue {
        return Err(
          (
            2,
            "cannot mix a package directory target with CUE file or stdin input '\{spec.display}'",
          ),
        )
      }
    }
  }
  Ok({ pkg_target, file_specs: specs, })
}

///|
fn check_target_dir_ready(
  mfs : @modsys.ModuleFs,
  target : PackageTarget,
  cwd : String,
) -> Result[Unit, String] {
  if has_nul_byte(cwd) {
    return Err("cwd contains NUL byte")
  }
  let norm_cwd = normalize_path(cwd)
  if path_starts_with_dotdot(norm_cwd) {
    return Err("cwd '\{cwd}' escapes working directory")
  }
  let resolved_dir = resolve_against_cwd(norm_cwd, target.dir_part)
  if path_starts_with_dotdot(resolved_dir) {
    return Err(
      format_io_error(
        target.raw,
        NotFound(
          "package directory '\{target.dir_part}' escapes working directory",
        ),
      ),
    )
  }
  match (mfs.path_kind)(resolved_dir) {
    Ok(Dir) => Ok(())
    Ok(Missing) =>
      Err(
        format_io_error(
          target.raw,
          NotFound("package directory '\{resolved_dir}' does not exist"),
        ),
      )
    Ok(File) =>
      Err(
        format_io_error(
          target.raw,
          IoFailure(
            "target path '\{resolved_dir}' is a file, expected directory",
          ),
        ),
      )
    Ok(SymlinkOrSpecial) =>
      Err(
        format_io_error(
          target.raw,
          IoFailure("symlink or special file rejected at '\{resolved_dir}'"),
        ),
      )
    Err(fs_err) => Err(format_fs_error(target.raw, fs_err))
  }
}

///|
fn resolve_cli_package(
  mfs : @modsys.ModuleFs,
  target : PackageTarget,
  cwd : String,
  mod_limits : @modsys.ModLimits,
  tags~ : Map[String, String?] = Map([]),
  read_bytes? : (String, Int32) -> Result[Bytes, @modsys.FsError],
) -> Result[@modsys.ResolvedPackageGraph, ModFailKind] {
  match check_target_dir_ready(mfs, target, cwd) {
    Err(msg) => return Err(DirectTargetIo(msg))
    Ok(_) => ()
  }
  match
    @modsys.resolve_package_with_embed(
      mfs,
      target.dir_part,
      pkg_name?=target.pkg_qual,
      cwd~,
      limits=mod_limits,
      tags~,
      read_bytes?,
    ) {
    Ok(graph) => Ok(graph)
    Err(errs) => Err(ModuleErrors(errs, mod_errors_exit_code(errs)))
  }
}

///|
fn load_all_inputs(
  specs : Array[InputSpec],
  io : CliIo,
  budget : ByteBudget,
) -> Result[Array[LoadedInput], (Int32, String, CliIoError)] {
  let loaded : Array[LoadedInput] = []
  for spec in specs {
    match read_input_with_budget(spec, io, budget) {
      Ok(item) => loaded.push(item)
      Err((code, io_err)) => return Err((code, spec.display, io_err))
    }
  }
  Ok(loaded)
}

///|
/// Compare the explicitly named CUE *source files* in package order. CUE v0.12.1
/// loader normalizes the full filenames, then compares path depth before
/// lexicographic UTF-8 bytes (including the host's pathname separator).
fn explicit_cue_order_key(spec : InputSpec, cwd : String) -> (Int32, String) {
  // CUE's stdin filename is "-" rather than an absolute filesystem path.
  if spec.is_stdin {
    return (-1, "-")
  }
  let cs = cwd.to_array()
  let drive_cwd = cs.length() >= 2 && is_ascii_alpha(cs[0]) && cs[1] == ':'
  let windows = drive_cwd || cwd.has_prefix("\\\\")
  let path = if windows {
    let raw = normalize_slashes(spec.path)
    let norm = if drive_cwd && raw.has_prefix("/") && !raw.has_prefix("//") {
      normalize_path("\{cs[0]}:\{raw}")
    } else {
      resolve_against_cwd(cwd, raw)
    }
    // Existing CLI path resolution uses '/' internally. Restore Windows
    // separators *before* lexical comparison to preserve their byte value.
    let restored = StringBuilder()
    if raw.has_prefix("//") ||
      (!is_absolute_path(raw) && cwd.has_prefix("\\\\")) {
      restored.write_char('\\')
    }
    for ch in norm {
      restored.write_char(if ch == '/' { '\\' } else { ch })
    }
    restored.to_string()
  } else {
    // On POSIX, a backslash in a filename is a literal character.
    let full_path = if spec.path.has_prefix("/") {
      spec.path
    } else {
      "\{cwd}/\{spec.path}"
    }
    normalize_path(full_path, slash_only=true)
  }
  let separator = if windows { '\\' } else { '/' }
  let mut depth = 0
  for ch in path {
    if ch == separator {
      depth += 1
    }
  }
  (depth, path)
}

///|
/// Read inputs and charge byte budgets in original argv order. Reorder only
/// CUE slots of the already-loaded package inputs; data docs retain their
/// exact positions and relative order. SDK file-array entry points do not
/// call this CLI-only helper.
fn order_explicit_cue_inputs(loaded : Array[LoadedInput], cwd : String) -> Unit {
  let order : Array[(Int32, String, Int32, LoadedInput)] = []
  let slots : Array[Int32] = []
  for i, item in loaded {
    if item.spec.kind == Cue {
      let (depth, key) = explicit_cue_order_key(item.spec, cwd)
      order.push((depth, key, i, item))
      slots.push(i)
    }
  }
  order.sort_by(fn(a, b) {
    if a.0 != b.0 {
      a.0.compare(b.0)
    } else {
      let c = @eval.compare_cue_string(a.1, b.1)
      if c != 0 {
        c
      } else {
        a.2.compare(b.2)
      }
    }
  })
  for i, slot in slots {
    loaded[slot] = order[i].3
  }
}

///|
fn parse_cue_loaded(item : LoadedInput) -> Result[@syntax.File, TaggedError] {
  match @syntax.parse_file(item.content) {
    Ok(file) => Ok(file)
    Err(err) =>
      Err({
        file: item.spec.display,
        err: @eval.CueError::new(SyntaxError, err.message(), span=err.span()),
      })
  }
}

///|
fn parse_data_docs_loaded(
  item : LoadedInput,
  eval_budget : @eval.EvalBudget,
) -> Result[Array[@syntax.Expr], Array[TaggedError]] {
  let res : Result[Array[@syntax.Expr], Array[@eval.CueError]] = match
    item.spec.kind {
    Json =>
      match @codec.validate_strict_json_with_budget(item.content, eval_budget) {
        Ok(expr) => Ok([expr])
        Err(errs) => Err(errs)
      }
    Yaml =>
      @codec.parse_yaml_stream_exprs_with_budget(item.content, eval_budget)
    Cue =>
      Err([@eval.CueError::new(InvalidOp, "expected JSON or YAML data input")])
  }
  match res {
    Ok(exprs) => Ok(exprs)
    Err(errs) => {
      let tagged : Array[TaggedError] = []
      for e in errs {
        tagged.push({ file: item.spec.display, err: e, })
      }
      Err(tagged)
    }
  }
}

///|
fn collect_data_parse_errors(
  data_loaded : Array[LoadedInput],
  eval_budget : @eval.EvalBudget,
  all_errs : Array[VetError],
) -> Unit {
  for item in data_loaded {
    match parse_data_docs_loaded(item, eval_budget) {
      Ok(_) => ()
      Err(tes) =>
        for te in tes {
          all_errs.push(vet_error_from_tagged(te))
        }
    }
  }
}

///|
/// Whole-file serialization must keep lexical binding sites and constraints.
/// An evaluated Value is not a document IR: it deliberately forgets, for
/// example, whether a label was an identifier, a quoted label, or embedded.
priv struct DefinitionDocument {
  files : Array[@syntax.File]
  deps : Array[@eval.PackageUnit]
  tags : Map[String, String?]
}

///|
priv enum DefBinding {
  Local(String)
  Imported(String)
}

///|
priv struct DefScope {
  parent : DefScope?
  ghosts : Map[String, DefGhost]
  ghost_order : Array[DefGhost]
  bindings : Map[String, DefBinding]
}

///|
fn DefScope::child(self : DefScope) -> DefScope {
  { parent: Some(self), ghosts: Map([]), ghost_order: [], bindings: Map([]), }
}

///|
fn DefScope::lookup(self : DefScope, name : String) -> DefBinding? {
  let mut cur = Some(self)
  while cur is Some(s) {
    if s.bindings.get(name) is Some(b) {
      return Some(b)
    }
    cur = s.parent
  }
  None
}

///|
/// Bare builtin calls ignore an import alias in the current evaluator but
/// still respect lexical fields, lets, aliases and comprehension variables.
fn DefScope::has_lexical_binding(self : DefScope, name : String) -> Bool {
  let mut cur = Some(self)
  while cur is Some(s) {
    if s.bindings.get(name) is Some(Local(_)) {
      return true
    }
    cur = s.parent
  }
  false
}

///|
priv suberror DefFailure {
  DefFailure(@eval.CueError)
}

///|
priv struct DefLinker {
  budget : @eval.EvalBudget
  reserved : Map[String, Bool]
  references : Map[String, Bool]
  names : Map[String, String]
  tags : Map[String, String?]
  import_live : Map[String, Map[String, Bool]]
  live_symbols : Map[String, String]
  live_used : Map[String, Bool]
  frozen_used : Map[String, Bool]
  ghost_names : Map[String, String]
  private_used : Map[String, Bool]
  mut raw_zone : Bool
  mut materializing : Bool
  mut owner : String
  mut foreign : Bool
  mut collecting : Bool
  suffixes : Map[String, Int32]
  mut serial : Int32
}

///|
priv struct DefGhost {
  name : String
  target : @syntax.Expr
  terms : Array[@syntax.Expr]
  mut used : Bool
  mut emitted : Bool
}

///|
fn DefLinker::ghost_field_name(
  self : DefLinker,
  k : @syntax.IdentKind,
  n : String,
) -> String {
  let key = self.owner + ":" + def_field_key(k, n)
  match self.ghost_names.get(key) {
    Some(name) => name
    None => {
      let name = self.fresh("cueDocOwner")
      self.ghost_names[key] = name
      name
    }
  }
}

///|
fn DefScope::ghost_binding(self : DefScope, key : String) -> DefGhost? {
  let mut pos = Some(self)
  while pos is Some(s) {
    if s.ghosts.get(key) is Some(g) {
      return Some(g)
    }
    if s.bindings.contains(key) {
      return None
    }
    pos = s.parent
  }
  None
}

///|
fn DefLinker::ghost_register(
  self : DefLinker,
  s : DefScope,
  n : String,
  k : @syntax.IdentKind,
  e : @syntax.Expr,
  p : @syntax.Span,
) -> Unit {
  if !self.foreign || self.raw_zone {
    return
  }
  let key = if k == Regular { n } else { def_field_key(k, n) }
  match s.ghosts.get(key) {
    Some(g) => g.terms.push(e)
    None => {
      let g : DefGhost = {
        name: self.fresh("cueDocScope"),
        target: Ident(n, k, p),
        terms: [e],
        used: false,
        emitted: false,
      }
      s.ghosts[key] = g
      s.ghost_order.push(g)
    }
  }
}

///|
fn DefLinker::ghost_root(
  self : DefLinker,
  e : @syntax.Expr,
  s : DefScope,
) -> @syntax.Expr raise DefFailure {
  self.enter()
  defer self.budget.leave_depth()
  match e {
    Ident(n, k, p) => {
      let key = if k == Regular { n } else { def_field_key(k, n) }
      match s.ghost_binding(key) {
        Some(g) => {
          g.used = true
          Ident(g.name, Regular, p)
        }
        None => self.expr(e, s)
      }
    }
    Selector(x, Ident(n, Hidden | HiddenDef as k), p) =>
      Selector(self.ghost_root(x, s), Ident(self.ghost_field_name(k, n), k), p)
    Selector(x, l, p) => Selector(self.ghost_root(x, s), l, p)
    Index(x, i, p) => Index(self.ghost_root(x, s), self.expr(i, s), p)
    Paren(x, p) => Paren(self.ghost_root(x, s), p)
    Binary(And | Or as op, l, r, p) =>
      Binary(op, self.ghost_root(l, s), self.ghost_root(r, s), p)
    _ => {
      let old = self.raw_zone
      self.raw_zone = true
      defer {
        self.raw_zone = old
      }
      self.expr(e, s)
    }
  }
}

///|
fn DefLinker::public_input(
  self : DefLinker,
  anchor : @syntax.Expr,
  term : @syntax.Expr,
) -> @syntax.Expr raise DefFailure {
  self.enter()
  defer self.budget.leave_depth()
  let p = anchor.span()
  match term {
    Paren(t, _) | Alias(_, t, _) | Unary(Default, t, _) =>
      self.public_input(anchor, t)
    Binary(And | Or, l, r, _) =>
      if l is Struct(_, _) ||
        l is List(_, _, _, _) ||
        l is Unary(Default, _, _) ||
        l is Paren(_, _) {
        self.public_input(anchor, l)
      } else {
        self.public_input(anchor, r)
      }
    Struct(ds, _) => {
      // An owner-local slot belongs to the companion, never to the caller.
      // Copy only public members from the external value, including unknown
      // members of open structs; recurse into declared structured members.
      let key = self.fresh("cueDocKey")
      let val = self.fresh("cueDocItem")
      let k = @syntax.Expr::Ident(key, Regular, p)
      let v = @syntax.Expr::Ident(val, Regular, p)
      let clauses : Array[@syntax.Clause] = [For(Some(key), val, anchor, p)]
      let bodies : Array[@syntax.Decl] = []
      let matched : Array[@syntax.Decl] = []
      let mut fallback : @syntax.Expr? = None
      let seen : Map[String, Bool] = Map([])
      for d in ds {
        if d is Field(ls, e, _, _) && !ls.is_empty() {
          let label = match ls[0].label {
            Ident(n, Regular, _) | StringLit(n, _) => Some(n)
            _ => None
          }
          if label is Some(n) && !seen.contains(n) {
            let rest : Array[@syntax.FieldLabel] = []
            for j = 1; j < ls.length(); j = j + 1 {
              rest.push(ls[j])
            }
            let shape = if rest.is_empty() {
              e
            } else {
              @syntax.Expr::Struct([Field(rest, e, [], p)], p)
            }
            if ls[0].constraint == Normal ||
              shape is Struct(_, _) ||
              shape is List(_, _, _, _) ||
              shape is Binary(And | Or, _, _, _) ||
              shape is Paren(_, _) ||
              shape is Unary(Default, _, _) {
              seen[n] = true
              let iskey = @syntax.Expr::Binary(Eq, k, String(n, p), p)
              let notkey = @syntax.Expr::Binary(Neq, k, String(n, p), p)
              fallback = Some(
                match fallback {
                  Some(prev) => Binary(Land, prev, notkey, p)
                  None => notkey
                },
              )
              if ls[0].constraint == Normal {
                // A direct selection preserves a defaulted disjunction. Iterating
                // its value would select a default before downstream unification.
                matched.push(
                  def_field(
                    StringLit(n, p),
                    self.public_input(Index(anchor, String(n, p), p), shape),
                    Normal,
                    p,
                  ),
                )
              } else {
                bodies.push(
                  Comprehension(
                    [If(iskey, p)],
                    [
                      def_field(
                        DynamicExpr(k, p),
                        self.public_input(v, shape),
                        Normal,
                        p,
                      ),
                    ],
                    p,
                  ),
                )
              }
            }
          }
        }
      }
      let keep = def_field(DynamicExpr(k, p), v, Normal, p)
      match fallback {
        Some(condition) =>
          bodies.push(Comprehension([If(condition, p)], [keep], p))
        None => bodies.push(keep)
      }
      matched.push(Comprehension(clauses, bodies, p))
      Struct(matched, p)
    }
    List(xs, tail, _, _) => {
      let elems : Array[@syntax.ListElem] = []
      let mut count = 0
      for x in xs {
        if x is Expr(term) {
          elems.push(
            Expr(
              self.public_input(
                Index(anchor, Int(count.to_string(), p), p),
                term,
              ),
            ),
          )
          count += 1
        } else {
          return anchor
        }
      }
      if tail is Some(t) {
        let i = self.fresh("cueDocIndex")
        let v = self.fresh("cueDocItem")
        elems.push(
          Comprehension(
            [
              For(Some(i), v, anchor, p),
              If(
                Binary(Ge, Ident(i, Regular, p), Int(count.to_string(), p), p),
                p,
              ),
            ],
            self.public_input(Ident(v, Regular, p), t),
            p,
          ),
        )
      }
      List(elems, None, false, p)
    }
    _ => anchor
  }
}

///|
fn DefLinker::emit_ghosts(
  self : DefLinker,
  s : DefScope,
  out : Array[@syntax.Decl],
) -> Unit raise DefFailure {
  // Only lexical companions actually selected by a foreign private path are
  // emitted. A second iteration handles e.g. let A = X; use = A._private.
  let mut changed = true
  while changed {
    changed = false
    for g in s.ghost_order {
      if g.used && !g.emitted {
        g.emitted = true
        changed = true
        let anchor = self.expr(g.target, s)
        let mut rex : @syntax.Expr? = None
        for term in g.terms {
          let raw = self.ghost_root(term, s)
          let mut shape = term
          let followed : Map[String, Bool] = Map([])
          while shape is Ident(n, k, _) {
            self.step()
            let key = if k == Regular { n } else { def_field_key(k, n) }
            if followed.contains(key) {
              break
            }
            followed[key] = true
            match s.ghost_binding(key) {
              Some(next) if !next.terms.is_empty() => shape = next.terms[0]
              _ => break
            }
          }
          // Before the value boundary there is no caller contribution. Taking
          // a public comprehension here would force a default prematurely.
          let input = if self.materializing {
            anchor
          } else {
            self.public_input(anchor, shape)
          }
          let partial = @syntax.Expr::Binary(And, input, raw, anchor.span())
          rex = Some(
            match rex {
              Some(a) => Binary(And, a, partial, anchor.span())
              None => partial
            },
          )
        }
        if rex is Some(body) {
          out.push(Let(g.name, body, anchor.span()))
        }
      }
    }
  }
}

///|
fn DefLinker::step(self : DefLinker) -> Unit raise DefFailure {
  if self.budget.consume_step() is Err(e) {
    raise DefFailure(@eval.CueError::new(ResourceLimit, e.message()))
  }
}

///|
fn DefLinker::enter(self : DefLinker) -> Unit raise DefFailure {
  self.step()
  if self.budget.enter_depth() is Err(e) {
    raise DefFailure(@eval.CueError::new(ResourceLimit, e.message()))
  }
}

///|
fn DefLinker::bind(
  self : DefLinker,
  scope : DefScope,
  name : String,
  private_name : Bool,
) -> Unit {
  if self.collecting {
    self.reserved[name] = true
  }
  let bound = if private_name && !self.collecting {
    let mut candidate = "cueDocLocal\{self.serial}"
    while self.reserved.contains(candidate) {
      self.serial += 1
      candidate = "cueDocLocal\{self.serial}"
    }
    self.serial += 1
    self.reserved[candidate] = true
    candidate
  } else {
    name
  }
  scope.bindings[name] = Local(bound)
}

///|
fn DefLinker::name(self : DefLinker, scope : DefScope, s : String) -> String {
  match scope.lookup(s) {
    Some(Local(n)) => n
    Some(Imported(path)) => {
      self.references[path] = true
      self.frozen_used[path] = true
      self.names.get(path).unwrap_or(s)
    }
    None => {
      if self.collecting {
        self.reserved[s] = true
      }
      if self.foreign && @eval.definition_document_predeclared(s, callee=false) {
        "__" + s
      } else {
        s
      }
    }
  }
}

///|
/// Classify the bare callee using the same distinction as eval_call. A
/// foreign free builtin crosses a package boundary; an ordinary root free
/// builtin must remain late-bound to its original package. Selectors still
/// resolve imports through the normal expression linker.
fn DefLinker::callee(
  self : DefLinker,
  e : @syntax.Expr,
  s : DefScope,
) -> @syntax.Expr raise DefFailure {
  match e {
    Ident(n, Regular, p) if @eval.definition_document_predeclared(
        n,
        callee=true,
      ) &&
      !s.has_lexical_binding(n) => {
      self.enter()
      defer self.budget.leave_depth()
      if self.collecting {
        self.reserved[n] = true
      }
      Ident(if self.foreign { "__" + n } else { n }, Regular, p)
    }
    Paren(x, p) => {
      self.enter()
      defer self.budget.leave_depth()
      Paren(self.callee(x, s), p)
    }
    _ => self.expr(e, s)
  }
}

///|
fn def_base(path : String) -> String {
  let mut segment = StringBuilder()
  for ch in path {
    if ch == '/' || ch == ':' {
      segment = StringBuilder()
    } else {
      segment.write_char(ch)
    }
  }
  segment.to_string()
}

///|
fn DefLinker::fresh(self : DefLinker, base : String) -> String {
  let mut name = base
  let mut suffix = self.suffixes.get(base).unwrap_or(1)
  while self.reserved.contains(name) {
    name = "\{base}_\{suffix}"
    suffix += 1
  }
  self.reserved[name] = true
  self.suffixes[base] = suffix
  name
}

///|
fn DefLinker::field_binders(
  self : DefLinker,
  scope : DefScope,
  ds : Array[@syntax.Decl],
) -> Unit {
  for d in ds {
    if self.foreign &&
      !self.raw_zone &&
      d is Field(ls, e, _, p) &&
      !ls.is_empty() &&
      ls[0].label is Ident(n, Regular | Def as kind, _) {
      let tail : Array[@syntax.FieldLabel] = []
      for j = 1; j < ls.length(); j = j + 1 {
        tail.push(ls[j])
      }
      let body = if tail.is_empty() {
        e
      } else {
        @syntax.Expr::Struct([Field(tail, e, [], p)], p)
      }
      self.ghost_register(scope, n, kind, body, p)
    }
    if self.foreign &&
      !self.raw_zone &&
      d is Field(ls, _, _, _) &&
      !ls.is_empty() &&
      ls[0].label is Ident(n, Hidden | HiddenDef as k, _) {
      let id = def_field_key(k, n)
      if !scope.bindings.contains(id) {
        scope.bindings[id] = Local(
          if self.collecting {
            "cueDocPrivate"
          } else {
            self.fresh("cueDocPrivate")
          },
        )
      }
    }
    if d is Field(ls, _, _, _) &&
      !ls.is_empty() &&
      ls[0].label is Ident(n, Regular, _) {
      self.bind(scope, n, false)
    }
  }
}

///|
fn DefLinker::private_binders(
  self : DefLinker,
  scope : DefScope,
  ds : Array[@syntax.Decl],
  rename : Bool,
) -> Unit {
  for d in ds {
    match d {
      Let(n, e, p) => {
        self.bind(scope, n, rename)
        self.ghost_register(scope, n, Regular, e, p)
      }
      Field(ls, e, _, p) if !ls.is_empty() =>
        if ls[0].alias_name is Some(n) {
          self.bind(scope, n, rename)
          let tail : Array[@syntax.FieldLabel] = []
          for j = 1; j < ls.length(); j = j + 1 {
            tail.push(ls[j])
          }
          let term = if tail.is_empty() {
            e
          } else {
            @syntax.Expr::Struct([Field(tail, e, [], p)], p)
          }
          self.ghost_register(scope, n, Regular, term, p)
        }
      _ => ()
    }
  }
}

///|
fn def_trim(s : String) -> String {
  s.trim().to_owned()
}

///|
fn def_tag_literal(
  raw : String,
  typ : String,
  sp : @syntax.Span,
) -> @syntax.Expr {
  match typ {
    "bool" => Bool(raw == "true", sp)
    "int" | "number" => {
      let negative = raw.has_prefix("-")
      let digits = if negative || raw.has_prefix("+") {
        raw.clamped_view(start=1).to_owned()
      } else {
        raw
      }
      let lit : @syntax.Expr = if typ == "int" {
        Int(digits, sp)
      } else {
        Float(digits, sp)
      }
      if negative {
        Unary(Minus, lit, sp)
      } else {
        lit
      }
    }
    _ => String(raw, sp)
  }
}

///|
/// Validation already resolved/checked all controls. Preserve their selected
/// scalar constraints in the standalone document, never re-run the evaluator.
fn DefLinker::inject(
  self : DefLinker,
  rhs : @syntax.Expr,
  attr : @syntax.Attribute,
) -> @syntax.Expr {
  if self.tags.is_empty() || attr.name != "tag" {
    return rhs
  }
  let parts = attr.body
    .split(",")
    .map(fn(p) { def_trim(p.to_owned()) })
    .collect()
  if parts.is_empty() {
    return rhs
  }
  let name = parts[0]
  let mut typ = "string"
  let shorts : Array[String] = []
  for opt in parts {
    if opt.has_prefix("type=") {
      typ = def_trim(opt.clamped_view(start=5).to_owned())
    } else if opt.has_prefix("short=") {
      for s in opt.clamped_view(start=6).to_owned().split("|") {
        shorts.push(def_trim(s.to_owned()))
      }
    }
  }
  let mut out = rhs
  match self.tags.get(name) {
    Some(Some(raw)) =>
      out = Binary(And, out, def_tag_literal(raw, typ, attr.span), attr.span)
    Some(None) if typ == "bool" =>
      out = Binary(And, out, Bool(true, attr.span), attr.span)
    _ => ()
  }
  for key in shorts {
    if self.tags.get(key) is Some(None) {
      out = Binary(And, out, def_tag_literal(key, typ, attr.span), attr.span)
    }
  }
  out
}

///|
fn DefLinker::strings(
  self : DefLinker,
  ps : Array[@syntax.StringInterpPart],
  s : DefScope,
) -> Array[@syntax.StringInterpPart] raise DefFailure {
  let out : Array[@syntax.StringInterpPart] = []
  for part in ps {
    match part {
      Text(_) => out.push(part)
      Expr(e) => out.push(Expr(self.expr(e, s)))
    }
  }
  out
}

///|
fn DefLinker::clauses(
  self : DefLinker,
  cs : Array[@syntax.Clause],
  scope : DefScope,
) -> (Array[@syntax.Clause], DefScope) raise DefFailure {
  let out : Array[@syntax.Clause] = []
  let mut cur = scope
  for c in cs {
    self.step()
    match c {
      For(k, v, e, sp) => {
        out.push(For(k, v, self.expr(e, cur), sp))
        cur = cur.child()
        if k is Some(n) {
          self.bind(cur, n, false)
        }
        self.bind(cur, v, false)
      }
      If(e, sp) => out.push(If(self.expr(e, cur), sp))
      Let(n, e, sp) => {
        out.push(Let(n, self.expr(e, cur), sp))
        cur = cur.child()
        self.bind(cur, n, false)
      }
    }
  }
  (out, cur)
}

///|
fn DefLinker::expr(
  self : DefLinker,
  e : @syntax.Expr,
  s : DefScope,
) -> @syntax.Expr raise DefFailure {
  self.enter()
  defer self.budget.leave_depth()
  match e {
    Ident(n, Regular, sp) => Ident(self.name(s, n), Regular, sp)
    Ident(n, Hidden | HiddenDef as k, sp) if self.foreign =>
      if self.raw_zone {
        Ident(self.ghost_field_name(k, n), k, sp)
      } else {
        match s.lookup(def_field_key(k, n)) {
          Some(Local(b)) => {
            self.private_used[b] = true
            Ident(b, Regular, sp)
          }
          _ => e
        }
      }
    Selector(root, Ident(n, Hidden | HiddenDef as k), p) if self.foreign => {
      let base = if self.raw_zone {
        self.expr(root, s)
      } else {
        self.ghost_root(root, s)
      }
      Selector(base, Ident(self.ghost_field_name(k, n), k), p)
    }
    Selector(Ident(pkg_ref, Regular, ap), Ident(n, k), p) if s.lookup(pkg_ref)
      is Some(Imported(path)) &&
      self.import_live.get(path) is Some(names) &&
      names.contains(def_field_key(k, n)) => {
      self.references[path] = true
      self.live_used[path] = true
      Selector(
        Ident(self.live_symbols.get(path).unwrap_or(pkg_ref), Regular, ap),
        Ident(n, k),
        p,
      )
    }
    Unary(op, x, p) => Unary(op, self.expr(x, s), p)
    Binary(op, l, r, p) => Binary(op, self.expr(l, s), self.expr(r, s), p)
    Struct(ds, p) => Struct(self.inner(ds, s), p)
    StringInterp(parts, p) => StringInterp(self.strings(parts, s), p)
    BytesInterp(parts, p) => {
      let out : Array[@syntax.BytesInterpPart] = []
      for part in parts {
        match part {
          BytesChunk(_) => out.push(part)
          Expr(x) => out.push(Expr(self.expr(x, s)))
        }
      }
      BytesInterp(out, p)
    }
    List(xs, tail, open_, p) => {
      let out : Array[@syntax.ListElem] = []
      for x in xs {
        match x {
          Expr(v) => out.push(Expr(self.expr(v, s)))
          Comprehension(cs, v, sp) => {
            let (cs, sc) = self.clauses(cs, s)
            out.push(Comprehension(cs, self.expr(v, sc), sp))
          }
        }
      }
      let t = match tail {
        Some(x) => Some(self.expr(x, s))
        None => None
      }
      List(out, t, open_, p)
    }
    Selector(root, label, p) => Selector(self.expr(root, s), label, p)
    Index(root, i, p) => Index(self.expr(root, s), self.expr(i, s), p)
    Slice(root, lo, hi, p) => {
      let lo = match lo {
        Some(x) => Some(self.expr(x, s))
        None => None
      }
      let hi = match hi {
        Some(x) => Some(self.expr(x, s))
        None => None
      }
      Slice(self.expr(root, s), lo, hi, p)
    }
    Call(f, args, p) => {
      let xs : Array[@syntax.Expr] = []
      for x in args {
        xs.push(self.expr(x, s))
      }
      Call(self.callee(f, s), xs, p)
    }
    Paren(x, p) => Paren(self.expr(x, s), p)
    Alias(n, x, p) => {
      let sub = s.child()
      self.bind(sub, n, false)
      Alias(n, self.expr(x, sub), p)
    }
    _ => e
  }
}

///|
fn DefLinker::inner(
  self : DefLinker,
  ds : Array[@syntax.Decl],
  outer : DefScope,
) -> Array[@syntax.Decl] raise DefFailure {
  let s = outer.child()
  self.field_binders(s, ds)
  self.private_binders(s, ds, false)
  self.decls(ds, s, None)
}

///|
fn DefLinker::decls(
  self : DefLinker,
  ds : Array[@syntax.Decl],
  s : DefScope,
  vals : Map[String, @eval.Value]?,
) -> Array[@syntax.Decl] raise DefFailure {
  let out : Array[@syntax.Decl] = []
  let private_exprs : Map[String, @syntax.Expr] = Map([])
  let private_order : Array[String] = []
  for d in ds {
    self.step()
    match d {
      Field(ls, e, _, p) if self.foreign &&
        !self.raw_zone &&
        !ls.is_empty() &&
        ls[0].label is Ident(n, Hidden | HiddenDef as kind, _) &&
        s.lookup(def_field_key(kind, n)) is Some(Local(name)) => {
        let tail : Array[@syntax.FieldLabel] = []
        for j = 1; j < ls.length(); j = j + 1 {
          tail.push(ls[j])
        }
        let rhs = if tail.is_empty() {
          e
        } else {
          @syntax.Expr::Struct([Field(tail, e, [], p)], p)
        }
        let rhs = if kind == HiddenDef {
          let key = "CueDocPrivateValue"
          @syntax.Expr::Selector(
            Struct([def_field(Ident(key, Def, p), rhs, Normal, p)], p),
            Ident(key, Def),
            p,
          )
        } else {
          rhs
        }
        if private_exprs.get(name) is Some(old) {
          private_exprs[name] = Binary(And, old, rhs, p)
        } else {
          private_exprs[name] = rhs
          private_order.push(name)
        }
      }
      Field(labels, e, attrs, p) => {
        let ls : Array[@syntax.FieldLabel] = []
        let mut sc = s
        for i, fl in labels {
          if i > 0 {
            sc = sc.child()
          }
          let name = match fl.alias_name {
            Some(n) => {
              if i > 0 {
                self.bind(sc, n, false)
              }
              Some(self.name(sc, n))
            }
            None => None
          }
          let l : @syntax.Label = match fl.label {
            DynamicExpr(x, sp) => DynamicExpr(self.expr(x, sc), sp)
            DynamicInterp(parts, sp) =>
              DynamicInterp(self.strings(parts, sc), sp)
            Pattern(a, x, sp) => {
              let key = self.expr(x, sc)
              if a is Some(n) {
                sc = sc.child()
                self.bind(sc, n, false)
              }
              Pattern(a, key, sp)
            }
            Ident(n, Hidden | HiddenDef as k, sp) if self.foreign &&
              self.raw_zone => Ident(self.ghost_field_name(k, n), k, sp)
            other => other
          }
          ls.push({ ..fl, alias_name: name, label: l, })
        }
        let mut rhs = self.expr(e, sc)
        if !self.collecting &&
          labels.length() == 1 &&
          e is Binary(_, _, _, _) &&
          def_arithmetic(e) {
          if ls[0].label is Ident(n, k, _) &&
            vals is Some(table) &&
            table.get(def_field_key(k, n)) is Some(v) {
            rhs = self.fold(v, e)
          }
        }
        let keep : Array[@syntax.Attribute] = []
        for a in attrs {
          if a.name == "tag" {
            if !self.collecting {
              rhs = self.inject(rhs, a)
            }
          } else {
            keep.push(a)
          }
        }
        out.push(Field(ls, rhs, keep, p))
      }
      Let(n, e, p) => out.push(Let(self.name(s, n), self.expr(e, s), p))
      Embed(e, a, p) => out.push(Embed(self.expr(e, s), a, p))
      Comprehension(cs, body, p) => {
        let (cs, sc) = self.clauses(cs, s)
        out.push(Comprehension(cs, self.inner(body, sc), p))
      }
      Attribute(a) if a.name == "if" || a.name == "ignore" => ()
      _ => out.push(d)
    }
  }
  self.emit_ghosts(s, out)
  let emitted : Map[String, Bool] = Map([])
  let mut more = true
  while more {
    more = false
    for n in private_order {
      if self.private_used.contains(n) &&
        !emitted.contains(n) &&
        private_exprs.get(n) is Some(expr) {
        emitted[n] = true
        more = true
        out.push(Let(n, self.expr(expr, s), expr.span()))
      }
    }
    self.emit_ghosts(s, out)
  }
  out
}

///|
fn def_field_key(k : @syntax.IdentKind, n : String) -> String {
  match k {
    Regular => "f:" + n
    Def => "d:" + n
    Hidden => "h:" + n
    HiddenDef => "hd:" + n
  }
}

///|
/// Only literal arithmetic has no dependencies on further unification. Never
/// replace selectors, references, disjunctions, closed sets, or tagged fields
/// with a materialized snapshot merely because that snapshot looks concrete.
fn def_arithmetic(e : @syntax.Expr) -> Bool {
  match e {
    Int(_, _) | Float(_, _) => true
    Paren(x, _) | Unary(Plus | Minus, x, _) => def_arithmetic(x)
    Binary(Add | Sub | Mul | QuoSlash | Div | Mod | Quo | Rem, x, y, _) =>
      def_arithmetic(x) && def_arithmetic(y)
    _ => false
  }
}

///|
fn DefLinker::fold(
  self : DefLinker,
  v : @eval.Value,
  old : @syntax.Expr,
) -> @syntax.Expr raise DefFailure {
  if !(v is Int(_) || v is Float(_)) {
    return old
  }
  let txt = match @codec.format_value_with_budget(v, self.budget) {
    Ok(t) => t
    Err(es) => if es.is_empty() { return old } else { raise DefFailure(es[0]) }
  }
  let neg = txt.has_prefix("-")
  let digits = if neg { txt.clamped_view(start=1).to_owned() } else { txt }
  let p = old.span()
  let lit : @syntax.Expr = match v {
    Int(_) => Int(digits, p)
    _ => Float(digits, p)
  }
  if neg {
    Unary(Minus, lit, p)
  } else {
    lit
  }
}

///|
/// Per-file embedded permission sets are intersected by the evaluator; a list
/// of sibling embeds in the *same* struct extends that struct instead.
/// Keep conditional fields and pattern declarations in their owning operand.
/// Direct bound fields/definitions and file-private names remain declarations.
fn def_add_contributions(
  output : Array[@syntax.Decl],
  owners : Array[@syntax.Expr],
  sp : @syntax.Span,
) -> Unit {
  let mut terms = owners
  while terms.length() > 1 {
    let joined : Array[@syntax.Expr] = []
    for i = 0; i < terms.length(); i = i + 2 {
      if i + 1 < terms.length() {
        joined.push(Binary(And, terms[i], terms[i + 1], sp))
      } else {
        joined.push(terms[i])
      }
    }
    terms = joined
  }
  if !terms.is_empty() {
    output.push(Embed(terms[0], [], sp))
  }
}

///|
fn DefLinker::package_decls(
  self : DefLinker,
  files : Array[@syntax.File],
  vals : Map[String, @eval.Value]?,
) -> Array[@syntax.Decl] raise DefFailure {
  let pkg_scope : DefScope = {
    parent: None,
    ghosts: Map([]),
    ghost_order: [],
    bindings: Map([]),
  }
  for f in files {
    self.field_binders(pkg_scope, f.decls)
  }
  let out : Array[@syntax.Decl] = []
  let group_contributions = files.length() > 1 &&
    files.any(fn(f) { f.decls.any(fn(d) { d is Embed(_, _, _) }) })
  let owners : Array[@syntax.Expr] = []
  for f in files {
    let sc = pkg_scope.child()
    for imp in f.imports {
      for spec in imp.specs {
        sc.bindings[spec.alias_name.unwrap_or(def_base(spec.path))] = Imported(
          spec.path,
        )
      }
    }
    if files.length() == 1 && !self.foreign {
      self.field_binders(sc, f.decls)
    }
    self.private_binders(sc, f.decls, files.length() > 1)
    let ds = self.decls(f.decls, sc, vals)
    if group_contributions {
      let members : Array[@syntax.Decl] = []
      for d in ds {
        match d {
          Embed(_, _, _) => members.push(d)
          Field(ls, _, _, _) if !ls.is_empty() &&
            (ls[0].constraint != Normal || ls[0].label is Pattern(_, _, _)) =>
            members.push(d)
          _ => out.push(d)
        }
      }
      if members.length() == 1 &&
        members[0] is Embed(e, attrs, _) &&
        attrs.is_empty() {
        owners.push(e)
      } else if !members.is_empty() {
        owners.push(Struct(members, f.span))
      }
    } else {
      out.append(ds)
    }
  }
  self.emit_ghosts(pkg_scope, out)
  if !owners.is_empty() {
    def_add_contributions(out, owners, files[0].span)
  }
  out
}

///|
fn def_active_files(
  files : Array[@syntax.File],
  tags : Map[String, String?],
) -> Array[@syntax.File] raise DefFailure {
  let out : Array[@syntax.File] = []
  for f in files {
    match @eval.should_include_file_for_tags(f, tags) {
      Ok(true) => out.push(f)
      Ok(false) => ()
      Err(e) => raise DefFailure(e)
    }
  }
  out
}

///|
fn def_field(
  label : @syntax.Label,
  e : @syntax.Expr,
  c : @syntax.FieldConstraint,
  p : @syntax.Span,
) -> @syntax.Decl {
  Field([{ alias_name: None, label, constraint: c, span: p, }], e, [], p)
}

///|
/// A standard CUE value boundary. The evaluator passes list.Concat its
/// materialized input; placing the original member declarations *inside* the
/// struct preserves their regular/definition kind, lazy pattern keys and
/// optional templates. It intentionally does not select a default disjunct
/// from a definition or turn a public open field into a closed definition.
fn def_package_value(
  template : @syntax.Expr,
  list_pkg : String,
  p : @syntax.Span,
) -> @syntax.Expr {
  let inner = @syntax.Expr::List([Expr(template)], None, false, p)
  let args = @syntax.Expr::List([Expr(inner)], None, false, p)
  Index(
    Call(
      Selector(Ident(list_pkg, Regular, p), Ident("Concat", Regular), p),
      [args],
      p,
    ),
    Int("0", p),
    p,
  )
}

///|
fn render_definition_document(
  doc : DefinitionDocument,
  checked : @eval.SchemaSession,
) -> Result[String, Array[@eval.CueError]] {
  let budget = checked.budget()
  let linker : DefLinker = {
    budget,
    reserved: Map([]),
    references: Map([]),
    names: Map([]),
    tags: doc.tags,
    import_live: Map([]),
    live_symbols: Map([]),
    live_used: Map([]),
    frozen_used: Map([]),
    ghost_names: Map([]),
    private_used: Map([]),
    raw_zone: false,
    materializing: false,
    owner: "",
    foreign: false,
    collecting: true,
    suffixes: Map([]),
    serial: 0,
  }
  try {
    let roots = def_active_files(doc.files, doc.tags)
    if roots.is_empty() {
      return match budget.check_output_bytes(3) {
        Ok(_) => Ok("{}\n")
        Err(e) => Err([@eval.CueError::new(ResourceLimit, e.message())])
      }
    }
    let root = roots[0]
    let sp = root.span
    let snapshot : Map[String, @eval.Value]? = match checked.value() {
      Struct(st) => {
        let table = Map([])
        for field in st.fields {
          linker.step()
          table[def_field_key(field.kind, field.name)] = field.value
        }
        Some(table)
      }
      _ => None
    }
    let depfiles : Array[Array[@syntax.File]] = []
    let dep_ids : Map[String, Int32] = Map([])
    let snapshots : Map[Int32, @eval.Value] = Map([])
    for j, dep in doc.deps {
      depfiles.push(def_active_files(dep.files, doc.tags))
      let path = dep.import_path + ":" + dep.pkg_name
      dep_ids[path] = j
      let state = match checked.definition_document_view(path) {
        Ok(Some(x)) => x
        Ok(None) =>
          raise DefFailure(
            @eval.CueError::new(
              InvalidOp,
              "loaded package has no definition view: " + path,
            ),
          )
        Err(e) => raise DefFailure(e)
      }
      let (snap, live) = state
      let names : Map[String, Bool] = Map([])
      for pair in live {
        let (k, n) = pair
        names[def_field_key(k, n)] = true
      }
      linker.import_live[path] = names
      snapshots[j] = snap
      if !dep.import_path.contains(":") &&
        def_base(dep.import_path) == dep.pkg_name {
        dep_ids[dep.import_path] = j
        linker.import_live[dep.import_path] = names
      }
    }
    // First discover live import references with lexical shadowing, and reserve
    // all user bindings before allocating collision-free canonical aliases.
    let _ = linker.package_decls(roots, None)
    for i = depfiles.length() - 1; i >= 0; i = i - 1 {
      let dep = doc.deps[i]
      let full = dep.import_path + ":" + dep.pkg_name
      let short = dep_ids.get(dep.import_path) == Some(i)
      let live = linker.live_used.contains(full) ||
        (short && linker.live_used.contains(dep.import_path))
      let frozen = linker.frozen_used.contains(full) ||
        (short && linker.frozen_used.contains(dep.import_path))
      if live || frozen {
        linker.owner = i.to_string()
        linker.foreign = true
        let _ = linker.package_decls(depfiles[i], None)
        linker.foreign = false
      }
      if frozen {
        linker.references["list"] = true
      }
    }
    let paths : Array[String] = []
    for k, _ in linker.references {
      paths.push(k)
    }
    paths.sort_by(@eval.compare_cue_string)
    for
      word in [
        "null", "true", "false", "bool", "int", "float", "string", "bytes", "number",
        "len", "close", "and", "or", "div", "mod", "quo", "rem", "matchN",
      ] {
      linker.reserved[word] = true
    }
    let depnames : Map[Int32, String] = Map([])
    let dep_live_names : Map[Int32, String] = Map([])
    let specs : Array[@syntax.ImportSpec] = []
    for path in paths {
      if dep_ids.get(path) is Some(idx) {
        let n = match depnames.get(idx) {
          Some(a) => a
          None => {
            let a = linker.fresh("cueDocPkg")
            depnames[idx] = a
            a
          }
        }
        linker.names[path] = n
        if linker.live_used.contains(path) {
          let l = match dep_live_names.get(idx) {
            Some(name) => name
            None => {
              let name = linker.fresh("cueDocTemplate")
              dep_live_names[idx] = name
              name
            }
          }
          linker.live_symbols[path] = l
        }
      } else {
        let base = def_base(path)
        let local_name = linker.fresh(base)
        linker.names[path] = local_name
        specs.push({
          path,
          alias_name: if local_name == base {
            None
          } else {
            Some(local_name)
          },
          span: sp,
        })
      }
    }
    linker.collecting = false
    let decls : Array[@syntax.Decl] = []
    for i, files in depfiles {
      let dep = doc.deps[i]
      let full = dep.import_path + ":" + dep.pkg_name
      if depnames.get(i) is Some(n) {
        let is_frozen = linker.frozen_used.contains(full) ||
          (
            dep_ids.get(dep.import_path) == Some(i) &&
            linker.frozen_used.contains(dep.import_path)
          )
        let pure_values : Map[String, @eval.Value]? = match snapshots.get(i) {
          Some(Struct(st)) => {
            let table = Map([])
            for field in st.fields {
              linker.step()
              table[def_field_key(field.kind, field.name)] = field.value
            }
            Some(table)
          }
          _ => None
        }
        linker.owner = i.to_string()
        if dep_live_names.get(i) is Some(t) {
          linker.foreign = true
          let template = @syntax.Expr::Struct(
            linker.package_decls(files, pure_values),
            sp,
          )
          linker.foreign = false
          decls.push(Let(t, template, sp))
        }
        if is_frozen {
          linker.foreign = true
          linker.materializing = true
          let value_arg = @syntax.Expr::Struct(
            linker.package_decls(files, pure_values),
            sp,
          )
          linker.materializing = false
          linker.foreign = false
          let lp = linker.names.get("list").unwrap_or("list")
          decls.push(Let(n, def_package_value(value_arg, lp, sp), sp))
        }
      }
    }
    decls.append(linker.package_decls(roots, snapshot))
    let imports : Array[@syntax.ImportDecl] = if specs.is_empty() {
      []
    } else {
      [{ specs, grouped: specs.length() > 1, span: sp, }]
    }
    if decls.is_empty() && root.package_clause is None {
      decls.push(Embed(Struct([], sp), [], sp))
    }
    let file : @syntax.File = { ..root, pre_package_attrs: [], imports, decls, }
    match
      @syntax.format_file_with_comments_bounded(
        file,
        [],
        budget.limits().max_output_bytes,
      ) {
      Ok(t) => Ok(t)
      Err(msg) => Err([@eval.CueError::new(ResourceLimit, msg)])
    }
  } catch {
    DefFailure(e) => Err([e])
  }
}

///|
fn emit_formatted_session(
  session : @eval.SchemaSession,
  out_fmt : OutputFormat,
  concrete : Bool,
  indent : Int32,
  io : CliIo,
  default_file : String,
  document? : DefinitionDocument,
) -> Int32 {
  let rendered_res : Result[String, Array[@eval.CueError]] = match out_fmt {
    OutJson => @codec.export_json_session(session, indent~)
    OutYaml => @codec.export_yaml_session(session)
    OutCue =>
      if concrete {
        match @codec.check_concrete_session(session) {
          Ok(cv) =>
            @codec.format_value_with_budget(
              cv,
              session.budget(),
              include_imports=true,
            )
          Err(errs) => Err(errs)
        }
      } else {
        match session.validate_schema() {
          Ok(checked) =>
            match checked.value() {
              Bottom(errs) => Err(errs)
              snap =>
                match document {
                  Some(doc) => render_definition_document(doc, checked)
                  None =>
                    @codec.format_value_with_budget(
                      snap,
                      checked.budget(),
                      include_imports=true,
                    )
                }
            }
          Err(errs) => Err(errs)
        }
      }
  }
  match rendered_res {
    Ok(text) =>
      write_bounded_output(
        io,
        session.budget().limits(),
        None,
        if document is Some(_) {
          text
        } else {
          text + "\n"
        },
      )
    Err(errs) => {
      let tagged : Array[TaggedError] = []
      for e in errs {
        tagged.push({ file: default_file, err: e, })
      }
      if write_cue_errors_stderr(io, tagged) {
        1
      } else {
        2
      }
    }
  }
}

///|
fn take_flag_value(
  args : Array[String],
  idx : Ref[Int32],
  inline_val : String?,
  flag_name : String,
) -> Result[String, String] {
  match inline_val {
    Some(v) => Ok(v)
    None =>
      if idx.val + 1 < args.length() && args[idx.val + 1] != "--" {
        idx.val += 1
        Ok(args[idx.val])
      } else {
        Err("missing argument for flag '\{flag_name}'")
      }
  }
}

///|
fn exit_mod_fail(io : CliIo, fail : ModFailKind) -> Int32 {
  match fail {
    DirectTargetIo(msg) => exit_with_stderr(io, msg, 2)
    ModuleErrors(errs, code) =>
      if write_mod_errors_stderr(io, errs) {
        code
      } else {
        2
      }
  }
}

///|
fn file_has_extern_decl(file : @syntax.File) -> Bool {
  for attr in file.pre_package_attrs {
    if attr.name == "extern" {
      return true
    }
  }
  for decl in file.decls {
    match decl {
      Attribute(attr) if attr.name == "extern" => return true
      _ => ()
    }
  }
  false
}

///|
fn resolve_explicit_cue_deps(
  fs : @modsys.ModuleFs?,
  cue_loaded : Array[LoadedInput],
  cue_files : Array[@syntax.File],
  cwd : String,
  limits : @eval.EvalLimits,
  byte_budget : ByteBudget,
  tags~ : Map[String, String?] = Map([]),
  read_bytes? : (String, Int32) -> Result[Bytes, @modsys.FsError],
) -> Result[
  (Array[@syntax.File], Array[@eval.PackageUnit]),
  Array[@modsys.ModError],
] {
  match fs {
    None => {
      for i, f in cue_files {
        if file_has_extern_decl(f) {
          let path = if i < cue_loaded.length() {
            cue_loaded[i].spec.display
          } else {
            "<file-\{i}>"
          }
          return Err([
            {
              kind: EvalError,
              path,
              message: "cannot embed files without a filesystem",
              span: None,
            },
          ])
        }
      }
      Ok((cue_files, []))
    }
    Some(mfs) =>
      if cue_files.is_empty() {
        Ok((cue_files, []))
      } else {
        let cue_paths = cue_loaded.map(fn(item) { item.spec.path })
        @modsys.resolve_files_with_embed(
          mfs,
          cue_paths,
          cue_files,
          tags,
          cwd~,
          limits=remaining_mod_limits(limits, byte_budget),
          read_bytes?,
        )
      }
  }
}

///|
fn run_eval_or_def(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  cwd : String,
  is_def : Bool,
) -> Int32 {
  let cmd_name = if is_def { "def" } else { "eval" }
  let mut concrete = false
  let mut expr_opt : String? = None
  let mut out_fmt : OutputFormat = OutCue
  let mut indent : Int32 = 2
  let mut indent_explicit = false
  let tags : Map[String, String?] = Map([])
  let raw_files : Array[String] = []
  let mut end_flags = false
  let idx : Ref[Int32] = { val: 0, }
  while idx.val < args.length() {
    let arg = args[idx.val]
    if !end_flags && arg == "--" {
      end_flags = true
      idx.val += 1
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" =>
          return write_stdout_checked(io, subcommand_help_text(cmd_name))
        "-e" | "--expression" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) => expr_opt = Some(v)
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "-t" | "--inject" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_tag_arg(v) {
                Ok((k, v_opt)) => tags.set(k, v_opt)
                Err(msg) => {
                  let _ = write_stderr_line(io, msg)
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "-c" | "--concrete" if !is_def => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io,
              "flag '\{flag}' does not take a value",
            )
            return 2
          }
          concrete = true
        }
        "--out" if !is_def =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_output_format(v) {
                Some(f) => out_fmt = f
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --out format '\{v}' (expected cue, json, or yaml)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--indent" if !is_def =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_nonneg_int(v) {
                Some(n) => {
                  indent = n
                  indent_explicit = true
                }
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --indent value '\{v}' (expected non-negative integer)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        _ => {
          let _ = write_stderr_line(
            io,
            "unknown flag '\{flag}' for \{cmd_name}",
          )
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
    idx.val += 1
  }
  if indent_explicit && out_fmt != OutJson {
    let _ = write_stderr_line(io, "--indent is only supported with --out json")
    return 2
  }
  let effective_raw = if raw_files.is_empty() { ["-"] } else { raw_files }
  let classified = match
    validate_and_classify_cli_inputs(effective_raw, false, cmd_name, fs, cwd) {
    Ok(c) => c
    Err((code, msg)) => return exit_with_stderr(io, msg, code)
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  match expr_opt {
    Some(expr_src) =>
      match byte_budget.consume_text(expr_src) {
        Err(err) =>
          return if write_cue_errors_stderr(io, [{ file: "-e", err, }]) {
            1
          } else {
            2
          }
        Ok(_) => ()
      }
    None => ()
  }
  let mut files : Array[@syntax.File] = []
  let mut deps : Array[@eval.PackageUnit] = []
  let mut default_file = ""
  let parse_errs : Array[TaggedError] = []
  match (classified.pkg_target, fs) {
    (Some(pkg), Some(mfs)) => {
      let graph = match
        resolve_cli_package(
          mfs,
          pkg,
          cwd,
          remaining_mod_limits(limits, byte_budget),
          tags~,
          read_bytes?,
        ) {
        Ok(g) => g
        Err(fail) => return exit_mod_fail(io, fail)
      }
      for lf in graph.root.files {
        files.push(lf.ast)
      }
      deps = graph.deps
      if graph.root.files.length() == 1 {
        default_file = graph.root.files[0].path
      }
    }
    _ => {
      let loaded = match
        load_all_inputs(classified.file_specs, io, byte_budget) {
        Ok(items) => items
        Err((code, disp, io_err)) =>
          return exit_with_stderr(io, format_io_error(disp, io_err), code)
      }
      order_explicit_cue_inputs(loaded, cwd)
      for item in loaded {
        match parse_cue_loaded(item) {
          Ok(f) => files.push(f)
          Err(te) => parse_errs.push(te)
        }
      }
      if loaded.length() == 1 {
        default_file = loaded[0].spec.display
      }
      if parse_errs.is_empty() {
        match
          resolve_explicit_cue_deps(
            fs,
            loaded,
            files,
            cwd,
            limits,
            byte_budget,
            tags~,
            read_bytes?,
          ) {
          Ok((expanded_files, d)) => {
            files = expanded_files
            deps = d
          }
          Err(errs) =>
            return if write_mod_errors_stderr(io, errs) {
              mod_errors_exit_code(errs)
            } else {
              2
            }
        }
      }
    }
  }
  let parsed_expr : @syntax.Expr? = match expr_opt {
    Some(expr_src) =>
      match @syntax.parse_expr(expr_src) {
        Ok(e) => Some(e)
        Err(err) => {
          parse_errs.push({
            file: "-e",
            err: @eval.CueError::new(
              SyntaxError,
              err.message(),
              span=err.span(),
            ),
          })
          None
        }
      }
    None => None
  }
  if !parse_errs.is_empty() {
    return if write_cue_errors_stderr(io, parse_errs) { 1 } else { 2 }
  }
  let cfg = @builtins.default_eval_config(limits~, tags~).with_package_deps(
    deps,
  )
  let session = match parsed_expr {
    Some(expr) => @eval.SchemaSession::from_files_expr(files, expr, cfg)
    None => @eval.SchemaSession::from_files(files, cfg)
  }
  let document : DefinitionDocument? = if is_def && parsed_expr is None {
    Some({ files, deps, tags, })
  } else {
    None
  }
  emit_formatted_session(
    session,
    out_fmt,
    concrete,
    indent,
    io,
    default_file,
    document?,
  )
}

///|
fn run_export(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  cwd : String,
) -> Int32 {
  let mut expr_opt : String? = None
  let mut out_fmt : OutputFormat = OutJson
  let mut indent : Int32 = 2
  let mut indent_explicit = false
  let tags : Map[String, String?] = Map([])
  let raw_files : Array[String] = []
  let mut end_flags = false
  let idx : Ref[Int32] = { val: 0, }
  while idx.val < args.length() {
    let arg = args[idx.val]
    if !end_flags && arg == "--" {
      end_flags = true
      idx.val += 1
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" =>
          return write_stdout_checked(io, subcommand_help_text("export"))
        "-e" | "--expression" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) => expr_opt = Some(v)
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "-t" | "--inject" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_tag_arg(v) {
                Ok((k, v_opt)) => tags.set(k, v_opt)
                Err(msg) => {
                  let _ = write_stderr_line(io, msg)
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--out" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_output_format(v) {
                Some(f) => out_fmt = f
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --out format '\{v}' (expected json, yaml, or cue)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--indent" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_nonneg_int(v) {
                Some(n) => {
                  indent = n
                  indent_explicit = true
                }
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --indent value '\{v}' (expected non-negative integer)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        _ => {
          let _ = write_stderr_line(io, "unknown flag '\{flag}' for export")
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
    idx.val += 1
  }
  if indent_explicit && out_fmt != OutJson {
    let _ = write_stderr_line(io, "--indent is only supported with --out json")
    return 2
  }
  let effective_raw = if raw_files.is_empty() { ["-"] } else { raw_files }
  let classified = match
    validate_and_classify_cli_inputs(effective_raw, true, "export", fs, cwd) {
    Ok(c) => c
    Err((code, msg)) => return exit_with_stderr(io, msg, code)
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  match expr_opt {
    Some(expr_src) =>
      match byte_budget.consume_text(expr_src) {
        Err(err) =>
          return if write_cue_errors_stderr(io, [{ file: "-e", err, }]) {
            1
          } else {
            2
          }
        Ok(_) => ()
      }
    None => ()
  }
  match (classified.pkg_target, fs) {
    (Some(pkg), Some(mfs)) =>
      match check_target_dir_ready(mfs, pkg, cwd) {
        Err(msg) => return exit_with_stderr(io, msg, 2)
        Ok(_) => ()
      }
    _ => ()
  }
  let loaded = match load_all_inputs(classified.file_specs, io, byte_budget) {
    Ok(items) => items
    Err((code, disp, io_err)) =>
      return exit_with_stderr(io, format_io_error(disp, io_err), code)
  }
  let parse_budget = @eval.EvalBudget::new(limits)
  let files : Array[@syntax.File] = []
  let cue_loaded : Array[LoadedInput] = []
  let cue_files : Array[@syntax.File] = []
  let cue_file_indices : Array[Int32] = []
  let parse_errs : Array[TaggedError] = []
  let mut deps : Array[@eval.PackageUnit] = []
  let mut default_file = ""
  match (classified.pkg_target, fs) {
    (Some(pkg), Some(mfs)) => {
      let graph = match
        resolve_cli_package(
          mfs,
          pkg,
          cwd,
          remaining_mod_limits(limits, byte_budget),
          tags~,
          read_bytes?,
        ) {
        Ok(g) => g
        Err(fail) => return exit_mod_fail(io, fail)
      }
      for lf in graph.root.files {
        files.push(lf.ast)
      }
      deps = graph.deps
      if graph.root.files.length() == 1 && loaded.is_empty() {
        default_file = graph.root.files[0].path
      }
      for item in loaded {
        match parse_data_docs_loaded(item, parse_budget) {
          Ok(exprs) =>
            for expr in exprs {
              files.push(expr_to_file(expr))
            }
          Err(tes) =>
            for te in tes {
              parse_errs.push(te)
            }
        }
      }
    }
    _ => {
      order_explicit_cue_inputs(loaded, cwd)
      for item in loaded {
        match item.spec.kind {
          Cue =>
            match parse_cue_loaded(item) {
              Ok(f) => {
                cue_file_indices.push(files.length())
                files.push(f)
                cue_loaded.push(item)
                cue_files.push(f)
              }
              Err(te) => parse_errs.push(te)
            }
          Json | Yaml =>
            match parse_data_docs_loaded(item, parse_budget) {
              Ok(exprs) =>
                for expr in exprs {
                  files.push(expr_to_file(expr))
                }
              Err(tes) =>
                for te in tes {
                  parse_errs.push(te)
                }
            }
        }
      }
      if loaded.length() == 1 {
        default_file = loaded[0].spec.display
      }
      if parse_errs.is_empty() {
        match
          resolve_explicit_cue_deps(
            fs,
            cue_loaded,
            cue_files,
            cwd,
            limits,
            byte_budget,
            tags~,
            read_bytes?,
          ) {
          Ok((expanded_cue_files, d)) => {
            for i, nf in expanded_cue_files {
              if i < cue_file_indices.length() {
                files[cue_file_indices[i]] = nf
              }
            }
            deps = d
          }
          Err(errs) =>
            return if write_mod_errors_stderr(io, errs) {
              mod_errors_exit_code(errs)
            } else {
              2
            }
        }
      }
    }
  }
  let parsed_expr : @syntax.Expr? = match expr_opt {
    Some(expr_src) =>
      match @syntax.parse_expr(expr_src) {
        Ok(e) => Some(e)
        Err(err) => {
          parse_errs.push({
            file: "-e",
            err: @eval.CueError::new(
              SyntaxError,
              err.message(),
              span=err.span(),
            ),
          })
          None
        }
      }
    None => None
  }
  if !parse_errs.is_empty() {
    return if write_cue_errors_stderr(io, parse_errs) { 1 } else { 2 }
  }
  let cfg = @builtins.default_eval_config(limits~, tags~).with_package_deps(
    deps,
  )
  let session = match parsed_expr {
    Some(expr) => @eval.SchemaSession::from_files_expr(files, expr, cfg)
    None => @eval.SchemaSession::from_files(files, cfg)
  }
  emit_formatted_session(session, out_fmt, true, indent, io, default_file)
}

///|
fn is_json_schema_type_value(v : @eval.Value) -> Bool {
  fn is_js_type_str(s : String) -> Bool {
    match s {
      "null"
      | "boolean"
      | "integer"
      | "number"
      | "string"
      | "array"
      | "object" => true
      _ => false
    }
  }
  match v {
    String(s) => is_js_type_str(s)
    List(l) => {
      if l.elems.is_empty() {
        return false
      }
      for el in l.elems {
        match el {
          String(s) => if !is_js_type_str(s) { return false }
          _ => return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn struct_looks_like_json_schema(s : @eval.StructValue) -> Bool {
  for f in s.fields {
    if f.kind != Regular {
      continue
    }
    match f.name {
      "$schema"
      | "$defs"
      | "definitions"
      | "$dynamicAnchor"
      | "$dynamicRef"
      | "properties"
      | "patternProperties"
      | "additionalProperties"
      | "unevaluatedProperties"
      | "propertyNames"
      | "dependentRequired"
      | "dependentSchemas"
      | "dependencies"
      | "prefixItems"
      | "unevaluatedItems"
      | "minContains"
      | "maxContains"
      | "allOf"
      | "anyOf"
      | "oneOf"
      | "contentEncoding"
      | "contentMediaType"
      | "contentSchema" => return true
      "$id" | "$ref" =>
        match f.value {
          String(_) => return true
          _ => ()
        }
      "type" => if is_json_schema_type_value(f.value) { return true }
      _ => ()
    }
  }
  false
}

///|
fn detect_vet_noncue_schema(
  item : LoadedInput,
  limits : @eval.EvalLimits,
  budget : @eval.EvalBudget,
) -> @compat.SchemaFormat? {
  if @codec.is_openapi_document(item.content, limits~) {
    return Some(OpenApi)
  }
  let lower = ascii_lower(item.spec.display)
  if lower.has_suffix(".schema.json") {
    return Some(JsonSchema)
  }
  match item.spec.kind {
    Json =>
      match @codec.validate_strict_json_with_budget(item.content, budget) {
        Ok(expr) => {
          let v = @eval.eval_expr_with_config(
            expr,
            @eval.EvalConfig::new(limits~),
          )
          match v {
            Struct(s) if struct_looks_like_json_schema(s) => Some(JsonSchema)
            _ => None
          }
        }
        Err(_) => None
      }
    Yaml =>
      match @codec.parse_yaml_value(item.content, limits~) {
        Ok(Struct(s)) if struct_looks_like_json_schema(s) => Some(JsonSchema)
        _ => None
      }
    Cue => None
  }
}

///|
fn finish_vet(
  io : CliIo,
  json_out : Bool,
  errs : Array[VetError],
  has_io_err : Bool,
  limits : @eval.EvalLimits,
) -> Int32 {
  let desired_code = if has_io_err {
    2
  } else if !errs.is_empty() {
    1
  } else {
    0
  }
  if json_out {
    match format_vet_json_bounded(errs, limits.max_output_bytes) {
      Ok(payload) => {
        let code = write_stdout_checked(io, payload)
        if code != 0 {
          return code
        }
        desired_code
      }
      Err(limit_err) => emit_bounded_limit_err(io, limit_err)
    }
  } else if errs.is_empty() {
    desired_code
  } else if write_vet_errors_stderr(io, errs) {
    desired_code
  } else {
    2
  }
}

///|
fn all_items_json_or_yaml(
  data_loaded : Array[LoadedInput],
  start_idx : Int32,
) -> Bool {
  for i in start_idx..<data_loaded.length() {
    match data_loaded[i].spec.kind {
      Json | Yaml => ()
      Cue => return false
    }
  }
  true
}

///|
priv enum SchemaResourceSource {
  InlineMapping(String)
  MapFile(String)
}

///|
priv enum ResourceLoadFailure {
  UsageErr(String)
  VetErr(Int32, VetError)
}

///|
fn is_uri_scheme_char(ch : Char) -> Bool {
  is_ascii_alpha(ch) ||
  (ch >= '0' && ch <= '9') ||
  ch == '+' ||
  ch == '-' ||
  ch == '.'
}

///|
fn is_disallowed_uri_char(ch : Char) -> Bool {
  let code = ch.to_int()
  if code <= 0x20 || code == 0x7F {
    return true
  }
  match ch {
    '<' | '>' | '"' | '{' | '}' | '|' | '\\' | '^' | '`' => true
    _ => false
  }
}

///|
fn is_hex_digit_char(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'f') ||
  (ch >= 'A' && ch <= 'F')
}

///|
fn validate_and_normalize_resource_uri(
  raw_uri : String,
) -> Result[String, String] {
  if raw_uri.is_empty() {
    return Err("empty schema resource URI")
  }
  if has_nul_byte(raw_uri) {
    return Err("invalid schema resource URI containing NUL byte")
  }
  let chars = raw_uri.to_array()
  let len = chars.length()
  let mut hash_idx = -1
  for i in 0..<len {
    let ch = chars[i]
    if is_disallowed_uri_char(ch) {
      return Err("invalid character in schema resource URI '\{raw_uri}'")
    }
    if ch == '%' {
      if i + 2 >= len ||
        !is_hex_digit_char(chars[i + 1]) ||
        !is_hex_digit_char(chars[i + 2]) {
        return Err(
          "invalid percent-encoding in schema resource URI '\{raw_uri}'",
        )
      }
    }
    if ch == '#' {
      if hash_idx >= 0 {
        return Err(
          "invalid schema resource URI '\{raw_uri}': multiple '#' characters",
        )
      }
      hash_idx = i
    }
  }
  let base_end = if hash_idx >= 0 { hash_idx } else { len }
  if hash_idx >= 0 && hash_idx + 1 < len {
    return Err(
      "invalid schema resource URI '\{raw_uri}': non-empty fragment is not allowed",
    )
  }
  let mut colon_idx = -1
  let mut delim_idx = -1
  for j in 0..<base_end {
    let ch = chars[j]
    if (ch == '/' || ch == '?') && delim_idx < 0 {
      delim_idx = j
    } else if ch == ':' && colon_idx < 0 {
      colon_idx = j
    }
  }
  if colon_idx <= 0 || (delim_idx >= 0 && colon_idx >= delim_idx) {
    return Err(
      "invalid schema resource URI '\{raw_uri}': missing or invalid scheme",
    )
  }
  if !is_ascii_alpha(chars[0]) {
    return Err("invalid schema resource URI '\{raw_uri}': invalid scheme")
  }
  for j in 1..<colon_idx {
    if !is_uri_scheme_char(chars[j]) {
      return Err("invalid schema resource URI '\{raw_uri}': invalid scheme")
    }
  }
  if hash_idx < 0 {
    Ok(raw_uri)
  } else {
    let buf = StringBuilder()
    for j in 0..<base_end {
      buf.write_char(chars[j])
    }
    Ok(buf.to_string())
  }
}

///|
fn resolve_cli_resource_path(
  cwd : String,
  raw_path : String,
) -> Result[String, String] {
  if raw_path.is_empty() {
    return Err("empty schema resource file path")
  }
  if has_nul_byte(raw_path) {
    return Err("invalid schema resource file path containing NUL byte")
  }
  if is_absolute_path(raw_path) {
    Ok(raw_path)
  } else {
    if has_nul_byte(cwd) {
      return Err("cwd contains NUL byte")
    }
    Ok(resolve_against_cwd(cwd, raw_path))
  }
}

///|
fn dirname_of_resource_path(path : String) -> String {
  let slash = normalize_slashes(path)
  let chars = slash.to_array()
  let mut last_slash = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  if last_slash < 0 {
    return "."
  }
  if last_slash == 0 {
    return "/"
  }
  if last_slash == 2 &&
    chars.length() >= 3 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' {
    let p = StringBuilder()
    p.write_char(chars[0])
    p.write_string(":/")
    return p.to_string()
  }
  let buf = StringBuilder()
  for i in 0..<last_slash {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn parse_inline_schema_resource(
  raw : String,
) -> Result[(String, String), String] {
  let (raw_uri, path_opt) = split_flag_eq(raw)
  let raw_path = match path_opt {
    Some(p) => p
    None => return Err("invalid --schema-resource '\{raw}' (expected URI=PATH)")
  }
  let norm_uri = match validate_and_normalize_resource_uri(raw_uri) {
    Ok(u) => u
    Err(msg) => return Err(msg)
  }
  if raw_path.is_empty() {
    return Err("invalid --schema-resource '\{raw}': empty file path")
  }
  if has_nul_byte(raw_path) {
    return Err("invalid --schema-resource: file path contains NUL byte")
  }
  Ok((norm_uri, raw_path))
}

///|
fn read_resource_file_with_budget(
  path : String,
  io : CliIo,
  budget : ByteBudget,
) -> Result[String, (Int32, VetError)] {
  let rem = budget.remaining_int()
  match (io.read_file)(path, rem) {
    Err(io_err) => {
      let code : Int32 = match io_err {
        TooLarge(_, _) => {
          budget.remaining = 0L
          1
        }
        InvalidUtf8(_, bytes_read) => {
          let consumed = if bytes_read > 0 { bytes_read.to_int64() } else { 0L }
          if consumed >= budget.remaining {
            budget.remaining = 0L
          } else {
            budget.remaining -= consumed
          }
          1
        }
        NotFound(_) | IoFailure(_) => 2
      }
      Err((code, vet_error_from_io(path, io_err)))
    }
    Ok(content) => {
      let bytes = utf8_byte_len(content)
      if bytes > budget.remaining {
        let used = budget.limit - budget.remaining
        let actual = if used > 2147483647L - bytes {
          2147483647
        } else {
          (used + bytes).to_int()
        }
        budget.remaining = 0L
        let err = TooLarge(actual, clamp_int64_to_int(budget.limit))
        Err((1, vet_error_from_io(path, err)))
      } else {
        budget.remaining -= bytes
        Ok(content)
      }
    }
  }
}

///|
fn external_resource_limit_failure(count : Int32) -> ResourceLoadFailure {
  VetErr(
    1,
    vet_error_from_tagged({
      file: "",
      err: @eval.CueError::new(
        ResourceLimit,
        "external schema resource count (\{count}) exceeds limit (\{MAX_CLI_FILES})",
      ),
    }),
  )
}

///|
fn parse_schema_resource_map_json(
  map_path : String,
  content : String,
  eval_budget : @eval.EvalBudget,
) -> Result[Array[(String, String)], ResourceLoadFailure] {
  let expr = match
    @codec.validate_strict_json_with_budget(content, eval_budget) {
    Ok(e) => e
    Err(errs) => {
      for e in errs {
        if e.kind == ResourceLimit {
          return Err(
            VetErr(1, vet_error_from_tagged({ file: map_path, err: e, })),
          )
        }
      }
      let msg = if errs.is_empty() { "invalid JSON" } else { errs[0].format() }
      return Err(
        UsageErr("\{map_path}: invalid schema resource map JSON: \{msg}"),
      )
    }
  }
  let decls = match expr {
    @syntax.Expr::Struct(decls, _) => decls
    _ =>
      return Err(
        UsageErr(
          "\{map_path}: schema resource map must be a top-level JSON object",
        ),
      )
  }
  let seen_raw_keys : Map[String, Bool] = Map([])
  let entries : Array[(String, String)] = []
  let map_dir = dirname_of_resource_path(map_path)
  for decl in decls {
    match decl {
      @syntax.Decl::Field([lbl], val_expr, _, _) =>
        match (lbl.label, val_expr) {
          (
            @syntax.Label::StringLit(raw_key, _),
            @syntax.Expr::String(raw_val, _),
          ) => {
            if seen_raw_keys.contains(raw_key) {
              return Err(
                UsageErr(
                  "\{map_path}: duplicate key '\{raw_key}' in schema resource map",
                ),
              )
            }
            seen_raw_keys[raw_key] = true
            let norm_uri = match validate_and_normalize_resource_uri(raw_key) {
              Ok(u) => u
              Err(msg) => return Err(UsageErr("\{map_path}: \{msg}"))
            }
            let resolved_val = match
              resolve_cli_resource_path(map_dir, raw_val) {
              Ok(p) => p
              Err(msg) =>
                return Err(
                  UsageErr("\{map_path}: invalid path for '\{raw_key}': \{msg}"),
                )
            }
            entries.push((norm_uri, resolved_val))
          }
          (@syntax.Label::StringLit(raw_key, _), _) =>
            return Err(
              UsageErr(
                "\{map_path}: value for '\{raw_key}' in schema resource map must be a non-empty string path",
              ),
            )
          _ =>
            return Err(
              UsageErr("\{map_path}: invalid key in schema resource map"),
            )
        }
      _ =>
        return Err(
          UsageErr("\{map_path}: invalid entry in schema resource map"),
        )
    }
  }
  Ok(entries)
}

///|
fn load_external_schema_resources(
  sources : Array[SchemaResourceSource],
  io : CliIo,
  byte_budget : ByteBudget,
  eval_budget : @eval.EvalBudget,
  cwd : String,
) -> Result[Map[String, String], ResourceLoadFailure] {
  if sources.is_empty() {
    return Ok(Map([]))
  }
  let inline_seen : Map[String, Bool] = Map([])
  let mut inline_count : Int32 = 0
  let resolved_inline : Array[(String, String)] = []
  let resolved_maps : Array[String] = []
  for src in sources {
    match src {
      InlineMapping(raw) => {
        let (norm_uri, raw_path) = match parse_inline_schema_resource(raw) {
          Ok(pair) => pair
          Err(msg) => return Err(UsageErr(msg))
        }
        if inline_seen.contains(norm_uri) {
          return Err(UsageErr("duplicate schema resource URI '\{norm_uri}'"))
        }
        inline_seen[norm_uri] = true
        inline_count += 1
        if inline_count > MAX_CLI_FILES {
          return Err(external_resource_limit_failure(inline_count))
        }
        let resolved_path = match resolve_cli_resource_path(cwd, raw_path) {
          Ok(p) => p
          Err(msg) => return Err(UsageErr(msg))
        }
        resolved_inline.push((norm_uri, resolved_path))
      }
      MapFile(raw_map_path) => {
        if raw_map_path.is_empty() {
          return Err(UsageErr("empty path for flag '--schema-resource-map'"))
        }
        if has_nul_byte(raw_map_path) {
          return Err(
            UsageErr("invalid '--schema-resource-map' path containing NUL byte"),
          )
        }
        let resolved_map_path = match
          resolve_cli_resource_path(cwd, raw_map_path) {
          Ok(p) => p
          Err(msg) => return Err(UsageErr(msg))
        }
        resolved_maps.push(resolved_map_path)
      }
    }
  }
  let external_resources : Map[String, String] = Map([])
  let file_cache : Map[String, String] = Map([])
  let read_cached = fn(path : String) -> Result[String, ResourceLoadFailure] {
    match file_cache.get(path) {
      Some(content) => Ok(content)
      None =>
        match read_resource_file_with_budget(path, io, byte_budget) {
          Ok(content) => {
            file_cache[path] = content
            Ok(content)
          }
          Err((code, ve)) => Err(VetErr(code, ve))
        }
    }
  }
  let mut inline_idx = 0
  let mut map_idx = 0
  for src in sources {
    match src {
      InlineMapping(_) => {
        let (norm_uri, resolved_path) = resolved_inline[inline_idx]
        inline_idx += 1
        if external_resources.contains(norm_uri) {
          return Err(UsageErr("duplicate schema resource URI '\{norm_uri}'"))
        }
        if external_resources.length() >= MAX_CLI_FILES {
          return Err(
            external_resource_limit_failure(external_resources.length() + 1),
          )
        }
        let content = match read_cached(resolved_path) {
          Ok(c) => c
          Err(fail) => return Err(fail)
        }
        external_resources[norm_uri] = content
      }
      MapFile(_) => {
        let resolved_map_path = resolved_maps[map_idx]
        map_idx += 1
        let map_content = match
          read_resource_file_with_budget(resolved_map_path, io, byte_budget) {
          Ok(c) => c
          Err((code, ve)) => return Err(VetErr(code, ve))
        }
        let entries = match
          parse_schema_resource_map_json(
            resolved_map_path, map_content, eval_budget,
          ) {
          Ok(es) => es
          Err(fail) => return Err(fail)
        }
        let map_seen : Map[String, Bool] = Map([])
        for entry in entries {
          let (norm_uri, _) = entry
          if map_seen.contains(norm_uri) ||
            external_resources.contains(norm_uri) {
            return Err(
              UsageErr(
                "\{resolved_map_path}: duplicate schema resource URI '\{norm_uri}'",
              ),
            )
          }
          map_seen[norm_uri] = true
        }
        let new_total = external_resources.length() + entries.length()
        if new_total > MAX_CLI_FILES {
          return Err(external_resource_limit_failure(new_total))
        }
        for entry in entries {
          let (norm_uri, resolved_entry_path) = entry
          let content = match read_cached(resolved_entry_path) {
            Ok(c) => c
            Err(fail) => return Err(fail)
          }
          external_resources[norm_uri] = content
        }
      }
    }
  }
  Ok(external_resources)
}

///|
fn vet_direct_json_schema(
  io : CliIo,
  json_out : Bool,
  schema_item : LoadedInput,
  data_loaded : Array[LoadedInput],
  all_errs : Array[VetError],
  has_io_err : Bool,
  limits : @eval.EvalLimits,
  external_resources : Map[String, String],
  assert_content : Bool,
  assert_format : Bool,
) -> Int32 {
  let jsrc = if schema_item.spec.kind == Yaml {
    let json_res : Result[String, Array[@eval.CueError]] = match
      @codec.parse_yaml_value(schema_item.content, limits~) {
      Ok(yv) => @codec.export_json_value(yv, limits~)
      Err(errs) => Err(errs)
    }
    match json_res {
      Ok(s) => s
      Err(errs) => {
        for e in errs {
          all_errs.push(
            vet_error_from_tagged({ file: schema_item.spec.display, err: e, }),
          )
        }
        return finish_vet(io, json_out, all_errs, has_io_err, limits)
      }
    }
  } else {
    schema_item.content
  }
  // Probe the schema once with minimal valid JSON `"0"` so schema-level
  // errors (syntax, duplicate keys, invalid dialect/keywords, cycles, schema
  // resource limits) report `schema_item.spec.display` and stop immediately
  // without repeating per data file.
  let mut schema_and_res_bytes = utf8_byte_len(jsrc)
  external_resources.each(fn(_, res_src) {
    schema_and_res_bytes += utf8_byte_len(res_src)
  })
  let probe_limits : @eval.EvalLimits = if limits.max_source_bytes >= 0 &&
    schema_and_res_bytes <= limits.max_source_bytes.to_int64() {
    let bumped = if limits.max_source_bytes <= 2147483646 {
      limits.max_source_bytes + 1
    } else {
      2147483647
    }
    { ..limits, max_source_bytes: bumped, }
  } else {
    limits
  }
  let probe_cfg = @builtins.default_eval_config(limits=probe_limits)
  match
    @codec.vet_json_schema_with_config(
      jsrc,
      "0",
      probe_cfg,
      def_name="#Schema",
      is_yaml_data=false,
      external_resources~,
      assert_content~,
      assert_format~,
    ) {
    Ok(_) => ()
    Err(errs) => {
      let schema_errs : Array[@eval.CueError] = []
      for e in errs {
        match e.kind {
          SyntaxError | InvalidArg | CycleError | ResourceLimit =>
            schema_errs.push(e)
          _ => ()
        }
      }
      if !schema_errs.is_empty() {
        for e in schema_errs {
          all_errs.push(
            vet_error_from_tagged({ file: schema_item.spec.display, err: e, }),
          )
        }
        return finish_vet(io, json_out, all_errs, has_io_err, limits)
      }
    }
  }
  let schema_cfg = @builtins.default_eval_config(limits~)
  for i in 1..<data_loaded.length() {
    let item = data_loaded[i]
    match
      @codec.vet_json_schema_with_config(
        jsrc,
        item.content,
        schema_cfg,
        def_name="#Schema",
        is_yaml_data=item.spec.kind == Yaml,
        external_resources~,
        assert_content~,
        assert_format~,
      ) {
      Ok(_) => ()
      Err(errs) => {
        let lazy_schema_errs : Array[@eval.CueError] = []
        for e in errs {
          match e.kind {
            InvalidArg | CycleError => lazy_schema_errs.push(e)
            _ => ()
          }
        }
        if !lazy_schema_errs.is_empty() {
          for e in lazy_schema_errs {
            all_errs.push(
              vet_error_from_tagged({ file: schema_item.spec.display, err: e, }),
            )
          }
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
        for e in errs {
          all_errs.push(
            vet_error_from_tagged({ file: item.spec.display, err: e, }),
          )
        }
      }
    }
  }
  finish_vet(io, json_out, all_errs, has_io_err, limits)
}

///|
fn vet_items_against_expr_schema(
  schema_files : Array[@syntax.File],
  schema_expr : @syntax.Expr,
  schema_cfg : @eval.EvalConfig,
  data_loaded : Array[LoadedInput],
  start_idx : Int32,
  eval_budget : @eval.EvalBudget,
  all_errs : Array[VetError],
) -> Array[@eval.CueError]? {
  let init_session = @eval.SchemaSession::from_files_expr(
    schema_files,
    schema_expr,
    schema_cfg,
    budget=eval_budget,
  )
  let validated_init = match init_session.validate_schema() {
    Ok(s) => s
    Err(schema_errs) => return Some(schema_errs)
  }
  let mut reuse_session : @eval.SchemaSession? = Some(validated_init)
  for i in start_idx..<data_loaded.length() {
    let item = data_loaded[i]
    let data_exprs = match parse_data_docs_loaded(item, eval_budget) {
      Ok(es) => es
      Err(tes) => {
        for te in tes {
          all_errs.push(vet_error_from_tagged(te))
        }
        continue
      }
    }
    for data_expr in data_exprs {
      let doc_session = match reuse_session {
        Some(s) => {
          reuse_session = None
          s
        }
        None => {
          let fresh = @eval.SchemaSession::from_files_expr(
            schema_files,
            schema_expr,
            schema_cfg,
            budget=eval_budget,
          )
          match fresh.validate_schema() {
            Ok(s) => s
            Err(errs) => {
              for e in errs {
                all_errs.push(
                  vet_error_from_tagged({ file: item.spec.display, err: e, }),
                )
              }
              continue
            }
          }
        }
      }
      let unified = doc_session.unify_expr(data_expr)
      match @codec.check_concrete_session(unified) {
        Ok(_) => ()
        Err(errs) =>
          for e in errs {
            all_errs.push(
              vet_error_from_tagged({ file: item.spec.display, err: e, }),
            )
          }
      }
    }
  }
  None
}

///|
/// Validates that a JSON-Schema-only `vet` assertion flag is not combined with
/// CUE/OpenAPI schema formats, CUE packages/files, or a missing data file.
fn check_vet_assertion_flag(
  io : CliIo,
  flag_name : String,
  schema_fmt : @compat.SchemaFormat,
  classified : ClassifiedInputs,
) -> Int32? {
  match schema_fmt {
    Cue | OpenApi =>
      return Some(
        exit_with_stderr(
          io,
          "\{flag_name} is only supported for JSON Schema",
          2,
        ),
      )
    Auto | JsonSchema => ()
  }
  if classified.pkg_target is Some(_) {
    return Some(
      exit_with_stderr(
        io,
        "\{flag_name} cannot be combined with CUE packages",
        2,
      ),
    )
  }
  for spec in classified.file_specs {
    if spec.kind == Cue {
      return Some(
        exit_with_stderr(
          io,
          "\{flag_name} cannot be combined with CUE schema files",
          2,
        ),
      )
    }
  }
  if classified.file_specs.length() < 2 {
    return Some(
      exit_with_stderr(
        io,
        "vet with \{flag_name} requires a schema file followed by at least one data file",
        2,
      ),
    )
  }
  None
}

///|
fn run_vet(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  cwd : String,
) -> Int32 {
  let mut schema_expr_opt : String? = None
  let mut json_out = false
  let mut assert_content = false
  let mut assert_format = false
  let mut schema_fmt : @compat.SchemaFormat = Auto
  let tags : Map[String, String?] = Map([])
  let resource_sources : Array[SchemaResourceSource] = []
  let raw_files : Array[String] = []
  let mut end_flags = false
  let idx : Ref[Int32] = { val: 0, }
  while idx.val < args.length() {
    let arg = args[idx.val]
    if !end_flags && arg == "--" {
      end_flags = true
      idx.val += 1
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" =>
          return write_stdout_checked(io, subcommand_help_text("vet"))
        "-d" | "--schema" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) => schema_expr_opt = Some(v)
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--json" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(io, "flag '--json' does not take a value")
            return 2
          }
          json_out = true
        }
        "--content-assertion" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io, "flag '--content-assertion' does not take a value",
            )
            return 2
          }
          assert_content = true
        }
        "--format-assertion" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io, "flag '--format-assertion' does not take a value",
            )
            return 2
          }
          assert_format = true
        }
        "-t" | "--inject" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_tag_arg(v) {
                Ok((k, v_opt)) => tags.set(k, v_opt)
                Err(msg) => {
                  let _ = write_stderr_line(io, msg)
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--schema-format" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_diff_schema_format(v) {
                Some(f) => schema_fmt = f
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --schema-format '\{v}' (expected auto, cue, json-schema, or openapi)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--schema-resource" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) => resource_sources.push(InlineMapping(v))
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--schema-resource-map" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) => resource_sources.push(MapFile(v))
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        _ => {
          let _ = write_stderr_line(io, "unknown flag '\{flag}' for vet")
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
    idx.val += 1
  }
  if raw_files.is_empty() {
    let _ = write_stderr_line(io, "vet requires at least one input file or '-'")
    return 2
  }
  let classified = match
    validate_and_classify_cli_inputs(raw_files, true, "vet", fs, cwd) {
    Ok(c) => c
    Err((code, msg)) => {
      if code == 1 && json_out {
        return finish_vet(
          io,
          true,
          [
            vet_error_from_tagged({
              file: "",
              err: @eval.CueError::new(ResourceLimit, msg),
            }),
          ],
          false,
          limits,
        )
      }
      return exit_with_stderr(io, msg, code)
    }
  }
  if !resource_sources.is_empty() {
    match schema_fmt {
      Cue | OpenApi =>
        return exit_with_stderr(
          io, "--schema-resource and --schema-resource-map are only supported for JSON Schema",
          2,
        )
      Auto | JsonSchema => ()
    }
    if classified.pkg_target is Some(_) {
      return exit_with_stderr(
        io, "--schema-resource and --schema-resource-map cannot be combined with CUE packages",
        2,
      )
    }
    for spec in classified.file_specs {
      if spec.kind == Cue {
        return exit_with_stderr(
          io, "--schema-resource and --schema-resource-map cannot be combined with CUE schema files",
          2,
        )
      }
    }
    if classified.file_specs.length() < 2 {
      return exit_with_stderr(
        io, "vet with --schema-resource or --schema-resource-map requires a schema file followed by at least one data file",
        2,
      )
    }
  }
  if assert_content {
    if check_vet_assertion_flag(
        io, "--content-assertion", schema_fmt, classified,
      )
      is Some(code) {
      return code
    }
  }
  if assert_format {
    if check_vet_assertion_flag(
        io, "--format-assertion", schema_fmt, classified,
      )
      is Some(code) {
      return code
    }
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  match schema_expr_opt {
    Some(expr_src) =>
      match byte_budget.consume_text(expr_src) {
        Err(err) =>
          return finish_vet(
            io,
            json_out,
            [vet_error_from_tagged({ file: "-d", err, })],
            false,
            limits,
          )
        Ok(_) => ()
      }
    None => ()
  }
  let all_errs : Array[VetError] = []
  let mut has_io_err = false
  let eval_budget = @eval.EvalBudget::new(limits)
  let external_resources : Map[String, String] = if resource_sources.is_empty() {
    Map([])
  } else {
    match
      load_external_schema_resources(
        resource_sources, io, byte_budget, eval_budget, cwd,
      ) {
      Ok(m) => m
      Err(UsageErr(msg)) => return exit_with_stderr(io, msg, 2)
      Err(VetErr(code, ve)) => {
        all_errs.push(ve)
        if code == 2 {
          has_io_err = true
        }
        return finish_vet(io, json_out, all_errs, has_io_err, limits)
      }
    }
  }
  match (classified.pkg_target, fs) {
    (Some(pkg), Some(mfs)) =>
      match check_target_dir_ready(mfs, pkg, cwd) {
        Err(msg) => {
          all_errs.push({
            file: pkg.raw,
            path: [],
            kind: "IoError",
            message: msg,
            span: None,
            text_line: msg,
          })
          return finish_vet(io, json_out, all_errs, true, limits)
        }
        Ok(_) => ()
      }
    _ => ()
  }
  let cue_loaded : Array[LoadedInput] = []
  let data_loaded : Array[LoadedInput] = []
  let mut has_cue_spec = false
  let mut has_data_spec = false
  let mut data_spec_count = 0
  let mut first_data_load_failed = false
  let mut cue_load_failed = false
  for spec in classified.file_specs {
    if spec.kind == Cue {
      has_cue_spec = true
    } else {
      has_data_spec = true
      data_spec_count += 1
    }
    let is_first_data = spec.kind != Cue && data_spec_count == 1
    match read_input_with_budget(spec, io, byte_budget) {
      Ok(item) =>
        match item.spec.kind {
          Cue => cue_loaded.push(item)
          Json | Yaml => data_loaded.push(item)
        }
      Err((code, io_err)) => {
        if code == 2 {
          has_io_err = true
        }
        if spec.kind == Cue {
          cue_load_failed = true
        }
        if is_first_data {
          first_data_load_failed = true
        }
        all_errs.push(vet_error_from_io(spec.display, io_err))
      }
    }
  }
  order_explicit_cue_inputs(cue_loaded, cwd)
  let mut cue_files : Array[@syntax.File] = []
  let mut cue_parse_failed = false
  for item in cue_loaded {
    match parse_cue_loaded(item) {
      Ok(f) => cue_files.push(f)
      Err(te) => {
        cue_parse_failed = true
        all_errs.push(vet_error_from_tagged(te))
      }
    }
  }
  let schema_expr : @syntax.Expr? = match schema_expr_opt {
    Some(expr_src) =>
      match @syntax.parse_expr(expr_src) {
        Ok(e) => Some(e)
        Err(err) => {
          cue_parse_failed = true
          all_errs.push(
            vet_error_from_tagged({
              file: "-d",
              err: @eval.CueError::new(
                SyntaxError,
                err.message(),
                span=err.span(),
              ),
            }),
          )
          None
        }
      }
    None => None
  }
  let mut deps : Array[@eval.PackageUnit] = []
  let mut single_cue_tag = if cue_loaded.length() == 1 {
    cue_loaded[0].spec.display
  } else {
    ""
  }
  match (classified.pkg_target, fs) {
    (Some(pkg), Some(mfs)) =>
      match
        resolve_cli_package(
          mfs,
          pkg,
          cwd,
          remaining_mod_limits(limits, byte_budget),
          tags~,
          read_bytes?,
        ) {
        Ok(graph) => {
          for lf in graph.root.files {
            cue_files.push(lf.ast)
          }
          deps = graph.deps
          if graph.root.files.length() == 1 {
            single_cue_tag = graph.root.files[0].path
          }
        }
        Err(DirectTargetIo(msg)) => {
          all_errs.push({
            file: pkg.raw,
            path: [],
            kind: "IoError",
            message: msg,
            span: None,
            text_line: msg,
          })
          collect_data_parse_errors(data_loaded, eval_budget, all_errs)
          return finish_vet(io, json_out, all_errs, true, limits)
        }
        Err(ModuleErrors(errs, code)) => {
          for e in errs {
            all_errs.push(vet_error_from_mod(e))
          }
          if code == 2 {
            has_io_err = true
          }
          collect_data_parse_errors(data_loaded, eval_budget, all_errs)
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
      }
    _ => ()
  }
  if (schema_fmt == JsonSchema || schema_fmt == OpenApi) &&
    (classified.pkg_target is Some(_) || has_cue_spec) {
    let _ = write_stderr_line(
      io, "--schema-format cannot be combined with CUE schema files or packages",
    )
    return 2
  }
  if cue_load_failed || cue_parse_failed {
    collect_data_parse_errors(data_loaded, eval_budget, all_errs)
    return finish_vet(io, json_out, all_errs, has_io_err, limits)
  }
  let resolved_noncue_fmt : @compat.SchemaFormat? = match schema_fmt {
    Cue => None
    JsonSchema | OpenApi => {
      if data_spec_count < 2 {
        let _ = write_stderr_line(
          io, "vet with --schema-format requires a schema file followed by at least one data file",
        )
        return 2
      }
      if has_io_err {
        return finish_vet(io, json_out, all_errs, true, limits)
      }
      if first_data_load_failed {
        collect_data_parse_errors(data_loaded, eval_budget, all_errs)
        return finish_vet(io, json_out, all_errs, has_io_err, limits)
      }
      if data_loaded.length() < 2 {
        return finish_vet(io, json_out, all_errs, has_io_err, limits)
      }
      Some(schema_fmt)
    }
    Auto =>
      if !resource_sources.is_empty() {
        if data_spec_count < 2 {
          return exit_with_stderr(
            io, "vet with --schema-resource or --schema-resource-map requires a schema file followed by at least one data file",
            2,
          )
        }
        if has_io_err {
          return finish_vet(io, json_out, all_errs, true, limits)
        }
        if first_data_load_failed {
          collect_data_parse_errors(data_loaded, eval_budget, all_errs)
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
        if data_loaded.length() < 2 {
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
        match detect_vet_noncue_schema(data_loaded[0], limits, eval_budget) {
          Some(OpenApi) =>
            return exit_with_stderr(
              io, "--schema-resource and --schema-resource-map cannot be combined with OpenAPI schemas",
              2,
            )
          _ => Some(JsonSchema)
        }
      } else if assert_content || assert_format {
        if data_spec_count < 2 {
          let msg = if assert_content {
            "vet with --content-assertion requires a schema file followed by at least one data file"
          } else {
            "vet with --format-assertion requires a schema file followed by at least one data file"
          }
          return exit_with_stderr(io, msg, 2)
        }
        if has_io_err {
          return finish_vet(io, json_out, all_errs, true, limits)
        }
        if first_data_load_failed {
          collect_data_parse_errors(data_loaded, eval_budget, all_errs)
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
        if data_loaded.length() < 2 {
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
        match detect_vet_noncue_schema(data_loaded[0], limits, eval_budget) {
          Some(OpenApi) => {
            let msg = if assert_content {
              "--content-assertion cannot be combined with OpenAPI schemas"
            } else {
              "--format-assertion cannot be combined with OpenAPI schemas"
            }
            return exit_with_stderr(io, msg, 2)
          }
          _ => Some(JsonSchema)
        }
      } else if classified.pkg_target is None &&
        cue_loaded.is_empty() &&
        !has_io_err &&
        !first_data_load_failed &&
        data_loaded.length() >= 2 {
        detect_vet_noncue_schema(data_loaded[0], limits, eval_budget)
      } else {
        None
      }
  }
  match resolved_noncue_fmt {
    Some(noncue_fmt) => {
      let schema_item = data_loaded[0]
      let is_default_def = match schema_expr_opt {
        None => true
        Some(s) => s == "#Schema"
      }
      if noncue_fmt == JsonSchema &&
        is_default_def &&
        tags.is_empty() &&
        all_items_json_or_yaml(data_loaded, 1) {
        return vet_direct_json_schema(
          io, json_out, schema_item, data_loaded, all_errs, has_io_err, limits, external_resources,
          assert_content, assert_format,
        )
      }
      let (target_def_name, precompiled_cue_opt) : (String, String?) = if noncue_fmt ==
        OpenApi {
        match @codec.import_openapi_schema_map(schema_item.content, limits~) {
          Ok(pairs) =>
            match schema_expr_opt {
              Some(raw_sel) => {
                let mut matched_cue : String? = None
                for pair in pairs {
                  if raw_sel == "#\{pair.0}" {
                    matched_cue = Some(pair.1)
                    break
                  }
                }
                match matched_cue {
                  Some(cue_src) => ("#Schema", Some(cue_src))
                  None => {
                    all_errs.push(
                      vet_error_from_tagged({
                        file: "-d",
                        err: @eval.CueError::new(
                          InvalidArg,
                          "unknown OpenAPI schema '\{raw_sel}' (expected an exact #<Name> schema from components.schemas)",
                        ),
                      }),
                    )
                    return finish_vet(
                      io, json_out, all_errs, has_io_err, limits,
                    )
                  }
                }
              }
              None =>
                if pairs.length() == 1 {
                  ("#Schema", Some(pairs[0].1))
                } else {
                  all_errs.push(
                    vet_error_from_tagged({
                      file: schema_item.spec.display,
                      err: @eval.CueError::new(
                        InvalidArg,
                        "OpenAPI document defines \{pairs.length()} schemas; pass -d #<Name> to select one",
                      ),
                    }),
                  )
                  return finish_vet(io, json_out, all_errs, has_io_err, limits)
                }
            }
          Err(errs) => {
            for e in errs {
              all_errs.push(
                vet_error_from_tagged({
                  file: schema_item.spec.display,
                  err: e,
                }),
              )
            }
            return finish_vet(io, json_out, all_errs, has_io_err, limits)
          }
        }
      } else {
        let dn = match schema_expr_opt {
          Some(expr_src) => expr_src
          None => "#Schema"
        }
        (dn, None)
      }
      let compiled_cue_res : Result[String, Array[@eval.CueError]] = match
        precompiled_cue_opt {
        Some(cue_src) => Ok(cue_src)
        None =>
          match noncue_fmt {
            JsonSchema => {
              let json_schema_src : Result[String, Array[@eval.CueError]] = if schema_item.spec.kind ==
                Yaml {
                match @codec.parse_yaml_value(schema_item.content, limits~) {
                  Ok(yv) => @codec.export_json_value(yv, limits~)
                  Err(errs) => Err(errs)
                }
              } else {
                Ok(schema_item.content)
              }
              match json_schema_src {
                Ok(jsrc) =>
                  @codec.import_json_schema(
                    jsrc,
                    def_name=target_def_name,
                    limits~,
                    external_resources~,
                  )
                Err(errs) => Err(errs)
              }
            }
            _ =>
              Err([@eval.CueError::new(InvalidOp, "unexpected schema format")])
          }
      }
      let compiled_cue = match compiled_cue_res {
        Ok(c) => c
        Err(errs) => {
          for e in errs {
            all_errs.push(
              vet_error_from_tagged({ file: schema_item.spec.display, err: e, }),
            )
          }
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
      }
      let schema_ast = match @syntax.parse_file(compiled_cue) {
        Ok(f) => f
        Err(err) => {
          all_errs.push(
            vet_error_from_tagged({
              file: schema_item.spec.display,
              err: @eval.CueError::new(
                SyntaxError,
                err.message(),
                span=err.span(),
              ),
            }),
          )
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
      }
      let target_expr = match @syntax.parse_expr(target_def_name) {
        Ok(e) => e
        Err(err) => {
          all_errs.push(
            vet_error_from_tagged({
              file: "-d",
              err: @eval.CueError::new(
                SyntaxError,
                err.message(),
                span=err.span(),
              ),
            }),
          )
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
      }
      let schema_cfg = @builtins.default_eval_config(limits~, tags~)
      match
        vet_items_against_expr_schema(
          [schema_ast],
          target_expr,
          schema_cfg,
          data_loaded,
          1,
          eval_budget,
          all_errs,
        ) {
        Some(schema_errs) => {
          for e in schema_errs {
            all_errs.push(
              vet_error_from_tagged({ file: schema_item.spec.display, err: e, }),
            )
          }
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
        None => ()
      }
      return finish_vet(io, json_out, all_errs, has_io_err, limits)
    }
    None => ()
  }
  if classified.pkg_target is None {
    match
      resolve_explicit_cue_deps(
        fs,
        cue_loaded,
        cue_files,
        cwd,
        limits,
        byte_budget,
        tags~,
        read_bytes?,
      ) {
      Ok((expanded_cue_files, d)) => {
        cue_files = expanded_cue_files
        deps = d
      }
      Err(errs) => {
        for e in errs {
          all_errs.push(vet_error_from_mod(e))
        }
        if mod_errors_exit_code(errs) == 2 {
          has_io_err = true
        }
        collect_data_parse_errors(data_loaded, eval_budget, all_errs)
        return finish_vet(io, json_out, all_errs, has_io_err, limits)
      }
    }
  }
  let cfg = @builtins.default_eval_config(limits~, tags~).with_package_deps(
    deps,
  )
  if !has_data_spec {
    let session = match schema_expr {
      Some(expr) =>
        @eval.SchemaSession::from_files_expr(
          cue_files,
          expr,
          cfg,
          budget=eval_budget,
        )
      None =>
        @eval.SchemaSession::from_files(cue_files, cfg, budget=eval_budget)
    }
    match @codec.check_concrete_session(session) {
      Ok(_) => ()
      Err(errs) =>
        for e in errs {
          all_errs.push(
            vet_error_from_tagged({ file: single_cue_tag, err: e, }),
          )
        }
    }
    return finish_vet(io, json_out, all_errs, has_io_err, limits)
  }
  if data_loaded.is_empty() {
    return finish_vet(io, json_out, all_errs, has_io_err, limits)
  }
  match schema_expr {
    Some(expr) =>
      match
        vet_items_against_expr_schema(
          cue_files, expr, cfg, data_loaded, 0, eval_budget, all_errs,
        ) {
        Some(schema_errs) => {
          for e in schema_errs {
            all_errs.push(vet_error_from_tagged({ file: "-d", err: e, }))
          }
          collect_data_parse_errors(data_loaded, eval_budget, all_errs)
          return finish_vet(io, json_out, all_errs, has_io_err, limits)
        }
        None => ()
      }
    None =>
      for item in data_loaded {
        let data_exprs = match parse_data_docs_loaded(item, eval_budget) {
          Ok(es) => es
          Err(tes) => {
            for te in tes {
              all_errs.push(vet_error_from_tagged(te))
            }
            continue
          }
        }
        for data_expr in data_exprs {
          let combined = cue_files.copy()
          combined.push(expr_to_file(data_expr))
          let session = @eval.SchemaSession::from_files(
            combined,
            cfg,
            budget=eval_budget,
          )
          match @codec.check_concrete_session(session) {
            Ok(_) => ()
            Err(errs) =>
              for e in errs {
                all_errs.push(
                  vet_error_from_tagged({ file: item.spec.display, err: e, }),
                )
              }
          }
        }
      }
  }
  finish_vet(io, json_out, all_errs, has_io_err, limits)
}

///|
fn run_fmt(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
) -> Int32 {
  let mut check_only = false
  let raw_files : Array[String] = []
  let mut end_flags = false
  for arg in args {
    if !end_flags && arg == "--" {
      end_flags = true
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" =>
          return write_stdout_checked(io, subcommand_help_text("fmt"))
        "--check" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io, "flag '--check' does not take a value",
            )
            return 2
          }
          check_only = true
        }
        "-w" | "--write" =>
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io,
              "flag '\{flag}' does not take a value",
            )
            return 2
          }
        _ => {
          let _ = write_stderr_line(io, "unknown flag '\{flag}' for fmt")
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
  }
  let effective_raw = if raw_files.is_empty() { ["-"] } else { raw_files }
  if effective_raw.length() > MAX_CLI_FILES {
    return exit_with_stderr(
      io,
      "input file count (\{effective_raw.length()}) exceeds limit (\{MAX_CLI_FILES})",
      1,
    )
  }
  let specs : Array[InputSpec] = []
  let mut seen_stdin = false
  for raw in effective_raw {
    if has_nul_byte(raw) {
      let _ = write_stderr_line(io, "invalid path containing NUL byte")
      return 2
    }
    let (prefix_kind, path) = strip_known_prefix(raw)
    if path.is_empty() {
      let _ = write_stderr_line(io, "empty file path in argument '\{raw}'")
      return 2
    }
    match prefix_kind {
      Some(Cue) => {
        let is_stdin = path == "-"
        if is_stdin {
          if seen_stdin {
            let _ = write_stderr_line(
              io, "stdin cannot be specified more than once",
            )
            return 2
          }
          seen_stdin = true
        }
        let display = if is_stdin { raw } else { path }
        specs.push({ kind: Cue, path, is_stdin, display, })
      }
      Some(Json) | Some(Yaml) => {
        let _ = write_stderr_line(
          io,
          "fmt only accepts CUE inputs, got '\{raw}'",
        )
        return 2
      }
      None =>
        if path == "-" {
          if seen_stdin {
            let _ = write_stderr_line(
              io, "stdin cannot be specified more than once",
            )
            return 2
          }
          seen_stdin = true
          specs.push({
            kind: Cue,
            path: "-",
            is_stdin: true,
            display: "<stdin>",
          })
        } else {
          specs.push({ kind: Cue, path, is_stdin: false, display: path, })
        }
    }
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  let max_out = limits.max_output_bytes.to_int64()
  let mut used_out = 0L
  let mut has_error = false
  let mut stderr_failed = false
  let mut has_unformatted = false
  let check_w = CliBoundedWriter::new(limits.max_output_bytes)
  let pending_writes : Array[(Bool, String, String)] = []
  for spec in specs {
    let loaded = match read_input_with_budget(spec, io, byte_budget) {
      Ok(item) => item
      Err((code, io_err)) =>
        return exit_with_stderr(
          io,
          format_io_error(spec.display, io_err),
          if stderr_failed {
            2
          } else {
            code
          },
        )
    }
    let comments = match @syntax.tokenize_with_comments(loaded.content) {
      Ok(pair) => pair.1
      Err(lex_err) => {
        let syn_err = @syntax.SyntaxError::Lex(lex_err)
        if !write_cue_errors_stderr(io, [
            {
              file: spec.display,
              err: @eval.CueError::new(
                SyntaxError,
                syn_err.message(),
                span=syn_err.span(),
              ),
            },
          ]) {
          stderr_failed = true
        }
        has_error = true
        continue
      }
    }
    let file = match @syntax.parse_file(loaded.content) {
      Ok(f) => f
      Err(err) => {
        if !write_cue_errors_stderr(io, [
            {
              file: spec.display,
              err: @eval.CueError::new(
                SyntaxError,
                err.message(),
                span=err.span(),
              ),
            },
          ]) {
          stderr_failed = true
        }
        has_error = true
        continue
      }
    }
    if check_only {
      let loaded_bytes = utf8_byte_len(loaded.content)
      let cap32 = if loaded_bytes > 2147483647L {
        2147483647
      } else {
        loaded_bytes.to_int()
      }
      let is_different = match
        @syntax.format_file_with_comments_bounded(file, comments, cap32) {
        Err(_) => true
        Ok(formatted) => formatted != loaded.content
      }
      if is_different {
        has_unformatted = true
        check_w.write_string(spec.display)
        check_w.write_char('\n')
        if check_w.exceeded {
          let code = match check_w.finish(limits.max_output_bytes) {
            Err(le) => emit_bounded_limit_err(io, le)
            Ok(_) => 1
          }
          return if stderr_failed { 2 } else { code }
        }
      }
    } else if has_error || stderr_failed {
      // Previous input already failed: continue validating syntax errors in
      // remaining inputs without formatting or queuing writes/stdout.
      continue
    } else if spec.is_stdin {
      if max_out < 0L {
        let code = emit_bounded_limit_err(
          io,
          @eval.LimitError::OutputBytesExceeded(0, limits.max_output_bytes),
        )
        return if stderr_failed { 2 } else { code }
      }
      let rem64 = max_out - used_out
      let rem32 = if rem64 > 2147483647L {
        2147483647
      } else if rem64 < 0L {
        0
      } else {
        rem64.to_int()
      }
      let formatted = match
        @syntax.format_file_with_comments_bounded(file, comments, rem32) {
        Ok(s) => s
        Err(msg) => {
          let err = @eval.CueError::new(ResourceLimit, msg)
          let code = exit_with_stderr(io, err.format(), 1)
          return if stderr_failed { 2 } else { code }
        }
      }
      let out_bytes = utf8_byte_len(formatted)
      if out_bytes > rem64 {
        let code = exit_limit_delta(
          io,
          used_out,
          out_bytes,
          limits.max_output_bytes,
        )
        return if stderr_failed { 2 } else { code }
      }
      used_out += out_bytes
      pending_writes.push((true, spec.path, formatted))
    } else {
      let loaded_bytes = utf8_byte_len(loaded.content)
      let rem64 = if max_out < 0L { 0L } else { max_out - used_out }
      let cap64 = if loaded_bytes > rem64 { loaded_bytes } else { rem64 }
      let cap32 = if cap64 > 2147483647L { 2147483647 } else { cap64.to_int() }
      let formatted = match
        @syntax.format_file_with_comments_bounded(file, comments, cap32) {
        Ok(s) => s
        Err(msg) => {
          let err = @eval.CueError::new(ResourceLimit, msg)
          let code = exit_with_stderr(io, err.format(), 1)
          return if stderr_failed { 2 } else { code }
        }
      }
      if formatted != loaded.content {
        let out_bytes = utf8_byte_len(formatted)
        if max_out < 0L || out_bytes > max_out - used_out {
          let code = exit_limit_delta(
            io,
            used_out,
            out_bytes,
            limits.max_output_bytes,
          )
          return if stderr_failed { 2 } else { code }
        }
        used_out += out_bytes
        pending_writes.push((false, spec.path, formatted))
      }
    }
  }
  if stderr_failed {
    return 2
  }
  if has_error {
    return 1
  }
  if check_only {
    if has_unformatted {
      let check_text = match check_w.finish(limits.max_output_bytes) {
        Ok(s) => s
        Err(le) => return emit_bounded_limit_err(io, le)
      }
      let code = write_stdout_checked(io, check_text)
      if code != 0 {
        return code
      }
      return 1
    }
  } else {
    for pw in pending_writes {
      let (is_stdin, path, content) = pw
      if is_stdin {
        let code = write_stdout_checked(io, content)
        if code != 0 {
          return code
        }
      } else {
        match (io.write_file_atomic)(path, content) {
          Ok(_) => ()
          Err(io_err) => {
            let _ = write_stderr_line(io, format_io_error(path, io_err))
            return 2
          }
        }
      }
    }
  }
  0
}

///|
fn write_trim_errors_stderr(io : CliIo, errs : Array[@trim.TrimError]) -> Bool {
  let mut ok = true
  for err in errs {
    if !write_stderr_line(io, err.format()) {
      ok = false
    }
  }
  ok
}

///|
fn write_trim_diffs_stdout(
  io : CliIo,
  limits : @eval.EvalLimits,
  files : Array[@trim.TrimFileResult],
) -> Int32 {
  let max_out = limits.max_output_bytes.to_int64()
  let mut used_out : Int64 = 0L
  let buf = StringBuilder()
  for f in files {
    if f.changed {
      if max_out < 0L {
        return emit_bounded_limit_err(
          io,
          @eval.LimitError::OutputBytesExceeded(0, limits.max_output_bytes),
        )
      }
      let rem64 = max_out - used_out
      let rem32 = if rem64 > 2147483647L {
        2147483647
      } else if rem64 < 0L {
        0
      } else {
        rem64.to_int()
      }
      match @trim.unified_diff_bounded(f.path, f.original, f.trimmed, rem32) {
        Ok(chunk) => {
          used_out += utf8_byte_len(chunk)
          buf.write_string(chunk)
        }
        Err(OutputBytesExceeded(chunk_bytes, _)) =>
          return exit_limit_delta(
            io,
            used_out,
            chunk_bytes.to_int64(),
            limits.max_output_bytes,
          )
        Err(le) => return emit_bounded_limit_err(io, le)
      }
    }
  }
  let diff_text = buf.to_string()
  if diff_text.is_empty() {
    0
  } else {
    write_stdout_checked(io, diff_text)
  }
}

///|
fn cli_dir_of_normalized_path(path : String) -> String {
  let chars = path.to_array()
  let mut last_sep = -1
  for i, ch in chars {
    if ch == '/' || ch == '\\' {
      last_sep = i
    }
  }
  if last_sep < 0 {
    return "."
  }
  if last_sep == 0 {
    return "/"
  }
  if last_sep == 2 && chars.length() >= 3 && chars[1] == ':' {
    let buf = StringBuilder()
    buf.write_char(chars[0])
    buf.write_string(":/")
    return buf.to_string()
  }
  let buf = StringBuilder()
  for i in 0..<last_sep {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn run_trim(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  cwd : String,
) -> Int32 {
  let mut mode_diff = false
  let mut mode_check = false
  let mut mode_write = false
  let raw_files : Array[String] = []
  let mut end_flags = false
  for arg in args {
    if !end_flags && arg == "--" {
      end_flags = true
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io,
              "flag '\{flag}' does not take a value",
            )
            return 2
          }
          return write_stdout_checked(io, subcommand_help_text("trim"))
        }
        "--diff" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(io, "flag '--diff' does not take a value")
            return 2
          }
          mode_diff = true
        }
        "--check" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io, "flag '--check' does not take a value",
            )
            return 2
          }
          mode_check = true
        }
        "-w" | "--write" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io,
              "flag '\{flag}' does not take a value",
            )
            return 2
          }
          mode_write = true
        }
        _ => {
          let _ = write_stderr_line(io, "unknown flag '\{flag}' for trim")
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
  }
  let mode_count = (if mode_diff { 1 } else { 0 }) +
    (if mode_check { 1 } else { 0 }) +
    (if mode_write { 1 } else { 0 })
  if mode_count > 1 {
    let _ = write_stderr_line(io, "cannot combine --check, --write, and --diff")
    return 2
  }
  let effective_raw = if raw_files.is_empty() { ["-"] } else { raw_files }
  let classified = match
    validate_and_classify_cli_inputs(effective_raw, false, "trim", fs, cwd) {
    Ok(c) => c
    Err((code, msg)) => return exit_with_stderr(io, msg, code)
  }
  if mode_write {
    for spec in classified.file_specs {
      if spec.is_stdin {
        return exit_with_stderr(io, "cannot use --write with stdin", 2)
      }
    }
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  let trim_opts : @trim.TrimOptions = {
    ..@trim.TrimOptions::default(),
    limits,
  }
  let trim_res : Result[@trim.TrimResult, Array[@trim.TrimError]] = match
    (classified.pkg_target, fs) {
    (Some(pkg), Some(mfs)) => {
      match check_target_dir_ready(mfs, pkg, cwd) {
        Err(msg) => return exit_with_stderr(io, msg, 2)
        Ok(_) => ()
      }
      let graph = match
        @modsys.resolve_package(
          mfs,
          pkg.dir_part,
          pkg_name?=pkg.pkg_qual,
          cwd~,
          limits=remaining_mod_limits(limits, byte_budget),
        ) {
        Ok(g) => g
        Err(errs) =>
          return if write_mod_errors_stderr(io, errs) {
            mod_errors_exit_code(errs)
          } else {
            2
          }
      }
      let writable_sources : Array[(String, String)] = []
      let readonly_sources : Array[(String, String)] = []
      for lf in graph.root.files {
        if cli_dir_of_normalized_path(lf.path) == graph.root.dir {
          writable_sources.push((lf.path, lf.source))
        } else {
          readonly_sources.push((lf.path, lf.source))
        }
      }
      @trim.trim_sources(
        writable_sources,
        readonly_sources~,
        package_deps=graph.deps,
        options=trim_opts,
      )
    }
    _ => {
      let loaded = match
        load_all_inputs(classified.file_specs, io, byte_budget) {
        Ok(items) => items
        Err((code, disp, io_err)) =>
          return exit_with_stderr(io, format_io_error(disp, io_err), code)
      }
      let parsed_files : Array[@syntax.File] = []
      let parse_errs : Array[TaggedError] = []
      for item in loaded {
        match parse_cue_loaded(item) {
          Ok(f) => parsed_files.push(f)
          Err(te) => parse_errs.push(te)
        }
      }
      if !parse_errs.is_empty() {
        return if write_cue_errors_stderr(io, parse_errs) { 1 } else { 2 }
      }
      let non_stdin_paths : Array[String] = []
      let non_stdin_files : Array[@syntax.File] = []
      for i, item in loaded {
        if !item.spec.is_stdin {
          non_stdin_paths.push(item.spec.path)
          non_stdin_files.push(parsed_files[i])
        }
      }
      let deps = match fs {
        Some(mfs) if !non_stdin_paths.is_empty() =>
          match
            @modsys.resolve_files_imports(
              mfs,
              non_stdin_paths,
              non_stdin_files,
              cwd~,
              limits=remaining_mod_limits(limits, byte_budget),
            ) {
            Ok(d) => d
            Err(errs) =>
              return if write_mod_errors_stderr(io, errs) {
                mod_errors_exit_code(errs)
              } else {
                2
              }
          }
        _ => []
      }
      let sources = loaded.map(fn(item) { (item.spec.display, item.content) })
      @trim.trim_sources(sources, package_deps=deps, options=trim_opts)
    }
  }
  let result = match trim_res {
    Ok(r) => r
    Err(errs) => return if write_trim_errors_stderr(io, errs) { 1 } else { 2 }
  }
  if !result.proof_verified {
    return exit_with_stderr(io, "trim equivalence proof failed", 1)
  }
  let max_out = limits.max_output_bytes.to_int64()
  if mode_write {
    let mut total_bytes = 0L
    let mut has_changed = false
    for f in result.files {
      if f.changed {
        has_changed = true
        let f_bytes = utf8_byte_len(f.trimmed)
        if max_out < 0L || f_bytes > max_out - total_bytes {
          let reported = if f_bytes <= 2147483647L - total_bytes {
            (total_bytes + f_bytes).to_int()
          } else {
            2147483647
          }
          let err = @eval.CueError::new(
            ResourceLimit,
            @eval.LimitError::OutputBytesExceeded(
              reported,
              limits.max_output_bytes,
            ).message(),
          )
          return exit_with_stderr(io, err.format(), 1)
        }
        total_bytes += f_bytes
      }
    }
    if max_out < 0L && has_changed {
      let err = @eval.CueError::new(
        ResourceLimit,
        @eval.LimitError::OutputBytesExceeded(0, limits.max_output_bytes).message(),
      )
      return exit_with_stderr(io, err.format(), 1)
    }
    for f in result.files {
      if f.changed {
        match (io.write_file_atomic)(f.path, f.trimmed) {
          Ok(_) => ()
          Err(io_err) =>
            return exit_with_stderr(io, format_io_error(f.path, io_err), 2)
        }
      }
    }
    return 0
  }
  if mode_check {
    if result.changed {
      let buf = StringBuilder()
      let mut used_out = 0L
      for f in result.files {
        if f.changed {
          let line_bytes = utf8_byte_len(f.path) + 1L
          if max_out < 0L || line_bytes > max_out - used_out {
            let reported = if line_bytes <= 2147483647L - used_out {
              (used_out + line_bytes).to_int()
            } else {
              2147483647
            }
            let err = @eval.CueError::new(
              ResourceLimit,
              @eval.LimitError::OutputBytesExceeded(
                reported,
                limits.max_output_bytes,
              ).message(),
            )
            return exit_with_stderr(io, err.format(), 1)
          }
          used_out += line_bytes
          buf.write_string(f.path)
          buf.write_char('\n')
        }
      }
      let code = write_stdout_checked(io, buf.to_string())
      if code != 0 {
        return code
      }
      return 1
    }
    return 0
  }
  if mode_diff {
    return write_trim_diffs_stdout(io, limits, result.files)
  }
  if result.files.length() == 1 {
    write_bounded_output(io, limits, None, result.files[0].trimmed)
  } else {
    write_trim_diffs_stdout(io, limits, result.files)
  }
}

///|
fn ensure_trailing_newline(text : String) -> String {
  if text.has_suffix("\n") {
    text
  } else {
    text + "\n"
  }
}

///|
fn parse_out_path_flag(
  args : Array[String],
  idx : Ref[Int32],
  inline_val : String?,
  flag : String,
) -> Result[String, String] {
  match take_flag_value(args, idx, inline_val, flag) {
    Ok(v) =>
      if v == "--" {
        Err("missing argument for flag '\{flag}'")
      } else if v.is_empty() {
        Err("empty output path for flag '\{flag}'")
      } else if has_nul_byte(v) {
        Err("invalid output path containing NUL byte")
      } else {
        Ok(v)
      }
    Err(msg) => Err(msg)
  }
}

///|
fn write_output_file_or_stdout(
  io : CliIo,
  out_path_opt : String?,
  content : String,
) -> Int32 {
  match out_path_opt {
    Some(out_path) =>
      match (io.write_file_atomic)(out_path, content) {
        Ok(_) => 0
        Err(io_err) => {
          let _ = write_stderr_line(io, format_io_error(out_path, io_err))
          2
        }
      }
    None => write_stdout_checked(io, content)
  }
}

///|
fn write_bounded_output(
  io : CliIo,
  limits : @eval.EvalLimits,
  out_path_opt : String?,
  content : String,
) -> Int32 {
  let out_bytes = utf8_byte_len(content)
  let max_out = limits.max_output_bytes
  if max_out < 0 || out_bytes > max_out.to_int64() {
    let reported_actual = if out_bytes > 2147483647L {
      2147483647
    } else {
      out_bytes.to_int()
    }
    let err = @eval.CueError::new(
      ResourceLimit,
      @eval.LimitError::OutputBytesExceeded(reported_actual, max_out).message(),
    )
    return exit_with_stderr(io, err.format(), 1)
  }
  write_output_file_or_stdout(io, out_path_opt, content)
}

///|
fn run_import_schema(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  cwd : String,
) -> Int32 {
  let mut def_name : String = "#Schema"
  let mut out_path_opt : String? = None
  let resource_sources : Array[SchemaResourceSource] = []
  let raw_files : Array[String] = []
  let mut end_flags = false
  let idx : Ref[Int32] = { val: 0, }
  while idx.val < args.length() {
    let arg = args[idx.val]
    if !end_flags && arg == "--" {
      end_flags = true
      idx.val += 1
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" =>
          return write_stdout_checked(io, subcommand_help_text("import-schema"))
        "-d" | "--def" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              if v == "--" {
                let _ = write_stderr_line(
                  io,
                  "missing argument for flag '\{flag}'",
                )
                return 2
              } else {
                def_name = v
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "-o" | "--out" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              if v.is_empty() {
                let _ = write_stderr_line(
                  io,
                  "empty output path for flag '\{flag}'",
                )
                return 2
              } else if has_nul_byte(v) {
                let _ = write_stderr_line(
                  io, "invalid output path containing NUL byte",
                )
                return 2
              } else {
                out_path_opt = Some(v)
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--schema-resource" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) => resource_sources.push(InlineMapping(v))
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--schema-resource-map" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) => resource_sources.push(MapFile(v))
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        _ => {
          let _ = write_stderr_line(
            io,
            "unknown flag '\{flag}' for import-schema",
          )
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
    idx.val += 1
  }
  if raw_files.is_empty() {
    let _ = write_stderr_line(
      io, "import-schema requires a JSON Schema input file or '-'",
    )
    return 2
  }
  let mut stdin_count = 0
  for raw in raw_files {
    let (_, path) = strip_known_prefix(raw)
    if path == "-" {
      stdin_count += 1
    }
  }
  if stdin_count > 1 {
    let _ = write_stderr_line(io, "stdin cannot be specified more than once")
    return 2
  }
  if raw_files.length() > 1 {
    let _ = write_stderr_line(
      io,
      "import-schema accepts exactly one input, got \{raw_files.length()}",
    )
    return 2
  }
  let raw = raw_files[0]
  if has_nul_byte(raw) {
    let _ = write_stderr_line(io, "invalid path containing NUL byte")
    return 2
  }
  let (prefix_kind, path) = strip_known_prefix(raw)
  if path.is_empty() {
    let _ = write_stderr_line(io, "empty file path in argument '\{raw}'")
    return 2
  }
  let spec : InputSpec = match prefix_kind {
    Some(Json) => {
      let is_stdin = path == "-"
      let display = if is_stdin { raw } else { path }
      { kind: Json, path, is_stdin, display, }
    }
    Some(Cue) | Some(Yaml) => {
      let _ = write_stderr_line(
        io,
        "import-schema only accepts JSON Schema inputs, got '\{raw}'",
      )
      return 2
    }
    None =>
      if path == "-" {
        { kind: Json, path: "-", is_stdin: true, display: "<stdin>", }
      } else {
        let lower = ascii_lower(path)
        if lower.has_suffix(".cue") ||
          lower.has_suffix(".yaml") ||
          lower.has_suffix(".yml") {
          let _ = write_stderr_line(
            io,
            "import-schema only accepts JSON Schema inputs, got '\{raw}'",
          )
          return 2
        }
        { kind: Json, path, is_stdin: false, display: path, }
      }
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  let eval_budget = @eval.EvalBudget::new(limits)
  let external_resources : Map[String, String] = if resource_sources.is_empty() {
    Map([])
  } else {
    match
      load_external_schema_resources(
        resource_sources, io, byte_budget, eval_budget, cwd,
      ) {
      Ok(m) => m
      Err(UsageErr(msg)) => return exit_with_stderr(io, msg, 2)
      Err(VetErr(code, ve)) => return exit_with_stderr(io, ve.text_line, code)
    }
  }
  let loaded = match read_input_with_budget(spec, io, byte_budget) {
    Ok(item) => item
    Err((code, io_err)) =>
      return exit_with_stderr(io, format_io_error(spec.display, io_err), code)
  }
  match
    @codec.import_json_schema(
      loaded.content,
      def_name~,
      limits~,
      external_resources~,
    ) {
    Ok(cue_text) => {
      let output = if cue_text.has_suffix("\n") {
        cue_text
      } else {
        cue_text + "\n"
      }
      write_bounded_output(io, limits, out_path_opt, output)
    }
    Err(errs) => {
      let tagged : Array[TaggedError] = []
      for e in errs {
        tagged.push({ file: spec.display, err: e, })
      }
      if write_cue_errors_stderr(io, tagged) {
        1
      } else {
        2
      }
    }
  }
}

///|
fn run_export_schema(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  cwd : String,
) -> Int32 {
  let mut def_name_opt : String? = None
  let mut indent : Int32 = 2
  let mut out_path_opt : String? = None
  let raw_files : Array[String] = []
  let mut end_flags = false
  let idx : Ref[Int32] = { val: 0, }
  while idx.val < args.length() {
    let arg = args[idx.val]
    if !end_flags && arg == "--" {
      end_flags = true
      idx.val += 1
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" =>
          return write_stdout_checked(io, subcommand_help_text("export-schema"))
        "-d" | "--def" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              if v == "--" {
                let _ = write_stderr_line(
                  io,
                  "missing argument for flag '\{flag}'",
                )
                return 2
              } else {
                def_name_opt = Some(v)
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--indent" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_nonneg_int(v) {
                Some(n) => indent = n
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --indent value '\{v}' (expected non-negative integer)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "-o" | "--out" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              if v.is_empty() {
                let _ = write_stderr_line(
                  io,
                  "empty output path for flag '\{flag}'",
                )
                return 2
              } else if has_nul_byte(v) {
                let _ = write_stderr_line(
                  io, "invalid output path containing NUL byte",
                )
                return 2
              } else {
                out_path_opt = Some(v)
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        _ => {
          let _ = write_stderr_line(
            io,
            "unknown flag '\{flag}' for export-schema",
          )
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
    idx.val += 1
  }
  if raw_files.is_empty() {
    let _ = write_stderr_line(
      io, "export-schema requires at least one CUE input file or '-'",
    )
    return 2
  }
  let classified = match
    validate_and_classify_cli_inputs(raw_files, false, "export-schema", fs, cwd) {
    Ok(c) => c
    Err((code, msg)) => return exit_with_stderr(io, msg, code)
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  let mut cue_files : Array[@syntax.File] = []
  let mut deps : Array[@eval.PackageUnit] = []
  let mut default_file = ""
  match (classified.pkg_target, fs) {
    (Some(pkg), Some(mfs)) => {
      let graph = match
        resolve_cli_package(
          mfs,
          pkg,
          cwd,
          remaining_mod_limits(limits, byte_budget),
          read_bytes?,
        ) {
        Ok(g) => g
        Err(fail) => return exit_mod_fail(io, fail)
      }
      for lf in graph.root.files {
        cue_files.push(lf.ast)
      }
      deps = graph.deps
      if graph.root.files.length() == 1 {
        default_file = graph.root.files[0].path
      }
    }
    _ => {
      let loaded = match
        load_all_inputs(classified.file_specs, io, byte_budget) {
        Ok(items) => items
        Err((code, disp, io_err)) =>
          return exit_with_stderr(io, format_io_error(disp, io_err), code)
      }
      order_explicit_cue_inputs(loaded, cwd)
      let parse_errs : Array[TaggedError] = []
      for item in loaded {
        match parse_cue_loaded(item) {
          Ok(f) => cue_files.push(f)
          Err(te) => parse_errs.push(te)
        }
      }
      if !parse_errs.is_empty() {
        return if write_cue_errors_stderr(io, parse_errs) { 1 } else { 2 }
      }
      if loaded.length() == 1 {
        default_file = loaded[0].spec.display
      }
      match
        resolve_explicit_cue_deps(
          fs,
          loaded,
          cue_files,
          cwd,
          limits,
          byte_budget,
          read_bytes?,
        ) {
        Ok((expanded_cue_files, d)) => {
          cue_files = expanded_cue_files
          deps = d
        }
        Err(errs) =>
          return if write_mod_errors_stderr(io, errs) {
            mod_errors_exit_code(errs)
          } else {
            2
          }
      }
    }
  }
  let cfg = @builtins.default_eval_config(limits~).with_package_deps(deps)
  match
    @codec.export_json_schema_files_with_config(
      cue_files,
      cfg,
      def_name?=def_name_opt,
      indent~,
    ) {
    Ok(json_text) =>
      write_bounded_output(io, limits, out_path_opt, json_text + "\n")
    Err(errs) => {
      let tagged : Array[TaggedError] = []
      for e in errs {
        tagged.push({ file: default_file, err: e, })
      }
      if write_cue_errors_stderr(io, tagged) {
        1
      } else {
        2
      }
    }
  }
}

///|
priv enum DiffSideErr {
  DiffModFail(ModFailKind)
  DiffCueErrors(Array[TaggedError])
}

///|
fn exit_diff_side_err(io : CliIo, err : DiffSideErr) -> Int32 {
  match err {
    DiffModFail(fail) => exit_mod_fail(io, fail)
    DiffCueErrors(errs) => if write_cue_errors_stderr(io, errs) { 1 } else { 2 }
  }
}

///|
fn tag_cue_errors(
  file : String,
  errs : Array[@eval.CueError],
) -> Array[TaggedError] {
  let out : Array[TaggedError] = []
  for e in errs {
    out.push({ file, err: e, })
  }
  out
}

///|
fn strip_hash_prefix_cli(name : String) -> String {
  if !name.has_prefix("#") {
    return name
  }
  let chars = name.to_array()
  let buf = StringBuilder()
  for i in 1..<chars.length() {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn lookup_field_flexible_cli(
  s : @eval.StructValue,
  raw_name : String,
) -> @eval.Value? {
  let pref : @syntax.IdentKind = if raw_name.has_prefix("_#") {
    HiddenDef
  } else if raw_name.has_prefix("#") {
    Def
  } else if raw_name.has_prefix("_") {
    Hidden
  } else {
    Regular
  }
  for f in s.fields {
    if f.name == raw_name && f.kind == pref {
      return Some(f.value)
    }
  }
  if !raw_name.has_prefix("#") && !raw_name.has_prefix("_") {
    let def_name = "#" + raw_name
    for f in s.fields {
      if f.name == def_name && f.kind == Def {
        return Some(f.value)
      }
    }
  } else if raw_name.has_prefix("#") {
    let reg_name = strip_hash_prefix_cli(raw_name)
    for f in s.fields {
      if f.name == reg_name && f.kind == Regular {
        return Some(f.value)
      }
    }
  }
  None
}

///|
fn select_single_cue_value(
  val : @eval.Value,
  def_name_opt : String?,
) -> Result[@eval.Value, @eval.CueError] {
  match def_name_opt {
    Some(name) =>
      match val {
        Struct(s) =>
          match lookup_field_flexible_cli(s, name) {
            Some(v) => Ok(v)
            None =>
              Err(
                @eval.CueError::new(
                  UndefinedRef,
                  "definition `\{name}` not found in schema",
                ),
              )
          }
        _ =>
          Err(
            @eval.CueError::new(
              UndefinedRef,
              "definition `\{name}` not found in schema",
            ),
          )
      }
    None =>
      match val {
        Struct(s) => {
          let mut regular_count = 0
          let defs : Array[@eval.Value] = []
          for f in s.fields {
            if f.kind == Regular {
              regular_count += 1
            } else if f.kind == Def {
              defs.push(f.value)
            }
          }
          if regular_count == 0 && defs.length() == 1 {
            Ok(defs[0])
          } else if regular_count == 0 && defs.length() > 1 {
            Err(
              @eval.CueError::new(
                InvalidArg,
                "multiple definitions found in schema; specify -d <name> to select which definition to compare",
              ),
            )
          } else {
            Ok(val)
          }
        }
        _ => Ok(val)
      }
  }
}

///|
fn validate_cue_value(
  raw : @eval.Value,
  cfg : @eval.EvalConfig,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let budget = @eval.EvalBudget::new(cfg.limits)
  let checked = @eval.validate_determined_constraints(
    raw,
    budget,
    validator?=cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(checked)
  if errs.is_empty() {
    Ok(checked)
  } else {
    Err(errs)
  }
}

///|
fn cue_source_has_non_stdlib_import(content : String) -> Bool {
  match @syntax.parse_file(content) {
    Ok(ast) => {
      for imp in ast.imports {
        for spec in imp.specs {
          if !@modsys.is_stdlib_import(spec.path) {
            return true
          }
        }
      }
      false
    }
    Err(_) => false
  }
}

///|
fn classify_diff_input(
  raw : String,
  explicit_fmt : @compat.SchemaFormat,
) -> Result[(InputSpec, @compat.SchemaFormat), String] {
  if has_nul_byte(raw) {
    return Err("invalid path containing NUL byte")
  }
  let (prefix_kind, path) = strip_known_prefix(raw)
  if path.is_empty() {
    return Err("empty file path in argument '\{raw}'")
  }
  match prefix_kind {
    Some(kind) => {
      let is_stdin = path == "-"
      let display = if is_stdin { raw } else { path }
      let eff_fmt : @compat.SchemaFormat = match explicit_fmt {
        Auto =>
          match kind {
            Cue => Cue
            Json | Yaml => Auto
          }
        other => other
      }
      Ok(({ kind, path, is_stdin, display, }, eff_fmt))
    }
    None =>
      if path == "-" {
        let kind : InputKind = match explicit_fmt {
          JsonSchema => Json
          OpenApi => Yaml
          Auto | Cue => Cue
        }
        Ok(
          (
            { kind, path: "-", is_stdin: true, display: "<stdin>", },
            explicit_fmt,
          ),
        )
      } else {
        let lower = ascii_lower(path)
        if lower.has_suffix(".cue") {
          Ok(
            ({ kind: Cue, path, is_stdin: false, display: path, }, explicit_fmt),
          )
        } else if lower.has_suffix(".json") {
          Ok(
            (
              { kind: Json, path, is_stdin: false, display: path, },
              explicit_fmt,
            ),
          )
        } else if lower.has_suffix(".yaml") || lower.has_suffix(".yml") {
          Ok(
            (
              { kind: Yaml, path, is_stdin: false, display: path, },
              explicit_fmt,
            ),
          )
        } else {
          match explicit_fmt {
            Auto => Err("unsupported file extension for '\{raw}'")
            Cue =>
              Ok(({ kind: Cue, path, is_stdin: false, display: path, }, Cue))
            JsonSchema =>
              Ok(
                (
                  { kind: Json, path, is_stdin: false, display: path, },
                  JsonSchema,
                ),
              )
            OpenApi =>
              Ok(
                ({ kind: Yaml, path, is_stdin: false, display: path, }, OpenApi),
              )
          }
        }
      }
  }
}

///|
fn make_cached_module_fs(mfs : @modsys.ModuleFs) -> @modsys.ModuleFs {
  let kind_cache : Map[String, Result[@modsys.FsPathKind, @modsys.FsError]] = Map([],
  )
  let dir_cache : Map[String, Result[Array[String], @modsys.FsError]] = Map([])
  let file_cache : Map[String, Result[String, @modsys.FsError]] = Map([])
  {
    path_kind: fn(path) {
      match kind_cache.get(path) {
        Some(res) => res
        None => {
          let res = (mfs.path_kind)(path)
          kind_cache[path] = res
          res
        }
      }
    },
    list_dir: fn(path, max_entries) {
      let key = "\{path}\u{0000}\{max_entries}"
      match dir_cache.get(key) {
        Some(res) =>
          match res {
            Ok(arr) => Ok(arr.copy())
            Err(e) => Err(e)
          }
        None => {
          let res = (mfs.list_dir)(path, max_entries)
          dir_cache[key] = match res {
            Ok(arr) => Ok(arr.copy())
            Err(e) => Err(e)
          }
          res
        }
      }
    },
    read_file: fn(path, max_bytes) {
      let key = "\{path}\u{0000}\{max_bytes}"
      match file_cache.get(key) {
        Some(res) => res
        None => {
          let res = (mfs.read_file)(path, max_bytes)
          file_cache[key] = res
          res
        }
      }
    },
  }
}

///|
fn eval_diff_pkg_to_value(
  mfs : @modsys.ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  pkg : PackageTarget,
  def_name_opt : String?,
  cwd : String,
  limits : @eval.EvalLimits,
  byte_budget : ByteBudget,
) -> Result[@eval.Value, DiffSideErr] {
  let graph = match
    resolve_cli_package(
      mfs,
      pkg,
      cwd,
      remaining_mod_limits(limits, byte_budget),
      read_bytes?,
    ) {
    Ok(g) => g
    Err(fail) => return Err(DiffModFail(fail))
  }
  let cue_files : Array[@syntax.File] = []
  for lf in graph.root.files {
    cue_files.push(lf.ast)
  }
  let cfg = @builtins.default_eval_config(limits~).with_package_deps(graph.deps)
  let raw = @eval.eval_files_with_config(cue_files, cfg)
  let checked = match validate_cue_value(raw, cfg) {
    Ok(v) => v
    Err(errs) => return Err(DiffCueErrors(tag_cue_errors(pkg.raw, errs)))
  }
  match select_single_cue_value(checked, def_name_opt) {
    Ok(v) => Ok(v)
    Err(err) => Err(DiffCueErrors([{ file: pkg.raw, err, }]))
  }
}

///|
fn eval_compiled_schema_cue_text(
  cue_src : String,
  display : String,
  def_name_opt : String?,
  fallback_to_schema_def : Bool,
  limits : @eval.EvalLimits,
) -> Result[@eval.Value, DiffSideErr] {
  let cfg = @builtins.default_eval_config(limits~)
  let raw = @eval.eval_source_with_config(cue_src, cfg)
  let checked = match validate_cue_value(raw, cfg) {
    Ok(v) => v
    Err(errs) => return Err(DiffCueErrors(tag_cue_errors(display, errs)))
  }
  match checked {
    Struct(s) =>
      match def_name_opt {
        Some(name) =>
          match lookup_field_flexible_cli(s, name) {
            Some(v) => Ok(v)
            None =>
              if fallback_to_schema_def {
                match lookup_field_flexible_cli(s, "#Schema") {
                  Some(v) => Ok(v)
                  None =>
                    Err(
                      DiffCueErrors([
                        {
                          file: display,
                          err: @eval.CueError::new(
                            UndefinedRef,
                            "definition `#Schema` not found in compiled schema",
                          ),
                        },
                      ]),
                    )
                }
              } else {
                Err(
                  DiffCueErrors([
                    {
                      file: display,
                      err: @eval.CueError::new(
                        UndefinedRef,
                        "definition `\{name}` not found in schema",
                      ),
                    },
                  ]),
                )
              }
          }
        None =>
          match lookup_field_flexible_cli(s, "#Schema") {
            Some(v) => Ok(v)
            None =>
              Err(
                DiffCueErrors([
                  {
                    file: display,
                    err: @eval.CueError::new(
                      UndefinedRef,
                      "definition `#Schema` not found in compiled schema",
                    ),
                  },
                ]),
              )
          }
      }
    _ =>
      Err(
        DiffCueErrors([
          {
            file: display,
            err: @eval.CueError::new(
              InvalidArg,
              "compiled schema did not evaluate to a struct",
            ),
          },
        ]),
      )
  }
}

///|
fn eval_diff_loaded_to_value(
  loaded : LoadedInput,
  eff_fmt : @compat.SchemaFormat,
  def_name_opt : String?,
  fs : @modsys.ModuleFs?,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  cwd : String,
  limits : @eval.EvalLimits,
  byte_budget : ByteBudget,
) -> Result[@eval.Value, DiffSideErr] {
  let resolved_fmt : @compat.SchemaFormat = match eff_fmt {
    Auto =>
      if @codec.is_openapi_document(loaded.content, limits~) {
        OpenApi
      } else {
        match loaded.spec.kind {
          Cue => Cue
          Json | Yaml => JsonSchema
        }
      }
    explicit => explicit
  }
  match resolved_fmt {
    OpenApi =>
      match def_name_opt {
        Some(raw_name) => {
          let stripped = strip_hash_prefix_cli(raw_name)
          match @codec.import_openapi_schema_map(loaded.content, limits~) {
            Ok(pairs) => {
              let mut found_src : String? = None
              for pair in pairs {
                if pair.0 == stripped || pair.0 == raw_name {
                  found_src = Some(pair.1)
                  break
                }
              }
              match found_src {
                Some(cue_src) =>
                  eval_compiled_schema_cue_text(
                    cue_src,
                    loaded.spec.display,
                    None,
                    true,
                    limits,
                  )
                None =>
                  Err(
                    DiffCueErrors([
                      {
                        file: loaded.spec.display,
                        err: @eval.CueError::new(
                          UndefinedRef,
                          "schema `\{stripped}` not found in OpenAPI components.schemas",
                        ),
                      },
                    ]),
                  )
              }
            }
            Err(errs) =>
              Err(DiffCueErrors(tag_cue_errors(loaded.spec.display, errs)))
          }
        }
        None =>
          match @codec.import_openapi_schema_map(loaded.content, limits~) {
            Ok(pairs) =>
              if pairs.length() == 1 {
                eval_compiled_schema_cue_text(
                  pairs[0].1,
                  loaded.spec.display,
                  None,
                  true,
                  limits,
                )
              } else if pairs.is_empty() {
                Err(
                  DiffCueErrors([
                    {
                      file: loaded.spec.display,
                      err: @eval.CueError::new(
                        InvalidArg,
                        "no schemas found in OpenAPI document",
                      ),
                    },
                  ]),
                )
              } else {
                Err(
                  DiffCueErrors([
                    {
                      file: loaded.spec.display,
                      err: @eval.CueError::new(
                        InvalidArg,
                        "multiple OpenAPI schemas found; specify -d <name> to select which schema to compare",
                      ),
                    },
                  ]),
                )
              }
            Err(errs) =>
              Err(DiffCueErrors(tag_cue_errors(loaded.spec.display, errs)))
          }
      }
    JsonSchema => {
      let json_text = match
        @codec.validate_strict_json(loaded.content, limits~) {
        Ok(_) => loaded.content
        Err(_) =>
          match @codec.parse_yaml_value(loaded.content, limits~) {
            Ok(val) =>
              match @codec.export_json_value(val, limits~) {
                Ok(j) => j
                Err(errs) =>
                  return Err(
                    DiffCueErrors(tag_cue_errors(loaded.spec.display, errs)),
                  )
              }
            Err(_) => loaded.content
          }
      }
      match @codec.import_json_schema(json_text, limits~) {
        Ok(cue_src) =>
          eval_compiled_schema_cue_text(
            cue_src,
            loaded.spec.display,
            def_name_opt,
            true,
            limits,
          )
        Err(errs) =>
          Err(DiffCueErrors(tag_cue_errors(loaded.spec.display, errs)))
      }
    }
    Auto | Cue => {
      let mut ast = match parse_cue_loaded(loaded) {
        Ok(f) => f
        Err(te) => return Err(DiffCueErrors([te]))
      }
      let deps = if loaded.spec.is_stdin {
        []
      } else {
        match
          resolve_explicit_cue_deps(
            fs,
            [loaded],
            [ast],
            cwd,
            limits,
            byte_budget,
            read_bytes?,
          ) {
          Ok((expanded_files, d)) => {
            if !expanded_files.is_empty() {
              ast = expanded_files[0]
            }
            d
          }
          Err(errs) =>
            return Err(
              DiffModFail(ModuleErrors(errs, mod_errors_exit_code(errs))),
            )
        }
      }
      let cfg = @builtins.default_eval_config(limits~).with_package_deps(deps)
      let raw = @eval.eval_files_with_config([ast], cfg)
      let checked = match validate_cue_value(raw, cfg) {
        Ok(v) => v
        Err(errs) =>
          return Err(DiffCueErrors(tag_cue_errors(loaded.spec.display, errs)))
      }
      match select_single_cue_value(checked, def_name_opt) {
        Ok(v) => Ok(v)
        Err(err) => Err(DiffCueErrors([{ file: loaded.spec.display, err, }]))
      }
    }
  }
}

///|
fn check_pkg_diff_format(
  raw : String,
  flag_name : String,
  fmt : @compat.SchemaFormat,
) -> String? {
  match fmt {
    Auto | Cue => None
    JsonSchema =>
      Some(
        "\{flag_name} 'json-schema' cannot be used with CUE package directory target '\{raw}'",
      )
    OpenApi =>
      Some(
        "\{flag_name} 'openapi' cannot be used with CUE package directory target '\{raw}'",
      )
  }
}

///|
fn eval_mixed_pkg_and_file(
  mfs : @modsys.ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  pkg : PackageTarget,
  pkg_raw : String,
  pkg_flag_name : String,
  pkg_fmt : @compat.SchemaFormat,
  file_raw : String,
  file_fmt : @compat.SchemaFormat,
  pkg_is_old : Bool,
  def_name_opt : String?,
  io : CliIo,
  cwd : String,
  limits : @eval.EvalLimits,
  byte_budget : ByteBudget,
) -> Result[@compat.CompatReport, Int32] {
  match check_pkg_diff_format(pkg_raw, pkg_flag_name, pkg_fmt) {
    Some(msg) => return Err(exit_with_stderr(io, msg, 2))
    None => ()
  }
  match check_target_dir_ready(mfs, pkg, cwd) {
    Err(msg) => return Err(exit_with_stderr(io, msg, 2))
    Ok(_) => ()
  }
  let (file_spec, file_eff_fmt) = match
    classify_diff_input(file_raw, file_fmt) {
    Ok(pair) => pair
    Err(msg) => return Err(exit_with_stderr(io, msg, 2))
  }
  let file_loaded = match read_input_with_budget(file_spec, io, byte_budget) {
    Ok(item) => item
    Err((code, io_err)) =>
      return Err(
        exit_with_stderr(io, format_io_error(file_spec.display, io_err), code),
      )
  }
  let pkg_val = match
    eval_diff_pkg_to_value(
      mfs, read_bytes, pkg, def_name_opt, cwd, limits, byte_budget,
    ) {
    Ok(v) => v
    Err(err) => return Err(exit_diff_side_err(io, err))
  }
  let file_val = match
    eval_diff_loaded_to_value(
      file_loaded,
      file_eff_fmt,
      def_name_opt,
      Some(mfs),
      read_bytes,
      cwd,
      limits,
      byte_budget,
    ) {
    Ok(v) => v
    Err(err) => return Err(exit_diff_side_err(io, err))
  }
  let (old_val, new_val, old_label, new_label) = if pkg_is_old {
    (pkg_val, file_val, pkg.dir_part, file_spec.display)
  } else {
    (file_val, pkg_val, file_spec.display, pkg.dir_part)
  }
  match @compat.diff_values(old_val, new_val, old_label~, new_label~, limits~) {
    Ok(r) => Ok(r)
    Err(errs) =>
      Err(
        if write_cue_errors_stderr(io, tag_cue_errors("", errs)) {
          1
        } else {
          2
        },
      )
  }
}

///|
fn run_diff_schema(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  read_bytes : ((String, Int32) -> Result[Bytes, @modsys.FsError])?,
  cwd : String,
) -> Int32 {
  let mut def_name_opt : String? = None
  let mut report_format : DiffReportFormat = DiffText
  let mut old_format : @compat.SchemaFormat = Auto
  let mut new_format : @compat.SchemaFormat = Auto
  let mut fail_on_breaking = false
  let mut indent : Int32 = 2
  let mut indent_explicit = false
  let mut out_path_opt : String? = None
  let raw_files : Array[String] = []
  let mut end_flags = false
  let idx : Ref[Int32] = { val: 0, }
  while idx.val < args.length() {
    let arg = args[idx.val]
    if !end_flags && arg == "--" {
      end_flags = true
      idx.val += 1
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io,
              "flag '\{flag}' does not take a value",
            )
            return 2
          }
          return write_stdout_checked(io, subcommand_help_text("diff-schema"))
        }
        "-d" | "--def" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              if v == "--" {
                let _ = write_stderr_line(
                  io,
                  "missing argument for flag '\{flag}'",
                )
                return 2
              } else if v.is_empty() {
                let _ = write_stderr_line(
                  io,
                  "empty definition name for flag '\{flag}'",
                )
                return 2
              } else if has_nul_byte(v) {
                let _ = write_stderr_line(
                  io, "invalid definition name containing NUL byte",
                )
                return 2
              } else {
                def_name_opt = Some(v)
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--format" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_diff_report_format(v) {
                Some(fmt) => report_format = fmt
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --format '\{v}' (expected text, json, sarif, or markdown)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--old-format" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_diff_schema_format(v) {
                Some(fmt) => old_format = fmt
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --old-format '\{v}' (expected auto, cue, json-schema, or openapi)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--new-format" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_diff_schema_format(v) {
                Some(fmt) => new_format = fmt
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --new-format '\{v}' (expected auto, cue, json-schema, or openapi)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "--fail-on-breaking" => {
          if inline_val is Some(_) {
            let _ = write_stderr_line(
              io, "flag '--fail-on-breaking' does not take a value",
            )
            return 2
          }
          fail_on_breaking = true
        }
        "--indent" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_nonneg_int(v) {
                Some(n) => {
                  indent = n
                  indent_explicit = true
                }
                None => {
                  let _ = write_stderr_line(
                    io,
                    "invalid --indent value '\{v}' (expected non-negative integer)",
                  )
                  return 2
                }
              }
            Err(msg) => {
              let _ = write_stderr_line(io, msg)
              return 2
            }
          }
        "-o" | "--out" =>
          match parse_out_path_flag(args, idx, inline_val, flag) {
            Ok(v) => out_path_opt = Some(v)
            Err(msg) => return exit_with_stderr(io, msg, 2)
          }
        _ => {
          let _ = write_stderr_line(
            io,
            "unknown flag '\{flag}' for diff-schema",
          )
          return 2
        }
      }
    } else {
      raw_files.push(arg)
    }
    idx.val += 1
  }
  if indent_explicit &&
    (report_format == DiffText || report_format == DiffMarkdown) {
    let _ = write_stderr_line(
      io, "--indent is only supported with --format json or --format sarif",
    )
    return 2
  }
  if raw_files.length() != 2 {
    let _ = write_stderr_line(
      io,
      "diff-schema requires exactly 2 schema arguments (<OLD> <NEW>), got \{raw_files.length()}",
    )
    return 2
  }
  let old_raw = raw_files[0]
  let new_raw = raw_files[1]
  if has_nul_byte(old_raw) || has_nul_byte(new_raw) {
    let _ = write_stderr_line(io, "invalid path containing NUL byte")
    return 2
  }
  if has_nul_byte(cwd) {
    let _ = write_stderr_line(io, "cwd contains NUL byte")
    return 2
  }
  let old_pkg_opt = match parse_package_arg_opt(old_raw, fs, cwd) {
    Ok(p) => p
    Err((code, msg)) => return exit_with_stderr(io, msg, code)
  }
  let new_pkg_opt = match parse_package_arg_opt(new_raw, fs, cwd) {
    Ok(p) => p
    Err((code, msg)) => return exit_with_stderr(io, msg, code)
  }
  let byte_budget = ByteBudget::new(limits.max_source_bytes)
  let report_res : Result[@compat.CompatReport, Array[@eval.CueError]] = match
    (old_pkg_opt, new_pkg_opt, fs) {
    (Some(old_pkg), Some(new_pkg), Some(mfs)) => {
      match check_pkg_diff_format(old_raw, "--old-format", old_format) {
        Some(msg) => return exit_with_stderr(io, msg, 2)
        None => ()
      }
      match check_pkg_diff_format(new_raw, "--new-format", new_format) {
        Some(msg) => return exit_with_stderr(io, msg, 2)
        None => ()
      }
      match check_target_dir_ready(mfs, old_pkg, cwd) {
        Err(msg) => return exit_with_stderr(io, msg, 2)
        Ok(_) => ()
      }
      match check_target_dir_ready(mfs, new_pkg, cwd) {
        Err(msg) => return exit_with_stderr(io, msg, 2)
        Ok(_) => ()
      }
      let mod_limits = remaining_mod_limits(limits, byte_budget)
      let cached_fs = make_cached_module_fs(mfs)
      match
        @modsys.resolve_package(
          cached_fs,
          old_pkg.dir_part,
          pkg_name?=old_pkg.pkg_qual,
          cwd~,
          limits=mod_limits,
        ) {
        Err(errs) =>
          return exit_mod_fail(
            io,
            ModuleErrors(errs, mod_errors_exit_code(errs)),
          )
        Ok(_) => ()
      }
      match
        @modsys.resolve_package(
          cached_fs,
          new_pkg.dir_part,
          pkg_name?=new_pkg.pkg_qual,
          cwd~,
          limits=mod_limits,
        ) {
        Err(errs) =>
          return exit_mod_fail(
            io,
            ModuleErrors(errs, mod_errors_exit_code(errs)),
          )
        Ok(_) => ()
      }
      @compat.diff_packages(
        cached_fs,
        old_pkg.dir_part,
        new_pkg.dir_part,
        def_name?=def_name_opt,
        old_pkg?=old_pkg.pkg_qual,
        new_pkg?=new_pkg.pkg_qual,
        cwd~,
        limits=mod_limits,
      )
    }
    (None, None, _) => {
      let (old_spec, old_eff_fmt) = match
        classify_diff_input(old_raw, old_format) {
        Ok(pair) => pair
        Err(msg) => return exit_with_stderr(io, msg, 2)
      }
      let (new_spec, new_eff_fmt) = match
        classify_diff_input(new_raw, new_format) {
        Ok(pair) => pair
        Err(msg) => return exit_with_stderr(io, msg, 2)
      }
      if old_spec.is_stdin && new_spec.is_stdin {
        return exit_with_stderr(
          io, "stdin cannot be specified more than once", 2,
        )
      }
      let old_loaded = match read_input_with_budget(old_spec, io, byte_budget) {
        Ok(item) => item
        Err((code, io_err)) =>
          return exit_with_stderr(
            io,
            format_io_error(old_spec.display, io_err),
            code,
          )
      }
      let new_loaded = match read_input_with_budget(new_spec, io, byte_budget) {
        Ok(item) => item
        Err((code, io_err)) =>
          return exit_with_stderr(
            io,
            format_io_error(new_spec.display, io_err),
            code,
          )
      }
      let old_uses_modsys = fs is Some(_) &&
        !old_spec.is_stdin &&
        (old_eff_fmt == Cue || (old_eff_fmt == Auto && old_spec.kind == Cue)) &&
        (
          cue_source_has_non_stdlib_import(old_loaded.content) ||
          old_loaded.content.contains("@extern")
        )
      let new_uses_modsys = fs is Some(_) &&
        !new_spec.is_stdin &&
        (new_eff_fmt == Cue || (new_eff_fmt == Auto && new_spec.kind == Cue)) &&
        (
          cue_source_has_non_stdlib_import(new_loaded.content) ||
          new_loaded.content.contains("@extern")
        )
      if old_uses_modsys || new_uses_modsys {
        let old_val = match
          eval_diff_loaded_to_value(
            old_loaded, old_eff_fmt, def_name_opt, fs, read_bytes, cwd, limits, byte_budget,
          ) {
          Ok(v) => v
          Err(err) => return exit_diff_side_err(io, err)
        }
        let new_val = match
          eval_diff_loaded_to_value(
            new_loaded, new_eff_fmt, def_name_opt, fs, read_bytes, cwd, limits, byte_budget,
          ) {
          Ok(v) => v
          Err(err) => return exit_diff_side_err(io, err)
        }
        @compat.diff_values(
          old_val,
          new_val,
          old_label=old_spec.display,
          new_label=new_spec.display,
          limits~,
        )
      } else {
        let opts : @compat.DiffOptions = {
          old_format: old_eff_fmt,
          new_format: new_eff_fmt,
          def_name: def_name_opt,
          old_label: old_spec.display,
          new_label: new_spec.display,
          limits,
        }
        @compat.diff_schemas(
          old_loaded.content,
          new_loaded.content,
          options=opts,
        )
      }
    }
    (Some(old_pkg), None, Some(mfs)) =>
      match
        eval_mixed_pkg_and_file(
          mfs, read_bytes, old_pkg, old_raw, "--old-format", old_format, new_raw,
          new_format, true, def_name_opt, io, cwd, limits, byte_budget,
        ) {
        Ok(r) => Ok(r)
        Err(code) => return code
      }
    (None, Some(new_pkg), Some(mfs)) =>
      match
        eval_mixed_pkg_and_file(
          mfs, read_bytes, new_pkg, new_raw, "--new-format", new_format, old_raw,
          old_format, false, def_name_opt, io, cwd, limits, byte_budget,
        ) {
        Ok(r) => Ok(r)
        Err(code) => return code
      }
    (_, _, None) =>
      return exit_with_stderr(
        io, "package directory targets require a filesystem", 2,
      )
  }
  let report = match report_res {
    Ok(r) => r
    Err(errs) => {
      let tagged = tag_cue_errors("", errs)
      return if write_cue_errors_stderr(io, tagged) { 1 } else { 2 }
    }
  }
  let raw_rendered_res = match report_format {
    DiffText => @compat.format_text_bounded(report, limits.max_output_bytes)
    DiffJson =>
      @compat.format_json_bounded(report, limits.max_output_bytes, indent~)
    DiffSarif =>
      @compat.format_sarif_bounded(report, limits.max_output_bytes, indent~)
    DiffMarkdown =>
      @compat.format_markdown_bounded(report, limits.max_output_bytes)
  }
  let raw_rendered = match raw_rendered_res {
    Ok(s) => s
    Err(limit_err) => {
      let err = @eval.CueError::new(ResourceLimit, limit_err.message())
      return exit_with_stderr(io, err.format(), 1)
    }
  }
  let rendered = ensure_trailing_newline(raw_rendered)
  let write_code = write_bounded_output(io, limits, out_path_opt, rendered)
  if write_code != 0 {
    return write_code
  }
  if fail_on_breaking && !report.compatible {
    1
  } else {
    0
  }
}

///|
fn run_graph(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  cwd : String,
) -> Int32 {
  let mut graph_format : GraphFormat = GraphMermaid
  let mut include_stdlib = false
  let mut indent : Int32 = 2
  let mut indent_explicit = false
  let mut out_path_opt : String? = None
  let raw_targets : Array[String] = []
  let mut end_flags = false
  let idx : Ref[Int32] = { val: 0, }
  while idx.val < args.length() {
    let arg = args[idx.val]
    if !end_flags && arg == "--" {
      end_flags = true
      idx.val += 1
      continue
    }
    if !end_flags && arg.length() > 1 && arg.has_prefix("-") {
      let (flag, inline_val) = split_flag_eq(arg)
      match flag {
        "-h" | "--help" => {
          if inline_val is Some(_) {
            return exit_with_stderr(
              io,
              "flag '\{flag}' does not take a value",
              2,
            )
          }
          return write_stdout_checked(io, subcommand_help_text("graph"))
        }
        "--format" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_graph_format(v) {
                Some(fmt) => graph_format = fmt
                None =>
                  return exit_with_stderr(
                    io,
                    "invalid --format '\{v}' (expected mermaid, dot, or json)",
                    2,
                  )
              }
            Err(msg) => return exit_with_stderr(io, msg, 2)
          }
        "--include-stdlib" => {
          if inline_val is Some(_) {
            return exit_with_stderr(
              io, "flag '--include-stdlib' does not take a value", 2,
            )
          }
          include_stdlib = true
        }
        "--indent" =>
          match take_flag_value(args, idx, inline_val, flag) {
            Ok(v) =>
              match parse_nonneg_int(v) {
                Some(n) => {
                  indent = n
                  indent_explicit = true
                }
                None =>
                  return exit_with_stderr(
                    io,
                    "invalid --indent value '\{v}' (expected non-negative integer)",
                    2,
                  )
              }
            Err(msg) => return exit_with_stderr(io, msg, 2)
          }
        "-o" | "--out" =>
          match parse_out_path_flag(args, idx, inline_val, flag) {
            Ok(v) => out_path_opt = Some(v)
            Err(msg) => return exit_with_stderr(io, msg, 2)
          }
        _ => return exit_with_stderr(io, "unknown flag '\{flag}' for graph", 2)
      }
    } else {
      raw_targets.push(arg)
    }
    idx.val += 1
  }
  if indent_explicit && graph_format != GraphJson {
    return exit_with_stderr(
      io, "--indent is only supported with --format json", 2,
    )
  }
  if raw_targets.length() != 1 {
    return exit_with_stderr(
      io,
      "graph requires exactly 1 package directory target (<DIR[:PKG]>), got \{raw_targets.length()}",
      2,
    )
  }
  let target_raw = raw_targets[0]
  if target_raw.is_empty() {
    return exit_with_stderr(io, "empty package target", 2)
  }
  if has_nul_byte(target_raw) {
    return exit_with_stderr(io, "invalid path containing NUL byte", 2)
  }
  if has_nul_byte(cwd) {
    return exit_with_stderr(io, "cwd contains NUL byte", 2)
  }
  let mfs = match fs {
    Some(f) => f
    None =>
      return exit_with_stderr(
        io, "package directory targets require a filesystem", 2,
      )
  }
  let (dir_part, pkg_qual) = match @modsys.parse_package_target(target_raw) {
    Ok(pair) => pair
    Err(err) => return exit_with_stderr(io, err.format(), 2)
  }
  let pkg_target : PackageTarget = { raw: target_raw, dir_part, pkg_qual, }
  let mod_limits = remaining_mod_limits(
    limits,
    ByteBudget::new(limits.max_source_bytes),
  )
  let resolved = match resolve_cli_package(mfs, pkg_target, cwd, mod_limits) {
    Ok(g) => g
    Err(fail) => return exit_mod_fail(io, fail)
  }
  let dep_graph = @modsys.build_dep_graph(resolved, include_stdlib~)
  let raw_rendered_res = match graph_format {
    GraphMermaid =>
      @modsys.format_graph_mermaid_bounded(dep_graph, limits.max_output_bytes)
    GraphDot =>
      @modsys.format_graph_dot_bounded(dep_graph, limits.max_output_bytes)
    GraphJson =>
      @modsys.format_graph_json_bounded(
        dep_graph,
        limits.max_output_bytes,
        indent~,
      )
  }
  let raw_rendered = match raw_rendered_res {
    Ok(s) => s
    Err(limit_err) => {
      let err = @eval.CueError::new(ResourceLimit, limit_err.message())
      return exit_with_stderr(io, err.format(), 1)
    }
  }
  let rendered = ensure_trailing_newline(raw_rendered)
  write_bounded_output(io, limits, out_path_opt, rendered)
}

///|
fn run_lsp(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  cwd : String,
  lsp_stdio : LspStdio?,
) -> Int32 {
  for arg in args {
    if arg == "--" {
      break
    }
    if arg == "-h" || arg == "--help" {
      return write_stdout_checked(io, subcommand_help_text("lsp"))
    }
  }
  for arg in args {
    if arg == "--" {
      return exit_with_stderr(io, "unexpected argument '--' for lsp", 2)
    }
    if arg.length() > 1 && arg.has_prefix("-") {
      let (flag, _) = split_flag_eq(arg)
      if flag == "-h" || flag == "--help" {
        return exit_with_stderr(io, "flag '\{flag}' does not take a value", 2)
      }
      return exit_with_stderr(io, "unknown flag '\{flag}' for lsp", 2)
    }
    return exit_with_stderr(io, "unexpected argument '\{arg}' for lsp", 2)
  }
  let stdio = match lsp_stdio {
    Some(s) => s
    None =>
      return exit_with_stderr(
        io, "cuesmith lsp: stdio transport unavailable", 2,
      )
  }
  let root_uri : String? = if cwd.is_empty() || cwd == "." {
    None
  } else {
    Some(@lsp.path_to_uri(cwd))
  }
  let server = @lsp.LspServer::new(fs?, root_uri?, limits~)
  while true {
    match (stdio.read_chunk)(16384) {
      Ok(chunk) => {
        if chunk.length() == 0 {
          return server.exit_code()
        }
        match server.feed_bytes(chunk) {
          Ok(frames) => {
            for frame in frames {
              match (stdio.write_bytes)(frame) {
                Ok(_) => ()
                Err(err) => {
                  let _ = write_stderr_line(io, format_io_error("stdout", err))
                  return 1
                }
              }
            }
            if server.should_exit() {
              return server.exit_code()
            }
          }
          Err(err) => {
            let _ = write_stderr_line(io, err.format())
            return 1
          }
        }
      }
      Err(io_err) => {
        let _ = write_stderr_line(io, format_io_error("stdin", io_err))
        return 1
      }
    }
  }
  server.exit_code()
}

///|
/// Runs the pure CueSmith CLI command dispatcher on `args` (subcommand + flags
/// + paths, with `argv[0]` stripped by the caller) using `io` callbacks.
///
/// Exit codes:
/// - `0`: success
/// - `1`: CUE syntax/evaluation/validation/schema-translation/resource-limit/
///   UTF-8 error, or `fmt --check` found unformatted input(s)
/// - `2`: CLI usage error or host IO failure (`NotFound`, `IoFailure`, write
///   failure)
pub fn run_cli(
  args : Array[String],
  io : CliIo,
  limits? : @eval.EvalLimits,
  fs? : @modsys.ModuleFs,
  cwd~ : String = ".",
  lsp_stdio? : LspStdio,
) -> Int32 {
  run_cli_with_bytes(args, io, limits?, fs?, cwd~, lsp_stdio?)
}

///|
/// Pure target-agnostic CLI entry point with optional raw-byte filesystem reader
/// for `@embed(..., type=binary)`.
pub fn run_cli_with_bytes(
  args : Array[String],
  io : CliIo,
  limits? : @eval.EvalLimits,
  fs? : @modsys.ModuleFs,
  read_bytes? : (String, Int32) -> Result[Bytes, @modsys.FsError],
  cwd~ : String = ".",
  lsp_stdio? : LspStdio,
) -> Int32 {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  if args.is_empty() {
    let _ = write_stderr_line(io, main_help_text())
    return 2
  }
  let subcmd = args[0]
  let rest : Array[String] = []
  for i in 1..<args.length() {
    rest.push(args[i])
  }
  match subcmd {
    "eval" => run_eval_or_def(rest, io, eff_limits, fs, read_bytes, cwd, false)
    "def" => run_eval_or_def(rest, io, eff_limits, fs, read_bytes, cwd, true)
    "export" => run_export(rest, io, eff_limits, fs, read_bytes, cwd)
    "vet" => run_vet(rest, io, eff_limits, fs, read_bytes, cwd)
    "fmt" => run_fmt(rest, io, eff_limits)
    "trim" => run_trim(rest, io, eff_limits, fs, cwd)
    "import-schema" => run_import_schema(rest, io, eff_limits, cwd)
    "export-schema" =>
      run_export_schema(rest, io, eff_limits, fs, read_bytes, cwd)
    "diff-schema" => run_diff_schema(rest, io, eff_limits, fs, read_bytes, cwd)
    "graph" => run_graph(rest, io, eff_limits, fs, cwd)
    "lsp" => run_lsp(rest, io, eff_limits, fs, cwd, lsp_stdio)
    "version" | "--version" | "-V" =>
      if !rest.is_empty() {
        let _ = write_stderr_line(
          io,
          "unexpected argument '\{rest[0]}' for \{subcmd}",
        )
        2
      } else {
        write_stdout_checked(io, "cuesmith 0.4.0\n")
      }
    "help" | "--help" | "-h" =>
      if rest.is_empty() {
        write_stdout_checked(io, main_help_text())
      } else if rest.length() > 1 {
        let _ = write_stderr_line(io, "too many arguments for \{subcmd}")
        2
      } else {
        match subcommand_help_text_opt(rest[0]) {
          Some(text) => write_stdout_checked(io, text)
          None => {
            let _ = write_stderr_line(io, "unknown help topic '\{rest[0]}'")
            2
          }
        }
      }
    _ => {
      let _ = write_stderr_line(
        io,
        "unknown command '\{subcmd}'\n" + main_help_text(),
      )
      2
    }
  }
}
