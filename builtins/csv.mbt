///|
fn csv_decode_text(
  raw : String,
  budget : @eval.EvalBudget,
) -> Result[Array[Array[String]], Array[@eval.CueError]] {
  if raw.is_empty() {
    return Ok([])
  }
  let chars = raw.to_array()
  let n = chars.length()
  let rows : Array[Array[String]] = []
  let mut cur_row : Array[String] = []
  let field_buf = StringBuilder()
  let mut in_quotes = false
  let mut at_field_start = true
  let mut after_close_quote = false
  let mut total_cells = 0
  let mut i = 0
  while i < n {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let ch = chars[i]
    if in_quotes {
      if ch == '"' {
        if i + 1 < n && chars[i + 1] == '"' {
          field_buf.write_char('"')
          i += 2
        } else {
          in_quotes = false
          after_close_quote = true
          i += 1
        }
      } else {
        field_buf.write_char(ch)
        i += 1
      }
    } else if after_close_quote {
      if ch == ',' {
        total_cells += 1
        match budget.check_output_bytes(total_cells) {
          Err(e) =>
            return Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        cur_row.push(field_buf.to_string())
        field_buf.reset()
        after_close_quote = false
        at_field_start = true
        i += 1
      } else if ch == '\r' || ch == '\n' {
        total_cells += 1
        match budget.check_output_bytes(total_cells) {
          Err(e) =>
            return Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        cur_row.push(field_buf.to_string())
        field_buf.reset()
        rows.push(cur_row)
        match budget.check_output_bytes(rows.length()) {
          Err(e) =>
            return Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => ()
        }
        cur_row = []
        after_close_quote = false
        at_field_start = true
        if ch == '\r' && i + 1 < n && chars[i + 1] == '\n' {
          i += 2
        } else {
          i += 1
        }
      } else {
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "encoding/csv.Decode: extraneous character after closing quote",
          ),
        ])
      }
    } else if at_field_start && ch == '"' {
      in_quotes = true
      at_field_start = false
      i += 1
    } else if ch == '"' {
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "encoding/csv.Decode: bare quote in unquoted field",
        ),
      ])
    } else if ch == ',' {
      total_cells += 1
      match budget.check_output_bytes(total_cells) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      cur_row.push(field_buf.to_string())
      field_buf.reset()
      at_field_start = true
      i += 1
    } else if ch == '\r' || ch == '\n' {
      total_cells += 1
      match budget.check_output_bytes(total_cells) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      cur_row.push(field_buf.to_string())
      field_buf.reset()
      rows.push(cur_row)
      match budget.check_output_bytes(rows.length()) {
        Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      cur_row = []
      at_field_start = true
      if ch == '\r' && i + 1 < n && chars[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
    } else {
      at_field_start = false
      field_buf.write_char(ch)
      i += 1
    }
  }
  if in_quotes {
    return Err([
      @eval.CueError::new(
        InvalidArg,
        "encoding/csv.Decode: unterminated quoted field",
      ),
    ])
  }
  if !at_field_start || after_close_quote || !cur_row.is_empty() {
    total_cells += 1
    match budget.check_output_bytes(total_cells) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    cur_row.push(field_buf.to_string())
    rows.push(cur_row)
    match budget.check_output_bytes(rows.length()) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
  }
  Ok(rows)
}

