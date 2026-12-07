///|
#derive(Eq)
priv enum TagValueType {
  TagString
  TagInt
  TagNumber
  TagBool
}

///|
priv struct ParsedTagAttr {
  name : String
  tag_type : TagValueType
  shorts : Array[String]
}

///|
fn tag_trim_ws(s : String) -> String {
  let chars = s.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end &&
        (
          chars[start] == ' ' ||
          chars[start] == '\t' ||
          chars[start] == '\r' ||
          chars[start] == '\n'
        ) {
    start += 1
  }
  while end > start &&
        (
          chars[end - 1] == ' ' ||
          chars[end - 1] == '\t' ||
          chars[end - 1] == '\r' ||
          chars[end - 1] == '\n'
        ) {
    end -= 1
  }
  let sb = StringBuilder()
  for i in start..<end {
    sb.write_char(chars[i])
  }
  sb.to_string()
}

///|
fn parse_tag_attr_body(
  body : String,
  span : @syntax.Span,
) -> Result[ParsedTagAttr, CueError] {
  let parts = body.split(",").map(fn(v) { tag_trim_ws(v.to_owned()) }).collect()
  if parts.is_empty() || parts[0].is_empty() {
    return Err(
      CueError::new(InvalidArg, "@tag(...) requires a tag name", span~),
    )
  }
  let name = parts[0]
  if name.contains("=") || name.contains("|") {
    return Err(
      CueError::new(
        InvalidArg,
        "invalid tag name `\{name}` in @tag(...)",
        span~,
      ),
    )
  }
  let mut tag_type : TagValueType = TagString
  let mut seen_type = false
  let mut seen_short = false
  let shorts : Array[String] = []
  for i in 1..<parts.length() {
    let opt = parts[i]
    if opt.is_empty() {
      return Err(
        CueError::new(InvalidArg, "empty option in @tag(\{body})", span~),
      )
    }
    if opt.has_prefix("type=") {
      if seen_type {
        return Err(
          CueError::new(
            InvalidArg,
            "duplicate `type=` option in @tag(\{body})",
            span~,
          ),
        )
      }
      seen_type = true
      let tstr = tag_trim_ws(opt.clamped_view(start=5).to_owned())
      tag_type = match tstr {
        "string" => TagString
        "int" => TagInt
        "number" => TagNumber
        "bool" => TagBool
        _ =>
          return Err(
            CueError::new(
              InvalidArg,
              "unsupported @tag type `\{tstr}` (expected string, int, number, or bool)",
              span~,
            ),
          )
      }
    } else if opt.has_prefix("short=") {
      if seen_short {
        return Err(
          CueError::new(
            InvalidArg,
            "duplicate `short=` option in @tag(\{body})",
            span~,
          ),
        )
      }
      seen_short = true
      let raw_shorts = opt.clamped_view(start=6).to_owned()
      let items = raw_shorts.split("|").collect()
      if items.is_empty() {
        return Err(
          CueError::new(
            InvalidArg,
            "empty `short=` list in @tag(\{body})",
            span~,
          ),
        )
      }
      for item in items {
        let s = tag_trim_ws(item.to_owned())
        if s.is_empty() {
          return Err(
            CueError::new(
              InvalidArg,
              "empty shorthand entry in @tag(\{body})",
              span~,
            ),
          )
        }
        shorts.push(s)
      }
    } else {
      return Err(
        CueError::new(
          InvalidArg,
          "unsupported @tag option `\{opt}` (expected type=... or short=...)",
          span~,
        ),
      )
    }
  }
  Ok({ name, tag_type, shorts, })
}

