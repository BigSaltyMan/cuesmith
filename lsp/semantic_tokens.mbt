///|
/// Fixed LSP 3.17 semantic token type legend (indices 0..11).
const TOK_NAMESPACE : Int32 = 0

///|
const TOK_TYPE : Int32 = 1

///|
const TOK_STRUCT : Int32 = 2

///|
const TOK_PROPERTY : Int32 = 3

///|
const TOK_VARIABLE : Int32 = 4

///|
const TOK_FUNCTION : Int32 = 5

///|
const TOK_KEYWORD : Int32 = 6

///|
const TOK_STRING : Int32 = 7

///|
const TOK_NUMBER : Int32 = 8

///|
const TOK_OPERATOR : Int32 = 9

///|
const TOK_COMMENT : Int32 = 10

///|
const TOK_DECORATOR : Int32 = 11

///|
/// Semantic token modifier bitmasks.
const MOD_NONE : Int32 = 0

///|
const MOD_DECLARATION : Int32 = 1

///|
const MOD_DEFINITION : Int32 = 2

///|
const MOD_READONLY : Int32 = 4

///|
const MOD_DEFAULT_LIBRARY : Int32 = 8

///|
const MAX_SEMANTIC_TOKENS : Int32 = 50000

///|
/// Returns the fixed ordered `tokenTypes` legend advertised in `initialize`.
pub fn semantic_token_types() -> Array[String] {
  [
    "namespace", "type", "struct", "property", "variable", "function", "keyword",
    "string", "number", "operator", "comment", "decorator",
  ]
}

///|
/// Returns the fixed ordered `tokenModifiers` legend advertised in `initialize`.
pub fn semantic_token_modifiers() -> Array[String] {
  ["declaration", "definition", "readonly", "defaultLibrary"]
}

///|
priv struct RawSemanticSpan {
  start_u8 : Int32
  end_u8 : Int32
  tok_type : Int32
  tok_mods : Int32
}

///|
priv struct AbsSemanticToken {
  line : Int32
  start_char : Int32
  length : Int32
  tok_type : Int32
  tok_mods : Int32
}

