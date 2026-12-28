///|
/// Maximum nesting depth permitted by the parser (chosen to guarantee safe
/// headroom even on Windows native debug builds with a 1 MB thread stack).
const MAX_PARSE_DEPTH : Int32 = 128

///|
priv suberror ParseFail {
  ParseFail(ParseError)
}

///|
priv struct Parser {
  tokens : Array[Token]
  mut pos : Int32
  mut depth : Int32
  mut last_height : Int32
}

///|
priv enum LabelOrExpr {
  FieldLabel(FieldLabel)
  Expr(Expr)
}

///|
fn Parser::new(tokens : Array[Token]) -> Parser {
  { tokens, pos: 0, depth: 0, last_height: 0, }
}

///|
fn Parser::current(self : Parser) -> Token {
  if self.pos < self.tokens.length() {
    self.tokens[self.pos]
  } else {
    self.tokens[self.tokens.length() - 1]
  }
}

///|
fn Parser::peek_at(self : Parser, delta : Int32) -> Token {
  let idx = self.pos + delta
  if idx >= 0 && idx < self.tokens.length() {
    self.tokens[idx]
  } else {
    self.tokens[self.tokens.length() - 1]
  }
}

///|
fn Parser::advance(self : Parser) -> Token {
  let tok = self.current()
  if self.pos + 1 < self.tokens.length() {
    self.pos += 1
  }
  tok
}

///|
fn can_auto_comma(kind : TokenKind) -> Bool {
  match kind {
    Ident(_)
    | DefIdent(_)
    | HiddenIdent(_)
    | HiddenDefIdent(_)
    | Bottom
    | Null
    | True
    | False
    | IntLit(_)
    | FloatLit(_)
    | StringLit(_)
    | BytesLit(_)
    | StringInterpEnd(_)
    | BytesInterpEnd(_)
    | RParen
    | RBracket
    | RBrace
    | Ellipsis
    | Question
    | Bang
    | Attribute(_, _) => true
    _ => false
  }
}

///|
fn is_contextual_keyword(kind : TokenKind) -> Bool {
  match kind {
    Package | Import | Let | For | In | If => true
    _ => false
  }
}

///|
fn Parser::has_implicit_comma_at(self : Parser, idx : Int32) -> Bool {
  if idx <= 0 || idx >= self.tokens.length() {
    return false
  }
  let prev = self.tokens[idx - 1]
  let curr = self.tokens[idx]
  if prev.span.end.line >= curr.span.start.line {
    return false
  }
  can_auto_comma(prev.kind) ||
  (
    is_contextual_keyword(prev.kind) &&
    idx >= 2 &&
    self.tokens[idx - 2].kind == Dot
  )
}

///|
fn Parser::has_implicit_comma(self : Parser) -> Bool {
  self.has_implicit_comma_at(self.pos)
}

///|
fn Parser::has_explicit_comma(self : Parser) -> Bool {
  self.current().kind == Comma && !self.has_implicit_comma()
}

///|
fn Parser::enter_depth(self : Parser, span : Span) -> Unit raise ParseFail {
  if self.depth >= MAX_PARSE_DEPTH {
    raise ParseFail({ kind: MaxDepthExceeded(MAX_PARSE_DEPTH), span, })
  }
  self.depth += 1
}

///|
fn Parser::leave_depth(self : Parser) -> Unit {
  if self.depth > 0 {
    self.depth -= 1
  }
}

///|
fn Parser::check_height(
  self : Parser,
  height : Int32,
  span : Span,
) -> Unit raise ParseFail {
  if self.depth + height > MAX_PARSE_DEPTH {
    raise ParseFail({ kind: MaxDepthExceeded(MAX_PARSE_DEPTH), span, })
  }
}

///|
fn describe_token(tok : Token) -> String {
  match tok.kind {
    Eof => "end of input"
    StringLit(_) => "string literal"
    BytesLit(_) => "bytes literal"
    StringInterpStart(_) | StringInterpMid(_) | StringInterpEnd(_) =>
      "string interpolation"
    BytesInterpStart(_) | BytesInterpMid(_) | BytesInterpEnd(_) =>
      "bytes interpolation"
    Attribute(name, _) => "'@\{name}(...)'"
    _ => "'\{tok.lexeme}'"
  }
}

///|
fn Parser::fail_unexpected(
  self : Parser,
  expected : String,
) -> Unit raise ParseFail {
  let tok = self.current()
  if tok.kind == Eof {
    raise ParseFail({ kind: UnexpectedEof(expected), span: tok.span, })
  } else {
    raise ParseFail({
      kind: UnexpectedToken(expected, describe_token(tok)),
      span: tok.span,
    })
  }
}

///|
fn Parser::expect(
  self : Parser,
  kind : TokenKind,
  expected : String,
) -> Token raise ParseFail {
  if self.current().kind == kind {
    self.advance()
  } else {
    self.fail_unexpected(expected)
    self.current()
  }
}

///|
fn Parser::consume_separator_or_end(
  self : Parser,
  end_kind : TokenKind,
  end_desc : String,
) -> Bool raise ParseFail {
  if self.current().kind == end_kind {
    return true
  }
  if self.has_explicit_comma() {
    let _ = self.advance()
    return self.current().kind == end_kind
  }
  if self.has_implicit_comma() {
    return false
  }
  if self.current().kind == Eof {
    raise ParseFail({
      kind: UnexpectedEof(end_desc),
      span: self.current().span,
    })
  }
  raise ParseFail({
    kind: UnexpectedToken("',' or \{end_desc}", describe_token(self.current())),
    span: self.current().span,
  })
}

///|
fn ident_label_from_token(tok : Token) -> (String, IdentKind)? {
  match tok.kind {
    Ident(name) => Some((name, Regular))
    DefIdent(name) => Some((name, Def))
    HiddenIdent(name) => Some((name, Hidden))
    HiddenDefIdent(name) => Some((name, HiddenDef))
    Null => Some(("null", Regular))
    True => Some(("true", Regular))
    False => Some(("false", Regular))
    Package => Some(("package", Regular))
    Import => Some(("import", Regular))
    Let => Some(("let", Regular))
    For => Some(("for", Regular))
    In => Some(("in", Regular))
    If => Some(("if", Regular))
    _ => None
  }
}

