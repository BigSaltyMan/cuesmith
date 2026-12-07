///|
/// Direct JSON Schema Draft 2020-12 & Draft-07 evaluator with full annotation
/// propagation (`unevaluatedProperties` / `unevaluatedItems`), dynamic scopes
/// (`$anchor` / `$dynamicAnchor` / `$dynamicRef`), and budgeted execution.

///|
priv struct ContentAnnotation {
  instance_path : Array[String]
  schema_path : Array[String]
  content_encoding : String?
  content_media_type : String?
  content_schema : JsonNode?
}

///|
priv struct EvalAnnotations {
  eval_props : Map[String, Bool]
  mut all_props : Bool
  eval_items : Map[Int32, Bool]
  mut all_items : Bool
  content_annotations : Array[ContentAnnotation]
}

///|
fn EvalAnnotations::empty() -> EvalAnnotations {
  {
    eval_props: Map([]),
    all_props: false,
    eval_items: Map([]),
    all_items: false,
    content_annotations: [],
  }
}

///|
fn EvalAnnotations::merge_content(
  self : EvalAnnotations,
  other : EvalAnnotations,
) -> Unit {
  for ca in other.content_annotations {
    self.content_annotations.push({
      instance_path: ca.instance_path.copy(),
      schema_path: ca.schema_path.copy(),
      content_encoding: ca.content_encoding,
      content_media_type: ca.content_media_type,
      content_schema: ca.content_schema,
    })
  }
}

///|
fn EvalAnnotations::merge(
  self : EvalAnnotations,
  other : EvalAnnotations,
) -> Unit {
  if other.all_props {
    self.all_props = true
  }
  for entry in other.eval_props {
    self.eval_props[entry.0] = true
  }
  if other.all_items {
    self.all_items = true
  }
  for entry in other.eval_items {
    self.eval_items[entry.0] = true
  }
  self.merge_content(other)
}

///|
priv struct ValidatedDirectSchema {
  root : JsonNode
  dialect : JsonSchemaDialect
  vocab : Draft2020VocabSet
  store : SchemaResourceStore
}

///|
fn validate_schema_for_direct_eval(
  schema_json : String,
  def_name : String,
  budget : @eval.EvalBudget,
  store : SchemaResourceStore,
  assert_content~ : Bool = false,
  assert_format~ : Bool = false,
) -> ValidatedDirectSchema raise SchemaError {
  let root = parse_strict_json_schema_no_byte_check(schema_json, budget)
  let (dialect, vocab) = resolve_root_dialect_and_vocab_in(store, root, budget)
  store.init_root(root, dialect, budget, vocab~)
  index_subschema_node_in(store, root, [], "", "", dialect, vocab, budget)
  let dummy_aliases : Map[String, String] = Map([])
  for pkg in ["list", "math", "strings", "struct"] {
    dummy_aliases[pkg] = pkg
  }
  let imp = SchemaImporter::new_with_store(
    root,
    dialect,
    def_name,
    budget,
    store,
    dummy_aliases,
    vocab~,
    validate_only=true,
    direct_eval_mode=true,
    allow_unevaluated=true,
    allow_content=true,
    allow_draft07_content=assert_content,
    assert_content~,
    assert_format~,
    resources_indexed=true,
  )
  let root_res_uri = resolve_owning_resource_in(store, "", [])
  let root_scope_stack = [root_res_uri]
  let root_bindings_key = imp.compute_dynamic_bindings_key(root_scope_stack)
  let root_memo_key = make_memo_key("#", root_bindings_key)
  imp.seen_def_validations[root_memo_key] = true
  if root_bindings_key.is_empty() {
    imp.seen_def_validations["#"] = true
  }
  let _ = imp.compile_schema(root, [], true, root_memo_key, true, Map([]))
  let mut vi = 0
  while vi < imp.pending_def_validations.length() {
    let (vkey, vsegs, vnode) = imp.pending_def_validations[vi]
    vi += 1
    let saved_stack = imp.scope_stack
    let saved_doc_id = imp.current_doc_id
    let saved_dialect = imp.current_dialect
    let saved_vocab = imp.current_vocab
    let target_doc_id = imp.pending_def_doc_ids.get(vkey).unwrap_or("")
    let (target_dialect, target_vocab) = match
      imp.pending_def_vocabs.get(vkey) {
      Some(pair) => pair
      None => {
        let fallback_d = store.doc_dialects
          .get(target_doc_id)
          .unwrap_or(dialect)
        let fallback_v = store.doc_vocabs.get(target_doc_id).unwrap_or(vocab)
        resolve_owning_dialect_vocab_in(
          store, target_doc_id, vsegs, fallback_d, fallback_v,
        )
      }
    }
    imp.current_doc_id = target_doc_id
    imp.current_dialect = target_dialect
    imp.current_vocab = target_vocab
    imp.scope_stack = match imp.pending_def_scopes.get(vkey) {
      Some(ss) => ss.copy()
      None => [resolve_owning_resource_in(store, target_doc_id, vsegs)]
    }
    let _ = imp.compile_schema(vnode, vsegs, false, vkey, true, Map([]))
    imp.scope_stack = saved_stack
    imp.current_doc_id = saved_doc_id
    imp.current_dialect = saved_dialect
    imp.current_vocab = saved_vocab
  }
  imp.check_unguarded_cycles()
  { root, dialect, vocab, store, }
}

///|
fn charge_eval_step(budget : @eval.EvalBudget) -> Unit raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn enter_eval_depth(budget : @eval.EvalBudget) -> Unit raise SchemaError {
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn append_cue_errors(
  dst : Array[@eval.CueError],
  src : Array[@eval.CueError],
) -> Unit {
  for e in src {
    dst.push(e)
  }
}

///|
fn compare_json_numbers(a : JsonNumber, b : JsonNumber) -> Int32 {
  if a.is_zero() && b.is_zero() {
    return 0
  }
  if a.is_zero() {
    return if b.is_negative() { 1 } else { -1 }
  }
  if b.is_zero() {
    return if a.is_negative() { -1 } else { 1 }
  }
  if a.is_negative() != b.is_negative() {
    return if a.is_negative() { -1 } else { 1 }
  }
  let order_a = a.sig_digits.length().to_int64() + a.exp10.to_int64()
  let order_b = b.sig_digits.length().to_int64() + b.exp10.to_int64()
  let mag_cmp = if order_a < order_b {
    -1
  } else if order_a > order_b {
    1
  } else {
    @eval.compare_cue_string(a.sig_digits, b.sig_digits)
  }
  if a.is_negative() {
    -mag_cmp
  } else {
    mag_cmp
  }
}

///|
fn bigint_gcd_budgeted(
  a : BigInt,
  b : BigInt,
  budget : @eval.EvalBudget,
) -> BigInt raise SchemaError {
  let mut x = if a < 0N { -a } else { a }
  let mut y = if b < 0N { -b } else { b }
  while !y.is_zero() {
    charge_eval_step(budget)
    let r = x % y
    x = y
    y = r
  }
  x
}

///|
fn is_json_number_multiple_of(
  cand : JsonNumber,
  mult : JsonNumber,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  if cand.is_zero() {
    return true
  }
  let ex = cand.exp10.to_int64()
  let em = mult.exp10.to_int64()
  let delta = ex - em
  if delta < 0L {
    return false
  }
  let ax = @string.parse_bigint(cand.sig_digits, radix=10) catch {
    _ => return false
  }
  let am = @string.parse_bigint(mult.sig_digits, radix=10) catch {
    _ => return false
  }
  let g = bigint_gcd_budgeted(ax, am, budget)
  let mut den = am / g
  let mut c2 = 0L
  let mut c5 = 0L
  while (den % 2N).is_zero() {
    charge_eval_step(budget)
    den = den / 2N
    c2 += 1L
  }
  while (den % 5N).is_zero() {
    charge_eval_step(budget)
    den = den / 5N
    c5 += 1L
  }
  den == 1N && c2 <= delta && c5 <= delta
}

///|
fn count_string_codepoints(
  s : String,
  budget : @eval.EvalBudget,
) -> BigInt raise SchemaError {
  let mut count = 0N
  let mut ticks = 0
  for _ in s {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      charge_eval_step(budget)
    }
    count = count + 1N
  }
  count
}

