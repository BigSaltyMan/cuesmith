///|
fn re_resolve_scalar(
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let resolved = @eval.resolve_default(val, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) => Err(@eval.normalize_bottom_errors(errs))
    Constrained(inner, _) => Ok(inner)
    other => Ok(other)
  }
}

///|
fn re_expect_string(
  fn_label : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let resolved = match re_resolve_scalar(val, budget) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    String(s) => Ok(s)
    Top | StringKind(_, _) | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete string argument",
        ),
      ])
    _ =>
      Err([
        @eval.CueError::new(InvalidArg, "\{fn_label}: expected string argument"),
      ])
  }
}

///|
fn re_string_validator(
  pkg : String,
  name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  @eval.make_constrained(
    StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
    [Builtin(pkg, name, args)],
    budget,
  )
}

///|
fn ntr_expect_int(
  fn_label : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[BigInt, Array[@eval.CueError]] {
  let resolved = match re_resolve_scalar(val, budget) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match resolved {
    Int(n) => Ok(n)
    Top | Disjunction(_) =>
      Err([
        @eval.CueError::new(
          Incomplete,
          "\{fn_label}: incomplete integer argument",
        ),
      ])
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err([
            @eval.CueError::new(
              InvalidArg,
              "\{fn_label}: expected integer argument",
            ),
          ])
        Int | Number =>
          Err([
            @eval.CueError::new(
              Incomplete,
              "\{fn_label}: incomplete integer argument",
            ),
          ])
      }
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "\{fn_label}: expected integer argument",
        ),
      ])
  }
}

///|
fn ntr_bigint_to_i64_clamped(n : BigInt) -> Int64 {
  let max_i64 = 9223372036854775807N
  let min_i64 = -9223372036854775808N
  if n >= max_i64 {
    return 9223372036854775807L
  }
  if n <= min_i64 {
    return -9223372036854775808L
  }
  let s = n.to_string()
  let mut neg = false
  let mut start = 0
  if s.length() > 0 && s.code_unit_at(0).to_int() == 45 {
    neg = true
    start = 1
  }
  let mut acc = 0L
  for i in start..<s.length() {
    let d = (s.code_unit_at(i).to_int() - 48).to_int64()
    acc = acc * 10L - d
  }
  if neg {
    acc
  } else {
    -acc
  }
}

