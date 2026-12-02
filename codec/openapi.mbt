///|
fn looks_like_json_object(source : String) -> Bool {
  for ch in source {
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      continue
    }
    return ch == '{'
  }
  false
}

///|
fn parse_openapi_dialect(version : String) -> JsonSchemaDialect? {
  let chars = version.to_array()
  if chars.length() < 5 {
    return None
  }
  let dialect = if version.has_prefix("3.0.") {
    Draft07
  } else if version.has_prefix("3.1.") {
    Draft2020_12
  } else {
    return None
  }
  if chars[4] < '0' || chars[4] > '9' {
    return None
  }
  let mut i = 5
  while i < chars.length() && chars[i] >= '0' && chars[i] <= '9' {
    i += 1
  }
  if i == chars.length() {
    return Some(dialect)
  }
  if (chars[i] == '-' || chars[i] == '+') && i + 1 < chars.length() {
    for j in (i + 1)..<chars.length() {
      let c = chars[j]
      if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
        return None
      }
    }
    return Some(dialect)
  }
  None
}

///|
fn yaml_float_exponent_exceeds_max(unsigned_raw : String) -> Bool {
  let chars = unsigned_raw.to_array()
  let len = chars.length()
  let mut idx = 0
  while idx < len && chars[idx] != 'e' && chars[idx] != 'E' {
    idx += 1
  }
  if idx >= len {
    return false
  }
  idx += 1
  if idx < len && (chars[idx] == '+' || chars[idx] == '-') {
    idx += 1
  }
  let mut exp_abs = 0
  while idx < len {
    let ch = chars[idx]
    if ch >= '0' && ch <= '9' {
      exp_abs = exp_abs * 10 + (ch.to_int() - '0'.to_int())
      if exp_abs > JSON_SCHEMA_MAX_ABS_EXP {
        return true
      }
    }
    idx += 1
  }
  false
}

///|
fn yaml_node_to_json_node(
  node : YamlNode,
  path : Array[String],
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match node {
    Null(sp) => JNull(sp)
    Bool(b, sp) => JBool(b, sp)
    Int(n, sp) => {
      let raw = n.to_string()
      match parse_decimal_string_norm(raw) {
        Ok((negative, sig_digits, exp10)) =>
          JNumber({ raw, negative, sig_digits, exp10, }, sp)
        Err(msg) => {
          raise_schema_err(path, InvalidArg, msg, span=sp)
          JNull(sp)
        }
      }
    }
    Float(d, unsigned_raw, is_neg, sp) => {
      if d.is_nan() || d.is_inf() {
        raise_schema_err(
          path,
          InvalidArg,
          "non-finite float `\{unsigned_raw}` is not supported",
          span=sp,
        )
      }
      if yaml_float_exponent_exceeds_max(unsigned_raw) {
        raise_schema_err(
          path,
          InvalidArg,
          "float exponent in `\{unsigned_raw}` exceeds maximum supported magnitude (\{JSON_SCHEMA_MAX_ABS_EXP})",
          span=sp,
        )
      }
      let raw = if is_neg { "-\{unsigned_raw}" } else { unsigned_raw }
      match parse_decimal_string_norm(raw) {
        Ok((negative, sig_digits, exp10)) =>
          JNumber({ raw, negative, sig_digits, exp10, }, sp)
        Err(msg) => {
          raise_schema_err(path, InvalidArg, msg, span=sp)
          JNull(sp)
        }
      }
    }
    String(s, sp) => JString(s, sp)
    Seq(items, sp) => {
      let out : Array[JsonNode] = []
      for i, item in items {
        out.push(
          yaml_node_to_json_node(item, push_path(path, i.to_string()), budget),
        )
      }
      JArray(out, sp)
    }
    Map(entries, sp) => {
      let out_entries : Array[(String, JsonNode)] = []
      let out_index : Map[String, JsonNode] = Map([])
      for entry in entries {
        let (k, ksp, vnode) = entry
        let kpath = push_path(path, k)
        if out_index.contains(k) {
          raise_schema_err(
            kpath,
            SyntaxError,
            "duplicate YAML mapping key `\{k}`",
            span=ksp,
          )
        }
        let jv = yaml_node_to_json_node(vnode, kpath, budget)
        out_entries.push((k, jv))
        out_index[k] = jv
      }
      JObject(out_entries, out_index, sp)
    }
  }
}