///|
/// Checks whether token index `idx` starts a label constraint/colon sequence
/// (`:` or `?:` or `!:`) without an intervening implicit comma.
fn Parser::is_label_suffix_at(self : Parser, idx : Int32) -> Bool {
  if idx >= self.tokens.length() || self.has_implicit_comma_at(idx) {
    return false
  }
  let tok = self.tokens[idx]
  if idx > 0 &&
    is_contextual_keyword(self.tokens[idx - 1].kind) &&
    self.tokens[idx - 1].span.end.line < tok.span.start.line {
    return false
  }
  match tok.kind {
    Colon => true
    Question | Bang => {
      let next_idx = idx + 1
      next_idx < self.tokens.length() &&
      !self.has_implicit_comma_at(next_idx) &&
      self.tokens[next_idx].kind == Colon
    }
    _ => false
  }
}

///|
fn Parser::is_package_clause_start(self : Parser) -> Bool {
  self.current().kind == Package && !self.is_label_suffix_at(self.pos + 1)
}

///|
fn Parser::is_import_decl_start(self : Parser) -> Bool {
  self.current().kind == Import && !self.is_label_suffix_at(self.pos + 1)
}

///|
fn Parser::is_let_decl_start(self : Parser) -> Bool {
  self.current().kind == Let && !self.is_label_suffix_at(self.pos + 1)
}

///|
fn Parser::is_comprehension_start(self : Parser) -> Bool {
  (self.current().kind == For || self.current().kind == If) &&
  !self.is_label_suffix_at(self.pos + 1)
}

///|
fn Parser::parse_label_constraint_and_colon(
  self : Parser,
) -> (FieldConstraint, Position?) raise ParseFail {
  if self.has_implicit_comma() {
    self.fail_unexpected("':'")
  }
  let (constraint, constraint_end) = match self.current().kind {
    Question => {
      let q = self.advance()
      (FieldConstraint::Optional, Some(q.span.end))
    }
    Bang => {
      let b = self.advance()
      (FieldConstraint::Required, Some(b.span.end))
    }
    _ => (FieldConstraint::Normal, None)
  }
  if self.has_implicit_comma() {
    self.fail_unexpected("':'")
  }
  let _ = self.expect(Colon, "':'")
  (constraint, constraint_end)
}

///|
fn Parser::parse_trailing_attributes(self : Parser) -> Array[Attribute] {
  let attrs : Array[Attribute] = []
  while !self.has_implicit_comma() {
    match self.current().kind {
      Attribute(name, body) => {
        let tok = self.advance()
        attrs.push({ name, body, span: tok.span, })
      }
      _ => break
    }
  }
  attrs
}

///|
fn Parser::parse_package_clause(self : Parser) -> PackageClause raise ParseFail {
  let pkg_tok = self.advance()
  if self.has_implicit_comma() {
    raise ParseFail({
      kind: InvalidPackage("expected package identifier"),
      span: self.current().span,
    })
  }
  match self.current().kind {
    Ident("_") =>
      raise ParseFail({
        kind: InvalidPackage("package name cannot be '_'"),
        span: self.current().span,
      })
    Ident(name) => {
      let name_tok = self.advance()
      { name, span: { start: pkg_tok.span.start, end: name_tok.span.end, }, }
    }
    _ =>
      raise ParseFail({
        kind: InvalidPackage("expected package identifier"),
        span: self.current().span,
      })
  }
}

///|
fn Parser::parse_import_spec(self : Parser) -> ImportSpec raise ParseFail {
  match self.current().kind {
    StringLit(path) => {
      let tok = self.advance()
      { alias_name: None, path, span: tok.span, }
    }
    Ident("_") =>
      raise ParseFail({
        kind: InvalidImport("import alias cannot be '_'"),
        span: self.current().span,
      })
    Ident(alias_name) => {
      let alias_tok = self.advance()
      if self.has_implicit_comma() {
        raise ParseFail({
          kind: InvalidImport("expected string literal for import path"),
          span: self.current().span,
        })
      }
      match self.current().kind {
        StringLit(path) => {
          let path_tok = self.advance()
          {
            alias_name: Some(alias_name),
            path,
            span: { start: alias_tok.span.start, end: path_tok.span.end, },
          }
        }
        _ =>
          raise ParseFail({
            kind: InvalidImport("expected string literal for import path"),
            span: self.current().span,
          })
      }
    }
    _ =>
      raise ParseFail({
        kind: InvalidImport("expected import path or alias"),
        span: self.current().span,
      })
  }
}

///|
fn Parser::parse_import_decl(self : Parser) -> ImportDecl raise ParseFail {
  let import_tok = self.advance()
  if self.current().kind == LParen {
    let _ = self.advance()
    let specs : Array[ImportSpec] = []
    while self.current().kind != RParen {
      if self.current().kind == Eof {
        raise ParseFail({
          kind: UnexpectedEof("')'"),
          span: self.current().span,
        })
      }
      specs.push(self.parse_import_spec())
      if self.consume_separator_or_end(RParen, "')'") {
        break
      }
    }
    let rparen = self.expect(RParen, "')'")
    {
      grouped: true,
      specs,
      span: { start: import_tok.span.start, end: rparen.span.end, },
    }
  } else {
    let spec = self.parse_import_spec()
    {
      grouped: false,
      specs: [spec],
      span: { start: import_tok.span.start, end: spec.span.end, },
    }
  }
}

///|
fn Parser::parse_let_binding(
  self : Parser,
) -> (String, Expr, Span) raise ParseFail {
  let let_tok = self.advance()
  let name = match self.current().kind {
    Ident("_") =>
      raise ParseFail({
        kind: UnexpectedToken("identifier", "'_'"),
        span: self.current().span,
      })
    Ident(n) => {
      let _ = self.advance()
      n
    }
    _ => {
      self.fail_unexpected("identifier")
      ""
    }
  }
  if self.has_implicit_comma() {
    self.fail_unexpected("'='")
  }
  let _ = self.expect(Assign, "'='")
  let value = self.parse_binary_expr(1)
  (name, value, { start: let_tok.span.start, end: value.span().end, })
}