///|
fn re_slice_chars(chars : Array[Char], start : Int32, end : Int32) -> String {
  let buf = StringBuilder()
  for i in start..<end {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn re_scan_chars_with_budget(
  text : String,
  budget : @eval.EvalBudget,
) -> Result[Array[Char], Array[@eval.CueError]] {
  let chars : Array[Char] = []
  for ch in text {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    chars.push(ch)
  }
  Ok(chars)
}

///|
fn re_collect_all_submatches(
  pattern : String,
  text : String,
  max_matches : Int32,
  budget : @eval.EvalBudget,
) -> Result[
  (Array[Char], Array[String?], Array[Array[(Int32, Int32)?]]),
  Array[@eval.CueError],
] {
  let re = match @eval.compile_regex_with_budget(pattern, budget) {
    Ok(r) => r
    Err(e) => return Err([e])
  }
  let chars = match re_scan_chars_with_budget(text, budget) {
    Ok(cs) => cs
    Err(errs) => return Err(errs)
  }
  let matches = match
    re.find_all_submatch_indices_with_budget(text, max_matches, budget) {
    Ok(ms) => ms
    Err(e) => return Err([e])
  }
  Ok((chars, re.group_names(), matches))
}

///|
fn re_collect_matches(
  pattern : String,
  text : String,
  max_matches : Int32?,
  budget : @eval.EvalBudget,
) -> Result[Array[(Int32, Int32, String)], Array[@eval.CueError]] {
  let limit = max_matches.unwrap_or(-1)
  let (chars, _, matches) = match
    re_collect_all_submatches(pattern, text, limit, budget) {
    Ok(res) => res
    Err(errs) => return Err(errs)
  }
  let out : Array[(Int32, Int32, String)] = []
  for groups in matches {
    match groups[0] {
      Some((start_idx, end_idx)) =>
        out.push(
          (start_idx, end_idx, re_slice_chars(chars, start_idx, end_idx)),
        )
      None => ()
    }
  }
  Ok(out)
}

///|
fn re_is_expand_ident_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= 'A' && ch <= 'Z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '_'
}

///|
fn re_parse_ascii_group_index(name : String) -> Int32? {
  if name.is_empty() {
    return None
  }
  let mut acc : Int64 = 0L
  for ch in name {
    if ch < '0' || ch > '9' {
      return None
    }
    acc = acc * 10L + (ch.to_int() - '0'.to_int()).to_int64()
    if acc > 2147483647L {
      return None
    }
  }
  Some(acc.to_int())
}

///|
fn re_lookup_expand_group(
  chars : Array[Char],
  group_names : Array[String?],
  groups : Array[(Int32, Int32)?],
  name : String,
) -> String {
  let idx_opt : Int32? = match re_parse_ascii_group_index(name) {
    Some(idx) => Some(idx)
    None => {
      let mut found : Int32? = None
      for g in 1..<group_names.length() {
        match group_names[g] {
          Some(gname) if gname == name => {
            found = Some(g)
            break
          }
          _ => ()
        }
      }
      found
    }
  }
  match idx_opt {
    Some(idx) if idx >= 0 && idx < groups.length() =>
      match groups[idx] {
        Some((s, e)) => re_slice_chars(chars, s, e)
        None => ""
      }
    _ => ""
  }
}

///|
fn re_submatch_list(
  chars : Array[Char],
  groups : Array[(Int32, Int32)?],
  out_bytes : Ref[Int32],
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let elems : Array[@eval.Value] = []
  for slot in groups {
    let text = match slot {
      Some((s, e)) => re_slice_chars(chars, s, e)
      None => ""
    }
    out_bytes.val += enc_utf8_string_byte_len(text)
    match budget.check_output_bytes(out_bytes.val) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    elems.push(String(text))
  }
  Ok(List({ elems, tail: None, }))
}

///|
fn re_named_submatch_struct(
  chars : Array[Char],
  group_names : Array[String?],
  groups : Array[(Int32, Int32)?],
  out_bytes : Ref[Int32],
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let fields : Array[@eval.StructField] = []
  for g in 1..<group_names.length() {
    match group_names[g] {
      Some(name) => {
        let text = if g < groups.length() {
          match groups[g] {
            Some((s, e)) => re_slice_chars(chars, s, e)
            None => ""
          }
        } else {
          ""
        }
        out_bytes.val += enc_utf8_string_byte_len(name) +
          enc_utf8_string_byte_len(text)
        match budget.check_output_bytes(out_bytes.val) {
          Err(e) =>
            return Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        let field : @eval.StructField = {
          name,
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: String(text),
        }
        let mut replaced = false
        for i in 0..<fields.length() {
          if fields[i].name == name {
            fields[i] = field
            replaced = true
            break
          }
        }
        if !replaced {
          fields.push(field)
        }
      }
      None => ()
    }
  }
  Ok(@eval.Value::Struct(@eval.StructValue::normalized(fields, [], [], false)))
}

///|
fn re_expand_replacement(
  chars : Array[Char],
  group_names : Array[String?],
  groups : Array[(Int32, Int32)?],
  repl_chars : Array[Char],
  buf : StringBuilder,
  out_bytes : Ref[Int32],
  budget : @eval.EvalBudget,
) -> Result[Unit, Array[@eval.CueError]] {
  let len = repl_chars.length()
  let mut i = 0
  while i < len {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let ch = repl_chars[i]
    if ch != '$' {
      out_bytes.val += enc_utf8_char_byte_len(ch)
      match budget.check_output_bytes(out_bytes.val) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char(ch)
      i += 1
      continue
    }
    if i + 1 >= len {
      out_bytes.val += 1
      match budget.check_output_bytes(out_bytes.val) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char('$')
      i += 1
      continue
    }
    let next = repl_chars[i + 1]
    if next == '$' {
      out_bytes.val += 1
      match budget.check_output_bytes(out_bytes.val) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char('$')
      i += 2
      continue
    }
    if next == '{' {
      let mut j = i + 2
      let name_buf = StringBuilder()
      while j < len && repl_chars[j] != '}' {
        name_buf.write_char(repl_chars[j])
        j += 1
      }
      if j < len && repl_chars[j] == '}' {
        let sub = re_lookup_expand_group(
          chars,
          group_names,
          groups,
          name_buf.to_string(),
        )
        out_bytes.val += enc_utf8_string_byte_len(sub)
        match budget.check_output_bytes(out_bytes.val) {
          Err(e) =>
            return Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        buf.write_string(sub)
        i = j + 1
        continue
      }
      out_bytes.val += 1
      match budget.check_output_bytes(out_bytes.val) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char('$')
      i += 1
      continue
    }
    if re_is_expand_ident_char(next) {
      let mut j = i + 1
      let name_buf = StringBuilder()
      while j < len && re_is_expand_ident_char(repl_chars[j]) {
        name_buf.write_char(repl_chars[j])
        j += 1
      }
      let sub = re_lookup_expand_group(
        chars,
        group_names,
        groups,
        name_buf.to_string(),
      )
      out_bytes.val += enc_utf8_string_byte_len(sub)
      match budget.check_output_bytes(out_bytes.val) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_string(sub)
      i = j
      continue
    }
    out_bytes.val += 1
    match budget.check_output_bytes(out_bytes.val) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    buf.write_char('$')
    i += 1
  }
  Ok(())
}

///|
fn re_replace_all_expanded(
  pattern : String,
  text : String,
  repl : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let (chars, group_names, matches) = match
    re_collect_all_submatches(pattern, text, -1, budget) {
    Ok(res) => res
    Err(errs) => return Err(errs)
  }
  if matches.is_empty() {
    return Ok(text)
  }
  let repl_chars = match re_scan_chars_with_budget(repl, budget) {
    Ok(cs) => cs
    Err(errs) => return Err(errs)
  }
  let buf = StringBuilder()
  let out_bytes : Ref[Int32] = { val: 0, }
  let mut last = 0
  for groups in matches {
    match groups[0] {
      Some((start_idx, end_idx)) => {
        for i in last..<start_idx {
          let ch = chars[i]
          out_bytes.val += enc_utf8_char_byte_len(ch)
          match budget.check_output_bytes(out_bytes.val) {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
          buf.write_char(ch)
        }
        match
          re_expand_replacement(
            chars, group_names, groups, repl_chars, buf, out_bytes, budget,
          ) {
          Ok(_) => ()
          Err(errs) => return Err(errs)
        }
        last = end_idx
      }
      None => ()
    }
  }
  for i in last..<chars.length() {
    let ch = chars[i]
    out_bytes.val += enc_utf8_char_byte_len(ch)
    match budget.check_output_bytes(out_bytes.val) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    buf.write_char(ch)
  }
  Ok(buf.to_string())
}

///|
fn re_quote_meta(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let buf = StringBuilder()
  let mut out_bytes = 0
  for ch in s {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let needs_escape = match ch {
      '\\'
      | '.'
      | '+'
      | '*'
      | '?'
      | '('
      | ')'
      | '|'
      | '['
      | ']'
      | '{'
      | '}'
      | '^'
      | '$' => true
      _ => false
    }
    let add_bytes = if needs_escape {
      1 + enc_utf8_char_byte_len(ch)
    } else {
      enc_utf8_char_byte_len(ch)
    }
    out_bytes += add_bytes
    match budget.check_output_bytes(out_bytes) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    if needs_escape {
      buf.write_char('\\')
    }
    buf.write_char(ch)
  }
  Ok(buf.to_string())
}

///|
fn re_replace_all_literal(
  pattern : String,
  text : String,
  repl : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let matches = match re_collect_matches(pattern, text, None, budget) {
    Ok(m) => m
    Err(errs) => return Err(errs)
  }
  if matches.is_empty() {
    return Ok(text)
  }
  let chars = text.to_array()
  let repl_bytes = enc_utf8_string_byte_len(repl)
  let buf = StringBuilder()
  let mut out_bytes = 0
  let mut last = 0
  for item in matches {
    let (start_idx, end_idx, _) = item
    for i in last..<start_idx {
      let ch = chars[i]
      out_bytes += enc_utf8_char_byte_len(ch)
      match budget.check_output_bytes(out_bytes) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char(ch)
    }
    out_bytes += repl_bytes
    match budget.check_output_bytes(out_bytes) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    buf.write_string(repl)
    last = end_idx
  }
  for i in last..<chars.length() {
    let ch = chars[i]
    out_bytes += enc_utf8_char_byte_len(ch)
    match budget.check_output_bytes(out_bytes) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    buf.write_char(ch)
  }
  Ok(buf.to_string())
}

///|
fn re_eval_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match fn_name {
    "Match" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.Match expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.Match", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match re_expect_string("regexp.Match", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @eval.regex_match_with_budget(pat, text, budget) {
        Ok(matched) => Some(Bool(matched))
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    "Find" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.Find expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.Find", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match re_expect_string("regexp.Find", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @eval.regex_find_with_budget(pat, text, budget) {
        Ok(Some(m)) => Some(String(m))
        Ok(None) => Some(@eval.bottom_err(ValueConflict, "no match"))
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    "FindAll" => {
      if args.length() != 3 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.FindAll expects 3 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.FindAll", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match re_expect_string("regexp.FindAll", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let n = match ntr_expect_int("regexp.FindAll", args[2], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let limit : Int32? = if n < 0N {
        None
      } else if n > 2147483647N {
        Some(2147483647)
      } else {
        Some(ntr_bigint_to_i64_clamped(n).to_int())
      }
      match re_collect_matches(pat, text, limit, budget) {
        Err(errs) => Some(Bottom(errs))
        Ok(matches) =>
          if matches.is_empty() {
            Some(@eval.bottom_err(ValueConflict, "no match"))
          } else {
            let elems : Array[@eval.Value] = []
            let mut out_bytes = 0
            for item in matches {
              let (_, _, m) = item
              out_bytes += enc_utf8_string_byte_len(m)
              match budget.check_output_bytes(out_bytes) {
                Err(e) =>
                  return Some(@eval.bottom_err(ResourceLimit, e.message()))
                Ok(_) => ()
              }
              elems.push(String(m))
            }
            Some(List({ elems, tail: None, }))
          }
      }
    }
    "ReplaceAllLiteral" => {
      if args.length() != 3 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.ReplaceAllLiteral expects 3 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match
        re_expect_string("regexp.ReplaceAllLiteral", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match
        re_expect_string("regexp.ReplaceAllLiteral", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let repl = match
        re_expect_string("regexp.ReplaceAllLiteral", args[2], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match re_replace_all_literal(pat, text, repl, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "FindSubmatch" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.FindSubmatch expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.FindSubmatch", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match
        re_expect_string("regexp.FindSubmatch", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let re = match @eval.compile_regex_with_budget(pat, budget) {
        Ok(r) => r
        Err(cue_err) => return Some(Bottom([cue_err]))
      }
      let chars = match re_scan_chars_with_budget(text, budget) {
        Ok(cs) => cs
        Err(errs) => return Some(Bottom(errs))
      }
      match re.find_submatch_indices_with_budget(text, budget) {
        Ok(None) => Some(@eval.bottom_err(ValueConflict, "no match"))
        Ok(Some(groups)) => {
          let out_bytes : Ref[Int32] = { val: 0, }
          match re_submatch_list(chars, groups, out_bytes, budget) {
            Ok(v) => Some(v)
            Err(errs) => Some(Bottom(errs))
          }
        }
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    "FindAllSubmatch" => {
      if args.length() != 3 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.FindAllSubmatch expects 3 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match
        re_expect_string("regexp.FindAllSubmatch", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match
        re_expect_string("regexp.FindAllSubmatch", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let n = match ntr_expect_int("regexp.FindAllSubmatch", args[2], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let limit : Int32 = if n < 0N {
        -1
      } else if n > 2147483647N {
        2147483647
      } else {
        ntr_bigint_to_i64_clamped(n).to_int()
      }
      match re_collect_all_submatches(pat, text, limit, budget) {
        Err(errs) => Some(Bottom(errs))
        Ok((chars, _, matches)) =>
          if matches.is_empty() {
            Some(@eval.bottom_err(ValueConflict, "no match"))
          } else {
            let elems : Array[@eval.Value] = []
            let out_bytes : Ref[Int32] = { val: 0, }
            for groups in matches {
              match re_submatch_list(chars, groups, out_bytes, budget) {
                Ok(v) => elems.push(v)
                Err(errs) => return Some(Bottom(errs))
              }
            }
            Some(List({ elems, tail: None, }))
          }
      }
    }
    "FindNamedSubmatch" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.FindNamedSubmatch expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match
        re_expect_string("regexp.FindNamedSubmatch", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match
        re_expect_string("regexp.FindNamedSubmatch", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let re = match @eval.compile_regex_with_budget(pat, budget) {
        Ok(r) => r
        Err(cue_err) => return Some(Bottom([cue_err]))
      }
      let chars = match re_scan_chars_with_budget(text, budget) {
        Ok(cs) => cs
        Err(errs) => return Some(Bottom(errs))
      }
      match re.find_submatch_indices_with_budget(text, budget) {
        Ok(None) => Some(@eval.bottom_err(ValueConflict, "no match"))
        Ok(Some(groups)) => {
          let out_bytes : Ref[Int32] = { val: 0, }
          match
            re_named_submatch_struct(
              chars,
              re.group_names(),
              groups,
              out_bytes,
              budget,
            ) {
            Ok(v) => Some(v)
            Err(errs) => Some(Bottom(errs))
          }
        }
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    "FindAllNamedSubmatch" => {
      if args.length() != 3 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.FindAllNamedSubmatch expects 3 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match
        re_expect_string("regexp.FindAllNamedSubmatch", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match
        re_expect_string("regexp.FindAllNamedSubmatch", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let n = match
        ntr_expect_int("regexp.FindAllNamedSubmatch", args[2], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let limit : Int32 = if n < 0N {
        -1
      } else if n > 2147483647N {
        2147483647
      } else {
        ntr_bigint_to_i64_clamped(n).to_int()
      }
      match re_collect_all_submatches(pat, text, limit, budget) {
        Err(errs) => Some(Bottom(errs))
        Ok((chars, group_names, matches)) =>
          if matches.is_empty() {
            Some(@eval.bottom_err(ValueConflict, "no match"))
          } else {
            let elems : Array[@eval.Value] = []
            let out_bytes : Ref[Int32] = { val: 0, }
            for groups in matches {
              match
                re_named_submatch_struct(
                  chars, group_names, groups, out_bytes, budget,
                ) {
                Ok(v) => elems.push(v)
                Err(errs) => return Some(Bottom(errs))
              }
            }
            Some(List({ elems, tail: None, }))
          }
      }
    }
    "ReplaceAll" => {
      if args.length() != 3 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.ReplaceAll expects 3 arguments, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.ReplaceAll", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let text = match re_expect_string("regexp.ReplaceAll", args[1], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      let repl = match re_expect_string("regexp.ReplaceAll", args[2], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match re_replace_all_expanded(pat, text, repl, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "QuoteMeta" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.QuoteMeta expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("regexp.QuoteMeta", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match re_quote_meta(s, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Valid" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "regexp.Valid expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let pat = match re_expect_string("regexp.Valid", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match @eval.compile_regex_with_budget(pat, budget) {
        Ok(_) => Some(Bool(true))
        Err(cue_err) => Some(Bottom([cue_err]))
      }
    }
    _ => None
  }
}

///|
fn re_eval_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match member_name {
    "Valid" => Some(re_string_validator("regexp", "Valid", [], budget))
    _ => None
  }
}

///|
fn re_validate(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  if fn_name != "Valid" || !args.is_empty() {
    return Unknown
  }
  let resolved = match re_resolve_scalar(candidate, budget) {
    Ok(v) => v
    Err(errs) => return Fail(errs)
  }
  match resolved {
    String(pat) =>
      match @eval.compile_regex_with_budget(pat, budget) {
        Ok(_) => Pass
        Err(cue_err) => Fail([cue_err])
      }
    Top | StringKind(_, _) | Disjunction(_) => Pending
    _ =>
      Fail([
        @eval.CueError::new(
          TypeConflict,
          "regexp.Valid expects a string candidate",
        ),
      ])
  }
}

///|
fn net_is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn net_is_ascii_hex(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'f') ||
  (ch >= 'A' && ch <= 'F')
}

///|
fn net_is_ascii_letter(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn net_split_char(s : String, sep : Char) -> Array[String] {
  let parts : Array[String] = []
  let buf = StringBuilder()
  for ch in s {
    if ch == sep {
      parts.push(buf.to_string())
      buf.reset()
    } else {
      buf.write_char(ch)
    }
  }
  parts.push(buf.to_string())
  parts
}

///|
fn net_parse_uint_no_leading_zero(s : String, max_val : Int32) -> Int32? {
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 || (len > 1 && chars[0] == '0') {
    return None
  }
  let mut acc = 0
  for ch in chars {
    if !net_is_ascii_digit(ch) {
      return None
    }
    acc = acc * 10 + (ch.to_int() - 48)
    if acc > max_val {
      return None
    }
  }
  Some(acc)
}

///|
fn net_is_ipv4(s : String) -> Bool {
  let parts = net_split_char(s, '.')
  if parts.length() != 4 {
    return false
  }
  for part in parts {
    if net_parse_uint_no_leading_zero(part, 255) is None {
      return false
    }
  }
  true
}

///|
fn net_parse_ipv6_groups(part : String, allow_ipv4_tail : Bool) -> Int32? {
  if part.is_empty() {
    return Some(0)
  }
  if part.has_prefix(":") || part.has_suffix(":") {
    return None
  }
  let pieces = net_split_char(part, ':')
  let mut groups = 0
  let last_idx = pieces.length() - 1
  for i, piece in pieces {
    if i == last_idx && allow_ipv4_tail && piece.contains(".") {
      if !net_is_ipv4(piece) {
        return None
      }
      groups += 2
    } else {
      let chars = piece.to_array()
      if chars.is_empty() || chars.length() > 4 {
        return None
      }
      for ch in chars {
        if !net_is_ascii_hex(ch) {
          return None
        }
      }
      groups += 1
    }
  }
  Some(groups)
}

///|
fn net_is_ipv6_addr(s : String) -> Bool {
  let chars = s.to_array()
  let len = chars.length()
  if len < 2 {
    return false
  }
  let mut dcolon_idx = -1
  for i in 0..<len {
    let ch = chars[i]
    if !net_is_ascii_hex(ch) && ch != ':' && ch != '.' {
      return false
    }
    if ch == ':' && i + 1 < len && chars[i + 1] == ':' {
      if dcolon_idx >= 0 {
        return false
      }
      dcolon_idx = i
    }
  }
  if dcolon_idx < 0 {
    match net_parse_ipv6_groups(s, true) {
      Some(8) => true
      _ => false
    }
  } else {
    let left_buf = StringBuilder()
    for i in 0..<dcolon_idx {
      left_buf.write_char(chars[i])
    }
    let right_buf = StringBuilder()
    for i in (dcolon_idx + 2)..<len {
      right_buf.write_char(chars[i])
    }
    let left = left_buf.to_string()
    let right = right_buf.to_string()
    match
      (net_parse_ipv6_groups(left, false), net_parse_ipv6_groups(right, true)) {
      (Some(lc), Some(rc)) => lc + rc <= 7
      _ => false
    }
  }
}

///|
fn net_is_ipv6_zone(zone : String) -> Bool {
  let chars = zone.to_array()
  if chars.is_empty() {
    return false
  }
  for ch in chars {
    let code = ch.to_int()
    if code <= 0x20 || code == 0x7F || ch == '%' || ch.is_whitespace() {
      return false
    }
  }
  true
}

///|
fn net_is_ipcidr(s : String) -> Bool {
  let parts = net_split_char(s, '/')
  if parts.length() != 2 {
    return false
  }
  let ip = parts[0]
  let prefix = parts[1]
  if net_is_ipv4(ip) {
    net_parse_uint_no_leading_zero(prefix, 32) is Some(_)
  } else if net_is_ipv6_addr(ip) {
    net_parse_uint_no_leading_zero(prefix, 128) is Some(_)
  } else {
    false
  }
}

///|
fn net_is_fqdn(s : String) -> Bool {
  let chars = s.to_array()
  let mut end = chars.length()
  if end == 0 {
    return false
  }
  let has_trailing_dot = chars[end - 1] == '.'
  if has_trailing_dot {
    end -= 1
  }
  if end < 1 || end > 253 {
    return false
  }
  let buf = StringBuilder()
  for i in 0..<end {
    buf.write_char(chars[i])
  }
  let labels = net_split_char(buf.to_string(), '.')
  if !has_trailing_dot && labels.length() < 2 {
    return false
  }
  for idx, label in labels {
    let lchars = label.to_array()
    let llen = lchars.length()
    if llen < 1 || llen > 63 {
      return false
    }
    if lchars[0] == '-' || lchars[llen - 1] == '-' {
      return false
    }
    let mut has_letter = false
    for ch in lchars {
      if net_is_ascii_letter(ch) {
        has_letter = true
      } else if !net_is_ascii_digit(ch) && ch != '-' {
        return false
      }
    }
    if idx == labels.length() - 1 {
      if !has_letter {
        return false
      }
    }
  }
  true
}

///|
fn net_parse_ipv4_bytes(s : String) -> Array[Int32]? {
  let parts = net_split_char(s, '.')
  if parts.length() != 4 {
    return None
  }
  let out : Array[Int32] = []
  for part in parts {
    match net_parse_uint_no_leading_zero(part, 255) {
      Some(b) => out.push(b)
      None => return None
    }
  }
  Some(out)
}

///|
fn net_parse_hex_u16(s : String) -> Int32? {
  let chars = s.to_array()
  if chars.is_empty() || chars.length() > 4 {
    return None
  }
  let mut acc = 0
  for ch in chars {
    let d = if ch >= '0' && ch <= '9' {
      ch.to_int() - 48
    } else if ch >= 'a' && ch <= 'f' {
      ch.to_int() - 87
    } else if ch >= 'A' && ch <= 'F' {
      ch.to_int() - 55
    } else {
      return None
    }
    acc = (acc << 4) | d
  }
  Some(acc)
}

///|
fn net_parse_ipv6_words(part : String, allow_ipv4_tail : Bool) -> Array[Int32]? {
  if part.is_empty() {
    return Some([])
  }
  if part.has_prefix(":") || part.has_suffix(":") {
    return None
  }
  let pieces = net_split_char(part, ':')
  let words : Array[Int32] = []
  let last_idx = pieces.length() - 1
  for i, piece in pieces {
    if i == last_idx && allow_ipv4_tail && piece.contains(".") {
      match net_parse_ipv4_bytes(piece) {
        Some(v4) => {
          words.push((v4[0] << 8) | v4[1])
          words.push((v4[2] << 8) | v4[3])
        }
        None => return None
      }
    } else {
      match net_parse_hex_u16(piece) {
        Some(w) => words.push(w)
        None => return None
      }
    }
  }
  Some(words)
}

///|
fn net_parse_ipv6_bytes(s : String) -> Array[Int32]? {
  let chars = s.to_array()
  let len = chars.length()
  let mut pct_idx = -1
  for i in 0..<len {
    if chars[i] == '%' {
      pct_idx = i
      break
    }
  }
  let addr = if pct_idx < 0 {
    s
  } else {
    let addr_buf = StringBuilder()
    for i in 0..<pct_idx {
      addr_buf.write_char(chars[i])
    }
    let zone_buf = StringBuilder()
    for i in (pct_idx + 1)..<len {
      zone_buf.write_char(chars[i])
    }
    if !net_is_ipv6_zone(zone_buf.to_string()) {
      return None
    }
    addr_buf.to_string()
  }
  let achars = addr.to_array()
  let alen = achars.length()
  if alen < 2 {
    return None
  }
  let mut dcolon_idx = -1
  for i in 0..<alen {
    let ch = achars[i]
    if !net_is_ascii_hex(ch) && ch != ':' && ch != '.' {
      return None
    }
    if ch == ':' && i + 1 < alen && achars[i + 1] == ':' {
      if dcolon_idx >= 0 {
        return None
      }
      dcolon_idx = i
    }
  }
  let words : Array[Int32] = []
  if dcolon_idx < 0 {
    match net_parse_ipv6_words(addr, true) {
      Some(ws) if ws.length() == 8 =>
        for w in ws {
          words.push(w)
        }
      _ => return None
    }
  } else {
    let left_buf = StringBuilder()
    for i in 0..<dcolon_idx {
      left_buf.write_char(achars[i])
    }
    let right_buf = StringBuilder()
    for i in (dcolon_idx + 2)..<alen {
      right_buf.write_char(achars[i])
    }
    let left = match net_parse_ipv6_words(left_buf.to_string(), false) {
      Some(ws) => ws
      None => return None
    }
    let right = match net_parse_ipv6_words(right_buf.to_string(), true) {
      Some(ws) => ws
      None => return None
    }
    let total = left.length() + right.length()
    if total > 7 {
      return None
    }
    for w in left {
      words.push(w)
    }
    for _ in 0..<(8 - total) {
      words.push(0)
    }
    for w in right {
      words.push(w)
    }
  }
  let out : Array[Int32] = []
  for w in words {
    out.push((w >> 8) & 0xFF)
    out.push(w & 0xFF)
  }
  Some(out)
}

///|
fn net_parse_ip_bytes(s : String) -> Array[Int32]? {
  match net_parse_ipv4_bytes(s) {
    Some(v4) => Some(v4)
    None => net_parse_ipv6_bytes(s)
  }
}

///|
fn net_is_4in6(b : Array[Int32]) -> Bool {
  if b.length() != 16 {
    return false
  }
  for i in 0..<10 {
    if b[i] != 0 {
      return false
    }
  }
  b[10] == 255 && b[11] == 255
}

///|
fn net_write_hex_u16(buf : StringBuilder, w : Int32) -> Unit {
  let digits = "0123456789abcdef"
  if w == 0 {
    buf.write_char('0')
    return
  }
  let mut started = false
  for shift in [12, 8, 4, 0] {
    let nib = (w >> shift) & 0xF
    if nib != 0 || started {
      buf.write_char(Int32::unsafe_to_char(digits.code_unit_at(nib).to_int()))
      started = true
    }
  }
}

///|
fn net_ip_to_string(b : Array[Int32]) -> String {
  if b.length() == 4 {
    return "\{b[0]}.\{b[1]}.\{b[2]}.\{b[3]}"
  }
  if net_is_4in6(b) {
    return "::ffff:\{b[12]}.\{b[13]}.\{b[14]}.\{b[15]}"
  }
  let words : Array[Int32] = []
  for i in 0..<8 {
    words.push((b[i * 2] << 8) | b[i * 2 + 1])
  }
  let mut best_start = -1
  let mut best_len = 0
  let mut i = 0
  while i < 8 {
    if words[i] == 0 {
      let start = i
      while i < 8 && words[i] == 0 {
        i += 1
      }
      let run_len = i - start
      if run_len >= 2 && run_len > best_len {
        best_start = start
        best_len = run_len
      }
    } else {
      i += 1
    }
  }
  let buf = StringBuilder()
  let mut idx = 0
  while idx < 8 {
    if idx == best_start {
      buf.write_string("::")
      idx += best_len
      if idx >= 8 {
        break
      }
    } else {
      if idx > 0 && idx != best_start + best_len {
        buf.write_char(':')
      }
      net_write_hex_u16(buf, words[idx])
      idx += 1
    }
  }
  buf.to_string()
}

///|
fn net_bytes_to_list_value(b : Array[Int32]) -> @eval.Value {
  let elems : Array[@eval.Value] = []
  for byte_val in b {
    elems.push(Int(BigInt::from_int(byte_val)))
  }
  List({ elems, tail: None, })
}

///|
fn net_ip_v4_unspecified(b : Array[Int32], off : Int32) -> Bool {
  b[off] == 0 && b[off + 1] == 0 && b[off + 2] == 0 && b[off + 3] == 0
}

///|
fn net_ip_v4_loopback(b : Array[Int32], off : Int32) -> Bool {
  b[off] == 127
}

///|
fn net_ip_v4_multicast(b : Array[Int32], off : Int32) -> Bool {
  (b[off] & 0xF0) == 0xE0
}

///|
fn net_ip_v4_link_local_multicast(b : Array[Int32], off : Int32) -> Bool {
  b[off] == 224 && b[off + 1] == 0 && b[off + 2] == 0
}

///|
fn net_ip_v4_link_local_unicast(b : Array[Int32], off : Int32) -> Bool {
  b[off] == 169 && b[off + 1] == 254
}

///|
fn net_ip_v4_broadcast(b : Array[Int32], off : Int32) -> Bool {
  b[off] == 255 && b[off + 1] == 255 && b[off + 2] == 255 && b[off + 3] == 255
}

///|
fn net_ip_matches_predicate(pred_name : String, b : Array[Int32]) -> Bool {
  if pred_name == "UnspecifiedIP" {
    for v in b {
      if v != 0 {
        return false
      }
    }
    return true
  }
  let is_v4 = b.length() == 4
  let is_mapped = net_is_4in6(b)
  if is_v4 || is_mapped {
    let off = if is_v4 { 0 } else { 12 }
    return match pred_name {
      "LoopbackIP" => net_ip_v4_loopback(b, off)
      "MulticastIP" => net_ip_v4_multicast(b, off)
      "InterfaceLocalMulticastIP" => false
      "LinkLocalMulticastIP" => net_ip_v4_link_local_multicast(b, off)
      "LinkLocalUnicastIP" => net_ip_v4_link_local_unicast(b, off)
      "GlobalUnicastIP" =>
        !net_ip_v4_broadcast(b, off) &&
        !net_ip_v4_unspecified(b, off) &&
        !net_ip_v4_loopback(b, off) &&
        !net_ip_v4_multicast(b, off) &&
        !net_ip_v4_link_local_unicast(b, off)
      _ => false
    }
  }
  let mut all_zero_prefix = true
  for i in 0..<15 {
    if b[i] != 0 {
      all_zero_prefix = false
      break
    }
  }
  let is_v6_unspec = all_zero_prefix && b[15] == 0
  let is_v6_loopback = all_zero_prefix && b[15] == 1
  let is_v6_mcast = b[0] == 0xFF
  let is_v6_ll_unicast = b[0] == 0xFE && (b[1] & 0xC0) == 0x80
  match pred_name {
    "LoopbackIP" => is_v6_loopback
    "MulticastIP" => is_v6_mcast
    "InterfaceLocalMulticastIP" => is_v6_mcast && (b[1] & 0x0F) == 0x01
    "LinkLocalMulticastIP" => is_v6_mcast && (b[1] & 0x0F) == 0x02
    "LinkLocalUnicastIP" => is_v6_ll_unicast
    "GlobalUnicastIP" =>
      !is_v6_unspec && !is_v6_loopback && !is_v6_mcast && !is_v6_ll_unicast
    _ => false
  }
}

///|
priv enum NetCheckOutcome {
  NetValid
  NetInvalid(String)
  NetWrongType(String)
  NetIncomplete(String)
  NetErrors(Array[@eval.CueError])
}

///|
priv enum NetExtractIpResult {
  IpBytes(Array[Int32], String)
  IpInvalidBytes
  IpOutcome(NetCheckOutcome)
}

///|
fn net_extract_ip_bytes(
  fn_name : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> NetExtractIpResult {
  let resolved = match re_resolve_scalar(val, budget) {
    Ok(v) => v
    Err(errs) => return IpOutcome(NetErrors(errs))
  }
  match resolved {
    String(s) =>
      match net_parse_ip_bytes(s) {
        Some(b) => IpBytes(b, "\"\{s}\"")
        None => IpInvalidBytes
      }
    Bytes(bs) =>
      match enc_decode_utf8(bs) {
        Ok(s) =>
          match net_parse_ip_bytes(s) {
            Some(b) => IpBytes(b, "\"\{s}\"")
            None => IpInvalidBytes
          }
        Err(msg) => IpOutcome(NetInvalid("invalid UTF-8 in \{fn_name}: \{msg}"))
      }
    List(l) => {
      if l.tail is Some(_) {
        return IpOutcome(
          NetIncomplete("open list is incomplete for \{fn_name}"),
        )
      }
      let bytes : Array[Int32] = []
      let mut all_valid = true
      for elem in l.elems {
        let relem = match re_resolve_scalar(elem, budget) {
          Ok(v) => v
          Err(errs) => return IpOutcome(NetErrors(errs))
        }
        match relem {
          Int(v) =>
            if v < 0N || v > 255N {
              all_valid = false
            } else {
              bytes.push(ntr_bigint_to_i64_clamped(v).to_int())
            }
          Top | NumKind(_) | Disjunction(_) =>
            return IpOutcome(
              NetIncomplete("non-concrete element in IP octet list"),
            )
          _ =>
            return IpOutcome(
              NetWrongType("IP octet list elements must be integers"),
            )
        }
      }
      if all_valid && (bytes.length() == 4 || bytes.length() == 16) {
        IpBytes(bytes, @codec.format_value(resolved))
      } else {
        IpInvalidBytes
      }
    }
    Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
      IpOutcome(NetIncomplete("incomplete value for net.\{fn_name}"))
    _ =>
      IpOutcome(
        NetWrongType("net.\{fn_name} expects string, bytes, or list of ints"),
      )
  }
}

///|
fn net_check_ip_candidate(
  fn_name : String,
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> NetCheckOutcome {
  match fn_name {
    "IP" | "IPv4" | "IPv6" => {
      let allow_v4 = fn_name == "IP" || fn_name == "IPv4"
      let allow_v6 = fn_name == "IP" || fn_name == "IPv6"
      match net_extract_ip_bytes(fn_name, val, budget) {
        IpOutcome(outcome) => outcome
        IpInvalidBytes => NetInvalid("invalid \{fn_name} address")
        IpBytes(b, label) =>
          if (allow_v4 && b.length() == 4) || (allow_v6 && b.length() == 16) {
            NetValid
          } else {
            NetInvalid("invalid \{fn_name} address \{label}")
          }
      }
    }
    "LoopbackIP"
    | "MulticastIP"
    | "InterfaceLocalMulticastIP"
    | "LinkLocalMulticastIP"
    | "LinkLocalUnicastIP"
    | "GlobalUnicastIP"
    | "UnspecifiedIP" =>
      match net_extract_ip_bytes(fn_name, val, budget) {
        IpOutcome(outcome) => outcome
        IpInvalidBytes => NetInvalid("invalid IP for net.\{fn_name}")
        IpBytes(b, label) =>
          if net_ip_matches_predicate(fn_name, b) {
            NetValid
          } else {
            NetInvalid("value \{label} does not satisfy net.\{fn_name}")
          }
      }
    "IPCIDR" => {
      let resolved = match re_resolve_scalar(val, budget) {
        Ok(v) => v
        Err(errs) => return NetErrors(errs)
      }
      match resolved {
        String(s) =>
          if net_is_ipcidr(s) {
            NetValid
          } else {
            NetInvalid("invalid CIDR address \"\{s}\"")
          }
        Bytes(bs) =>
          match enc_decode_utf8(bs) {
            Ok(s) =>
              if net_is_ipcidr(s) {
                NetValid
              } else {
                NetInvalid("invalid CIDR address \"\{s}\"")
              }
            Err(msg) => NetInvalid("invalid UTF-8 in IPCIDR: \{msg}")
          }
        Top | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
          NetIncomplete("incomplete value for net.IPCIDR")
        _ => NetWrongType("net.IPCIDR expects string or bytes")
      }
    }
    "FQDN" => {
      let resolved = match re_resolve_scalar(val, budget) {
        Ok(v) => v
        Err(errs) => return NetErrors(errs)
      }
      match resolved {
        String(s) =>
          if net_is_fqdn(s) {
            NetValid
          } else {
            NetInvalid("invalid FQDN \"\{s}\"")
          }
        Top | StringKind(_, _) | Disjunction(_) =>
          NetIncomplete("incomplete value for net.FQDN")
        _ => NetWrongType("net.FQDN expects string")
      }
    }
    "URL" | "AbsURL" => {
      let resolved = match re_resolve_scalar(val, budget) {
        Ok(v) => v
        Err(errs) => return NetErrors(errs)
      }
      match resolved {
        String(s) =>
          match net_validate_url(s, fn_name == "AbsURL", budget) {
            Ok(_) => NetValid
            Err([err]) =>
              if err.kind == ResourceLimit {
                NetErrors([err])
              } else {
                NetInvalid(err.message)
              }
            Err(errs) => NetErrors(errs)
          }
        Top | StringKind(_, _) | Disjunction(_) =>
          NetIncomplete("incomplete value for net.\{fn_name}")
        _ => NetWrongType("net.\{fn_name} expects string")
      }
    }
    _ => NetWrongType("unknown net validator \{fn_name}")
  }
}

// Third-Party Implementation Notice (`SPDX-License-Identifier: BSD-3-Clause`):
// `net_split_host_port` below is adapted from the Go standard library
// `src/net/ipsock.go` (`SplitHostPort`, Go 1.23.4; Copyright 2009 The Go
// Authors, licensed under the BSD 3-Clause License; see `NOTICE` and
// `LICENSES/Go-BSD-3-Clause.txt`).

///|
fn net_split_host_port(
  hostport : String,
  budget : @eval.EvalBudget,
) -> Result[(String, String), Array[@eval.CueError]] {
  let chars = match tm_scan_chars_with_budget(hostport, budget) {
    Ok(cs) => cs
    Err(e) => return Err([e])
  }
  let len = chars.length()
  let mut colon_idx = -1
  let mut i = len - 1
  while i >= 0 {
    if chars[i] == ':' {
      colon_idx = i
      break
    }
    i -= 1
  }
  if colon_idx < 0 {
    return Err([
      @eval.CueError::new(
        InvalidArg,
        "address \{hostport}: missing port in address",
      ),
    ])
  }
  let mut j = 0
  let mut k = 0
  let host : String = if len > 0 && chars[0] == '[' {
    let mut end = -1
    for idx in 1..<len {
      if chars[idx] == ']' {
        end = idx
        break
      }
    }
    if end < 0 {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "address \{hostport}: missing ']' in address",
        ),
      ])
    }
    if end + 1 == len {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "address \{hostport}: missing port in address",
        ),
      ])
    }
    if end + 1 != colon_idx {
      let msg = if chars[end + 1] == ':' {
        "address \{hostport}: too many colons in address"
      } else {
        "address \{hostport}: missing port in address"
      }
      return Err([@eval.CueError::new(InvalidArg, msg)])
    }
    j = 1
    k = end + 1
    re_slice_chars(chars, 1, end)
  } else {
    let h = re_slice_chars(chars, 0, colon_idx)
    if h.contains(":") {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "address \{hostport}: too many colons in address",
        ),
      ])
    }
    h
  }
  for idx in j..<colon_idx {
    if chars[idx] == '[' {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "address \{hostport}: unexpected '[' in address",
        ),
      ])
    }
    if idx != k - 1 && chars[idx] == ']' {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "address \{hostport}: unexpected ']' in address",
        ),
      ])
    }
  }
  for idx in (colon_idx + 1)..<len {
    if chars[idx] == '[' {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "address \{hostport}: unexpected '[' in address",
        ),
      ])
    }
    if chars[idx] == ']' {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "address \{hostport}: unexpected ']' in address",
        ),
      ])
    }
  }
  let port = re_slice_chars(chars, colon_idx + 1, len)
  Ok((host, port))
}

