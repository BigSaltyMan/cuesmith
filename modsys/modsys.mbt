///|
pub const DEFAULT_MAX_MOD_FILES : Int32 = 256

///|
pub const DEFAULT_MAX_PACKAGES : Int32 = 64

///|
pub const DEFAULT_MAX_IMPORT_DEPTH : Int32 = 32

///|
pub const DEFAULT_MAX_DIR_ENTRIES : Int32 = 4096

///|
/// Resource limits governing module discovery, directory traversal, and evaluation.
#derive(Eq, Debug)
pub(all) struct ModLimits {
  max_files : Int32
  max_packages : Int32
  max_import_depth : Int32
  max_dir_entries : Int32
  eval_limits : @eval.EvalLimits
}

///|
/// Returns the default `ModLimits`.
pub fn ModLimits::default() -> ModLimits {
  {
    max_files: DEFAULT_MAX_MOD_FILES,
    max_packages: DEFAULT_MAX_PACKAGES,
    max_import_depth: DEFAULT_MAX_IMPORT_DEPTH,
    max_dir_entries: DEFAULT_MAX_DIR_ENTRIES,
    eval_limits: @eval.EvalLimits::default(),
  }
}

///|
/// Kind of filesystem entry reported by `ModuleFs::path_kind`.
#derive(Eq, Debug)
pub(all) enum FsPathKind {
  Missing
  File
  Dir
  SymlinkOrSpecial
}

///|
/// Low-level filesystem error reported by `ModuleFs` callbacks.
#derive(Eq, Debug)
pub(all) enum FsError {
  NotFound(String)
  TooLarge(Int32, Int32)
  InvalidUtf8(String)
  SymlinkRejected(String)
  PathEscape(String)
  IoFailure(String)
}

///|
/// Abstract, fail-closed filesystem interface used by the module system.
pub(all) struct ModuleFs {
  read_file : (String, Int32) -> Result[String, FsError]
  list_dir : (String, Int32) -> Result[Array[String], FsError]
  path_kind : (String) -> Result[FsPathKind, FsError]
}

///|
/// Parsed `cue.mod/module.cue` manifest metadata.
#derive(Eq, Debug)
pub(all) struct ModuleManifest {
  root_dir : String
  raw_module : String
  import_prefix : String
  major_version : String?
  language_version : String?
}

///|
/// A loaded and parsed `.cue` source file belonging to a package.
#derive(Eq, Debug)
pub(all) struct LoadedFile {
  path : String
  source : String
  ast : @syntax.File
}

///|
/// A resolved CUE package and its loaded source files.
#derive(Eq, Debug)
pub(all) struct LoadedPackage {
  import_path : String?
  dir : String
  pkg_name : String
  files : Array[LoadedFile]
}

///|
/// Result of resolving a target package and its topological dependencies.
#derive(Eq, Debug)
pub(all) struct ResolvedPackageGraph {
  manifest : ModuleManifest?
  root : LoadedPackage
  deps : Array[@eval.PackageUnit]
}

///|
/// Diagnostic category for module discovery, import resolution, and evaluation errors.
#derive(Eq, Debug)
pub(all) enum ModErrorKind {
  InvalidPath
  PathEscape
  SymlinkRejected
  InvalidManifest
  PackageNotFound
  AmbiguousPackage
  EmptyPackage
  PackageMismatch
  InvalidImport
  ImportCycle
  ParseError
  EvalError
  ResourceLimit
  IoError
}

///|
/// Structured module system diagnostic.
#derive(Eq, Debug)
pub(all) struct ModError {
  kind : ModErrorKind
  path : String
  message : String
  span : @syntax.Span?
}

///|
/// Formats `self` as a human-readable diagnostic string.
pub fn ModError::format(self : ModError) -> String {
  let loc = match self.span {
    Some(sp) =>
      if self.path.is_empty() {
        "\{sp.start.line}:\{sp.start.column}: "
      } else {
        "\{self.path}:\{sp.start.line}:\{sp.start.column}: "
      }
    None => if self.path.is_empty() { "" } else { "\{self.path}: " }
  }
  "\{loc}\{self.message}"
}

///|
/// Converts `self` into an `@eval.CueError`.
pub fn ModError::to_cue_error(self : ModError) -> @eval.CueError {
  let cue_kind : @eval.CueErrorKind = match self.kind {
    ParseError => SyntaxError
    ResourceLimit => ResourceLimit
    PackageNotFound => UndefinedRef
    ImportCycle => CycleError
    _ => InvalidOp
  }
  @eval.CueError::new(cue_kind, self.format(), span?=self.span)
}

///|
fn mod_err(
  kind : ModErrorKind,
  path : String,
  message : String,
  span? : @syntax.Span,
) -> ModError {
  { kind, path, message, span, }
}

///|
fn fs_err_to_mod_err(path : String, err : FsError) -> ModError {
  match err {
    NotFound(msg) => mod_err(PackageNotFound, path, msg)
    TooLarge(actual, limit) =>
      mod_err(
        ResourceLimit,
        path,
        "size or count (\{actual}) exceeds limit (\{limit})",
      )
    InvalidUtf8(msg) => mod_err(ParseError, path, msg)
    SymlinkRejected(msg) => mod_err(SymlinkRejected, path, msg)
    PathEscape(msg) => mod_err(PathEscape, path, msg)
    IoFailure(msg) => mod_err(IoError, path, msg)
  }
}

///|
fn is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_whitespace_char(ch : Char) -> Bool {
  ch == ' ' ||
  ch == '\t' ||
  ch == '\n' ||
  ch == '\r' ||
  ch == '\u{000B}' ||
  ch == '\u{000C}'
}

///|
fn contains_nul(s : String) -> Bool {
  for ch in s {
    if ch == '\u{0000}' {
      return true
    }
  }
  false
}

///|
fn utf8_byte_len_bounded(s : String, limit : Int64) -> Int64 {
  let mut total : Int64 = 0L
  for ch in s {
    let cp = ch.to_int()
    let n : Int64 = if cp <= 0x7F {
      1L
    } else if cp <= 0x7FF {
      2L
    } else if cp <= 0xFFFF {
      3L
    } else {
      4L
    }
    total += n
    if limit >= 0L && total > limit {
      return total
    }
  }
  total
}