///|
fn build_tag_injected_expr(
  raw : String,
  tag_type : TagValueType,
  tag_name : String,
  span : @syntax.Span,
) -> Result[@syntax.Expr, CueError] {
  match tag_type {
    TagString => Ok(@syntax.Expr::String(raw, span))
    TagBool =>
      match raw {
        "true" => Ok(@syntax.Expr::Bool(true, span))
        "false" => Ok(@syntax.Expr::Bool(false, span))
        _ =>
          Err(
            CueError::new(
              InvalidArg,
              "tag `\{tag_name}` expected bool (`true` or `false`), got `\{raw}`",
              span~,
            ),
          )
      }
    TagInt => {
      if raw.is_empty() || raw.contains(" ") || raw.contains("\t") {
        return Err(
          CueError::new(
            InvalidArg,
            "tag `\{tag_name}` expected int, got `\{raw}`",
            span~,
          ),
        )
      }
      let (neg, body) = if raw.has_prefix("-") {
        (true, raw.clamped_view(start=1).to_owned())
      } else if raw.has_prefix("+") {
        (false, raw.clamped_view(start=1).to_owned())
      } else {
        (false, raw)
      }
      match parse_int_literal(body) {
        Ok(_) => {
          let lit = @syntax.Expr::Int(body, span)
          if neg {
            Ok(@syntax.Expr::Unary(Minus, lit, span))
          } else {
            Ok(lit)
          }
        }
        Err(_) =>
          Err(
            CueError::new(
              InvalidArg,
              "tag `\{tag_name}` expected int, got `\{raw}`",
              span~,
            ),
          )
      }
    }
    TagNumber => {
      if raw.is_empty() || raw.contains(" ") || raw.contains("\t") {
        return Err(
          CueError::new(
            InvalidArg,
            "tag `\{tag_name}` expected number, got `\{raw}`",
            span~,
          ),
        )
      }
      let (neg, body) = if raw.has_prefix("-") {
        (true, raw.clamped_view(start=1).to_owned())
      } else if raw.has_prefix("+") {
        (false, raw.clamped_view(start=1).to_owned())
      } else {
        (false, raw)
      }
      match parse_int_literal(body) {
        Ok(_) => {
          let lit = @syntax.Expr::Int(body, span)
          return Ok(
            if neg {
              @syntax.Expr::Unary(Minus, lit, span)
            } else {
              lit
            },
          )
        }
        Err(_) => ()
      }
      match parse_decimal_literal(body) {
        Ok(_) => {
          let lit = @syntax.Expr::Float(body, span)
          Ok(if neg { @syntax.Expr::Unary(Minus, lit, span) } else { lit })
        }
        Err(_) =>
          Err(
            CueError::new(
              InvalidArg,
              "tag `\{tag_name}` expected number, got `\{raw}`",
              span~,
            ),
          )
      }
    }
  }
}

///|
fn resolve_tag_attr_exprs(
  attr : @syntax.Attribute,
  tags : Map[String, String?],
) -> Result[Array[@syntax.Expr], CueError] {
  let parsed = match parse_tag_attr_body(attr.body, attr.span) {
    Ok(p) => p
    Err(e) => return Err(e)
  }
  let injected : Array[@syntax.Expr] = []
  match tags.get(parsed.name) {
    Some(Some(raw)) =>
      match
        build_tag_injected_expr(raw, parsed.tag_type, parsed.name, attr.span) {
        Ok(e) => injected.push(e)
        Err(err) => return Err(err)
      }
    Some(None) =>
      if parsed.tag_type == TagBool {
        injected.push(@syntax.Expr::Bool(true, attr.span))
      } else if !parsed.shorts.contains(parsed.name) {
        return Err(
          CueError::new(
            InvalidArg,
            "tag `\{parsed.name}` requires a value (`-t \{parsed.name}=<value>`)",
            span=attr.span,
          ),
        )
      }
    None => ()
  }
  for sh in parsed.shorts {
    match tags.get(sh) {
      Some(None) =>
        match
          build_tag_injected_expr(sh, parsed.tag_type, parsed.name, attr.span) {
          Ok(e) => injected.push(e)
          Err(err) => return Err(err)
        }
      Some(Some(sh_val)) if sh == parsed.name => ignore(sh_val) // already handled above by `parsed.name` lookup
      _ => ()
    }
  }
  Ok(injected)
}

///|
fn rewrite_clause_with_tags(
  clause : @syntax.Clause,
  tags : Map[String, String?],
  budget : EvalBudget,
) -> Result[@syntax.Clause, CueError] {
  match clause {
    For(k_opt, v_name, src_expr, sp) =>
      match rewrite_expr_with_tags(src_expr, tags, budget) {
        Ok(ns) => Ok(For(k_opt, v_name, ns, sp))
        Err(e) => Err(e)
      }
    If(cond, sp) =>
      match rewrite_expr_with_tags(cond, tags, budget) {
        Ok(nc) => Ok(If(nc, sp))
        Err(e) => Err(e)
      }
    Let(name, val_expr, sp) =>
      match rewrite_expr_with_tags(val_expr, tags, budget) {
        Ok(nv) => Ok(Let(name, nv, sp))
        Err(e) => Err(e)
      }
  }
}