///|
fn parse_openapi_root(
  source : String,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  if looks_like_json_object(source) {
    parse_strict_json_schema(source, budget)
  } else {
    match parse_yaml_node_with_budget(source, budget) {
      Ok(yaml_root) => yaml_node_to_json_node(yaml_root, [], budget)
      Err(errs) =>
        if errs.is_empty() {
          raise SchemaError(
            @eval.CueError::new(SyntaxError, "failed to parse OpenAPI YAML"),
          )
        } else {
          raise SchemaError(errs[0])
        }
    }
  }
}

///|
fn is_stripped_openapi_schema_keyword(key : String) -> Bool {
  key == "example" ||
  key == "xml" ||
  key == "externalDocs" ||
  key == "discriminator" ||
  key.has_prefix("x-")
}

///|
fn is_nullable_outer_metadata_keyword(key : String) -> Bool {
  key == "$schema" ||
  key == "$id" ||
  key == "$defs" ||
  key == "definitions" ||
  key == "title" ||
  key == "description" ||
  key == "$comment"
}

///|
fn resolve_oas30_exclusive_bound(
  index : Map[String, JsonNode],
  excl_kw : String,
  bound_kw : String,
  path : Array[String],
) -> (Bool, JsonNode?) raise SchemaError {
  match index.get(excl_kw) {
    None => (false, None)
    Some(JBool(true, ex_sp)) =>
      match index.get(bound_kw) {
        None => {
          raise_schema_err(
            push_path(path, excl_kw),
            InvalidArg,
            "`\{excl_kw}: true` requires `\{bound_kw}` in OpenAPI 3.0",
            span=ex_sp,
          )
          (true, None)
        }
        Some(JNumber(_, _) as num_node) => (true, Some(num_node))
        Some(other) => {
          raise_schema_err(
            push_path(path, bound_kw),
            InvalidArg,
            "`\{bound_kw}` must be a number",
            span=other.span(),
          )
          (true, None)
        }
      }
    Some(JBool(false, _)) => (true, None)
    Some(JNumber(_, _)) => (false, None)
    Some(other) => {
      raise_schema_err(
        push_path(path, excl_kw),
        InvalidArg,
        "`\{excl_kw}` must be a boolean or number",
        span=other.span(),
      )
      (false, None)
    }
  }
}

///|
fn normalize_openapi_schema_map(
  node : JsonNode,
  path : Array[String],
  is_oas30 : Bool,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  match node {
    JObject(entries, _, sp) => {
      let out_entries : Array[(String, JsonNode)] = []
      let out_index : Map[String, JsonNode] = Map([])
      for entry in entries {
        let (k, v) = entry
        let norm_v = normalize_openapi_schema_node(
          v,
          push_path(path, k),
          is_oas30,
          budget,
        )
        out_entries.push((k, norm_v))
        out_index[k] = norm_v
      }
      JObject(out_entries, out_index, sp)
    }
    _ => node
  }
}

///|
fn normalize_openapi_schema_array(
  node : JsonNode,
  path : Array[String],
  is_oas30 : Bool,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  match node {
    JArray(elems, sp) => {
      let out : Array[JsonNode] = []
      for i, elem in elems {
        out.push(
          normalize_openapi_schema_node(
            elem,
            push_path(path, i.to_string()),
            is_oas30,
            budget,
          ),
        )
      }
      JArray(out, sp)
    }
    _ => node
  }
}