///|
fn yaml_data_node_to_json_node(
  node : YamlNode,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  charge_eval_step(budget)
  enter_eval_depth(budget)
  defer budget.leave_depth()
  match node {
    Null(sp) => JNull(sp)
    Bool(b, sp) => JBool(b, sp)
    Int(n, sp) => {
      let raw = n.to_string()
      match parse_decimal_string_norm(raw) {
        Ok((negative, sig_digits, exp10)) =>
          JNumber({ raw, negative, sig_digits, exp10, }, sp)
        Err(msg) =>
          raise SchemaError(js_error_at([], SyntaxError, msg, span=sp))
      }
    }
    Float(_, unsigned_raw, is_neg, sp) => {
      let raw = if is_neg { "-\{unsigned_raw}" } else { unsigned_raw }
      match parse_decimal_string_norm(raw) {
        Ok((negative, sig_digits, exp10)) =>
          JNumber({ raw, negative, sig_digits, exp10, }, sp)
        Err(msg) =>
          raise SchemaError(js_error_at([], SyntaxError, msg, span=sp))
      }
    }
    String(s, sp) => JString(s, sp)
    Seq(items, sp) => {
      let elems : Array[JsonNode] = []
      for item in items {
        elems.push(yaml_data_node_to_json_node(item, budget))
      }
      JArray(elems, sp)
    }
    Map(entries, sp) => {
      let j_entries : Array[(String, JsonNode)] = []
      let j_index : Map[String, JsonNode] = Map([])
      for entry in entries {
        let (k, ksp, v) = entry
        if j_index.contains(k) {
          raise_schema_err(
            [k],
            SyntaxError,
            "duplicate YAML mapping key `\{k}`",
            span=ksp,
          )
        }
        let jv = yaml_data_node_to_json_node(v, budget)
        j_entries.push((k, jv))
        j_index[k] = jv
      }
      JObject(j_entries, j_index, sp)
    }
  }
}

///|
fn json_node_to_eval_value(
  node : JsonNode,
  budget : @eval.EvalBudget,
) -> @eval.Value raise SchemaError {
  charge_eval_step(budget)
  enter_eval_depth(budget)
  defer budget.leave_depth()
  match node {
    JNull(_) => @eval.Value::Null
    JBool(b, _) => @eval.Value::Bool(b)
    JString(s, _) => @eval.Value::String(s)
    JNumber(num, sp) => {
      let has_float_syntax = num.raw.contains(".") ||
        num.raw.contains("e") ||
        num.raw.contains("E")
      if !has_float_syntax {
        match num.to_exact_bigint() {
          Ok(bi) => return @eval.Value::Int(bi)
          Err(_) => {
            let parsed = @string.parse_bigint(num.raw, radix=10) catch {
              _ => 0N
            }
            if !parsed.is_zero() || num.is_zero() {
              return @eval.Value::Int(parsed)
            }
          }
        }
      }
      let unsigned_raw = if num.negative && num.raw.has_prefix("-") {
        let chars = num.raw.to_array()
        chars_slice_to_string(chars, 1, chars.length())
      } else {
        num.raw
      }
      match @eval.parse_decimal_literal(unsigned_raw) {
        Ok(d) => @eval.Value::Float(if num.negative { d.neg() } else { d })
        Err(msg) =>
          raise SchemaError(
            js_error_at(
              [],
              ResourceLimit,
              "decimal number `\{num.raw}` exceeds supported range: \{msg}",
              span=sp,
            ),
          )
      }
    }
    JArray(elems, _) => {
      let vals : Array[@eval.Value] = []
      for elem in elems {
        vals.push(json_node_to_eval_value(elem, budget))
      }
      @eval.Value::List({ elems: vals, tail: None, })
    }
    JObject(entries, _, _) => {
      let fields : Array[@eval.StructField] = []
      for entry in entries {
        fields.push({
          name: entry.0,
          kind: Regular,
          constraint: Normal,
          value: json_node_to_eval_value(entry.1, budget),
        })
      }
      @eval.Value::Struct(@eval.StructValue::normalized(fields, [], [], false))
    }
  }
}

///|
priv struct DirectSchemaEvaluator {
  store : SchemaResourceStore
  budget : @eval.EvalBudget
  scope_stack : Array[String]
  mut current_doc_id : String
  mut current_dialect : JsonSchemaDialect
  mut current_vocab : Draft2020VocabSet
  active_evals : Map[String, Bool]
  regex_cache : Map[String, @eval.CompiledRegex]
  assert_content : Bool
  assert_format : Bool
  mut content_depth : Int32
}

///|
fn DirectSchemaEvaluator::new(
  schema : ValidatedDirectSchema,
  budget : @eval.EvalBudget,
  assert_content~ : Bool = false,
  assert_format~ : Bool = false,
) -> DirectSchemaEvaluator {
  {
    store: schema.store,
    budget,
    scope_stack: [],
    current_doc_id: "",
    current_dialect: schema.dialect,
    current_vocab: schema.vocab,
    active_evals: Map([]),
    regex_cache: Map([]),
    assert_content,
    assert_format,
    content_depth: 0,
  }
}

///|
fn DirectSchemaEvaluator::get_regex(
  self : DirectSchemaEvaluator,
  raw_pat : String,
  schema_path : Array[String],
  span : @syntax.Span,
) -> @eval.CompiledRegex raise SchemaError {
  match self.regex_cache.get(raw_pat) {
    Some(re) => re
    None => {
      let re2_pat = import_portable_regex(
        raw_pat,
        schema_path,
        self.budget,
        span~,
      )
      let compiled = match
        @eval.compile_regex_with_budget(re2_pat, self.budget) {
        Ok(c) => c
        Err(e) =>
          if e.kind == ResourceLimit {
            raise SchemaError(e)
          } else {
            raise SchemaError(
              js_error_at(
                schema_path,
                InvalidArg,
                "invalid regex `\{raw_pat}`: \{e.message}",
                span~,
              ),
            )
          }
      }
      self.regex_cache[raw_pat] = compiled
      compiled
    }
  }
}

///|
fn DirectSchemaEvaluator::regex_matches(
  self : DirectSchemaEvaluator,
  re : @eval.CompiledRegex,
  input : String,
) -> Bool raise SchemaError {
  match re.is_match_with_budget(input, self.budget) {
    Ok(b) => b
    Err(e) => raise SchemaError(e)
  }
}

