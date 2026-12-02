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
fn normalize_path(path : String) -> String {
  let slash = normalize_slashes(path)
  if slash.is_empty() {
    return "."
  }
  let chars = slash.to_array()
  let (prefix, rest_start) = if chars.length() >= 2 &&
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
    if err.kind == IoError {
      return 2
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
fn write_json_escaped(buf : StringBuilder, s : String) -> Unit {
  buf.write_char('"')
  for ch in s {
    match ch {
      '"' => buf.write_string("\\\"")
      '\\' => buf.write_string("\\\\")
      '\u{08}' => buf.write_string("\\b")
      '\u{0c}' => buf.write_string("\\f")
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      _ => {
        let code = ch.to_int()
        if code < 0x20 {
          buf.write_string("\\u00")
          buf.write_char(hex_digit_lower(code >> 4))
          buf.write_char(hex_digit_lower(code))
        } else {
          buf.write_char(ch)
        }
      }
    }
  }
  buf.write_char('"')
}

///|
fn format_vet_json(errs : Array[VetError]) -> String {
  let buf = StringBuilder()
  buf.write_string("{\"ok\":")
  buf.write_string(if errs.is_empty() { "true" } else { "false" })
  buf.write_string(",\"errors\":[")
  for i, ve in errs {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string("{\"file\":")
    write_json_escaped(buf, ve.file)
    buf.write_string(",\"path\":[")
    for j, seg in ve.path {
      if j > 0 {
        buf.write_char(',')
      }
      write_json_escaped(buf, seg)
    }
    buf.write_string("],\"kind\":")
    write_json_escaped(buf, ve.kind)
    buf.write_string(",\"message\":")
    write_json_escaped(buf, ve.message)
    match ve.span {
      Some(sp) => {
        buf.write_string(",\"line\":")
        buf.write_string(sp.start.line.to_string())
        buf.write_string(",\"column\":")
        buf.write_string(sp.start.column.to_string())
      }
      None => ()
    }
    buf.write_char('}')
  }
  buf.write_string("]}\n")
  buf.to_string()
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
          #|Usage: cuesmith eval [-c|--concrete] [-e|--expression EXPR] [--out cue|json|yaml] [--indent N] [files|dir...]
          #|
        ),
      )
    "vet" =>
      Some(
        (
          #|Usage: cuesmith vet [-d|--schema EXPR] [--json] [files|dir...]
          #|
        ),
      )
    "export" =>
      Some(
        (
          #|Usage: cuesmith export [-e|--expression EXPR] [--out json|yaml|cue] [--indent N] [files|dir...]
          #|
        ),
      )
    "def" =>
      Some(
        (
          #|Usage: cuesmith def [-e|--expression EXPR] [files|dir...]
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
          #|Usage: cuesmith import-schema [-d|--def NAME] [-o|--out FILE] <SCHEMA.json | ->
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
) -> Result[@modsys.ResolvedPackageGraph, ModFailKind] {
  match check_target_dir_ready(mfs, target, cwd) {
    Err(msg) => return Err(DirectTargetIo(msg))
    Ok(_) => ()
  }
  match
    @modsys.resolve_package(
      mfs,
      target.dir_part,
      pkg_name?=target.pkg_qual,
      cwd~,
      limits=mod_limits,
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
fn parse_data_loaded(
  item : LoadedInput,
  eval_budget : @eval.EvalBudget,
) -> Result[@syntax.Expr, Array[TaggedError]] {
  let res = match item.spec.kind {
    Json => @codec.validate_strict_json_with_budget(item.content, eval_budget)
    Yaml => @codec.parse_yaml_expr_with_budget(item.content, eval_budget)
    Cue =>
      Err([@eval.CueError::new(InvalidOp, "expected JSON or YAML data input")])
  }
  match res {
    Ok(expr) => Ok(expr)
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
    match parse_data_loaded(item, eval_budget) {
      Ok(_) => ()
      Err(tes) =>
        for te in tes {
          all_errs.push(vet_error_from_tagged(te))
        }
    }
  }
}

///|
fn emit_formatted_value(
  val : @eval.Value,
  out_fmt : OutputFormat,
  concrete : Bool,
  indent : Int32,
  cfg : @eval.EvalConfig,
  io : CliIo,
  default_file : String,
) -> Int32 {
  let budget = @eval.EvalBudget::new(cfg.limits)
  let rendered_res : Result[String, Array[@eval.CueError]] = match out_fmt {
    OutJson =>
      @codec.export_json_value_with_budget(
        val,
        budget,
        indent~,
        validator?=cfg.validator_resolver,
      )
    OutYaml =>
      @codec.export_yaml_value_with_budget(
        val,
        budget,
        validator?=cfg.validator_resolver,
      )
    OutCue =>
      if concrete {
        match
          @codec.check_concrete_with_budget(
            val,
            budget,
            validator?=cfg.validator_resolver,
          ) {
          Ok(cv) =>
            @codec.format_value_with_budget(cv, budget, include_imports=true)
          Err(errs) => Err(errs)
        }
      } else {
        let checked = @eval.validate_determined_constraints(
          val,
          budget,
          validator?=cfg.validator_resolver,
        )
        let errs = @eval.collect_errors(checked)
        if !errs.is_empty() {
          Err(errs)
        } else {
          @codec.format_value_with_budget(checked, budget, include_imports=true)
        }
      }
  }
  match rendered_res {
    Ok(text) => write_stdout_checked(io, text + "\n")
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
fn resolve_explicit_cue_deps(
  fs : @modsys.ModuleFs?,
  cue_loaded : Array[LoadedInput],
  cue_files : Array[@syntax.File],
  cwd : String,
  limits : @eval.EvalLimits,
  byte_budget : ByteBudget,
) -> Result[Array[@eval.PackageUnit], Array[@modsys.ModError]] {
  match fs {
    None => Ok([])
    Some(mfs) =>
      if cue_files.is_empty() {
        Ok([])
      } else {
        let cue_paths = cue_loaded.map(fn(item) { item.spec.path })
        @modsys.resolve_files_imports(
          mfs,
          cue_paths,
          cue_files,
          cwd~,
          limits=remaining_mod_limits(limits, byte_budget),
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
  cwd : String,
  is_def : Bool,
) -> Int32 {
  let cmd_name = if is_def { "def" } else { "eval" }
  let mut concrete = false
  let mut expr_opt : String? = None
  let mut out_fmt : OutputFormat = OutCue
  let mut indent : Int32 = 2
  let mut indent_explicit = false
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
  let files : Array[@syntax.File] = []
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
          resolve_explicit_cue_deps(fs, loaded, files, cwd, limits, byte_budget) {
          Ok(d) => deps = d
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
  let cfg = @builtins.default_eval_config(limits~).with_package_deps(deps)
  let val = match parsed_expr {
    Some(expr) => @eval.eval_files_expr_with_config(files, expr, cfg)
    None => @eval.eval_files_with_config(files, cfg)
  }
  emit_formatted_value(val, out_fmt, concrete, indent, cfg, io, default_file)
}

///|
fn run_export(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  cwd : String,
) -> Int32 {
  let mut expr_opt : String? = None
  let mut out_fmt : OutputFormat = OutJson
  let mut indent : Int32 = 2
  let mut indent_explicit = false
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
        match parse_data_loaded(item, parse_budget) {
          Ok(expr) => files.push(expr_to_file(expr))
          Err(tes) =>
            for te in tes {
              parse_errs.push(te)
            }
        }
      }
    }
    _ => {
      for item in loaded {
        match item.spec.kind {
          Cue =>
            match parse_cue_loaded(item) {
              Ok(f) => {
                files.push(f)
                cue_loaded.push(item)
                cue_files.push(f)
              }
              Err(te) => parse_errs.push(te)
            }
          Json | Yaml =>
            match parse_data_loaded(item, parse_budget) {
              Ok(expr) => files.push(expr_to_file(expr))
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
            fs, cue_loaded, cue_files, cwd, limits, byte_budget,
          ) {
          Ok(d) => deps = d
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
  let cfg = @builtins.default_eval_config(limits~).with_package_deps(deps)
  let val = match parsed_expr {
    Some(expr) => @eval.eval_files_expr_with_config(files, expr, cfg)
    None => @eval.eval_files_with_config(files, cfg)
  }
  emit_formatted_value(val, out_fmt, true, indent, cfg, io, default_file)
}

///|
fn finish_vet(
  io : CliIo,
  json_out : Bool,
  errs : Array[VetError],
  has_io_err : Bool,
) -> Int32 {
  let desired_code = if has_io_err {
    2
  } else if !errs.is_empty() {
    1
  } else {
    0
  }
  if json_out {
    let payload = format_vet_json(errs)
    let code = write_stdout_checked(io, payload)
    if code != 0 {
      return code
    }
    desired_code
  } else if errs.is_empty() {
    desired_code
  } else if write_vet_errors_stderr(io, errs) {
    desired_code
  } else {
    2
  }
}

///|
fn run_vet(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
  fs : @modsys.ModuleFs?,
  cwd : String,
) -> Int32 {
  let mut schema_expr_opt : String? = None
  let mut json_out = false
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
        )
      }
      return exit_with_stderr(io, msg, code)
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
          )
        Ok(_) => ()
      }
    None => ()
  }
  let all_errs : Array[VetError] = []
  let mut has_io_err = false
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
          return finish_vet(io, json_out, all_errs, true)
        }
        Ok(_) => ()
      }
    _ => ()
  }
  let cue_loaded : Array[LoadedInput] = []
  let data_loaded : Array[LoadedInput] = []
  let mut has_data_spec = false
  let mut cue_load_failed = false
  for spec in classified.file_specs {
    if spec.kind != Cue {
      has_data_spec = true
    }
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
        all_errs.push(vet_error_from_io(spec.display, io_err))
      }
    }
  }
  let cue_files : Array[@syntax.File] = []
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
  let eval_budget = @eval.EvalBudget::new(limits)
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
          return finish_vet(io, json_out, all_errs, true)
        }
        Err(ModuleErrors(errs, code)) => {
          for e in errs {
            all_errs.push(vet_error_from_mod(e))
          }
          if code == 2 {
            has_io_err = true
          }
          collect_data_parse_errors(data_loaded, eval_budget, all_errs)
          return finish_vet(io, json_out, all_errs, has_io_err)
        }
      }
    _ => ()
  }
  if cue_load_failed || cue_parse_failed {
    collect_data_parse_errors(data_loaded, eval_budget, all_errs)
    return finish_vet(io, json_out, all_errs, has_io_err)
  }
  if classified.pkg_target is None {
    match
      resolve_explicit_cue_deps(
        fs, cue_loaded, cue_files, cwd, limits, byte_budget,
      ) {
      Ok(d) => deps = d
      Err(errs) => {
        for e in errs {
          all_errs.push(vet_error_from_mod(e))
        }
        if mod_errors_exit_code(errs) == 2 {
          has_io_err = true
        }
        collect_data_parse_errors(data_loaded, eval_budget, all_errs)
        return finish_vet(io, json_out, all_errs, has_io_err)
      }
    }
  }
  let cfg = @builtins.default_eval_config(limits~).with_package_deps(deps)
  if !has_data_spec {
    let val = match schema_expr {
      Some(expr) => @eval.eval_files_expr_with_config(cue_files, expr, cfg)
      None => @eval.eval_files_with_config(cue_files, cfg)
    }
    match
      @codec.check_concrete_with_budget(
        val,
        eval_budget,
        validator?=cfg.validator_resolver,
      ) {
      Ok(_) => ()
      Err(errs) =>
        for e in errs {
          all_errs.push(
            vet_error_from_tagged({ file: single_cue_tag, err: e, }),
          )
        }
    }
    return finish_vet(io, json_out, all_errs, has_io_err)
  }
  if data_loaded.is_empty() {
    return finish_vet(io, json_out, all_errs, has_io_err)
  }
  match schema_expr {
    Some(expr) => {
      let raw_schema = @eval.eval_files_expr_with_config(cue_files, expr, cfg)
      let checked_schema = @eval.validate_determined_constraints(
        raw_schema,
        eval_budget,
        validator?=cfg.validator_resolver,
      )
      let schema_errs = @eval.collect_errors(checked_schema)
      if !schema_errs.is_empty() {
        for e in schema_errs {
          all_errs.push(vet_error_from_tagged({ file: "-d", err: e, }))
        }
        collect_data_parse_errors(data_loaded, eval_budget, all_errs)
        return finish_vet(io, json_out, all_errs, has_io_err)
      }
      let data_cfg = { ..cfg, package_deps: [], }
      for item in data_loaded {
        let data_expr = match parse_data_loaded(item, eval_budget) {
          Ok(e) => e
          Err(tes) => {
            for te in tes {
              all_errs.push(vet_error_from_tagged(te))
            }
            continue
          }
        }
        let data_val = @eval.eval_expr_with_config(data_expr, data_cfg)
        let unified = @eval.unify(checked_schema, data_val, eval_budget)
        match
          @codec.check_concrete_with_budget(
            unified,
            eval_budget,
            validator?=cfg.validator_resolver,
          ) {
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
    None =>
      for item in data_loaded {
        let data_expr = match parse_data_loaded(item, eval_budget) {
          Ok(e) => e
          Err(tes) => {
            for te in tes {
              all_errs.push(vet_error_from_tagged(te))
            }
            continue
          }
        }
        let combined = cue_files.copy()
        combined.push(expr_to_file(data_expr))
        let val = @eval.eval_files_with_config(combined, cfg)
        match
          @codec.check_concrete_with_budget(
            val,
            eval_budget,
            validator?=cfg.validator_resolver,
          ) {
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
  finish_vet(io, json_out, all_errs, has_io_err)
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
  let mut has_error = false
  let mut stderr_failed = false
  let unformatted : Array[String] = []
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
    let formatted = match @cuesmith.format(loaded.content) {
      Ok(s) => s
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
      if formatted != loaded.content {
        unformatted.push(spec.display)
      }
    } else if spec.is_stdin {
      let code = write_stdout_checked(io, formatted)
      if code != 0 {
        return code
      }
    } else if formatted != loaded.content {
      match (io.write_file_atomic)(spec.path, formatted) {
        Ok(_) => ()
        Err(io_err) => {
          let _ = write_stderr_line(io, format_io_error(spec.display, io_err))
          return 2
        }
      }
    }
  }
  if check_only {
    if !unformatted.is_empty() {
      let buf = StringBuilder()
      for name in unformatted {
        buf.write_string(name)
        buf.write_char('\n')
      }
      let code = write_stdout_checked(io, buf.to_string())
      if code != 0 {
        return code
      }
      return if stderr_failed { 2 } else { 1 }
    }
  }
  if stderr_failed {
    2
  } else if has_error {
    1
  } else {
    0
  }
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
  files : Array[@trim.TrimFileResult],
) -> Int32 {
  let buf = StringBuilder()
  for f in files {
    if f.changed {
      buf.write_string(@trim.unified_diff(f.path, f.original, f.trimmed))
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
      @trim.trim_package(
        mfs,
        pkg.dir_part,
        pkg_name?=pkg.pkg_qual,
        cwd~,
        options=trim_opts,
        mod_limits=remaining_mod_limits(limits, byte_budget),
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
  if mode_write {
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
      for f in result.files {
        if f.changed {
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
    return write_trim_diffs_stdout(io, result.files)
  }
  if result.files.length() == 1 {
    write_stdout_checked(io, result.files[0].trimmed)
  } else {
    write_trim_diffs_stdout(io, result.files)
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
fn run_import_schema(
  args : Array[String],
  io : CliIo,
  limits : @eval.EvalLimits,
) -> Int32 {
  let mut def_name : String = "#Schema"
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
  let loaded = match read_input_with_budget(spec, io, byte_budget) {
    Ok(item) => item
    Err((code, io_err)) =>
      return exit_with_stderr(io, format_io_error(spec.display, io_err), code)
  }
  match @codec.import_json_schema(loaded.content, def_name~, limits~) {
    Ok(cue_text) => {
      let output = if cue_text.has_suffix("\n") {
        cue_text
      } else {
        cue_text + "\n"
      }
      write_output_file_or_stdout(io, out_path_opt, output)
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
  let cue_files : Array[@syntax.File] = []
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
          fs, loaded, cue_files, cwd, limits, byte_budget,
        ) {
        Ok(d) => deps = d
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
      write_output_file_or_stdout(io, out_path_opt, json_text + "\n")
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
    "eval" => run_eval_or_def(rest, io, eff_limits, fs, cwd, false)
    "def" => run_eval_or_def(rest, io, eff_limits, fs, cwd, true)
    "export" => run_export(rest, io, eff_limits, fs, cwd)
    "vet" => run_vet(rest, io, eff_limits, fs, cwd)
    "fmt" => run_fmt(rest, io, eff_limits)
    "trim" => run_trim(rest, io, eff_limits, fs, cwd)
    "import-schema" => run_import_schema(rest, io, eff_limits)
    "export-schema" => run_export_schema(rest, io, eff_limits, fs, cwd)
    "version" | "--version" | "-V" =>
      if !rest.is_empty() {
        let _ = write_stderr_line(
          io,
          "unexpected argument '\{rest[0]}' for \{subcmd}",
        )
        2
      } else {
        write_stdout_checked(io, "cuesmith 0.1.0\n")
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