// Third-Party Implementation Notice (`SPDX-License-Identifier: BSD-3-Clause`):
// `net_should_escape_url` below is adapted from the Go standard library
// `src/net/url/url.go` (`shouldEscape`, Go 1.23.4; Copyright 2009 The Go
// Authors, licensed under the BSD 3-Clause License; see `NOTICE` and
// `LICENSES/Go-BSD-3-Clause.txt`).

///|
fn net_should_escape_url(b : Int32, is_query : Bool) -> Bool {
  if (b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57) {
    return false
  }
  if b == 45 || b == 95 || b == 46 || b == 126 {
    return false
  }
  if b == 36 ||
    b == 38 ||
    b == 43 ||
    b == 44 ||
    b == 47 ||
    b == 58 ||
    b == 59 ||
    b == 61 ||
    b == 63 ||
    b == 64 {
    if is_query {
      return true
    }
    return b == 47 || b == 59 || b == 44 || b == 63
  }
  true
}

///|
fn net_url_escape(
  s : String,
  is_query : Bool,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let bytes = enc_string_to_utf8_bytes(s)
  let hex = "0123456789ABCDEF"
  let buf = StringBuilder()
  let mut out_bytes = 0
  for byte_v in bytes {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let b = byte_v.to_int()
    if is_query && b == 32 {
      out_bytes += 1
      match budget.check_output_bytes(out_bytes) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char('+')
    } else if net_should_escape_url(b, is_query) {
      out_bytes += 3
      match budget.check_output_bytes(out_bytes) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char('%')
      buf.write_char(
        Int32::unsafe_to_char(hex.code_unit_at((b >> 4) & 0xF).to_int()),
      )
      buf.write_char(Int32::unsafe_to_char(hex.code_unit_at(b & 0xF).to_int()))
    } else {
      out_bytes += 1
      match budget.check_output_bytes(out_bytes) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      buf.write_char(Int32::unsafe_to_char(b))
    }
  }
  Ok(buf.to_string())
}

