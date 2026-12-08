///|
fn trim_embed_ws(s : String) -> String {
  let chars = s.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && is_whitespace_char(chars[start]) {
    start += 1
  }
  while end > start && is_whitespace_char(chars[end - 1]) {
    end -= 1
  }
  let buf = StringBuilder()
  for i in start..<end {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn ascii_lower_str(s : String) -> String {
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
fn encode_utf8_bytes(s : String) -> Bytes {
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
fn decode_utf8_strict_bytes(bytes : Bytes) -> Result[String, String] {
  let buf = StringBuilder()
  let len = bytes.length()
  let mut i = 0
  while i < len {
    let b0 = bytes[i].to_int()
    if b0 < 0x80 {
      buf.write_char(b0.to_char().unwrap())
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= len {
        return Err("truncated 2-byte UTF-8 sequence at offset \{i}")
      }
      let b1 = bytes[i + 1].to_int()
      if (b1 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at offset \{i + 1}")
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= len {
        return Err("truncated 3-byte UTF-8 sequence at offset \{i}")
      }
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at offset \{i}")
      }
      if b0 == 0xE0 && b1 < 0xA0 {
        return Err("overlong 3-byte UTF-8 sequence at offset \{i}")
      }
      if b0 == 0xED && b1 >= 0xA0 {
        return Err("UTF-8 surrogate code point at offset \{i}")
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= len {
        return Err("truncated 4-byte UTF-8 sequence at offset \{i}")
      }
      let b1 = bytes[i + 1].to_int()
      let b2 = bytes[i + 2].to_int()
      let b3 = bytes[i + 3].to_int()
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte at offset \{i}")
      }
      if b0 == 0xF0 && b1 < 0x90 {
        return Err("overlong 4-byte UTF-8 sequence at offset \{i}")
      }
      if b0 == 0xF4 && b1 > 0x8F {
        return Err("UTF-8 code point out of range at offset \{i}")
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 4
    } else {
      return Err("invalid UTF-8 leading byte at offset \{i}")
    }
  }
  Ok(buf.to_string())
}

///|
fn file_has_extern_attr(file : @syntax.File) -> Bool {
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
fn check_file_extern_embed(
  file : @syntax.File,
  source_path : String,
) -> Result[@syntax.Span?, ModError] {
  for decl in file.decls {
    match decl {
      Attribute(attr) if attr.name == "extern" =>
        return Err(
          mod_err(
            EvalError,
            source_path,
            "extern attribute must appear before package clause",
            span=attr.span,
          ),
        )
      _ => ()
    }
  }
  let mut embed_span : @syntax.Span? = None
  for attr in file.pre_package_attrs {
    if attr.name == "extern" {
      if file.package_clause is None {
        return Err(
          mod_err(
            EvalError,
            source_path,
            "extern attribute without package clause",
            span=attr.span,
          ),
        )
      }
      let kind = trim_embed_ws(attr.body)
      if kind == "embed" {
        if embed_span is None {
          embed_span = Some(attr.span)
        }
      } else {
        return Err(
          mod_err(
            EvalError,
            source_path,
            "no interpreter defined for \"\{kind}\"",
            span=attr.span,
          ),
        )
      }
    }
  }
  Ok(embed_span)
}

///|
priv struct EmbedAttrSpec {
  file : String?
  glob : String?
  file_type : String?
}

///|
fn parse_embed_attr_body(
  body : String,
  source_path : String,
  span : @syntax.Span,
) -> Result[EmbedAttrSpec, ModError] {
  let parts : Array[String] = []
  let chars = body.to_array()
  let cur = StringBuilder()
  let mut in_quotes = false
  let mut escaped = false
  for ch in chars {
    if escaped {
      cur.write_char('\\')
      cur.write_char(ch)
      escaped = false
      continue
    }
    if in_quotes {
      if ch == '\\' {
        escaped = true
      } else if ch == '"' {
        in_quotes = false
        cur.write_char(ch)
      } else {
        cur.write_char(ch)
      }
    } else if ch == '"' {
      in_quotes = true
      cur.write_char(ch)
    } else if ch == ',' {
      parts.push(cur.to_string())
      cur.reset()
    } else {
      cur.write_char(ch)
    }
  }
  parts.push(cur.to_string())
  if in_quotes {
    return Err(
      mod_err(
        EvalError,
        source_path,
        "@embed: unterminated string in attribute",
        span~,
      ),
    )
  }
  let mut file : String? = None
  let mut glob : String? = None
  let mut file_type : String? = None
  for raw_part in parts {
    let trimmed = trim_embed_ws(raw_part)
    if trimmed.is_empty() {
      continue
    }
    let pchars = trimmed.to_array()
    let mut eq_idx = -1
    for i, ch in pchars {
      if ch == '=' {
        eq_idx = i
        break
      }
    }
    if eq_idx < 0 {
      continue
    }
    let key_buf = StringBuilder()
    for i in 0..<eq_idx {
      key_buf.write_char(pchars[i])
    }
    let val_buf = StringBuilder()
    for i in (eq_idx + 1)..<pchars.length() {
      val_buf.write_char(pchars[i])
    }
    let key = trim_embed_ws(key_buf.to_string())
    let raw_val = trim_embed_ws(val_buf.to_string())
    let unquoted = match unquote_embed_attr_val(raw_val, source_path, span) {
      Err(e) => return Err(e)
      Ok(s) => s
    }
    match key {
      "file" => file = Some(unquoted)
      "glob" => glob = Some(unquoted)
      "type" => file_type = Some(unquoted)
      _ => ()
    }
  }
  match (file, glob) {
    (Some(_), Some(_)) =>
      Err(
        mod_err(
          EvalError,
          source_path,
          "@embed: attribute cannot have both file and glob field",
          span~,
        ),
      )
    (None, None) =>
      Err(
        mod_err(
          EvalError,
          source_path,
          "@embed: attribute must have file or glob field",
          span~,
        ),
      )
    _ => Ok({ file, glob, file_type, })
  }
}

///|
fn unquote_embed_attr_val(
  raw : String,
  source_path : String,
  span : @syntax.Span,
) -> Result[String, ModError] {
  let chars = raw.to_array()
  if chars.length() >= 2 && chars[0] == '"' && chars[chars.length() - 1] == '"' {
    let out = StringBuilder()
    let mut i = 1
    let end = chars.length() - 1
    while i < end {
      let ch = chars[i]
      if ch == '\\' {
        if i + 1 >= end {
          return Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: invalid trailing escape in string",
              span~,
            ),
          )
        }
        let esc = chars[i + 1]
        match esc {
          '\\' => out.write_char('\\')
          '"' => out.write_char('"')
          'n' => out.write_char('\n')
          'r' => out.write_char('\r')
          't' => out.write_char('\t')
          _ => out.write_char(esc)
        }
        i += 2
      } else {
        out.write_char(ch)
        i += 1
      }
    }
    Ok(out.to_string())
  } else {
    Ok(raw)
  }
}

///|
fn validate_embed_rel_path(
  raw : String,
  is_glob : Bool,
  source_path : String,
  span : @syntax.Span,
) -> Result[Array[String], ModError] {
  if contains_nul(raw) {
    return Err(
      mod_err(PathEscape, source_path, "@embed: path contains NUL byte", span~),
    )
  }
  if raw.is_empty() {
    return Err(
      mod_err(EvalError, source_path, "@embed: empty file or glob path", span~),
    )
  }
  if raw.contains("\\") {
    return Err(
      mod_err(
        PathEscape,
        source_path,
        "@embed: backslashes are not allowed in path \"\{raw}\"",
        span~,
      ),
    )
  }
  if is_absolute_path(raw) {
    return Err(
      mod_err(
        PathEscape,
        source_path,
        "@embed: absolute paths are not allowed: \"\{raw}\"",
        span~,
      ),
    )
  }
  if is_glob && raw.contains("**") {
    return Err(
      mod_err(
        EvalError,
        source_path,
        "@embed: invalid glob pattern \"\{raw}\": '**' is not supported in patterns as of yet",
        span~,
      ),
    )
  }
  let segs = split_slash_segments(raw)
  for seg in segs {
    if seg.is_empty() {
      return Err(
        mod_err(
          EvalError,
          source_path,
          "@embed: invalid path \"\{raw}\"",
          span~,
        ),
      )
    }
    if seg == ".." {
      return Err(
        mod_err(
          PathEscape,
          source_path,
          "@embed: cannot refer to parent directory",
          span~,
        ),
      )
    }
    if seg == "." {
      return Err(
        mod_err(
          EvalError,
          source_path,
          "@embed: '.' segment is not allowed in \"\{raw}\"",
          span~,
        ),
      )
    }
  }
  Ok(segs)
}

///|
priv enum EmbedEncoding {
  EncJson
  EncYaml
  EncText
  EncBinary
}

///|
fn file_extension_lower(rel_path : String) -> String {
  let base = last_slash_segment(rel_path)
  let chars = base.to_array()
  let mut dot_idx = -1
  for i, ch in chars {
    if ch == '.' {
      dot_idx = i
    }
  }
  // Leading dotfile like `.gitignore` without another dot has no extension;
  // `.secret.json` has extension `.json`.
  if dot_idx <= 0 {
    return ""
  }
  let buf = StringBuilder()
  for i in dot_idx..<chars.length() {
    buf.write_char(chars[i])
  }
  ascii_lower_str(buf.to_string())
}

///|
fn resolve_embed_encoding(
  rel_path : String,
  explicit_type : String?,
  source_path : String,
  span : @syntax.Span,
) -> Result[EmbedEncoding, ModError] {
  match explicit_type {
    Some(t) =>
      match ascii_lower_str(t) {
        "json" => Ok(EncJson)
        "yaml" | "yml" => Ok(EncYaml)
        "text" => Ok(EncText)
        "binary" => Ok(EncBinary)
        "cue" =>
          Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: encoding \"cue\" not (yet) supported",
              span~,
            ),
          )
        _ =>
          Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: unknown encoding \"\{t}\"",
              span~,
            ),
          )
      }
    None =>
      match file_extension_lower(rel_path) {
        ".json" => Ok(EncJson)
        ".yaml" | ".yml" => Ok(EncYaml)
        ".txt" => Ok(EncText)
        ".cue" =>
          Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: encoding \"cue\" not (yet) supported",
              span~,
            ),
          )
        ".jsonl" | ".ndjson" =>
          Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: streaming not implemented",
              span~,
            ),
          )
        "" =>
          Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: no encoding specified for file \"\{rel_path}\"",
              span~,
            ),
          )
        ext =>
          Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: unknown file extension \{ext}",
              span~,
            ),
          )
      }
  }
}