///|
fn csv_encode_rows(
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let resolved = @eval.resolve_default(val, budget, validator=validate_builtin)
  let outer = match resolved {
    Bottom(errs) => return Err(@eval.normalize_bottom_errors(errs))
    Constrained(inner, _) => inner
    other => other
  }
  let row_vals = match outer {
    List(l) =>
      if l.tail is Some(_) {
        return Err([
          @eval.CueError::new(
            Incomplete,
            "encoding/csv.Encode: rows must be a closed list",
          ),
        ])
      } else {
        l.elems
      }
    Top | Disjunction(_) =>
      return Err([
        @eval.CueError::new(
          Incomplete,
          "encoding/csv.Encode: incomplete rows argument",
        ),
      ])
    _ =>
      return Err([
        @eval.CueError::new(
          InvalidArg,
          "encoding/csv.Encode: expected list of lists",
        ),
      ])
  }
  let sb = StringBuilder()
  let mut out_bytes = 0
  for rval in row_vals {
    match budget.consume_step() {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    let r_resolved = @eval.resolve_default(
      rval,
      budget,
      validator=validate_builtin,
    )
    let r_inner = match r_resolved {
      Bottom(errs) => return Err(@eval.normalize_bottom_errors(errs))
      Constrained(inner, _) => inner
      other => other
    }
    let cells = match r_inner {
      List(rl) =>
        if rl.tail is Some(_) {
          return Err([
            @eval.CueError::new(
              Incomplete,
              "encoding/csv.Encode: row must be a closed list",
            ),
          ])
        } else {
          rl.elems
        }
      Top | Disjunction(_) =>
        return Err([
          @eval.CueError::new(
            Incomplete,
            "encoding/csv.Encode: incomplete row argument",
          ),
        ])
      _ =>
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "encoding/csv.Encode: each row must be a list of strings",
          ),
        ])
    }
    for j, cval in cells {
      if j > 0 {
        sb.write_char(',')
        out_bytes += 1
      }
      let c_resolved = @eval.resolve_default(
        cval,
        budget,
        validator=validate_builtin,
      )
      let c_inner = match c_resolved {
        Bottom(errs) => return Err(@eval.normalize_bottom_errors(errs))
        Constrained(inner, _) => inner
        other => other
      }
      let cell_str = match c_inner {
        String(s) => s
        Top | StringKind(_, _) | Disjunction(_) =>
          return Err([
            @eval.CueError::new(
              Incomplete,
              "encoding/csv.Encode: incomplete cell string",
            ),
          ])
        _ =>
          return Err([
            @eval.CueError::new(
              InvalidArg,
              "encoding/csv.Encode: cells must be strings",
            ),
          ])
      }
      let needs_quotes = cell_str.contains(",") ||
        cell_str.contains("\"") ||
        cell_str.contains("\n") ||
        cell_str.contains("\r")
      if needs_quotes {
        sb.write_char('"')
        out_bytes += 1
        for ch in cell_str {
          if ch == '"' {
            sb.write_string("\"\"")
            out_bytes += 2
          } else {
            sb.write_char(ch)
            out_bytes += enc_utf8_char_byte_len(ch)
          }
        }
        sb.write_char('"')
        out_bytes += 1
      } else {
        sb.write_string(cell_str)
        out_bytes += enc_utf8_string_byte_len(cell_str)
      }
      match budget.check_output_bytes(out_bytes) {
        Err(e) =>
          return Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
    }
    sb.write_char('\n')
    out_bytes += 1
    match budget.check_output_bytes(out_bytes) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
  }
  Ok(sb.to_string())
}

///|
/// Evaluates a call to a CUE `encoding/csv` standard library function (`Decode`, `Encode`).
pub fn eval_csv_call(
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
    "Decode" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/csv.Decode: expected 1 argument, got \{args.length()}",
          ),
        )
      }
      let text = match
        enc_expect_text("encoding/csv.Decode", args[0], budget) {
        Ok(s) => s
        Err(errs) => return Some(Bottom(errs))
      }
      match csv_decode_text(text, budget) {
        Ok(rows) => {
          let row_vals : Array[@eval.Value] = []
          for r in rows {
            row_vals.push(
              @eval.Value::List({
                elems: r.map(fn(s) { @eval.Value::String(s) }),
                tail: None,
              }),
            )
          }
          Some(@eval.Value::List({ elems: row_vals, tail: None, }))
        }
        Err(errs) => Some(Bottom(errs))
      }
    }
    "Encode" => {
      if args.length() != 1 {
        return Some(
          @eval.bottom_err(
            InvalidArg,
            "encoding/csv.Encode: expected 1 argument, got \{args.length()}",
          ),
        )
      }
      match csv_encode_rows(args[0], budget) {
        Ok(s) => Some(@eval.Value::String(s))
        Err(errs) => Some(Bottom(errs))
      }
    }
    _ => None
  }
}
