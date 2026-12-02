///|
/// Input schema format for compatibility diffing.
#derive(Eq, Debug)
pub(all) enum SchemaFormat {
  Auto
  Cue
  JsonSchema
  OpenApi
}

///|
/// Severity classification of a schema compatibility change.
#derive(Eq, Debug)
pub(all) enum ChangeSeverity {
  Breaking
  Compatible
  Info
}

///|
/// Fine-grained classification of a schema compatibility change.
#derive(Eq, Debug)
pub(all) enum ChangeKind {
  RequiredFieldAdded
  FieldRemoved
  FieldBecameRequired
  TypeNarrowed
  EnumValueRemoved
  BoundsTightened
  RegexTightened
  StructClosed
  ListLengthTightened
  ConstraintAdded
  ValueNarrowed
  OptionalFieldAdded
  FieldBecameOptional
  TypeWidened
  EnumValueAdded
  BoundsWidened
  RegexWidened
  StructOpened
  ListWidened
  DefaultChanged
  ConstraintRelaxed
  ValueWidened
}

///|
/// A single detected compatibility change between two schemas at `path`.
#derive(Eq, Debug)
pub(all) struct SchemaChange {
  path : Array[String]
  severity : ChangeSeverity
  kind : ChangeKind
  rule_id : String
  message : String
  old_summary : String
  new_summary : String
}

///|
/// Result of comparing an old schema against a new schema.
#derive(Eq, Debug)
pub(all) struct CompatReport {
  compatible : Bool
  breaking_count : Int32
  compatible_count : Int32
  info_count : Int32
  old_source : String
  new_source : String
  changes : Array[SchemaChange]
}

///|
/// Options controlling `diff_schemas`.
#derive(Eq, Debug)
pub(all) struct DiffOptions {
  old_format : SchemaFormat
  new_format : SchemaFormat
  def_name : String?
  old_label : String
  new_label : String
  limits : @eval.EvalLimits
}

///|
/// Returns the default `DiffOptions` (`Auto` format detection, no `def_name`,
/// `"<old>"`/`"<new>"` labels, default `EvalLimits`).
pub fn DiffOptions::default() -> DiffOptions {
  {
    old_format: Auto,
    new_format: Auto,
    def_name: None,
    old_label: "<old>",
    new_label: "<new>",
    limits: @eval.EvalLimits::default(),
  }
}

///|
priv enum CompiledTarget {
  Single(@eval.Value)
  SchemaMap(Array[(String, @eval.Value)])
}

///|
priv suberror CompatFail {
  CompatFail(Array[@eval.CueError])
}

///|
priv struct DiffCtx {
  budget : @eval.EvalBudget
  validator : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult
  changes : Array[SchemaChange]
}

///|
fn DiffCtx::new(limits : @eval.EvalLimits) -> DiffCtx {
  let cfg = @builtins.default_eval_config(limits~)
  let budget = @eval.EvalBudget::new(cfg.limits)
  let validator = cfg.validator_resolver.unwrap_or(@builtins.validate_builtin)
  { budget, validator, changes: [], }
}

///|
fn rule_id_for_kind(kind : ChangeKind) -> String {
  match kind {
    RequiredFieldAdded => "CS001"
    FieldRemoved => "CS002"
    FieldBecameRequired => "CS003"
    TypeNarrowed => "CS004"
    EnumValueRemoved => "CS005"
    BoundsTightened => "CS006"
    RegexTightened => "CS007"
    StructClosed => "CS008"
    ListLengthTightened => "CS009"
    ConstraintAdded => "CS010"
    ValueNarrowed => "CS011"
    OptionalFieldAdded => "CS012"
    FieldBecameOptional => "CS013"
    TypeWidened => "CS014"
    EnumValueAdded => "CS015"
    BoundsWidened => "CS016"
    RegexWidened => "CS017"
    StructOpened => "CS018"
    ListWidened => "CS019"
    DefaultChanged => "CS020"
    ConstraintRelaxed => "CS021"
    ValueWidened => "CS022"
  }
}

///|
fn severity_for_kind(kind : ChangeKind) -> ChangeSeverity {
  match kind {
    RequiredFieldAdded
    | FieldRemoved
    | FieldBecameRequired
    | TypeNarrowed
    | EnumValueRemoved
    | BoundsTightened
    | RegexTightened
    | StructClosed
    | ListLengthTightened
    | ConstraintAdded
    | ValueNarrowed => Breaking
    OptionalFieldAdded
    | FieldBecameOptional
    | TypeWidened
    | EnumValueAdded
    | BoundsWidened
    | RegexWidened
    | StructOpened
    | ListWidened
    | DefaultChanged
    | ConstraintRelaxed
    | ValueWidened => Compatible
  }
}

///|
fn kind_name(kind : ChangeKind) -> String {
  match kind {
    RequiredFieldAdded => "RequiredFieldAdded"
    FieldRemoved => "FieldRemoved"
    FieldBecameRequired => "FieldBecameRequired"
    TypeNarrowed => "TypeNarrowed"
    EnumValueRemoved => "EnumValueRemoved"
    BoundsTightened => "BoundsTightened"
    RegexTightened => "RegexTightened"
    StructClosed => "StructClosed"
    ListLengthTightened => "ListLengthTightened"
    ConstraintAdded => "ConstraintAdded"
    ValueNarrowed => "ValueNarrowed"
    OptionalFieldAdded => "OptionalFieldAdded"
    FieldBecameOptional => "FieldBecameOptional"
    TypeWidened => "TypeWidened"
    EnumValueAdded => "EnumValueAdded"
    BoundsWidened => "BoundsWidened"
    RegexWidened => "RegexWidened"
    StructOpened => "StructOpened"
    ListWidened => "ListWidened"
    DefaultChanged => "DefaultChanged"
    ConstraintRelaxed => "ConstraintRelaxed"
    ValueWidened => "ValueWidened"
  }
}

///|
fn rule_description(kind : ChangeKind) -> String {
  match kind {
    RequiredFieldAdded => "A new required field was added"
    FieldRemoved => "An existing field or schema was removed"
    FieldBecameRequired => "An optional field became required"
    TypeNarrowed => "A value type was narrowed"
    EnumValueRemoved => "An allowed enum or literal value was removed"
    BoundsTightened => "Numeric, string, or bytes bounds were tightened"
    RegexTightened => "Regular expression constraints were tightened"
    StructClosed => "An open struct became closed"
    ListLengthTightened => "List length or openness constraints were tightened"
    ConstraintAdded => "A validation constraint was added or tightened"
    ValueNarrowed => "A schema value was narrowed in an incompatible way"
    OptionalFieldAdded => "A new optional field or schema was added"
    FieldBecameOptional => "A required field became optional"
    TypeWidened => "A value type was widened"
    EnumValueAdded => "A new enum or literal value was added"
    BoundsWidened => "Numeric, string, or bytes bounds were widened"
    RegexWidened => "Regular expression constraints were widened"
    StructOpened => "A closed struct became open"
    ListWidened => "List length or openness constraints were widened"
    DefaultChanged => "A default value marker changed"
    ConstraintRelaxed => "A validation constraint was relaxed or removed"
    ValueWidened => "A schema value was widened"
  }
}

///|
fn severity_str(sev : ChangeSeverity) -> String {
  match sev {
    Breaking => "breaking"
    Compatible => "compatible"
    Info => "info"
  }
}

///|
fn severity_upper(sev : ChangeSeverity) -> String {
  match sev {
    Breaking => "BREAKING"
    Compatible => "COMPATIBLE"
    Info => "INFO"
  }
}

///|
fn sarif_level(sev : ChangeSeverity) -> String {
  match sev {
    Breaking => "error"
    Compatible | Info => "note"
  }
}

///|
fn push_path(path : Array[String], seg : String) -> Array[String] {
  let out : Array[String] = []
  for p in path {
    out.push(p)
  }
  out.push(seg)
  out
}

///|
fn format_path_str(path : Array[String]) -> String {
  if path.is_empty() {
    "<root>"
  } else {
    let buf = StringBuilder()
    for i, seg in path {
      if i > 0 {
        buf.write_char('.')
      }
      buf.write_string(seg)
    }
    buf.to_string()
  }
}