///|
fn normalize_openapi_schema_node(
  node : JsonNode,
  path : Array[String],
  is_oas30 : Bool,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  let (entries, index, sp) = match node {
    JObject(es, idx, span) => (es, idx, span)
    _ => return node
  }
  let mut nullable_true = false
  let mut excl_min_override : (Bool, JsonNode?) = (false, None)
  let mut excl_max_override : (Bool, JsonNode?) = (false, None)
  if is_oas30 {
    match index.get("nullable") {
      None => ()
      Some(JBool(b, _)) => nullable_true = b
      Some(other) =>
        raise_schema_err(
          push_path(path, "nullable"),
          InvalidArg,
          "`nullable` must be a boolean",
          span=other.span(),
        )
    }
    excl_min_override = resolve_oas30_exclusive_bound(
      index, "exclusiveMinimum", "minimum", path,
    )
    excl_max_override = resolve_oas30_exclusive_bound(
      index, "exclusiveMaximum", "maximum", path,
    )
  }
  let clean_entries : Array[(String, JsonNode)] = []
  let clean_index : Map[String, JsonNode] = Map([])
  for entry in entries {
    let (k, raw_v) = entry
    if is_stripped_openapi_schema_keyword(k) {
      continue
    }
    if is_oas30 && k == "nullable" {
      continue
    }
    if is_oas30 && k == "minimum" && excl_min_override.1 is Some(_) {
      continue
    }
    if is_oas30 && k == "exclusiveMinimum" && excl_min_override.0 {
      match excl_min_override.1 {
        Some(bound_node) => {
          clean_entries.push(("exclusiveMinimum", bound_node))
          clean_index["exclusiveMinimum"] = bound_node
        }
        None => ()
      }
      continue
    }
    if is_oas30 && k == "maximum" && excl_max_override.1 is Some(_) {
      continue
    }
    if is_oas30 && k == "exclusiveMaximum" && excl_max_override.0 {
      match excl_max_override.1 {
        Some(bound_node) => {
          clean_entries.push(("exclusiveMaximum", bound_node))
          clean_index["exclusiveMaximum"] = bound_node
        }
        None => ()
      }
      continue
    }
    let kpath = push_path(path, k)
    let norm_v = match k {
      "$schema" if !is_oas30 =>
        match raw_v {
          JString(uri, vsp) =>
            if uri == "https://spec.openapis.org/oas/3.1/dialect/base" ||
              uri == "http://spec.openapis.org/oas/3.1/dialect/base" {
              JString(JSON_SCHEMA_2020_12_URI, vsp)
            } else {
              raw_v
            }
          _ => raw_v
        }
      "properties" | "$defs" | "definitions" | "patternProperties" =>
        normalize_openapi_schema_map(raw_v, kpath, is_oas30, budget)
      "allOf" | "anyOf" | "oneOf" | "prefixItems" =>
        normalize_openapi_schema_array(raw_v, kpath, is_oas30, budget)
      "items" =>
        match raw_v {
          JArray(_, _) =>
            normalize_openapi_schema_array(raw_v, kpath, is_oas30, budget)
          _ => normalize_openapi_schema_node(raw_v, kpath, is_oas30, budget)
        }
      "not"
      | "additionalProperties"
      | "additionalItems"
      | "if"
      | "then"
      | "else"
      | "contains"
      | "propertyNames" =>
        normalize_openapi_schema_node(raw_v, kpath, is_oas30, budget)
      "dependencies" | "dependentSchemas" =>
        match raw_v {
          JObject(sub_entries, _, vsp) => {
            let sub_out : Array[(String, JsonNode)] = []
            let sub_idx : Map[String, JsonNode] = Map([])
            for se in sub_entries {
              let nv = match se.1 {
                JObject(_, _, _) | JBool(_, _) =>
                  normalize_openapi_schema_node(
                    se.1,
                    push_path(kpath, se.0),
                    is_oas30,
                    budget,
                  )
                _ => se.1
              }
              sub_out.push((se.0, nv))
              sub_idx[se.0] = nv
            }
            JObject(sub_out, sub_idx, vsp)
          }
          _ => raw_v
        }
      _ => raw_v
    }
    clean_entries.push((k, norm_v))
    clean_index[k] = norm_v
  }
  if !nullable_true {
    return JObject(clean_entries, clean_index, sp)
  }
  let outer_entries : Array[(String, JsonNode)] = []
  let outer_index : Map[String, JsonNode] = Map([])
  let inner_entries : Array[(String, JsonNode)] = []
  let inner_index : Map[String, JsonNode] = Map([])
  for entry in clean_entries {
    if is_nullable_outer_metadata_keyword(entry.0) {
      outer_entries.push(entry)
      outer_index[entry.0] = entry.1
    } else {
      inner_entries.push(entry)
      inner_index[entry.0] = entry.1
    }
  }
  let inner_obj = JObject(inner_entries, inner_index, sp)
  let null_index : Map[String, JsonNode] = Map([])
  let type_null = JString("null", sp)
  null_index["type"] = type_null
  let null_obj = JObject([("type", type_null)], null_index, sp)
  let any_of = JArray([inner_obj, null_obj], sp)
  outer_entries.push(("anyOf", any_of))
  outer_index["anyOf"] = any_of
  JObject(outer_entries, outer_index, sp)
}