///|
fn net_hex_val(b : Int32) -> Int32? {
  if b >= 48 && b <= 57 {
    Some(b - 48)
  } else if b >= 97 && b <= 102 {
    Some(b - 87)
  } else if b >= 65 && b <= 70 {
    Some(b - 55)
  } else {
    None
  }
}

///|
fn net_decode_utf8_lossy(raw : Array[Byte]) -> String {
  let len = raw.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < len {
    let b0 = raw[i].to_int()
    if b0 <= 0x7F {
      buf.write_char(Int32::unsafe_to_char(b0))
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF && i + 1 < len {
      let b1 = raw[i + 1].to_int()
      if (b1 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
        buf.write_char(Int32::unsafe_to_char(cp))
        i += 2
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else if b0 >= 0xE0 && b0 <= 0xEF && i + 2 < len {
      let b1 = raw[i + 1].to_int()
      let b2 = raw[i + 2].to_int()
      if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
        if cp >= 0x800 && !(cp >= 0xD800 && cp <= 0xDFFF) {
          buf.write_char(Int32::unsafe_to_char(cp))
          i += 3
        } else {
          buf.write_char('\u{FFFD}')
          i += 1
        }
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else if b0 >= 0xF0 && b0 <= 0xF4 && i + 3 < len {
      let b1 = raw[i + 1].to_int()
      let b2 = raw[i + 2].to_int()
      let b3 = raw[i + 3].to_int()
      if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 {
        let cp = ((b0 & 0x07) << 18) |
          ((b1 & 0x3F) << 12) |
          ((b2 & 0x3F) << 6) |
          (b3 & 0x3F)
        if cp >= 0x10000 && cp <= 0x10FFFF {
          buf.write_char(Int32::unsafe_to_char(cp))
          i += 4
        } else {
          buf.write_char('\u{FFFD}')
          i += 1
        }
      } else {
        buf.write_char('\u{FFFD}')
        i += 1
      }
    } else {
      buf.write_char('\u{FFFD}')
      i += 1
    }
  }
  buf.to_string()
}

// Third-Party Implementation Notice (`SPDX-License-Identifier: BSD-3-Clause`):
// `net_url_unescape_bytes`, `net_check_url_escapes`, and `net_validate_url`
// below adapt URL escape-validation, error-fragment formatting, and
// scheme/userinfo/host-port diagnostic rules from the Go standard library
// `src/net/url/url.go` (`unescape`, `parse`; Go 1.23.4; Copyright 2009 The Go
// Authors, licensed under the BSD 3-Clause License; see `NOTICE` and
// `LICENSES/Go-BSD-3-Clause.txt`). The surrounding budget-checked CueSmith
// control flow and validators remain under Apache-2.0.

///|
fn net_url_unescape_bytes(
  bytes : Array[Byte],
  is_query : Bool,
  budget : @eval.EvalBudget,
) -> Result[Array[Byte], Array[@eval.CueError]] {
  let len = bytes.length()
  let out : Array[Byte] = []
  let mut i = 0
  while i < len {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let b = bytes[i].to_int()
    if b == 37 {
      if i + 2 >= len {
        let frag = net_decode_utf8_lossy(net_bytes_slice(bytes, i, len))
        return Err([
          @eval.CueError::new(InvalidArg, "invalid URL escape \"\{frag}\""),
        ])
      }
      match
        (net_hex_val(bytes[i + 1].to_int()), net_hex_val(bytes[i + 2].to_int())) {
        (Some(hi), Some(lo)) => {
          out.push(((hi << 4) | lo).to_byte())
          i += 3
        }
        _ => {
          let frag = net_decode_utf8_lossy([
            bytes[i],
            bytes[i + 1],
            bytes[i + 2],
          ])
          return Err([
            @eval.CueError::new(InvalidArg, "invalid URL escape \"\{frag}\""),
          ])
        }
      }
    } else if is_query && b == 43 {
      out.push(b' ')
      i += 1
    } else {
      out.push(bytes[i])
      i += 1
    }
  }
  Ok(out)
}

///|
fn net_url_unescape(
  s : String,
  is_query : Bool,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let bytes = enc_string_to_utf8_bytes(s)
  let decoded = match net_url_unescape_bytes(bytes, is_query, budget) {
    Ok(bs) => bs
    Err(errs) => return Err(errs)
  }
  let res = net_decode_utf8_lossy(decoded)
  match budget.check_output_bytes(enc_utf8_string_byte_len(res)) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  Ok(res)
}

///|
fn net_check_url_escapes(
  bytes : Array[Byte],
  raw_url : String,
  budget : @eval.EvalBudget,
) -> Result[Unit, Array[@eval.CueError]] {
  match net_url_unescape_bytes(bytes, false, budget) {
    Ok(_) => Ok(())
    Err([err]) =>
      if err.kind == ResourceLimit {
        Err([err])
      } else {
        Err([
          @eval.CueError::new(
            InvalidArg,
            "parse \"\{raw_url}\": \{err.message}",
          ),
        ])
      }
    Err(errs) => Err(errs)
  }
}

///|
fn net_bytes_slice(
  bytes : Array[Byte],
  start : Int32,
  end : Int32,
) -> Array[Byte] {
  let out : Array[Byte] = []
  for i in start..<end {
    out.push(bytes[i])
  }
  out
}

///|
fn net_validate_url(
  raw_url : String,
  require_abs : Bool,
  budget : @eval.EvalBudget,
) -> Result[Unit, Array[@eval.CueError]] {
  let bytes = enc_string_to_utf8_bytes(raw_url)
  let len = bytes.length()
  for i in 0..<len {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let b = bytes[i].to_int()
    if b < 0x20 || b == 0x7F {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "parse \"\{raw_url}\": net/url: invalid control character in URL",
        ),
      ])
    }
  }
  let mut hash_idx = -1
  for i in 0..<len {
    if bytes[i].to_int() == 35 {
      hash_idx = i
      break
    }
  }
  let main_end = if hash_idx >= 0 {
    let frag = net_bytes_slice(bytes, hash_idx + 1, len)
    match net_check_url_escapes(frag, raw_url, budget) {
      Ok(_) => ()
      Err(errs) => return Err(errs)
    }
    hash_idx
  } else {
    len
  }
  if hash_idx < 0 && raw_url == "*" {
    if require_abs {
      return Err([@eval.CueError::new(InvalidArg, "URL is not absolute")])
    }
    return Ok(())
  }
  let mut colon_idx = -1
  for i in 0..<main_end {
    let b = bytes[i].to_int()
    if b == 58 {
      colon_idx = i
      break
    }
    if b == 47 || b == 63 {
      break
    }
  }
  let mut has_scheme = false
  let mut pos = 0
  if colon_idx >= 0 {
    if colon_idx == 0 {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "parse \"\{raw_url}\": missing protocol scheme",
        ),
      ])
    }
    let mut valid_scheme = true
    for i in 0..<colon_idx {
      let b = bytes[i].to_int()
      if i == 0 {
        if !((b >= 97 && b <= 122) || (b >= 65 && b <= 90)) {
          valid_scheme = false
          break
        }
      } else if !((b >= 97 && b <= 122) ||
        (b >= 65 && b <= 90) ||
        (b >= 48 && b <= 57) ||
        b == 43 ||
        b == 45 ||
        b == 46) {
        valid_scheme = false
        break
      }
    }
    if !valid_scheme {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "parse \"\{raw_url}\": first path segment in URL cannot contain colon",
        ),
      ])
    }
    has_scheme = true
    pos = colon_idx + 1
  }
  if require_abs && !has_scheme {
    return Err([@eval.CueError::new(InvalidArg, "URL is not absolute")])
  }
  if has_scheme && (pos >= main_end || bytes[pos].to_int() != 47) {
    return Ok(())
  }
  let mut query_idx = -1
  for i in pos..<main_end {
    if bytes[i].to_int() == 63 {
      query_idx = i
      break
    }
  }
  let path_end = if query_idx >= 0 { query_idx } else { main_end }
  if pos + 1 < path_end &&
    bytes[pos].to_int() == 47 &&
    bytes[pos + 1].to_int() == 47 {
    pos += 2
    let mut auth_end = path_end
    for i in pos..<path_end {
      if bytes[i].to_int() == 47 {
        auth_end = i
        break
      }
    }
    let mut at_idx = -1
    let mut i = auth_end - 1
    while i >= pos {
      if bytes[i].to_int() == 64 {
        at_idx = i
        break
      }
      i -= 1
    }
    let host_start = if at_idx >= 0 {
      let userinfo = net_bytes_slice(bytes, pos, at_idx)
      for ub in userinfo {
        let c = ub.to_int()
        let ok_ui = (c >= 65 && c <= 90) ||
          (c >= 97 && c <= 122) ||
          (c >= 48 && c <= 57) ||
          c == 45 ||
          c == 46 ||
          c == 95 ||
          c == 58 ||
          c == 126 ||
          c == 33 ||
          c == 36 ||
          c == 38 ||
          c == 39 ||
          c == 40 ||
          c == 41 ||
          c == 42 ||
          c == 43 ||
          c == 44 ||
          c == 59 ||
          c == 61 ||
          c == 37
        if !ok_ui {
          return Err([
            @eval.CueError::new(
              InvalidArg,
              "parse \"\{raw_url}\": net/url: invalid userinfo",
            ),
          ])
        }
      }
      match net_check_url_escapes(userinfo, raw_url, budget) {
        Ok(_) => ()
        Err(errs) => return Err(errs)
      }
      at_idx + 1
    } else {
      pos
    }
    let host_bytes = net_bytes_slice(bytes, host_start, auth_end)
    let hlen = host_bytes.length()
    if hlen > 0 && host_bytes[0].to_int() == 91 {
      let mut rbrack = -1
      for hi in 1..<hlen {
        if host_bytes[hi].to_int() == 93 {
          rbrack = hi
          break
        }
      }
      if rbrack < 0 {
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "parse \"\{raw_url}\": missing ']' in host",
          ),
        ])
      }
      if rbrack + 1 < hlen {
        if host_bytes[rbrack + 1].to_int() != 58 {
          return Err([
            @eval.CueError::new(
              InvalidArg,
              "parse \"\{raw_url}\": invalid port after host",
            ),
          ])
        }
        for pi in (rbrack + 2)..<hlen {
          let pb = host_bytes[pi].to_int()
          if pb < 48 || pb > 57 {
            let pstr = net_decode_utf8_lossy(
              net_bytes_slice(host_bytes, rbrack + 1, hlen),
            )
            return Err([
              @eval.CueError::new(
                InvalidArg,
                "parse \"\{raw_url}\": invalid port \"\{pstr}\" after host",
              ),
            ])
          }
        }
      }
    } else {
      let mut last_colon = -1
      let mut hi = hlen - 1
      while hi >= 0 {
        if host_bytes[hi].to_int() == 58 {
          last_colon = hi
          break
        }
        hi -= 1
      }
      if last_colon >= 0 {
        for pi in (last_colon + 1)..<hlen {
          let pb = host_bytes[pi].to_int()
          if pb < 48 || pb > 57 {
            let pstr = net_decode_utf8_lossy(
              net_bytes_slice(host_bytes, last_colon, hlen),
            )
            return Err([
              @eval.CueError::new(
                InvalidArg,
                "parse \"\{raw_url}\": invalid port \"\{pstr}\" after host",
              ),
            ])
          }
        }
      }
    }
    match net_check_url_escapes(host_bytes, raw_url, budget) {
      Ok(_) => ()
      Err(errs) => return Err(errs)
    }
    pos = auth_end
  }
  let path_bytes = net_bytes_slice(bytes, pos, path_end)
  net_check_url_escapes(path_bytes, raw_url, budget)
}

///|
fn net_ip_domain(budget : @eval.EvalBudget) -> @eval.Value {
  let int_list : @eval.Value = List({
    elems: [],
    tail: Some(NumKind(@eval.NumBounds::of_kind(Int))),
  })
  @eval.make_disjunction(
    [
      {
        value: StringKind(
          @eval.StringBounds::any(),
          @eval.RegexConstraints::empty(),
        ),
        is_default: false,
      },
      { value: BytesKind(@eval.BytesBounds::any()), is_default: false, },
      { value: int_list, is_default: false, },
    ],
    budget,
  )
}

///|
fn net_eval_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match fn_name {
    "IP"
    | "IPv4"
    | "IPv6"
    | "FQDN"
    | "LoopbackIP"
    | "MulticastIP"
    | "InterfaceLocalMulticastIP"
    | "LinkLocalMulticastIP"
    | "LinkLocalUnicastIP"
    | "GlobalUnicastIP"
    | "UnspecifiedIP" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.\{fn_name} expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match net_check_ip_candidate(fn_name, args[0], budget) {
        NetValid => Some(Bool(true))
        NetInvalid(_) => Some(Bool(false))
        NetWrongType(msg) => Some(@eval.bottom_err(InvalidArg, msg))
        NetIncomplete(msg) => Some(@eval.bottom_err(Incomplete, msg))
        NetErrors(errs) => Some(Bottom(errs))
      }
    }
    "IPCIDR" | "URL" | "AbsURL" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.\{fn_name} expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match net_check_ip_candidate(fn_name, args[0], budget) {
        NetValid => Some(Bool(true))
        NetInvalid(msg) => Some(@eval.bottom_err(InvalidArg, msg))
        NetWrongType(msg) => Some(@eval.bottom_err(InvalidArg, msg))
        NetIncomplete(msg) => Some(@eval.bottom_err(Incomplete, msg))
        NetErrors(errs) => Some(Bottom(errs))
      }
    }
    "SplitHostPort" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.SplitHostPort expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("net.SplitHostPort", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match net_split_host_port(s, budget) {
        Ok((host, port)) =>
          Some(List({ elems: [String(host), String(port)], tail: None, }))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "JoinHostPort" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.JoinHostPort expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let host = match re_expect_string("net.JoinHostPort", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let port = match re_expect_string("net.JoinHostPort", args[1], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let out = if host.contains(":") {
        "[\{host}]:\{port}"
      } else {
        "\{host}:\{port}"
      }
      match budget.check_output_bytes(enc_utf8_string_byte_len(out)) {
        Err(e) => Some(@eval.bottom_err(ResourceLimit, e.message()))
        Ok(_) => Some(String(out))
      }
    }
    "ParseIP" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.ParseIP expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("net.ParseIP", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match net_parse_ip_bytes(s) {
        Some(b) => Some(net_bytes_to_list_value(b))
        None =>
          Some(@eval.bottom_err(InvalidArg, "invalid IP address \"\{s}\""))
      }
    }
    "ToIP4" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.ToIP4 expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match net_extract_ip_bytes("ToIP4", args[0], budget) {
        IpOutcome(NetErrors(errs)) => Some(Bottom(errs))
        IpOutcome(NetIncomplete(msg)) => Some(@eval.bottom_err(Incomplete, msg))
        IpOutcome(NetInvalid(msg)) | IpOutcome(NetWrongType(msg)) =>
          Some(@eval.bottom_err(InvalidArg, msg))
        IpOutcome(NetValid) => None
        IpInvalidBytes => Some(@eval.bottom_err(InvalidArg, "invalid IP"))
        IpBytes(b, label) =>
          if b.length() == 4 {
            Some(net_bytes_to_list_value(b))
          } else {
            Some(
              @eval.bottom_err(InvalidArg, "cannot convert \{label} to IPv4"),
            )
          }
      }
    }
    "ToIP16" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.ToIP16 expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match net_extract_ip_bytes("ToIP16", args[0], budget) {
        IpOutcome(NetErrors(errs)) => Some(Bottom(errs))
        IpOutcome(NetIncomplete(msg)) => Some(@eval.bottom_err(Incomplete, msg))
        IpOutcome(NetInvalid(msg)) | IpOutcome(NetWrongType(msg)) =>
          Some(@eval.bottom_err(InvalidArg, msg))
        IpOutcome(NetValid) => None
        IpInvalidBytes => Some(@eval.bottom_err(InvalidArg, "invalid IP"))
        IpBytes(b, _) =>
          if b.length() == 16 {
            Some(net_bytes_to_list_value(b))
          } else {
            let mapped : Array[Int32] = [
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              0,
              255,
              255,
              b[0],
              b[1],
              b[2],
              b[3],
            ]
            Some(net_bytes_to_list_value(mapped))
          }
      }
    }
    "IPString" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.IPString expects 1 argument, got \{args.length()}",
          ),
        )
      }
      match net_extract_ip_bytes("IPString", args[0], budget) {
        IpOutcome(NetErrors(errs)) => Some(Bottom(errs))
        IpOutcome(NetIncomplete(msg)) => Some(@eval.bottom_err(Incomplete, msg))
        IpOutcome(NetInvalid(msg)) | IpOutcome(NetWrongType(msg)) =>
          Some(@eval.bottom_err(InvalidArg, msg))
        IpOutcome(NetValid) => None
        IpInvalidBytes => Some(@eval.bottom_err(InvalidArg, "invalid IP"))
        IpBytes(b, _) => Some(String(net_ip_to_string(b)))
      }
    }
    "PathEscape" | "QueryEscape" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.\{fn_name} expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("net.\{fn_name}", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match net_url_escape(s, fn_name == "QueryEscape", budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "PathUnescape" | "QueryUnescape" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "net.\{fn_name} expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("net.\{fn_name}", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match net_url_unescape(s, fn_name == "QueryUnescape", budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    _ => None
  }
}