///|
fn Parser::parse_for_clause(self : Parser) -> Clause raise ParseFail {
  let for_tok = self.advance()
  let first_ident = match self.current().kind {
    Ident(name) => {
      let _ = self.advance()
      name
    }
    _ => {
      self.fail_unexpected("identifier")
      ""
    }
  }
  let (key_opt, val_name) = if self.has_explicit_comma() {
    let _ = self.advance()
    let second_ident = match self.current().kind {
      Ident(name) => {
        let _ = self.advance()
        name
      }
      _ => {
        self.fail_unexpected("identifier")
        ""
      }
    }
    (Some(first_ident), second_ident)
  } else {
    (None, first_ident)
  }
  if self.has_implicit_comma() {
    self.fail_unexpected("'in'")
  }
  let _ = self.expect(In, "'in'")
  let iter = self.parse_binary_expr(1)
  Clause::For(key_opt, val_name, iter, {
    start: for_tok.span.start,
    end: iter.span().end,
  })
}

///|
fn Parser::parse_clauses(self : Parser) -> Array[Clause] raise ParseFail {
  let clauses : Array[Clause] = []
  let mut max_h = 0
  while true {
    match self.current().kind {
      For => {
        clauses.push(self.parse_for_clause())
        if self.last_height > max_h {
          max_h = self.last_height
        }
      }
      If => {
        let if_tok = self.advance()
        let cond = self.parse_binary_expr(1)
        if self.last_height > max_h {
          max_h = self.last_height
        }
        clauses.push(
          Clause::If(cond, { start: if_tok.span.start, end: cond.span().end, }),
        )
      }
      Let => {
        let (name, value, span) = self.parse_let_binding()
        if self.last_height > max_h {
          max_h = self.last_height
        }
        clauses.push(Clause::Let(name, value, span))
      }
      _ => break
    }
    match self.current().kind {
      For | If | Let => ()
      Comma if self.has_explicit_comma() =>
        match self.peek_at(1).kind {
          For | If | Let => {
            let _ = self.advance()
          }
          _ => break
        }
      _ => break
    }
  }
  self.last_height = max_h
  clauses
}

///|
fn Parser::parse_struct_body(
  self : Parser,
) -> (Array[Decl], Span) raise ParseFail {
  let lbrace = self.expect(LBrace, "'{'")
  self.enter_depth(lbrace.span)
  errdefer self.leave_depth()
  let decls : Array[Decl] = []
  let mut max_h = 0
  while self.current().kind != RBrace {
    if self.current().kind == Eof {
      raise ParseFail({ kind: UnexpectedEof("'}'"), span: self.current().span, })
    }
    decls.push(self.parse_decl())
    if self.last_height > max_h {
      max_h = self.last_height
    }
    if self.consume_separator_or_end(RBrace, "'}'") {
      break
    }
  }
  let rbrace = self.expect(RBrace, "'}'")
  self.leave_depth()
  let h = max_h + 1
  self.check_height(h, lbrace.span)
  self.last_height = h
  (decls, { start: lbrace.span.start, end: rbrace.span.end, })
}

///|
fn Parser::finish_primary_as_expr(
  self : Parser,
  primary : Expr,
  alias_opt : (String, Position)?,
) -> Expr raise ParseFail {
  let post = self.parse_postfix(primary)
  let full = self.parse_binary_rhs(post, 1)
  match alias_opt {
    Some((alias_name, alias_start)) => {
      let span : Span = { start: alias_start, end: full.span().end, }
      let h = self.last_height + 1
      self.check_height(h, span)
      self.last_height = h
      Expr::Alias(alias_name, full, span)
    }
    None => full
  }
}

///|
fn make_field_label(
  alias_opt : (String, Position)?,
  label : Label,
  constraint : FieldConstraint,
  constraint_end : Position?,
) -> FieldLabel {
  let (alias_name, start) = match alias_opt {
    Some((name, pos)) => (Some(name), pos)
    None => (None, label.span().start)
  }
  let end = match constraint_end {
    Some(pos) => pos
    None => label.span().end
  }
  { alias_name, label, constraint, span: { start, end, }, }
}

///|
fn Parser::parse_interp_label_or_expr(
  self : Parser,
  alias_opt : (String, Position)?,
) -> LabelOrExpr raise ParseFail {
  let (parts, interp_span) = self.parse_string_interp_parts()
  if self.is_label_suffix_at(self.pos) {
    let (constraint, constraint_end) = self.parse_label_constraint_and_colon()
    let label = Label::DynamicInterp(parts, interp_span)
    LabelOrExpr::FieldLabel(
      make_field_label(alias_opt, label, constraint, constraint_end),
    )
  } else {
    LabelOrExpr::Expr(
      self.finish_primary_as_expr(
        Expr::StringInterp(parts, interp_span),
        alias_opt,
      ),
    )
  }
}

///|
fn Parser::parse_paren_label_or_expr(
  self : Parser,
  alias_opt : (String, Position)?,
) -> LabelOrExpr raise ParseFail {
  let (inner, paren_span) = self.parse_paren_inner()
  if self.is_label_suffix_at(self.pos) {
    let (constraint, constraint_end) = self.parse_label_constraint_and_colon()
    let label = Label::DynamicExpr(inner, paren_span)
    LabelOrExpr::FieldLabel(
      make_field_label(alias_opt, label, constraint, constraint_end),
    )
  } else {
    LabelOrExpr::Expr(
      self.finish_primary_as_expr(Expr::Paren(inner, paren_span), alias_opt),
    )
  }
}

///|
fn Parser::parse_bracket_label_or_expr(
  self : Parser,
  alias_opt : (String, Position)?,
) -> LabelOrExpr raise ParseFail {
  let list_expr = self.parse_list_expr()
  if !self.has_implicit_comma() {
    if self.current().kind == Colon {
      let _ = self.advance()
      let label = match list_expr {
        Expr::List(elems, None, false, list_span) if elems.length() == 1 =>
          match elems[0] {
            ListElem::Expr(Expr::Alias(pat_alias, pat_expr, _)) =>
              Label::Pattern(Some(pat_alias), pat_expr, list_span)
            ListElem::Expr(pat_expr) =>
              Label::Pattern(None, pat_expr, list_span)
            ListElem::Comprehension(_, _, _) =>
              raise ParseFail({
                kind: InvalidLabel(
                  "pattern label cannot contain a comprehension",
                ),
                span: list_span,
              })
          }
        _ =>
          raise ParseFail({
            kind: InvalidLabel("pattern label must contain a single expression"),
            span: list_expr.span(),
          })
      }
      return LabelOrExpr::FieldLabel(
        make_field_label(alias_opt, label, Normal, None),
      )
    } else if (self.current().kind == Question || self.current().kind == Bang) &&
      !self.has_implicit_comma_at(self.pos + 1) &&
      self.peek_at(1).kind == Colon {
      raise ParseFail({
        kind: InvalidLabel("pattern constraint label cannot have '?' or '!'"),
        span: self.current().span,
      })
    }
  }
  LabelOrExpr::Expr(self.finish_primary_as_expr(list_expr, alias_opt))
}

