///|
#derive(Eq)
priv enum PathOs {
  OsUnix
  OsWindows
  OsPlan9
}

///|
fn pth_parse_os(
  val : @eval.Value,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> Result[PathOs, @eval.Value] {
  let resolved = @eval.resolve_default(val, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Err(Bottom([rl]))
        None => Err(Bottom(errs))
      }
    Constrained(inner, _) => pth_parse_os(inner, fn_name, budget)
    String("unix") => Ok(OsUnix)
    String("windows") => Ok(OsWindows)
    String("plan9") => Ok(OsPlan9)
    Top | StringKind(_, _) | Disjunction(_) =>
      Err(
        @eval.bottom_err(Incomplete, "path.\{fn_name}: incomplete os argument"),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "path.\{fn_name}: os must be path.Unix, path.Windows, or path.Plan9",
        ),
      )
  }
}

///|
fn pth_expect_string(
  val : @eval.Value,
  fn_name : String,
  label : String,
  budget : @eval.EvalBudget,
) -> Result[String, @eval.Value] {
  let resolved = @eval.resolve_default(val, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Err(Bottom([rl]))
        None => Err(Bottom(errs))
      }
    Constrained(inner, _) => pth_expect_string(inner, fn_name, label, budget)
    String(s) => Ok(s)
    Top | StringKind(_, _) | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "path.\{fn_name}: incomplete \{label} argument",
        ),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "path.\{fn_name}: \{label} must be a string",
        ),
      )
  }
}

///|
fn pth_expect_string_list(
  val : @eval.Value,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> Result[Array[String], @eval.Value] {
  let resolved = @eval.resolve_default(val, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Err(Bottom([rl]))
        None => Err(Bottom(errs))
      }
    Constrained(inner, _) => pth_expect_string_list(inner, fn_name, budget)
    List(l) =>
      if l.tail is Some(_) {
        Err(
          @eval.bottom_err(
            Incomplete,
            "path.\{fn_name}: elem must be a closed list",
          ),
        )
      } else {
        let out : Array[String] = []
        for elem in l.elems {
          match pth_expect_string(elem, fn_name, "elem item", budget) {
            Ok(s) => out.push(s)
            Err(b) => return Err(b)
          }
        }
        Ok(out)
      }
    Top | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "path.\{fn_name}: incomplete elem list argument",
        ),
      )
    _ =>
      Err(@eval.bottom_err(InvalidArg, "path.\{fn_name}: elem must be a list"))
  }
}

///|
fn pth_is_sep(ch : Char, os : PathOs) -> Bool {
  match os {
    OsUnix | OsPlan9 => ch == '/'
    OsWindows => ch == '/' || ch == '\\'
  }
}

///|
fn pth_sep(os : PathOs) -> Char {
  match os {
    OsUnix | OsPlan9 => '/'
    OsWindows => '\\'
  }
}

///|
fn pth_is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn pth_volume_name_len(path : String, os : PathOs) -> Int32 {
  match os {
    OsUnix | OsPlan9 => 0
    OsWindows => {
      let chars = path.to_array()
      if chars.length() >= 2 && pth_is_ascii_alpha(chars[0]) && chars[1] == ':' {
        return 2
      }
      if chars.length() >= 5 &&
        pth_is_sep(chars[0], OsWindows) &&
        pth_is_sep(chars[1], OsWindows) &&
        !pth_is_sep(chars[2], OsWindows) {
        let mut i = 3
        while i < chars.length() && !pth_is_sep(chars[i], OsWindows) {
          i += 1
        }
        if i + 1 < chars.length() && !pth_is_sep(chars[i + 1], OsWindows) {
          i += 1
          while i < chars.length() && !pth_is_sep(chars[i], OsWindows) {
            i += 1
          }
          return i
        }
      }
      0
    }
  }
}