///|
fn summarize_value(val : @eval.Value) -> String {
  let raw = @codec.format_value(val)
  let buf = StringBuilder()
  let mut prev_space = false
  for ch in raw {
    if ch == '\n' || ch == '\r' || ch == '\t' {
      if !prev_space {
        buf.write_char(' ')
        prev_space = true
      }
    } else if ch == ' ' {
      if !prev_space {
        buf.write_char(' ')
        prev_space = true
      }
    } else {
      buf.write_char(ch)
      prev_space = false
    }
  }
  let collapsed = buf.to_string()
  let chars = collapsed.to_array()
  if chars.length() <= 120 {
    collapsed
  } else {
    let trunc = StringBuilder()
    for i in 0..<117 {
      trunc.write_char(chars[i])
    }
    trunc.write_string("...")
    trunc.to_string()
  }
}

///|
fn DiffCtx::emit(
  self : DiffCtx,
  path : Array[String],
  kind : ChangeKind,
  message : String,
  old_summary : String,
  new_summary : String,
) -> Unit {
  let severity = severity_for_kind(kind)
  self.changes.push({
    path,
    severity,
    kind,
    rule_id: rule_id_for_kind(kind),
    message,
    old_summary,
    new_summary,
  })
}

///|
fn DiffCtx::breaking_count(self : DiffCtx) -> Int32 {
  let mut n : Int32 = 0
  for ch in self.changes {
    if ch.severity == Breaking {
      n += 1
    }
  }
  n
}

///|
fn DiffCtx::subsumes(
  self : DiffCtx,
  sup : @eval.Value,
  sub : @eval.Value,
) -> Bool raise CompatFail {
  match
    @eval.subsumes_with_options(sup, sub, self.budget, validator=self.validator) {
    Ok(b) => b
    Err(err) => raise CompatFail([err])
  }
}

///|
fn is_concrete_literal(val : @eval.Value) -> Bool {
  match val {
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => true
    _ => false
  }
}

///|
fn has_effective_closed_rules(s : @eval.StructValue) -> Bool {
  if s.allow_ellipsis || s.closed_rules.is_empty() {
    return false
  }
  for r in s.closed_rules {
    if !r.allow_all {
      return true
    }
  }
  false
}

///|
fn DiffCtx::struct_allows_field(
  self : DiffCtx,
  s : @eval.StructValue,
  name : String,
) -> Bool raise CompatFail {
  if !has_effective_closed_rules(s) {
    return true
  }
  let name_val = @eval.Value::String(name)
  for rule in s.closed_rules {
    if rule.allow_all || rule.fields.contains(name) {
      continue
    }
    let mut matched = false
    for pat_key in rule.patterns {
      if self.subsumes(pat_key, name_val) {
        matched = true
        break
      }
    }
    if !matched {
      return false
    }
  }
  true
}

///|
fn DiffCtx::effective_pattern_value_for_key(
  self : DiffCtx,
  patterns : Array[@eval.PatternConstraint],
  key_name : String,
) -> @eval.Value raise CompatFail {
  let key_val = @eval.Value::String(key_name)
  let mut acc : @eval.Value = Top
  for pat in patterns {
    if self.subsumes(pat.key_constraint, key_val) {
      acc = @eval.unify(acc, pat.value_constraint, self.budget)
      match @eval.first_resource_limit_error(@eval.collect_errors(acc)) {
        Some(rl) => raise CompatFail([rl])
        None => ()
      }
    }
  }
  acc
}

///|
fn find_regular_field(
  fields : Array[@eval.StructField],
  name : String,
) -> @eval.StructField? {
  for f in fields {
    if f.kind == Regular && f.name == name {
      return Some(f)
    }
  }
  None
}

///|
fn collect_sorted_regular_names(
  sa : @eval.StructValue,
  sb : @eval.StructValue,
) -> Array[String] {
  let seen : Map[String, Bool] = Map([])
  let names : Array[String] = []
  for f in sa.fields {
    if f.kind == Regular && !seen.contains(f.name) {
      seen[f.name] = true
      names.push(f.name)
    }
  }
  for f in sb.fields {
    if f.kind == Regular && !seen.contains(f.name) {
      seen[f.name] = true
      names.push(f.name)
    }
  }
  names.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
  names
}

///|
fn extract_defaults(val : @eval.Value) -> Array[@eval.Value] {
  match val {
    Disjunction(d) => {
      let out : Array[@eval.Value] = []
      for item in d.items {
        if item.is_default {
          out.push(item.value)
        }
      }
      out
    }
    _ => []
  }
}

///|
fn defaults_equal(a : Array[@eval.Value], b : Array[@eval.Value]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for item in a {
    if !b.contains(item) {
      return false
    }
  }
  for item in b {
    if !a.contains(item) {
      return false
    }
  }
  true
}

///|
fn format_defaults_summary(defs : Array[@eval.Value]) -> String {
  if defs.is_empty() {
    "<none>"
  } else {
    let buf = StringBuilder()
    for i, d in defs {
      if i > 0 {
        buf.write_string(" | ")
      }
      buf.write_char('*')
      buf.write_string(summarize_value(d))
    }
    buf.to_string()
  }
}

///|
fn split_nullable_pair(d : @eval.DisjunctionValue) -> @eval.Value? {
  if d.items.length() != 2 {
    return None
  }
  if d.items[0].value == Null && d.items[1].value != Null {
    Some(d.items[1].value)
  } else if d.items[1].value == Null && d.items[0].value != Null {
    Some(d.items[0].value)
  } else {
    None
  }
}