///|
fn Parser::parse_optional_alias_prefix(self : Parser) -> (String, Position)? {
  match self.current().kind {
    Ident(name) if name != "_" &&
      !self.has_implicit_comma_at(self.pos + 1) &&
      self.peek_at(1).kind == Assign => {
      let tok = self.advance()
      let _ = self.advance()
      Some((name, tok.span.start))
    }
    _ => None
  }
}

///|
fn Parser::try_parse_simple_field_label(
  self : Parser,
  alias_opt : (String, Position)?,
) -> FieldLabel? raise ParseFail {
  if ident_label_from_token(self.current()) is Some((name, kind)) &&
    self.is_label_suffix_at(self.pos + 1) {
    let tok = self.advance()
    if name == "_" || name.has_prefix("__") {
      raise ParseFail({
        kind: InvalidLabel(
          if name == "_" {
            "cannot use _ as label"
          } else {
            "identifiers starting with '__' are reserved"
          },
        ),
        span: tok.span,
      })
    }
    let (constraint, constraint_end) = self.parse_label_constraint_and_colon()
    self.last_height = 0
    return Some(
      make_field_label(
        alias_opt,
        Label::Ident(name, kind, tok.span),
        constraint,
        constraint_end,
      ),
    )
  }
  if self.current().kind is StringLit(text) &&
    self.is_label_suffix_at(self.pos + 1) {
    let tok = self.advance()
    let (constraint, constraint_end) = self.parse_label_constraint_and_colon()
    self.last_height = 0
    return Some(
      make_field_label(
        alias_opt,
        Label::StringLit(text, tok.span),
        constraint,
        constraint_end,
      ),
    )
  }
  None
}

///|
fn wrap_optional_alias(alias_opt : (String, Position)?, expr : Expr) -> Expr {
  match alias_opt {
    Some((alias_name, alias_start)) =>
      Expr::Alias(alias_name, expr, {
        start: alias_start,
        end: expr.span().end,
      })
    None => expr
  }
}

///|
fn Parser::parse_label_or_expr(self : Parser) -> LabelOrExpr raise ParseFail {
  let alias_opt = self.parse_optional_alias_prefix()
  if self.try_parse_simple_field_label(alias_opt) is Some(fl) {
    return LabelOrExpr::FieldLabel(fl)
  }
  match self.current().kind {
    StringInterpStart(_) => self.parse_interp_label_or_expr(alias_opt)
    LParen => self.parse_paren_label_or_expr(alias_opt)
    LBracket => self.parse_bracket_label_or_expr(alias_opt)
    _ => {
      let inner = self.parse_binary_expr(1)
      let wrapped = wrap_optional_alias(alias_opt, inner)
      if alias_opt is Some(_) {
        let h = self.last_height + 1
        self.check_height(h, wrapped.span())
        self.last_height = h
      }
      LabelOrExpr::Expr(wrapped)
    }
  }
}

///|
fn Parser::finish_field_decl(
  self : Parser,
  labels : Array[FieldLabel],
  value : Expr,
) -> Decl raise ParseFail {
  if !self.has_implicit_comma() && self.current().kind == Colon {
    raise ParseFail({
      kind: InvalidLabel("invalid field label"),
      span: value.span(),
    })
  }
  let attrs = self.parse_trailing_attributes()
  let end = if attrs.is_empty() {
    value.span().end
  } else {
    attrs[attrs.length() - 1].span.end
  }
  Decl::Field(labels, value, attrs, { start: labels[0].span.start, end, })
}

///|
fn Parser::parse_field_rest(
  self : Parser,
  first_label : FieldLabel,
) -> Decl raise ParseFail {
  let labels : Array[FieldLabel] = [first_label]
  let mut max_h = self.last_height
  while true {
    if self.current().kind == LBrace {
      let val = self.parse_binary_expr(1)
      if self.last_height > max_h {
        max_h = self.last_height
      }
      self.last_height = max_h
      return self.finish_field_decl(labels, val)
    }
    match self.parse_label_or_expr() {
      LabelOrExpr::FieldLabel(next_label) => {
        if self.last_height > max_h {
          max_h = self.last_height
        }
        labels.push(next_label)
      }
      LabelOrExpr::Expr(expr) => {
        if self.last_height > max_h {
          max_h = self.last_height
        }
        self.last_height = max_h
        return self.finish_field_decl(labels, expr)
      }
    }
  }
  self.last_height = max_h
  self.finish_field_decl(labels, Expr::Null(first_label.span))
}

///|
fn Parser::parse_comprehension_decl(self : Parser) -> Decl raise ParseFail {
  let start_span = self.current().span
  self.enter_depth(start_span)
  errdefer self.leave_depth()
  let clauses = self.parse_clauses()
  let clauses_h = self.last_height
  let (body_decls, body_span) = self.parse_struct_body()
  let body_h = self.last_height
  self.leave_depth()
  let h = (if clauses_h > body_h { clauses_h } else { body_h }) + 1
  self.check_height(h, start_span)
  self.last_height = h
  Decl::Comprehension(clauses, body_decls, {
    start: clauses[0].span().start,
    end: body_span.end,
  })
}

///|
fn Parser::finish_embed_decl(
  self : Parser,
  expr : Expr,
) -> Decl raise ParseFail {
  if !self.has_implicit_comma() && self.current().kind == Colon {
    raise ParseFail({
      kind: InvalidLabel("invalid field label"),
      span: expr.span(),
    })
  }
  let attrs = self.parse_trailing_attributes()
  let end = if attrs.is_empty() {
    expr.span().end
  } else {
    attrs[attrs.length() - 1].span.end
  }
  Decl::Embed(expr, attrs, { start: expr.span().start, end, })
}