///|
priv struct PreparedOpenApiDoc {
  dialect : JsonSchemaDialect
  norm_root : JsonNode
  sorted_schemas : Array[(String, JsonNode)]
  schema_index : Map[String, JsonNode]
}

///|
fn prepare_openapi_doc(
  source : String,
  budget : @eval.EvalBudget,
) -> PreparedOpenApiDoc raise SchemaError {
  let root = parse_openapi_root(source, budget)
  let (root_index, root_span) : (Map[String, JsonNode], @syntax.Span) = match
    root {
    JObject(_, idx, sp) => (idx, sp)
    _ => {
      raise_schema_err(
        [],
        InvalidArg,
        "OpenAPI document root must be an object",
        span=root.span(),
      )
      (Map([], capacity=0), root.span())
    }
  }
  let dialect = match root_index.get("openapi") {
    None => {
      raise_schema_err(
        ["openapi"],
        InvalidArg,
        "missing required `openapi` version field",
        span=root_span,
      )
      Draft2020_12
    }
    Some(JString(ver, sp)) =>
      match parse_openapi_dialect(ver) {
        Some(d) => d
        None => {
          raise_schema_err(
            ["openapi"],
            InvalidArg,
            "unsupported OpenAPI version `\{ver}` (expected 3.0.x or 3.1.x)",
            span=sp,
          )
          Draft2020_12
        }
      }
    Some(other) => {
      raise_schema_err(
        ["openapi"],
        InvalidArg,
        "`openapi` version must be a string",
        span=other.span(),
      )
      Draft2020_12
    }
  }
  let is_oas30 = dialect == Draft07
  let (comp_index, comp_span) : (Map[String, JsonNode], @syntax.Span) = match
    root_index.get("components") {
    None => {
      raise_schema_err(
        ["components"],
        InvalidArg,
        "OpenAPI document is missing `components` object",
        span=root_span,
      )
      (Map([], capacity=0), root_span)
    }
    Some(JObject(_, idx, sp)) => (idx, sp)
    Some(other) => {
      raise_schema_err(
        ["components"],
        InvalidArg,
        "OpenAPI `components` must be an object",
        span=other.span(),
      )
      (Map([], capacity=0), other.span())
    }
  }
  let (raw_schemas, schemas_span) = match comp_index.get("schemas") {
    None => {
      raise_schema_err(
        ["components", "schemas"],
        InvalidArg,
        "OpenAPI `components` is missing `schemas` object",
        span=comp_span,
      )
      ([], comp_span)
    }
    Some(JObject(entries, _, sp)) => (entries, sp)
    Some(other) => {
      raise_schema_err(
        ["components", "schemas"],
        InvalidArg,
        "OpenAPI `components.schemas` must be an object",
        span=other.span(),
      )
      ([], other.span())
    }
  }
  let sorted_raw = raw_schemas.copy()
  sorted_raw.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
  let norm_entries : Array[(String, JsonNode)] = []
  let norm_index : Map[String, JsonNode] = Map([])
  for entry in sorted_raw {
    let (sname, snode) = entry
    let norm_node = normalize_openapi_schema_node(
      snode,
      ["components", "schemas", sname],
      is_oas30,
      budget,
    )
    norm_entries.push((sname, norm_node))
    norm_index[sname] = norm_node
  }
  let schemas_obj = JObject(norm_entries, norm_index, schemas_span)
  let comp_out_index : Map[String, JsonNode] = Map([])
  comp_out_index["schemas"] = schemas_obj
  let comp_obj = JObject([("schemas", schemas_obj)], comp_out_index, comp_span)
  let root_out_index : Map[String, JsonNode] = Map([])
  root_out_index["components"] = comp_obj
  let norm_root = JObject([("components", comp_obj)], root_out_index, root_span)
  {
    dialect,
    norm_root,
    sorted_schemas: norm_entries,
    schema_index: norm_index,
  }
}