///|
fn rewrite_field_label_with_tags(
  fl : @syntax.FieldLabel,
  tags : Map[String, String?],
  budget : EvalBudget,
) -> Result[@syntax.FieldLabel, CueError] {
  let new_lbl : @syntax.Label = match fl.label {
    DynamicExpr(e, sp) =>
      match rewrite_expr_with_tags(e, tags, budget) {
        Ok(ne) => DynamicExpr(ne, sp)
        Err(err) => return Err(err)
      }
    DynamicInterp(parts, sp) => {
      let new_parts : Array[@syntax.StringInterpPart] = []
      for p in parts {
        match p {
          Text(s) => new_parts.push(Text(s))
          Expr(e) =>
            match rewrite_expr_with_tags(e, tags, budget) {
              Ok(ne) => new_parts.push(Expr(ne))
              Err(err) => return Err(err)
            }
        }
      }
      DynamicInterp(new_parts, sp)
    }
    Pattern(alias_opt, kexpr, sp) =>
      match rewrite_expr_with_tags(kexpr, tags, budget) {
        Ok(nk) => Pattern(alias_opt, nk, sp)
        Err(err) => return Err(err)
      }
    other => other
  }
  Ok({ ..fl, label: new_lbl, })
}

///|
fn rewrite_decl_with_tags(
  decl : @syntax.Decl,
  tags : Map[String, String?],
  budget : EvalBudget,
) -> Result[@syntax.Decl, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[@syntax.Decl, CueError] = match decl {
    Field(labels, rhs, attrs, sp) => {
      let new_labels : Array[@syntax.FieldLabel] = []
      let mut lbl_err : CueError? = None
      for fl in labels {
        match rewrite_field_label_with_tags(fl, tags, budget) {
          Ok(nfl) => new_labels.push(nfl)
          Err(e) => {
            lbl_err = Some(e)
            break
          }
        }
      }
      match lbl_err {
        Some(e) => Err(e)
        None =>
          match rewrite_expr_with_tags(rhs, tags, budget) {
            Err(e) => Err(e)
            Ok(new_rhs) => {
              let mut combined = new_rhs
              let mut tag_err : CueError? = None
              for attr in attrs {
                if attr.name == "tag" {
                  match resolve_tag_attr_exprs(attr, tags) {
                    Err(e) => {
                      tag_err = Some(e)
                      break
                    }
                    Ok(inj_list) =>
                      for inj in inj_list {
                        combined = @syntax.Expr::Binary(
                          And,
                          combined,
                          inj,
                          attr.span,
                        )
                      }
                  }
                }
              }
              match tag_err {
                Some(e) => Err(e)
                None => Ok(Field(new_labels, combined, attrs, sp))
              }
            }
          }
      }
    }
    Let(name, rhs, sp) =>
      match rewrite_expr_with_tags(rhs, tags, budget) {
        Ok(nr) => Ok(Let(name, nr, sp))
        Err(e) => Err(e)
      }
    Embed(expr, attrs, sp) =>
      match rewrite_expr_with_tags(expr, tags, budget) {
        Ok(ne) => Ok(Embed(ne, attrs, sp))
        Err(e) => Err(e)
      }
    Comprehension(clauses, body_decls, sp) => {
      let new_clauses : Array[@syntax.Clause] = []
      let mut cl_err : CueError? = None
      for cl in clauses {
        match rewrite_clause_with_tags(cl, tags, budget) {
          Ok(ncl) => new_clauses.push(ncl)
          Err(e) => {
            cl_err = Some(e)
            break
          }
        }
      }
      match cl_err {
        Some(e) => Err(e)
        None => {
          let new_decls : Array[@syntax.Decl] = []
          let mut dl_err : CueError? = None
          for d in body_decls {
            match rewrite_decl_with_tags(d, tags, budget) {
              Ok(nd) => new_decls.push(nd)
              Err(e) => {
                dl_err = Some(e)
                break
              }
            }
          }
          match dl_err {
            Some(e) => Err(e)
            None => Ok(Comprehension(new_clauses, new_decls, sp))
          }
        }
      }
    }
    Ellipsis(_) | Attribute(_) => Ok(decl)
  }
  budget.leave_depth()
  res
}