///|
fn DirectSchemaEvaluator::eval_number_keywords(
  self : DirectSchemaEvaluator,
  index : Map[String, JsonNode],
  num : JsonNumber,
  span : @syntax.Span,
  instance_path : Array[String],
  errs : Array[@eval.CueError],
) -> Unit raise SchemaError {
  if !self.current_vocab.validation {
    return
  }
  match index.get("minimum") {
    Some(JNumber(min_n, _)) =>
      if compare_json_numbers(num, min_n) < 0 {
        errs.push(
          js_error_at(
            instance_path,
            BoundsConflict,
            "number `\{num.raw}` is less than minimum `\{min_n.raw}`",
            span~,
          ),
        )
      }
    _ => ()
  }
  match index.get("exclusiveMinimum") {
    Some(JNumber(min_n, _)) =>
      if compare_json_numbers(num, min_n) <= 0 {
        errs.push(
          js_error_at(
            instance_path,
            BoundsConflict,
            "number `\{num.raw}` must be strictly greater than `\{min_n.raw}`",
            span~,
          ),
        )
      }
    _ => ()
  }
  match index.get("maximum") {
    Some(JNumber(max_n, _)) =>
      if compare_json_numbers(num, max_n) > 0 {
        errs.push(
          js_error_at(
            instance_path,
            BoundsConflict,
            "number `\{num.raw}` is greater than maximum `\{max_n.raw}`",
            span~,
          ),
        )
      }
    _ => ()
  }
  match index.get("exclusiveMaximum") {
    Some(JNumber(max_n, _)) =>
      if compare_json_numbers(num, max_n) >= 0 {
        errs.push(
          js_error_at(
            instance_path,
            BoundsConflict,
            "number `\{num.raw}` must be strictly less than `\{max_n.raw}`",
            span~,
          ),
        )
      }
    _ => ()
  }
  match index.get("multipleOf") {
    Some(JNumber(mult_n, _)) =>
      if !is_json_number_multiple_of(num, mult_n, self.budget) {
        errs.push(
          js_error_at(
            instance_path,
            ValueConflict,
            "number `\{num.raw}` is not a multiple of `\{mult_n.raw}`",
            span~,
          ),
        )
      }
    _ => ()
  }
}

///|
fn b64_char_value(ch : Char, is_url : Bool) -> Int32 {
  if ch >= 'A' && ch <= 'Z' {
    ch.to_int() - 'A'.to_int()
  } else if ch >= 'a' && ch <= 'z' {
    26 + (ch.to_int() - 'a'.to_int())
  } else if ch >= '0' && ch <= '9' {
    52 + (ch.to_int() - '0'.to_int())
  } else if !is_url && ch == '+' {
    62
  } else if !is_url && ch == '/' {
    63
  } else if is_url && ch == '-' {
    62
  } else if is_url && ch == '_' {
    63
  } else {
    -1
  }
}

///|
fn decode_base64_bytes(
  s : String,
  is_url : Bool,
  budget : @eval.EvalBudget,
) -> Result[Array[Int32], String] raise SchemaError {
  charge_eval_step(budget)
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 {
    return Ok([])
  }
  let mut pad = 0
  if chars[len - 1] == '=' {
    pad = 1
    if len >= 2 && chars[len - 2] == '=' {
      pad = 2
    }
  }
  for i in 0..<(len - pad) {
    if chars[i] == '=' {
      return Err("unexpected '=' padding in base64 data")
    }
  }
  if !is_url {
    if len % 4 != 0 {
      return Err("base64 length must be a multiple of 4")
    }
  } else if pad > 0 {
    if len % 4 != 0 {
      return Err("padded base64url length must be a multiple of 4")
    }
  } else if len % 4 == 1 {
    return Err("invalid unpadded base64url length")
  }
  let data_len = len - pad
  let out : Array[Int32] = []
  let mut i = 0
  let mut ticks = 0
  while i + 4 <= data_len {
    ticks += 4
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      charge_eval_step(budget)
    }
    let v0 = b64_char_value(chars[i], is_url)
    let v1 = b64_char_value(chars[i + 1], is_url)
    let v2 = b64_char_value(chars[i + 2], is_url)
    let v3 = b64_char_value(chars[i + 3], is_url)
    if v0 < 0 || v1 < 0 || v2 < 0 || v3 < 0 {
      return Err("invalid base64 character")
    }
    out.push((v0 << 2) | (v1 >> 4))
    out.push(((v1 & 0x0F) << 4) | (v2 >> 2))
    out.push(((v2 & 0x03) << 6) | v3)
    i += 4
  }
  let rem = data_len - i
  if rem == 2 {
    let v0 = b64_char_value(chars[i], is_url)
    let v1 = b64_char_value(chars[i + 1], is_url)
    if v0 < 0 || v1 < 0 {
      return Err("invalid base64 character")
    }
    if (v1 & 0x0F) != 0 {
      return Err("non-zero unused base64 padding bits")
    }
    out.push((v0 << 2) | (v1 >> 4))
  } else if rem == 3 {
    let v0 = b64_char_value(chars[i], is_url)
    let v1 = b64_char_value(chars[i + 1], is_url)
    let v2 = b64_char_value(chars[i + 2], is_url)
    if v0 < 0 || v1 < 0 || v2 < 0 {
      return Err("invalid base64 character")
    }
    if (v2 & 0x03) != 0 {
      return Err("non-zero unused base64 padding bits")
    }
    out.push((v0 << 2) | (v1 >> 4))
    out.push(((v1 & 0x0F) << 4) | (v2 >> 2))
  }
  Ok(out)
}

///|
fn validate_7bit_string(
  s : String,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  charge_eval_step(budget)
  let mut ticks = 0
  for ch in s {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      charge_eval_step(budget)
    }
    if ch.to_int() > 0x7F {
      return false
    }
  }
  true
}