///|
fn Parser::parse_decl(self : Parser) -> Decl raise ParseFail {
  match self.current().kind {
    Ellipsis => {
      self.last_height = 0
      return Decl::Ellipsis(self.advance().span)
    }
    Attribute(name, body) => {
      let tok = self.advance()
      self.last_height = 0
      return Decl::Attribute({ name, body, span: tok.span, })
    }
    _ => ()
  }
  if self.is_let_decl_start() {
    let (name, value, span) = self.parse_let_binding()
    return Decl::Let(name, value, span)
  }
  if self.is_comprehension_start() {
    return self.parse_comprehension_decl()
  }
  match self.parse_label_or_expr() {
    LabelOrExpr::FieldLabel(first_label) => self.parse_field_rest(first_label)
    LabelOrExpr::Expr(expr) => self.finish_embed_decl(expr)
  }
}

///|
fn Parser::parse_alias_expr(self : Parser) -> Expr raise ParseFail {
  match self.current().kind {
    Ident(name) if name != "_" &&
      !self.has_implicit_comma_at(self.pos + 1) &&
      self.peek_at(1).kind == Assign => {
      let tok = self.advance()
      let _ = self.advance()
      let inner = self.parse_binary_expr(1)
      let span : Span = { start: tok.span.start, end: inner.span().end, }
      let h = self.last_height + 1
      self.check_height(h, span)
      self.last_height = h
      Expr::Alias(name, inner, span)
    }
    _ => self.parse_binary_expr(1)
  }
}

///|
fn Parser::peek_binary_op(self : Parser) -> (BinaryOp, Int32)? {
  if self.has_implicit_comma() {
    return None
  }
  match self.current().kind {
    Or => Some((BinaryOp::Or, 1))
    And => Some((BinaryOp::And, 2))
    Lor => Some((BinaryOp::Lor, 3))
    Land => Some((BinaryOp::Land, 4))
    Eq => Some((BinaryOp::Eq, 5))
    Neq => Some((BinaryOp::Neq, 5))
    Lt => Some((BinaryOp::Lt, 5))
    Le => Some((BinaryOp::Le, 5))
    Gt => Some((BinaryOp::Gt, 5))
    Ge => Some((BinaryOp::Ge, 5))
    Match => Some((BinaryOp::Match, 5))
    NotMatch => Some((BinaryOp::NotMatch, 5))
    Plus => Some((BinaryOp::Add, 6))
    Minus => Some((BinaryOp::Sub, 6))
    Star => Some((BinaryOp::Mul, 7))
    Slash => Some((BinaryOp::QuoSlash, 7))
    Ident(word) if word == "div" ||
      word == "mod" ||
      word == "quo" ||
      word == "rem" =>
      if self.is_label_suffix_at(self.pos + 1) {
        None
      } else {
        match word {
          "div" => Some((BinaryOp::Div, 7))
          "mod" => Some((BinaryOp::Mod, 7))
          "quo" => Some((BinaryOp::Quo, 7))
          _ => Some((BinaryOp::Rem, 7))
        }
      }
    _ => None
  }
}

///|
fn Parser::parse_binary_expr(
  self : Parser,
  min_prec : Int32,
) -> Expr raise ParseFail {
  let lhs = self.parse_unary()
  self.parse_binary_rhs(lhs, min_prec)
}

///|
fn Parser::parse_binary_rhs(
  self : Parser,
  initial_lhs : Expr,
  min_prec : Int32,
) -> Expr raise ParseFail {
  let mut lhs = initial_lhs
  let mut chain_depth = self.last_height
  while true {
    match self.peek_binary_op() {
      Some((op, prec)) if prec >= min_prec => {
        let op_tok = self.advance()
        self.check_height(chain_depth + 1, op_tok.span)
        let (rhs, rhs_h) = {
          self.enter_depth(op_tok.span)
          errdefer self.leave_depth()
          let inner = self.parse_binary_expr(prec + 1)
          let inner_h = self.last_height
          self.leave_depth()
          (inner, inner_h)
        }
        let next_depth = (if chain_depth > rhs_h { chain_depth } else { rhs_h }) +
          1
        self.check_height(next_depth, op_tok.span)
        chain_depth = next_depth
        lhs = Expr::Binary(op, lhs, rhs, {
          start: lhs.span().start,
          end: rhs.span().end,
        })
      }
      _ => break
    }
  }
  self.last_height = chain_depth
  lhs
}

///|
fn unary_op_from_token(kind : TokenKind) -> UnaryOp? {
  match kind {
    Plus => Some(UnaryOp::Plus)
    Minus => Some(UnaryOp::Minus)
    Bang => Some(UnaryOp::Not)
    Star => Some(UnaryOp::Default)
    Lt => Some(UnaryOp::Lt)
    Le => Some(UnaryOp::Le)
    Gt => Some(UnaryOp::Gt)
    Ge => Some(UnaryOp::Ge)
    Neq => Some(UnaryOp::Neq)
    Match => Some(UnaryOp::Match)
    NotMatch => Some(UnaryOp::NotMatch)
    _ => None
  }
}

///|
fn Parser::parse_unary(self : Parser) -> Expr raise ParseFail {
  match unary_op_from_token(self.current().kind) {
    Some(op) => {
      let op_tok = self.advance()
      self.enter_depth(op_tok.span)
      errdefer self.leave_depth()
      let operand = self.parse_unary()
      let operand_h = self.last_height
      self.leave_depth()
      let h = operand_h + 1
      self.check_height(h, op_tok.span)
      self.last_height = h
      Expr::Unary(op, operand, {
        start: op_tok.span.start,
        end: operand.span().end,
      })
    }
    None => self.parse_postfix(self.parse_primary())
  }
}

///|
fn Parser::parse_selector_suffix(
  self : Parser,
  target : Expr,
) -> Expr raise ParseFail {
  let _ = self.advance() // consume '.'
  let (sel_label, end_pos) = match self.current().kind {
    StringLit(text) => {
      let tok = self.advance()
      (SelectorLabel::StringLit(text), tok.span.end)
    }
    _ =>
      match ident_label_from_token(self.current()) {
        Some((name, kind)) => {
          let tok = self.advance()
          (SelectorLabel::Ident(name, kind), tok.span.end)
        }
        None => {
          self.fail_unexpected("selector label")
          (SelectorLabel::StringLit(""), target.span().end)
        }
      }
  }
  Expr::Selector(target, sel_label, {
    start: target.span().start,
    end: end_pos,
  })
}