///|
fn is_predeclared_cue_type(name : String) -> Bool {
  match name {
    "string"
    | "bytes"
    | "bool"
    | "int"
    | "float"
    | "number"
    | "null"
    | "uint"
    | "uint8"
    | "int8"
    | "uint16"
    | "int16"
    | "uint32"
    | "int32"
    | "rune"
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
fn is_global_builtin_cue_fn(name : String) -> Bool {
  match name {
    "len" | "close" | "and" | "or" | "div" | "mod" | "quo" | "rem" | "matchN" =>
      true
    _ => false
  }
}

///|
fn st_find_ident_after_keyword(
  tokens : Array[@syntax.Token],
  start_u8 : Int32,
  end_u8 : Int32,
  kw : @syntax.TokenKind,
  name : String,
) -> Int32? {
  // Binary search first token with start >= start_u8
  let mut lo : Int32 = 0
  let mut hi : Int32 = tokens.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if tokens[mid].span.start.offset < start_u8 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  let mut i = lo
  let n = tokens.length()
  let mut saw_kw = false
  while i < n && tokens[i].span.start.offset < end_u8 {
    let tok = tokens[i]
    if !saw_kw {
      if tok.kind == kw {
        saw_kw = true
      }
    } else {
      match tok.kind {
        Ident(s) if s == name => return Some(tok.span.start.offset)
        _ => return None
      }
    }
    i += 1
  }
  None
}

///|
fn st_find_ident_at_start(
  tokens : Array[@syntax.Token],
  start_u8 : Int32,
  end_u8 : Int32,
  name : String,
) -> Int32? {
  let mut lo : Int32 = 0
  let mut hi : Int32 = tokens.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if tokens[mid].span.start.offset < start_u8 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  let mut i = lo
  let n = tokens.length()
  while i < n && tokens[i].span.start.offset < end_u8 {
    match tokens[i].kind {
      Ident(s) if s == name => return Some(tokens[i].span.start.offset)
      _ => ()
    }
    i += 1
  }
  None
}

///|
fn st_find_selector_member_offset(
  tokens : Array[@syntax.Token],
  base_end_u8 : Int32,
  sel_end_u8 : Int32,
  mem_name : String,
  mem_kind : @syntax.IdentKind,
) -> Int32? {
  let mut lo : Int32 = 0
  let mut hi : Int32 = tokens.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if tokens[mid].span.start.offset < base_end_u8 {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  let mut i = lo
  let n = tokens.length()
  let mut saw_dot = false
  while i < n && tokens[i].span.end.offset <= sel_end_u8 {
    let tok = tokens[i]
    if !saw_dot {
      if tok.kind == Dot {
        saw_dot = true
      }
    } else {
      match (tok.kind, mem_kind) {
        (Ident(s), Regular) if s == mem_name =>
          return Some(tok.span.start.offset)
        (DefIdent(s), Def) if s == "#" + mem_name || s == mem_name =>
          return Some(tok.span.start.offset)
        (HiddenIdent(s), Hidden) if s == mem_name =>
          return Some(tok.span.start.offset)
        (HiddenDefIdent(s), HiddenDef) if s == mem_name =>
          return Some(tok.span.start.offset)
        _ => return None
      }
    }
    i += 1
  }
  None
}

///|
fn st_scope_has_name(scopes : Array[Map[String, Bool]], name : String) -> Bool {
  let mut i = scopes.length() - 1
  while i >= 0 {
    if scopes[i].contains(name) {
      return true
    }
    i -= 1
  }
  false
}

///|
fn st_collect_struct_local_names(
  decls : Array[@syntax.Decl],
  scope : Map[String, Bool],
) -> Unit {
  for decl in decls {
    match decl {
      Field(labels, _, _, _) if !labels.is_empty() => {
        match labels[0].label {
          Ident(n, _, _) | StringLit(n, _) => scope.set(n, true)
          _ => ()
        }
        match labels[0].alias_name {
          Some(a) => scope.set(a, true)
          None => ()
        }
      }
      Let(name, _, _) => scope.set(name, true)
      _ => ()
    }
  }
}

///|
fn st_annotate_expr(
  tokens : Array[@syntax.Token],
  unit : ParsedDocUnit,
  scopes : Array[Map[String, Bool]],
  pkg_decl_names : Map[String, Bool],
  in_call_callee : Bool,
  expr : @syntax.Expr,
  overlay : Map[Int32, (Int32, Int32)],
) -> Unit {
  match expr {
    Ident(name, kind, span) => {
      let off = span.start.offset
      match kind {
        Def | HiddenDef => overlay.set(off, (TOK_STRUCT, MOD_DEFINITION))
        Hidden => overlay.set(off, (TOK_PROPERTY, MOD_NONE))
        Regular => {
          let is_local = st_scope_has_name(scopes, name) ||
            pkg_decl_names.contains(name)
          if is_local {
            overlay.set(off, (TOK_VARIABLE, MOD_NONE))
          } else {
            match find_import_by_alias(unit, name) {
              Some(imp) => {
                let mods = if imp.is_stdlib {
                  MOD_DEFAULT_LIBRARY
                } else {
                  MOD_NONE
                }
                overlay.set(off, (TOK_NAMESPACE, mods))
              }
              None =>
                if is_predeclared_cue_type(name) {
                  overlay.set(off, (TOK_TYPE, MOD_DEFAULT_LIBRARY))
                } else if is_global_builtin_cue_fn(name) {
                  overlay.set(off, (TOK_FUNCTION, MOD_DEFAULT_LIBRARY))
                } else {
                  overlay.set(off, (TOK_VARIABLE, MOD_NONE))
                }
            }
          }
        }
      }
    }
    Selector(base, sel_lbl, span) => {
      st_annotate_expr(
        tokens, unit, scopes, pkg_decl_names, false, base, overlay,
      )
      let (mem_name, mem_kind) = selector_label_info(sel_lbl)
      match
        st_find_selector_member_offset(
          tokens,
          base.span().end.offset,
          span.end.offset,
          mem_name,
          mem_kind,
        ) {
        Some(mem_off) =>
          match base {
            Ident(alias_name, Regular, _) if !st_scope_has_name(
                scopes, alias_name,
              ) &&
              !pkg_decl_names.contains(alias_name) =>
              match find_import_by_alias(unit, alias_name) {
                Some(imp) if imp.is_stdlib =>
                  match find_stdlib_entry(imp.base_path, mem_name) {
                    Some(entry) => {
                      let (tt, extra_mods) = match entry.kind {
                        3 => (TOK_FUNCTION, MOD_NONE)
                        21 => (TOK_VARIABLE, MOD_READONLY)
                        22 => (TOK_STRUCT, MOD_DEFINITION)
                        _ => (TOK_PROPERTY, MOD_NONE)
                      }
                      overlay.set(
                        mem_off,
                        (tt, MOD_DEFAULT_LIBRARY | extra_mods),
                      )
                    }
                    None => overlay.set(mem_off, (TOK_PROPERTY, MOD_NONE))
                  }
                _ =>
                  match mem_kind {
                    Def | HiddenDef =>
                      overlay.set(mem_off, (TOK_STRUCT, MOD_DEFINITION))
                    _ =>
                      overlay.set(
                        mem_off,
                        (
                          if in_call_callee {
                            TOK_FUNCTION
                          } else {
                            TOK_PROPERTY
                          },
                          MOD_NONE,
                        ),
                      )
                  }
              }
            _ =>
              match mem_kind {
                Def | HiddenDef =>
                  overlay.set(mem_off, (TOK_STRUCT, MOD_DEFINITION))
                _ =>
                  overlay.set(
                    mem_off,
                    (
                      if in_call_callee {
                        TOK_FUNCTION
                      } else {
                        TOK_PROPERTY
                      },
                      MOD_NONE,
                    ),
                  )
              }
          }
        None => ()
      }
    }
    Call(callee, args, _) => {
      st_annotate_expr(
        tokens, unit, scopes, pkg_decl_names, true, callee, overlay,
      )
      for a in args {
        st_annotate_expr(
          tokens, unit, scopes, pkg_decl_names, false, a, overlay,
        )
      }
    }
    Struct(decls, _) => {
      let s : Map[String, Bool] = Map([])
      st_collect_struct_local_names(decls, s)
      scopes.push(s)
      st_annotate_decls(tokens, unit, scopes, pkg_decl_names, decls, overlay)
      let _ = scopes.pop()
    }
    Unary(_, inner, _) | Paren(inner, _) =>
      st_annotate_expr(
        tokens, unit, scopes, pkg_decl_names, in_call_callee, inner, overlay,
      )
    Alias(alias_name, inner, span) => {
      match
        st_find_ident_at_start(
          tokens,
          span.start.offset,
          span.end.offset,
          alias_name,
        ) {
        Some(off) =>
          overlay.set(off, (TOK_VARIABLE, MOD_DECLARATION | MOD_READONLY))
        None => ()
      }
      let s : Map[String, Bool] = Map([(alias_name, true)])
      scopes.push(s)
      st_annotate_expr(
        tokens, unit, scopes, pkg_decl_names, false, inner, overlay,
      )
      let _ = scopes.pop()
    }
    Binary(_, l, r, _) => {
      st_annotate_expr(tokens, unit, scopes, pkg_decl_names, false, l, overlay)
      st_annotate_expr(tokens, unit, scopes, pkg_decl_names, false, r, overlay)
    }
    Index(base, idx, _) => {
      st_annotate_expr(
        tokens, unit, scopes, pkg_decl_names, false, base, overlay,
      )
      st_annotate_expr(
        tokens, unit, scopes, pkg_decl_names, false, idx, overlay,
      )
    }
    Slice(base, lo, hi, _) => {
      st_annotate_expr(
        tokens, unit, scopes, pkg_decl_names, false, base, overlay,
      )
      match lo {
        Some(e) =>
          st_annotate_expr(
            tokens, unit, scopes, pkg_decl_names, false, e, overlay,
          )
        None => ()
      }
      match hi {
        Some(e) =>
          st_annotate_expr(
            tokens, unit, scopes, pkg_decl_names, false, e, overlay,
          )
        None => ()
      }
    }
    List(elems, tail, _, _) => {
      for elem in elems {
        match elem {
          Expr(e) =>
            st_annotate_expr(
              tokens, unit, scopes, pkg_decl_names, false, e, overlay,
            )
          Comprehension(clauses, body, _) =>
            st_annotate_comprehension_expr(
              tokens, unit, scopes, pkg_decl_names, clauses, body, overlay,
            )
        }
      }
      match tail {
        Some(e) =>
          st_annotate_expr(
            tokens, unit, scopes, pkg_decl_names, false, e, overlay,
          )
        None => ()
      }
    }
    StringInterp(parts, _) =>
      for p in parts {
        match p {
          Expr(e) =>
            st_annotate_expr(
              tokens, unit, scopes, pkg_decl_names, false, e, overlay,
            )
          Text(_) => ()
        }
      }
    BytesInterp(parts, _) =>
      for p in parts {
        match p {
          Expr(e) =>
            st_annotate_expr(
              tokens, unit, scopes, pkg_decl_names, false, e, overlay,
            )
          BytesChunk(_) => ()
        }
      }
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_) => ()
  }
}

///|
fn st_annotate_clauses(
  tokens : Array[@syntax.Token],
  unit : ParsedDocUnit,
  scopes : Array[Map[String, Bool]],
  pkg_decl_names : Map[String, Bool],
  clauses : Array[@syntax.Clause],
  overlay : Map[Int32, (Int32, Int32)],
) -> Int32 {
  let mut pushed : Int32 = 0
  for clause in clauses {
    match clause {
      For(k_opt, v_name, iter, span) => {
        st_annotate_expr(
          tokens, unit, scopes, pkg_decl_names, false, iter, overlay,
        )
        let cs : Map[String, Bool] = Map([])
        match k_opt {
          Some(k) => {
            cs.set(k, true)
            match
              st_find_ident_at_start(
                tokens,
                span.start.offset,
                iter.span().start.offset,
                k,
              ) {
              Some(off) =>
                overlay.set(off, (TOK_VARIABLE, MOD_DECLARATION | MOD_READONLY))
              None => ()
            }
          }
          None => ()
        }
        cs.set(v_name, true)
        match
          st_find_ident_at_start(
            tokens,
            span.start.offset,
            iter.span().start.offset,
            v_name,
          ) {
          Some(off) =>
            overlay.set(off, (TOK_VARIABLE, MOD_DECLARATION | MOD_READONLY))
          None => ()
        }
        scopes.push(cs)
        pushed += 1
      }
      If(cond, _) =>
        st_annotate_expr(
          tokens, unit, scopes, pkg_decl_names, false, cond, overlay,
        )
      Let(name, rhs, span) => {
        st_annotate_expr(
          tokens, unit, scopes, pkg_decl_names, false, rhs, overlay,
        )
        match
          st_find_ident_after_keyword(
            tokens,
            span.start.offset,
            rhs.span().start.offset,
            Let,
            name,
          ) {
          Some(off) =>
            overlay.set(off, (TOK_VARIABLE, MOD_DECLARATION | MOD_READONLY))
          None => ()
        }
        let cs : Map[String, Bool] = Map([(name, true)])
        scopes.push(cs)
        pushed += 1
      }
    }
  }
  pushed
}

///|
fn st_annotate_comprehension_expr(
  tokens : Array[@syntax.Token],
  unit : ParsedDocUnit,
  scopes : Array[Map[String, Bool]],
  pkg_decl_names : Map[String, Bool],
  clauses : Array[@syntax.Clause],
  body : @syntax.Expr,
  overlay : Map[Int32, (Int32, Int32)],
) -> Unit {
  let pushed = st_annotate_clauses(
    tokens, unit, scopes, pkg_decl_names, clauses, overlay,
  )
  st_annotate_expr(tokens, unit, scopes, pkg_decl_names, false, body, overlay)
  for _ in 0..<pushed {
    let _ = scopes.pop()
  }
}

///|
fn st_annotate_decls(
  tokens : Array[@syntax.Token],
  unit : ParsedDocUnit,
  scopes : Array[Map[String, Bool]],
  pkg_decl_names : Map[String, Bool],
  decls : Array[@syntax.Decl],
  overlay : Map[Int32, (Int32, Int32)],
) -> Unit {
  for decl in decls {
    match decl {
      Field(labels, expr, _, _) => {
        let field_scope : Map[String, Bool] = Map([])
        for fl in labels {
          match fl.alias_name {
            Some(a) => {
              field_scope.set(a, true)
              match
                st_find_ident_at_start(
                  tokens,
                  fl.span.start.offset,
                  fl.label.span().start.offset,
                  a,
                ) {
                Some(off) =>
                  overlay.set(
                    off,
                    (TOK_VARIABLE, MOD_DECLARATION | MOD_READONLY),
                  )
                None => ()
              }
            }
            None => ()
          }
          match fl.label {
            Ident(_, kind, lspan) => {
              let (tt, mods) = match kind {
                Def | HiddenDef =>
                  (TOK_STRUCT, MOD_DECLARATION | MOD_DEFINITION | MOD_READONLY)
                Regular | Hidden => (TOK_PROPERTY, MOD_DECLARATION)
              }
              overlay.set(lspan.start.offset, (tt, mods))
            }
            StringLit(_, _) => ()
            DynamicExpr(e, _) =>
              st_annotate_expr(
                tokens, unit, scopes, pkg_decl_names, false, e, overlay,
              )
            DynamicInterp(parts, _) =>
              for p in parts {
                match p {
                  Expr(e) =>
                    st_annotate_expr(
                      tokens, unit, scopes, pkg_decl_names, false, e, overlay,
                    )
                  Text(_) => ()
                }
              }
            Pattern(alias_opt, p_expr, pspan) => {
              match alias_opt {
                Some(a) => {
                  field_scope.set(a, true)
                  match
                    st_find_ident_at_start(
                      tokens,
                      pspan.start.offset,
                      p_expr.span().start.offset,
                      a,
                    ) {
                    Some(off) =>
                      overlay.set(
                        off,
                        (TOK_VARIABLE, MOD_DECLARATION | MOD_READONLY),
                      )
                    None => ()
                  }
                }
                None => ()
              }
              st_annotate_expr(
                tokens, unit, scopes, pkg_decl_names, false, p_expr, overlay,
              )
            }
          }
        }
        if !field_scope.is_empty() {
          scopes.push(field_scope)
        }
        st_annotate_expr(
          tokens, unit, scopes, pkg_decl_names, false, expr, overlay,
        )
        if !field_scope.is_empty() {
          let _ = scopes.pop()
        }
      }
      Let(name, expr, decl_span) => {
        match
          st_find_ident_after_keyword(
            tokens,
            decl_span.start.offset,
            decl_span.end.offset,
            Let,
            name,
          ) {
          Some(off) =>
            overlay.set(off, (TOK_VARIABLE, MOD_DECLARATION | MOD_READONLY))
          None => ()
        }
        st_annotate_expr(
          tokens, unit, scopes, pkg_decl_names, false, expr, overlay,
        )
      }
      Embed(expr, _, _) =>
        st_annotate_expr(
          tokens, unit, scopes, pkg_decl_names, false, expr, overlay,
        )
      Comprehension(clauses, body, _) => {
        let pushed = st_annotate_clauses(
          tokens, unit, scopes, pkg_decl_names, clauses, overlay,
        )
        st_annotate_decls(tokens, unit, scopes, pkg_decl_names, body, overlay)
        for _ in 0..<pushed {
          let _ = scopes.pop()
        }
      }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
}

///|
fn build_ast_semantic_overlay(
  tokens : Array[@syntax.Token],
  analyzed : AnalyzedPackage,
  unit : ParsedDocUnit,
) -> Map[Int32, (Int32, Int32)] {
  let overlay : Map[Int32, (Int32, Int32)] = Map([])
  match unit.ast.package_clause {
    Some(pc) =>
      match
        st_find_ident_after_keyword(
          tokens,
          pc.span.start.offset,
          pc.span.end.offset,
          Package,
          pc.name,
        ) {
        Some(off) => overlay.set(off, (TOK_NAMESPACE, MOD_DECLARATION))
        None => ()
      }
    None => ()
  }
  for imp in unit.imports {
    let mods = MOD_DECLARATION |
      (if imp.is_stdlib { MOD_DEFAULT_LIBRARY } else { 0 })
    // Find explicit alias token if present
    match
      st_find_ident_at_start(
        tokens,
        imp.span.start.offset,
        imp.span.end.offset,
        imp.alias_name,
      ) {
      Some(off) => overlay.set(off, (TOK_NAMESPACE, mods))
      None => ()
    }
  }
  let pkg_decl_names : Map[String, Bool] = Map([])
  for d in collect_package_decls(analyzed.pkg_units) {
    if d.path.length() == 1 && !d.is_let {
      pkg_decl_names.set(d.name, true)
    }
  }
  let file_scope : Map[String, Bool] = Map([])
  st_collect_struct_local_names(unit.ast.decls, file_scope)
  let scopes : Array[Map[String, Bool]] = [file_scope]
  st_annotate_decls(
    tokens,
    unit,
    scopes,
    pkg_decl_names,
    unit.ast.decls,
    overlay,
  )
  overlay
}

///|
fn classify_lexical_token(kind : @syntax.TokenKind) -> (Int32, Int32)? {
  match kind {
    Package | Import | Let | For | In | If | True | False | Null | Bottom =>
      Some((TOK_KEYWORD, MOD_NONE))
    IntLit(_) | FloatLit(_) => Some((TOK_NUMBER, MOD_NONE))
    StringLit(_)
    | BytesLit(_)
    | StringInterpStart(_)
    | StringInterpMid(_)
    | StringInterpEnd(_)
    | BytesInterpStart(_)
    | BytesInterpMid(_)
    | BytesInterpEnd(_) => Some((TOK_STRING, MOD_NONE))
    Attribute(_, _) => Some((TOK_DECORATOR, MOD_NONE))
    And
    | Or
    | Land
    | Lor
    | Star
    | Question
    | Bang
    | Assign
    | Eq
    | Neq
    | Lt
    | Le
    | Gt
    | Ge
    | Match
    | NotMatch
    | Plus
    | Minus
    | Slash
    | Ellipsis => Some((TOK_OPERATOR, MOD_NONE))
    DefIdent(_) | HiddenDefIdent(_) => Some((TOK_STRUCT, MOD_NONE))
    HiddenIdent(_) => Some((TOK_PROPERTY, MOD_NONE))
    Ident(name) =>
      if is_predeclared_cue_type(name) {
        Some((TOK_TYPE, MOD_DEFAULT_LIBRARY))
      } else if is_global_builtin_cue_fn(name) {
        Some((TOK_FUNCTION, MOD_DEFAULT_LIBRARY))
      } else {
        Some((TOK_VARIABLE, MOD_NONE))
      }
    LBrace
    | RBrace
    | LBracket
    | RBracket
    | LParen
    | RParen
    | Colon
    | Comma
    | Dot
    | Eof => None
  }
}

///|
fn collect_raw_semantic_spans(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
) -> Array[RawSemanticSpan] {
  let (tokens, comments) = match @syntax.tokenize_with_comments(doc.text) {
    Ok(pair) => pair
    Err(_) => return []
  }
  let overlay = match analyzed.target_unit {
    Some(unit) if unit.source == doc.text =>
      build_ast_semantic_overlay(tokens, analyzed, unit)
    _ => Map([])
  }
  let out : Array[RawSemanticSpan] = []
  let mut ti : Int32 = 0
  let mut ci : Int32 = 0
  let tn = tokens.length()
  let cn = comments.length()
  // Merge tokens and comments in monotonically non-decreasing start.offset order.
  while ti < tn || ci < cn {
    let take_comment = if ti >= tn {
      true
    } else if ci >= cn {
      false
    } else {
      comments[ci].span.start.offset < tokens[ti].span.start.offset
    }
    if take_comment {
      let sp = comments[ci].span
      if sp.end.offset > sp.start.offset {
        out.push({
          start_u8: sp.start.offset,
          end_u8: sp.end.offset,
          tok_type: TOK_COMMENT,
          tok_mods: MOD_NONE,
        })
      }
      ci += 1
    } else {
      let tok = tokens[ti]
      let sp = tok.span
      if tok.kind != Eof && sp.end.offset > sp.start.offset {
        let base_cls = match overlay.get(sp.start.offset) {
          Some(ov) => Some(ov)
          None => classify_lexical_token(tok.kind)
        }
        match base_cls {
          Some((tt, tm)) =>
            out.push({
              start_u8: sp.start.offset,
              end_u8: sp.end.offset,
              tok_type: tt,
              tok_mods: tm,
            })
          None => ()
        }
      }
      ti += 1
    }
  }
  out
}

///|
fn split_and_convert_spans_to_utf16(
  line_index : LineIndex,
  raw_spans : Array[RawSemanticSpan],
  range_filter : LspRange?,
  max_tokens : Int32,
) -> Result[Array[AbsSemanticToken], String] {
  let out : Array[AbsSemanticToken] = []
  let cursor = Utf16Cursor::new(line_index)
  let mut prev_line : Int32 = -1
  let mut prev_end_char : Int32 = 0
  let mut scanned_segments : Int32 = 0
  let max_scan_segments : Int32 = MAX_SEMANTIC_TOKENS * 4
  for rs in raw_spans {
    if rs.end_u8 <= rs.start_u8 {
      continue
    }
    let start_pos = cursor.advance_to(rs.start_u8)
    let end_pos = cursor.advance_to(rs.end_u8)
    let mut line = start_pos.line
    while line <= end_pos.line {
      if scanned_segments >= max_scan_segments {
        return Err("semantic tokens scan exceeds resource limit")
      }
      scanned_segments += 1
      let line_len = line_index.line_utf16_length(line)
      let seg_start = if line == start_pos.line {
        start_pos.character
      } else {
        0
      }
      let seg_end = if line == end_pos.line {
        end_pos.character
      } else {
        line_len
      }
      let clamped_end = if seg_end > line_len { line_len } else { seg_end }
      if clamped_end > seg_start {
        if line > prev_line || (line == prev_line && seg_start >= prev_end_char) {
          prev_line = line
          prev_end_char = clamped_end
          let tok : AbsSemanticToken = {
            line,
            start_char: seg_start,
            length: clamped_end - seg_start,
            tok_type: rs.tok_type,
            tok_mods: rs.tok_mods,
          }
          let keep = match range_filter {
            Some(r) => token_intersects_range(tok, r)
            None => true
          }
          if keep {
            if out.length() >= max_tokens {
              return Err("semantic tokens output exceeds resource limit")
            }
            out.push(tok)
          }
        }
      }
      line += 1
    }
  }
  Ok(out)
}

///|
fn encode_semantic_tokens_relative(
  tokens : Array[AbsSemanticToken],
) -> Array[Int32] {
  let data : Array[Int32] = []
  let mut prev_line : Int32 = 0
  let mut prev_start : Int32 = 0
  for tok in tokens {
    let delta_line = tok.line - prev_line
    let delta_start = if delta_line == 0 {
      tok.start_char - prev_start
    } else {
      tok.start_char
    }
    data.push(delta_line)
    data.push(delta_start)
    data.push(tok.length)
    data.push(tok.tok_type)
    data.push(tok.tok_mods)
    prev_line = tok.line
    prev_start = tok.start_char
  }
  data
}

///|
fn token_intersects_range(tok : AbsSemanticToken, range : LspRange) -> Bool {
  let tok_end_char = tok.start_char + tok.length
  let after_start = tok.line > range.start.line ||
    (tok.line == range.start.line && tok_end_char > range.start.character)
  let before_end = tok.line < range.end.line ||
    (tok.line == range.end.line && tok.start_char < range.end.character)
  after_start && before_end
}

///|
fn semantic_token_budget(limits : @eval.EvalLimits) -> Int32 {
  if limits.max_output_bytes <= 0 {
    return 0
  }
  let by_bytes = limits.max_output_bytes / 24
  if by_bytes <= 0 {
    return 0
  }
  if by_bytes < MAX_SEMANTIC_TOKENS {
    by_bytes
  } else {
    MAX_SEMANTIC_TOKENS
  }
}

///|
/// Computes LSP 3.17 full-document semantic tokens delta-encoded integer array.
pub fn semantic_tokens_full(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
  limits? : @eval.EvalLimits,
) -> Result[Array[Int32], String] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let raw_spans = collect_raw_semantic_spans(doc, analyzed)
  match
    split_and_convert_spans_to_utf16(
      doc.line_index,
      raw_spans,
      None,
      semantic_token_budget(eff_limits),
    ) {
    Ok(abs) => Ok(encode_semantic_tokens_relative(abs))
    Err(msg) => Err(msg)
  }
}

///|
/// Computes LSP 3.17 range-filtered semantic tokens delta-encoded integer array.
pub fn semantic_tokens_range(
  doc : OpenDoc,
  analyzed : AnalyzedPackage,
  range : LspRange,
  limits? : @eval.EvalLimits,
) -> Result[Array[Int32], String] {
  if range.start == range.end {
    return Ok([])
  }
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let raw_spans = collect_raw_semantic_spans(doc, analyzed)
  match
    split_and_convert_spans_to_utf16(
      doc.line_index,
      raw_spans,
      Some(range),
      semantic_token_budget(eff_limits),
    ) {
    Ok(abs) => Ok(encode_semantic_tokens_relative(abs))
    Err(msg) => Err(msg)
  }
}