///|
fn DirectSchemaEvaluator::eval_string_keywords(
  self : DirectSchemaEvaluator,
  index : Map[String, JsonNode],
  schema_path : Array[String],
  s : String,
  span : @syntax.Span,
  instance_path : Array[String],
  ann : EvalAnnotations,
  errs : Array[@eval.CueError],
) -> Unit raise SchemaError {
  if self.current_vocab.validation {
    let min_opt = match index.get("minLength") {
      Some(n) => Some(expect_non_neg_int_keyword(n, "minLength", schema_path))
      None => None
    }
    let max_opt = match index.get("maxLength") {
      Some(n) => Some(expect_non_neg_int_keyword(n, "maxLength", schema_path))
      None => None
    }
    if min_opt is Some(_) || max_opt is Some(_) {
      let len = count_string_codepoints(s, self.budget)
      match min_opt {
        Some(mn) if len < mn =>
          errs.push(
            js_error_at(
              instance_path,
              BoundsConflict,
              "string length \{len} is less than minLength \{mn}",
              span~,
            ),
          )
        _ => ()
      }
      match max_opt {
        Some(mx) if len > mx =>
          errs.push(
            js_error_at(
              instance_path,
              BoundsConflict,
              "string length \{len} is greater than maxLength \{mx}",
              span~,
            ),
          )
        _ => ()
      }
    }
    match index.get("pattern") {
      Some(JString(raw_pat, psp)) => {
        let re = self.get_regex(raw_pat, push_path(schema_path, "pattern"), psp)
        if !self.regex_matches(re, s) {
          errs.push(
            js_error_at(
              instance_path,
              RegexConflict,
              "string does not match pattern `\{raw_pat}`",
              span~,
            ),
          )
        }
      }
      _ => ()
    }
  }
  let format_asserting = self.current_vocab.format_assertion ||
    (
      self.assert_format &&
      (self.current_dialect == Draft07 || self.current_vocab.format_annotation)
    )
  if format_asserting {
    match index.get("format") {
      Some(JString(fmt_name, fmt_sp)) =>
        if is_unimplemented_idna_format(fmt_name) {
          raise SchemaError(
            js_error_at(
              push_path(schema_path, "format"),
              InvalidArg,
              "format assertion for `\{fmt_name}` requires IDNA 2008 / UTS #46 tables (scheduled for Wave 9); default annotation-only mode accepts it without assertion",
              span=fmt_sp,
            ),
          )
        } else {
          match
            validate_json_schema_format(
              fmt_name,
              s,
              self.current_dialect,
              self.budget,
            ) {
            Ok(_) => ()
            Err(reason) =>
              errs.push(
                js_error_at(
                  instance_path,
                  ValueConflict,
                  "string does not match format `\{fmt_name}`: \{reason}",
                  span~,
                ),
              )
          }
        }
      _ => ()
    }
  }
  if !self.current_vocab.content {
    return
  }
  let ce_opt : String? = match index.get("contentEncoding") {
    Some(JString(ce, _)) => Some(ce)
    _ => None
  }
  let cmt_opt : String? = match index.get("contentMediaType") {
    Some(JString(cmt, _)) => Some(cmt)
    _ => None
  }
  let cs_opt : JsonNode? = if self.current_dialect == Draft2020_12 {
    match index.get("contentSchema") {
      Some(JBool(_, _) as cs) | Some(JObject(_, _, _) as cs) => Some(cs)
      _ => None
    }
  } else {
    None
  }
  if ce_opt is None && cmt_opt is None {
    return
  }
  let ann_cs : JsonNode? = match cmt_opt {
    Some(_) => cs_opt
    None => None
  }
  ann.content_annotations.push({
    instance_path: instance_path.copy(),
    schema_path: schema_path.copy(),
    content_encoding: ce_opt,
    content_media_type: cmt_opt,
    content_schema: ann_cs,
  })
  if !self.assert_content {
    return
  }
  let mut payload_str = s
  match ce_opt {
    Some(enc) => {
      let enc_lower = ascii_lower_string(enc)
      if enc_lower == "base64" || enc_lower == "base64url" {
        let is_url = enc_lower == "base64url"
        match decode_base64_bytes(s, is_url, self.budget) {
          Err(msg) => {
            errs.push(
              js_error_at(
                instance_path,
                ValueConflict,
                "string is not valid \{enc_lower}: \{msg}",
                span~,
              ),
            )
            return
          }
          Ok(bytes) =>
            if cmt_opt is Some(_) {
              match decode_utf8_bytes(bytes) {
                Err(uerr) => {
                  errs.push(
                    js_error_at(
                      instance_path,
                      ValueConflict,
                      "decoded `contentEncoding` payload is not valid UTF-8: \{uerr}",
                      span~,
                    ),
                  )
                  return
                }
                Ok(decoded) => payload_str = decoded
              }
            }
        }
      } else if enc_lower == "7bit" {
        if !validate_7bit_string(s, self.budget) {
          errs.push(
            js_error_at(
              instance_path,
              ValueConflict,
              "string contains non-7bit ASCII character",
              span~,
            ),
          )
          return
        }
      } else {
        raise SchemaError(
          js_error_at(
            push_path(schema_path, "contentEncoding"),
            InvalidArg,
            "unsupported `contentEncoding` `\{enc}` (supported: base64, base64url, 7bit)",
            span~,
          ),
        )
      }
    }
    None => ()
  }
  match cmt_opt {
    Some(mt) => {
      if !is_supported_json_media_type(mt) {
        raise SchemaError(
          js_error_at(
            push_path(schema_path, "contentMediaType"),
            InvalidArg,
            "unsupported `contentMediaType` `\{mt}` (supported: application/json or <type>/<subtype>+json with optional `; charset=utf-8`)",
            span~,
          ),
        )
      }
      charge_eval_step(self.budget)
      match self.budget.check_source_bytes(utf8_string_byte_len(payload_str)) {
        Err(e) =>
          raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let decoded_opt : JsonNode? = Some(
        parse_strict_json_node_with_options(
          payload_str,
          self.budget,
          max_abs_exp=100_000,
          exp_err_kind=ResourceLimit,
          check_bytes=false,
        ),
      ) catch {
        SchemaError(err) =>
          if err.kind == ResourceLimit {
            raise SchemaError(err)
          } else {
            errs.push(
              js_error_at(
                instance_path,
                ValueConflict,
                "string content is not valid `\{mt}`: \{err.message}",
                span~,
              ),
            )
            None
          }
      }
      match decoded_opt {
        None => return
        Some(decoded_node) =>
          match cs_opt {
            Some(cs_node) => {
              self.content_depth += 1
              defer {
                self.content_depth -= 1
              }
              match
                self.eval_subschema(
                  cs_node,
                  push_path(schema_path, "contentSchema"),
                  decoded_node,
                  instance_path,
                ) {
                Ok(decoded_ann) => ann.merge_content(decoded_ann)
                Err(ce) => append_cue_errors(errs, ce)
              }
            }
            None => ()
          }
      }
    }
    None => ()
  }
}

///|
fn DirectSchemaEvaluator::eval_array_keywords(
  self : DirectSchemaEvaluator,
  index : Map[String, JsonNode],
  schema_path : Array[String],
  elems : Array[JsonNode],
  span : @syntax.Span,
  instance_path : Array[String],
  ann : EvalAnnotations,
  errs : Array[@eval.CueError],
) -> Unit raise SchemaError {
  if self.current_vocab.validation {
    let count_bi = BigInt::from_int(elems.length())
    match index.get("minItems") {
      Some(n) => {
        let mn = expect_non_neg_int_keyword(n, "minItems", schema_path)
        if count_bi < mn {
          errs.push(
            js_error_at(
              instance_path,
              BoundsConflict,
              "array has \{elems.length()} items, expected at least \{mn}",
              span~,
            ),
          )
        }
      }
      None => ()
    }
    match index.get("maxItems") {
      Some(n) => {
        let mx = expect_non_neg_int_keyword(n, "maxItems", schema_path)
        if count_bi > mx {
          errs.push(
            js_error_at(
              instance_path,
              BoundsConflict,
              "array has \{elems.length()} items, expected at most \{mx}",
              span~,
            ),
          )
        }
      }
      None => ()
    }
    match index.get("uniqueItems") {
      Some(JBool(true, _)) => {
        let buckets : Map[Int32, Array[JsonNode]] = Map([])
        let mut dup_found = false
        for elem in elems {
          if dup_found {
            break
          }
          charge_eval_step(self.budget)
          let h = json_node_hash(elem, self.budget)
          match buckets.get(h) {
            Some(arr) => {
              for prev in arr {
                if json_nodes_equal(prev, elem, self.budget) {
                  errs.push(
                    js_error_at(
                      instance_path,
                      ValueConflict,
                      "array items must be unique",
                      span=elem.span(),
                    ),
                  )
                  dup_found = true
                  break
                }
              }
              if !dup_found {
                arr.push(elem)
              }
            }
            None => buckets[h] = [elem]
          }
        }
      }
      _ => ()
    }
  }
  if self.current_vocab.applicator {
    if self.current_dialect == Draft2020_12 {
      let mut prefix_len = 0
      match index.get("prefixItems") {
        Some(JArray(p_schemas, _)) => {
          prefix_len = p_schemas.length()
          let ppath = push_path(schema_path, "prefixItems")
          let limit = if elems.length() < prefix_len {
            elems.length()
          } else {
            prefix_len
          }
          let prefix_anns : Array[EvalAnnotations] = []
          let mut prefix_ok = true
          for i in 0..<limit {
            match
              self.eval_subschema(
                p_schemas[i],
                push_path(ppath, i.to_string()),
                elems[i],
                push_path(instance_path, i.to_string()),
              ) {
              Ok(ca) => prefix_anns.push(ca)
              Err(ce) => {
                prefix_ok = false
                append_cue_errors(errs, ce)
              }
            }
          }
          if prefix_ok {
            for i in 0..<limit {
              ann.eval_items[i] = true
            }
            for ca in prefix_anns {
              ann.merge_content(ca)
            }
          }
        }
        _ => ()
      }
      match index.get("items") {
        Some(items_schema) => {
          let ipath = push_path(schema_path, "items")
          let item_anns : Array[EvalAnnotations] = []
          let mut items_ok = true
          for i in prefix_len..<elems.length() {
            match
              self.eval_subschema(
                items_schema,
                ipath,
                elems[i],
                push_path(instance_path, i.to_string()),
              ) {
              Ok(ca) => item_anns.push(ca)
              Err(ce) => {
                items_ok = false
                append_cue_errors(errs, ce)
              }
            }
          }
          if items_ok {
            for i in prefix_len..<elems.length() {
              ann.eval_items[i] = true
            }
            if prefix_len == 0 || elems.length() > prefix_len {
              ann.all_items = true
            }
            for ca in item_anns {
              ann.merge_content(ca)
            }
          }
        }
        None => ()
      }
    } else {
      // Draft-07
      match index.get("items") {
        Some(JArray(tuple_schemas, _)) => {
          let ipath = push_path(schema_path, "items")
          let tuple_len = tuple_schemas.length()
          let limit = if elems.length() < tuple_len {
            elems.length()
          } else {
            tuple_len
          }
          for i in 0..<limit {
            match
              self.eval_subschema(
                tuple_schemas[i],
                push_path(ipath, i.to_string()),
                elems[i],
                push_path(instance_path, i.to_string()),
              ) {
              Ok(ca) => ann.merge_content(ca)
              Err(ce) => append_cue_errors(errs, ce)
            }
          }
          match index.get("additionalItems") {
            Some(addl_schema) => {
              let apath = push_path(schema_path, "additionalItems")
              for i in tuple_len..<elems.length() {
                match
                  self.eval_subschema(
                    addl_schema,
                    apath,
                    elems[i],
                    push_path(instance_path, i.to_string()),
                  ) {
                  Ok(ca) => ann.merge_content(ca)
                  Err(ce) => append_cue_errors(errs, ce)
                }
              }
            }
            None => ()
          }
        }
        Some(single_schema) => {
          let ipath = push_path(schema_path, "items")
          for i, elem in elems {
            match
              self.eval_subschema(
                single_schema,
                ipath,
                elem,
                push_path(instance_path, i.to_string()),
              ) {
              Ok(ca) => ann.merge_content(ca)
              Err(ce) => append_cue_errors(errs, ce)
            }
          }
        }
        None => ()
      }
    }
    match index.get("contains") {
      Some(c_schema) => {
        let cpath = push_path(schema_path, "contains")
        let matched_indices : Array[Int32] = []
        let matched_anns : Array[EvalAnnotations] = []
        for i, elem in elems {
          match
            self.eval_subschema(
              c_schema,
              cpath,
              elem,
              push_path(instance_path, i.to_string()),
            ) {
            Ok(ca) => {
              matched_indices.push(i)
              matched_anns.push(ca)
            }
            Err(_) => ()
          }
        }
        let match_count = BigInt::from_int(matched_indices.length())
        let min_req = if self.current_dialect == Draft2020_12 &&
          self.current_vocab.validation {
          match index.get("minContains") {
            Some(n) => expect_non_neg_int_keyword(n, "minContains", schema_path)
            None => 1N
          }
        } else {
          1N
        }
        let max_req_opt : BigInt? = if self.current_dialect == Draft2020_12 &&
          self.current_vocab.validation {
          match index.get("maxContains") {
            Some(n) =>
              Some(expect_non_neg_int_keyword(n, "maxContains", schema_path))
            None => None
          }
        } else {
          None
        }
        let min_ok = match_count >= min_req
        let max_ok = match max_req_opt {
          Some(mx) => match_count <= mx
          None => true
        }
        if min_ok && max_ok {
          for idx in matched_indices {
            ann.eval_items[idx] = true
          }
          for ca in matched_anns {
            ann.merge_content(ca)
          }
        } else {
          errs.push(
            js_error_at(
              instance_path,
              ValueConflict,
              "array matched \{match_count} elements for `contains` (min=\{min_req})",
              span~,
            ),
          )
        }
      }
      None => ()
    }
  }
}

///|
fn DirectSchemaEvaluator::eval_object_keywords(
  self : DirectSchemaEvaluator,
  index : Map[String, JsonNode],
  schema_path : Array[String],
  inst_entries : Array[(String, JsonNode)],
  inst_index : Map[String, JsonNode],
  instance : JsonNode,
  span : @syntax.Span,
  instance_path : Array[String],
  ann : EvalAnnotations,
  errs : Array[@eval.CueError],
) -> Unit raise SchemaError {
  if self.current_vocab.validation {
    let prop_count = BigInt::from_int(inst_entries.length())
    match index.get("minProperties") {
      Some(n) => {
        let mn = expect_non_neg_int_keyword(n, "minProperties", schema_path)
        if prop_count < mn {
          errs.push(
            js_error_at(
              instance_path,
              BoundsConflict,
              "object has \{inst_entries.length()} properties, expected at least \{mn}",
              span~,
            ),
          )
        }
      }
      None => ()
    }
    match index.get("maxProperties") {
      Some(n) => {
        let mx = expect_non_neg_int_keyword(n, "maxProperties", schema_path)
        if prop_count > mx {
          errs.push(
            js_error_at(
              instance_path,
              BoundsConflict,
              "object has \{inst_entries.length()} properties, expected at most \{mx}",
              span~,
            ),
          )
        }
      }
      None => ()
    }
    match index.get("required") {
      Some(JArray(req_items, _)) =>
        for req_item in req_items {
          match req_item {
            JString(req_k, _) =>
              if !inst_index.contains(req_k) {
                errs.push(
                  js_error_at(
                    push_path(instance_path, req_k),
                    MissingRequired,
                    "missing required property `\{req_k}`",
                    span~,
                  ),
                )
              }
            _ => ()
          }
        }
      _ => ()
    }
    if self.current_dialect == Draft2020_12 {
      match index.get("dependentRequired") {
        Some(JObject(deps, _, _)) =>
          for dep in deps {
            let (trigger, req_arr) = dep
            if inst_index.contains(trigger) {
              match req_arr {
                JArray(reqs, _) =>
                  for r in reqs {
                    match r {
                      JString(rk, _) =>
                        if !inst_index.contains(rk) {
                          errs.push(
                            js_error_at(
                              push_path(instance_path, rk),
                              MissingRequired,
                              "missing dependentRequired property `\{rk}` (triggered by `\{trigger}`)",
                              span~,
                            ),
                          )
                        }
                      _ => ()
                    }
                  }
                _ => ()
              }
            }
          }
        _ => ()
      }
    } else {
      match index.get("dependencies") {
        Some(JObject(deps, _, _)) =>
          for dep in deps {
            let (trigger, dep_val) = dep
            if inst_index.contains(trigger) {
              match dep_val {
                JArray(reqs, _) =>
                  for r in reqs {
                    match r {
                      JString(rk, _) =>
                        if !inst_index.contains(rk) {
                          errs.push(
                            js_error_at(
                              push_path(instance_path, rk),
                              MissingRequired,
                              "missing dependent property `\{rk}` (triggered by `\{trigger}`)",
                              span~,
                            ),
                          )
                        }
                      _ => ()
                    }
                  }
                _ => ()
              }
            }
          }
        _ => ()
      }
    }
  }
  if self.current_vocab.applicator {
    match index.get("propertyNames") {
      Some(pn_schema) => {
        let pn_path = push_path(schema_path, "propertyNames")
        for entry in inst_entries {
          let key = entry.0
          // propertyNames validates keys in fresh scope without marking properties as evaluated.
          match
            self.eval_subschema(
              pn_schema,
              pn_path,
              JString(key, span),
              push_path(instance_path, key),
            ) {
            Ok(ca) => ann.merge_content(ca)
            Err(ce) => append_cue_errors(errs, ce)
          }
        }
      }
      None => ()
    }
    let sib_props : Map[String, Bool] = Map([])
    match index.get("properties") {
      Some(JObject(prop_entries, _, _)) => {
        let ppath = push_path(schema_path, "properties")
        for pe in prop_entries {
          let (pk, p_schema) = pe
          sib_props[pk] = true
          match inst_index.get(pk) {
            Some(val_node) =>
              match
                self.eval_subschema(
                  p_schema,
                  push_path(ppath, pk),
                  val_node,
                  push_path(instance_path, pk),
                ) {
                Ok(ca) => {
                  ann.eval_props[pk] = true
                  ann.merge_content(ca)
                }
                Err(ce) => append_cue_errors(errs, ce)
              }
            None => ()
          }
        }
      }
      _ => ()
    }
    let sib_pat_regexes : Array[@eval.CompiledRegex] = []
    match index.get("patternProperties") {
      Some(JObject(pp_entries, _, _)) => {
        let pppath = push_path(schema_path, "patternProperties")
        for pe in pp_entries {
          let (raw_pat, pp_schema) = pe
          let pe_path = push_path(pppath, raw_pat)
          let re = self.get_regex(raw_pat, pe_path, pp_schema.span())
          sib_pat_regexes.push(re)
          for inst_entry in inst_entries {
            let (ik, iv) = inst_entry
            if self.regex_matches(re, ik) {
              match
                self.eval_subschema(
                  pp_schema,
                  pe_path,
                  iv,
                  push_path(instance_path, ik),
                ) {
                Ok(ca) => {
                  ann.eval_props[ik] = true
                  ann.merge_content(ca)
                }
                Err(ce) => append_cue_errors(errs, ce)
              }
            }
          }
        }
      }
      _ => ()
    }
    match index.get("additionalProperties") {
      Some(ap_schema) => {
        let ap_path = push_path(schema_path, "additionalProperties")
        for inst_entry in inst_entries {
          let (ik, iv) = inst_entry
          let mut covered = sib_props.contains(ik)
          if !covered {
            for re in sib_pat_regexes {
              if self.regex_matches(re, ik) {
                covered = true
                break
              }
            }
          }
          if !covered {
            match
              self.eval_subschema(
                ap_schema,
                ap_path,
                iv,
                push_path(instance_path, ik),
              ) {
              Ok(ca) => {
                ann.eval_props[ik] = true
                ann.merge_content(ca)
              }
              Err(ce) =>
                match ap_schema {
                  JBool(false, _) =>
                    errs.push(
                      js_error_at(
                        push_path(instance_path, ik),
                        FieldNotAllowed,
                        "additional property `\{ik}` is not allowed",
                        span=iv.span(),
                      ),
                    )
                  _ => append_cue_errors(errs, ce)
                }
            }
          }
        }
      }
      None => ()
    }
    if self.current_dialect == Draft2020_12 {
      match index.get("dependentSchemas") {
        Some(JObject(deps, _, _)) => {
          let dpath = push_path(schema_path, "dependentSchemas")
          for dep in deps {
            let (trigger, d_schema) = dep
            if inst_index.contains(trigger) {
              match
                self.eval_subschema(
                  d_schema,
                  push_path(dpath, trigger),
                  instance,
                  instance_path,
                ) {
                Ok(dep_ann) => ann.merge(dep_ann)
                Err(ce) => append_cue_errors(errs, ce)
              }
            }
          }
        }
        _ => ()
      }
    } else {
      match index.get("dependencies") {
        Some(JObject(deps, _, _)) => {
          let dpath = push_path(schema_path, "dependencies")
          for dep in deps {
            let (trigger, d_val) = dep
            if inst_index.contains(trigger) {
              match d_val {
                JBool(_, _) | JObject(_, _, _) =>
                  match
                    self.eval_subschema(
                      d_val,
                      push_path(dpath, trigger),
                      instance,
                      instance_path,
                    ) {
                    Ok(dep_ann) => ann.merge(dep_ann)
                    Err(ce) => append_cue_errors(errs, ce)
                  }
                _ => ()
              }
            }
          }
        }
        _ => ()
      }
    }
  }
}

///|
fn DirectSchemaEvaluator::eval_target_subschema(
  self : DirectSchemaEvaluator,
  target : ResolvedSchemaTarget,
  instance : JsonNode,
  instance_path : Array[String],
) -> Result[EvalAnnotations, Array[@eval.CueError]] raise SchemaError {
  let saved_doc_id = self.current_doc_id
  let saved_dialect = self.current_dialect
  let saved_vocab = self.current_vocab
  self.current_doc_id = target.doc_id
  self.current_dialect = target.dialect
  self.current_vocab = target.vocab
  defer {
    self.current_doc_id = saved_doc_id
    self.current_dialect = saved_dialect
    self.current_vocab = saved_vocab
  }
  self.eval_subschema(target.node, target.segs, instance, instance_path)
}

///|
fn DirectSchemaEvaluator::eval_subschema(
  self : DirectSchemaEvaluator,
  node : JsonNode,
  schema_path : Array[String],
  instance : JsonNode,
  instance_path : Array[String],
) -> Result[EvalAnnotations, Array[@eval.CueError]] raise SchemaError {
  charge_eval_step(self.budget)
  enter_eval_depth(self.budget)
  defer self.budget.leave_depth()
  let schema_ptr_key = make_node_key(self.current_doc_id, schema_path)
  let cur_res_uri = resolve_owning_resource_in(
    self.store,
    self.current_doc_id,
    schema_path,
  )
  let mut pushed_scope = false
  if !self.scope_stack.contains(cur_res_uri) {
    self.scope_stack.push(cur_res_uri)
    pushed_scope = true
  }
  defer (if pushed_scope { let _ = self.scope_stack.pop() })
  let dyn_key = compute_dynamic_bindings_key_in(
    self.store.resources,
    self.store.has_any_dynamic_anchor,
    self.scope_stack,
    self.budget,
  )
  let inst_ptr_key = canonical_pointer_key(instance_path)
  let active_key = "\{schema_ptr_key}|\{dyn_key}|\{inst_ptr_key}|c\{self.content_depth}"
  if self.active_evals.contains(active_key) {
    raise SchemaError(
      js_error_at(
        schema_path,
        CycleError,
        "unguarded cyclic schema evaluation at `\{schema_ptr_key}`",
        span=node.span(),
      ),
    )
  }
  self.active_evals[active_key] = true
  defer {
    let _ = self.active_evals.remove(active_key)
  }
  let index = match node {
    JBool(true, _) => return Ok(EvalAnnotations::empty())
    JBool(false, _) =>
      return Err([
        js_error_at(
          instance_path,
          ValueConflict,
          "value rejected by boolean schema `false`",
          span=instance.span(),
        ),
      ])
    JObject(_, idx, _) => idx
    _ =>
      raise SchemaError(
        js_error_at(
          schema_path,
          InvalidArg,
          "schema must be a JSON object or boolean",
          span=node.span(),
        ),
      )
  }
  let saved_dialect = self.current_dialect
  let saved_vocab = self.current_vocab
  defer {
    self.current_dialect = saved_dialect
    self.current_vocab = saved_vocab
  }
  match index.get("$schema") {
    Some(JString(uri, sp)) => {
      let cur_base : ParsedUri? = if schema_path.is_empty() {
        None
      } else {
        match self.store.resources.get(cur_res_uri) {
          Some(r) => Some(r.parsed_base)
          None => None
        }
      }
      let (d, v) = resolve_dialect_and_vocab_in(
        self.store,
        uri,
        push_path(schema_path, "$schema"),
        sp,
        self.budget,
        [],
        base_uri=cur_base,
      )
      self.current_dialect = d
      self.current_vocab = v
    }
    _ => ()
  }
  // Draft-07 `$ref` ignores all sibling keywords.
  if self.current_dialect == Draft07 {
    match index.get("$ref") {
      Some(JString(ref_str, sp)) => {
        let target = resolve_schema_reference_in(
          self.store,
          self.current_doc_id,
          self.current_dialect,
          self.current_vocab,
          self.scope_stack,
          ref_str,
          false,
          schema_path,
          push_path(schema_path, "$ref"),
          sp,
          self.budget,
        )
        return self.eval_target_subschema(target, instance, instance_path)
      }
      _ => ()
    }
  }
  let ann = EvalAnnotations::empty()
  let errs : Array[@eval.CueError] = []
  let inst_span = instance.span()
  if self.current_vocab.validation {
    // 1. `type`
    match index.get("type") {
      Some(type_node) => {
        fn matches_type_name(name : String, inst : JsonNode) -> Bool {
          match (name, inst) {
            ("null", JNull(_)) => true
            ("boolean", JBool(_, _)) => true
            ("integer", JNumber(n, _)) => n.is_integer()
            ("number", JNumber(_, _)) => true
            ("string", JString(_, _)) => true
            ("array", JArray(_, _)) => true
            ("object", JObject(_, _, _)) => true
            _ => false
          }
        }
        let matched = match type_node {
          JString(tname, _) => matches_type_name(tname, instance)
          JArray(tlist, _) => {
            let mut ok = false
            for item in tlist {
              match item {
                JString(tname, _) =>
                  if matches_type_name(tname, instance) {
                    ok = true
                    break
                  }
                _ => ()
              }
            }
            ok
          }
          _ => false
        }
        if !matched {
          errs.push(
            js_error_at(
              instance_path,
              TypeConflict,
              "value does not match JSON Schema `type` constraint",
              span=inst_span,
            ),
          )
        }
      }
      None => ()
    }
    // 2. `const` & `enum`
    match index.get("const") {
      Some(cval) =>
        if !json_nodes_equal(instance, cval, self.budget) {
          errs.push(
            js_error_at(
              instance_path,
              ValueConflict,
              "value does not match `const`",
              span=inst_span,
            ),
          )
        }
      None => ()
    }
    match index.get("enum") {
      Some(JArray(enum_items, _)) => {
        let mut found = false
        for item in enum_items {
          if json_nodes_equal(instance, item, self.budget) {
            found = true
            break
          }
        }
        if !found {
          errs.push(
            js_error_at(
              instance_path,
              ValueConflict,
              "value does not match any element of `enum`",
              span=inst_span,
            ),
          )
        }
      }
      _ => ()
    }
  }
  // 3. Type-specific keywords (ignored when instance has a different JSON type)
  match instance {
    JNumber(num, sp) =>
      self.eval_number_keywords(index, num, sp, instance_path, errs)
    JString(s, sp) =>
      self.eval_string_keywords(
        index, schema_path, s, sp, instance_path, ann, errs,
      )
    JArray(elems, sp) =>
      self.eval_array_keywords(
        index, schema_path, elems, sp, instance_path, ann, errs,
      )
    JObject(inst_entries, inst_index, sp) =>
      self.eval_object_keywords(
        index, schema_path, inst_entries, inst_index, instance, sp, instance_path,
        ann, errs,
      )
    _ => ()
  }
  // 4. Draft 2020-12 `$ref` & `$dynamicRef` (apply alongside sibling keywords)
  if self.current_dialect == Draft2020_12 {
    match index.get("$ref") {
      Some(JString(ref_str, sp)) => {
        let target = resolve_schema_reference_in(
          self.store,
          self.current_doc_id,
          self.current_dialect,
          self.current_vocab,
          self.scope_stack,
          ref_str,
          false,
          schema_path,
          push_path(schema_path, "$ref"),
          sp,
          self.budget,
        )
        match self.eval_target_subschema(target, instance, instance_path) {
          Ok(ref_ann) => ann.merge(ref_ann)
          Err(ce) => append_cue_errors(errs, ce)
        }
      }
      _ => ()
    }
    match index.get("$dynamicRef") {
      Some(JString(dref_str, sp)) => {
        let target = resolve_schema_reference_in(
          self.store,
          self.current_doc_id,
          self.current_dialect,
          self.current_vocab,
          self.scope_stack,
          dref_str,
          true,
          schema_path,
          push_path(schema_path, "$dynamicRef"),
          sp,
          self.budget,
        )
        match self.eval_target_subschema(target, instance, instance_path) {
          Ok(dref_ann) => ann.merge(dref_ann)
          Err(ce) => append_cue_errors(errs, ce)
        }
      }
      _ => ()
    }
  }
  // 5. Combinators & Conditionals (`allOf`, `anyOf`, `oneOf`, `not`, `if`/`then`/`else`)
  if self.current_vocab.applicator {
    match index.get("allOf") {
      Some(JArray(branches, _)) => {
        let apath = push_path(schema_path, "allOf")
        let branch_anns : Array[EvalAnnotations] = []
        let mut all_ok = true
        for i, br in branches {
          match
            self.eval_subschema(
              br,
              push_path(apath, i.to_string()),
              instance,
              instance_path,
            ) {
            Ok(ba) => branch_anns.push(ba)
            Err(ce) => {
              all_ok = false
              append_cue_errors(errs, ce)
            }
          }
        }
        if all_ok {
          for ba in branch_anns {
            ann.merge(ba)
          }
        }
      }
      _ => ()
    }
    match index.get("anyOf") {
      Some(JArray(branches, _)) => {
        // Evaluate ALL branches (no short-circuit) so all passing annotations merge.
        let apath = push_path(schema_path, "anyOf")
        let pass_anns : Array[EvalAnnotations] = []
        for i, br in branches {
          match
            self.eval_subschema(
              br,
              push_path(apath, i.to_string()),
              instance,
              instance_path,
            ) {
            Ok(ba) => pass_anns.push(ba)
            Err(_) => ()
          }
        }
        if pass_anns.is_empty() {
          errs.push(
            js_error_at(
              instance_path,
              ValueConflict,
              "value does not match any schema in `anyOf`",
              span=inst_span,
            ),
          )
        } else {
          for ba in pass_anns {
            ann.merge(ba)
          }
        }
      }
      _ => ()
    }
    match index.get("oneOf") {
      Some(JArray(branches, _)) => {
        // Evaluate ALL branches; merge ONLY if exact match count == 1.
        let opath = push_path(schema_path, "oneOf")
        let mut pass_count = 0
        let mut sole_ann : EvalAnnotations? = None
        for i, br in branches {
          match
            self.eval_subschema(
              br,
              push_path(opath, i.to_string()),
              instance,
              instance_path,
            ) {
            Ok(ba) => {
              pass_count += 1
              if pass_count == 1 {
                sole_ann = Some(ba)
              } else {
                sole_ann = None
              }
            }
            Err(_) => ()
          }
        }
        if pass_count == 1 {
          match sole_ann {
            Some(sa) => ann.merge(sa)
            None => ()
          }
        } else {
          errs.push(
            js_error_at(
              instance_path,
              ValueConflict,
              "value matched \{pass_count} schemas in `oneOf`, expected exactly 1",
              span=inst_span,
            ),
          )
        }
      }
      _ => ()
    }
    match index.get("not") {
      Some(not_schema) =>
        match
          self.eval_subschema(
            not_schema,
            push_path(schema_path, "not"),
            instance,
            instance_path,
          ) {
          Ok(_) =>
            errs.push(
              js_error_at(
                instance_path,
                ValueConflict,
                "value must not match `not` schema",
                span=inst_span,
              ),
            )
          Err(_) => ()
        }
      None => ()
    }
    match index.get("if") {
      Some(if_schema) =>
        match
          self.eval_subschema(
            if_schema,
            push_path(schema_path, "if"),
            instance,
            instance_path,
          ) {
          Ok(if_ann) => {
            ann.merge(if_ann)
            match index.get("then") {
              Some(then_schema) =>
                match
                  self.eval_subschema(
                    then_schema,
                    push_path(schema_path, "then"),
                    instance,
                    instance_path,
                  ) {
                  Ok(then_ann) => ann.merge(then_ann)
                  Err(ce) => append_cue_errors(errs, ce)
                }
              None => ()
            }
          }
          Err(_) =>
            match index.get("else") {
              Some(else_schema) =>
                match
                  self.eval_subschema(
                    else_schema,
                    push_path(schema_path, "else"),
                    instance,
                    instance_path,
                  ) {
                  Ok(else_ann) => ann.merge(else_ann)
                  Err(ce) => append_cue_errors(errs, ce)
                }
              None => ()
            }
        }
      None => ()
    }
  }
  if !errs.is_empty() {
    return Err(errs)
  }
  // 6. `unevaluatedProperties` & `unevaluatedItems` (Draft 2020-12 only,
  //    evaluated strictly AFTER all sibling keywords + `$ref` + `$dynamicRef`).
  if self.current_dialect == Draft2020_12 && self.current_vocab.unevaluated {
    match index.get("unevaluatedProperties") {
      Some(up_schema) =>
        match instance {
          JObject(inst_entries, _, _) =>
            if !ann.all_props {
              let up_path = push_path(schema_path, "unevaluatedProperties")
              let mut up_ok = true
              for inst_entry in inst_entries {
                let (ik, iv) = inst_entry
                if !ann.eval_props.contains(ik) {
                  match
                    self.eval_subschema(
                      up_schema,
                      up_path,
                      iv,
                      push_path(instance_path, ik),
                    ) {
                    Ok(ca) => {
                      ann.eval_props[ik] = true
                      ann.merge_content(ca)
                    }
                    Err(ce) => {
                      up_ok = false
                      match up_schema {
                        JBool(false, _) =>
                          errs.push(
                            js_error_at(
                              push_path(instance_path, ik),
                              FieldNotAllowed,
                              "unevaluated property `\{ik}` is not allowed",
                              span=iv.span(),
                            ),
                          )
                        _ => append_cue_errors(errs, ce)
                      }
                    }
                  }
                }
              }
              if up_ok {
                ann.all_props = true
              }
            }
          _ => ()
        }
      None => ()
    }
    match index.get("unevaluatedItems") {
      Some(ui_schema) =>
        match instance {
          JArray(elems, _) =>
            if !ann.all_items {
              let ui_path = push_path(schema_path, "unevaluatedItems")
              let mut ui_ok = true
              for i, elem in elems {
                if !ann.eval_items.contains(i) {
                  match
                    self.eval_subschema(
                      ui_schema,
                      ui_path,
                      elem,
                      push_path(instance_path, i.to_string()),
                    ) {
                    Ok(ca) => {
                      ann.eval_items[i] = true
                      ann.merge_content(ca)
                    }
                    Err(ce) => {
                      ui_ok = false
                      match ui_schema {
                        JBool(false, _) =>
                          errs.push(
                            js_error_at(
                              push_path(instance_path, i.to_string()),
                              FieldNotAllowed,
                              "unevaluated item at index \{i} is not allowed",
                              span=elem.span(),
                            ),
                          )
                        _ => append_cue_errors(errs, ce)
                      }
                    }
                  }
                }
              }
              if ui_ok {
                ann.all_items = true
              }
            }
          _ => ()
        }
      None => ()
    }
  }
  if errs.is_empty() {
    Ok(ann)
  } else {
    Err(errs)
  }
}

///|
fn eval_json_schema_direct_with_annotations(
  schema_json : String,
  data : String,
  config : @eval.EvalConfig,
  def_name~ : String = "#Schema",
  is_yaml_data~ : Bool = false,
  external_resources? : Map[String, String],
  assert_content~ : Bool = false,
  assert_format~ : Bool = false,
) -> Result[(@eval.Value, EvalAnnotations), Array[@eval.CueError]] {
  if !is_valid_cue_def_name(def_name) {
    return Err([
      @eval.CueError::new(
        InvalidArg,
        "invalid CUE definition name `\{def_name}` (expected `#Ident` or `_#Ident`)",
      ),
    ])
  }
  match check_total_source_bytes([schema_json], config.limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let budget = @eval.EvalBudget::new(config.limits)
  let store = SchemaResourceStore::new(
    external_resources,
    budget,
    allow_unevaluated=true,
    allow_content=true,
    allow_draft07_content=assert_content,
  ) catch {
    SchemaError(err) => return Err([err])
  }
  store.charge_source_bytes(schema_json, budget) catch {
    SchemaError(err) => return Err([err])
  }
  let validated = validate_schema_for_direct_eval(
    schema_json,
    def_name,
    budget,
    store,
    assert_content~,
    assert_format~,
  ) catch {
    SchemaError(err) => return Err([err])
  }
  store.charge_source_bytes(data, budget) catch {
    SchemaError(err) => return Err([err])
  }
  let (instance_node, eval_val) : (JsonNode, @eval.Value) = if is_yaml_data {
    let yaml_node = match parse_yaml_node_with_budget(data, budget) {
      Ok(yn) => yn
      Err(errs) => return Err(errs)
    }
    let jnode = yaml_data_node_to_json_node(yaml_node, budget) catch {
      SchemaError(err) => return Err([err])
    }
    (jnode, yaml_node_to_value(yaml_node))
  } else {
    let jnode = parse_strict_json_node_with_options(
      data,
      budget,
      max_abs_exp=100_000,
      exp_err_kind=ResourceLimit,
      check_bytes=false,
    ) catch {
      SchemaError(err) => return Err([err])
    }
    let v = json_node_to_eval_value(jnode, budget) catch {
      SchemaError(err) => return Err([err])
    }
    (jnode, v)
  }
  let evaluator = DirectSchemaEvaluator::new(
    validated,
    budget,
    assert_content~,
    assert_format~,
  )
  try {
    match evaluator.eval_subschema(validated.root, [], instance_node, []) {
      Ok(ann) => Ok((eval_val, ann))
      Err(errs) => Err(errs)
    }
  } catch {
    SchemaError(err) => Err([err])
  }
}

///|
fn eval_json_schema_direct(
  schema_json : String,
  data : String,
  config : @eval.EvalConfig,
  def_name~ : String = "#Schema",
  is_yaml_data~ : Bool = false,
  external_resources? : Map[String, String],
  assert_content~ : Bool = false,
  assert_format~ : Bool = false,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  match
    eval_json_schema_direct_with_annotations(
      schema_json,
      data,
      config,
      def_name~,
      is_yaml_data~,
      external_resources?,
      assert_content~,
      assert_format~,
    ) {
    Ok((v, _)) => Ok(v)
    Err(errs) => Err(errs)
  }
}