///|
fn Parser::parse_index_or_slice_suffix(
  self : Parser,
  target : Expr,
) -> Expr raise ParseFail {
  let lbracket = self.advance()
  self.enter_depth(lbracket.span)
  errdefer self.leave_depth()
  if self.current().kind == RBracket {
    raise ParseFail({
      kind: InvalidExpr("empty index expression"),
      span: lbracket.span,
    })
  }
  let mut inner_h = 0
  let res = if self.current().kind == Colon {
    let _ = self.advance()
    if self.current().kind == RBracket {
      let rbracket = self.advance()
      Expr::Slice(target, None, None, {
        start: target.span().start,
        end: rbracket.span.end,
      })
    } else if self.current().kind == Colon {
      raise ParseFail({ kind: InvalidSlice, span: self.current().span, })
    } else {
      let hi = self.parse_binary_expr(1)
      inner_h = self.last_height
      if self.current().kind == Colon {
        raise ParseFail({ kind: InvalidSlice, span: self.current().span, })
      }
      let rbracket = self.expect(RBracket, "']'")
      Expr::Slice(target, None, Some(hi), {
        start: target.span().start,
        end: rbracket.span.end,
      })
    }
  } else {
    let first = self.parse_binary_expr(1)
    let first_h = self.last_height
    if self.current().kind == Colon {
      let _ = self.advance()
      if self.current().kind == RBracket {
        inner_h = first_h
        let rbracket = self.advance()
        Expr::Slice(target, Some(first), None, {
          start: target.span().start,
          end: rbracket.span.end,
        })
      } else if self.current().kind == Colon {
        raise ParseFail({ kind: InvalidSlice, span: self.current().span, })
      } else {
        let hi = self.parse_binary_expr(1)
        let hi_h = self.last_height
        inner_h = if first_h > hi_h { first_h } else { hi_h }
        if self.current().kind == Colon {
          raise ParseFail({ kind: InvalidSlice, span: self.current().span, })
        }
        let rbracket = self.expect(RBracket, "']'")
        Expr::Slice(target, Some(first), Some(hi), {
          start: target.span().start,
          end: rbracket.span.end,
        })
      }
    } else {
      inner_h = first_h
      let rbracket = self.expect(RBracket, "']'")
      Expr::Index(target, first, {
        start: target.span().start,
        end: rbracket.span.end,
      })
    }
  }
  self.leave_depth()
  self.last_height = inner_h
  res
}

///|
fn Parser::parse_call_suffix(
  self : Parser,
  callee : Expr,
) -> Expr raise ParseFail {
  let lparen = self.advance()
  self.enter_depth(lparen.span)
  errdefer self.leave_depth()
  let args : Array[Expr] = []
  let mut max_arg_h = 0
  while self.current().kind != RParen {
    if self.current().kind == Eof {
      raise ParseFail({ kind: UnexpectedEof("')'"), span: self.current().span, })
    }
    args.push(self.parse_binary_expr(1))
    if self.last_height > max_arg_h {
      max_arg_h = self.last_height
    }
    if self.consume_separator_or_end(RParen, "')'") {
      break
    }
  }
  let rparen = self.expect(RParen, "')'")
  self.leave_depth()
  self.last_height = max_arg_h
  Expr::Call(callee, args, { start: callee.span().start, end: rparen.span.end, })
}

///|
fn Parser::parse_postfix(self : Parser, initial : Expr) -> Expr raise ParseFail {
  let mut expr = initial
  let mut chain_depth = self.last_height
  while !self.has_implicit_comma() {
    match self.current().kind {
      Dot => {
        let dot_span = self.current().span
        let next_depth = chain_depth + 1
        self.check_height(next_depth, dot_span)
        expr = self.parse_selector_suffix(expr)
        chain_depth = next_depth
      }
      LBracket => {
        let lbracket_span = self.current().span
        self.check_height(chain_depth + 1, lbracket_span)
        expr = self.parse_index_or_slice_suffix(expr)
        let inner_h = self.last_height
        let next_depth = (if chain_depth > inner_h {
            chain_depth
          } else {
            inner_h
          }) +
          1
        self.check_height(next_depth, lbracket_span)
        chain_depth = next_depth
      }
      LParen => {
        let lparen_span = self.current().span
        self.check_height(chain_depth + 1, lparen_span)
        expr = self.parse_call_suffix(expr)
        let inner_h = self.last_height
        let next_depth = (if chain_depth > inner_h {
            chain_depth
          } else {
            inner_h
          }) +
          1
        self.check_height(next_depth, lparen_span)
        chain_depth = next_depth
      }
      _ => break
    }
  }
  self.last_height = chain_depth
  expr
}

///|
fn Parser::parse_string_interp_parts(
  self : Parser,
) -> (Array[StringInterpPart], Span) raise ParseFail {
  let start_tok = self.advance()
  let first_text = match start_tok.kind {
    StringInterpStart(text) => text
    _ => {
      self.fail_unexpected("string interpolation")
      ""
    }
  }
  self.enter_depth(start_tok.span)
  errdefer self.leave_depth()
  let parts : Array[StringInterpPart] = []
  if !first_text.is_empty() {
    parts.push(StringInterpPart::Text(first_text))
  }
  let mut end_pos = start_tok.span.end
  let mut max_h = 0
  while true {
    parts.push(StringInterpPart::Expr(self.parse_binary_expr(1)))
    if self.last_height > max_h {
      max_h = self.last_height
    }
    match self.current().kind {
      StringInterpMid(chunk) => {
        let _ = self.advance()
        if !chunk.is_empty() {
          parts.push(StringInterpPart::Text(chunk))
        }
      }
      StringInterpEnd(chunk) => {
        let end_tok = self.advance()
        if !chunk.is_empty() {
          parts.push(StringInterpPart::Text(chunk))
        }
        end_pos = end_tok.span.end
        break
      }
      _ => self.fail_unexpected("')'")
    }
  }
  self.leave_depth()
  let h = max_h + 1
  self.check_height(h, start_tok.span)
  self.last_height = h
  (parts, { start: start_tok.span.start, end: end_pos, })
}