///|
fn LoadBudgetState::remaining_source_bytes_i32(self : LoadBudgetState) -> Int32 {
  let max_bytes = self.limits.eval_limits.max_source_bytes.to_int64()
  if max_bytes < 0L {
    return 0
  }
  let rem = max_bytes - self.total_source_bytes
  if rem <= 0L {
    0
  } else if rem > 2147483647L {
    2147483647
  } else {
    rem.to_int()
  }
}

///|
fn LoadBudgetState::charge_byte_count(
  self : LoadBudgetState,
  path : String,
  byte_len : Int64,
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
  self.total_source_bytes += byte_len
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
fn check_no_nested_module_along_path(
  fs : ModuleFs,
  file_dir : String,
  segs : Array[String],
  rel_path : String,
  source_path : String,
  span : @syntax.Span,
) -> Result[Unit, ModError] {
  if segs.length() <= 1 || segs[0] == "cue.mod" {
    return Ok(())
  }
  let mut cur = file_dir
  for i in 0..<(segs.length() - 1) {
    cur = join_path(cur, segs[i])
    let sub_mod = join_path(cur, "cue.mod")
    match (fs.path_kind)(sub_mod) {
      Err(e) => return Err(fs_err_to_mod_err(sub_mod, e))
      Ok(Dir) | Ok(SymlinkOrSpecial) =>
        return Err(
          mod_err(
            EvalError,
            source_path,
            "@embed: cannot embed file \"\{rel_path}\": in different module",
            span~,
          ),
        )
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn load_and_decode_embedded_file(
  fs : ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?,
  file_dir : String,
  segs : Array[String],
  rel_path : String,
  explicit_type : String?,
  budget : LoadBudgetState,
  source_path : String,
  span : @syntax.Span,
) -> Result[@syntax.Expr, ModError] {
  let full_path = match verify_dir_segments_no_symlink(fs, file_dir, segs) {
    Err(e) => return Err(e)
    Ok(p) => p
  }
  match (fs.path_kind)(full_path) {
    Err(e) => return Err(fs_err_to_mod_err(full_path, e))
    Ok(SymlinkOrSpecial) =>
      return Err(
        mod_err(
          SymlinkRejected,
          full_path,
          "symlink or special file rejected at `\{full_path}`",
          span~,
        ),
      )
    Ok(Missing) =>
      return Err(
        mod_err(
          PackageNotFound,
          source_path,
          "@embed: open \{rel_path}: no such file or directory",
          span~,
        ),
      )
    Ok(Dir) =>
      return Err(
        mod_err(
          EvalError,
          source_path,
          "@embed: no encoding specified for file \"\{rel_path}\"",
          span~,
        ),
      )
    Ok(File) => ()
  }
  match
    check_no_nested_module_along_path(
      fs, file_dir, segs, rel_path, source_path, span,
    ) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let enc = match
    resolve_embed_encoding(rel_path, explicit_type, source_path, span) {
    Err(e) => return Err(e)
    Ok(e) => e
  }
  let rem_bytes = budget.remaining_source_bytes_i32()
  let max_read = if rem_bytes > budget.limits.eval_limits.max_source_bytes {
    budget.limits.eval_limits.max_source_bytes
  } else {
    rem_bytes
  }
  match enc {
    EncBinary => {
      let raw_bytes = match read_bytes {
        Some(rf) =>
          match rf(full_path, max_read) {
            Err(e) => return Err(fs_err_to_mod_err(full_path, e))
            Ok(b) => b
          }
        None =>
          match (fs.read_file)(full_path, max_read) {
            Err(e) => return Err(fs_err_to_mod_err(full_path, e))
            Ok(s) => encode_utf8_bytes(s)
          }
      }
      match budget.charge_byte_count(full_path, raw_bytes.length().to_int64()) {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
      Ok(Bytes(raw_bytes, span))
    }
    EncText | EncJson | EncYaml => {
      let text = match (fs.read_file)(full_path, max_read) {
        Err(e) => return Err(fs_err_to_mod_err(full_path, e))
        Ok(s) => s
      }
      match budget.charge_file(full_path, text) {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
      let eval_budget = @eval.EvalBudget::new(budget.limits.eval_limits)
      match enc {
        EncText => Ok(String(text, span))
        EncJson =>
          match @codec.validate_strict_json_with_budget(text, eval_budget) {
            Ok(expr) => Ok(expr)
            Err(errs) =>
              Err(
                mod_err(
                  EvalError,
                  source_path,
                  "@embed: " + errs[0].format(),
                  span~,
                ),
              )
          }
        EncYaml =>
          match @codec.parse_yaml_expr_with_budget(text, eval_budget) {
            Ok(expr) => Ok(expr)
            Err(errs) =>
              Err(
                mod_err(
                  EvalError,
                  source_path,
                  "@embed: " + errs[0].format(),
                  span~,
                ),
              )
          }
        EncBinary =>
          Err(
            mod_err(
              EvalError,
              source_path,
              "@embed: unexpected binary encoding branch",
              span~,
            ),
          )
      }
    }
  }
}

///|
fn match_char_class(
  pat : Array[Char],
  start_idx : Int32,
  ch : Char,
) -> Result[(Bool, Int32), String] {
  let len = pat.length()
  let mut idx = start_idx + 1
  if idx >= len {
    return Err("syntax error in pattern")
  }
  let mut negated = false
  if pat[idx] == '^' || pat[idx] == '!' {
    negated = true
    idx += 1
  }
  let mut matched = false
  let mut nrange = 0
  while idx < len {
    let c = pat[idx]
    if c == ']' && nrange > 0 {
      return Ok((if negated { !matched } else { matched }, idx + 1))
    }
    let lo = if c == '\\' {
      idx += 1
      if idx >= len {
        return Err("syntax error in pattern")
      }
      let esc = pat[idx]
      idx += 1
      esc
    } else {
      idx += 1
      c
    }
    nrange += 1
    if idx + 1 < len && pat[idx] == '-' && pat[idx + 1] != ']' {
      idx += 1
      let hi = if pat[idx] == '\\' {
        idx += 1
        if idx >= len {
          return Err("syntax error in pattern")
        }
        let esc = pat[idx]
        idx += 1
        esc
      } else {
        let h = pat[idx]
        idx += 1
        h
      }
      if ch >= lo && ch <= hi {
        matched = true
      }
    } else if ch == lo {
      matched = true
    }
  }
  Err("syntax error in pattern")
}

///|
fn glob_segment_match(pat : String, name : String) -> Result[Bool, String] {
  let p = pat.to_array()
  let s = name.to_array()
  glob_segment_match_at(p, 0, s, 0)
}

///|
fn glob_segment_match_at(
  pat : Array[Char],
  pi_in : Int32,
  name : Array[Char],
  si_in : Int32,
) -> Result[Bool, String] {
  let mut pi = pi_in
  let mut si = si_in
  while pi < pat.length() {
    let pc = pat[pi]
    match pc {
      '*' => {
        while pi < pat.length() && pat[pi] == '*' {
          pi += 1
        }
        if pi == pat.length() {
          return Ok(true)
        }
        for k in si..<=name.length() {
          match glob_segment_match_at(pat, pi, name, k) {
            Err(e) => return Err(e)
            Ok(true) => return Ok(true)
            Ok(false) => ()
          }
        }
        return Ok(false)
      }
      '?' => {
        if si >= name.length() {
          return Ok(false)
        }
        pi += 1
        si += 1
      }
      '[' => {
        if si >= name.length() {
          return Ok(false)
        }
        match match_char_class(pat, pi, name[si]) {
          Err(e) => return Err(e)
          Ok((false, _)) => return Ok(false)
          Ok((true, next_pi)) => {
            pi = next_pi
            si += 1
          }
        }
      }
      '\\' => {
        pi += 1
        if pi >= pat.length() {
          return Err("syntax error in pattern")
        }
        if si >= name.length() || name[si] != pat[pi] {
          return Ok(false)
        }
        pi += 1
        si += 1
      }
      _ => {
        if si >= name.length() || name[si] != pc {
          return Ok(false)
        }
        pi += 1
        si += 1
      }
    }
  }
  Ok(si == name.length())
}

///|
fn collect_glob_matches(
  fs : ModuleFs,
  cur_dir : String,
  rel_prefix : String,
  segs : Array[String],
  seg_idx : Int32,
  in_nested_module : Bool,
  budget : LoadBudgetState,
  raw_pat : String,
  source_path : String,
  span : @syntax.Span,
  out : Array[(String, Array[String])],
) -> Result[Unit, ModError] {
  match (fs.path_kind)(cur_dir) {
    Err(e) => return Err(fs_err_to_mod_err(cur_dir, e))
    Ok(SymlinkOrSpecial) =>
      return Err(
        mod_err(
          SymlinkRejected,
          cur_dir,
          "symlink or special file rejected at `\{cur_dir}`",
          span~,
        ),
      )
    Ok(Missing) | Ok(File) => return Ok(())
    Ok(Dir) => ()
  }
  let entries = match (fs.list_dir)(cur_dir, budget.limits.max_dir_entries) {
    Err(e) => return Err(fs_err_to_mod_err(cur_dir, e))
    Ok(list) => list
  }
  entries.sort()
  let pat_seg = segs[seg_idx]
  let is_last = seg_idx == segs.length() - 1
  for entry in entries {
    if entry.has_prefix(".") {
      continue
    }
    let matched = match glob_segment_match(pat_seg, entry) {
      Err(msg) =>
        return Err(
          mod_err(
            EvalError,
            source_path,
            "@embed: invalid glob pattern \"\{raw_pat}\": \{msg}",
            span~,
          ),
        )
      Ok(b) => b
    }
    if !matched {
      continue
    }
    let full_entry = join_path(cur_dir, entry)
    let rel_entry = if rel_prefix.is_empty() {
      entry
    } else {
      "\{rel_prefix}/\{entry}"
    }
    match (fs.path_kind)(full_entry) {
      Err(e) => return Err(fs_err_to_mod_err(full_entry, e))
      Ok(SymlinkOrSpecial) =>
        return Err(
          mod_err(
            SymlinkRejected,
            full_entry,
            "symlink or special file rejected at `\{full_entry}`",
            span~,
          ),
        )
      Ok(Missing) => ()
      Ok(File) =>
        if is_last {
          if in_nested_module {
            return Err(
              mod_err(
                EvalError,
                source_path,
                "@embed: cannot embed file \"\{rel_entry}\": in different module",
                span~,
              ),
            )
          }
          out.push((rel_entry, split_slash_segments(rel_entry)))
        }
      Ok(Dir) =>
        if !is_last {
          let next_nested = if in_nested_module {
            true
          } else if seg_idx == 0 && entry == "cue.mod" {
            false
          } else {
            let sub_mod = join_path(full_entry, "cue.mod")
            match (fs.path_kind)(sub_mod) {
              Err(e) => return Err(fs_err_to_mod_err(sub_mod, e))
              Ok(Dir) | Ok(SymlinkOrSpecial) => true
              Ok(_) => false
            }
          }
          match
            collect_glob_matches(
              fs,
              full_entry,
              rel_entry,
              segs,
              seg_idx + 1,
              next_nested,
              budget,
              raw_pat,
              source_path,
              span,
              out,
            ) {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
        }
    }
  }
  Ok(())
}

///|
fn eval_embed_attribute(
  fs : ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?,
  file_dir : String,
  attr : @syntax.Attribute,
  budget : LoadBudgetState,
  source_path : String,
) -> Result[@syntax.Expr, ModError] {
  let spec = match parse_embed_attr_body(attr.body, source_path, attr.span) {
    Err(e) => return Err(e)
    Ok(s) => s
  }
  match (spec.file, spec.glob) {
    (Some(rel), None) => {
      let segs = match
        validate_embed_rel_path(rel, false, source_path, attr.span) {
        Err(e) => return Err(e)
        Ok(s) => s
      }
      load_and_decode_embedded_file(
        fs,
        read_bytes,
        file_dir,
        segs,
        rel,
        spec.file_type,
        budget,
        source_path,
        attr.span,
      )
    }
    (None, Some(pat)) => {
      let segs = match
        validate_embed_rel_path(pat, true, source_path, attr.span) {
        Err(e) => return Err(e)
        Ok(s) => s
      }
      let matches : Array[(String, Array[String])] = []
      match
        collect_glob_matches(
          fs,
          file_dir,
          "",
          segs,
          0,
          false,
          budget,
          pat,
          source_path,
          attr.span,
          matches,
        ) {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
      matches.sort_by(fn(a, b) { a.0.compare(b.0) })
      let decls : Array[@syntax.Decl] = []
      for item in matches {
        let (rel_path, rel_segs) = item
        let decoded = match
          load_and_decode_embedded_file(
            fs,
            read_bytes,
            file_dir,
            rel_segs,
            rel_path,
            spec.file_type,
            budget,
            source_path,
            attr.span,
          ) {
          Err(e) => return Err(e)
          Ok(e) => e
        }
        let lbl : @syntax.FieldLabel = {
          alias_name: None,
          label: StringLit(rel_path, attr.span),
          constraint: Normal,
          span: attr.span,
        }
        decls.push(Field([lbl], decoded, [], attr.span))
      }
      Ok(Struct(decls, attr.span))
    }
    _ =>
      Err(
        mod_err(
          EvalError,
          source_path,
          "@embed: unexpected embed target branch",
          span=attr.span,
        ),
      )
  }
}

///|
fn rewrite_embed_expr(
  fs : ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?,
  file_dir : String,
  expr : @syntax.Expr,
  budget : LoadBudgetState,
  source_path : String,
) -> Result[@syntax.Expr, ModError] {
  match expr {
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_)
    | Ident(_, _, _) => Ok(expr)
    StringInterp(parts, sp) => {
      let out : Array[@syntax.StringInterpPart] = []
      for part in parts {
        match part {
          Text(_) => out.push(part)
          Expr(e) =>
            match
              rewrite_embed_expr(
                fs, read_bytes, file_dir, e, budget, source_path,
              ) {
              Err(err) => return Err(err)
              Ok(ne) => out.push(Expr(ne))
            }
        }
      }
      Ok(StringInterp(out, sp))
    }
    BytesInterp(parts, sp) => {
      let out : Array[@syntax.BytesInterpPart] = []
      for part in parts {
        match part {
          BytesChunk(_) => out.push(part)
          Expr(e) =>
            match
              rewrite_embed_expr(
                fs, read_bytes, file_dir, e, budget, source_path,
              ) {
              Err(err) => return Err(err)
              Ok(ne) => out.push(Expr(ne))
            }
        }
      }
      Ok(BytesInterp(out, sp))
    }
    Unary(op, inner, sp) =>
      match
        rewrite_embed_expr(fs, read_bytes, file_dir, inner, budget, source_path) {
        Err(err) => Err(err)
        Ok(ni) => Ok(Unary(op, ni, sp))
      }
    Binary(op, lhs, rhs, sp) =>
      match
        (
          rewrite_embed_expr(fs, read_bytes, file_dir, lhs, budget, source_path),
          rewrite_embed_expr(fs, read_bytes, file_dir, rhs, budget, source_path),
        ) {
        (Err(err), _) | (_, Err(err)) => Err(err)
        (Ok(nl), Ok(nr)) => Ok(Binary(op, nl, nr, sp))
      }
    Struct(decls, sp) =>
      match
        rewrite_embed_decls(
          fs, read_bytes, file_dir, decls, budget, source_path,
        ) {
        Err(err) => Err(err)
        Ok(nd) => Ok(Struct(nd, sp))
      }
    List(elems, ell_ty, has_ell, sp) => {
      let out_elems : Array[@syntax.ListElem] = []
      for el in elems {
        match el {
          Expr(e) =>
            match
              rewrite_embed_expr(
                fs, read_bytes, file_dir, e, budget, source_path,
              ) {
              Err(err) => return Err(err)
              Ok(ne) => out_elems.push(Expr(ne))
            }
          Comprehension(clauses, body, csp) => {
            let nclauses = match
              rewrite_embed_clauses(
                fs, read_bytes, file_dir, clauses, budget, source_path,
              ) {
              Err(err) => return Err(err)
              Ok(cs) => cs
            }
            let nbody = match
              rewrite_embed_expr(
                fs, read_bytes, file_dir, body, budget, source_path,
              ) {
              Err(err) => return Err(err)
              Ok(nb) => nb
            }
            out_elems.push(Comprehension(nclauses, nbody, csp))
          }
        }
      }
      let new_ell = match ell_ty {
        None => None
        Some(et) =>
          match
            rewrite_embed_expr(
              fs, read_bytes, file_dir, et, budget, source_path,
            ) {
            Err(err) => return Err(err)
            Ok(net) => Some(net)
          }
      }
      Ok(List(out_elems, new_ell, has_ell, sp))
    }
    Selector(target, lbl, sp) =>
      match
        rewrite_embed_expr(
          fs, read_bytes, file_dir, target, budget, source_path,
        ) {
        Err(err) => Err(err)
        Ok(nt) => Ok(Selector(nt, lbl, sp))
      }
    Index(target, idx, sp) =>
      match
        (
          rewrite_embed_expr(
            fs, read_bytes, file_dir, target, budget, source_path,
          ),
          rewrite_embed_expr(fs, read_bytes, file_dir, idx, budget, source_path),
        ) {
        (Err(err), _) | (_, Err(err)) => Err(err)
        (Ok(nt), Ok(ni)) => Ok(Index(nt, ni, sp))
      }
    Slice(target, lo, hi, sp) => {
      let nt = match
        rewrite_embed_expr(
          fs, read_bytes, file_dir, target, budget, source_path,
        ) {
        Err(err) => return Err(err)
        Ok(x) => x
      }
      let nlo = match lo {
        None => None
        Some(e) =>
          match
            rewrite_embed_expr(fs, read_bytes, file_dir, e, budget, source_path) {
            Err(err) => return Err(err)
            Ok(x) => Some(x)
          }
      }
      let nhi = match hi {
        None => None
        Some(e) =>
          match
            rewrite_embed_expr(fs, read_bytes, file_dir, e, budget, source_path) {
            Err(err) => return Err(err)
            Ok(x) => Some(x)
          }
      }
      Ok(Slice(nt, nlo, nhi, sp))
    }
    Call(callee, args, sp) => {
      let nc = match
        rewrite_embed_expr(
          fs, read_bytes, file_dir, callee, budget, source_path,
        ) {
        Err(err) => return Err(err)
        Ok(x) => x
      }
      let nargs : Array[@syntax.Expr] = []
      for a in args {
        match
          rewrite_embed_expr(fs, read_bytes, file_dir, a, budget, source_path) {
          Err(err) => return Err(err)
          Ok(na) => nargs.push(na)
        }
      }
      Ok(Call(nc, nargs, sp))
    }
    Paren(inner, sp) =>
      match
        rewrite_embed_expr(fs, read_bytes, file_dir, inner, budget, source_path) {
        Err(err) => Err(err)
        Ok(ni) => Ok(Paren(ni, sp))
      }
    Alias(name, inner, sp) =>
      match
        rewrite_embed_expr(fs, read_bytes, file_dir, inner, budget, source_path) {
        Err(err) => Err(err)
        Ok(ni) => Ok(Alias(name, ni, sp))
      }
  }
}

///|
fn rewrite_embed_clauses(
  fs : ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?,
  file_dir : String,
  clauses : Array[@syntax.Clause],
  budget : LoadBudgetState,
  source_path : String,
) -> Result[Array[@syntax.Clause], ModError] {
  let out : Array[@syntax.Clause] = []
  for cl in clauses {
    match cl {
      For(k, v, src, sp) =>
        match
          rewrite_embed_expr(fs, read_bytes, file_dir, src, budget, source_path) {
          Err(err) => return Err(err)
          Ok(ns) => out.push(For(k, v, ns, sp))
        }
      If(cond, sp) =>
        match
          rewrite_embed_expr(
            fs, read_bytes, file_dir, cond, budget, source_path,
          ) {
          Err(err) => return Err(err)
          Ok(nc) => out.push(If(nc, sp))
        }
      Let(name, rhs, sp) =>
        match
          rewrite_embed_expr(fs, read_bytes, file_dir, rhs, budget, source_path) {
          Err(err) => return Err(err)
          Ok(nr) => out.push(Let(name, nr, sp))
        }
    }
  }
  Ok(out)
}

///|
fn rewrite_embed_label(
  fs : ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?,
  file_dir : String,
  fl : @syntax.FieldLabel,
  budget : LoadBudgetState,
  source_path : String,
) -> Result[@syntax.FieldLabel, ModError] {
  let new_lbl : @syntax.Label = match fl.label {
    Ident(_, _, _) | StringLit(_, _) => fl.label
    DynamicExpr(e, sp) =>
      match
        rewrite_embed_expr(fs, read_bytes, file_dir, e, budget, source_path) {
        Err(err) => return Err(err)
        Ok(ne) => DynamicExpr(ne, sp)
      }
    DynamicInterp(parts, sp) => {
      let nparts : Array[@syntax.StringInterpPart] = []
      for p in parts {
        match p {
          Text(_) => nparts.push(p)
          Expr(e) =>
            match
              rewrite_embed_expr(
                fs, read_bytes, file_dir, e, budget, source_path,
              ) {
              Err(err) => return Err(err)
              Ok(ne) => nparts.push(Expr(ne))
            }
        }
      }
      DynamicInterp(nparts, sp)
    }
    Pattern(alias_opt, e, sp) =>
      match
        rewrite_embed_expr(fs, read_bytes, file_dir, e, budget, source_path) {
        Err(err) => return Err(err)
        Ok(ne) => Pattern(alias_opt, ne, sp)
      }
  }
  Ok({ ..fl, label: new_lbl, })
}

///|
fn rewrite_embed_decls(
  fs : ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?,
  file_dir : String,
  decls : Array[@syntax.Decl],
  budget : LoadBudgetState,
  source_path : String,
) -> Result[Array[@syntax.Decl], ModError] {
  let out : Array[@syntax.Decl] = []
  for decl in decls {
    match decl {
      Ellipsis(_) | Attribute(_) => out.push(decl)
      Let(name, rhs, sp) =>
        match
          rewrite_embed_expr(fs, read_bytes, file_dir, rhs, budget, source_path) {
          Err(err) => return Err(err)
          Ok(nr) => out.push(Let(name, nr, sp))
        }
      Embed(e, attrs, sp) =>
        match
          rewrite_embed_expr(fs, read_bytes, file_dir, e, budget, source_path) {
          Err(err) => return Err(err)
          Ok(ne) => out.push(Embed(ne, attrs, sp))
        }
      Comprehension(clauses, body_decls, sp) => {
        let nclauses = match
          rewrite_embed_clauses(
            fs, read_bytes, file_dir, clauses, budget, source_path,
          ) {
          Err(err) => return Err(err)
          Ok(cs) => cs
        }
        let nbody = match
          rewrite_embed_decls(
            fs, read_bytes, file_dir, body_decls, budget, source_path,
          ) {
          Err(err) => return Err(err)
          Ok(ds) => ds
        }
        out.push(Comprehension(nclauses, nbody, sp))
      }
      Field(labels, value, attrs, sp) => {
        let nlabels : Array[@syntax.FieldLabel] = []
        for fl in labels {
          match
            rewrite_embed_label(
              fs, read_bytes, file_dir, fl, budget, source_path,
            ) {
            Err(err) => return Err(err)
            Ok(nl) => nlabels.push(nl)
          }
        }
        let mut cur_val = match
          rewrite_embed_expr(
            fs, read_bytes, file_dir, value, budget, source_path,
          ) {
          Err(err) => return Err(err)
          Ok(nv) => nv
        }
        let kept_attrs : Array[@syntax.Attribute] = []
        for attr in attrs {
          if attr.name == "embed" {
            let emb_expr = match
              eval_embed_attribute(
                fs, read_bytes, file_dir, attr, budget, source_path,
              ) {
              Err(err) => return Err(err)
              Ok(ee) => ee
            }
            cur_val = Binary(And, cur_val, emb_expr, sp)
          } else {
            kept_attrs.push(attr)
          }
        }
        out.push(Field(nlabels, cur_val, kept_attrs, sp))
      }
    }
  }
  Ok(out)
}

///|
fn expand_embeds_in_file(
  fs : ModuleFs,
  read_bytes : ((String, Int32) -> Result[Bytes, FsError])?,
  manifest : ModuleManifest?,
  budget : LoadBudgetState,
  source_path : String,
  file : @syntax.File,
) -> Result[@syntax.File, ModError] {
  let embed_span_opt = match check_file_extern_embed(file, source_path) {
    Err(e) => return Err(e)
    Ok(s) => s
  }
  let embed_span = match embed_span_opt {
    None => return Ok(file)
    Some(sp) => sp
  }
  match manifest {
    None =>
      return Err(
        mod_err(
          EvalError,
          source_path,
          "cannot embed files when not in a module",
          span=embed_span,
        ),
      )
    Some(_) => ()
  }
  let norm_path = normalize_path(source_path)
  let file_dir = match parent_dir(norm_path) {
    Some(p) => p
    None => "."
  }
  let new_decls = match
    rewrite_embed_decls(
      fs,
      read_bytes,
      file_dir,
      file.decls,
      budget,
      source_path,
    ) {
    Err(e) => return Err(e)
    Ok(ds) => ds
  }
  Ok({ ..file, decls: new_decls, })
}