///|
fn pth_slice(chars : Array[Char], start : Int32, end : Int32) -> String {
  let sb = StringBuilder()
  let mut i = start
  while i < end {
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
fn pth_volume_name(path : String, os : PathOs) -> String {
  let vlen = pth_volume_name_len(path, os)
  if vlen <= 0 {
    ""
  } else {
    pth_slice(path.to_array(), 0, vlen)
  }
}

///|
fn pth_to_slash(path : String, os : PathOs) -> String {
  match os {
    OsUnix | OsPlan9 => path
    OsWindows => {
      let sb = StringBuilder()
      for ch in path {
        sb.write_char(if ch == '\\' { '/' } else { ch })
      }
      sb.to_string()
    }
  }
}

///|
fn pth_from_slash(path : String, os : PathOs) -> String {
  match os {
    OsUnix | OsPlan9 => path
    OsWindows => {
      let sb = StringBuilder()
      for ch in path {
        sb.write_char(if ch == '/' { '\\' } else { ch })
      }
      sb.to_string()
    }
  }
}

///|
fn pth_is_abs(path : String, os : PathOs) -> Bool {
  match os {
    OsUnix => path.has_prefix("/")
    OsPlan9 => path.has_prefix("/") || path.has_prefix("#")
    OsWindows => {
      let chars = path.to_array()
      let vlen = pth_volume_name_len(path, OsWindows)
      if vlen == 0 {
        return false
      }
      if vlen > 2 {
        return true // UNC \\host\share
      }
      chars.length() > vlen && pth_is_sep(chars[vlen], OsWindows)
    }
  }
}

///|
fn pth_clean(path : String, os : PathOs) -> String {
  let vlen = pth_volume_name_len(path, os)
  let chars = path.to_array()
  let vol = pth_slice(chars, 0, vlen)
  let rest = pth_slice(chars, vlen, chars.length()).to_array()
  if rest.is_empty() {
    if vol.is_empty() {
      return "."
    } else if os == OsWindows {
      return pth_from_slash(vol, OsWindows) + "."
    }
  }
  let rooted = !rest.is_empty() && pth_is_sep(rest[0], os)
  let segs : Array[String] = []
  let mut i = if rooted { 1 } else { 0 }
  while i < rest.length() {
    while i < rest.length() && pth_is_sep(rest[i], os) {
      i += 1
    }
    if i >= rest.length() {
      break
    }
    let start = i
    while i < rest.length() && !pth_is_sep(rest[i], os) {
      i += 1
    }
    let seg = pth_slice(rest, start, i)
    if seg == "." {
      ()
    } else if seg == ".." {
      if !segs.is_empty() && segs[segs.length() - 1] != ".." {
        let _ = segs.pop()
      } else if !rooted {
        segs.push("..")
      }
    } else {
      segs.push(seg)
    }
  }
  let sep = pth_sep(os)
  let out = StringBuilder()
  if os == OsWindows && !vol.is_empty() {
    out.write_string(pth_from_slash(vol, OsWindows))
  }
  if rooted {
    out.write_char(sep)
  }
  for idx, seg in segs {
    if idx > 0 {
      out.write_char(sep)
    }
    out.write_string(seg)
  }
  let s = out.to_string()
  if s.is_empty() {
    "."
  } else {
    s
  }
}

///|
fn pth_split(path : String, os : PathOs) -> (String, String) {
  let vlen = pth_volume_name_len(path, os)
  let chars = path.to_array()
  let mut i = chars.length() - 1
  while i >= vlen && !pth_is_sep(chars[i], os) {
    i -= 1
  }
  let dir = pth_slice(chars, 0, i + 1)
  let file = pth_slice(chars, i + 1, chars.length())
  (dir, file)
}

///|
fn pth_dir(path : String, os : PathOs) -> String {
  let vlen = pth_volume_name_len(path, os)
  let chars = path.to_array()
  let mut i = chars.length() - 1
  while i >= vlen && !pth_is_sep(chars[i], os) {
    i -= 1
  }
  let dir = pth_slice(chars, 0, i + 1)
  if dir.is_empty() {
    "."
  } else {
    pth_clean(dir, os)
  }
}

///|
fn pth_base(path : String, os : PathOs) -> String {
  if path.is_empty() {
    return "."
  }
  let chars = path.to_array()
  let vlen = pth_volume_name_len(path, os)
  let mut end = chars.length()
  while end > vlen && pth_is_sep(chars[end - 1], os) {
    end -= 1
  }
  if end == 0 {
    return if os == OsWindows { "\\" } else { "/" }
  }
  let stripped = pth_slice(chars, vlen, end)
  if stripped.is_empty() {
    let vol = pth_volume_name(path, os)
    if vlen == 2 && chars.length() > 2 && pth_is_sep(chars[2], os) {
      return pth_from_slash(vol, os) + "\\"
    }
    return pth_from_slash(vol, os)
  }
  let s_chars = stripped.to_array()
  let mut i = s_chars.length() - 1
  while i >= 0 && !pth_is_sep(s_chars[i], os) {
    i -= 1
  }
  pth_slice(s_chars, i + 1, s_chars.length())
}

///|
fn pth_ext(path : String, os : PathOs) -> String {
  let chars = path.to_array()
  let vlen = pth_volume_name_len(path, os)
  let mut i = chars.length() - 1
  while i >= vlen && !pth_is_sep(chars[i], os) {
    if chars[i] == '.' {
      return pth_slice(chars, i, chars.length())
    }
    i -= 1
  }
  ""
}

///|
fn pth_join(elems : Array[String], os : PathOs) -> String {
  let non_empty : Array[String] = []
  for el in elems {
    if !el.is_empty() {
      non_empty.push(el)
    }
  }
  if non_empty.is_empty() {
    return ""
  }
  let sep = pth_sep(os)
  let sb = StringBuilder()
  for i, el in non_empty {
    if i > 0 {
      sb.write_char(sep)
    }
    sb.write_string(el)
  }
  pth_clean(sb.to_string(), os)
}

///|
fn pth_split_list(path : String, os : PathOs) -> Array[String] {
  if path.is_empty() {
    return []
  }
  let delim = match os {
    OsUnix => ':'
    OsWindows => ';'
    OsPlan9 => Int32::unsafe_to_char(0)
  }
  let chars = path.to_array()
  let out : Array[String] = []
  let mut start = 0
  for i, ch in chars {
    if ch == delim {
      out.push(pth_slice(chars, start, i))
      start = i + 1
    }
  }
  out.push(pth_slice(chars, start, chars.length()))
  out
}

///|
fn pth_split_clean_parts(
  clean_path : String,
  os : PathOs,
) -> (String, Bool, Array[String]) {
  let vlen = pth_volume_name_len(clean_path, os)
  let chars = clean_path.to_array()
  let vol = pth_slice(chars, 0, vlen)
  let rooted = chars.length() > vlen && pth_is_sep(chars[vlen], os)
  let start = if rooted { vlen + 1 } else { vlen }
  let rest = pth_slice(chars, start, chars.length())
  if rest.is_empty() || rest == "." {
    return (vol, rooted, [])
  }
  let r_chars = rest.to_array()
  let segs : Array[String] = []
  let mut s = 0
  for i, ch in r_chars {
    if pth_is_sep(ch, os) {
      if i > s {
        segs.push(pth_slice(r_chars, s, i))
      }
      s = i + 1
    }
  }
  if r_chars.length() > s {
    segs.push(pth_slice(r_chars, s, r_chars.length()))
  }
  (vol, rooted, segs)
}

///|
fn pth_rel(
  base_raw : String,
  targ_raw : String,
  os : PathOs,
) -> Result[String, String] {
  let base = pth_clean(base_raw, os)
  let targ = pth_clean(targ_raw, os)
  if base == targ {
    return Ok(".")
  }
  let (b_vol, b_abs, b_segs) = pth_split_clean_parts(base, os)
  let (t_vol, t_abs, t_segs) = pth_split_clean_parts(targ, os)
  if b_vol.to_lower() != t_vol.to_lower() || b_abs != t_abs {
    return Err("Rel: can't make \{targ_raw} relative to \{base_raw}")
  }
  let mut common = 0
  let min_len = if b_segs.length() < t_segs.length() {
    b_segs.length()
  } else {
    t_segs.length()
  }
  while common < min_len && b_segs[common] == t_segs[common] {
    common += 1
  }
  if common < b_segs.length() && b_segs[common] == ".." {
    return Err("Rel: can't make \{targ_raw} relative to \{base_raw}")
  }
  let out : Array[String] = []
  for _ in common..<b_segs.length() {
    out.push("..")
  }
  for i in common..<t_segs.length() {
    out.push(t_segs[i])
  }
  if out.is_empty() {
    Ok(".")
  } else {
    let sep = pth_sep(os)
    let sb = StringBuilder()
    for i, s in out {
      if i > 0 {
        sb.write_char(sep)
      }
      sb.write_string(s)
    }
    Ok(sb.to_string())
  }
}

///|
fn pth_match_char_class(
  pat : Array[Char],
  start : Int32,
  ch : Char,
  os : PathOs,
) -> Result[(Bool, Int32), String] {
  let n = pat.length()
  let mut i = start
  if i >= n {
    return Err("syntax error in pattern")
  }
  let negated = pat[i] == '^'
  if negated {
    i += 1
  }
  let mut matched = false
  let mut first = true
  while i < n {
    let c = pat[i]
    if c == ']' && !first {
      return Ok((if negated { !matched } else { matched }, i + 1))
    }
    first = false
    let lo = if os != OsWindows && c == '\\' {
      if i + 1 >= n {
        return Err("syntax error in pattern")
      }
      i += 1
      pat[i]
    } else {
      c
    }
    i += 1
    if i + 1 < n && pat[i] == '-' && pat[i + 1] != ']' {
      i += 1
      let hi_raw = pat[i]
      let hi = if os != OsWindows && hi_raw == '\\' {
        if i + 1 >= n {
          return Err("syntax error in pattern")
        }
        i += 1
        pat[i]
      } else {
        hi_raw
      }
      i += 1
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
fn pth_match_segment(
  pat_s : String,
  name_s : String,
  os : PathOs,
  budget : @eval.EvalBudget,
) -> Result[Bool, @eval.CueError] {
  let pat = pat_s.to_array()
  let name = name_s.to_array()
  let mut pi = 0
  let mut ni = 0
  let mut star_pi = -1
  let mut star_ni = -1
  while ni < name.length() {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if pi < pat.length() {
      let pc = pat[pi]
      if pc == '*' {
        star_pi = pi
        star_ni = ni
        pi += 1
        continue
      }
      if pc == '?' {
        pi += 1
        ni += 1
        continue
      }
      if pc == '[' {
        match pth_match_char_class(pat, pi + 1, name[ni], os) {
          Err(msg) =>
            return Err(@eval.CueError::new(InvalidArg, "path.Match: \{msg}"))
          Ok((true, next_pi)) => {
            pi = next_pi
            ni += 1
            continue
          }
          Ok((false, _)) => ()
        }
      } else if os != OsWindows && pc == '\\' {
        if pi + 1 >= pat.length() {
          return Err(
            @eval.CueError::new(
              InvalidArg,
              "path.Match: syntax error in pattern",
            ),
          )
        }
        if pat[pi + 1] == name[ni] {
          pi += 2
          ni += 1
          continue
        }
      } else if pc == name[ni] {
        pi += 1
        ni += 1
        continue
      }
    }
    if star_pi >= 0 {
      pi = star_pi + 1
      star_ni += 1
      ni = star_ni
    } else {
      return Ok(false)
    }
  }
  while pi < pat.length() && pat[pi] == '*' {
    pi += 1
  }
  // Validate trailing pattern syntax (e.g. unclosed `[`) even after `name` ends
  let mut chk = pi
  while chk < pat.length() {
    if pat[chk] == '[' {
      match pth_match_char_class(pat, chk + 1, ' ', os) {
        Err(msg) =>
          return Err(@eval.CueError::new(InvalidArg, "path.Match: \{msg}"))
        Ok((_, next_pi)) => chk = next_pi
      }
    } else if os != OsWindows && pat[chk] == '\\' {
      if chk + 1 >= pat.length() {
        return Err(
          @eval.CueError::new(InvalidArg, "path.Match: syntax error in pattern"),
        )
      }
      chk += 2
    } else {
      chk += 1
    }
  }
  Ok(pi == pat.length())
}

///|
fn pth_match(
  pat : String,
  name : String,
  os : PathOs,
  budget : @eval.EvalBudget,
) -> Result[Bool, @eval.CueError] {
  let p_segs = pth_to_slash(pat, os).split("/").collect()
  let n_segs = pth_to_slash(name, os).split("/").collect()
  if p_segs.length() != n_segs.length() {
    // Still check pattern syntax across segments for invalid `[` errors
    for ps in p_segs {
      let _ = match pth_match_segment(ps.to_owned(), "", os, budget) {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
    }
    return Ok(false)
  }
  for i in 0..<p_segs.length() {
    match
      pth_match_segment(p_segs[i].to_owned(), n_segs[i].to_owned(), os, budget) {
      Err(e) => return Err(e)
      Ok(false) => {
        for j in (i + 1)..<p_segs.length() {
          match pth_match_segment(p_segs[j].to_owned(), "", os, budget) {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
        }
        return Ok(false)
      }
      Ok(true) => ()
    }
  }
  Ok(true)
}

///|
/// Evaluates a non-call constant member lookup on the CUE `path` package (`Unix`, `Windows`, `Plan9`).
pub fn eval_path_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match member_name {
    "Unix" => Some(@eval.Value::String("unix"))
    "Windows" => Some(@eval.Value::String("windows"))
    "Plan9" => Some(@eval.Value::String("plan9"))
    _ => None
  }
}

///|
fn pth_take_os_opt(
  args : Array[@eval.Value],
  os_idx : Int32,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> Result[PathOs, @eval.Value] {
  if args.length() == os_idx {
    Ok(OsUnix)
  } else if args.length() == os_idx + 1 {
    pth_parse_os(args[os_idx], fn_name, budget)
  } else {
    Err(
      @eval.bottom_err(
        InvalidArg,
        "path.\{fn_name}: expected \{os_idx} or \{os_idx + 1} argument(s), got \{args.length()}",
      ),
    )
  }
}

///|
/// Evaluates a call to a CUE `path` standard library function.
pub fn eval_path_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  for arg in args {
    match arg {
      Bottom(errs) =>
        match @eval.first_resource_limit_error(errs) {
          Some(rl) => return Some(Bottom([rl]))
          None => ()
        }
      _ => ()
    }
  }
  match fn_name {
    "Clean" | "Base" | "Dir" | "Ext" | "FromSlash" | "ToSlash" | "VolumeName" => {
      let os = match pth_take_os_opt(args, 1, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let p = match pth_expect_string(args[0], fn_name, "path", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      let res = match fn_name {
        "Clean" => pth_clean(p, os)
        "Base" => pth_base(p, os)
        "Dir" => pth_dir(p, os)
        "Ext" => pth_ext(p, os)
        "FromSlash" => pth_from_slash(p, os)
        "ToSlash" => pth_to_slash(p, os)
        _ => pth_volume_name(p, os)
      }
      Some(@eval.Value::String(res))
    }
    "IsAbs" => {
      let os = match pth_take_os_opt(args, 1, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let p = match pth_expect_string(args[0], fn_name, "path", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      Some(@eval.Value::Bool(pth_is_abs(p, os)))
    }
    "Split" => {
      let os = match pth_take_os_opt(args, 1, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let p = match pth_expect_string(args[0], fn_name, "path", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      let (d, f) = pth_split(p, os)
      Some(
        @eval.Value::List({
          elems: [@eval.Value::String(d), @eval.Value::String(f)],
          tail: None,
        }),
      )
    }
    "SplitList" => {
      let os = match pth_take_os_opt(args, 1, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let p = match pth_expect_string(args[0], fn_name, "path", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      let parts = pth_split_list(p, os)
      match budget.check_output_bytes(parts.length()) {
        Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      Some(
        @eval.Value::List({
          elems: parts.map(fn(s) { @eval.Value::String(s) }),
          tail: None,
        }),
      )
    }
    "Join" => {
      let os = match pth_take_os_opt(args, 1, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let elems = match pth_expect_string_list(args[0], fn_name, budget) {
        Ok(xs) => xs
        Err(b) => return Some(b)
      }
      Some(@eval.Value::String(pth_join(elems, os)))
    }
    "Resolve" => {
      let os = match pth_take_os_opt(args, 2, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let dir = match pth_expect_string(args[0], fn_name, "dir", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      let sub = match pth_expect_string(args[1], fn_name, "sub", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      if pth_is_abs(sub, os) {
        Some(@eval.Value::String(pth_clean(sub, os)))
      } else {
        Some(@eval.Value::String(pth_join([dir, sub], os)))
      }
    }
    "Rel" => {
      let os = match pth_take_os_opt(args, 2, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let base = match pth_expect_string(args[0], fn_name, "basepath", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      let targ = match pth_expect_string(args[1], fn_name, "targpath", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      match pth_rel(base, targ, os) {
        Ok(rel) => Some(@eval.Value::String(rel))
        Err(msg) => Some(@eval.bottom_err(InvalidArg, "path.\{msg}"))
      }
    }
    "Match" => {
      let os = match pth_take_os_opt(args, 2, fn_name, budget) {
        Ok(o) => o
        Err(b) => return Some(b)
      }
      let pat = match pth_expect_string(args[0], fn_name, "pattern", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      let name = match pth_expect_string(args[1], fn_name, "name", budget) {
        Ok(s) => s
        Err(b) => return Some(b)
      }
      match pth_match(pat, name, os, budget) {
        Ok(m) => Some(@eval.Value::Bool(m))
        Err(err) => Some(Bottom([err]))
      }
    }
    _ => None
  }
}