///|
fn validate_openapi_pending_defs(
  imp : SchemaImporter,
  norm_root : JsonNode,
  dialect : JsonSchemaDialect,
  compiled_ptr_keys : Array[String],
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  if imp.pending_def_validations.is_empty() {
    return
  }
  let validator_imp = SchemaImporter::new(
    norm_root,
    dialect,
    "#_OpenAPIValidator",
    budget,
    validate_only=true,
  )
  validator_imp.ptr_to_name.remove("#")
  validator_imp.used_def_names.remove("#_OpenAPIValidator")
  for ptr_key in compiled_ptr_keys {
    validator_imp.seen_def_validations[ptr_key] = true
  }
  for entry in imp.def_queue {
    validator_imp.seen_def_validations[entry.ptr_key] = true
  }
  for entry in imp.raw_ref_cache {
    validator_imp.validated_raw_refs[entry.0] = entry.1.0
  }
  for item in imp.pending_def_validations {
    validator_imp.enqueue_def_validation(item.1, item.2)
  }
  let mut vi = 0
  while vi < validator_imp.pending_def_validations.length() {
    let (vkey, vsegs, vnode) = validator_imp.pending_def_validations[vi]
    vi += 1
    let _ = validator_imp.compile_schema(
      vnode,
      vsegs,
      false,
      vkey,
      true,
      Map([]),
    )
  }
  validator_imp.check_unguarded_cycles()
}

///|
fn drain_openapi_def_queue(
  imp : SchemaImporter,
  compiled_defs : Array[(String, Array[String], String)],
) -> Unit raise SchemaError {
  let mut qi = 0
  while qi < imp.def_queue.length() {
    let entry = imp.def_queue[qi]
    qi += 1
    let def_chunk = imp.compile_schema(
      entry.node,
      entry.segs,
      false,
      entry.ptr_key,
      true,
      Map([]),
    )
    let comments = extract_schema_doc_comments(entry.node)
    compiled_defs.push((entry.cue_name, comments, def_chunk.text))
  }
}