///|
fn rewrite_expr_with_tags(
  expr : @syntax.Expr,
  tags : Map[String, String?],
  budget : EvalBudget,
) -> Result[@syntax.Expr, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[@syntax.Expr, CueError] = match expr {
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_)
    | Ident(_, _, _) => Ok(expr)
    StringInterp(parts, sp) => {
      let new_parts : Array[@syntax.StringInterpPart] = []
      let mut err_opt : CueError? = None
      for p in parts {
        match p {
          Text(s) => new_parts.push(Text(s))
          Expr(e) =>
            match rewrite_expr_with_tags(e, tags, budget) {
              Ok(ne) => new_parts.push(Expr(ne))
              Err(er) => {
                err_opt = Some(er)
                break
              }
            }
        }
      }
      match err_opt {
        Some(er) => Err(er)
        None => Ok(StringInterp(new_parts, sp))
      }
    }
    BytesInterp(parts, sp) => {
      let new_parts : Array[@syntax.BytesInterpPart] = []
      let mut err_opt : CueError? = None
      for p in parts {
        match p {
          BytesChunk(bs) => new_parts.push(BytesChunk(bs))
          Expr(e) =>
            match rewrite_expr_with_tags(e, tags, budget) {
              Ok(ne) => new_parts.push(Expr(ne))
              Err(er) => {
                err_opt = Some(er)
                break
              }
            }
        }
      }
      match err_opt {
        Some(er) => Err(er)
        None => Ok(BytesInterp(new_parts, sp))
      }
    }
    Unary(op, inner, sp) =>
      match rewrite_expr_with_tags(inner, tags, budget) {
        Ok(ni) => Ok(Unary(op, ni, sp))
        Err(e) => Err(e)
      }
    Binary(op, l, r, sp) =>
      match rewrite_expr_with_tags(l, tags, budget) {
        Err(e) => Err(e)
        Ok(nl) =>
          match rewrite_expr_with_tags(r, tags, budget) {
            Err(e) => Err(e)
            Ok(nr) => Ok(Binary(op, nl, nr, sp))
          }
      }
    Struct(decls, sp) => {
      let new_decls : Array[@syntax.Decl] = []
      let mut err_opt : CueError? = None
      for d in decls {
        match rewrite_decl_with_tags(d, tags, budget) {
          Ok(nd) => new_decls.push(nd)
          Err(e) => {
            err_opt = Some(e)
            break
          }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => Ok(Struct(new_decls, sp))
      }
    }
    List(elems, tail_opt, has_ellip, sp) => {
      let new_elems : Array[@syntax.ListElem] = []
      let mut err_opt : CueError? = None
      for le in elems {
        match le {
          Expr(e) =>
            match rewrite_expr_with_tags(e, tags, budget) {
              Ok(ne) => new_elems.push(Expr(ne))
              Err(err) => {
                err_opt = Some(err)
                break
              }
            }
          Comprehension(clauses, body, csp) => {
            let ncs : Array[@syntax.Clause] = []
            for cl in clauses {
              match rewrite_clause_with_tags(cl, tags, budget) {
                Ok(ncl) => ncs.push(ncl)
                Err(err) => {
                  err_opt = Some(err)
                  break
                }
              }
            }
            if err_opt is Some(_) {
              break
            }
            match rewrite_expr_with_tags(body, tags, budget) {
              Ok(nb) => new_elems.push(Comprehension(ncs, nb, csp))
              Err(err) => {
                err_opt = Some(err)
                break
              }
            }
          }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None =>
          match tail_opt {
            None => Ok(List(new_elems, None, has_ellip, sp))
            Some(te) =>
              match rewrite_expr_with_tags(te, tags, budget) {
                Ok(nte) => Ok(List(new_elems, Some(nte), has_ellip, sp))
                Err(e) => Err(e)
              }
          }
      }
    }
    Selector(recv, lbl, sp) =>
      match rewrite_expr_with_tags(recv, tags, budget) {
        Ok(nr) => Ok(Selector(nr, lbl, sp))
        Err(e) => Err(e)
      }
    Index(recv, idx, sp) =>
      match rewrite_expr_with_tags(recv, tags, budget) {
        Err(e) => Err(e)
        Ok(nr) =>
          match rewrite_expr_with_tags(idx, tags, budget) {
            Err(e) => Err(e)
            Ok(ni) => Ok(Index(nr, ni, sp))
          }
      }
    Slice(recv, lo_opt, hi_opt, sp) =>
      match rewrite_expr_with_tags(recv, tags, budget) {
        Err(e) => Err(e)
        Ok(nr) => {
          let nlo = match lo_opt {
            None => None
            Some(lo) =>
              match rewrite_expr_with_tags(lo, tags, budget) {
                Ok(v) => Some(v)
                Err(e) => {
                  budget.leave_depth()
                  return Err(e)
                }
              }
          }
          let nhi = match hi_opt {
            None => None
            Some(hi) =>
              match rewrite_expr_with_tags(hi, tags, budget) {
                Ok(v) => Some(v)
                Err(e) => {
                  budget.leave_depth()
                  return Err(e)
                }
              }
          }
          Ok(Slice(nr, nlo, nhi, sp))
        }
      }
    Call(callee, args, sp) =>
      match rewrite_expr_with_tags(callee, tags, budget) {
        Err(e) => Err(e)
        Ok(nc) => {
          let nargs : Array[@syntax.Expr] = []
          let mut err_opt : CueError? = None
          for a in args {
            match rewrite_expr_with_tags(a, tags, budget) {
              Ok(na) => nargs.push(na)
              Err(e) => {
                err_opt = Some(e)
                break
              }
            }
          }
          match err_opt {
            Some(e) => Err(e)
            None => Ok(Call(nc, nargs, sp))
          }
        }
      }
    Paren(inner, sp) =>
      match rewrite_expr_with_tags(inner, tags, budget) {
        Ok(ni) => Ok(Paren(ni, sp))
        Err(e) => Err(e)
      }
    Alias(name, inner, sp) =>
      match rewrite_expr_with_tags(inner, tags, budget) {
        Ok(ni) => Ok(Alias(name, ni, sp))
        Err(e) => Err(e)
      }
  }
  budget.leave_depth()
  res
}

///|
fn is_build_ident_start(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_'
}

///|
fn is_build_ident_cont(ch : Char) -> Bool {
  is_build_ident_start(ch) || (ch >= '0' && ch <= '9')
}

///|
priv struct BuildIfParser {
  chars : Array[Char]
  mut pos : Int32
  tags : Map[String, String?]
  span : @syntax.Span
}

///|
fn BuildIfParser::skip_ws(self : BuildIfParser) -> Unit {
  while self.pos < self.chars.length() {
    let ch = self.chars[self.pos]
    if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {
      self.pos += 1
    } else {
      break
    }
  }
}

///|
fn BuildIfParser::consume_two(
  self : BuildIfParser,
  c1 : Char,
  c2 : Char,
) -> Bool {
  self.skip_ws()
  if self.pos + 1 < self.chars.length() &&
    self.chars[self.pos] == c1 &&
    self.chars[self.pos + 1] == c2 {
    self.pos += 2
    true
  } else {
    false
  }
}

///|
fn BuildIfParser::parse_ident(self : BuildIfParser) -> Result[Bool, CueError] {
  self.skip_ws()
  if self.pos >= self.chars.length() {
    return Err(
      CueError::new(
        InvalidArg,
        "unexpected end of @if(...) expression",
        span=self.span,
      ),
    )
  }
  let start = self.pos
  if !is_build_ident_start(self.chars[start]) {
    let ch = self.chars[start]
    return Err(
      CueError::new(
        InvalidArg,
        "unexpected character `\{ch}` in @if(...) expression",
        span=self.span,
      ),
    )
  }
  let sb = StringBuilder()
  sb.write_char(self.chars[self.pos])
  self.pos += 1
  while self.pos < self.chars.length() &&
        is_build_ident_cont(self.chars[self.pos]) {
    sb.write_char(self.chars[self.pos])
    self.pos += 1
  }
  let ident = sb.to_string()
  match self.tags.get(ident) {
    Some(None) => Ok(true)
    _ => Ok(false)
  }
}

///|
fn BuildIfParser::parse_unary(
  self : BuildIfParser,
  depth : Int32,
) -> Result[Bool, CueError] {
  if depth > 256 {
    return Err(
      CueError::new(
        InvalidArg,
        "@if(...) expression exceeds maximum nesting depth",
        span=self.span,
      ),
    )
  }
  self.skip_ws()
  if self.pos >= self.chars.length() {
    return Err(
      CueError::new(
        InvalidArg,
        "unexpected end of @if(...) expression",
        span=self.span,
      ),
    )
  }
  let ch = self.chars[self.pos]
  if ch == '!' {
    self.pos += 1
    match self.parse_unary(depth + 1) {
      Ok(v) => Ok(!v)
      Err(e) => Err(e)
    }
  } else if ch == '(' {
    self.pos += 1
    let inner = match self.parse_or(depth + 1) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    self.skip_ws()
    if self.pos >= self.chars.length() || self.chars[self.pos] != ')' {
      return Err(
        CueError::new(
          InvalidArg,
          "expected `)` in @if(...) expression",
          span=self.span,
        ),
      )
    }
    self.pos += 1
    Ok(inner)
  } else {
    self.parse_ident()
  }
}

///|
fn BuildIfParser::parse_and(
  self : BuildIfParser,
  depth : Int32,
) -> Result[Bool, CueError] {
  let mut lhs = match self.parse_unary(depth) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  while self.consume_two('&', '&') {
    let rhs = match self.parse_unary(depth) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    lhs = lhs && rhs
  }
  Ok(lhs)
}

///|
fn BuildIfParser::parse_or(
  self : BuildIfParser,
  depth : Int32,
) -> Result[Bool, CueError] {
  let mut lhs = match self.parse_and(depth) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  while self.consume_two('|', '|') {
    let rhs = match self.parse_and(depth) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    lhs = lhs || rhs
  }
  Ok(lhs)
}

///|
fn eval_build_if_expr(
  body : String,
  tags : Map[String, String?],
  span : @syntax.Span,
) -> Result[Bool, CueError] {
  let parser : BuildIfParser = { chars: body.to_array(), pos: 0, tags, span, }
  parser.skip_ws()
  if parser.pos >= parser.chars.length() {
    return Err(CueError::new(InvalidArg, "empty @if(...) expression", span~))
  }
  let res = match parser.parse_or(0) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  parser.skip_ws()
  if parser.pos < parser.chars.length() {
    let ch = parser.chars[parser.pos]
    return Err(
      CueError::new(
        InvalidArg,
        "unexpected character `\{ch}` in @if(...) expression",
        span~,
      ),
    )
  }
  Ok(res)
}

///|
fn collect_file_build_attrs(file : @syntax.File) -> Array[@syntax.Attribute] {
  let attrs : Array[@syntax.Attribute] = []
  for attr in file.pre_package_attrs {
    attrs.push(attr)
  }
  if file.package_clause is None && file.imports.is_empty() {
    for decl in file.decls {
      match decl {
        Attribute(attr) => attrs.push(attr)
        _ => break
      }
    }
  }
  attrs
}

///|
/// Evaluates file-level `@ignore(...)` and `@if(...)` build attributes against
/// `tags` to decide whether `file` should be included in evaluation.
pub fn should_include_file_for_tags(
  file : @syntax.File,
  tags : Map[String, String?],
) -> Result[Bool, CueError] {
  let attrs = collect_file_build_attrs(file)
  let if_attrs : Array[@syntax.Attribute] = []
  for attr in attrs {
    if attr.name == "ignore" {
      return Ok(false)
    }
    if attr.name == "if" {
      if_attrs.push(attr)
    }
  }
  if if_attrs.length() > 1 {
    return Err(
      CueError::new(
        InvalidArg,
        "multiple @if attributes",
        span=if_attrs[1].span,
      ),
    )
  }
  if if_attrs.is_empty() {
    return Ok(true)
  }
  eval_build_if_expr(if_attrs[0].body, tags, if_attrs[0].span)
}

///|
fn rewrite_file_with_tags(
  file : @syntax.File,
  tags : Map[String, String?],
  budget : EvalBudget,
) -> Result[@syntax.File, CueError] {
  if tags.is_empty() {
    return Ok(file)
  }
  let new_decls : Array[@syntax.Decl] = []
  for d in file.decls {
    match rewrite_decl_with_tags(d, tags, budget) {
      Ok(nd) => new_decls.push(nd)
      Err(e) => return Err(e)
    }
  }
  Ok({ ..file, decls: new_decls, })
}

///|
fn rewrite_files_with_tags(
  files : Array[@syntax.File],
  tags : Map[String, String?],
  budget : EvalBudget,
) -> Result[Array[@syntax.File], CueError] {
  if files.is_empty() {
    return Ok([])
  }
  let included : Array[@syntax.File] = []
  for f in files {
    match should_include_file_for_tags(f, tags) {
      Err(e) => return Err(e)
      Ok(true) => included.push(f)
      Ok(false) => ()
    }
  }
  if included.is_empty() {
    return Err(
      CueError::new(InvalidArg, "build constraints exclude all CUE files"),
    )
  }
  if tags.is_empty() {
    return Ok(included)
  }
  let out : Array[@syntax.File] = []
  for f in included {
    match rewrite_file_with_tags(f, tags, budget) {
      Ok(nf) => out.push(nf)
      Err(e) => return Err(e)
    }
  }
  Ok(out)
}