///|
fn Parser::parse_bytes_interp_parts(
  self : Parser,
) -> (Array[BytesInterpPart], Span) raise ParseFail {
  let start_tok = self.advance()
  let first_chunk = match start_tok.kind {
    BytesInterpStart(chunk) => chunk
    _ => {
      self.fail_unexpected("bytes interpolation")
      b""
    }
  }
  self.enter_depth(start_tok.span)
  errdefer self.leave_depth()
  let parts : Array[BytesInterpPart] = []
  if !first_chunk.is_empty() {
    parts.push(BytesInterpPart::BytesChunk(first_chunk))
  }
  let mut end_pos = start_tok.span.end
  let mut max_h = 0
  while true {
    parts.push(BytesInterpPart::Expr(self.parse_binary_expr(1)))
    if self.last_height > max_h {
      max_h = self.last_height
    }
    match self.current().kind {
      BytesInterpMid(chunk) => {
        let _ = self.advance()
        if !chunk.is_empty() {
          parts.push(BytesInterpPart::BytesChunk(chunk))
        }
      }
      BytesInterpEnd(chunk) => {
        let end_tok = self.advance()
        if !chunk.is_empty() {
          parts.push(BytesInterpPart::BytesChunk(chunk))
        }
        end_pos = end_tok.span.end
        break
      }
      _ => self.fail_unexpected("')'")
    }
  }
  self.leave_depth()
  let h = max_h + 1
  self.check_height(h, start_tok.span)
  self.last_height = h
  (parts, { start: start_tok.span.start, end: end_pos, })
}

///|
fn Parser::parse_paren_inner(self : Parser) -> (Expr, Span) raise ParseFail {
  let lparen = self.advance()
  self.enter_depth(lparen.span)
  errdefer self.leave_depth()
  if self.current().kind == RParen {
    raise ParseFail({
      kind: InvalidExpr("empty parenthesized expression"),
      span: lparen.span,
    })
  }
  let inner = self.parse_alias_expr()
  let inner_h = self.last_height
  let rparen = self.expect(RParen, "')'")
  self.leave_depth()
  let h = inner_h + 1
  self.check_height(h, lparen.span)
  self.last_height = h
  (inner, { start: lparen.span.start, end: rparen.span.end, })
}

///|
fn Parser::parse_list_ellipsis(self : Parser) -> Expr? raise ParseFail {
  let _ = self.advance() // consume '...'
  if self.current().kind == RBracket {
    self.last_height = 0
    return None
  }
  if self.current().kind == Eof {
    raise ParseFail({ kind: UnexpectedEof("']'"), span: self.current().span, })
  }
  if self.has_explicit_comma() {
    let _ = self.advance()
    if self.current().kind == RBracket {
      self.last_height = 0
      return None
    }
    if self.current().kind == Eof {
      raise ParseFail({ kind: UnexpectedEof("']'"), span: self.current().span, })
    }
    raise ParseFail({
      kind: InvalidExpr("list elements are not allowed after '...'"),
      span: self.current().span,
    })
  }
  if self.has_implicit_comma() {
    raise ParseFail({
      kind: InvalidExpr("list elements are not allowed after '...'"),
      span: self.current().span,
    })
  }
  let ty = self.parse_binary_expr(1)
  if self.current().kind == RBracket {
    return Some(ty)
  }
  if self.has_explicit_comma() {
    let _ = self.advance()
    if self.current().kind == RBracket {
      return Some(ty)
    }
    if self.current().kind == Eof {
      raise ParseFail({ kind: UnexpectedEof("']'"), span: self.current().span, })
    }
    raise ParseFail({
      kind: InvalidExpr("list elements are not allowed after '...'"),
      span: self.current().span,
    })
  }
  if self.current().kind == Eof {
    raise ParseFail({ kind: UnexpectedEof("']'"), span: self.current().span, })
  }
  raise ParseFail({
    kind: InvalidExpr("list elements are not allowed after '...'"),
    span: self.current().span,
  })
}

///|
fn Parser::parse_list_comprehension(self : Parser) -> ListElem raise ParseFail {
  let start_span = self.current().span
  self.enter_depth(start_span)
  errdefer self.leave_depth()
  let clauses = self.parse_clauses()
  let clauses_h = self.last_height
  let (body_decls, body_span) = self.parse_struct_body()
  let body_h = self.last_height
  let body_expr = match body_decls {
    [Decl::Embed(inner, attrs, _)] if attrs.is_empty() => inner
    _ => Expr::Struct(body_decls, body_span)
  }
  self.leave_depth()
  let h = (if clauses_h > body_h { clauses_h } else { body_h }) + 1
  self.check_height(h, start_span)
  self.last_height = h
  ListElem::Comprehension(clauses, body_expr, {
    start: clauses[0].span().start,
    end: body_span.end,
  })
}

///|
fn Parser::parse_list_expr(self : Parser) -> Expr raise ParseFail {
  let lbracket = self.advance()
  self.enter_depth(lbracket.span)
  errdefer self.leave_depth()
  let elems : Array[ListElem] = []
  let mut ellipsis_type : Expr? = None
  let mut has_ellipsis = false
  let mut max_h = 0
  while self.current().kind != RBracket {
    if self.current().kind == Eof {
      raise ParseFail({ kind: UnexpectedEof("']'"), span: self.current().span, })
    }
    if self.current().kind == Ellipsis {
      has_ellipsis = true
      ellipsis_type = self.parse_list_ellipsis()
      if ellipsis_type is Some(_) && self.last_height > max_h {
        max_h = self.last_height
      }
      break
    } else if self.current().kind == For || self.current().kind == If {
      elems.push(self.parse_list_comprehension())
      if self.last_height > max_h {
        max_h = self.last_height
      }
    } else {
      elems.push(ListElem::Expr(self.parse_alias_expr()))
      if self.last_height > max_h {
        max_h = self.last_height
      }
    }
    if self.consume_separator_or_end(RBracket, "']'") {
      break
    }
  }
  let rbracket = self.expect(RBracket, "']'")
  self.leave_depth()
  let h = max_h + 1
  self.check_height(h, lbracket.span)
  self.last_height = h
  Expr::List(elems, ellipsis_type, has_ellipsis, {
    start: lbracket.span.start,
    end: rbracket.span.end,
  })
}