///|
fn DiffCtx::diff_defaults_if_changed(
  self : DiffCtx,
  path : Array[String],
  old_val : @eval.Value,
  new_val : @eval.Value,
) -> Unit {
  let old_defs = extract_defaults(old_val)
  let new_defs = extract_defaults(new_val)
  if !defaults_equal(old_defs, new_defs) {
    let old_s = format_defaults_summary(old_defs)
    let new_s = format_defaults_summary(new_defs)
    self.emit(
      path,
      DefaultChanged,
      "default value changed from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  }
}

///|
fn is_length_or_bound_builtin(pkg : String, name : String) -> Bool {
  (pkg == "strings" && (name == "MinRunes" || name == "MaxRunes")) ||
  (pkg == "list" && (name == "MinItems" || name == "MaxItems"))
}

///|
fn DiffCtx::diff_constraints(
  self : DiffCtx,
  path : Array[String],
  old_val : @eval.Value,
  old_cs : Array[@eval.ValidatorConstraint],
  new_val : @eval.Value,
  new_cs : Array[@eval.ValidatorConstraint],
  new_subsumes_old : Bool,
) -> Unit {
  let old_used : Array[Bool] = Array::make(old_cs.length(), false)
  let new_used : Array[Bool] = Array::make(new_cs.length(), false)
  for i, nc in new_cs {
    for j, oc in old_cs {
      if !old_used[j] && oc == nc {
        old_used[j] = true
        new_used[i] = true
        break
      }
    }
  }
  // Match modified builtins of the same (pkg, name)
  for i, nc in new_cs {
    if new_used[i] {
      continue
    }
    match nc {
      Builtin(npkg, nname, _) =>
        for j, oc in old_cs {
          if old_used[j] {
            continue
          }
          match oc {
            Builtin(opkg, oname, _) if opkg == npkg && oname == nname => {
              old_used[j] = true
              new_used[i] = true
              let kind = if !new_subsumes_old {
                if is_length_or_bound_builtin(npkg, nname) {
                  BoundsTightened
                } else {
                  ConstraintAdded
                }
              } else if is_length_or_bound_builtin(npkg, nname) {
                BoundsWidened
              } else {
                ConstraintRelaxed
              }
              let old_s = summarize_value(@eval.Constrained(Top, [oc]))
              let new_s = summarize_value(@eval.Constrained(Top, [nc]))
              let msg = if severity_for_kind(kind) == Breaking {
                "constraint tightened from `\{old_s}` to `\{new_s}`"
              } else {
                "constraint relaxed from `\{old_s}` to `\{new_s}`"
              }
              self.emit(path, kind, msg, old_s, new_s)
              break
            }
            _ => ()
          }
        }
      _ => ()
    }
  }
  for i, nc in new_cs {
    if new_used[i] {
      continue
    }
    let old_s = summarize_value(old_val)
    let new_s = summarize_value(new_val)
    let c_str = summarize_value(@eval.Constrained(Top, [nc]))
    if !new_subsumes_old {
      self.emit(
        path,
        ConstraintAdded,
        "added validation constraint `\{c_str}`",
        old_s,
        new_s,
      )
    }
  }
  for j, oc in old_cs {
    if old_used[j] {
      continue
    }
    let old_s = summarize_value(old_val)
    let new_s = summarize_value(new_val)
    let c_str = summarize_value(@eval.Constrained(Top, [oc]))
    if new_subsumes_old {
      self.emit(
        path,
        ConstraintRelaxed,
        "removed validation constraint `\{c_str}`",
        old_s,
        new_s,
      )
    }
  }
}

///|
fn DiffCtx::diff_structs(
  self : DiffCtx,
  path : Array[String],
  sa : @eval.StructValue,
  sb : @eval.StructValue,
  new_subsumes_old : Bool,
) -> Unit raise CompatFail {
  let old_closed = has_effective_closed_rules(sa)
  let new_closed = has_effective_closed_rules(sb)
  let old_summary = summarize_value(@eval.Value::Struct(sa))
  let new_summary = summarize_value(@eval.Value::Struct(sb))
  if !old_closed && new_closed {
    self.emit(
      path,
      StructClosed,
      "open struct became closed",
      old_summary,
      new_summary,
    )
  } else if old_closed && !new_closed {
    self.emit(
      path,
      StructOpened,
      "closed struct became open",
      old_summary,
      new_summary,
    )
  }
  let names = collect_sorted_regular_names(sa, sb)
  for name in names {
    let fpath = push_path(path, name)
    let fa_opt = find_regular_field(sa.fields, name)
    let fb_opt = find_regular_field(sb.fields, name)
    match (fa_opt, fb_opt) {
      (None, Some(fb)) => {
        let fb_sum = summarize_value(fb.value)
        match fb.constraint {
          Normal | Required =>
            self.emit(
              fpath,
              RequiredFieldAdded,
              "added required field `\{name}`",
              "<absent>",
              fb_sum,
            )
          Optional => {
            let allowed_in_old = self.struct_allows_field(sa, name)
            let eff_old_pat = self.effective_pattern_value_for_key(
              sa.patterns,
              name,
            )
            if !allowed_in_old || self.subsumes(fb.value, eff_old_pat) {
              self.emit(
                fpath,
                OptionalFieldAdded,
                "added optional field `\{name}`",
                "<absent>",
                fb_sum,
              )
            } else {
              self.emit(
                fpath,
                ConstraintAdded,
                "added optional field constraint on open struct for `\{name}`",
                summarize_value(eff_old_pat),
                fb_sum,
              )
            }
          }
        }
      }
      (Some(fa), None) => {
        let fa_sum = summarize_value(fa.value)
        let allowed_in_new = self.struct_allows_field(sb, name)
        let eff_new_pat = self.effective_pattern_value_for_key(
          sb.patterns,
          name,
        )
        if !allowed_in_new || !self.subsumes(eff_new_pat, fa.value) {
          self.emit(
            fpath,
            FieldRemoved,
            "removed field `\{name}`",
            fa_sum,
            "<absent>",
          )
        } else {
          self.emit(
            fpath,
            ConstraintRelaxed,
            "removed field constraint `\{name}` on open struct",
            fa_sum,
            summarize_value(eff_new_pat),
          )
        }
      }
      (Some(fa), Some(fb)) => {
        let fa_req = fa.constraint != Optional
        let fb_req = fb.constraint != Optional
        if !fa_req && fb_req {
          self.emit(
            fpath,
            FieldBecameRequired,
            "field `\{name}` became required",
            summarize_value(fa.value),
            summarize_value(fb.value),
          )
        } else if fa_req && !fb_req {
          self.emit(
            fpath,
            FieldBecameOptional,
            "field `\{name}` became optional",
            summarize_value(fa.value),
            summarize_value(fb.value),
          )
        }
        self.diff_node(fpath, fa.value, fb.value)
      }
      (None, None) => ()
    }
  }
  if sa.patterns != sb.patterns {
    for pa in sa.patterns {
      let mut found_same_key = false
      for pb in sb.patterns {
        if pa.key_constraint == pb.key_constraint {
          found_same_key = true
          if pa.value_constraint != pb.value_constraint {
            let pseg = "[\{summarize_value(pa.key_constraint)}]"
            self.diff_node(
              push_path(path, pseg),
              pa.value_constraint,
              pb.value_constraint,
            )
          }
        }
      }
      if !found_same_key && !new_subsumes_old {
        let pseg = "[\{summarize_value(pa.key_constraint)}]"
        self.emit(
          push_path(path, pseg),
          ValueNarrowed,
          "pattern constraint `\{pseg}` changed",
          summarize_value(pa.value_constraint),
          "<modified>",
        )
      }
    }
    for pb in sb.patterns {
      let mut found_same_key = false
      for pa in sa.patterns {
        if pa.key_constraint == pb.key_constraint {
          found_same_key = true
          break
        }
      }
      if !found_same_key {
        let pseg = "[\{summarize_value(pb.key_constraint)}]"
        let ppath = push_path(path, pseg)
        if !new_subsumes_old {
          self.emit(
            ppath,
            ConstraintAdded,
            "added pattern constraint `\{pseg}`",
            "<absent>",
            summarize_value(pb.value_constraint),
          )
        } else {
          self.emit(
            ppath,
            ConstraintRelaxed,
            "added compatible pattern constraint `\{pseg}`",
            "<absent>",
            summarize_value(pb.value_constraint),
          )
        }
      }
    }
  }
}

///|
fn DiffCtx::diff_lists(
  self : DiffCtx,
  path : Array[String],
  la : @eval.ListValue,
  lb : @eval.ListValue,
  new_subsumes_old : Bool,
) -> Unit raise CompatFail {
  let old_s = summarize_value(@eval.Value::List(la))
  let new_s = summarize_value(@eval.Value::List(lb))
  match (la.tail, lb.tail) {
    (Some(_), None) =>
      self.emit(
        path,
        ListLengthTightened,
        "open list became fixed-length",
        old_s,
        new_s,
      )
    (None, Some(_)) =>
      if lb.elems.length() > la.elems.length() {
        self.emit(
          path,
          ListLengthTightened,
          "list minimum length increased from \{la.elems.length()} to \{lb.elems.length()}",
          old_s,
          new_s,
        )
      } else if new_subsumes_old {
        self.emit(
          path,
          ListWidened,
          "fixed-length list became open",
          old_s,
          new_s,
        )
      }
    (None, None) =>
      if la.elems.length() != lb.elems.length() {
        self.emit(
          path,
          ListLengthTightened,
          "fixed list length changed from \{la.elems.length()} to \{lb.elems.length()}",
          old_s,
          new_s,
        )
      }
    (Some(_), Some(_)) =>
      if lb.elems.length() > la.elems.length() {
        self.emit(
          path,
          ListLengthTightened,
          "list minimum length increased from \{la.elems.length()} to \{lb.elems.length()}",
          old_s,
          new_s,
        )
      } else if lb.elems.length() < la.elems.length() && new_subsumes_old {
        self.emit(
          path,
          ListWidened,
          "list minimum length decreased from \{la.elems.length()} to \{lb.elems.length()}",
          old_s,
          new_s,
        )
      }
  }
  let min_len = if la.elems.length() < lb.elems.length() {
    la.elems.length()
  } else {
    lb.elems.length()
  }
  for i in 0..<min_len {
    self.diff_node(push_path(path, i.to_string()), la.elems[i], lb.elems[i])
  }
  match la.tail {
    Some(ta) =>
      if lb.elems.length() > la.elems.length() {
        for i in la.elems.length()..<lb.elems.length() {
          self.diff_node(push_path(path, i.to_string()), ta, lb.elems[i])
        }
      }
    None => ()
  }
  match lb.tail {
    Some(tb) =>
      if la.elems.length() > lb.elems.length() {
        for i in lb.elems.length()..<la.elems.length() {
          self.diff_node(push_path(path, i.to_string()), la.elems[i], tb)
        }
      }
    None => ()
  }
  match (la.tail, lb.tail) {
    (Some(ta), Some(tb)) =>
      if ta != tb {
        self.diff_node(push_path(path, "..."), ta, tb)
      }
    _ => ()
  }
}

///|
fn DiffCtx::diff_disjunction_pair(
  self : DiffCtx,
  path : Array[String],
  da : @eval.DisjunctionValue,
  db : @eval.DisjunctionValue,
  new_subsumes_old : Bool,
) -> Unit raise CompatFail {
  let old_val = @eval.Value::Disjunction(da)
  let new_val = @eval.Value::Disjunction(db)
  let old_s = summarize_value(old_val)
  let new_s = summarize_value(new_val)
  let db_breaking_before = self.breaking_count()
  // Special case: nullable T | null vs T' | null
  match (split_nullable_pair(da), split_nullable_pair(db)) {
    (Some(va), Some(vb)) => {
      self.diff_node(path, va, vb)
      self.diff_defaults_if_changed(path, old_val, new_val)
      return
    }
    _ => ()
  }
  for item_a in da.items {
    if !self.subsumes(new_val, item_a.value) {
      let item_s = summarize_value(item_a.value)
      if is_concrete_literal(item_a.value) {
        self.emit(
          path,
          EnumValueRemoved,
          "removed allowed value `\{item_s}`",
          old_s,
          new_s,
        )
      } else {
        self.emit(
          path,
          TypeNarrowed,
          "removed type branch `\{item_s}`",
          old_s,
          new_s,
        )
      }
    }
  }
  for item_b in db.items {
    if !self.subsumes(old_val, item_b.value) {
      let item_s = summarize_value(item_b.value)
      if is_concrete_literal(item_b.value) {
        self.emit(
          path,
          EnumValueAdded,
          "added allowed value `\{item_s}`",
          old_s,
          new_s,
        )
      } else {
        self.emit(
          path,
          TypeWidened,
          "added type branch `\{item_s}`",
          old_s,
          new_s,
        )
      }
    }
  }
  self.diff_defaults_if_changed(path, old_val, new_val)
  if !new_subsumes_old && self.breaking_count() == db_breaking_before {
    self.emit(
      path,
      TypeNarrowed,
      "disjunction narrowed from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  }
}

///|
fn DiffCtx::diff_num_kinds(
  self : DiffCtx,
  path : Array[String],
  ba : @eval.NumBounds,
  bb : @eval.NumBounds,
  new_subsumes_old : Bool,
  old_subsumes_new : Bool,
) -> Unit raise CompatFail {
  let old_val = @eval.Value::NumKind(ba)
  let new_val = @eval.Value::NumKind(bb)
  let old_s = summarize_value(old_val)
  let new_s = summarize_value(new_val)
  let mut kind_changed = false
  if ba.kind != bb.kind {
    kind_changed = true
    match (ba.kind, bb.kind) {
      (Number, Int | Float) | (Int, Float) | (Float, Int) =>
        self.emit(
          path,
          TypeNarrowed,
          "numeric type narrowed from `\{ba.kind.format()}` to `\{bb.kind.format()}`",
          old_s,
          new_s,
        )
      (Int | Float, Number) =>
        self.emit(
          path,
          TypeWidened,
          "numeric type widened from `\{ba.kind.format()}` to `\{bb.kind.format()}`",
          old_s,
          new_s,
        )
      _ => ()
    }
  }
  let same_kind_a : @eval.NumBounds = { ..ba, kind: bb.kind, }
  let bounds_new_ok = self.subsumes(new_val, @eval.Value::NumKind(same_kind_a))
  let same_kind_b : @eval.NumBounds = { ..bb, kind: ba.kind, }
  let bounds_old_ok = self.subsumes(old_val, @eval.Value::NumKind(same_kind_b))
  if !bounds_new_ok || (!kind_changed && !new_subsumes_old) {
    self.emit(
      path,
      BoundsTightened,
      "numeric bounds tightened from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  } else if (!bounds_old_ok || (!kind_changed && !old_subsumes_new)) &&
    new_subsumes_old {
    self.emit(
      path,
      BoundsWidened,
      "numeric bounds widened from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  }
}

///|
fn DiffCtx::diff_string_kinds(
  self : DiffCtx,
  path : Array[String],
  sa : @eval.StringBounds,
  ra : @eval.RegexConstraints,
  sb : @eval.StringBounds,
  rb : @eval.RegexConstraints,
) -> Unit raise CompatFail {
  let old_val = @eval.Value::StringKind(sa, ra)
  let new_val = @eval.Value::StringKind(sb, rb)
  let old_s = summarize_value(old_val)
  let new_s = summarize_value(new_val)
  let empty_re = @eval.RegexConstraints::empty()
  let bounds_new_ok = self.subsumes(
    @eval.Value::StringKind(sb, empty_re),
    @eval.Value::StringKind(sa, empty_re),
  )
  let bounds_old_ok = self.subsumes(
    @eval.Value::StringKind(sa, empty_re),
    @eval.Value::StringKind(sb, empty_re),
  )
  if !bounds_new_ok {
    self.emit(
      path,
      BoundsTightened,
      "string bounds tightened from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  } else if !bounds_old_ok {
    self.emit(
      path,
      BoundsWidened,
      "string bounds widened from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  }
  let any_sb = @eval.StringBounds::any()
  let regex_new_ok = self.subsumes(
    @eval.Value::StringKind(any_sb, rb),
    @eval.Value::StringKind(any_sb, ra),
  )
  let regex_old_ok = self.subsumes(
    @eval.Value::StringKind(any_sb, ra),
    @eval.Value::StringKind(any_sb, rb),
  )
  if !regex_new_ok {
    self.emit(
      path,
      RegexTightened,
      "regex constraint tightened from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  } else if !regex_old_ok {
    self.emit(
      path,
      RegexWidened,
      "regex constraint widened from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  }
}

///|
fn DiffCtx::diff_node(
  self : DiffCtx,
  path : Array[String],
  old_val : @eval.Value,
  new_val : @eval.Value,
) -> Unit raise CompatFail {
  if old_val == new_val {
    return
  }
  match self.budget.consume_step() {
    Err(e) =>
      raise CompatFail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) =>
      raise CompatFail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  defer self.budget.leave_depth()

  let new_subsumes_old = self.subsumes(new_val, old_val)
  let old_subsumes_new = self.subsumes(old_val, new_val)
  let breaking_before = self.breaking_count()
  let changes_before = self.changes.length()
  let old_s = summarize_value(old_val)
  let new_s = summarize_value(new_val)

  match (old_val, new_val) {
    (Constrained(va, ca), Constrained(vb, cb)) => {
      if va != vb {
        self.diff_node(path, va, vb)
      }
      self.diff_constraints(path, old_val, ca, new_val, cb, new_subsumes_old)
    }
    (Constrained(va, ca), _) => {
      if va != new_val {
        self.diff_node(path, va, new_val)
      }
      self.diff_constraints(path, old_val, ca, new_val, [], new_subsumes_old)
    }
    (_, Constrained(vb, cb)) => {
      if old_val != vb {
        self.diff_node(path, old_val, vb)
      }
      self.diff_constraints(path, old_val, [], new_val, cb, new_subsumes_old)
    }
    (Struct(sa), Struct(sb)) =>
      self.diff_structs(path, sa, sb, new_subsumes_old)
    (List(la), List(lb)) => self.diff_lists(path, la, lb, new_subsumes_old)
    (Disjunction(da), Disjunction(db)) =>
      self.diff_disjunction_pair(path, da, db, new_subsumes_old)
    (Disjunction(da), _) =>
      if new_subsumes_old {
        if old_subsumes_new {
          self.diff_defaults_if_changed(path, old_val, new_val)
        } else {
          self.emit(
            path,
            TypeWidened,
            "type widened from `\{old_s}` to `\{new_s}`",
            old_s,
            new_s,
          )
        }
      } else {
        let mut all_concrete = true
        for item in da.items {
          if !is_concrete_literal(item.value) {
            all_concrete = false
            break
          }
        }
        if all_concrete {
          self.emit(
            path,
            EnumValueRemoved,
            "enum narrowed from `\{old_s}` to `\{new_s}`",
            old_s,
            new_s,
          )
        } else {
          self.emit(
            path,
            TypeNarrowed,
            "type narrowed from `\{old_s}` to `\{new_s}`",
            old_s,
            new_s,
          )
        }
      }
    (_, Disjunction(_)) =>
      if new_subsumes_old {
        if old_subsumes_new {
          self.diff_defaults_if_changed(path, old_val, new_val)
        } else if is_concrete_literal(old_val) {
          self.emit(
            path,
            EnumValueAdded,
            "allowed values widened from `\{old_s}` to `\{new_s}`",
            old_s,
            new_s,
          )
        } else {
          self.emit(
            path,
            TypeWidened,
            "type widened from `\{old_s}` to `\{new_s}`",
            old_s,
            new_s,
          )
        }
      } else {
        self.emit(
          path,
          TypeNarrowed,
          "type narrowed from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      }
    (NumKind(ba), NumKind(bb)) =>
      self.diff_num_kinds(path, ba, bb, new_subsumes_old, old_subsumes_new)
    (StringKind(sa, ra), StringKind(sb, rb)) =>
      self.diff_string_kinds(path, sa, ra, sb, rb)
    (BytesKind(_), BytesKind(_)) =>
      if !new_subsumes_old {
        self.emit(
          path,
          BoundsTightened,
          "bytes bounds tightened from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      } else if !old_subsumes_new {
        self.emit(
          path,
          BoundsWidened,
          "bytes bounds widened from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      }
    (BoolKind, Bool(_))
    | (NumKind(_), Int(_) | Float(_))
    | (StringKind(_, _), String(_))
    | (BytesKind(_), Bytes(_))
    | (Top, _) =>
      if new_subsumes_old {
        self.emit(
          path,
          ValueWidened,
          "value widened from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      } else {
        self.emit(
          path,
          TypeNarrowed,
          "type narrowed from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      }
    (Bool(_), BoolKind)
    | (Int(_) | Float(_), NumKind(_))
    | (String(_), StringKind(_, _))
    | (Bytes(_), BytesKind(_))
    | (_, Top) =>
      if new_subsumes_old {
        self.emit(
          path,
          TypeWidened,
          "type widened from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      } else {
        self.emit(
          path,
          TypeNarrowed,
          "type narrowed from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      }
    (Bool(_), Bool(_))
    | (Int(_), Int(_))
    | (Float(_), Float(_))
    | (String(_), String(_))
    | (Bytes(_), Bytes(_)) =>
      self.emit(
        path,
        ValueNarrowed,
        "concrete value changed from `\{old_s}` to `\{new_s}`",
        old_s,
        new_s,
      )
    _ =>
      if new_subsumes_old {
        self.emit(
          path,
          ValueWidened,
          "schema widened from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      } else {
        self.emit(
          path,
          TypeNarrowed,
          "type changed from `\{old_s}` to `\{new_s}`",
          old_s,
          new_s,
        )
      }
  }

  // Soundness guarantee: if new_val does not subsume old_val and no Breaking
  // item was recorded under this node, emit ValueNarrowed.
  if !new_subsumes_old && self.breaking_count() == breaking_before {
    self.emit(
      path,
      ValueNarrowed,
      "schema narrowed from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  } else if new_subsumes_old &&
    !old_subsumes_new &&
    self.changes.length() == changes_before {
    self.emit(
      path,
      ValueWidened,
      "schema widened from `\{old_s}` to `\{new_s}`",
      old_s,
      new_s,
    )
  }
}

///|
fn build_report(
  old_source : String,
  new_source : String,
  changes : Array[SchemaChange],
) -> CompatReport {
  let mut breaking : Int32 = 0
  let mut compatible : Int32 = 0
  let mut info : Int32 = 0
  for ch in changes {
    match ch.severity {
      Breaking => breaking += 1
      Compatible => compatible += 1
      Info => info += 1
    }
  }
  {
    compatible: breaking == 0,
    breaking_count: breaking,
    compatible_count: compatible,
    info_count: info,
    old_source,
    new_source,
    changes,
  }
}

///|
/// Compares two evaluated `@eval.Value` schemas and returns a detailed
/// `CompatReport` backed by `@eval.subsumes_with_options`.
pub fn diff_values(
  old_val : @eval.Value,
  new_val : @eval.Value,
  old_label~ : String = "<old>",
  new_label~ : String = "<new>",
  limits? : @eval.EvalLimits,
) -> Result[CompatReport, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let ctx = DiffCtx::new(eff_limits)
  try {
    ctx.diff_node([], old_val, new_val)
    Ok(build_report(old_label, new_label, ctx.changes))
  } catch {
    CompatFail(errs) => Err(errs)
  }
}

///|
fn is_json_schema_keyword(key : String) -> Bool {
  match key {
    "$schema"
    | "$id"
    | "$defs"
    | "definitions"
    | "$ref"
    | "$comment"
    | "type"
    | "properties"
    | "required"
    | "additionalProperties"
    | "patternProperties"
    | "items"
    | "prefixItems"
    | "allOf"
    | "anyOf"
    | "oneOf"
    | "not"
    | "if"
    | "then"
    | "else"
    | "enum"
    | "const"
    | "minimum"
    | "maximum"
    | "exclusiveMinimum"
    | "exclusiveMaximum"
    | "multipleOf"
    | "minLength"
    | "maxLength"
    | "pattern"
    | "minItems"
    | "maxItems"
    | "uniqueItems"
    | "minProperties"
    | "maxProperties"
    | "nullable"
    | "title"
    | "description" => true
    _ => false
  }
}

///|
fn first_non_ws_char(s : String) -> Char? {
  for ch in s {
    if ch != ' ' && ch != '\t' && ch != '\n' && ch != '\r' {
      return Some(ch)
    }
  }
  None
}

///|
fn has_json_suffix(label : String) -> Bool {
  label.has_suffix(".json") || label.has_suffix(".JSON")
}

///|
fn has_cue_suffix(label : String) -> Bool {
  label.has_suffix(".cue") || label.has_suffix(".CUE")
}

///|
fn has_yaml_suffix(label : String) -> Bool {
  label.has_suffix(".yaml") ||
  label.has_suffix(".yml") ||
  label.has_suffix(".YAML") ||
  label.has_suffix(".YML")
}

///|
fn json_expr_has_schema_keywords(expr : @syntax.Expr) -> Bool {
  match expr {
    Struct(decls, _) => {
      if decls.is_empty() {
        return true
      }
      for decl in decls {
        match decl {
          Field(labels, _, _, _) =>
            if !labels.is_empty() {
              match labels[0].label {
                StringLit(k, _) | Ident(k, _, _) =>
                  if is_json_schema_keyword(k) {
                    return true
                  }
                _ => ()
              }
            }
          _ => ()
        }
      }
      false
    }
    _ => false
  }
}

///|
fn detect_format(
  source : String,
  label : String,
  limits : @eval.EvalLimits,
) -> SchemaFormat {
  if @codec.is_openapi_document(source, limits~) {
    return OpenApi
  }
  if has_json_suffix(label) {
    return JsonSchema
  }
  if first_non_ws_char(source) == Some('{') {
    match @codec.validate_strict_json(source, limits~) {
      Ok(expr) =>
        if json_expr_has_schema_keywords(expr) {
          return JsonSchema
        } else {
          return Cue
        }
      Err(_) => return Cue
    }
  }
  if has_cue_suffix(label) {
    return Cue
  }
  if has_yaml_suffix(label) {
    match @codec.parse_yaml_value(source, limits~) {
      Ok(Struct(s)) => {
        for f in s.fields {
          if f.kind == Regular && is_json_schema_keyword(f.name) {
            return JsonSchema
          }
        }
        return Cue
      }
      _ => ()
    }
  }
  match eval_cue_source(source, limits) {
    Ok(_) => Cue
    Err(_) =>
      match @codec.parse_yaml_value(source, limits~) {
        Ok(Struct(s)) => {
          for f in s.fields {
            if f.kind == Regular && is_json_schema_keyword(f.name) {
              return JsonSchema
            }
          }
          Cue
        }
        _ => Cue
      }
  }
}

///|
fn strip_hash_prefix(name : String) -> String {
  if !name.has_prefix("#") {
    return name
  }
  let chars = name.to_array()
  let buf = StringBuilder()
  for i in 1..<chars.length() {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn preferred_ident_kind(name : String) -> @syntax.IdentKind {
  if name.has_prefix("_#") {
    HiddenDef
  } else if name.has_prefix("#") {
    Def
  } else if name.has_prefix("_") {
    Hidden
  } else {
    Regular
  }
}

///|
fn lookup_field_flexible(
  s : @eval.StructValue,
  raw_name : String,
) -> @eval.Value? {
  let pref = preferred_ident_kind(raw_name)
  for f in s.fields {
    if f.name == raw_name && f.kind == pref {
      return Some(f.value)
    }
  }
  if !raw_name.has_prefix("#") && !raw_name.has_prefix("_") {
    let def_name = "#" + raw_name
    for f in s.fields {
      if f.name == def_name && f.kind == Def {
        return Some(f.value)
      }
    }
  } else if raw_name.has_prefix("#") {
    let reg_name = strip_hash_prefix(raw_name)
    for f in s.fields {
      if f.name == reg_name && f.kind == Regular {
        return Some(f.value)
      }
    }
  }
  None
}

///|
fn eval_cue_source(
  source : String,
  limits : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let cfg = @builtins.default_eval_config(limits~)
  let raw = @eval.eval_source_with_config(source, cfg)
  let budget = @eval.EvalBudget::new(cfg.limits)
  let checked = @eval.validate_determined_constraints(
    raw,
    budget,
    validator?=cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(checked)
  if errs.is_empty() {
    Ok(checked)
  } else {
    Err(errs)
  }
}

///|
fn select_cue_target(
  val : @eval.Value,
  def_name : String?,
) -> Result[CompiledTarget, Array[@eval.CueError]] {
  match def_name {
    Some(name) =>
      match val {
        Struct(s) =>
          match lookup_field_flexible(s, name) {
            Some(v) => Ok(Single(v))
            None =>
              Err([
                @eval.CueError::new(
                  UndefinedRef,
                  "definition `\{name}` not found in schema",
                ),
              ])
          }
        _ =>
          Err([
            @eval.CueError::new(
              UndefinedRef,
              "definition `\{name}` not found in schema",
            ),
          ])
      }
    None =>
      match val {
        Struct(s) => {
          let mut regular_count = 0
          let defs : Array[(String, @eval.Value)] = []
          for f in s.fields {
            if f.kind == Regular {
              regular_count += 1
            } else if f.kind == Def {
              defs.push((f.name, f.value))
            }
          }
          if regular_count == 0 && !defs.is_empty() {
            if defs.length() == 1 {
              Ok(Single(defs[0].1))
            } else {
              defs.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
              Ok(SchemaMap(defs))
            }
          } else {
            Ok(Single(val))
          }
        }
        _ => Ok(Single(val))
      }
  }
}

///|
fn prepare_json_schema_text(
  source : String,
  label : String,
  limits : @eval.EvalLimits,
) -> Result[String, Array[@eval.CueError]] {
  if has_json_suffix(label) || first_non_ws_char(source) == Some('{') {
    return Ok(source)
  }
  match @codec.validate_strict_json(source, limits~) {
    Ok(_) => Ok(source)
    Err(_) =>
      match @codec.parse_yaml_value(source, limits~) {
        Ok(val) => @codec.export_json_value(val, limits~)
        Err(_) => Ok(source)
      }
  }
}

///|
fn compile_json_schema_target(
  source : String,
  label : String,
  def_name : String?,
  other_is_json_schema : Bool,
  limits : @eval.EvalLimits,
) -> Result[CompiledTarget, Array[@eval.CueError]] {
  let json_text = match prepare_json_schema_text(source, label, limits) {
    Ok(t) => t
    Err(errs) => return Err(errs)
  }
  let cue_src = match @codec.import_json_schema(json_text, limits~) {
    Ok(s) => s
    Err(errs) => return Err(errs)
  }
  let val = match eval_cue_source(cue_src, limits) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  match val {
    Struct(s) =>
      match def_name {
        Some(name) =>
          match lookup_field_flexible(s, name) {
            Some(v) => Ok(Single(v))
            None =>
              if !other_is_json_schema {
                match lookup_field_flexible(s, "#Schema") {
                  Some(v) => Ok(Single(v))
                  None =>
                    Err([
                      @eval.CueError::new(
                        UndefinedRef,
                        "definition `#Schema` not found in compiled JSON Schema",
                      ),
                    ])
                }
              } else {
                Err([
                  @eval.CueError::new(
                    UndefinedRef,
                    "definition `\{name}` not found in schema",
                  ),
                ])
              }
          }
        None =>
          match lookup_field_flexible(s, "#Schema") {
            Some(v) => Ok(Single(v))
            None =>
              Err([
                @eval.CueError::new(
                  UndefinedRef,
                  "definition `#Schema` not found in compiled JSON Schema",
                ),
              ])
          }
      }
    _ =>
      Err([
        @eval.CueError::new(
          InvalidArg,
          "compiled JSON Schema did not evaluate to a struct",
        ),
      ])
  }
}

///|
fn compile_openapi_target(
  source : String,
  def_name : String?,
  limits : @eval.EvalLimits,
) -> Result[CompiledTarget, Array[@eval.CueError]] {
  let pairs = match @codec.import_openapi_schema_map(source, limits~) {
    Ok(p) => p
    Err(errs) => return Err(errs)
  }
  let evaluated : Array[(String, @eval.Value)] = []
  for pair in pairs {
    let (sname, cue_src) = pair
    let val = match eval_cue_source(cue_src, limits) {
      Ok(v) => v
      Err(errs) => return Err(errs)
    }
    match val {
      Struct(s) =>
        match lookup_field_flexible(s, "#Schema") {
          Some(sv) => evaluated.push((sname, sv))
          None =>
            return Err([
              @eval.CueError::new(
                UndefinedRef,
                "compiled OpenAPI schema `\{sname}` is missing `#Schema`",
              ),
            ])
        }
      _ =>
        return Err([
          @eval.CueError::new(
            InvalidArg,
            "compiled OpenAPI schema `\{sname}` did not evaluate to a struct",
          ),
        ])
    }
  }
  match def_name {
    Some(raw_name) => {
      let stripped = strip_hash_prefix(raw_name)
      for entry in evaluated {
        if entry.0 == raw_name || entry.0 == stripped {
          return Ok(Single(entry.1))
        }
      }
      Err([
        @eval.CueError::new(
          UndefinedRef,
          "OpenAPI schema `\{stripped}` not found in `components.schemas`",
        ),
      ])
    }
    None => Ok(SchemaMap(evaluated))
  }
}

///|
fn maybe_collapse_cue_schema_map_for_single(
  target : CompiledTarget,
  other : CompiledTarget,
  format : SchemaFormat,
) -> CompiledTarget {
  match (format, target, other) {
    (Cue, SchemaMap(entries), Single(_)) => {
      for entry in entries {
        if entry.0 == "#Schema" {
          return Single(entry.1)
        }
      }
      target
    }
    _ => target
  }
}

///|
fn lookup_map_entry(
  entries : Array[(String, @eval.Value)],
  name : String,
) -> @eval.Value? {
  for entry in entries {
    if entry.0 == name {
      return Some(entry.1)
    }
  }
  None
}

///|
fn diff_compiled_targets(
  old_target : CompiledTarget,
  new_target : CompiledTarget,
  old_label : String,
  new_label : String,
  limits : @eval.EvalLimits,
) -> Result[CompatReport, Array[@eval.CueError]] {
  match (old_target, new_target) {
    (Single(ov), Single(nv)) =>
      diff_values(ov, nv, old_label~, new_label~, limits~)
    (SchemaMap(omap), SchemaMap(nmap)) => {
      let names : Array[String] = []
      let seen : Map[String, Bool] = Map([])
      for entry in omap {
        if !seen.contains(entry.0) {
          seen[entry.0] = true
          names.push(entry.0)
        }
      }
      for entry in nmap {
        if !seen.contains(entry.0) {
          seen[entry.0] = true
          names.push(entry.0)
        }
      }
      names.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
      let ctx = DiffCtx::new(limits)
      try {
        for sname in names {
          let spath = [sname]
          match (lookup_map_entry(omap, sname), lookup_map_entry(nmap, sname)) {
            (None, Some(nv)) =>
              ctx.emit(
                spath,
                OptionalFieldAdded,
                "added schema `\{sname}`",
                "<absent>",
                summarize_value(nv),
              )
            (Some(ov), None) =>
              ctx.emit(
                spath,
                FieldRemoved,
                "removed schema `\{sname}`",
                summarize_value(ov),
                "<absent>",
              )
            (Some(ov), Some(nv)) => ctx.diff_node(spath, ov, nv)
            (None, None) => ()
          }
        }
        Ok(build_report(old_label, new_label, ctx.changes))
      } catch {
        CompatFail(errs) => Err(errs)
      }
    }
    (SchemaMap(map), Single(sv)) =>
      if map.length() == 1 {
        diff_values(map[0].1, sv, old_label~, new_label~, limits~)
      } else if map.is_empty() {
        Err([
          @eval.CueError::new(
            InvalidArg,
            "no schemas found in `\{old_label}`; cannot compare against single schema",
          ),
        ])
      } else {
        Err([
          @eval.CueError::new(
            InvalidArg,
            "multiple schemas found in `\{old_label}`; specify `def_name` (-d <name>) to select which schema to compare",
          ),
        ])
      }
    (Single(sv), SchemaMap(map)) =>
      if map.length() == 1 {
        diff_values(sv, map[0].1, old_label~, new_label~, limits~)
      } else if map.is_empty() {
        Err([
          @eval.CueError::new(
            InvalidArg,
            "no schemas found in `\{new_label}`; cannot compare against single schema",
          ),
        ])
      } else {
        Err([
          @eval.CueError::new(
            InvalidArg,
            "multiple schemas found in `\{new_label}`; specify `def_name` (-d <name>) to select which schema to compare",
          ),
        ])
      }
  }
}

///|
/// Compares two schema sources (`CUE`, `JSON Schema`, or `OpenAPI 3.0/3.1`),
/// auto-detecting formats when `options.old_format` / `options.new_format` is
/// `Auto`, and returns a `CompatReport`.
pub fn diff_schemas(
  old_source : String,
  new_source : String,
  options~ : DiffOptions = DiffOptions::default(),
) -> Result[CompatReport, Array[@eval.CueError]] {
  let old_fmt = match options.old_format {
    Auto => detect_format(old_source, options.old_label, options.limits)
    explicit => explicit
  }
  let new_fmt = match options.new_format {
    Auto => detect_format(new_source, options.new_label, options.limits)
    explicit => explicit
  }
  let old_raw = match old_fmt {
    Auto | Cue =>
      match eval_cue_source(old_source, options.limits) {
        Ok(v) =>
          match select_cue_target(v, options.def_name) {
            Ok(t) => t
            Err(errs) => return Err(errs)
          }
        Err(errs) => return Err(errs)
      }
    JsonSchema =>
      match
        compile_json_schema_target(
          old_source,
          options.old_label,
          options.def_name,
          new_fmt == JsonSchema,
          options.limits,
        ) {
        Ok(t) => t
        Err(errs) => return Err(errs)
      }
    OpenApi =>
      match
        compile_openapi_target(old_source, options.def_name, options.limits) {
        Ok(t) => t
        Err(errs) => return Err(errs)
      }
  }
  let new_raw = match new_fmt {
    Auto | Cue =>
      match eval_cue_source(new_source, options.limits) {
        Ok(v) =>
          match select_cue_target(v, options.def_name) {
            Ok(t) => t
            Err(errs) => return Err(errs)
          }
        Err(errs) => return Err(errs)
      }
    JsonSchema =>
      match
        compile_json_schema_target(
          new_source,
          options.new_label,
          options.def_name,
          old_fmt == JsonSchema,
          options.limits,
        ) {
        Ok(t) => t
        Err(errs) => return Err(errs)
      }
    OpenApi =>
      match
        compile_openapi_target(new_source, options.def_name, options.limits) {
        Ok(t) => t
        Err(errs) => return Err(errs)
      }
  }
  let old_target = maybe_collapse_cue_schema_map_for_single(
    old_raw, new_raw, old_fmt,
  )
  let new_target = maybe_collapse_cue_schema_map_for_single(
    new_raw, old_target, new_fmt,
  )
  diff_compiled_targets(
    old_target,
    new_target,
    options.old_label,
    options.new_label,
    options.limits,
  )
}

///|
fn eval_package_checked(
  fs : @modsys.ModuleFs,
  dir : String,
  pkg_name : String?,
  cwd : String,
  limits : @modsys.ModLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let cfg = @builtins.default_eval_config(limits=limits.eval_limits)
  let val = match
    @modsys.eval_package_with_config(fs, dir, cfg, pkg_name?, cwd~, limits~) {
    Ok(v) => v
    Err(mod_errs) => {
      let out : Array[@eval.CueError] = []
      for me in mod_errs {
        out.push(me.to_cue_error())
      }
      return Err(out)
    }
  }
  let budget = @eval.EvalBudget::new(cfg.limits)
  let checked = @eval.validate_determined_constraints(
    val,
    budget,
    validator?=cfg.validator_resolver,
  )
  let errs = @eval.collect_errors(checked)
  if errs.is_empty() {
    Ok(checked)
  } else {
    Err(errs)
  }
}

///|
/// Evaluates and compares two CUE packages via `@modsys.ModuleFs`.
pub fn diff_packages(
  fs : @modsys.ModuleFs,
  old_dir : String,
  new_dir : String,
  def_name? : String,
  old_pkg? : String,
  new_pkg? : String,
  cwd~ : String = ".",
  limits? : @modsys.ModLimits,
) -> Result[CompatReport, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@modsys.ModLimits::default())
  let old_val = match
    eval_package_checked(fs, old_dir, old_pkg, cwd, eff_limits) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  let new_val = match
    eval_package_checked(fs, new_dir, new_pkg, cwd, eff_limits) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  let old_target = match select_cue_target(old_val, def_name) {
    Ok(t) => t
    Err(errs) => return Err(errs)
  }
  let new_target = match select_cue_target(new_val, def_name) {
    Ok(t) => t
    Err(errs) => return Err(errs)
  }
  diff_compiled_targets(
    old_target,
    new_target,
    old_dir,
    new_dir,
    eff_limits.eval_limits,
  )
}

///|
/// Formats a `CompatReport` as a human-readable text report.
pub fn format_text(report : CompatReport) -> String {
  let buf = StringBuilder()
  let status = if report.compatible { "COMPATIBLE" } else { "BREAKING" }
  buf.write_string("Compatibility: \{status}\n")
  buf.write_string("Old: \{report.old_source}\n")
  buf.write_string("New: \{report.new_source}\n")
  buf.write_string(
    "Summary: \{report.breaking_count} breaking, \{report.compatible_count} compatible, \{report.info_count} info\n",
  )
  if report.changes.is_empty() {
    buf.write_string("No schema changes detected.\n")
    return buf.to_string()
  }
  for ch in report.changes {
    let sev = severity_upper(ch.severity)
    let path_s = format_path_str(ch.path)
    buf.write_string("[\{sev}] (\{ch.rule_id}) \{path_s}: \{ch.message}\n")
  }
  buf.to_string()
}

///|
fn write_json_string(buf : StringBuilder, s : String) -> Unit {
  buf.write_char('"')
  for ch in s {
    match ch {
      '"' => buf.write_string("\\\"")
      '\\' => buf.write_string("\\\\")
      '\b' => buf.write_string("\\b")
      '\u{0C}' => buf.write_string("\\f")
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      _ => {
        let code = ch.to_int()
        if code < 0x20 {
          let hi = (code >> 4) & 0xF
          let lo = code & 0xF
          buf.write_string("\\u00")
          buf.write_char(hex_digit(hi))
          buf.write_char(hex_digit(lo))
        } else {
          buf.write_char(ch)
        }
      }
    }
  }
  buf.write_char('"')
}

///|
fn hex_digit(n : Int32) -> Char {
  if n < 10 {
    (n + '0'.to_int()).unsafe_to_char()
  } else {
    (n - 10 + 'a'.to_int()).unsafe_to_char()
  }
}

///|
fn write_indent(buf : StringBuilder, indent : Int32, depth : Int32) -> Unit {
  if indent <= 0 {
    return
  }
  let spaces = indent * depth
  for _ in 0..<spaces {
    buf.write_char(' ')
  }
}

///|
fn write_nl(buf : StringBuilder, indent : Int32) -> Unit {
  if indent > 0 {
    buf.write_char('\n')
  }
}

///|
fn write_colon(buf : StringBuilder, indent : Int32) -> Unit {
  if indent > 0 {
    buf.write_string(": ")
  } else {
    buf.write_char(':')
  }
}

///|
fn write_json_string_array(buf : StringBuilder, items : Array[String]) -> Unit {
  buf.write_char('[')
  for i, item in items {
    if i > 0 {
      buf.write_char(',')
    }
    write_json_string(buf, item)
  }
  buf.write_char(']')
}

///|
/// Formats a `CompatReport` as deterministic RFC 8259 JSON.
pub fn format_json(report : CompatReport, indent~ : Int32 = 2) -> String {
  let eff_indent = if indent > 0 { indent } else { 0 }
  let buf = StringBuilder()
  buf.write_char('{')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "compatible")
  write_colon(buf, eff_indent)
  buf.write_string(if report.compatible { "true" } else { "false" })
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "breaking_count")
  write_colon(buf, eff_indent)
  buf.write_string(report.breaking_count.to_string())
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "compatible_count")
  write_colon(buf, eff_indent)
  buf.write_string(report.compatible_count.to_string())
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "info_count")
  write_colon(buf, eff_indent)
  buf.write_string(report.info_count.to_string())
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "old_source")
  write_colon(buf, eff_indent)
  write_json_string(buf, report.old_source)
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "new_source")
  write_colon(buf, eff_indent)
  write_json_string(buf, report.new_source)
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "changes")
  write_colon(buf, eff_indent)
  if report.changes.is_empty() {
    buf.write_string("[]")
  } else {
    buf.write_char('[')
    write_nl(buf, eff_indent)
    for i, ch in report.changes {
      if i > 0 {
        buf.write_char(',')
        write_nl(buf, eff_indent)
      }
      write_indent(buf, eff_indent, 2)
      buf.write_char('{')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 3)
      write_json_string(buf, "path")
      write_colon(buf, eff_indent)
      write_json_string_array(buf, ch.path)
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 3)
      write_json_string(buf, "severity")
      write_colon(buf, eff_indent)
      write_json_string(buf, severity_str(ch.severity))
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 3)
      write_json_string(buf, "kind")
      write_colon(buf, eff_indent)
      write_json_string(buf, kind_name(ch.kind))
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 3)
      write_json_string(buf, "rule_id")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.rule_id)
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 3)
      write_json_string(buf, "message")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.message)
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 3)
      write_json_string(buf, "old_summary")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.old_summary)
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 3)
      write_json_string(buf, "new_summary")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.new_summary)
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 2)
      buf.write_char('}')
    }
    write_nl(buf, eff_indent)
    write_indent(buf, eff_indent, 1)
    buf.write_char(']')
  }
  write_nl(buf, eff_indent)
  buf.write_char('}')
  buf.to_string()
}

///|
fn collect_unique_rules(
  changes : Array[SchemaChange],
) -> Array[(String, ChangeKind, ChangeSeverity)] {
  let seen : Map[String, Bool] = Map([])
  let out : Array[(String, ChangeKind, ChangeSeverity)] = []
  for ch in changes {
    if !seen.contains(ch.rule_id) {
      seen[ch.rule_id] = true
      out.push((ch.rule_id, ch.kind, ch.severity))
    }
  }
  out.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
  out
}

///|
/// Formats a `CompatReport` as SARIF 2.1.0 JSON suitable for CI code-scanning gates.
pub fn format_sarif(report : CompatReport, indent~ : Int32 = 2) -> String {
  let eff_indent = if indent > 0 { indent } else { 0 }
  let rules = collect_unique_rules(report.changes)
  let buf = StringBuilder()
  buf.write_char('{')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "$schema")
  write_colon(buf, eff_indent)
  write_json_string(buf, "https://json.schemastore.org/sarif-2.1.0.json")
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "version")
  write_colon(buf, eff_indent)
  write_json_string(buf, "2.1.0")
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  write_json_string(buf, "runs")
  write_colon(buf, eff_indent)
  buf.write_char('[')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 2)
  buf.write_char('{')
  write_nl(buf, eff_indent)

  // tool
  write_indent(buf, eff_indent, 3)
  write_json_string(buf, "tool")
  write_colon(buf, eff_indent)
  buf.write_char('{')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 4)
  write_json_string(buf, "driver")
  write_colon(buf, eff_indent)
  buf.write_char('{')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 5)
  write_json_string(buf, "name")
  write_colon(buf, eff_indent)
  write_json_string(buf, "CueSmith")
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 5)
  write_json_string(buf, "version")
  write_colon(buf, eff_indent)
  write_json_string(buf, "0.1.0")
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 5)
  write_json_string(buf, "informationUri")
  write_colon(buf, eff_indent)
  write_json_string(buf, "https://github.com/BigSaltyMan/cuesmith")
  buf.write_char(',')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 5)
  write_json_string(buf, "rules")
  write_colon(buf, eff_indent)
  if rules.is_empty() {
    buf.write_string("[]")
  } else {
    buf.write_char('[')
    write_nl(buf, eff_indent)
    for i, rule in rules {
      let (rid, rkind, rsev) = rule
      if i > 0 {
        buf.write_char(',')
        write_nl(buf, eff_indent)
      }
      write_indent(buf, eff_indent, 6)
      buf.write_char('{')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 7)
      write_json_string(buf, "id")
      write_colon(buf, eff_indent)
      write_json_string(buf, rid)
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 7)
      write_json_string(buf, "name")
      write_colon(buf, eff_indent)
      write_json_string(buf, kind_name(rkind))
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 7)
      write_json_string(buf, "shortDescription")
      write_colon(buf, eff_indent)
      buf.write_char('{')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 8)
      write_json_string(buf, "text")
      write_colon(buf, eff_indent)
      write_json_string(buf, rule_description(rkind))
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 7)
      buf.write_char('}')
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 7)
      write_json_string(buf, "defaultConfiguration")
      write_colon(buf, eff_indent)
      buf.write_char('{')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 8)
      write_json_string(buf, "level")
      write_colon(buf, eff_indent)
      write_json_string(buf, sarif_level(rsev))
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 7)
      buf.write_char('}')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 6)
      buf.write_char('}')
    }
    write_nl(buf, eff_indent)
    write_indent(buf, eff_indent, 5)
    buf.write_char(']')
  }
  write_nl(buf, eff_indent)
  write_indent(buf, eff_indent, 4)
  buf.write_char('}')
  write_nl(buf, eff_indent)
  write_indent(buf, eff_indent, 3)
  buf.write_char('}')
  buf.write_char(',')
  write_nl(buf, eff_indent)

  // results
  write_indent(buf, eff_indent, 3)
  write_json_string(buf, "results")
  write_colon(buf, eff_indent)
  if report.changes.is_empty() {
    buf.write_string("[]")
  } else {
    buf.write_char('[')
    write_nl(buf, eff_indent)
    for i, ch in report.changes {
      if i > 0 {
        buf.write_char(',')
        write_nl(buf, eff_indent)
      }
      write_indent(buf, eff_indent, 4)
      buf.write_char('{')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 5)
      write_json_string(buf, "ruleId")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.rule_id)
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 5)
      write_json_string(buf, "level")
      write_colon(buf, eff_indent)
      write_json_string(buf, sarif_level(ch.severity))
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 5)
      write_json_string(buf, "message")
      write_colon(buf, eff_indent)
      buf.write_char('{')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 6)
      write_json_string(buf, "text")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.message)
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 5)
      buf.write_char('}')
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 5)
      write_json_string(buf, "locations")
      write_colon(buf, eff_indent)
      buf.write_char('[')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 6)
      buf.write_char('{')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 7)
      write_json_string(buf, "physicalLocation")
      write_colon(buf, eff_indent)
      buf.write_char('{')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 8)
      write_json_string(buf, "artifactLocation")
      write_colon(buf, eff_indent)
      buf.write_char('{')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 9)
      write_json_string(buf, "uri")
      write_colon(buf, eff_indent)
      write_json_string(buf, report.new_source)
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 8)
      buf.write_char('}')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 7)
      buf.write_char('}')
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 7)
      write_json_string(buf, "logicalLocations")
      write_colon(buf, eff_indent)
      buf.write_char('[')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 8)
      buf.write_char('{')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 9)
      write_json_string(buf, "fullyQualifiedName")
      write_colon(buf, eff_indent)
      write_json_string(buf, format_path_str(ch.path))
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 8)
      buf.write_char('}')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 7)
      buf.write_char(']')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 6)
      buf.write_char('}')
      write_nl(buf, eff_indent)
      write_indent(buf, eff_indent, 5)
      buf.write_char(']')
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 5)
      write_json_string(buf, "properties")
      write_colon(buf, eff_indent)
      buf.write_char('{')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 6)
      write_json_string(buf, "severity")
      write_colon(buf, eff_indent)
      write_json_string(buf, severity_str(ch.severity))
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 6)
      write_json_string(buf, "old")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.old_summary)
      buf.write_char(',')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 6)
      write_json_string(buf, "new")
      write_colon(buf, eff_indent)
      write_json_string(buf, ch.new_summary)
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 5)
      buf.write_char('}')
      write_nl(buf, eff_indent)

      write_indent(buf, eff_indent, 4)
      buf.write_char('}')
    }
    write_nl(buf, eff_indent)
    write_indent(buf, eff_indent, 3)
    buf.write_char(']')
  }
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 2)
  buf.write_char('}')
  write_nl(buf, eff_indent)

  write_indent(buf, eff_indent, 1)
  buf.write_char(']')
  write_nl(buf, eff_indent)
  buf.write_char('}')
  buf.to_string()
}