///|
fn net_eval_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match member_name {
    "IPv4len" => Some(Int(4N))
    "IPv6len" => Some(Int(16N))
    "IP"
    | "IPv4"
    | "IPv6"
    | "LoopbackIP"
    | "MulticastIP"
    | "InterfaceLocalMulticastIP"
    | "LinkLocalMulticastIP"
    | "LinkLocalUnicastIP"
    | "GlobalUnicastIP"
    | "UnspecifiedIP" =>
      Some(
        @eval.make_constrained(
          net_ip_domain(budget),
          [Builtin("net", member_name, [])],
          budget,
        ),
      )
    "IPCIDR" =>
      Some(
        @eval.make_constrained(
          enc_string_or_bytes_domain(budget),
          [Builtin("net", "IPCIDR", [])],
          budget,
        ),
      )
    "FQDN" | "URL" | "AbsURL" =>
      Some(re_string_validator("net", member_name, [], budget))
    _ => None
  }
}

///|
fn net_validate(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  if !args.is_empty() {
    return Unknown
  }
  match fn_name {
    "IP"
    | "IPv4"
    | "IPv6"
    | "IPCIDR"
    | "FQDN"
    | "LoopbackIP"
    | "MulticastIP"
    | "InterfaceLocalMulticastIP"
    | "LinkLocalMulticastIP"
    | "LinkLocalUnicastIP"
    | "GlobalUnicastIP"
    | "UnspecifiedIP"
    | "URL"
    | "AbsURL" =>
      match net_check_ip_candidate(fn_name, candidate, budget) {
        NetValid => Pass
        NetInvalid(msg) => Fail([@eval.CueError::new(ValueConflict, msg)])
        NetWrongType(msg) => Fail([@eval.CueError::new(ValueConflict, msg)])
        NetIncomplete(_) => Pending
        NetErrors(errs) => Fail(errs)
      }
    _ => Unknown
  }
}