///|
fn is_valid_pkg_name(name : String) -> Bool {
  if name.is_empty() || name == "_" || contains_nul(name) {
    return false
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
fn last_slash_segment(path : String) -> String {
  let chars = path.to_array()
  let mut last_sep = -1
  for i, ch in chars {
    if ch == '/' || ch == '\\' {
      last_sep = i
    }
  }
  let buf = StringBuilder()
  for i in (last_sep + 1)..<chars.length() {
    buf.write_char(chars[i])
  }
  buf.to_string()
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
fn parent_dir(norm_path : String) -> String? {
  if norm_path == "." || norm_path == "/" {
    return None
  }
  let chars = norm_path.to_array()
  if chars.length() == 3 &&
    is_ascii_alpha(chars[0]) &&
    chars[1] == ':' &&
    chars[2] == '/' {
    return None
  }
  let mut last_slash = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  if last_slash < 0 {
    return Some(".")
  }
  if last_slash == 0 {
    return Some("/")
  }
  if last_slash == 2 && is_ascii_alpha(chars[0]) && chars[1] == ':' {
    let buf = StringBuilder()
    buf.write_char(chars[0])
    buf.write_string(":/")
    return Some(buf.to_string())
  }
  let buf = StringBuilder()
  for i in 0..<last_slash {
    buf.write_char(chars[i])
  }
  Some(buf.to_string())
}

///|
fn direct_parent_and_name(norm_path : String) -> (String, String)? {
  match parent_dir(norm_path) {
    None => None
    Some(p) => Some((p, last_slash_segment(norm_path)))
  }
}

///|
fn path_starts_with_dotdot(norm_path : String) -> Bool {
  norm_path == ".." || norm_path.has_prefix("../")
}

///|
/// In-memory filesystem for deterministic, sandboxed module resolution tests.
pub struct MemoryFs {
  priv files : Map[String, String]
  priv bytes_files : Map[String, Bytes]
  priv dirs : Map[String, Bool]
  priv symlinks : Map[String, Bool]
}

///|
/// Creates an empty `MemoryFs`.
pub fn MemoryFs::new() -> MemoryFs {
  {
    files: Map([]),
    bytes_files: Map([]),
    dirs: Map([(".", true)]),
    symlinks: Map([]),
  }
}

///|
fn MemoryFs::ensure_parent_dirs(self : MemoryFs, norm_path : String) -> Unit {
  let mut cur = parent_dir(norm_path)
  while cur is Some(dir) {
    self.dirs.set(dir, true)
    cur = parent_dir(dir)
  }
}

///|
/// Adds or overwrites a file at `path` with `content`, creating parent dirs.
pub fn MemoryFs::add_file(
  self : MemoryFs,
  path : String,
  content : String,
) -> Unit {
  let norm = normalize_path(path)
  self.ensure_parent_dirs(norm)
  self.bytes_files.remove(norm)
  self.files.set(norm, content)
}

///|
/// Adds or overwrites a binary file at `path` with raw `data`, creating parent dirs.
pub fn MemoryFs::add_bytes_file(
  self : MemoryFs,
  path : String,
  data : Bytes,
) -> Unit {
  let norm = normalize_path(path)
  self.ensure_parent_dirs(norm)
  self.files.remove(norm)
  self.bytes_files.set(norm, data)
}

///|
/// Adds a directory at `path`, creating all parent directories.
pub fn MemoryFs::add_dir(self : MemoryFs, path : String) -> Unit {
  let norm = normalize_path(path)
  self.ensure_parent_dirs(norm)
  self.dirs.set(norm, true)
}

///|
/// Registers a symlink entry at `path` (rejected fail-closed on access).
pub fn MemoryFs::add_symlink(self : MemoryFs, path : String) -> Unit {
  let norm = normalize_path(path)
  self.ensure_parent_dirs(norm)
  self.symlinks.set(norm, true)
}

///|
/// Constructs a `MemoryFs` populated with `(path, content)` pairs.
pub fn MemoryFs::from_files(files : Array[(String, String)]) -> MemoryFs {
  let fs = MemoryFs::new()
  for pair in files {
    fs.add_file(pair.0, pair.1)
  }
  fs
}

///|
fn MemoryFs::has_symlink_prefix(self : MemoryFs, norm_path : String) -> Bool {
  let mut cur : String? = Some(norm_path)
  while cur is Some(p) {
    if self.symlinks.contains(p) {
      return true
    }
    cur = parent_dir(p)
  }
  false
}

///|
/// Adapts `self` into a fail-closed `ModuleFs`.
pub fn MemoryFs::to_module_fs(self : MemoryFs) -> ModuleFs {
  let path_kind = fn(raw_path : String) -> Result[FsPathKind, FsError] {
    if contains_nul(raw_path) {
      return Err(PathEscape("path contains NUL byte"))
    }
    let norm = normalize_path(raw_path)
    if self.has_symlink_prefix(norm) {
      return Ok(SymlinkOrSpecial)
    }
    if self.files.contains(norm) || self.bytes_files.contains(norm) {
      return Ok(File)
    }
    if self.dirs.contains(norm) {
      return Ok(Dir)
    }
    Ok(Missing)
  }
  let read_file = fn(
    raw_path : String,
    max_bytes : Int32,
  ) -> Result[String, FsError] {
    if contains_nul(raw_path) {
      return Err(PathEscape("path contains NUL byte"))
    }
    let norm = normalize_path(raw_path)
    if self.has_symlink_prefix(norm) {
      return Err(SymlinkRejected("symlink rejected: \{raw_path}"))
    }
    match self.files.get(norm) {
      None =>
        match self.bytes_files.get(norm) {
          Some(bs) => {
            let max_i64 = max_bytes.to_int64()
            let byte_len = bs.length().to_int64()
            if max_i64 < 0L || byte_len > max_i64 {
              Err(TooLarge(bs.length(), max_bytes))
            } else {
              match decode_utf8_strict_bytes(bs) {
                Ok(text) => Ok(text)
                Err(msg) => Err(InvalidUtf8("\{raw_path}: \{msg}"))
              }
            }
          }
          None =>
            if self.dirs.contains(norm) {
              Err(IoFailure("path is a directory: \{raw_path}"))
            } else {
              Err(NotFound("file not found: \{raw_path}"))
            }
        }
      Some(content) => {
        let max_i64 = max_bytes.to_int64()
        let byte_len = utf8_byte_len_bounded(content, max_i64)
        if max_i64 < 0L || byte_len > max_i64 {
          let actual : Int32 = if byte_len > 2147483647L {
            2147483647
          } else {
            byte_len.to_int()
          }
          Err(TooLarge(actual, max_bytes))
        } else {
          Ok(content)
        }
      }
    }
  }
  let list_dir = fn(
    raw_path : String,
    max_entries : Int32,
  ) -> Result[Array[String], FsError] {
    if contains_nul(raw_path) {
      return Err(PathEscape("path contains NUL byte"))
    }
    let norm = normalize_path(raw_path)
    if self.has_symlink_prefix(norm) {
      return Err(SymlinkRejected("symlink rejected: \{raw_path}"))
    }
    if !self.dirs.contains(norm) {
      if self.files.contains(norm) {
        return Err(IoFailure("path is not a directory: \{raw_path}"))
      } else {
        return Err(NotFound("directory not found: \{raw_path}"))
      }
    }
    let seen : Map[String, Bool] = Map([])
    for k, _ in self.files {
      match direct_parent_and_name(k) {
        Some((p, name)) if p == norm => seen.set(name, true)
        _ => ()
      }
    }
    for k, _ in self.bytes_files {
      match direct_parent_and_name(k) {
        Some((p, name)) if p == norm => seen.set(name, true)
        _ => ()
      }
    }
    for k, _ in self.dirs {
      match direct_parent_and_name(k) {
        Some((p, name)) if p == norm => seen.set(name, true)
        _ => ()
      }
    }
    for k, _ in self.symlinks {
      match direct_parent_and_name(k) {
        Some((p, name)) if p == norm => seen.set(name, true)
        _ => ()
      }
    }
    let entries : Array[String] = []
    for name, _ in seen {
      entries.push(name)
    }
    entries.sort()
    if max_entries < 0 || entries.length() > max_entries {
      return Err(TooLarge(entries.length(), max_entries))
    }
    Ok(entries)
  }
  { read_file, list_dir, path_kind, }
}

///|
/// Returns a raw-byte reader callback over `self` for `@embed(..., type=binary)`.
pub fn MemoryFs::read_bytes_fn(
  self : MemoryFs,
) -> (String, Int32) -> Result[Bytes, FsError] {
  fn(raw_path : String, max_bytes : Int32) -> Result[Bytes, FsError] {
    if contains_nul(raw_path) {
      return Err(PathEscape("path contains NUL byte"))
    }
    let norm = normalize_path(raw_path)
    if self.has_symlink_prefix(norm) {
      return Err(SymlinkRejected("symlink rejected: \{raw_path}"))
    }
    match self.bytes_files.get(norm) {
      Some(bs) => {
        let max_i64 = max_bytes.to_int64()
        if max_i64 < 0L || bs.length().to_int64() > max_i64 {
          Err(TooLarge(bs.length(), max_bytes))
        } else {
          Ok(bs)
        }
      }
      None =>
        match self.files.get(norm) {
          Some(content) => {
            let bs = encode_utf8_bytes(content)
            let max_i64 = max_bytes.to_int64()
            if max_i64 < 0L || bs.length().to_int64() > max_i64 {
              Err(TooLarge(bs.length(), max_bytes))
            } else {
              Ok(bs)
            }
          }
          None =>
            if self.dirs.contains(norm) {
              Err(IoFailure("path is a directory: \{raw_path}"))
            } else {
              Err(NotFound("file not found: \{raw_path}"))
            }
        }
    }
  }
}

///|
/// Returns `true` iff `path` is one of the 22 built-in CUE standard library packages.
pub fn is_stdlib_import(path : String) -> Bool {
  match path {
    "strings"
    | "list"
    | "math"
    | "math/bits"
    | "struct"
    | "regexp"
    | "strconv"
    | "path"
    | "encoding/json"
    | "encoding/yaml"
    | "encoding/base64"
    | "encoding/hex"
    | "encoding/csv"
    | "net"
    | "time"
    | "crypto/md5"
    | "crypto/sha1"
    | "crypto/sha256"
    | "crypto/sha512"
    | "crypto/hmac"
    | "uuid"
    | "html" => true
    _ => false
  }
}

///|
/// Splits an optional `:pkg` qualifier from a package directory target without
/// breaking Windows drive-letter colons (`C:\foo` or `C:/foo`).
pub fn parse_package_target(
  raw : String,
) -> Result[(String, String?), ModError] {
  if raw.is_empty() {
    return Err(mod_err(InvalidPath, raw, "package target cannot be empty"))
  }
  if contains_nul(raw) {
    return Err(mod_err(InvalidPath, raw, "package target contains NUL byte"))
  }
  let chars = raw.to_array()
  let mut last_sep = -1
  for i, ch in chars {
    if ch == '/' || ch == '\\' {
      last_sep = i
    }
  }
  let colons : Array[Int32] = []
  for i, ch in chars {
    if ch == ':' &&
      i > last_sep &&
      (last_sep >= 0 || i != 1 || !is_ascii_alpha(chars[0])) {
      colons.push(i)
    }
  }
  if colons.is_empty() {
    return Ok((raw, None))
  }
  if colons.length() > 1 {
    return Err(
      mod_err(
        InvalidPath,
        raw,
        "multiple ':' qualifiers in package target `\{raw}`",
      ),
    )
  }
  let colon_idx = colons[0]
  let dir_buf = StringBuilder()
  for i in 0..<colon_idx {
    dir_buf.write_char(chars[i])
  }
  let pkg_buf = StringBuilder()
  for i in (colon_idx + 1)..<chars.length() {
    pkg_buf.write_char(chars[i])
  }
  let dir_part = dir_buf.to_string()
  let pkg_part = pkg_buf.to_string()
  if dir_part.is_empty() {
    return Err(
      mod_err(InvalidPath, raw, "empty directory in package target `\{raw}`"),
    )
  }
  if pkg_part.is_empty() {
    return Err(
      mod_err(InvalidPath, raw, "empty package qualifier in target `\{raw}`"),
    )
  }
  if !is_valid_pkg_name(pkg_part) {
    return Err(
      mod_err(
        InvalidPath,
        raw,
        "invalid package qualifier `\{pkg_part}` in target `\{raw}`",
      ),
    )
  }
  Ok((dir_part, Some(pkg_part)))
}

///|
fn is_valid_major_version_suffix(ver : String) -> Bool {
  let chars = ver.to_array()
  if chars.length() < 2 || chars[0] != 'v' {
    return false
  }
  if chars.length() > 2 && chars[1] == '0' {
    return false
  }
  for i in 1..<chars.length() {
    if !is_ascii_digit(chars[i]) {
      return false
    }
  }
  true
}

///|
fn is_valid_module_prefix(prefix : String) -> Bool {
  if prefix.is_empty() || contains_nul(prefix) {
    return false
  }
  for ch in prefix {
    if ch == '\\' || ch == ':' || ch == '@' || is_whitespace_char(ch) {
      return false
    }
  }
  if prefix.has_prefix("/") || prefix.has_suffix("/") {
    return false
  }
  for seg in split_slash_segments(prefix) {
    if seg.is_empty() || seg == "." || seg == ".." {
      return false
    }
  }
  true
}

///|
fn find_struct_field(
  s : @eval.StructValue,
  name : String,
) -> @eval.StructField? {
  for f in s.fields {
    if f.kind == Regular && f.name == name {
      return Some(f)
    }
  }
  None
}

///|
/// Parses and validates a `cue.mod/module.cue` manifest source.
pub fn parse_module_manifest(
  source : String,
  root_dir~ : String = ".",
  limits? : @eval.EvalLimits,
) -> Result[ModuleManifest, ModError] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let manifest_path = join_path(root_dir, "cue.mod/module.cue")
  let max_bytes = eff_limits.max_source_bytes.to_int64()
  let byte_len = utf8_byte_len_bounded(source, max_bytes)
  if max_bytes < 0L || byte_len > max_bytes {
    return Err(
      mod_err(
        ResourceLimit,
        manifest_path,
        "manifest size exceeds limit (\{eff_limits.max_source_bytes} bytes)",
      ),
    )
  }
  let ast = match @syntax.parse_file(source) {
    Err(e) =>
      return Err(mod_err(ParseError, manifest_path, e.message(), span=e.span()))
    Ok(f) => f
  }
  let cfg = @eval.EvalConfig::new(limits=eff_limits)
  let raw_val = @eval.eval_file_with_config(ast, cfg)
  let budget = @eval.EvalBudget::new(eff_limits)
  let checked = @eval.validate_determined_constraints(raw_val, budget)
  let errs = @eval.collect_errors(checked)
  if !errs.is_empty() {
    let first = errs[0]
    let kind : ModErrorKind = if first.kind == ResourceLimit {
      ResourceLimit
    } else {
      InvalidManifest
    }
    return Err(mod_err(kind, manifest_path, first.format(), span?=first.span))
  }
  let root_struct = match checked {
    Struct(s) => s
    _ =>
      return Err(
        mod_err(
          InvalidManifest,
          manifest_path,
          "module manifest must evaluate to a struct",
        ),
      )
  }
  let raw_module = match find_struct_field(root_struct, "module") {
    None =>
      return Err(
        mod_err(
          InvalidManifest,
          manifest_path,
          "module manifest missing required `module` field",
        ),
      )
    Some(f) =>
      if f.constraint == Optional {
        return Err(
          mod_err(
            InvalidManifest,
            manifest_path,
            "`module` field in manifest cannot be optional",
          ),
        )
      } else {
        match f.value {
          String(s) => s
          _ =>
            return Err(
              mod_err(
                InvalidManifest,
                manifest_path,
                "`module` field in manifest must be a concrete string",
              ),
            )
        }
      }
  }
  if raw_module.is_empty() || contains_nul(raw_module) {
    return Err(
      mod_err(
        InvalidManifest,
        manifest_path,
        "`module` field in manifest must be a non-empty valid module path",
      ),
    )
  }
  let mut at_idx = -1
  let mod_chars = raw_module.to_array()
  for i, ch in mod_chars {
    if ch == '@' {
      if at_idx >= 0 {
        return Err(
          mod_err(
            InvalidManifest,
            manifest_path,
            "invalid module path `\{raw_module}`: multiple '@' characters",
          ),
        )
      }
      at_idx = i
    }
  }
  let (import_prefix, major_version) = if at_idx >= 0 {
    let p_buf = StringBuilder()
    for i in 0..<at_idx {
      p_buf.write_char(mod_chars[i])
    }
    let v_buf = StringBuilder()
    for i in (at_idx + 1)..<mod_chars.length() {
      v_buf.write_char(mod_chars[i])
    }
    let p = p_buf.to_string()
    let v = v_buf.to_string()
    if !is_valid_major_version_suffix(v) {
      return Err(
        mod_err(
          InvalidManifest,
          manifest_path,
          "invalid major version suffix `@\{v}` in module `\{raw_module}`",
        ),
      )
    }
    (p, Some(v))
  } else {
    (raw_module, None)
  }
  if !is_valid_module_prefix(import_prefix) {
    return Err(
      mod_err(
        InvalidManifest,
        manifest_path,
        "invalid module path `\{raw_module}`",
      ),
    )
  }
  let language_version : String? = match
    find_struct_field(root_struct, "language") {
    None => None
    Some(lf) =>
      if lf.constraint == Optional {
        None
      } else {
        match lf.value {
          Struct(ls) =>
            match find_struct_field(ls, "version") {
              None => None
              Some(vf) =>
                if vf.constraint == Optional {
                  None
                } else {
                  match vf.value {
                    String(ver) => {
                      let mut bad = ver.is_empty() || contains_nul(ver)
                      if !bad {
                        for ch in ver {
                          if is_whitespace_char(ch) {
                            bad = true
                            break
                          }
                        }
                      }
                      if bad {
                        return Err(
                          mod_err(
                            InvalidManifest,
                            manifest_path,
                            "invalid `language.version` value `\{ver}`",
                          ),
                        )
                      }
                      Some(ver)
                    }
                    _ =>
                      return Err(
                        mod_err(
                          InvalidManifest,
                          manifest_path,
                          "`language.version` in manifest must be a concrete string",
                        ),
                      )
                  }
                }
            }
          _ =>
            return Err(
              mod_err(
                InvalidManifest,
                manifest_path,
                "`language` in manifest must be a struct",
              ),
            )
        }
      }
  }
  Ok({
    root_dir: normalize_path(root_dir),
    raw_module,
    import_prefix,
    major_version,
    language_version,
  })
}

///|
/// Walks upward from `start_dir` to locate the enclosing module root containing
/// `cue.mod/module.cue`, failing closed on any symlink along the path.
pub fn find_module_root(
  fs : ModuleFs,
  start_dir : String,
) -> Result[String?, ModError] {
  if contains_nul(start_dir) {
    return Err(mod_err(InvalidPath, start_dir, "path contains NUL byte"))
  }
  let norm_start = normalize_path(start_dir)
  if path_starts_with_dotdot(norm_start) {
    return Err(
      mod_err(
        PathEscape,
        start_dir,
        "path `\{start_dir}` escapes working directory",
      ),
    )
  }
  let mut cur : String? = Some(norm_start)
  while cur is Some(dir) {
    match (fs.path_kind)(dir) {
      Err(e) => return Err(fs_err_to_mod_err(dir, e))
      Ok(SymlinkOrSpecial) =>
        return Err(
          mod_err(
            SymlinkRejected,
            dir,
            "symlink or special file rejected at `\{dir}`",
          ),
        )
      Ok(_) => ()
    }
    let cue_mod = join_path(dir, "cue.mod")
    match (fs.path_kind)(cue_mod) {
      Err(e) => return Err(fs_err_to_mod_err(cue_mod, e))
      Ok(SymlinkOrSpecial) =>
        return Err(
          mod_err(
            SymlinkRejected,
            cue_mod,
            "symlink or special file rejected at `\{cue_mod}`",
          ),
        )
      Ok(Dir) => {
        let mod_file = join_path(cue_mod, "module.cue")
        match (fs.path_kind)(mod_file) {
          Err(e) => return Err(fs_err_to_mod_err(mod_file, e))
          Ok(SymlinkOrSpecial) =>
            return Err(
              mod_err(
                SymlinkRejected,
                mod_file,
                "symlink or special file rejected at `\{mod_file}`",
              ),
            )
          Ok(File) => return Ok(Some(dir))
          Ok(Dir) =>
            return Err(
              mod_err(
                InvalidManifest,
                mod_file,
                "`cue.mod/module.cue` is a directory",
              ),
            )
          Ok(Missing) => ()
        }
      }
      Ok(_) => ()
    }
    cur = parent_dir(dir)
  }
  Ok(None)
}

///|
/// Finds the enclosing module root from `start_dir` and loads `cue.mod/module.cue`.
pub fn load_module_manifest(
  fs : ModuleFs,
  start_dir : String,
  limits? : ModLimits,
) -> Result[ModuleManifest?, ModError] {
  let eff_limits = limits.unwrap_or(ModLimits::default())
  let mod_root = match find_module_root(fs, start_dir) {
    Err(e) => return Err(e)
    Ok(None) => return Ok(None)
    Ok(Some(r)) => r
  }
  let mod_file = join_path(join_path(mod_root, "cue.mod"), "module.cue")
  let source = match
    (fs.read_file)(mod_file, eff_limits.eval_limits.max_source_bytes) {
    Err(e) => return Err(fs_err_to_mod_err(mod_file, e))
    Ok(s) => s
  }
  match
    parse_module_manifest(
      source,
      root_dir=mod_root,
      limits=eff_limits.eval_limits,
    ) {
    Err(e) => Err(e)
    Ok(m) => Ok(Some(m))
  }
}

///|
fn verify_dir_segments_no_symlink(
  fs : ModuleFs,
  base_dir : String,
  rel_segments : Array[String],
) -> Result[String, ModError] {
  let mut cur = base_dir
  match (fs.path_kind)(cur) {
    Err(e) => return Err(fs_err_to_mod_err(cur, e))
    Ok(SymlinkOrSpecial) =>
      return Err(
        mod_err(
          SymlinkRejected,
          cur,
          "symlink or special file rejected at `\{cur}`",
        ),
      )
    Ok(_) => ()
  }
  for seg in rel_segments {
    if seg.is_empty() {
      continue
    }
    cur = join_path(cur, seg)
    match (fs.path_kind)(cur) {
      Err(e) => return Err(fs_err_to_mod_err(cur, e))
      Ok(SymlinkOrSpecial) =>
        return Err(
          mod_err(
            SymlinkRejected,
            cur,
            "symlink or special file rejected at `\{cur}`",
          ),
        )
      Ok(_) => ()
    }
  }
  Ok(cur)
}

///|
fn relative_subpath_segments(
  root_dir : String,
  target_dir : String,
) -> Array[String]? {
  let nr = normalize_path(root_dir)
  let nt = normalize_path(target_dir)
  if nr == nt {
    return Some([])
  }
  if nr == "." {
    if path_starts_with_dotdot(nt) || is_absolute_path(nt) {
      return None
    }
    return Some(split_slash_segments(nt))
  }
  let prefix = if nr.has_suffix("/") { nr } else { "\{nr}/" }
  if !nt.has_prefix(prefix) {
    return None
  }
  let p_chars = prefix.to_array()
  let t_chars = nt.to_array()
  let buf = StringBuilder()
  for i in p_chars.length()..<t_chars.length() {
    buf.write_char(t_chars[i])
  }
  Some(split_slash_segments(buf.to_string()))
}

///|
fn is_cue_mod_subpath(segs : Array[String]) -> Bool {
  !segs.is_empty() && segs[0] == "cue.mod"
}

///|
priv struct LoadBudgetState {
  limits : ModLimits
  mut files_read : Int32
  mut packages_loaded : Int32
  mut total_source_bytes : Int64
  mut glob_dirs_visited : Int64
  mut glob_entries_scanned : Int64
  mut glob_match_work : Int64
}

///|
fn LoadBudgetState::new(limits : ModLimits) -> LoadBudgetState {
  {
    limits,
    files_read: 0,
    packages_loaded: 0,
    total_source_bytes: 0L,
    glob_dirs_visited: 0L,
    glob_entries_scanned: 0L,
    glob_match_work: 0L,
  }
}

///|
fn LoadBudgetState::charge_file(
  self : LoadBudgetState,
  path : String,
  source : String,
) -> Result[Unit, ModError] {
  self.files_read += 1
  if self.limits.max_files < 0 || self.files_read > self.limits.max_files {
    return Err(
      mod_err(
        ResourceLimit,
        path,
        "loaded file count (\{self.files_read}) exceeds limit (\{self.limits.max_files})",
      ),
    )
  }
  let max_bytes = self.limits.eval_limits.max_source_bytes.to_int64()
  let remaining = if max_bytes < 0L {
    -1L
  } else {
    max_bytes - self.total_source_bytes
  }
  let file_bytes = utf8_byte_len_bounded(source, remaining)
  self.total_source_bytes += file_bytes
  if max_bytes < 0L || self.total_source_bytes > max_bytes {
    return Err(
      mod_err(
        ResourceLimit,
        path,
        "cumulative source size exceeds limit (\{self.limits.eval_limits.max_source_bytes} bytes)",
      ),
    )
  }
  Ok(())
}

///|
fn LoadBudgetState::charge_package(
  self : LoadBudgetState,
  path : String,
) -> Result[Unit, ModError] {
  self.packages_loaded += 1
  if self.limits.max_packages < 0 ||
    self.packages_loaded > self.limits.max_packages {
    return Err(
      mod_err(
        ResourceLimit,
        path,
        "loaded package count (\{self.packages_loaded}) exceeds limit (\{self.limits.max_packages})",
      ),
    )
  }
  Ok(())
}

///|
fn should_scan_cue_entry(name : String) -> Bool {
  if name.has_prefix(".") || !name.has_suffix(".cue") {
    return false
  }
  if name.has_suffix("_tool.cue") {
    return false
  }
  true
}

///|
fn scan_dir_cue_files(
  fs : ModuleFs,
  dir : String,
  budget : LoadBudgetState,
  tags~ : Map[String, String?] = Map([]),
) -> Result[(Array[LoadedFile], Bool), ModError] {
  match (fs.path_kind)(dir) {
    Err(e) => return Err(fs_err_to_mod_err(dir, e))
    Ok(SymlinkOrSpecial) =>
      return Err(
        mod_err(
          SymlinkRejected,
          dir,
          "symlink or special file rejected at `\{dir}`",
        ),
      )
    Ok(Missing) =>
      return Err(
        mod_err(PackageNotFound, dir, "directory `\{dir}` does not exist"),
      )
    Ok(File) =>
      return Err(
        mod_err(InvalidPath, dir, "expected directory at `\{dir}`, found file"),
      )
    Ok(Dir) => ()
  }
  let entries = match (fs.list_dir)(dir, budget.limits.max_dir_entries) {
    Err(e) => return Err(fs_err_to_mod_err(dir, e))
    Ok(list) => list
  }
  entries.sort()
  let out : Array[LoadedFile] = []
  let mut saw_excluded = false
  for name in entries {
    if !should_scan_cue_entry(name) {
      continue
    }
    let fpath = join_path(dir, name)
    match (fs.path_kind)(fpath) {
      Err(e) => return Err(fs_err_to_mod_err(fpath, e))
      Ok(SymlinkOrSpecial) =>
        return Err(
          mod_err(
            SymlinkRejected,
            fpath,
            "symlink or special file rejected at `\{fpath}`",
          ),
        )
      Ok(File) => {
        let max_file_bytes = budget.limits.eval_limits.max_source_bytes
        let source = match (fs.read_file)(fpath, max_file_bytes) {
          Err(e) => return Err(fs_err_to_mod_err(fpath, e))
          Ok(s) => s
        }
        match budget.charge_file(fpath, source) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
        let ast = match @syntax.parse_file(source) {
          Err(e) =>
            return Err(mod_err(ParseError, fpath, e.message(), span=e.span()))
          Ok(f) => f
        }
        match @eval.should_include_file_for_tags(ast, tags) {
          Err(e) =>
            return Err(mod_err(EvalError, fpath, e.message, span?=e.span))
          Ok(true) => out.push({ path: fpath, source, ast, })
          Ok(false) => saw_excluded = true
        }
      }
      Ok(Dir) | Ok(Missing) => ()
    }
  }
  Ok((out, saw_excluded))
}

///|
fn select_package_name(
  target_dir : String,
  parsed : Array[LoadedFile],
  explicit_pkg : String?,
) -> Result[String, ModError] {
  let pkg_names : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for lf in parsed {
    match lf.ast.package_clause {
      Some(pc) =>
        if !seen.contains(pc.name) {
          seen.set(pc.name, true)
          pkg_names.push(pc.name)
        }
      None => ()
    }
  }
  match explicit_pkg {
    Some(wanted) =>
      if seen.contains(wanted) {
        Ok(wanted)
      } else if pkg_names.is_empty() {
        Err(
          mod_err(
            EmptyPackage,
            target_dir,
            "no CUE files with package `\{wanted}` in `\{target_dir}`",
          ),
        )
      } else {
        let found = pkg_names.join(", ")
        Err(
          mod_err(
            PackageMismatch,
            target_dir,
            "requested package `\{wanted}` not found in `\{target_dir}` (found: \{found})",
          ),
        )
      }
    None =>
      if pkg_names.is_empty() {
        Err(
          mod_err(
            EmptyPackage,
            target_dir,
            "no CUE package files found in `\{target_dir}`",
          ),
        )
      } else if pkg_names.length() == 1 {
        Ok(pkg_names[0])
      } else {
        let found = pkg_names.join(", ")
        Err(
          mod_err(
            AmbiguousPackage,
            target_dir,
            "multiple packages in `\{target_dir}` (\{found}); specify `:pkg`",
          ),
        )
      }
  }
}

///|
fn load_package_from_dir(
  fs : ModuleFs,
  target_dir : String,
  explicit_pkg : String?,
  manifest : ModuleManifest?,
  budget : LoadBudgetState,
  tags~ : Map[String, String?] = Map([]),
  read_bytes? : (String, Int32) -> Result[Bytes, FsError],
) -> Result[(String, Array[LoadedFile], String?), ModError] {
  match budget.charge_package(target_dir) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let (target_files, saw_excluded) = match
    scan_dir_cue_files(fs, target_dir, budget, tags~) {
    Err(e) => return Err(e)
    Ok(res) => res
  }
  if target_files.is_empty() && saw_excluded {
    return Err(
      mod_err(
        EmptyPackage,
        target_dir,
        "build constraints exclude all CUE files in `\{target_dir}`",
      ),
    )
  }
  let selected_pkg = match
    select_package_name(target_dir, target_files, explicit_pkg) {
    Err(e) => return Err(e)
    Ok(p) => p
  }
  let combined : Array[LoadedFile] = []
  let mut base_import_path : String? = None
  match manifest {
    Some(m) =>
      match relative_subpath_segments(m.root_dir, target_dir) {
        Some(segs) =>
          if !is_cue_mod_subpath(segs) {
            base_import_path = Some(
              if segs.is_empty() {
                m.import_prefix
              } else {
                let joined = segs.join("/")
                "\{m.import_prefix}/\{joined}"
              },
            )
            // Verify every directory segment from module root down to target_dir
            match verify_dir_segments_no_symlink(fs, m.root_dir, segs) {
              Err(e) => return Err(e)
              Ok(_) => ()
            }
            // Collect matching package files from ancestor directories in parent-to-child order
            if !segs.is_empty() {
              let mut anc_dir = m.root_dir
              let anc_count = segs.length()
              for idx in 0..<anc_count {
                let (anc_files, _) = match
                  scan_dir_cue_files(fs, anc_dir, budget, tags~) {
                  Err(e) => return Err(e)
                  Ok(res) => res
                }
                for lf in anc_files {
                  match lf.ast.package_clause {
                    Some(pc) if pc.name == selected_pkg => {
                      let ast = match
                        expand_embeds_in_file(
                          fs,
                          read_bytes,
                          manifest,
                          budget,
                          lf.path,
                          lf.ast,
                        ) {
                        Err(e) => return Err(e)
                        Ok(f) => f
                      }
                      combined.push({ ..lf, ast, })
                    }
                    _ => ()
                  }
                }
                anc_dir = join_path(anc_dir, segs[idx])
              }
            }
          }
        None => ()
      }
    None => ()
  }
  for lf in target_files {
    match lf.ast.package_clause {
      Some(pc) if pc.name == selected_pkg => {
        let ast = match
          expand_embeds_in_file(
            fs,
            read_bytes,
            manifest,
            budget,
            lf.path,
            lf.ast,
          ) {
          Err(e) => return Err(e)
          Ok(f) => f
        }
        combined.push({ ..lf, ast, })
      }
      _ => ()
    }
  }
  Ok((selected_pkg, combined, base_import_path))
}

///|
priv enum ParsedImportKind {
  Stdlib
  PackageImport(String, String) // (base_path, pkg_name)
}

///|
fn parse_and_validate_import_spec(
  spec : @syntax.ImportSpec,
  source_path : String,
) -> Result[ParsedImportKind, ModError] {
  let raw = spec.path
  if raw.is_empty() {
    return Err(
      mod_err(InvalidImport, source_path, "empty import path", span=spec.span),
    )
  }
  if contains_nul(raw) {
    return Err(
      mod_err(
        InvalidImport,
        source_path,
        "import path contains NUL byte",
        span=spec.span,
      ),
    )
  }
  for ch in raw {
    if is_whitespace_char(ch) {
      return Err(
        mod_err(
          InvalidImport,
          source_path,
          "import path `\{raw}` contains whitespace",
          span=spec.span,
        ),
      )
    }
    if ch == '\\' {
      return Err(
        mod_err(
          InvalidImport,
          source_path,
          "import path `\{raw}` contains invalid backslash",
          span=spec.span,
        ),
      )
    }
  }
  if raw.has_prefix("./") || raw == "." {
    return Err(
      mod_err(
        InvalidImport,
        source_path,
        "relative import path `\{raw}` is not supported",
        span=spec.span,
      ),
    )
  }
  if raw.has_prefix("../") || raw == ".." {
    return Err(
      mod_err(
        PathEscape,
        source_path,
        "path traversal `..` is not allowed in import `\{raw}`",
        span=spec.span,
      ),
    )
  }
  if raw.has_prefix("/") || raw.has_suffix("/") {
    return Err(
      mod_err(
        InvalidImport,
        source_path,
        "invalid import path `\{raw}`",
        span=spec.span,
      ),
    )
  }
  let chars = raw.to_array()
  let mut last_slash = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  let mut colon_idx = -1
  for i, ch in chars {
    if ch == ':' {
      if i < last_slash {
        return Err(
          mod_err(
            InvalidImport,
            source_path,
            "invalid ':' before final path segment in import `\{raw}`",
            span=spec.span,
          ),
        )
      }
      if colon_idx >= 0 {
        return Err(
          mod_err(
            InvalidImport,
            source_path,
            "multiple ':' qualifiers in import `\{raw}`",
            span=spec.span,
          ),
        )
      }
      colon_idx = i
    }
  }
  let (base_path, explicit_pkg) = if colon_idx >= 0 {
    let b_buf = StringBuilder()
    for i in 0..<colon_idx {
      b_buf.write_char(chars[i])
    }
    let q_buf = StringBuilder()
    for i in (colon_idx + 1)..<chars.length() {
      q_buf.write_char(chars[i])
    }
    let b = b_buf.to_string()
    let q = q_buf.to_string()
    if b.is_empty() || q.is_empty() {
      return Err(
        mod_err(
          InvalidImport,
          source_path,
          "invalid package qualifier in import `\{raw}`",
          span=spec.span,
        ),
      )
    }
    if !is_valid_pkg_name(q) {
      return Err(
        mod_err(
          InvalidImport,
          source_path,
          "invalid package qualifier `\{q}` in import `\{raw}`",
          span=spec.span,
        ),
      )
    }
    (b, Some(q))
  } else {
    (raw, None)
  }
  for seg in split_slash_segments(base_path) {
    if seg == ".." {
      return Err(
        mod_err(
          PathEscape,
          source_path,
          "path traversal `..` is not allowed in import `\{raw}`",
          span=spec.span,
        ),
      )
    }
    if seg.is_empty() || seg == "." {
      return Err(
        mod_err(
          InvalidImport,
          source_path,
          "invalid segment in import `\{raw}`",
          span=spec.span,
        ),
      )
    }
  }
  if is_stdlib_import(base_path) {
    match explicit_pkg {
      Some(_) =>
        return Err(
          mod_err(
            InvalidImport,
            source_path,
            "standard library import `\{base_path}` cannot have a package qualifier",
            span=spec.span,
          ),
        )
      None => return Ok(Stdlib)
    }
  }
  if base_path == "cue.mod" || base_path.has_prefix("cue.mod/") {
    return Err(
      mod_err(
        PathEscape,
        source_path,
        "cannot import internal `cue.mod` path `\{raw}`",
        span=spec.span,
      ),
    )
  }
  let pkg_name = match explicit_pkg {
    Some(q) => q
    None => {
      let last_seg = last_slash_segment(base_path)
      if !is_valid_pkg_name(last_seg) {
        return Err(
          mod_err(
            InvalidImport,
            source_path,
            "import `\{raw}` requires an explicit `:pkg` qualifier",
            span=spec.span,
          ),
        )
      }
      last_seg
    }
  }
  Ok(PackageImport(base_path, pkg_name))
}

///|
fn format_import_display(base_path : String, pkg_name : String) -> String {
  if pkg_name == last_slash_segment(base_path) {
    base_path
  } else {
    "\{base_path}:\{pkg_name}"
  }
}

///|
fn resolve_import_target_dir(
  fs : ModuleFs,
  manifest : ModuleManifest,
  base_path : String,
  span : @syntax.Span,
  source_path : String,
) -> Result[(String, Bool), ModError] {
  // 1. Local package inside this module if base_path matches import_prefix
  if base_path == manifest.import_prefix {
    match verify_dir_segments_no_symlink(fs, manifest.root_dir, []) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    return Ok((manifest.root_dir, true))
  }
  let mod_prefix_slash = "\{manifest.import_prefix}/"
  if base_path.has_prefix(mod_prefix_slash) {
    let p_len = mod_prefix_slash.to_array().length()
    let b_chars = base_path.to_array()
    let sub_buf = StringBuilder()
    for i in p_len..<b_chars.length() {
      sub_buf.write_char(b_chars[i])
    }
    let subpath = sub_buf.to_string()
    let segs = split_slash_segments(subpath)
    if is_cue_mod_subpath(segs) {
      return Err(
        mod_err(
          PathEscape,
          source_path,
          "import `\{base_path}` escapes into `cue.mod`",
          span~,
        ),
      )
    }
    let resolved = match
      verify_dir_segments_no_symlink(fs, manifest.root_dir, segs) {
      Err(e) => return Err(e)
      Ok(d) => d
    }
    match (fs.path_kind)(resolved) {
      Err(e) => return Err(fs_err_to_mod_err(resolved, e))
      Ok(SymlinkOrSpecial) =>
        return Err(
          mod_err(
            SymlinkRejected,
            resolved,
            "symlink or special file rejected at `\{resolved}`",
            span~,
          ),
        )
      Ok(Dir) => return Ok((resolved, true))
      Ok(File) =>
        return Err(
          mod_err(
            InvalidImport,
            resolved,
            "import target `\{resolved}` is a file, not a directory",
            span~,
          ),
        )
      Ok(Missing) => ()
    }
  }
  // 2. Vendored dependencies under cue.mod/{pkg,gen,usr}/<base_path>
  let cue_mod = join_path(manifest.root_dir, "cue.mod")
  match (fs.path_kind)(cue_mod) {
    Err(e) => return Err(fs_err_to_mod_err(cue_mod, e))
    Ok(SymlinkOrSpecial) =>
      return Err(
        mod_err(
          SymlinkRejected,
          cue_mod,
          "symlink or special file rejected at `\{cue_mod}`",
          span~,
        ),
      )
    Ok(Dir) => {
      let base_segs = split_slash_segments(base_path)
      for bucket in ["pkg", "gen", "usr"] {
        let segs : Array[String] = [bucket]
        for s in base_segs {
          segs.push(s)
        }
        let cand = match verify_dir_segments_no_symlink(fs, cue_mod, segs) {
          Err(e) => return Err(e)
          Ok(d) => d
        }
        match (fs.path_kind)(cand) {
          Err(e) => return Err(fs_err_to_mod_err(cand, e))
          Ok(SymlinkOrSpecial) =>
            return Err(
              mod_err(
                SymlinkRejected,
                cand,
                "symlink or special file rejected at `\{cand}`",
                span~,
              ),
            )
          Ok(Dir) => return Ok((cand, false))
          Ok(File) =>
            return Err(
              mod_err(
                InvalidImport,
                cand,
                "vendored import target `\{cand}` is a file, not a directory",
                span~,
              ),
            )
          Ok(Missing) => ()
        }
      }
    }
    Ok(_) => ()
  }
  Err(
    mod_err(
      PackageNotFound,
      source_path,
      "package not found for import `\{base_path}`",
      span~,
    ),
  )
}

///|
priv struct DfsStackEntry {
  canon_key : String
  display : String
}

///|
priv struct DfsResolver {
  fs : ModuleFs
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?
  manifest : ModuleManifest?
  budget : LoadBudgetState
  tags : Map[String, String?]
  visiting : Array[DfsStackEntry]
  visited : Map[String, Bool]
  deps : Array[@eval.PackageUnit]
}

///|
fn DfsResolver::resolve_file_list(
  self : DfsResolver,
  files : Array[LoadedFile],
  depth : Int32,
) -> Result[Unit, ModError] {
  for lf in files {
    for imp in lf.ast.imports {
      for spec in imp.specs {
        match parse_and_validate_import_spec(spec, lf.path) {
          Err(e) => return Err(e)
          Ok(Stdlib) => ()
          Ok(PackageImport(base_path, pkg_name)) => {
            let canon_key = "\{base_path}:\{pkg_name}"
            let display = format_import_display(base_path, pkg_name)
            // Check active stack for cycles
            let mut cycle_idx = -1
            for i, entry in self.visiting {
              if entry.canon_key == canon_key {
                cycle_idx = i
                break
              }
            }
            if cycle_idx >= 0 {
              let chain : Array[String] = []
              for i in cycle_idx..<self.visiting.length() {
                chain.push(self.visiting[i].display)
              }
              chain.push(display)
              let chain_str = chain.join(" -> ")
              return Err(
                mod_err(
                  ImportCycle,
                  lf.path,
                  "import cycle detected: \{chain_str}",
                  span=spec.span,
                ),
              )
            }
            if self.visited.contains(canon_key) {
              continue
            }
            let next_depth = depth + 1
            if self.budget.limits.max_import_depth < 0 ||
              next_depth > self.budget.limits.max_import_depth {
              return Err(
                mod_err(
                  ResourceLimit,
                  lf.path,
                  "import depth (\{next_depth}) exceeds limit (\{self.budget.limits.max_import_depth})",
                  span=spec.span,
                ),
              )
            }
            let m = match self.manifest {
              Some(mf) => mf
              None =>
                return Err(
                  mod_err(
                    PackageNotFound,
                    lf.path,
                    "cannot resolve non-stdlib import `\{spec.path}` without `cue.mod/module.cue`",
                    span=spec.span,
                  ),
                )
            }
            let (dep_dir, allow_ancestor) = match
              resolve_import_target_dir(
                self.fs,
                m,
                base_path,
                spec.span,
                lf.path,
              ) {
              Err(e) => return Err(e)
              Ok(pair) => pair
            }
            let dep_manifest : ModuleManifest? = if allow_ancestor {
              Some(m)
            } else {
              None
            }
            let (_, dep_files, _) = match
              load_package_from_dir(
                self.fs,
                dep_dir,
                Some(pkg_name),
                dep_manifest,
                self.budget,
                tags=self.tags,
                read_bytes?=self.read_bytes,
              ) {
              Err(e) => return Err(e)
              Ok(res) => res
            }
            self.visiting.push({ canon_key, display, })
            match self.resolve_file_list(dep_files, next_depth) {
              Err(e) => {
                let _ = self.visiting.pop()
                return Err(e)
              }
              Ok(_) => ()
            }
            let _ = self.visiting.pop()
            self.visited.set(canon_key, true)
            self.deps.push({
              import_path: base_path,
              pkg_name,
              files: dep_files.map(fn(f) { f.ast }),
            })
          }
        }
      }
    }
  }
  Ok(())
}

///|
/// Resolves `target_dir` (and optional `pkg_name`) into a `ResolvedPackageGraph`
/// with dependencies ordered topologically, including sandboxed `@embed(...)` expansion.
pub fn resolve_package_with_embed(
  fs : ModuleFs,
  target_dir : String,
  pkg_name? : String,
  cwd~ : String = ".",
  limits? : ModLimits,
  tags~ : Map[String, String?] = Map([]),
  read_bytes? : (String, Int32) -> Result[Bytes, FsError],
) -> Result[ResolvedPackageGraph, Array[ModError]] {
  let eff_limits = limits.unwrap_or(ModLimits::default())
  if contains_nul(target_dir) {
    return Err([
      mod_err(InvalidPath, target_dir, "target path contains NUL byte"),
    ])
  }
  if contains_nul(cwd) {
    return Err([mod_err(InvalidPath, cwd, "cwd contains NUL byte")])
  }
  match pkg_name {
    Some(p) =>
      if !is_valid_pkg_name(p) {
        return Err([
          mod_err(InvalidPath, target_dir, "invalid package name `\{p}`"),
        ])
      }
    None => ()
  }
  let abs_target = if is_absolute_path(target_dir) {
    normalize_path(target_dir)
  } else {
    let norm_cwd = normalize_path(cwd)
    if path_starts_with_dotdot(norm_cwd) {
      return Err([
        mod_err(PathEscape, cwd, "cwd `\{cwd}` escapes working directory"),
      ])
    }
    join_path(norm_cwd, target_dir)
  }
  if path_starts_with_dotdot(abs_target) {
    return Err([
      mod_err(
        PathEscape,
        target_dir,
        "target path `\{target_dir}` escapes working directory",
      ),
    ])
  }
  match (fs.path_kind)(abs_target) {
    Err(e) => return Err([fs_err_to_mod_err(abs_target, e)])
    Ok(SymlinkOrSpecial) =>
      return Err([
        mod_err(
          SymlinkRejected,
          abs_target,
          "symlink or special file rejected at `\{abs_target}`",
        ),
      ])
    Ok(Missing) =>
      return Err([
        mod_err(
          PackageNotFound,
          abs_target,
          "package directory `\{abs_target}` does not exist",
        ),
      ])
    Ok(File) =>
      return Err([
        mod_err(
          InvalidPath,
          abs_target,
          "target path `\{abs_target}` is a file, expected directory",
        ),
      ])
    Ok(Dir) => ()
  }
  let manifest = match load_module_manifest(fs, abs_target, limits=eff_limits) {
    Err(e) => return Err([e])
    Ok(m) => m
  }
  let budget = LoadBudgetState::new(eff_limits)
  let (selected_pkg, root_files, base_import_path) = match
    load_package_from_dir(
      fs,
      abs_target,
      pkg_name,
      manifest,
      budget,
      tags~,
      read_bytes?,
    ) {
    Err(e) => return Err([e])
    Ok(res) => res
  }
  let root_import_path = match base_import_path {
    Some(base) => Some(format_import_display(base, selected_pkg))
    None => None
  }
  let root_pkg : LoadedPackage = {
    import_path: root_import_path,
    dir: abs_target,
    pkg_name: selected_pkg,
    files: root_files,
  }
  let visiting : Array[DfsStackEntry] = []
  match (base_import_opt_val(base_import_path), root_import_path) {
    (Some(base), Some(disp)) =>
      visiting.push({ canon_key: "\{base}:\{selected_pkg}", display: disp, })
    _ => ()
  }
  let resolver : DfsResolver = {
    fs,
    read_bytes,
    manifest,
    budget,
    tags,
    visiting,
    visited: Map([]),
    deps: [],
  }
  match resolver.resolve_file_list(root_files, 0) {
    Err(e) => Err([e])
    Ok(_) => Ok({ manifest, root: root_pkg, deps: resolver.deps, })
  }
}

///|
fn base_import_opt_val(v : String?) -> String? {
  v
}

///|
/// Resolves `target_dir` (and optional `pkg_name`) into a `ResolvedPackageGraph`
/// with dependencies ordered topologically.
pub fn resolve_package_with_tags(
  fs : ModuleFs,
  target_dir : String,
  pkg_name? : String,
  cwd~ : String = ".",
  limits? : ModLimits,
  tags~ : Map[String, String?] = Map([]),
) -> Result[ResolvedPackageGraph, Array[ModError]] {
  resolve_package_with_embed(fs, target_dir, pkg_name?, cwd~, limits?, tags~)
}

///|
/// Resolves `target_dir` (and optional `pkg_name`) into a `ResolvedPackageGraph`
/// with dependencies ordered topologically.
pub fn resolve_package(
  fs : ModuleFs,
  target_dir : String,
  pkg_name? : String,
  cwd~ : String = ".",
  limits? : ModLimits,
) -> Result[ResolvedPackageGraph, Array[ModError]] {
  resolve_package_with_tags(fs, target_dir, pkg_name?, cwd~, limits?)
}

///|
/// Resolves package imports and expands sandboxed `@extern(embed)` / `@embed(...)`
/// across pre-parsed `parsed_files` after applying `@if(...)`/`@ignore()` build filters.
pub fn resolve_files_with_embed(
  fs : ModuleFs,
  file_paths : Array[String],
  parsed_files : Array[@syntax.File],
  tags : Map[String, String?],
  cwd~ : String = ".",
  limits? : ModLimits,
  read_bytes? : (String, Int32) -> Result[Bytes, FsError],
) -> Result[(Array[@syntax.File], Array[@eval.PackageUnit]), Array[ModError]] {
  let eff_limits = limits.unwrap_or(ModLimits::default())
  if contains_nul(cwd) {
    return Err([mod_err(InvalidPath, cwd, "cwd contains NUL byte")])
  }
  for fp in file_paths {
    if contains_nul(fp) {
      return Err([mod_err(InvalidPath, fp, "file path contains NUL byte")])
    }
  }
  let mut has_non_stdlib = false
  let mut has_extern = false
  let norm_cwd = normalize_path(cwd)
  let loaded_inputs : Array[LoadedFile] = []
  let kept_original_indices : Array[Int32] = []
  let out_files = parsed_files.copy()
  for i, file in parsed_files {
    let fpath = if i < file_paths.length() {
      file_paths[i]
    } else {
      "<file-\{i}>"
    }
    match @eval.should_include_file_for_tags(file, tags) {
      Err(e) => return Err([mod_err(EvalError, fpath, e.message, span?=e.span)])
      Ok(false) => continue
      Ok(true) => ()
    }
    if file_has_extern_attr(file) {
      has_extern = true
    }
    for imp in file.imports {
      for spec in imp.specs {
        match parse_and_validate_import_spec(spec, fpath) {
          Err(e) => return Err([e])
          Ok(Stdlib) => ()
          Ok(PackageImport(_, _)) => has_non_stdlib = true
        }
      }
    }
    let resolved_path = if fpath == "-" || fpath == "<stdin>" {
      fpath
    } else if is_absolute_path(fpath) {
      normalize_path(fpath)
    } else {
      join_path(norm_cwd, fpath)
    }
    loaded_inputs.push({ path: resolved_path, source: "", ast: file, })
    kept_original_indices.push(i)
  }
  if !has_non_stdlib && !has_extern {
    return Ok((out_files, []))
  }
  if path_starts_with_dotdot(norm_cwd) {
    return Err([
      mod_err(PathEscape, cwd, "cwd `\{cwd}` escapes working directory"),
    ])
  }
  let mut first_real_path : String? = None
  for i, lf in loaded_inputs {
    let orig = if i < kept_original_indices.length() &&
      kept_original_indices[i] < file_paths.length() {
      file_paths[kept_original_indices[i]]
    } else {
      lf.path
    }
    if orig == "-" || orig == "<stdin>" {
      match check_file_extern_embed(lf.ast, orig) {
        Err(e) => return Err([e])
        Ok(Some(sp)) =>
          return Err([
            mod_err(
              EvalError,
              orig,
              "cannot embed files when not in a module",
              span=sp,
            ),
          ])
        Ok(None) => ()
      }
    } else {
      if path_starts_with_dotdot(lf.path) {
        return Err([
          mod_err(
            PathEscape,
            orig,
            "file path `\{orig}` escapes working directory",
          ),
        ])
      }
      if first_real_path is None {
        first_real_path = Some(lf.path)
      }
    }
  }
  let start_dir = match first_real_path {
    None => norm_cwd
    Some(resolved_file) =>
      match parent_dir(resolved_file) {
        Some(p) => p
        None => resolved_file
      }
  }
  let manifest = match load_module_manifest(fs, start_dir, limits=eff_limits) {
    Err(e) => return Err([e])
    Ok(m) => m
  }
  let budget = LoadBudgetState::new(eff_limits)
  let expanded_inputs : Array[LoadedFile] = []
  for idx, lf in loaded_inputs {
    let orig_idx = kept_original_indices[idx]
    let new_ast = match
      expand_embeds_in_file(fs, read_bytes, manifest, budget, lf.path, lf.ast) {
      Err(e) => return Err([e])
      Ok(f) => f
    }
    out_files[orig_idx] = new_ast
    expanded_inputs.push({ ..lf, ast: new_ast, })
  }
  if !has_non_stdlib {
    return Ok((out_files, []))
  }
  let visiting : Array[DfsStackEntry] = []
  match manifest {
    Some(m) =>
      match relative_subpath_segments(m.root_dir, start_dir) {
        Some(segs) if !is_cue_mod_subpath(segs) =>
          for lf in expanded_inputs {
            match lf.ast.package_clause {
              Some(pc) => {
                let base = if segs.is_empty() {
                  m.import_prefix
                } else {
                  let joined = segs.join("/")
                  "\{m.import_prefix}/\{joined}"
                }
                visiting.push({
                  canon_key: "\{base}:\{pc.name}",
                  display: format_import_display(base, pc.name),
                })
                break
              }
              None => ()
            }
          }
        _ => ()
      }
    None => ()
  }
  let resolver : DfsResolver = {
    fs,
    read_bytes,
    manifest,
    budget,
    tags,
    visiting,
    visited: Map([]),
    deps: [],
  }
  match resolver.resolve_file_list(expanded_inputs, 0) {
    Err(e) => Err([e])
    Ok(_) => Ok((out_files, resolver.deps))
  }
}

///|
/// Resolves all package imports across pre-parsed `parsed_files` after applying
/// file-level `@if(...)`/`@ignore()` build filters for `tags`.
pub fn resolve_files_imports_with_tags(
  fs : ModuleFs,
  file_paths : Array[String],
  parsed_files : Array[@syntax.File],
  tags : Map[String, String?],
  cwd~ : String = ".",
  limits? : ModLimits,
) -> Result[Array[@eval.PackageUnit], Array[ModError]] {
  match
    resolve_files_with_embed(fs, file_paths, parsed_files, tags, cwd~, limits?) {
    Err(e) => Err(e)
    Ok((_, deps)) => Ok(deps)
  }
}

///|
/// Resolves all package imports across pre-parsed `parsed_files`, returning
/// `Ok([])` with zero filesystem calls when all imports are standard library packages.
pub fn resolve_files_imports(
  fs : ModuleFs,
  file_paths : Array[String],
  parsed_files : Array[@syntax.File],
  cwd~ : String = ".",
  limits? : ModLimits,
) -> Result[Array[@eval.PackageUnit], Array[ModError]] {
  resolve_files_imports_with_tags(
    fs,
    file_paths,
    parsed_files,
    Map([]),
    cwd~,
    limits?,
  )
}

///|
/// Resolves and evaluates a CUE package using a caller-supplied `@eval.EvalConfig`.
pub fn eval_package_with_config(
  fs : ModuleFs,
  target_dir : String,
  config : @eval.EvalConfig,
  pkg_name? : String,
  expr? : @syntax.Expr,
  cwd~ : String = ".",
  limits? : ModLimits,
) -> Result[@eval.Value, Array[ModError]] {
  let eff_limits = match limits {
    Some(l) => l
    None => { ..ModLimits::default(), eval_limits: config.limits, }
  }
  let eval_cfg = { ..config, limits: eff_limits.eval_limits, }
  let graph = match
    resolve_package_with_tags(
      fs,
      target_dir,
      pkg_name?,
      cwd~,
      limits=eff_limits,
      tags=config.tags,
    ) {
    Err(errs) => return Err(errs)
    Ok(g) => g
  }
  let root_asts = graph.root.files.map(fn(f) { f.ast })
  let raw_val = @eval.eval_package_graph_with_config(
    graph.deps,
    root_asts,
    eval_cfg,
    expr?,
  )
  let budget = @eval.EvalBudget::new(eval_cfg.limits)
  let checked = @eval.validate_determined_constraints(
    raw_val,
    budget,
    validator?=eval_cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(checked)
  if errs.is_empty() {
    Ok(checked)
  } else {
    let mod_errs = errs.map(fn(e) {
      let kind : ModErrorKind = if e.kind == ResourceLimit {
        ResourceLimit
      } else {
        EvalError
      }
      mod_err(kind, target_dir, e.format(), span?=e.span)
    })
    Err(mod_errs)
  }
}

///|
/// Resolves and evaluates a CUE package using the default CueSmith stdlib configuration.
pub fn eval_package(
  fs : ModuleFs,
  target_dir : String,
  pkg_name? : String,
  expr? : @syntax.Expr,
  cwd~ : String = ".",
  limits? : ModLimits,
) -> Result[@eval.Value, Array[ModError]] {
  let eff_limits = limits.unwrap_or(ModLimits::default())
  let cfg = @builtins.default_eval_config(limits=eff_limits.eval_limits)
  eval_package_with_config(
    fs,
    target_dir,
    cfg,
    pkg_name?,
    expr?,
    cwd~,
    limits=eff_limits,
  )
}