///|
fn Parser::parse_primary(self : Parser) -> Expr raise ParseFail {
  match self.current().kind {
    LBrace => {
      let (decls, span) = self.parse_struct_body()
      Expr::Struct(decls, span)
    }
    LBracket => self.parse_list_expr()
    LParen => {
      let (inner, span) = self.parse_paren_inner()
      Expr::Paren(inner, span)
    }
    StringInterpStart(_) => {
      let (parts, span) = self.parse_string_interp_parts()
      Expr::StringInterp(parts, span)
    }
    BytesInterpStart(_) => {
      let (parts, span) = self.parse_bytes_interp_parts()
      Expr::BytesInterp(parts, span)
    }
    _ => self.parse_atom_primary()
  }
}

///|
fn Parser::parse_atom_primary(self : Parser) -> Expr raise ParseFail {
  self.last_height = 0
  match self.current().kind {
    Null => Expr::Null(self.advance().span)
    True => Expr::Bool(true, self.advance().span)
    False => Expr::Bool(false, self.advance().span)
    Bottom => Expr::Bottom(self.advance().span)
    IntLit(raw) => Expr::Int(raw, self.advance().span)
    FloatLit(raw) => Expr::Float(raw, self.advance().span)
    StringLit(text) => Expr::String(text, self.advance().span)
    BytesLit(data) => Expr::Bytes(data, self.advance().span)
    Ident(name) => Expr::Ident(name, Regular, self.advance().span)
    DefIdent(name) => Expr::Ident(name, Def, self.advance().span)
    // CUE's double-underscore spellings refer to predeclared names in
    // expression position. Keep the existing AST shape; only the evaluator
    // decides which such names are implemented. Bare labels remain reserved.
    HiddenIdent(name) =>
      Expr::Ident(
        name,
        if name.has_prefix("__") {
          Regular
        } else {
          Hidden
        },
        self.advance().span,
      )
    HiddenDefIdent(name) => Expr::Ident(name, HiddenDef, self.advance().span)
    _ => {
      self.fail_unexpected("expression")
      Expr::Null(self.current().span)
    }
  }
}

///|
fn Parser::parse_file_node(self : Parser) -> File raise ParseFail {
  let leading_attrs : Array[Attribute] = []
  let mut pre_package_attrs : Array[Attribute] = []
  let mut package_clause : PackageClause? = None
  let imports : Array[ImportDecl] = []
  let decls : Array[Decl] = []
  let start_pos = self.current().span.start
  // 1. Collect leading standalone file attributes.
  while self.current().kind is Attribute(name, body) {
    let tok = self.advance()
    leading_attrs.push({ name, body, span: tok.span, })
    if self.consume_separator_or_end(Eof, "newline") {
      break
    }
  }
  // Leading attributes belong to `pre_package_attrs` when followed by `package`
  // (or `import`); otherwise they are regular top-level `Decl::Attribute` nodes.
  if self.is_package_clause_start() || self.is_import_decl_start() {
    pre_package_attrs = leading_attrs
  } else {
    for attr in leading_attrs {
      decls.push(Decl::Attribute(attr))
    }
  }
  // 2. Optional `package <ident>` clause.
  if self.is_package_clause_start() {
    package_clause = Some(self.parse_package_clause())
    if self.consume_separator_or_end(Eof, "newline") {
      let end_pos = if self.pos > 0 {
        self.tokens[self.pos - 1].span.end
      } else {
        start_pos
      }
      return {
        pre_package_attrs,
        package_clause,
        imports,
        decls,
        span: { start: start_pos, end: end_pos, },
      }
    }
  }
  // Reject immediate duplicate package clause before imports.
  if self.is_package_clause_start() {
    raise ParseFail({
      kind: InvalidPackage("duplicate package clause"),
      span: self.current().span,
    })
  }
  // 3. Zero or more `import` declarations.
  while self.is_import_decl_start() {
    imports.push(self.parse_import_decl())
    if self.consume_separator_or_end(Eof, "newline") {
      break
    }
  }
  // 4. Top-level declarations.
  while self.current().kind != Eof {
    if self.is_package_clause_start() {
      let msg = match package_clause {
        Some(_) => "duplicate package clause"
        None => "package clause must appear before imports and declarations"
      }
      raise ParseFail({ kind: InvalidPackage(msg), span: self.current().span, })
    }
    if self.is_import_decl_start() {
      raise ParseFail({
        kind: InvalidImport(
          "import declaration must appear before other declarations",
        ),
        span: self.current().span,
      })
    }
    decls.push(self.parse_decl())
    if self.consume_separator_or_end(Eof, "newline") {
      break
    }
  }
  let end_pos = if self.pos > 0 {
    self.tokens[self.pos - 1].span.end
  } else {
    self.current().span.end
  }
  {
    pre_package_attrs,
    package_clause,
    imports,
    decls,
    span: { start: start_pos, end: end_pos, },
  }
}

///|
/// Parses a complete CUE source file into a `File` AST node.
pub fn parse_file(source : String) -> Result[File, SyntaxError] {
  let tokens = match tokenize(source) {
    Ok(toks) => toks
    Err(err) => return Err(SyntaxError::Lex(err))
  }
  let parser = Parser::new(tokens)
  Ok(parser.parse_file_node()) catch {
    ParseFail(err) => Err(SyntaxError::Parse(err))
  }
}

///|
/// Parses a standalone CUE expression, ensuring the entire input is consumed.
pub fn parse_expr(source : String) -> Result[Expr, SyntaxError] {
  let tokens = match tokenize(source) {
    Ok(toks) => toks
    Err(err) => return Err(SyntaxError::Lex(err))
  }
  let parser = Parser::new(tokens)
  try {
    let expr = parser.parse_alias_expr()
    if parser.current().kind == Eof {
      Ok(expr)
    } else {
      Err(
        SyntaxError::Parse({
          kind: UnexpectedToken(
            "end of input",
            describe_token(parser.current()),
          ),
          span: parser.current().span,
        }),
      )
    }
  } catch {
    ParseFail(err) => Err(SyntaxError::Parse(err))
  }
}