///|
fn tm_is_leap_year(year : Int32) -> Bool {
  (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

///|
fn tm_days_in_month(year : Int32, month : Int32) -> Int32 {
  match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if tm_is_leap_year(year) { 29 } else { 28 }
    _ => 0
  }
}

///|
fn tm_parse_fixed_digits(
  chars : Array[Char],
  start : Int32,
  count : Int32,
) -> Int32? {
  if start + count > chars.length() {
    return None
  }
  let mut acc = 0
  for i in 0..<count {
    let ch = chars[start + i]
    if !net_is_ascii_digit(ch) {
      return None
    }
    acc = acc * 10 + (ch.to_int() - 48)
  }
  Some(acc)
}

///|
fn tm_scan_chars_with_budget(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Array[Char], @eval.CueError] {
  let out : Array[Char] = []
  for ch in s {
    match budget.consume_step() {
      Err(e) => return Err(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    out.push(ch)
  }
  Ok(out)
}

///|
priv struct TmRfc3339Fields {
  year : Int32
  month : Int32
  day : Int32
  hour : Int32
  minute : Int32
  second : Int32
  nanosecond : Int32
  tz_offset_sec : Int32
  is_z : Bool
}

///|
fn tm_parse_frac_ns(chars : Array[Char], start : Int32, count : Int32) -> Int32 {
  let mut ns = 0
  let mut weight = 100_000_000
  let limit = if count > 9 { 9 } else { count }
  for i in 0..<limit {
    ns += (chars[start + i].to_int() - 48) * weight
    weight /= 10
  }
  ns
}

///|
fn tm_parse_rfc3339_fields(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[TmRfc3339Fields?, Array[@eval.CueError]] {
  let chars = match tm_scan_chars_with_budget(s, budget) {
    Ok(v) => v
    Err(err) => return Err([err])
  }
  let len = chars.length()
  if len < 20 {
    return Ok(None)
  }
  let year = match tm_parse_fixed_digits(chars, 0, 4) {
    Some(v) => v
    None => return Ok(None)
  }
  if chars[4] != '-' {
    return Ok(None)
  }
  let month = match tm_parse_fixed_digits(chars, 5, 2) {
    Some(v) => v
    None => return Ok(None)
  }
  if month < 1 || month > 12 || chars[7] != '-' {
    return Ok(None)
  }
  let day = match tm_parse_fixed_digits(chars, 8, 2) {
    Some(v) => v
    None => return Ok(None)
  }
  if day < 1 || day > tm_days_in_month(year, month) {
    return Ok(None)
  }
  if chars[10] != 'T' && chars[10] != 't' {
    return Ok(None)
  }
  let hour = match tm_parse_fixed_digits(chars, 11, 2) {
    Some(v) => v
    None => return Ok(None)
  }
  if hour > 23 || chars[13] != ':' {
    return Ok(None)
  }
  let minute = match tm_parse_fixed_digits(chars, 14, 2) {
    Some(v) => v
    None => return Ok(None)
  }
  if minute > 59 || chars[16] != ':' {
    return Ok(None)
  }
  let second = match tm_parse_fixed_digits(chars, 17, 2) {
    Some(v) => v
    None => return Ok(None)
  }
  if second > 59 {
    return Ok(None)
  }
  let mut pos = 19
  let mut nanosecond = 0
  if pos < len && chars[pos] == '.' {
    pos += 1
    let frac_start = pos
    let mut frac_count = 0
    while pos < len && net_is_ascii_digit(chars[pos]) {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      pos += 1
      frac_count += 1
    }
    if frac_count < 1 {
      return Ok(None)
    }
    nanosecond = tm_parse_frac_ns(chars, frac_start, frac_count)
  }
  if pos >= len {
    return Ok(None)
  }
  if chars[pos] == 'Z' || chars[pos] == 'z' {
    if pos + 1 == len {
      return Ok(
        Some({
          year,
          month,
          day,
          hour,
          minute,
          second,
          nanosecond,
          tz_offset_sec: 0,
          is_z: true,
        }),
      )
    }
    return Ok(None)
  }
  if (chars[pos] == '+' || chars[pos] == '-') && pos + 6 == len {
    let sign = if chars[pos] == '-' { -1 } else { 1 }
    let tz_h = match tm_parse_fixed_digits(chars, pos + 1, 2) {
      Some(v) => v
      None => return Ok(None)
    }
    if tz_h > 23 || chars[pos + 3] != ':' {
      return Ok(None)
    }
    let tz_m = match tm_parse_fixed_digits(chars, pos + 4, 2) {
      Some(v) => v
      None => return Ok(None)
    }
    if tz_m > 59 {
      return Ok(None)
    }
    let tz_offset_sec = sign * (tz_h * 3600 + tz_m * 60)
    return Ok(
      Some({
        year,
        month,
        day,
        hour,
        minute,
        second,
        nanosecond,
        tz_offset_sec,
        is_z: false,
      }),
    )
  }
  Ok(None)
}

///|
fn tm_is_valid_rfc3339(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Bool, Array[@eval.CueError]] {
  match tm_parse_rfc3339_fields(s, budget) {
    Ok(Some(_)) => Ok(true)
    Ok(None) => Ok(false)
    Err(errs) => Err(errs)
  }
}

///|
fn tm_exact_frac_ns(
  s : String,
  frac_start : Int32,
  frac_end : Int32,
  unit_ns_i64 : Int64,
) -> Int64 {
  if frac_start >= frac_end || unit_ns_i64 <= 1L {
    return 0L
  }
  let mut carry = 0L
  let mut i = frac_end - 1
  while i >= frac_start {
    let d = (s.code_unit_at(i).to_int() - 48).to_int64()
    carry = (d * unit_ns_i64 + carry) / 10L
    i -= 1
  }
  carry
}

///|
fn tm_parse_duration_ns(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[BigInt?, Array[@eval.CueError]] {
  let len = s.length()
  if len == 0 {
    return Ok(None)
  }
  let mut pos = 0
  let mut neg = false
  let first_cu = s.code_unit_at(pos).to_int()
  if first_cu == 45 {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    neg = true
    pos += 1
  } else if first_cu == 43 {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    pos += 1
  }
  if pos >= len {
    return Ok(None)
  }
  if pos + 1 == len && s.code_unit_at(pos).to_int() == 48 {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    return Ok(Some(0N))
  }
  let max_pos = 9223372036854775807N
  let max_neg = 9223372036854775808N
  let mut total_ns = 0N
  while pos < len {
    let mut int_digits = 0
    let mut int_val = 0N
    while pos < len {
      let cu = s.code_unit_at(pos).to_int()
      if cu < 48 || cu > 57 {
        break
      }
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      int_val = int_val * 10N + BigInt::from_int(cu - 48)
      if int_val > max_neg {
        return Ok(None)
      }
      int_digits += 1
      pos += 1
    }
    let mut frac_start = pos
    let mut frac_end = pos
    let mut frac_digits = 0
    let mut leading_zeros = 0
    let mut seen_nonzero = false
    if pos < len && s.code_unit_at(pos).to_int() == 46 {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      pos += 1
      frac_start = pos
      while pos < len {
        let cu = s.code_unit_at(pos).to_int()
        if cu < 48 || cu > 57 {
          break
        }
        match budget.consume_step() {
          Err(e) =>
            return Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        if !seen_nonzero {
          if cu == 48 {
            leading_zeros += 1
          } else {
            seen_nonzero = true
          }
        }
        frac_digits += 1
        pos += 1
      }
      frac_end = pos
    }
    if int_digits == 0 && frac_digits == 0 {
      return Ok(None)
    }
    if pos >= len {
      return Ok(None)
    }
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let u0 = s.code_unit_at(pos).to_int()
    pos += 1
    let unit_ns_i64 : Int64 = match u0 {
      104 => 3_600_000_000_000L // 'h'
      115 => 1_000_000_000L // 's'
      109 =>
        // 'm' or "ms"
        if pos < len && s.code_unit_at(pos).to_int() == 115 {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
          pos += 1
          1_000_000L
        } else {
          60_000_000_000L
        }
      110 =>
        // "ns"
        if pos < len && s.code_unit_at(pos).to_int() == 115 {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
          pos += 1
          1L
        } else {
          return Ok(None)
        }
      117 | 0x00B5 | 0x03BC =>
        // "us" | "µs" | "μs"
        if pos < len && s.code_unit_at(pos).to_int() == 115 {
          match budget.consume_step() {
            Err(e) =>
              return Err([@eval.CueError::new(ResourceLimit, e.message())])
            Ok(_) => ()
          }
          pos += 1
          1_000L
        } else {
          return Ok(None)
        }
      _ => return Ok(None)
    }
    if pos < len {
      let next_cu = s.code_unit_at(pos).to_int()
      if next_cu != 46 && (next_cu < 48 || next_cu > 57) {
        return Ok(None)
      }
    }
    let unit_ns = BigInt::from_int64(unit_ns_i64)
    let frac_ns = if seen_nonzero && leading_zeros <= 14 {
      BigInt::from_int64(tm_exact_frac_ns(s, frac_start, frac_end, unit_ns_i64))
    } else {
      0N
    }
    let part_ns = int_val * unit_ns + frac_ns
    total_ns = total_ns + part_ns
    if (!neg && total_ns > max_pos) || (neg && total_ns > max_neg) {
      return Ok(None)
    }
  }
  Ok(Some(if neg { -total_ns } else { total_ns }))
}

///|
fn tm_is_valid_duration(
  s : String,
  budget : @eval.EvalBudget,
) -> Result[Bool, Array[@eval.CueError]] {
  match tm_parse_duration_ns(s, budget) {
    Ok(Some(_)) => Ok(true)
    Ok(None) => Ok(false)
    Err(errs) => Err(errs)
  }
}

// Third-Party Implementation Notice (`SPDX-License-Identifier: BSD-3-Clause`):
// `tm_fmt_frac` and `tm_format_duration` below are adapted from the Go standard
// library `src/time/time.go` (`fmtFrac`, `Duration.format`; Go 1.23.4;
// Copyright 2009 The Go Authors, licensed under the BSD 3-Clause License; see
// `NOTICE` and `LICENSES/Go-BSD-3-Clause.txt`).

///|
fn tm_fmt_frac(u_init : UInt64, prec : Int32) -> (String, UInt64) {
  let mut u = u_init
  let digits : Array[Char] = []
  let mut print = false
  for _ in 0..<prec {
    let d = (u % 10UL).to_int()
    if print || d != 0 {
      digits.push(Int32::unsafe_to_char(48 + d))
      print = true
    }
    u = u / 10UL
  }
  if digits.is_empty() {
    ("", u)
  } else {
    let buf = StringBuilder()
    buf.write_char('.')
    let mut i = digits.length() - 1
    while i >= 0 {
      buf.write_char(digits[i])
      i -= 1
    }
    (buf.to_string(), u)
  }
}

///|
fn tm_format_duration(ns : Int64) -> String {
  if ns == 0L {
    return "0s"
  }
  let neg = ns < 0L
  let mut u : UInt64 = if neg {
    0UL - ns.reinterpret_as_uint64()
  } else {
    ns.reinterpret_as_uint64()
  }
  let body = if u < 1_000_000_000UL {
    let (prec, unit) = if u < 1_000UL {
      (0, "ns")
    } else if u < 1_000_000UL {
      (3, "\u{00B5}s")
    } else {
      (6, "ms")
    }
    let (frac, whole) = tm_fmt_frac(u, prec)
    "\{whole}\{frac}\{unit}"
  } else {
    let (frac, total_sec) = tm_fmt_frac(u, 9)
    u = total_sec
    let sec = u % 60UL
    u = u / 60UL
    let sec_str = "\{sec}\{frac}s"
    if u > 0UL {
      let min = u % 60UL
      u = u / 60UL
      if u > 0UL {
        "\{u}h\{min}m\{sec_str}"
      } else {
        "\{min}m\{sec_str}"
      }
    } else {
      sec_str
    }
  }
  if neg {
    "-\{body}"
  } else {
    body
  }
}

///|
fn tm_starts_with_at(chars : Array[Char], pos : Int32, lit : String) -> Bool {
  let lchars = lit.to_array()
  if pos + lchars.length() > chars.length() {
    return false
  }
  for i in 0..<lchars.length() {
    if chars[pos + i] != lchars[i] {
      return false
    }
  }
  true
}

///|
fn tm_ascii_lower_char(ch : Char) -> Char {
  if ch >= 'A' && ch <= 'Z' {
    Int32::unsafe_to_char(ch.to_int() + 32)
  } else {
    ch
  }
}

///|
fn tm_starts_with_ci(chars : Array[Char], pos : Int32, lit : String) -> Bool {
  let lchars = lit.to_array()
  if pos + lchars.length() > chars.length() {
    return false
  }
  for i in 0..<lchars.length() {
    if tm_ascii_lower_char(chars[pos + i]) != tm_ascii_lower_char(lchars[i]) {
      return false
    }
  }
  true
}

///|
fn tm_match_one_of_ci(
  chars : Array[Char],
  pos : Int32,
  words : Array[String],
) -> (Int32, Int32)? {
  for idx, w in words {
    if tm_starts_with_ci(chars, pos, w) {
      return Some((idx + 1, pos + w.to_array().length()))
    }
  }
  None
}

///|
fn tm_parse_1_or_2_digits(
  chars : Array[Char],
  pos : Int32,
  min_v : Int32,
  max_v : Int32,
) -> (Int32, Int32)? {
  if pos >= chars.length() || !net_is_ascii_digit(chars[pos]) {
    return None
  }
  if pos + 1 < chars.length() && net_is_ascii_digit(chars[pos + 1]) {
    let v2 = (chars[pos].to_int() - 48) * 10 + (chars[pos + 1].to_int() - 48)
    if v2 >= min_v && v2 <= max_v {
      return Some((v2, pos + 2))
    }
  }
  let v1 = chars[pos].to_int() - 48
  if v1 >= min_v && v1 <= max_v {
    Some((v1, pos + 1))
  } else {
    None
  }
}

///|
fn tm_match_offset(
  chars : Array[Char],
  pos : Int32,
  allow_z : Bool,
  has_min : Bool,
  has_sec : Bool,
  colon : Bool,
) -> (Int32, Int32)? {
  let len = chars.length()
  if pos >= len {
    return None
  }
  if allow_z && chars[pos] == 'Z' {
    return Some((pos + 1, 0))
  }
  if chars[pos] != '+' && chars[pos] != '-' {
    return None
  }
  let sign = if chars[pos] == '-' { -1 } else { 1 }
  let mut cur = pos + 1
  let hh = match tm_parse_fixed_digits(chars, cur, 2) {
    Some(v) if v <= 23 => v
    _ => return None
  }
  cur += 2
  let mut mm = 0
  if has_min {
    if colon {
      if cur >= len || chars[cur] != ':' {
        return None
      }
      cur += 1
    }
    mm = match tm_parse_fixed_digits(chars, cur, 2) {
      Some(v) if v <= 59 => {
        cur += 2
        v
      }
      _ => return None
    }
  }
  let mut ss = 0
  if has_sec {
    if colon {
      if cur >= len || chars[cur] != ':' {
        return None
      }
      cur += 1
    }
    ss = match tm_parse_fixed_digits(chars, cur, 2) {
      Some(v) if v <= 59 => {
        cur += 2
        v
      }
      _ => return None
    }
  }
  Some((cur, sign * (hh * 3600 + mm * 60 + ss)))
}

///|
fn tm_is_upper_ascii(ch : Char) -> Bool {
  ch >= 'A' && ch <= 'Z'
}

///|
fn tm_is_lower_ascii(ch : Char) -> Bool {
  ch >= 'a' && ch <= 'z'
}

// Compatibility Note: `tm_match_mst` is an independent CueSmith zone-token
// recognizer targeting CUE v0.12.1 / Go time layout compatibility (recognizing
// `ChST`, 3-letter uppercase abbreviations, and 4-letter uppercase `...T`
// abbreviations; unlike Go `src/time/format.go` `parseTimeZone`, it does not
// accept lowercase abbreviations, `GMT+-N`, or full IANA location lookup).

///|
fn tm_match_mst(chars : Array[Char], pos : Int32) -> Int32? {
  let len = chars.length()
  if tm_starts_with_at(chars, pos, "ChST") {
    return Some(pos + 4)
  }
  if pos + 4 <= len &&
    tm_is_upper_ascii(chars[pos]) &&
    tm_is_upper_ascii(chars[pos + 1]) &&
    tm_is_upper_ascii(chars[pos + 2]) &&
    chars[pos + 3] == 'T' {
    return Some(pos + 4)
  }
  if pos + 3 <= len &&
    tm_is_upper_ascii(chars[pos]) &&
    tm_is_upper_ascii(chars[pos + 1]) &&
    tm_is_upper_ascii(chars[pos + 2]) {
    return Some(pos + 3)
  }
  None
}

///|
fn tm_count_layout_frac(
  lchars : Array[Char],
  li : Int32,
  digit : Char,
) -> Int32 {
  let len = lchars.length()
  if li >= len || (lchars[li] != '.' && lchars[li] != ',') {
    return 0
  }
  let mut k = 0
  while li + 1 + k < len && lchars[li + 1 + k] == digit {
    k += 1
  }
  if k == 0 {
    return 0
  }
  if li + 1 + k < len && net_is_ascii_digit(lchars[li + 1 + k]) {
    return 0
  }
  k
}

///|
priv struct TmParsed {
  mut has_year : Bool
  mut year : Int32
  mut has_month : Bool
  mut month : Int32
  mut has_day : Bool
  mut day : Int32
  mut has_yday : Bool
  mut yday : Int32
  mut has_hour24 : Bool
  mut hour24 : Int32
  mut has_hour12 : Bool
  mut hour12 : Int32
  mut has_am_pm : Bool
  mut is_pm : Bool
  mut minute : Int32
  mut second : Int32
  mut nanosecond : Int32
  mut tz_offset_sec : Int32
}

///|
fn tm_parsed_new() -> TmParsed {
  {
    has_year: false,
    year: 0,
    has_month: false,
    month: 1,
    has_day: false,
    day: 1,
    has_yday: false,
    yday: 1,
    has_hour24: false,
    hour24: 0,
    has_hour12: false,
    hour12: 0,
    has_am_pm: false,
    is_pm: false,
    minute: 0,
    second: 0,
    nanosecond: 0,
    tz_offset_sec: 0,
  }
}

///|
fn tm_month_day_from_yday(year : Int32, yday : Int32) -> (Int32, Int32) {
  let mut rem = yday
  for m in 1..<=12 {
    let dim = tm_days_in_month(year, m)
    if rem <= dim {
      return (m, rem)
    }
    rem -= dim
  }
  (12, rem)
}

///|
fn tm_long_months() -> Array[String] {
  [
    "January", "February", "March", "April", "May", "June", "July", "August", "September",
    "October", "November", "December",
  ]
}

///|
fn tm_short_months() -> Array[String] {
  [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov",
    "Dec",
  ]
}

///|
fn tm_long_weekdays() -> Array[String] {
  ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
}

///|
fn tm_short_weekdays() -> Array[String] {
  ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
}

///|
priv enum TmTokenStep {
  TmMatched(Int32, Int32)
  TmFailed
  TmLiteral
  TmError(Array[@eval.CueError])
}

///|
fn tm_match_layout_token(
  lchars : Array[Char],
  li : Int32,
  vchars : Array[Char],
  vi : Int32,
  parsed : TmParsed,
  budget : @eval.EvalBudget,
) -> TmTokenStep {
  let llen = lchars.length()
  let vlen = vchars.length()
  // Fractional seconds: .000..., ,000..., .999..., or ,999...
  let zeros = tm_count_layout_frac(lchars, li, '0')
  if zeros > 0 {
    if vi >= vlen ||
      (vchars[vi] != '.' && vchars[vi] != ',') ||
      vi + 1 + zeros > vlen {
      return TmFailed
    }
    for k in 0..<zeros {
      match budget.consume_step() {
        Err(e) =>
          return TmError([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      if !net_is_ascii_digit(vchars[vi + 1 + k]) {
        return TmFailed
      }
    }
    parsed.nanosecond = tm_parse_frac_ns(vchars, vi + 1, zeros)
    return TmMatched(li + 1 + zeros, vi + 1 + zeros)
  }
  let nines = tm_count_layout_frac(lchars, li, '9')
  if nines > 0 {
    if vi + 1 < vlen &&
      (vchars[vi] == '.' || vchars[vi] == ',') &&
      net_is_ascii_digit(vchars[vi + 1]) {
      let mut k = 0
      while vi + 1 + k < vlen && net_is_ascii_digit(vchars[vi + 1 + k]) {
        match budget.consume_step() {
          Err(e) =>
            return TmError([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        k += 1
      }
      parsed.nanosecond = tm_parse_frac_ns(vchars, vi + 1, k)
      return TmMatched(li + 1 + nines, vi + 1 + k)
    }
    return TmMatched(li + 1 + nines, vi)
  }
  // Named months & weekdays
  if tm_starts_with_at(lchars, li, "January") {
    return match tm_match_one_of_ci(vchars, vi, tm_long_months()) {
      Some((m, next_vi)) => {
        parsed.has_month = true
        parsed.month = m
        TmMatched(li + 7, next_vi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Jan") &&
    !(li + 3 < llen && tm_is_lower_ascii(lchars[li + 3])) {
    return match tm_match_one_of_ci(vchars, vi, tm_short_months()) {
      Some((m, next_vi)) => {
        parsed.has_month = true
        parsed.month = m
        TmMatched(li + 3, next_vi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Monday") {
    return match tm_match_one_of_ci(vchars, vi, tm_long_weekdays()) {
      Some((_, next_vi)) => TmMatched(li + 6, next_vi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Mon") &&
    !(li + 3 < llen && tm_is_lower_ascii(lchars[li + 3])) {
    return match tm_match_one_of_ci(vchars, vi, tm_short_weekdays()) {
      Some((_, next_vi)) => TmMatched(li + 3, next_vi)
      None => TmFailed
    }
  }
  // Timezone formats (longest first)
  if tm_starts_with_at(lchars, li, "Z07:00:00") {
    return match tm_match_offset(vchars, vi, true, true, true, true) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 9, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z070000") {
    return match tm_match_offset(vchars, vi, true, true, true, false) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 7, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z07:00") {
    return match tm_match_offset(vchars, vi, true, true, false, true) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 6, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z0700") {
    return match tm_match_offset(vchars, vi, true, true, false, false) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 5, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "Z07") {
    return match tm_match_offset(vchars, vi, true, false, false, false) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 3, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-07:00:00") {
    return match tm_match_offset(vchars, vi, false, true, true, true) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 9, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-070000") {
    return match tm_match_offset(vchars, vi, false, true, true, false) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 7, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-07:00") {
    return match tm_match_offset(vchars, vi, false, true, false, true) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 6, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-0700") {
    return match tm_match_offset(vchars, vi, false, true, false, false) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 5, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "-07") {
    return match tm_match_offset(vchars, vi, false, false, false, false) {
      Some((nvi, off)) => {
        parsed.tz_offset_sec = off
        TmMatched(li + 3, nvi)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "MST") {
    return match tm_match_mst(vchars, vi) {
      Some(nvi) => TmMatched(li + 3, nvi)
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "2006") {
    return match tm_parse_fixed_digits(vchars, vi, 4) {
      Some(y) => {
        parsed.has_year = true
        parsed.year = y
        TmMatched(li + 4, vi + 4)
      }
      None => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "06") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(y) => {
        parsed.has_year = true
        parsed.year = if y >= 69 { 1900 + y } else { 2000 + y }
        TmMatched(li + 2, vi + 2)
      }
      None => TmFailed
    }
  }
  TmLiteral
}

///|
fn tm_consume_opt_frac(
  lchars : Array[Char],
  next_li : Int32,
  vchars : Array[Char],
  vi : Int32,
  parsed : TmParsed,
  budget : @eval.EvalBudget,
) -> Result[Int32, Array[@eval.CueError]] {
  if tm_count_layout_frac(lchars, next_li, '0') > 0 ||
    tm_count_layout_frac(lchars, next_li, '9') > 0 {
    return Ok(vi)
  }
  let vlen = vchars.length()
  if vi + 1 < vlen &&
    (vchars[vi] == '.' || vchars[vi] == ',') &&
    net_is_ascii_digit(vchars[vi + 1]) {
    let mut k = 0
    while vi + 1 + k < vlen && net_is_ascii_digit(vchars[vi + 1 + k]) {
      match budget.consume_step() {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      k += 1
    }
    parsed.nanosecond = tm_parse_frac_ns(vchars, vi + 1, k)
    return Ok(vi + 1 + k)
  }
  Ok(vi)
}

///|
fn tm_match_layout_num_token(
  lchars : Array[Char],
  li : Int32,
  vchars : Array[Char],
  vi : Int32,
  parsed : TmParsed,
  budget : @eval.EvalBudget,
) -> TmTokenStep {
  let vlen = vchars.length()
  if tm_starts_with_at(lchars, li, "002") {
    return match tm_parse_fixed_digits(vchars, vi, 3) {
      Some(yd) if yd >= 1 && yd <= 366 => {
        parsed.has_yday = true
        parsed.yday = yd
        TmMatched(li + 3, vi + 3)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "__2") {
    if vi + 3 > vlen {
      return TmFailed
    }
    if vchars[vi] == ' ' && vchars[vi + 1] == ' ' {
      if net_is_ascii_digit(vchars[vi + 2]) {
        let yd = vchars[vi + 2].to_int() - 48
        if yd >= 1 && yd <= 9 {
          parsed.has_yday = true
          parsed.yday = yd
          return TmMatched(li + 3, vi + 3)
        }
      }
      return TmFailed
    }
    if vchars[vi] == ' ' {
      return match tm_parse_fixed_digits(vchars, vi + 1, 2) {
        Some(yd) if yd >= 1 && yd <= 99 => {
          parsed.has_yday = true
          parsed.yday = yd
          TmMatched(li + 3, vi + 3)
        }
        _ => TmFailed
      }
    }
    return match tm_parse_fixed_digits(vchars, vi, 3) {
      Some(yd) if yd >= 1 && yd <= 366 => {
        parsed.has_yday = true
        parsed.yday = yd
        TmMatched(li + 3, vi + 3)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "01") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(m) if m >= 1 && m <= 12 => {
        parsed.has_month = true
        parsed.month = m
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "02") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(d) if d >= 1 && d <= 31 => {
        parsed.has_day = true
        parsed.day = d
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "_2") {
    if vi + 2 > vlen {
      return TmFailed
    }
    if vchars[vi] == ' ' {
      if net_is_ascii_digit(vchars[vi + 1]) {
        let d = vchars[vi + 1].to_int() - 48
        if d >= 1 && d <= 9 {
          parsed.has_day = true
          parsed.day = d
          return TmMatched(li + 2, vi + 2)
        }
      }
      return TmFailed
    }
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(d) if d >= 10 && d <= 31 => {
        parsed.has_day = true
        parsed.day = d
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "15") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(h) if h <= 23 => {
        parsed.has_hour24 = true
        parsed.hour24 = h
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "03") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(h) if h >= 1 && h <= 12 => {
        parsed.has_hour12 = true
        parsed.hour12 = h
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "04") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(m) if m <= 59 => {
        parsed.minute = m
        TmMatched(li + 2, vi + 2)
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "05") {
    return match tm_parse_fixed_digits(vchars, vi, 2) {
      Some(s) if s <= 59 => {
        parsed.second = s
        match
          tm_consume_opt_frac(lchars, li + 2, vchars, vi + 2, parsed, budget) {
          Ok(nvi) => TmMatched(li + 2, nvi)
          Err(errs) => TmError(errs)
        }
      }
      _ => TmFailed
    }
  }
  if tm_starts_with_at(lchars, li, "PM") {
    if tm_starts_with_at(vchars, vi, "AM") {
      parsed.has_am_pm = true
      parsed.is_pm = false
      return TmMatched(li + 2, vi + 2)
    }
    if tm_starts_with_at(vchars, vi, "PM") {
      parsed.has_am_pm = true
      parsed.is_pm = true
      return TmMatched(li + 2, vi + 2)
    }
    return TmFailed
  }
  if tm_starts_with_at(lchars, li, "pm") {
    if tm_starts_with_at(vchars, vi, "am") {
      parsed.has_am_pm = true
      parsed.is_pm = false
      return TmMatched(li + 2, vi + 2)
    }
    if tm_starts_with_at(vchars, vi, "pm") {
      parsed.has_am_pm = true
      parsed.is_pm = true
      return TmMatched(li + 2, vi + 2)
    }
    return TmFailed
  }
  match lchars[li] {
    '1' =>
      match tm_parse_1_or_2_digits(vchars, vi, 1, 12) {
        Some((m, nvi)) => {
          parsed.has_month = true
          parsed.month = m
          TmMatched(li + 1, nvi)
        }
        None => TmFailed
      }
    '2' =>
      match tm_parse_1_or_2_digits(vchars, vi, 1, 31) {
        Some((d, nvi)) => {
          parsed.has_day = true
          parsed.day = d
          TmMatched(li + 1, nvi)
        }
        None => TmFailed
      }
    '3' =>
      match tm_parse_1_or_2_digits(vchars, vi, 1, 12) {
        Some((h, nvi)) => {
          parsed.has_hour12 = true
          parsed.hour12 = h
          TmMatched(li + 1, nvi)
        }
        None => TmFailed
      }
    '4' =>
      match tm_parse_1_or_2_digits(vchars, vi, 0, 59) {
        Some((m, nvi)) => {
          parsed.minute = m
          TmMatched(li + 1, nvi)
        }
        None => TmFailed
      }
    '5' =>
      match tm_parse_1_or_2_digits(vchars, vi, 0, 59) {
        Some((s, nvi)) => {
          parsed.second = s
          match
            tm_consume_opt_frac(lchars, li + 1, vchars, nvi, parsed, budget) {
            Ok(nvi2) => TmMatched(li + 1, nvi2)
            Err(errs) => TmError(errs)
          }
        }
        None => TmFailed
      }
    _ => TmLiteral
  }
}

///|
fn tm_parse_layout(
  value : String,
  layout : String,
  budget : @eval.EvalBudget,
) -> Result[TmParsed?, Array[@eval.CueError]] {
  let lchars = match tm_scan_chars_with_budget(layout, budget) {
    Ok(v) => v
    Err(err) => return Err([err])
  }
  let vchars = match tm_scan_chars_with_budget(value, budget) {
    Ok(v) => v
    Err(err) => return Err([err])
  }
  let llen = lchars.length()
  let vlen = vchars.length()
  let parsed = tm_parsed_new()
  let mut li = 0
  let mut vi = 0
  while li < llen {
    match tm_match_layout_token(lchars, li, vchars, vi, parsed, budget) {
      TmMatched(nli, nvi) => {
        li = nli
        vi = nvi
      }
      TmFailed => return Ok(None)
      TmError(errs) => return Err(errs)
      TmLiteral =>
        match
          tm_match_layout_num_token(lchars, li, vchars, vi, parsed, budget) {
          TmMatched(nli, nvi) => {
            li = nli
            vi = nvi
          }
          TmFailed => return Ok(None)
          TmError(errs) => return Err(errs)
          TmLiteral => {
            if vi >= vlen || lchars[li] != vchars[vi] {
              return Ok(None)
            }
            li += 1
            vi += 1
          }
        }
    }
  }
  if vi != vlen {
    return Ok(None)
  }
  if parsed.has_month && parsed.has_day {
    let eff_year = if parsed.has_year { parsed.year } else { 0 }
    if parsed.day > tm_days_in_month(eff_year, parsed.month) {
      return Ok(None)
    }
  }
  if parsed.has_yday {
    let max_yday = if parsed.has_year {
      if tm_is_leap_year(parsed.year) {
        366
      } else {
        365
      }
    } else {
      366
    }
    if parsed.yday < 1 || parsed.yday > max_yday {
      return Ok(None)
    }
    let eff_year = if parsed.has_year { parsed.year } else { 0 }
    let (derived_month, derived_day) = tm_month_day_from_yday(
      eff_year,
      parsed.yday,
    )
    if parsed.has_month && parsed.month != derived_month {
      return Ok(None)
    }
    if parsed.has_day && parsed.day != derived_day {
      return Ok(None)
    }
    if !parsed.has_month {
      parsed.month = derived_month
    }
    if !parsed.has_day {
      parsed.day = derived_day
    }
  }
  if parsed.has_hour12 && parsed.has_hour24 {
    if parsed.has_am_pm {
      let conv = if parsed.is_pm {
        if parsed.hour12 == 12 {
          12
        } else {
          parsed.hour12 + 12
        }
      } else if parsed.hour12 == 12 {
        0
      } else {
        parsed.hour12
      }
      if conv != parsed.hour24 {
        return Ok(None)
      }
    } else if parsed.hour12 != parsed.hour24 &&
      parsed.hour12 % 12 != parsed.hour24 % 12 {
      return Ok(None)
    }
  }
  Ok(Some(parsed))
}

///|
fn tm_matches_layout(
  value : String,
  layout : String,
  budget : @eval.EvalBudget,
) -> Result[Bool, Array[@eval.CueError]] {
  match tm_parse_layout(value, layout, budget) {
    Ok(Some(_)) => Ok(true)
    Ok(None) => Ok(false)
    Err(errs) => Err(errs)
  }
}

// Provenance Note (Public Domain):
// `tm_days_from_civil` and `tm_civil_from_days` below implement Howard
// Hinnant's proleptic Gregorian civil-date conversion algorithms, explicitly
// dedicated to the public domain by the author
// (`https://howardhinnant.github.io/date_algorithms.html#Summary`).

///|
fn tm_days_from_civil(y : Int64, m : Int64, d : Int64) -> Int64 {
  let y2 = y - (if m <= 2L { 1L } else { 0L })
  let era = (if y2 >= 0L { y2 } else { y2 - 399L }) / 400L
  let yoe = y2 - era * 400L
  let doy = (153L * (m + (if m > 2L { -3L } else { 9L })) + 2L) / 5L + d - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
fn tm_civil_from_days(days : Int64) -> (Int64, Int32, Int32) {
  let z = days + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = (doy - (153L * mp + 2L) / 5L + 1L).to_int()
  let m = (mp + (if mp < 10L { 3L } else { -9L })).to_int()
  let year = y + (if m <= 2 { 1L } else { 0L })
  (year, m, d)
}

///|
fn tm_day_of_year(year : Int32, month : Int32, day : Int32) -> Int32 {
  let mut yday = day
  for m in 1..<month {
    yday += tm_days_in_month(year, m)
  }
  yday
}

///|
fn tm_weekday_from_date(year : Int64, month : Int32, day : Int32) -> Int32 {
  let days = tm_days_from_civil(year, month.to_int64(), day.to_int64())
  let rem = ((days + 4L) % 7L + 7L) % 7L
  rem.to_int()
}

///|
fn tm_write_pad_digits(
  buf : StringBuilder,
  val : Int64,
  width : Int32,
  pad_char : Char,
) -> Unit {
  let neg = val < 0L
  let abs_val = if neg { -val } else { val }
  let s = abs_val.to_string()
  if neg {
    buf.write_char('-')
  }
  let mut pad = width - s.length()
  while pad > 0 {
    buf.write_char(pad_char)
    pad -= 1
  }
  buf.write_string(s)
}

///|
fn tm_unix_to_rfc3339_nano(sec_in : Int64, nsec_in : Int64) -> String {
  let mut sec = sec_in
  let mut nsec = nsec_in
  if nsec < 0L || nsec >= 1_000_000_000L {
    let n = nsec / 1_000_000_000L
    sec += n
    nsec -= n * 1_000_000_000L
    if nsec < 0L {
      nsec += 1_000_000_000L
      sec -= 1L
    }
  }
  let mut days = sec / 86400L
  let mut rem = sec % 86400L
  if rem < 0L {
    rem += 86400L
    days -= 1L
  }
  let hour = rem / 3600L
  let minute = rem % 3600L / 60L
  let second = rem % 60L
  let (year, month, day) = tm_civil_from_days(days)
  let buf = StringBuilder()
  tm_write_pad_digits(buf, year, 4, '0')
  buf.write_char('-')
  tm_write_pad_digits(buf, month.to_int64(), 2, '0')
  buf.write_char('-')
  tm_write_pad_digits(buf, day.to_int64(), 2, '0')
  buf.write_char('T')
  tm_write_pad_digits(buf, hour, 2, '0')
  buf.write_char(':')
  tm_write_pad_digits(buf, minute, 2, '0')
  buf.write_char(':')
  tm_write_pad_digits(buf, second, 2, '0')
  if nsec > 0L {
    let frac_buf = StringBuilder()
    tm_write_pad_digits(frac_buf, nsec, 9, '0')
    let fstr = frac_buf.to_string()
    let mut end = 9
    while end > 0 && fstr.code_unit_at(end - 1).to_int() == 48 {
      end -= 1
    }
    buf.write_char('.')
    for i in 0..<end {
      buf.write_char(Int32::unsafe_to_char(fstr.code_unit_at(i).to_int()))
    }
  }
  buf.write_char('Z')
  buf.to_string()
}

///|
fn tm_write_frac_fmt(
  buf : StringBuilder,
  sep : Char,
  nsec : Int32,
  width : Int32,
  trim_zeros : Bool,
) -> Unit {
  let full = StringBuilder()
  tm_write_pad_digits(full, nsec.to_int64(), 9, '0')
  let fstr = full.to_string()
  let out_digits : Array[Char] = []
  for i in 0..<width {
    if i < 9 {
      out_digits.push(Int32::unsafe_to_char(fstr.code_unit_at(i).to_int()))
    } else {
      out_digits.push('0')
    }
  }
  let mut end = out_digits.length()
  if trim_zeros {
    while end > 0 && out_digits[end - 1] == '0' {
      end -= 1
    }
    if end == 0 {
      return
    }
  }
  buf.write_char(sep)
  for i in 0..<end {
    buf.write_char(out_digits[i])
  }
}

///|
fn tm_write_offset_fmt(
  buf : StringBuilder,
  offset_sec : Int32,
  allow_z : Bool,
  has_min : Bool,
  has_sec : Bool,
  colon : Bool,
) -> Unit {
  if allow_z && offset_sec == 0 {
    buf.write_char('Z')
    return
  }
  if offset_sec < 0 {
    buf.write_char('-')
  } else {
    buf.write_char('+')
  }
  let abs_s = if offset_sec < 0 { -offset_sec } else { offset_sec }
  let hh = abs_s / 3600
  let mm = abs_s % 3600 / 60
  let ss = abs_s % 60
  tm_write_pad_digits(buf, hh.to_int64(), 2, '0')
  if has_min {
    if colon {
      buf.write_char(':')
    }
    tm_write_pad_digits(buf, mm.to_int64(), 2, '0')
  }
  if has_sec {
    if colon {
      buf.write_char(':')
    }
    tm_write_pad_digits(buf, ss.to_int64(), 2, '0')
  }
}

///|
fn tm_format_with_layout(
  layout : String,
  value : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let f = match tm_parse_rfc3339_fields(value, budget) {
    Ok(Some(fields)) => fields
    Ok(None) =>
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "parsing time \"\{value}\" as \"2006-01-02T15:04:05.999999999Z07:00\": invalid RFC 3339 timestamp",
        ),
      ])
    Err(errs) => return Err(errs)
  }
  let lchars = match tm_scan_chars_with_budget(layout, budget) {
    Ok(cs) => cs
    Err(e) => return Err([e])
  }
  let llen = lchars.length()
  let buf = StringBuilder()
  let yday = tm_day_of_year(f.year, f.month, f.day)
  let wday = tm_weekday_from_date(f.year.to_int64(), f.month, f.day)
  let hour12 = if f.hour == 0 {
    12
  } else if f.hour > 12 {
    f.hour - 12
  } else {
    f.hour
  }
  let is_pm = f.hour >= 12
  let mut li = 0
  while li < llen {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let zeros = tm_count_layout_frac(lchars, li, '0')
    if zeros > 0 {
      tm_write_frac_fmt(buf, lchars[li], f.nanosecond, zeros, false)
      li += 1 + zeros
      continue
    }
    let nines = tm_count_layout_frac(lchars, li, '9')
    if nines > 0 {
      tm_write_frac_fmt(buf, lchars[li], f.nanosecond, nines, true)
      li += 1 + nines
      continue
    }
    if tm_starts_with_at(lchars, li, "January") {
      buf.write_string(tm_long_months()[f.month - 1])
      li += 7
      continue
    }
    if tm_starts_with_at(lchars, li, "Jan") &&
      !(li + 3 < llen && tm_is_lower_ascii(lchars[li + 3])) {
      buf.write_string(tm_short_months()[f.month - 1])
      li += 3
      continue
    }
    if tm_starts_with_at(lchars, li, "Monday") {
      buf.write_string(tm_long_weekdays()[wday])
      li += 6
      continue
    }
    if tm_starts_with_at(lchars, li, "Mon") &&
      !(li + 3 < llen && tm_is_lower_ascii(lchars[li + 3])) {
      buf.write_string(tm_short_weekdays()[wday])
      li += 3
      continue
    }
    if tm_starts_with_at(lchars, li, "Z07:00:00") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, true, true, true, true)
      li += 9
      continue
    }
    if tm_starts_with_at(lchars, li, "Z070000") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, true, true, true, false)
      li += 7
      continue
    }
    if tm_starts_with_at(lchars, li, "Z07:00") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, true, true, false, true)
      li += 6
      continue
    }
    if tm_starts_with_at(lchars, li, "Z0700") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, true, true, false, false)
      li += 5
      continue
    }
    if tm_starts_with_at(lchars, li, "Z07") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, true, false, false, false)
      li += 3
      continue
    }
    if tm_starts_with_at(lchars, li, "-07:00:00") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, false, true, true, true)
      li += 9
      continue
    }
    if tm_starts_with_at(lchars, li, "-070000") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, false, true, true, false)
      li += 7
      continue
    }
    if tm_starts_with_at(lchars, li, "-07:00") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, false, true, false, true)
      li += 6
      continue
    }
    if tm_starts_with_at(lchars, li, "-0700") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, false, true, false, false)
      li += 5
      continue
    }
    if tm_starts_with_at(lchars, li, "-07") {
      tm_write_offset_fmt(buf, f.tz_offset_sec, false, false, false, false)
      li += 3
      continue
    }
    if tm_starts_with_at(lchars, li, "MST") {
      if f.is_z {
        buf.write_string("UTC")
      } else {
        tm_write_offset_fmt(buf, f.tz_offset_sec, false, true, false, false)
      }
      li += 3
      continue
    }
    if tm_starts_with_at(lchars, li, "2006") {
      tm_write_pad_digits(buf, f.year.to_int64(), 4, '0')
      li += 4
      continue
    }
    if tm_starts_with_at(lchars, li, "06") {
      let yy = (f.year % 100 + 100) % 100
      tm_write_pad_digits(buf, yy.to_int64(), 2, '0')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "002") {
      tm_write_pad_digits(buf, yday.to_int64(), 3, '0')
      li += 3
      continue
    }
    if tm_starts_with_at(lchars, li, "__2") {
      tm_write_pad_digits(buf, yday.to_int64(), 3, ' ')
      li += 3
      continue
    }
    if tm_starts_with_at(lchars, li, "01") {
      tm_write_pad_digits(buf, f.month.to_int64(), 2, '0')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "02") {
      tm_write_pad_digits(buf, f.day.to_int64(), 2, '0')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "_2") {
      tm_write_pad_digits(buf, f.day.to_int64(), 2, ' ')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "15") {
      tm_write_pad_digits(buf, f.hour.to_int64(), 2, '0')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "03") {
      tm_write_pad_digits(buf, hour12.to_int64(), 2, '0')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "04") {
      tm_write_pad_digits(buf, f.minute.to_int64(), 2, '0')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "05") {
      tm_write_pad_digits(buf, f.second.to_int64(), 2, '0')
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "PM") {
      buf.write_string(if is_pm { "PM" } else { "AM" })
      li += 2
      continue
    }
    if tm_starts_with_at(lchars, li, "pm") {
      buf.write_string(if is_pm { "pm" } else { "am" })
      li += 2
      continue
    }
    match lchars[li] {
      '1' => buf.write_string(f.month.to_string())
      '2' => buf.write_string(f.day.to_string())
      '3' => buf.write_string(hour12.to_string())
      '4' => buf.write_string(f.minute.to_string())
      '5' => buf.write_string(f.second.to_string())
      ch => buf.write_char(ch)
    }
    li += 1
  }
  let out = buf.to_string()
  match budget.check_output_bytes(enc_utf8_string_byte_len(out)) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  Ok(out)
}

///|
fn tm_parse_to_rfc3339(
  layout : String,
  value : String,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let parsed = match tm_parse_layout(value, layout, budget) {
    Ok(Some(p)) => p
    Ok(None) =>
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "parsing time \"\{value}\" as \"\{layout}\": cannot parse",
        ),
      ])
    Err(errs) => return Err(errs)
  }
  let eff_year = if parsed.has_year { parsed.year } else { 0 }
  let eff_hour = if parsed.has_hour24 {
    parsed.hour24
  } else if parsed.has_hour12 {
    if parsed.has_am_pm {
      if parsed.is_pm {
        if parsed.hour12 == 12 {
          12
        } else {
          parsed.hour12 + 12
        }
      } else if parsed.hour12 == 12 {
        0
      } else {
        parsed.hour12
      }
    } else {
      parsed.hour12
    }
  } else {
    0
  }
  let days = tm_days_from_civil(
    eff_year.to_int64(),
    parsed.month.to_int64(),
    parsed.day.to_int64(),
  )
  let utc_sec = days * 86400L +
    eff_hour.to_int64() * 3600L +
    parsed.minute.to_int64() * 60L +
    parsed.second.to_int64() -
    parsed.tz_offset_sec.to_int64()
  Ok(tm_unix_to_rfc3339_nano(utc_sec, parsed.nanosecond.to_int64()))
}

///|
fn tm_split_field(name : String, val : Int32) -> @eval.StructField {
  {
    name,
    kind: Regular,
    constraint: Normal,
    value: Int(BigInt::from_int(val)),
  }
}

///|
fn tm_eval_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match fn_name {
    "Time" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Time expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("time.Time", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_is_valid_rfc3339(s, budget) {
        Ok(true) => Some(Bool(true))
        Ok(false) =>
          Some(
            @eval.bottom_err(InvalidArg, "invalid RFC 3339 timestamp \"\{s}\""),
          )
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Duration" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Duration expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("time.Duration", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_is_valid_duration(s, budget) {
        Ok(true) => Some(Bool(true))
        Ok(false) =>
          Some(@eval.bottom_err(InvalidArg, "invalid duration \"\{s}\""))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "FormatDuration" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.FormatDuration expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let ns = match ntr_expect_int("time.FormatDuration", args[0], budget) {
        Ok(v) => ntr_bigint_to_i64_clamped(v)
        Err(errs) => return Some(Bottom(errs))
      }
      Some(String(tm_format_duration(ns)))
    }
    "ParseDuration" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.ParseDuration expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let s = match re_expect_string("time.ParseDuration", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_parse_duration_ns(s, budget) {
        Ok(Some(ns)) => Some(Int(ns))
        Ok(None) =>
          Some(@eval.bottom_err(InvalidArg, "time: invalid duration \"\{s}\""))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Format" =>
      if args.length() == 1 {
        let layout = match re_expect_string("time.Format", args[0], budget) {
          Ok(v) => v
          Err(errs) => return Some(Bottom(errs))
        }
        Some(re_string_validator("time", "Format", [String(layout)], budget))
      } else if args.length() == 2 {
        let value = match re_expect_string("time.Format", args[0], budget) {
          Ok(v) => v
          Err(errs) => return Some(Bottom(errs))
        }
        let layout = match re_expect_string("time.Format", args[1], budget) {
          Ok(v) => v
          Err(errs) => return Some(Bottom(errs))
        }
        match tm_matches_layout(value, layout, budget) {
          Ok(true) => Some(Bool(true))
          Ok(false) =>
            Some(
              @eval.bottom_err(
                InvalidArg,
                "time \"\{value}\" does not match layout \"\{layout}\"",
              ),
            )
          Err(errs) => Some(Bottom(errs))
        }
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Format expects 1 or 2 arguments, got \{args.length()}",
          ),
        )
      }
    "FormatString" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.FormatString expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let layout = match
        re_expect_string("time.FormatString", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let value = match re_expect_string("time.FormatString", args[1], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_format_with_layout(layout, value, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Parse" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Parse expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let layout = match re_expect_string("time.Parse", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      let value = match re_expect_string("time.Parse", args[1], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_parse_to_rfc3339(layout, value, budget) {
        Ok(out) => Some(String(out))
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Unix" => {
      if args.length() != 2 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Unix expects 2 arguments, got \{args.length()}",
          ),
        )
      }
      let sec = match ntr_expect_int("time.Unix", args[0], budget) {
        Ok(v) => ntr_bigint_to_i64_clamped(v)
        Err(errs) => return Some(Bottom(errs))
      }
      let nsec = match ntr_expect_int("time.Unix", args[1], budget) {
        Ok(v) => ntr_bigint_to_i64_clamped(v)
        Err(errs) => return Some(Bottom(errs))
      }
      Some(String(tm_unix_to_rfc3339_nano(sec, nsec)))
    }
    "Split" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "time.Split expects 1 argument, got \{args.length()}",
          ),
        )
      }
      let value = match re_expect_string("time.Split", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Some(Bottom(errs))
      }
      match tm_parse_rfc3339_fields(value, budget) {
        Ok(Some(f)) =>
          Some(
            Struct(
              @eval.StructValue::normalized(
                [
                  tm_split_field("year", f.year),
                  tm_split_field("month", f.month),
                  tm_split_field("day", f.day),
                  tm_split_field("hour", f.hour),
                  tm_split_field("minute", f.minute),
                  tm_split_field("second", f.second),
                  tm_split_field("nanosecond", f.nanosecond),
                ],
                [],
                [],
                true,
              ),
            ),
          )
        Ok(None) =>
          Some(
            @eval.bottom_err(
              InvalidArg,
              "parsing time \"\{value}\" as \"2006-01-02T15:04:05.999999999Z07:00\": invalid RFC 3339 timestamp",
            ),
          )
        Err(errs) => Some(Bottom(errs))
      }
    }
    _ => None
  }
}

///|
fn tm_eval_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match member_name {
    "Nanosecond" => Some(Int(1N))
    "Microsecond" => Some(Int(1000N))
    "Millisecond" => Some(Int(1000000N))
    "Second" => Some(Int(1000000000N))
    "Minute" => Some(Int(60000000000N))
    "Hour" => Some(Int(3600000000000N))
    "RFC3339" => Some(String("2006-01-02T15:04:05Z07:00"))
    "RFC3339Nano" => Some(String("2006-01-02T15:04:05.999999999Z07:00"))
    "RFC3339Date" => Some(String("2006-01-02"))
    "DateOnly" => Some(String("2006-01-02"))
    "TimeOnly" => Some(String("15:04:05"))
    "DateTime" => Some(String("2006-01-02 15:04:05"))
    "RFC822" => Some(String("02 Jan 06 15:04 MST"))
    "RFC822Z" => Some(String("02 Jan 06 15:04 -0700"))
    "RFC850" => Some(String("Monday, 02-Jan-06 15:04:05 MST"))
    "RFC1123" => Some(String("Mon, 02 Jan 2006 15:04:05 MST"))
    "RFC1123Z" => Some(String("Mon, 02 Jan 2006 15:04:05 -0700"))
    "ANSIC" => Some(String("Mon Jan _2 15:04:05 2006"))
    "UnixDate" => Some(String("Mon Jan _2 15:04:05 MST 2006"))
    "RubyDate" => Some(String("Mon Jan 02 15:04:05 -0700 2006"))
    "Kitchen" => Some(String("3:04PM"))
    "Kitchen24" => Some(String("15:04"))
    "Stamp" => Some(String("Jan _2 15:04:05"))
    "StampMilli" => Some(String("Jan _2 15:04:05.000"))
    "StampMicro" => Some(String("Jan _2 15:04:05.000000"))
    "StampNano" => Some(String("Jan _2 15:04:05.000000000"))
    "January" => Some(Int(1N))
    "February" => Some(Int(2N))
    "March" => Some(Int(3N))
    "April" => Some(Int(4N))
    "May" => Some(Int(5N))
    "June" => Some(Int(6N))
    "July" => Some(Int(7N))
    "August" => Some(Int(8N))
    "September" => Some(Int(9N))
    "October" => Some(Int(10N))
    "November" => Some(Int(11N))
    "December" => Some(Int(12N))
    "Sunday" => Some(Int(0N))
    "Monday" => Some(Int(1N))
    "Tuesday" => Some(Int(2N))
    "Wednesday" => Some(Int(3N))
    "Thursday" => Some(Int(4N))
    "Friday" => Some(Int(5N))
    "Saturday" => Some(Int(6N))
    "Time" => Some(re_string_validator("time", "Time", [], budget))
    "Duration" => Some(re_string_validator("time", "Duration", [], budget))
    _ => None
  }
}

///|
fn tm_validate(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match fn_name {
    "Time" | "Duration" => {
      if !args.is_empty() {
        return Unknown
      }
      let resolved = match re_resolve_scalar(candidate, budget) {
        Ok(v) => v
        Err(errs) => return Fail(errs)
      }
      match resolved {
        String(s) => {
          let res = if fn_name == "Time" {
            tm_is_valid_rfc3339(s, budget)
          } else {
            tm_is_valid_duration(s, budget)
          }
          match res {
            Ok(true) => Pass
            Ok(false) =>
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "invalid time.\{fn_name} value \"\{s}\"",
                ),
              ])
            Err(errs) => Fail(errs)
          }
        }
        Top | StringKind(_, _) | Disjunction(_) => Pending
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "time.\{fn_name} expects a string candidate",
            ),
          ])
      }
    }
    "Format" => {
      if args.length() != 1 {
        return Unknown
      }
      let layout = match re_expect_string("time.Format", args[0], budget) {
        Ok(v) => v
        Err(errs) => return Fail(errs)
      }
      let resolved = match re_resolve_scalar(candidate, budget) {
        Ok(v) => v
        Err(errs) => return Fail(errs)
      }
      match resolved {
        String(s) =>
          match tm_matches_layout(s, layout, budget) {
            Ok(true) => Pass
            Ok(false) =>
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "time \"\{s}\" does not match layout \"\{layout}\"",
                ),
              ])
            Err(errs) => Fail(errs)
          }
        Top | StringKind(_, _) | Disjunction(_) => Pending
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "time.Format expects a string candidate",
            ),
          ])
      }
    }
    _ => Unknown
  }
}

///|
/// Evaluates a call to a builtin function in `net`, `time`, or `regexp`.
pub fn eval_net_time_regexp_call(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match pkg {
    "regexp" => re_eval_call(fn_name, args, budget)
    "net" => net_eval_call(fn_name, args, budget)
    "time" => tm_eval_call(fn_name, args, budget)
    _ => None
  }
}

///|
/// Evaluates a bare member value (constant or validator) from `net`, `time`, or `regexp`.
pub fn eval_net_time_regexp_value(
  pkg : String,
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match pkg {
    "regexp" => re_eval_value(member_name, budget)
    "net" => net_eval_value(member_name, budget)
    "time" => tm_eval_value(member_name, budget)
    _ => None
  }
}

///|
/// Validates a candidate value against a builtin validator from `net`, `time`, or `regexp`.
pub fn validate_net_time_regexp_builtin(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match pkg {
    "regexp" => re_validate(fn_name, args, candidate, budget)
    "net" => net_validate(fn_name, args, candidate, budget)
    "time" => tm_validate(fn_name, args, candidate, budget)
    _ => Unknown
  }
}