///|
fn assemble_openapi_cue(
  imp : SchemaImporter,
  compiled_defs : Array[(String, Array[String], String)],
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  let out = StringBuilder()
  let needed_pkgs : Array[String] = []
  if imp.need_list {
    needed_pkgs.push("list")
  }
  if imp.need_math {
    needed_pkgs.push("math")
  }
  if imp.need_strings {
    needed_pkgs.push("strings")
  }
  if imp.need_struct {
    needed_pkgs.push("struct")
  }
  if needed_pkgs.length() == 1 {
    let pkg = needed_pkgs[0]
    let alias_name = imp.pkg_aliases.get(pkg).unwrap_or(pkg)
    out.write_string("import ")
    if alias_name != pkg {
      out.write_string(alias_name)
      out.write_char(' ')
    }
    out.write_string(format_cue_string_val(pkg))
    out.write_string("\n\n")
  } else if needed_pkgs.length() > 1 {
    out.write_string("import (\n")
    for pkg in needed_pkgs {
      let alias_name = imp.pkg_aliases.get(pkg).unwrap_or(pkg)
      out.write_char('\t')
      if alias_name != pkg {
        out.write_string(alias_name)
        out.write_char(' ')
      }
      out.write_string(format_cue_string_val(pkg))
      out.write_char('\n')
    }
    out.write_string(")\n\n")
  }
  match imp.hidden_string_name {
    Some(n) => out.write_string("\{n}: string\n")
    None => ()
  }
  match imp.hidden_number_name {
    Some(n) => out.write_string("\{n}: number\n")
    None => ()
  }
  match imp.hidden_bool_name {
    Some(n) => out.write_string("\{n}: bool\n")
    None => ()
  }
  if imp.hidden_string_name is Some(_) ||
    imp.hidden_number_name is Some(_) ||
    imp.hidden_bool_name is Some(_) {
    out.write_char('\n')
  }
  for idx, def_item in compiled_defs {
    let (dname, dcomments, dbody) = def_item
    if idx > 0 {
      out.write_char('\n')
    }
    for line in dcomments {
      out.write_string("// ")
      out.write_string(line)
      out.write_char('\n')
    }
    out.write_string(dname)
    out.write_string(": ")
    out.write_string(dbody)
    out.write_char('\n')
  }
  for hoist in imp.hoisted_defs {
    out.write_char('\n')
    out.write_string(hoist.0)
    out.write_string(": ")
    out.write_string(hoist.1)
    out.write_char('\n')
  }
  let raw_cue = out.to_string()
  match budget.check_output_bytes(utf8_string_byte_len(raw_cue)) {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match @syntax.format(raw_cue) {
    Ok(formatted) =>
      match budget.check_output_bytes(utf8_string_byte_len(formatted)) {
        Err(e) => Err([@eval.CueError::new(ResourceLimit, e.message())])
        Ok(_) => Ok(formatted)
      }
    Err(se) =>
      Err([@eval.CueError::new(SyntaxError, se.message(), span=se.span())])
  }
}

///|
fn compile_single_openapi_schema(
  doc : PreparedOpenApiDoc,
  schema_name : String,
  schema_node : JsonNode,
  fixed_def_name : String?,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  try {
    let init_name = fixed_def_name.unwrap_or("#_OpenAPIRoot")
    let imp = SchemaImporter::new(doc.norm_root, doc.dialect, init_name, budget)
    imp.ptr_to_name.remove("#")
    if fixed_def_name is None {
      imp.used_def_names.remove(init_name)
    }
    let segs = ["components", "schemas", schema_name]
    let ptr_key = canonical_pointer_key(segs)
    let target_def_name = match fixed_def_name {
      Some(fixed) => fixed
      None => imp.alloc_def_name(segs)
    }
    imp.ptr_to_name[ptr_key] = target_def_name
    imp.seen_def_validations[ptr_key] = true
    let root_chunk = imp.compile_schema(
      schema_node,
      segs,
      false,
      ptr_key,
      true,
      Map([]),
    )
    let compiled_defs : Array[(String, Array[String], String)] = [
      (
        target_def_name,
        extract_schema_doc_comments(schema_node),
        root_chunk.text,
      ),
    ]
    drain_openapi_def_queue(imp, compiled_defs)
    imp.check_unguarded_cycles()
    validate_openapi_pending_defs(
      imp,
      doc.norm_root,
      doc.dialect,
      [ptr_key],
      budget,
    )
    assemble_openapi_cue(imp, compiled_defs, budget)
  } catch {
    SchemaError(err) => Err([err])
  }
}

///|
fn compile_all_openapi_schemas(
  doc : PreparedOpenApiDoc,
  budget : @eval.EvalBudget,
) -> Result[String, Array[@eval.CueError]] {
  if doc.sorted_schemas.is_empty() {
    return Ok("")
  }
  try {
    let imp = SchemaImporter::new(
      doc.norm_root,
      doc.dialect,
      "#_OpenAPIRoot",
      budget,
    )
    imp.ptr_to_name.remove("#")
    imp.used_def_names.remove("#_OpenAPIRoot")
    let targets : Array[(String, Array[String], String, String, JsonNode)] = []
    let compiled_ptr_keys : Array[String] = []
    for entry in doc.sorted_schemas {
      let (sname, snode) = entry
      let segs = ["components", "schemas", sname]
      let ptr_key = canonical_pointer_key(segs)
      let def_name = imp.alloc_def_name(segs)
      imp.ptr_to_name[ptr_key] = def_name
      imp.seen_def_validations[ptr_key] = true
      compiled_ptr_keys.push(ptr_key)
      targets.push((def_name, segs, ptr_key, sname, snode))
    }
    let compiled_defs : Array[(String, Array[String], String)] = []
    for item in targets {
      let (def_name, segs, ptr_key, _, snode) = item
      let chunk = imp.compile_schema(snode, segs, false, ptr_key, true, Map([]))
      let comments = extract_schema_doc_comments(snode)
      compiled_defs.push((def_name, comments, chunk.text))
    }
    drain_openapi_def_queue(imp, compiled_defs)
    imp.check_unguarded_cycles()
    validate_openapi_pending_defs(
      imp,
      doc.norm_root,
      doc.dialect,
      compiled_ptr_keys,
      budget,
    )
    assemble_openapi_cue(imp, compiled_defs, budget)
  } catch {
    SchemaError(err) => Err([err])
  }
}

///|
/// Returns `true` iff `source` parses as a JSON or YAML object with a string
/// `"openapi"` field whose version has a valid `3.0.x` or `3.1.x` prefix.
pub fn is_openapi_document(source : String, limits? : @eval.EvalLimits) -> Bool {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let budget = @eval.EvalBudget::new(eff_limits)
  let root = parse_openapi_root(source, budget) catch { _ => return false }
  match root {
    JObject(_, index, _) =>
      match index.get("openapi") {
        Some(JString(ver, _)) => parse_openapi_dialect(ver) is Some(_)
        _ => false
      }
    _ => false
  }
}

///|
/// Imports `components.schemas` from an OpenAPI 3.0 or 3.1 JSON/YAML document
/// into formatted CUE definitions (`#<Name>: ...`), or a single named schema
/// (with any transitively referenced helpers) when `schema_name` is `Some`.
pub fn import_openapi_schemas(
  source : String,
  schema_name? : String,
  limits? : @eval.EvalLimits,
) -> Result[String, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let budget = @eval.EvalBudget::new(eff_limits)
  let doc = prepare_openapi_doc(source, budget) catch {
    SchemaError(err) => return Err([err])
  }
  match schema_name {
    Some(name) =>
      match doc.schema_index.get(name) {
        Some(snode) =>
          compile_single_openapi_schema(doc, name, snode, None, budget)
        None =>
          Err([
            js_error_at(
              ["components", "schemas", name],
              InvalidArg,
              "OpenAPI schema `\{name}` not found in `components.schemas`",
            ),
          ])
      }
    None => compile_all_openapi_schemas(doc, budget)
  }
}

///|
/// Imports every schema in `components.schemas` from an OpenAPI 3.0 or 3.1
/// JSON/YAML document in sorted name order, returning `(name, cue_source)`
/// pairs where each standalone CUE source defines `#Schema`.
pub fn import_openapi_schema_map(
  source : String,
  limits? : @eval.EvalLimits,
) -> Result[Array[(String, String)], Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let budget = @eval.EvalBudget::new(eff_limits)
  let doc = prepare_openapi_doc(source, budget) catch {
    SchemaError(err) => return Err([err])
  }
  let out : Array[(String, String)] = []
  for entry in doc.sorted_schemas {
    let (sname, snode) = entry
    match
      compile_single_openapi_schema(doc, sname, snode, Some("#Schema"), budget) {
      Ok(cue_src) => out.push((sname, cue_src))
      Err(errs) => return Err(errs)
    }
  }
  Ok(out)
}
