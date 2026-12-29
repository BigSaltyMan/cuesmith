///|
/// Category of evaluation error in the CUE value lattice.
#derive(Eq, Debug)
pub(all) enum CueErrorKind {
  SyntaxError
  TypeConflict
  ValueConflict
  BoundsConflict
  RegexConflict
  FieldNotAllowed
  MissingRequired
  Incomplete
  AmbiguousDefault
  CycleError
  UndefinedRef
  InvalidOp
  ResourceLimit
  InvalidArg
}

///|
/// A structured CUE evaluation diagnostic carrying its field path and optional span.
#derive(Eq, Debug)
pub(all) struct CueError {
  path : Array[String]
  kind : CueErrorKind
  message : String
  span : @syntax.Span?
}

///|
/// Creates a `CueError` with an empty path and optional source span.
pub fn CueError::new(
  kind : CueErrorKind,
  message : String,
  span? : @syntax.Span,
) -> CueError {
  { path: [], kind, message, span, }
}

///|
/// Formats the error's field path as dot-separated segments.
pub fn CueError::format_path(self : CueError) -> String {
  if self.path.is_empty() {
    return ""
  }
  let buf = StringBuilder()
  for i, seg in self.path {
    if i > 0 {
      buf.write_char('.')
    }
    buf.write_string(seg)
  }
  buf.to_string()
}

///|
/// Formats the error including its path (if non-empty) and message.
pub fn CueError::format(self : CueError) -> String {
  let p = self.format_path()
  let base = if p.is_empty() { self.message } else { "\{p}: \{self.message}" }
  match self.span {
    Some(sp) => "\{base} (line \{sp.start.line}, col \{sp.start.column})"
    None => base
  }
}

///|
/// Returns a copy of this error with `seg` prepended to `path`.
pub fn CueError::with_prefix(self : CueError, seg : String) -> CueError {
  let path : Array[String] = [seg]
  for item in self.path {
    path.push(item)
  }
  { path, kind: self.kind, message: self.message, span: self.span, }
}

///|
/// One OR-clause in CUE's AND-of-ORs struct closedness model.
#derive(Eq, Debug)
pub(all) struct AllowedSet {
  fields : Array[String]
  patterns : Array[Value]
  allow_all : Bool
}

///|
/// A pattern constraint `[key_constraint]: value_constraint` on a struct.
#derive(Eq, Debug)
pub(all) struct PatternConstraint {
  key_constraint : Value
  value_constraint : Value
  alias_name : String?
}

///|
/// A single field entry inside a `StructValue`.
#derive(Eq, Debug)
pub(all) struct StructField {
  name : String
  kind : @syntax.IdentKind
  constraint : @syntax.FieldConstraint
  value : Value
}

///|
// A frozen registration schedule contains only labels. A phase can therefore
// never resurrect a source expression, default, hidden value, pattern or scope.
priv enum FrozenArc {
  FrozenLabel(@syntax.IdentKind, String)
  FrozenDynamic(Array[FrozenArc])
  FrozenYield(Array[FrozenArc])
  FrozenLate(Array[FrozenArc])
}

///|
priv struct FrozenArcs {
  events : Array[FrozenArc]
  has_deferred : Bool
}

///|
/// Freeze an owned, bounded-by-distinct-labels registration forest. Within
/// each operand every label's earliest effective registration dominates later
/// occurrences even when another operand is interleaved at the same waves.
/// Retaining all occurrences would double the snapshot at every v & v.
/// The wave traversal matches flatten_frozen_arcs; it never evaluates CUE.
fn FrozenArcs::compact(
  self : FrozenArcs,
  public_only~ : Bool = false,
) -> FrozenArcs {
  let result : Array[FrozenArc] = []
  let vectors : Array[Array[FrozenArc]] = [result]
  let seen : Map[(Int32, String), Bool] = Map([])
  let jobs : Array[(FrozenArc, Array[FrozenArc])] = []
  let dyns : Array[(Array[FrozenArc], Array[FrozenArc])] = []
  let yields : Array[(Array[FrozenArc], Array[FrozenArc])] = []
  let late : Array[(Array[FrozenArc], Array[FrozenArc])] = []
  fn feed(src : Array[FrozenArc], dst : Array[FrozenArc]) {
    for i = src.length() - 1; i >= 0; i = i - 1 {
      jobs.push((src[i], dst))
    }
  }
  fn advance(xs : Array[(Array[FrozenArc], Array[FrozenArc])]) {
    for i = xs.length() - 1; i >= 0; i = i - 1 {
      let (src, dst) = xs[i]
      feed(src, dst)
    }
    xs.clear()
  }
  feed(self.events, result)
  for ;; {
    while jobs.pop() is Some((node, dst)) {
      match node {
        FrozenLabel(kind, name) =>
          if (!public_only || (kind != Hidden && kind != HiddenDef)) &&
            !seen.contains((ident_kind_rank(kind), name)) {
            seen.set((ident_kind_rank(kind), name), true)
            dst.push(node)
          }
        FrozenDynamic(src) => {
          let child = []
          dst.push(FrozenDynamic(child))
          vectors.push(child)
          dyns.push((src, child))
        }
        FrozenYield(src) => {
          let child = []
          dst.push(FrozenYield(child))
          vectors.push(child)
          yields.push((src, child))
        }
        FrozenLate(src) => {
          let child = []
          dst.push(FrozenLate(child))
          vectors.push(child)
          late.push((src, child))
        }
      }
    }
    if dyns.is_empty() && yields.is_empty() {
      if late.is_empty() {
        break
      }
      advance(late)
    } else {
      advance(yields)
      advance(dyns)
    }
  }
  // The vectors above are new and private to this freeze. Remove every empty
  // stage bottom-up; no reference into the input forest is ever mutated.
  for i = vectors.length() - 1; i >= 0; i = i - 1 {
    let vec = vectors[i]
    let mut n = 0
    for j in 0..<vec.length() {
      let nonempty = match vec[j] {
        FrozenLabel(_, _) => true
        FrozenDynamic(y) | FrozenYield(y) | FrozenLate(y) => !y.is_empty()
      }
      if nonempty {
        if n != j {
          vec[n] = vec[j]
        }
        n = n + 1
      }
    }
    while vec.length() > n {
      ignore(vec.pop())
    }
  }
  { events: result, has_deferred: self.has_deferred, }
}

///|
// Do not retain private label names across a visibility boundary. The worklist
// only walks the already-produced arc tree and never enters an evaluator frame.
fn FrozenArcs::without_hidden(self : FrozenArcs) -> FrozenArcs {
  self.compact(public_only=true)
}

///|
fn flatten_frozen_arcs(
  roots : Array[Array[FrozenArc]],
) -> Array[(@syntax.IdentKind, String)] {
  let names = []
  for root in roots {
    let stack : Array[FrozenArc] = []
    let dyns : Array[Array[FrozenArc]] = []
    let yields : Array[Array[FrozenArc]] = []
    let choices : Array[Array[FrozenArc]] = []
    fn push_rev(xs : Array[FrozenArc]) {
      for i = xs.length() - 1; i >= 0; i = i - 1 {
        stack.push(xs[i])
      }
    }
    push_rev(root)
    for ;; {
      while stack.pop() is Some(node) {
        match node {
          FrozenLabel(k, n) => names.push((k, n))
          FrozenDynamic(xs) => dyns.push(xs)
          FrozenYield(xs) => yields.push(xs)
          FrozenLate(xs) => choices.push(xs)
        }
      }
      if dyns.is_empty() && yields.is_empty() {
        if choices.is_empty() {
          break
        }
        for i = choices.length() - 1; i >= 0; i = i - 1 {
          push_rev(choices[i])
        }
        choices.clear()
        continue
      }
      for i = yields.length() - 1; i >= 0; i = i - 1 {
        push_rev(yields[i])
      }
      for i = dyns.length() - 1; i >= 0; i = i - 1 {
        push_rev(dyns[i])
      }
      dyns.clear()
      yields.clear()
    }
  }
  names
}

///|
/// Read-only structure iteration metadata. The registration schedule only
/// carries field labels and phases, never CUE values, AST or evaluator scope.
/// It is owned by the value and can be shared safely by detached snapshots.
struct StructIteration {
  indices : Array[Int32]
  registration : FrozenArcs?
}

///|
/// Supplies a caller-defined index permutation. Never retains the caller's array.
pub fn StructIteration::from_indices(indices : Array[Int32]) -> StructIteration {
  { indices: indices.copy(), registration: None, }
}

///|
/// Returns an independent copy of the observable permutation.
pub fn StructIteration::indices(self : StructIteration) -> Array[Int32] {
  self.indices.copy()
}

///|
impl @debug.Debug for StructIteration with fn to_repr(self) {
  @debug.Debug::to_repr(self.indices)
}

///|
fn StructValue::with_registration(
  self : StructValue,
  arcs : FrozenArcs,
) -> StructValue {
  let registration = if arcs.has_deferred { Some(arcs.compact()) } else { None }
  {
    ..self,
    iteration_order: { indices: self.iteration_order.indices, registration, },
  }
}

///|
fn StructValue::inherit_registration(
  self : StructValue,
  src : StructValue,
) -> StructValue {
  match src.iteration_order.registration {
    Some(_) =>
      {
        ..self,
        iteration_order: {
          indices: self.iteration_order.indices,
          registration: src.iteration_order.registration,
        },
      }
    None => self
  }
}

///|
fn StructValue::arc_events(self : StructValue) -> Array[FrozenArc] {
  if self.iteration_order.registration is Some(a) {
    return a.events
  }
  let events = []
  for f in self.iteration_fields() {
    events.push(FrozenLabel(f.kind, f.name))
  }
  events
}

///|
fn StructValue::with_merged_registration(
  self : StructValue,
  a : StructValue,
  b : StructValue,
) -> StructValue {
  if a.iteration_order.registration is None &&
    b.iteration_order.registration is None {
    return self
  }
  let events = a.arc_events().copy()
  for e in b.arc_events() {
    events.push(e)
  }
  self
  .observe_as(flatten_frozen_arcs([events]))
  .with_registration({ events, has_deferred: true, })
}

///|
/// Canonical CUE struct value with fields, pattern constraints, and closedness rules.
#derive(Debug)
pub(all) struct StructValue {
  fields : Array[StructField]
  /// Observable CUE iteration as indices into the canonical fields array.
  /// normalized builds this automatically. For a manually constructed value,
  /// StructIteration::from_indices([]) uses the existing fields sequence.
  iteration_order : StructIteration
  patterns : Array[PatternConstraint]
  closed_rules : Array[AllowedSet]
  allow_ellipsis : Bool
  deferred_ids : Array[Int32]
}

///|
/// Field iteration is metadata, not part of the canonical CUE value.
pub impl Eq for StructValue with fn equal(self, other) {
  self.fields == other.fields &&
  self.patterns == other.patterns &&
  self.closed_rules == other.closed_rules &&
  self.allow_ellipsis == other.allow_ellipsis &&
  self.deferred_ids == other.deferred_ids
}

///|
/// Never reevaluate a field to enumerate it. Manually constructed values can
/// lack a permutation; malformed metadata cannot index off the end or lose
/// fields. This is not used by equality, hashing, diagnostics or lookup.
fn StructValue::iteration_fields(self : StructValue) -> Iter[StructField] {
  let n = self.fields.length()
  if n < 2 || self.iteration_order.indices.length() != n {
    return self.fields.iter()
  }
  let seen : FixedArray[Bool] = FixedArray::make(n, false)
  for i in self.iteration_order.indices {
    if i < 0 || i >= n || seen[i] {
      return self.fields.iter()
    }
    seen[i] = true
  }
  self.iteration_order.indices.iter().map(fn(i) { self.fields[i] })
}

///|
/// Apply only to a completed instance. Registration can reserve a label that
/// never materializes. It never manufactures a field or looks up its value.
fn StructValue::observe_as(
  self : StructValue,
  names : Array[(@syntax.IdentKind, String)],
) -> StructValue {
  let n = self.fields.length()
  if n < 2 || names.is_empty() {
    return self
  }
  let positions : Map[(Int32, String), Int32] = Map([])
  for i, f in self.fields {
    positions.set((ident_kind_rank(f.kind), f.name), i)
  }
  let taken : FixedArray[Bool] = FixedArray::make(n, false)
  let order : Array[Int32] = []
  let append = fn(i) {
    if !taken[i] {
      taken[i] = true
      order.push(i)
    }
  }
  for label in names {
    if positions.get((ident_kind_rank(label.0), label.1)) is Some(i) {
      append(i)
    }
  }
  if order.length() < n {
    for f in self.iteration_fields() {
      if positions.get((ident_kind_rank(f.kind), f.name)) is Some(i) {
        append(i)
      }
    }
  }
  {
    ..self,
    iteration_order: {
      indices: order,
      registration: self.iteration_order.registration,
    },
  }
}

///|
fn struct_iter_required_error(f : StructField, span : @syntax.Span) -> Value? {
  if f.kind == Regular && f.constraint == Required {
    Some(
      bottom_err(
        Incomplete,
        "missing required field \{f.name} in for comprehension",
        span~,
      ),
    )
  } else {
    None
  }
}

///|
/// A CUE list value: fixed prefix elements plus optional open tail element constraint.
#derive(Eq, Debug)
pub(all) struct ListValue {
  elems : Array[Value]
  tail : Value?
}

///|
/// One branch of a CUE disjunction, optionally marked as default (`*`).
#derive(Eq, Debug)
pub(all) struct Disjunct {
  value : Value
  is_default : Bool
}

///|
/// Canonical CUE disjunction value with branch list and default-elimination tracking.
#derive(Eq, Debug)
pub(all) struct DisjunctionValue {
  items : Array[Disjunct]
  default_eliminated : Bool
}

///|
/// Constructs a `DisjunctionValue` with `default_eliminated` defaulting to `false`.
pub fn DisjunctionValue::new(
  items : Array[Disjunct],
  default_eliminated~ : Bool = false,
) -> DisjunctionValue {
  { items, default_eliminated, }
}

///|
/// A deferred validator constraint attached to a `Value` (such as `matchN` or stdlib validators).
#derive(Eq, Debug)
pub(all) enum ValidatorConstraint {
  MatchN(Value, Array[Value])
  Builtin(String, String, Array[Value])
}

///|
/// Outcome of evaluating a stdlib builtin validator constraint against a value.
#derive(Eq, Debug)
pub(all) enum BuiltinValidationResult {
  Pass
  Fail(Array[CueError])
  Pending
  Unknown
}

///|
/// Outcome of scanning a `Value` subtree for embedded `ResourceLimit` errors.
#derive(Eq, Debug)
pub(all) enum ResourceScanResult {
  Found(CueError)
  Clean
  Exhausted
}

///|
/// Core CUE value lattice representation.
#derive(Eq, Debug)
pub(all) enum Value {
  Top
  Bottom(Array[CueError])
  Null
  BoolKind
  Bool(Bool)
  NumKind(NumBounds)
  Int(BigInt)
  Float(Decimal)
  StringKind(StringBounds, RegexConstraints)
  String(String)
  BytesKind(BytesBounds)
  Bytes(Bytes)
  Struct(StructValue)
  List(ListValue)
  Disjunction(DisjunctionValue)
  Constrained(Value, Array[ValidatorConstraint])
}

///|
/// Constructs a `Value::Float` directly from a normalized arbitrary-precision `Decimal`.
pub fn Value::decimal(d : Decimal) -> Value {
  Float(d)
}

///|
/// Constructs a validated finite `Value::Float` from a `Double`, rejecting
/// `NaN`/`±Inf` and normalizing `-0.0` to `0.0`.
pub fn Value::float(d : Double) -> Value {
  match Decimal::from_double(d) {
    Ok(dec) => Float(dec)
    Err(msg) => bottom_err(InvalidOp, msg)
  }
}

///|
/// Returns `true` if `self` is `Bottom`.
pub fn Value::is_bottom(self : Value) -> Bool {
  match self {
    Bottom(_) => true
    _ => false
  }
}

///|
/// Returns `true` if `self` is `Top`.
pub fn Value::is_top(self : Value) -> Bool {
  match self {
    Top => true
    _ => false
  }
}

///|
/// Returns the error list if `self` is `Bottom`, or an empty array otherwise.
pub fn Value::errors(self : Value) -> Array[CueError] {
  match self {
    Bottom(errs) => errs
    _ => []
  }
}

///|
/// Constructs a `Bottom` value containing a single `CueError`.
pub fn bottom_err(
  kind : CueErrorKind,
  message : String,
  span? : @syntax.Span,
) -> Value {
  Bottom([CueError::new(kind, message, span?)])
}

///|
fn error_kind_rank(kind : CueErrorKind) -> Int32 {
  match kind {
    SyntaxError => 0
    TypeConflict => 1
    ValueConflict => 2
    BoundsConflict => 3
    RegexConflict => 4
    FieldNotAllowed => 5
    MissingRequired => 6
    Incomplete => 7
    AmbiguousDefault => 8
    CycleError => 9
    UndefinedRef => 10
    InvalidOp => 11
    ResourceLimit => 12
    InvalidArg => 13
  }
}

///|
fn compare_string_array(a : Array[String], b : Array[String]) -> Int32 {
  let min_len = if a.length() <= b.length() { a.length() } else { b.length() }
  for i in 0..<min_len {
    let cmp = a[i].compare(b[i])
    if cmp != 0 {
      return cmp
    }
  }
  a.length().compare(b.length())
}

///|
fn compare_position(a : @syntax.Position, b : @syntax.Position) -> Int32 {
  let c1 = a.offset.compare(b.offset)
  if c1 != 0 {
    return c1
  }
  let c2 = a.line.compare(b.line)
  if c2 != 0 {
    return c2
  }
  a.column.compare(b.column)
}

///|
fn compare_opt_span(a : @syntax.Span?, b : @syntax.Span?) -> Int32 {
  match (a, b) {
    (None, None) => 0
    (None, Some(_)) => -1
    (Some(_), None) => 1
    (Some(sa), Some(sb)) => {
      let c = compare_position(sa.start, sb.start)
      if c != 0 {
        c
      } else {
        compare_position(sa.end, sb.end)
      }
    }
  }
}

///|
fn compare_cue_error(a : CueError, b : CueError) -> Int32 {
  let c_path = compare_string_array(a.path, b.path)
  if c_path != 0 {
    return c_path
  }
  let c_kind = error_kind_rank(a.kind).compare(error_kind_rank(b.kind))
  if c_kind != 0 {
    return c_kind
  }
  let c_msg = a.message.compare(b.message)
  if c_msg != 0 {
    return c_msg
  }
  compare_opt_span(a.span, b.span)
}

///|
/// Returns the first `ResourceLimit` diagnostic in `errs`, if any.
pub fn first_resource_limit_error(errs : Array[CueError]) -> CueError? {
  for err in errs {
    if err.kind == ResourceLimit {
      return Some(err)
    }
  }
  None
}

///|
/// Ensures a `Bottom` error list is never empty.
pub fn normalize_bottom_errors(errs : Array[CueError]) -> Array[CueError] {
  if errs.is_empty() {
    [CueError::new(ValueConflict, "bottom value")]
  } else {
    errs
  }
}

///|
/// Returns a canonically sorted, deduplicated copy of `errs` in O(n log n) time.
pub fn dedup_sorted_errors(errs : Array[CueError]) -> Array[CueError] {
  if errs.length() <= 1 {
    return errs.copy()
  }
  let sorted = errs.copy()
  sorted.sort_by(compare_cue_error)
  let out : Array[CueError] = [sorted[0]]
  for i in 1..<sorted.length() {
    if sorted[i] != sorted[i - 1] {
      out.push(sorted[i])
    }
  }
  out
}

///|
/// Merges two error lists, preserving canonical sorted unique order in O(n log n) time.
pub fn merge_errors(
  a : Array[CueError],
  b : Array[CueError],
) -> Array[CueError] {
  let combined : Array[CueError] = []
  for err in a {
    combined.push(err)
  }
  for err in b {
    combined.push(err)
  }
  if combined.length() <= 1 {
    return combined
  }
  combined.sort_by(compare_cue_error)
  let out : Array[CueError] = [combined[0]]
  for i in 1..<combined.length() {
    if combined[i] != combined[i - 1] {
      out.push(combined[i])
    }
  }
  out
}

///|
fn scan_resource_limit_stack(
  stack : Array[(Value, Int32)],
  max_visits : Int32,
  max_depth : Int32,
) -> ResourceScanResult {
  if max_visits <= 0 || max_depth <= 0 {
    return if stack.is_empty() { Clean } else { Exhausted }
  }
  let mut visits = 0
  while !stack.is_empty() {
    let (cur, depth) = stack.pop().unwrap()
    if depth >= max_depth || visits >= max_visits {
      return Exhausted
    }
    visits += 1
    let next_depth = depth + 1
    match cur {
      Bottom(errs) =>
        match first_resource_limit_error(errs) {
          Some(err) => return Found(err)
          None => ()
        }
      Struct(s) => {
        for i = s.closed_rules.length() - 1; i >= 0; i = i - 1 {
          let pats = s.closed_rules[i].patterns
          for j = pats.length() - 1; j >= 0; j = j - 1 {
            stack.push((pats[j], next_depth))
          }
        }
        for i = s.patterns.length() - 1; i >= 0; i = i - 1 {
          let p = s.patterns[i]
          stack.push((p.value_constraint, next_depth))
          stack.push((p.key_constraint, next_depth))
        }
        for i = s.fields.length() - 1; i >= 0; i = i - 1 {
          stack.push((s.fields[i].value, next_depth))
        }
      }
      List(l) => {
        match l.tail {
          Some(t) => stack.push((t, next_depth))
          None => ()
        }
        for i = l.elems.length() - 1; i >= 0; i = i - 1 {
          stack.push((l.elems[i], next_depth))
        }
      }
      Disjunction(d) =>
        for i = d.items.length() - 1; i >= 0; i = i - 1 {
          stack.push((d.items[i].value, next_depth))
        }
      Constrained(inner, cs) => {
        for i = cs.length() - 1; i >= 0; i = i - 1 {
          match cs[i] {
            MatchN(count_c, pats) => {
              for j = pats.length() - 1; j >= 0; j = j - 1 {
                stack.push((pats[j], next_depth))
              }
              stack.push((count_c, next_depth))
            }
            Builtin(_, _, args) =>
              for j = args.length() - 1; j >= 0; j = j - 1 {
                stack.push((args[j], next_depth))
              }
          }
        }
        stack.push((inner, next_depth))
      }
      _ => ()
    }
  }
  Clean
}

///|
/// Iteratively scans `val` for any embedded `ResourceLimit` diagnostic using an
/// explicit stack, stopping cleanly with `Exhausted` if `max_visits` or
/// `max_depth` is reached.
pub fn scan_resource_limit(
  val : Value,
  max_visits : Int32,
  max_depth : Int32,
) -> ResourceScanResult {
  scan_resource_limit_stack([(val, 0)], max_visits, max_depth)
}

///|
priv enum CollectFrame {
  Visit(Value)
  PushSeg(String)
  PopSeg
}

///|
fn is_def_incomplete_only(
  kind : @syntax.IdentKind,
  ferrs : Array[CueError],
) -> Bool {
  if (kind != Def && kind != HiddenDef) || ferrs.is_empty() {
    return false
  }
  for err in ferrs {
    if err.kind != Incomplete {
      return false
    }
  }
  true
}

///|
/// Iteratively collects all `Bottom` errors across structs, lists,
/// single-branch disjunctions, and constrained values with full dot-paths,
/// canonically sorted and deduplicated.
pub fn collect_errors(val : Value) -> Array[CueError] {
  let out : Array[CueError] = []
  let path : Array[String] = []
  let stack : Array[CollectFrame] = [Visit(val)]
  while !stack.is_empty() {
    match stack.pop().unwrap() {
      PushSeg(seg) => path.push(seg)
      PopSeg => {
        let _ = path.pop()
      }
      Visit(cur) =>
        match cur {
          Bottom(errs) =>
            for err in normalize_bottom_errors(errs) {
              if path.is_empty() {
                out.push(err)
              } else {
                let full_path = path.copy()
                for seg in err.path {
                  full_path.push(seg)
                }
                out.push({ ..err, path: full_path, })
              }
            }
          Struct(s) =>
            for i = s.fields.length() - 1; i >= 0; i = i - 1 {
              let f = s.fields[i]
              if f.constraint == Optional {
                continue
              }
              match f.value {
                Bottom(ferrs) if is_def_incomplete_only(f.kind, ferrs) =>
                  continue
                _ => ()
              }
              stack.push(PopSeg)
              stack.push(Visit(f.value))
              stack.push(PushSeg(f.name))
            }
          List(l) =>
            for i = l.elems.length() - 1; i >= 0; i = i - 1 {
              stack.push(PopSeg)
              stack.push(Visit(l.elems[i]))
              stack.push(PushSeg(i.to_string()))
            }
          Disjunction(d) =>
            if d.items.length() == 1 {
              stack.push(Visit(d.items[0].value))
            }
          Constrained(inner, _) => stack.push(Visit(inner))
          _ => ()
        }
    }
  }
  dedup_sorted_errors(out)
}

///|
fn ident_kind_rank(kind : @syntax.IdentKind) -> Int32 {
  match kind {
    Regular => 0
    Def => 1
    Hidden => 2
    HiddenDef => 3
  }
}

///|
fn write_error_key(e : CueError, buf : StringBuilder) -> Unit {
  buf.write_char('(')
  buf.write_string(error_kind_rank(e.kind).to_string())
  buf.write_char(':')
  buf.write_char('[')
  for i, seg in e.path {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(format_cue_string_lit(seg))
  }
  buf.write_string("]:")
  buf.write_string(format_cue_string_lit(e.message))
  match e.span {
    Some(sp) =>
      buf.write_string(
        ":\{sp.start.offset},\{sp.start.line},\{sp.start.column}-\{sp.end.offset},\{sp.end.line},\{sp.end.column}",
      )
    None => ()
  }
  buf.write_char(')')
}

///|
fn write_value_key(val : Value, buf : StringBuilder) -> Unit {
  match val {
    Top => buf.write_string("0:_")
    Bottom(errs) => {
      buf.write_string("1:[")
      for i, e in errs {
        if i > 0 {
          buf.write_char(',')
        }
        write_error_key(e, buf)
      }
      buf.write_char(']')
    }
    Null => buf.write_string("2:null")
    BoolKind => buf.write_string("3:bool")
    Bool(b) => buf.write_string(if b { "4:true" } else { "4:false" })
    NumKind(nb) => {
      buf.write_string("5:")
      buf.write_string(nb.format())
    }
    Int(n) => {
      buf.write_string("6:")
      buf.write_string(n.to_string())
    }
    Float(d) => {
      buf.write_string("7:")
      buf.write_string(NumValue::Float(d).format())
    }
    StringKind(sb, rc) => {
      buf.write_string("8:")
      buf.write_string(sb.format())
      buf.write_char('|')
      buf.write_string(rc.format())
    }
    String(s) => {
      buf.write_string("9:")
      buf.write_string(format_cue_string_lit(s))
    }
    BytesKind(bb) => {
      buf.write_string("A:")
      buf.write_string(bb.format())
    }
    Bytes(bs) => {
      buf.write_string("B:")
      buf.write_string(format_cue_bytes_lit(bs))
    }
    Struct(s) => {
      buf.write_string("C:{")
      for i, f in s.fields {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(ident_kind_rank(f.kind).to_string())
        buf.write_char(':')
        buf.write_string(format_cue_string_lit(f.name))
        buf.write_char(':')
        buf.write_string(
          match f.constraint {
            Normal => "n"
            Optional => "o"
            Required => "r"
          },
        )
        buf.write_char('=')
        write_value_key(f.value, buf)
      }
      buf.write_string(";p=[")
      for i, p in s.patterns {
        if i > 0 {
          buf.write_char(',')
        }
        write_pattern_key(p, buf)
      }
      buf.write_string("];c=[")
      for i, r in s.closed_rules {
        if i > 0 {
          buf.write_char(',')
        }
        write_allowed_set_key(r, buf)
      }
      buf.write_string("];e=")
      buf.write_string(if s.allow_ellipsis { "1" } else { "0" })
      if !s.deferred_ids.is_empty() {
        buf.write_string(";d=[")
        for i, id in s.deferred_ids {
          if i > 0 {
            buf.write_char(',')
          }
          buf.write_string(id.to_string())
        }
        buf.write_char(']')
      }
      buf.write_char('}')
    }
    List(l) => {
      buf.write_string("D:[")
      for i, e in l.elems {
        if i > 0 {
          buf.write_char(',')
        }
        write_value_key(e, buf)
      }
      match l.tail {
        Some(t) => {
          buf.write_string(";...")
          write_value_key(t, buf)
        }
        None => ()
      }
      buf.write_char(']')
    }
    Disjunction(d) => {
      buf.write_string(if d.default_eliminated { "E:1:(" } else { "E:0:(" })
      for i, item in d.items {
        if i > 0 {
          buf.write_char('|')
        }
        if item.is_default {
          buf.write_char('*')
        }
        write_value_key(item.value, buf)
      }
      buf.write_char(')')
    }
    Constrained(inner, cs) => {
      buf.write_string("F:(")
      write_value_key(inner, buf)
      buf.write_string(";v=[")
      for i, c in cs {
        if i > 0 {
          buf.write_char(',')
        }
        write_validator_constraint_key(c, buf)
      }
      buf.write_string("])")
    }
  }
}

///|
fn write_value_key_checked(
  val : Value,
  buf : StringBuilder,
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Unit, CueError] = match val {
    Top => {
      buf.write_string("0:_")
      Ok(())
    }
    Bottom(errs) => {
      buf.write_string("1:[")
      for i, e in errs {
        if i > 0 {
          buf.write_char(',')
        }
        write_error_key(e, buf)
      }
      buf.write_char(']')
      Ok(())
    }
    Null => {
      buf.write_string("2:null")
      Ok(())
    }
    BoolKind => {
      buf.write_string("3:bool")
      Ok(())
    }
    Bool(b) => {
      buf.write_string(if b { "4:true" } else { "4:false" })
      Ok(())
    }
    NumKind(nb) => {
      buf.write_string("5:")
      buf.write_string(nb.format())
      Ok(())
    }
    Int(n) => {
      buf.write_string("6:")
      buf.write_string(n.to_string())
      Ok(())
    }
    Float(d) => {
      buf.write_string("7:")
      buf.write_string(NumValue::Float(d).format())
      Ok(())
    }
    StringKind(sb, rc) => {
      buf.write_string("8:")
      buf.write_string(sb.format())
      buf.write_char('|')
      buf.write_string(rc.format())
      Ok(())
    }
    String(s) => {
      buf.write_string("9:")
      buf.write_string(format_cue_string_lit(s))
      Ok(())
    }
    BytesKind(bb) => {
      buf.write_string("A:")
      buf.write_string(bb.format())
      Ok(())
    }
    Bytes(bs) => {
      buf.write_string("B:")
      buf.write_string(format_cue_bytes_lit(bs))
      Ok(())
    }
    Struct(s) => {
      buf.write_string("C:{")
      let mut err_opt : CueError? = None
      for i, f in s.fields {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(ident_kind_rank(f.kind).to_string())
        buf.write_char(':')
        buf.write_string(format_cue_string_lit(f.name))
        buf.write_char(':')
        buf.write_string(
          match f.constraint {
            Normal => "n"
            Optional => "o"
            Required => "r"
          },
        )
        buf.write_char('=')
        match write_value_key_checked(f.value, buf, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(_) => ()
        }
      }
      if err_opt is None {
        buf.write_string(";p=[")
        for i, p in s.patterns {
          if i > 0 {
            buf.write_char(',')
          }
          match write_pattern_key_checked(p, buf, budget) {
            Err(e) => {
              err_opt = Some(e)
              break
            }
            Ok(_) => ()
          }
        }
      }
      if err_opt is None {
        buf.write_string("];c=[")
        for i, r in s.closed_rules {
          if i > 0 {
            buf.write_char(',')
          }
          match write_allowed_set_key_checked(r, buf, budget) {
            Err(e) => {
              err_opt = Some(e)
              break
            }
            Ok(_) => ()
          }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_string("];e=")
          buf.write_string(if s.allow_ellipsis { "1" } else { "0" })
          if !s.deferred_ids.is_empty() {
            buf.write_string(";d=[")
            for i, id in s.deferred_ids {
              match budget.consume_step() {
                Err(e) => {
                  err_opt = Some(CueError::new(ResourceLimit, e.message()))
                  break
                }
                Ok(_) => ()
              }
              if i > 0 {
                buf.write_char(',')
              }
              buf.write_string(id.to_string())
            }
            buf.write_char(']')
          }
          match err_opt {
            Some(e) => Err(e)
            None => {
              buf.write_char('}')
              Ok(())
            }
          }
        }
      }
    }
    List(l) => {
      buf.write_string("D:[")
      let mut err_opt : CueError? = None
      for i, e in l.elems {
        if i > 0 {
          buf.write_char(',')
        }
        match write_value_key_checked(e, buf, budget) {
          Err(err) => {
            err_opt = Some(err)
            break
          }
          Ok(_) => ()
        }
      }
      if err_opt is None {
        match l.tail {
          Some(t) => {
            buf.write_string(";...")
            match write_value_key_checked(t, buf, budget) {
              Err(err) => err_opt = Some(err)
              Ok(_) => ()
            }
          }
          None => ()
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_char(']')
          Ok(())
        }
      }
    }
    Disjunction(d) => {
      buf.write_string(if d.default_eliminated { "E:1:(" } else { "E:0:(" })
      let mut err_opt : CueError? = None
      for i, item in d.items {
        if i > 0 {
          buf.write_char('|')
        }
        if item.is_default {
          buf.write_char('*')
        }
        match write_value_key_checked(item.value, buf, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(_) => ()
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_char(')')
          Ok(())
        }
      }
    }
    Constrained(inner, cs) => {
      buf.write_string("F:(")
      let mut err_opt : CueError? = match
        write_value_key_checked(inner, buf, budget) {
        Err(e) => Some(e)
        Ok(_) => None
      }
      if err_opt is None {
        buf.write_string(";v=[")
        for i, c in cs {
          if i > 0 {
            buf.write_char(',')
          }
          match write_validator_constraint_key_checked(c, buf, budget) {
            Err(e) => {
              err_opt = Some(e)
              break
            }
            Ok(_) => ()
          }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_string("])")
          Ok(())
        }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn write_validator_constraint_key(
  c : ValidatorConstraint,
  buf : StringBuilder,
) -> Unit {
  match c {
    MatchN(count_c, pats) => {
      buf.write_string("M(")
      write_value_key(count_c, buf)
      buf.write_string(";[")
      for i, pat in pats {
        if i > 0 {
          buf.write_char(',')
        }
        write_value_key(pat, buf)
      }
      buf.write_string("])")
    }
    Builtin(pkg, name, args) => {
      buf.write_string("B:")
      buf.write_string(format_cue_string_lit(pkg))
      buf.write_char(':')
      buf.write_string(format_cue_string_lit(name))
      buf.write_string(":[")
      for i, arg in args {
        if i > 0 {
          buf.write_char(',')
        }
        write_value_key(arg, buf)
      }
      buf.write_char(']')
    }
  }
}

///|
fn write_validator_constraint_key_checked(
  c : ValidatorConstraint,
  buf : StringBuilder,
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Unit, CueError] = match c {
    MatchN(count_c, pats) => {
      buf.write_string("M(")
      let mut err_opt : CueError? = match
        write_value_key_checked(count_c, buf, budget) {
        Err(e) => Some(e)
        Ok(_) => None
      }
      if err_opt is None {
        buf.write_string(";[")
        for i, pat in pats {
          if i > 0 {
            buf.write_char(',')
          }
          match write_value_key_checked(pat, buf, budget) {
            Err(e) => {
              err_opt = Some(e)
              break
            }
            Ok(_) => ()
          }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_string("])")
          Ok(())
        }
      }
    }
    Builtin(pkg, name, args) => {
      buf.write_string("B:")
      buf.write_string(format_cue_string_lit(pkg))
      buf.write_char(':')
      buf.write_string(format_cue_string_lit(name))
      buf.write_string(":[")
      let mut err_opt : CueError? = None
      for i, arg in args {
        if i > 0 {
          buf.write_char(',')
        }
        match write_value_key_checked(arg, buf, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(_) => ()
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => {
          buf.write_char(']')
          Ok(())
        }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn validator_constraint_sort_key_checked(
  c : ValidatorConstraint,
  budget : EvalBudget,
) -> Result[String, CueError] {
  let buf = StringBuilder()
  match write_validator_constraint_key_checked(c, buf, budget) {
    Err(e) => Err(e)
    Ok(_) => Ok(buf.to_string())
  }
}

///|
fn write_pattern_key_checked(
  p : PatternConstraint,
  buf : StringBuilder,
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match write_value_key_checked(p.key_constraint, buf, budget) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  buf.write_string("=>")
  match write_value_key_checked(p.value_constraint, buf, budget) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  match p.alias_name {
    Some(a) => {
      buf.write_char('@')
      buf.write_string(format_cue_string_lit(a))
    }
    None => ()
  }
  Ok(())
}

///|
fn write_allowed_set_key_checked(
  r : AllowedSet,
  buf : StringBuilder,
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  buf.write_string(if r.allow_all { "1:" } else { "0:" })
  for i, f in r.fields {
    match budget.consume_step() {
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(format_cue_string_lit(f))
  }
  buf.write_char('|')
  for i, p in r.patterns {
    match budget.consume_step() {
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if i > 0 {
      buf.write_char(',')
    }
    match write_value_key_checked(p, buf, budget) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn value_sort_key_checked(
  val : Value,
  budget : EvalBudget,
) -> Result[String, CueError] {
  let buf = StringBuilder()
  match write_value_key_checked(val, buf, budget) {
    Err(e) => Err(e)
    Ok(_) => Ok(buf.to_string())
  }
}

///|
fn write_pattern_key(p : PatternConstraint, buf : StringBuilder) -> Unit {
  write_value_key(p.key_constraint, buf)
  buf.write_string("=>")
  write_value_key(p.value_constraint, buf)
  match p.alias_name {
    Some(a) => {
      buf.write_char('@')
      buf.write_string(format_cue_string_lit(a))
    }
    None => ()
  }
}

///|
fn write_allowed_set_key(r : AllowedSet, buf : StringBuilder) -> Unit {
  buf.write_string(if r.allow_all { "1:" } else { "0:" })
  for i, f in r.fields {
    if i > 0 {
      buf.write_char(',')
    }
    buf.write_string(format_cue_string_lit(f))
  }
  buf.write_char('|')
  for i, p in r.patterns {
    if i > 0 {
      buf.write_char(',')
    }
    write_value_key(p, buf)
  }
}

///|
fn value_sort_key(val : Value) -> String {
  let buf = StringBuilder()
  write_value_key(val, buf)
  buf.to_string()
}

///|
fn pattern_sort_key(p : PatternConstraint) -> String {
  let buf = StringBuilder()
  write_pattern_key(p, buf)
  buf.to_string()
}

///|
fn allowed_set_sort_key(r : AllowedSet) -> String {
  let buf = StringBuilder()
  write_allowed_set_key(r, buf)
  buf.to_string()
}

///|
fn normalize_allowed_set(set : AllowedSet) -> AllowedSet {
  let sorted_fields = set.fields.copy()
  sorted_fields.sort()
  let fields : Array[String] = []
  for f in sorted_fields {
    if fields.is_empty() || fields[fields.length() - 1] != f {
      fields.push(f)
    }
  }
  let sorted_pats = set.patterns.copy()
  sorted_pats.sort_by(fn(a, b) { value_sort_key(a).compare(value_sort_key(b)) })
  let patterns : Array[Value] = []
  for p in sorted_pats {
    if !patterns.contains(p) {
      patterns.push(p)
    }
  }
  { fields, patterns, allow_all: set.allow_all, }
}

///|
/// Constructs a canonically normalized `StructValue`.
pub fn StructValue::normalized(
  fields : Array[StructField],
  patterns : Array[PatternConstraint],
  closed_rules : Array[AllowedSet],
  allow_ellipsis : Bool,
  deferred_ids~ : Array[Int32] = [],
) -> StructValue {
  let norm_fields = fields.copy()
  norm_fields.sort_by(fn(a, b) {
    let r = ident_kind_rank(a.kind).compare(ident_kind_rank(b.kind))
    if r != 0 {
      r
    } else {
      a.name.compare(b.name)
    }
  })
  // Preserve input contributions separately; keep stable canonical layout.
  // Use full label identity (kind bits + unmodified label) rather than names
  // alone. Separate occurrences keep the result a permutation even for
  // callers constructing raw values with a repeated label.
  let next : Map[(Int32, String), Int32] = Map([])
  for i, f in norm_fields {
    let key = (ident_kind_rank(f.kind), f.name)
    if !next.contains(key) {
      next[key] = i
    }
  }
  let iteration_order : Array[Int32] = []
  for f in fields {
    let key = (ident_kind_rank(f.kind), f.name)
    let i = next[key]
    iteration_order.push(i)
    next[key] = i + 1
  }
  let sorted_pats = patterns.copy()
  sorted_pats.sort_by(fn(a, b) {
    pattern_sort_key(a).compare(pattern_sort_key(b))
  })
  let norm_pats : Array[PatternConstraint] = []
  for p in sorted_pats {
    if !norm_pats.contains(p) {
      norm_pats.push(p)
    }
  }
  let raw_rules : Array[AllowedSet] = []
  for rule in closed_rules {
    if !rule.allow_all {
      raw_rules.push(normalize_allowed_set(rule))
    }
  }
  raw_rules.sort_by(fn(a, b) {
    allowed_set_sort_key(a).compare(allowed_set_sort_key(b))
  })
  let norm_rules : Array[AllowedSet] = []
  for rule in raw_rules {
    if !norm_rules.contains(rule) {
      norm_rules.push(rule)
    }
  }
  let norm_deferred : Array[Int32] = []
  if !deferred_ids.is_empty() {
    let sorted_ids = deferred_ids.copy()
    sorted_ids.sort()
    for id in sorted_ids {
      if norm_deferred.is_empty() ||
        norm_deferred[norm_deferred.length() - 1] != id {
        norm_deferred.push(id)
      }
    }
  }
  {
    fields: norm_fields,
    iteration_order: { indices: iteration_order, registration: None, },
    patterns: norm_pats,
    closed_rules: norm_rules,
    allow_ellipsis,
    deferred_ids: norm_deferred,
  }
}

///|
/// Builds an `AllowedSet` representing the fields and pattern constraints declared on `self`.
pub fn StructValue::allowed_set_from_literal(self : StructValue) -> AllowedSet {
  let fields : Array[String] = []
  for f in self.fields {
    if f.kind == Regular {
      fields.push(f.name)
    }
  }
  let patterns : Array[Value] = []
  for p in self.patterns {
    patterns.push(p.key_constraint)
  }
  normalize_allowed_set({ fields, patterns, allow_all: self.allow_ellipsis, })
}

///|
/// Recursively closes structs inside `val`, honoring `budget` nesting limits.
pub fn close_value(val : Value, budget : EvalBudget) -> Value {
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res = match val {
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.iteration_fields() {
        let closed_v = match f.kind {
          Regular => close_value(f.value, budget)
          Def | Hidden | HiddenDef => f.value
        }
        match closed_v {
          Bottom(errs) if has_resource_limit_error(errs) => {
            budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_fields.push({ ..f, value: closed_v, })
      }
      let new_patterns : Array[PatternConstraint] = []
      for p in s.patterns {
        let closed_vc = close_value(p.value_constraint, budget)
        match closed_vc {
          Bottom(errs) if has_resource_limit_error(errs) => {
            budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_patterns.push({ ..p, value_constraint: closed_vc, })
      }
      let rules = s.closed_rules.copy()
      if !s.allow_ellipsis {
        rules.push(s.allowed_set_from_literal())
      }
      let dedup_pats = match
        dedup_patterns_preserving_deferred(new_patterns, budget) {
        Ok(ps) => ps
        Err(rl) => {
          budget.leave_depth()
          return Bottom([rl])
        }
      }
      Struct(
        StructValue::normalized(
          new_fields,
          dedup_pats,
          rules,
          s.allow_ellipsis,
          deferred_ids=s.deferred_ids,
        ).inherit_registration(s),
      )
    }
    List(l) => {
      let new_elems : Array[Value] = []
      for elem in l.elems {
        let closed_e = close_value(elem, budget)
        match closed_e {
          Bottom(errs) if has_resource_limit_error(errs) => {
            budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_elems.push(closed_e)
      }
      let new_tail = match l.tail {
        Some(t) => {
          let closed_t = close_value(t, budget)
          match closed_t {
            Bottom(errs) if has_resource_limit_error(errs) => {
              budget.leave_depth()
              return Bottom(errs)
            }
            _ => Some(closed_t)
          }
        }
        None => None
      }
      List({ elems: new_elems, tail: new_tail, })
    }
    Disjunction(d) => {
      let new_items : Array[Disjunct] = []
      for item in d.items {
        new_items.push({ ..item, value: close_value(item.value, budget), })
      }
      make_disjunction_with_flag(
        new_items,
        d.default_eliminated || has_any_default(d.items),
        budget,
      )
    }
    Constrained(inner, cs) => {
      let closed_inner = close_value(inner, budget)
      match closed_inner {
        Bottom(errs) if has_resource_limit_error(errs) => {
          budget.leave_depth()
          return Bottom(errs)
        }
        _ => make_constrained(closed_inner, cs, budget)
      }
    }
    _ => val
  }
  budget.leave_depth()
  res
}

///|
/// Scans an array of `ValidatorConstraint` for any embedded `ResourceLimit`
/// diagnostic using a single shared iterative stack and `max_visits` budget.
pub fn scan_constraints_resource_limit(
  constraints : Array[ValidatorConstraint],
  max_visits : Int32,
  max_depth : Int32,
) -> ResourceScanResult {
  let stack : Array[(Value, Int32)] = []
  for i = constraints.length() - 1; i >= 0; i = i - 1 {
    match constraints[i] {
      MatchN(count_c, pats) => {
        for j = pats.length() - 1; j >= 0; j = j - 1 {
          stack.push((pats[j], 0))
        }
        stack.push((count_c, 0))
      }
      Builtin(_, _, args) =>
        for j = args.length() - 1; j >= 0; j = j - 1 {
          stack.push((args[j], 0))
        }
    }
  }
  scan_resource_limit_stack(stack, max_visits, max_depth)
}

///|
/// Attaches validator `constraints` (such as `matchN`) onto `base` in canonical form.
///
/// Flattens nested `Constrained` wrappers, distributes across `Disjunction`
/// branches (preserving `is_default` and `default_eliminated`), narrows `matchN`
/// counts to the `int` domain, and canonically sorts & deduplicates constraints.
/// Does NOT evaluate or strip constraints early, preserving `&` associativity.
pub fn make_constrained(
  base : Value,
  constraints : Array[ValidatorConstraint],
  budget : EvalBudget,
) -> Value {
  if constraints.is_empty() {
    return base
  }
  match budget.consume_step() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res : Value = match base {
    Bottom(errs) => Bottom(normalize_bottom_errors(errs))
    Constrained(inner, existing) => {
      let combined : Array[ValidatorConstraint] = []
      for c in existing {
        combined.push(c)
      }
      for c in constraints {
        combined.push(c)
      }
      make_constrained(inner, combined, budget)
    }
    Disjunction(d) => {
      let new_items : Array[Disjunct] = []
      let mut limit_opt : CueError? = None
      for item in d.items {
        let cv = make_constrained(item.value, constraints, budget)
        match cv {
          Bottom(errs) =>
            match first_resource_limit_error(errs) {
              Some(rl) => {
                limit_opt = Some(rl)
                break
              }
              None => ()
            }
          _ => ()
        }
        new_items.push({ value: cv, is_default: item.is_default, })
      }
      match limit_opt {
        Some(rl) => Bottom([rl])
        None =>
          make_disjunction_with_flag(
            new_items,
            d.default_eliminated || has_any_default(d.items),
            budget,
          )
      }
    }
    _ => {
      let int_domain : Value = NumKind(NumBounds::of_kind(Int))
      let keyed : Array[(String, ValidatorConstraint)] = []
      let seen : Map[String, Int32] = Map([])
      let mut limit_opt : CueError? = None
      for c in constraints {
        let norm_c = match c {
          MatchN(count_c, pats) => {
            let narrowed = unify(count_c, int_domain, budget)
            match narrowed {
              Bottom(errs) =>
                match first_resource_limit_error(errs) {
                  Some(rl) => {
                    limit_opt = Some(rl)
                    break
                  }
                  None => ()
                }
              _ => ()
            }
            ValidatorConstraint::MatchN(narrowed, pats)
          }
          Builtin(pkg, name, args) => {
            let scan_depth = resource_scan_depth(budget)
            for arg in args {
              match
                check_resource_scan(
                  scan_resource_limit(arg, RESOURCE_SCAN_MAX_VISITS, scan_depth),
                  "resource limit scan exhausted while inspecting validator argument",
                ) {
                Some(rl) => {
                  limit_opt = Some(rl)
                  break
                }
                None => ()
              }
            }
            if limit_opt is Some(_) {
              break
            }
            ValidatorConstraint::Builtin(pkg, name, args)
          }
        }
        match validator_constraint_sort_key_checked(norm_c, budget) {
          Err(rl) => {
            limit_opt = Some(rl)
            break
          }
          Ok(key) =>
            match seen.get(key) {
              Some(idx) => {
                let (ek, existing_c) = keyed[idx]
                match
                  merge_deferred_validator_constraint_pair(
                    existing_c, norm_c, budget,
                  ) {
                  Ok(merged_c) => keyed[idx] = (ek, merged_c)
                  Err(rl) => {
                    limit_opt = Some(rl)
                    break
                  }
                }
              }
              None => {
                seen.set(key, keyed.length())
                keyed.push((key, norm_c))
              }
            }
        }
      }
      match limit_opt {
        Some(rl) => Bottom([rl])
        None => {
          keyed.sort_by(fn(a, b) { a.0.compare(b.0) })
          let sorted_cs : Array[ValidatorConstraint] = []
          for pair in keyed {
            sorted_cs.push(pair.1)
          }
          Constrained(base, sorted_cs)
        }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn is_deeply_concrete_impl(
  val : Value,
  allow_constrained : Bool,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Bool, CueError] = match val {
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => Ok(true)
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(false)
      }
    Constrained(inner, _) =>
      if allow_constrained {
        is_deeply_concrete_impl(inner, true, budget)
      } else {
        Ok(false)
      }
    Top
    | BoolKind
    | NumKind(_)
    | StringKind(_, _)
    | BytesKind(_)
    | Disjunction(_) => Ok(false)
    Struct(s) => {
      let mut out : Result[Bool, CueError] = Ok(true)
      for f in s.fields {
        if f.kind != Regular {
          continue
        }
        match f.constraint {
          Optional => continue
          Required => {
            out = Ok(false)
            break
          }
          Normal =>
            match is_deeply_concrete_impl(f.value, allow_constrained, budget) {
              Err(e) => {
                out = Err(e)
                break
              }
              Ok(false) => {
                out = Ok(false)
                break
              }
              Ok(true) => ()
            }
        }
      }
      out
    }
    List(l) => {
      let mut out : Result[Bool, CueError] = Ok(true)
      for elem in l.elems {
        match is_deeply_concrete_impl(elem, allow_constrained, budget) {
          Err(e) => {
            out = Err(e)
            break
          }
          Ok(false) => {
            out = Ok(false)
            break
          }
          Ok(true) => ()
        }
      }
      out
    }
  }
  budget.leave_depth()
  res
}

///|
/// Returns `Ok(true)` iff `val` is deeply concrete: finite concrete scalars,
/// structs with all `Regular && Normal` fields deeply concrete and zero
/// `Required` fields, and lists with all prefix elements deeply concrete.
/// Returns `Ok(false)` for `Top`, kinds, `Disjunction`, `Constrained`, and
/// non-limit `Bottom`; propagates `ResourceLimit` as `Err`.
pub fn is_deeply_concrete(
  val : Value,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  is_deeply_concrete_impl(val, false, budget)
}

///|
fn is_resolved_deeply_concrete(
  val : Value,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  is_deeply_concrete_impl(val, true, budget)
}

///|
fn find_regular_normal_field(
  fields : Array[StructField],
  name : String,
) -> StructField? {
  for f in fields {
    if f.kind == Regular && f.constraint == Normal && f.name == name {
      return Some(f)
    }
  }
  None
}

///|
fn is_match_conflict_kind(kind : CueErrorKind) -> Bool {
  match kind {
    ValueConflict
    | TypeConflict
    | BoundsConflict
    | RegexConflict
    | FieldNotAllowed
    | MissingRequired
    | Incomplete
    | AmbiguousDefault => true
    SyntaxError
    | CycleError
    | UndefinedRef
    | InvalidOp
    | ResourceLimit
    | InvalidArg => false
  }
}

///|
fn extract_match_fatal_errors(errs : Array[CueError]) -> Array[CueError]? {
  match first_resource_limit_error(errs) {
    Some(rl) => return Some([rl])
    None => ()
  }
  let fatal : Array[CueError] = []
  for err in errs {
    if !is_match_conflict_kind(err.kind) {
      fatal.push(err)
    }
  }
  if fatal.is_empty() {
    None
  } else {
    Some(dedup_sorted_errors(fatal))
  }
}

///|
fn check_match_result_impl(
  candidate : Value,
  unified : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
) -> Result[Bool, Array[CueError]] {
  match budget.consume_step() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let cand = match candidate {
    Constrained(inner, _) => inner
    _ => candidate
  }
  let res : Result[Bool, Array[CueError]] = match unified {
    Bottom(errs) =>
      match extract_match_fatal_errors(errs) {
        Some(fatal) => Err(fatal)
        None => Ok(false)
      }
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => Ok(true)
    Top | BoolKind | NumKind(_) | StringKind(_, _) | BytesKind(_) => Ok(false)
    Disjunction(d) =>
      if d.items.length() == 1 {
        check_match_result_impl(
          cand,
          d.items[0].value,
          budget,
          validator?,
          unify_fn?,
        )
      } else {
        Ok(false)
      }
    Constrained(inner, cs) =>
      match
        check_match_result_impl(cand, inner, budget, validator?, unify_fn?) {
        Err(errs) => Err(errs)
        Ok(false) => Ok(false)
        Ok(true) =>
          match
            validate_matchn_value_impl(inner, cs, budget, validator?, unify_fn?) {
            Ok(_) => Ok(true)
            Err(errs) =>
              match extract_match_fatal_errors(errs) {
                Some(fatal) => Err(fatal)
                None => Ok(false)
              }
          }
      }
    Struct(us) =>
      match cand {
        Struct(cs) => {
          let mut out : Result[Bool, Array[CueError]] = Ok(true)
          for uf in us.fields {
            if uf.kind != Regular {
              continue
            }
            match uf.constraint {
              Optional => continue
              Required => {
                out = Ok(false)
                break
              }
              Normal =>
                match find_regular_normal_field(cs.fields, uf.name) {
                  None => {
                    out = Ok(false)
                    break
                  }
                  Some(cf) =>
                    match
                      check_match_result_impl(
                        cf.value,
                        uf.value,
                        budget,
                        validator?,
                        unify_fn?,
                      ) {
                      Err(errs) => {
                        out = Err(errs)
                        break
                      }
                      Ok(false) => {
                        out = Ok(false)
                        break
                      }
                      Ok(true) => ()
                    }
                }
            }
          }
          out
        }
        _ => Ok(false)
      }
    List(ul) =>
      match cand {
        List(cl) =>
          if ul.elems.length() != cl.elems.length() {
            Ok(false)
          } else {
            let mut out : Result[Bool, Array[CueError]] = Ok(true)
            for i in 0..<ul.elems.length() {
              match
                check_match_result_impl(
                  cl.elems[i],
                  ul.elems[i],
                  budget,
                  validator?,
                  unify_fn?,
                ) {
                Err(errs) => {
                  out = Err(errs)
                  break
                }
                Ok(false) => {
                  out = Ok(false)
                  break
                }
                Ok(true) => ()
              }
            }
            out
          }
        _ => Ok(false)
      }
  }
  budget.leave_depth()
  res
}

///|
fn pattern_matches_concrete_impl(
  candidate : Value,
  pat : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
) -> Result[Bool, Array[CueError]] {
  let u = match unify_fn {
    Some(uf) => uf(candidate, pat)
    None => unify(candidate, pat, budget, validator?)
  }
  match u {
    Bottom(errs) =>
      match extract_match_fatal_errors(errs) {
        Some(fatal) => return Err(fatal)
        None => return Ok(false)
      }
    _ => ()
  }
  let u_res = match resolve_default_rec(u, budget, validator?, unify_fn?) {
    Fatal(fatal) => return Err(fatal)
    Resolved(v) => v
  }
  match u_res {
    Bottom(errs) =>
      match extract_match_fatal_errors(errs) {
        Some(fatal) => return Err(fatal)
        None => return Ok(false)
      }
    _ => ()
  }
  check_match_result_impl(candidate, u_res, budget, validator?, unify_fn?)
}

///|
fn format_count_constraint(v : Value) -> String {
  match v {
    Int(n) => n.to_string()
    NumKind(nb) => nb.format()
    Disjunction(d) => {
      let buf = StringBuilder()
      for i, item in d.items {
        if i > 0 {
          buf.write_string(" | ")
        }
        buf.write_string(format_count_constraint(item.value))
      }
      buf.to_string()
    }
    _ => value_kind_name(v)
  }
}

///|
priv enum EvalListConcreteResult {
  ListConcrete(Value)
  ListIncompleteVal
  ListConcreteBottom(Array[CueError])
}

///|
fn eval_list_all_incomplete(errs : Array[CueError]) -> Bool {
  if errs.is_empty() {
    return false
  }
  for e in errs {
    if e.kind != Incomplete {
      return false
    }
  }
  true
}

///|
fn eval_list_unwrap_constrained(val : Value) -> Value {
  let mut cur = val
  while true {
    match cur {
      Constrained(inner, _) => cur = inner
      _ => return cur
    }
  }
  cur
}

///|
fn eval_list_prepare_concrete(
  raw : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
) -> EvalListConcreteResult {
  match budget.consume_step() {
    Err(e) =>
      return ListConcreteBottom([CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) =>
      return ListConcreteBottom([CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let v = resolve_default_impl(raw, budget, validator?, unify_fn?)
  let res : EvalListConcreteResult = match v {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => ListConcreteBottom([rl])
        None =>
          if eval_list_all_incomplete(errs) {
            ListIncompleteVal
          } else {
            ListConcreteBottom(errs)
          }
      }
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => ListConcrete(v)
    Top
    | BoolKind
    | NumKind(_)
    | StringKind(_, _)
    | BytesKind(_)
    | Disjunction(_) => ListIncompleteVal
    Constrained(inner, cs) =>
      match eval_list_prepare_concrete(inner, budget, validator?, unify_fn?) {
        ListConcreteBottom(errs) => ListConcreteBottom(errs)
        ListConcrete(ci) =>
          match
            validate_matchn_value_impl(ci, cs, budget, validator?, unify_fn?) {
            Ok(validated) => ListConcrete(validated)
            Err(errs) =>
              match first_resource_limit_error(errs) {
                Some(rl) => ListConcreteBottom([rl])
                None =>
                  if eval_list_all_incomplete(errs) {
                    ListIncompleteVal
                  } else {
                    ListConcreteBottom(errs)
                  }
              }
          }
        ListIncompleteVal =>
          match validate_determined_constraints_impl(v, budget, validator?) {
            Bottom(errs) =>
              match first_resource_limit_error(errs) {
                Some(rl) => ListConcreteBottom([rl])
                None =>
                  if eval_list_all_incomplete(errs) {
                    ListIncompleteVal
                  } else {
                    ListConcreteBottom(errs)
                  }
              }
            _ => ListIncompleteVal
          }
      }
    List(l) => {
      let elems : Array[Value] = []
      let mut saw_incomplete = l.tail is Some(_)
      let mut err_opt : Array[CueError]? = None
      for elem in l.elems {
        match eval_list_prepare_concrete(elem, budget, validator?, unify_fn?) {
          ListConcrete(cv) => elems.push(cv)
          ListIncompleteVal => saw_incomplete = true
          ListConcreteBottom(errs) => {
            err_opt = Some(errs)
            break
          }
        }
      }
      match err_opt {
        Some(errs) => ListConcreteBottom(errs)
        None =>
          if saw_incomplete {
            ListIncompleteVal
          } else {
            ListConcrete(List({ elems, tail: None, }))
          }
      }
    }
    Struct(s) => {
      let fields : Array[StructField] = []
      let mut saw_incomplete = false
      let mut err_opt : Array[CueError]? = None
      for f in s.fields {
        if f.kind == @syntax.IdentKind::Regular {
          match f.constraint {
            Optional => fields.push(f)
            Required => {
              saw_incomplete = true
              fields.push(f)
            }
            Normal =>
              match
                eval_list_prepare_concrete(
                  f.value,
                  budget,
                  validator?,
                  unify_fn?,
                ) {
                ListConcrete(cv) => fields.push({ ..f, value: cv, })
                ListIncompleteVal => {
                  saw_incomplete = true
                  fields.push(f)
                }
                ListConcreteBottom(errs) => {
                  err_opt = Some(errs)
                  break
                }
              }
          }
        } else {
          fields.push(f)
        }
      }
      match err_opt {
        Some(errs) => ListConcreteBottom(errs)
        None =>
          if saw_incomplete {
            ListIncompleteVal
          } else {
            ListConcrete(Struct({ ..s, fields, }))
          }
      }
    }
  }
  budget.leave_depth()
  res
}

///|
fn eval_list_validate_count_constraint(
  raw_count : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
) -> Result[Value, Value] {
  let resolved = match
    resolve_default_rec(raw_count, budget, validator?, unify_fn?) {
    Fatal(fatal) => return Err(Bottom(fatal))
    Resolved(v) => v
  }
  match resolved {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => return Err(Bottom([rl]))
        None => return Err(Bottom(errs))
      }
    _ => ()
  }
  let int_domain : Value = NumKind(NumBounds::of_kind(Int))
  let eff = unify(resolved, int_domain, budget, validator?)
  match eff {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(Bottom([rl]))
        None =>
          Err(
            bottom_err(
              InvalidArg,
              "list.MatchN: count constraint must be compatible with int",
            ),
          )
      }
    _ => Ok(eff)
  }
}

///|
fn eval_list_schema_has_unexpected_bottom(schema : Value) -> Array[CueError]? {
  match schema {
    Bottom(errs) => {
      match first_resource_limit_error(errs) {
        Some(rl) => return Some([rl])
        None => ()
      }
      let unexpected : Array[CueError] = []
      for err in errs {
        match err.kind {
          ValueConflict
          | TypeConflict
          | BoundsConflict
          | RegexConflict
          | FieldNotAllowed
          | MissingRequired => ()
          _ => unexpected.push(err)
        }
      }
      if unexpected.is_empty() {
        None
      } else {
        Some(unexpected)
      }
    }
    _ => None
  }
}

///|
priv enum EvalListMatchResult {
  ListMatchedCount(Int32)
  ListMatchIncomplete
  ListMatchBottom(Array[CueError])
}

///|
fn eval_list_count_schema_matches(
  xs : Array[Value],
  schema : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
) -> EvalListMatchResult {
  match eval_list_schema_has_unexpected_bottom(schema) {
    Some(errs) => return ListMatchBottom(errs)
    None => ()
  }
  let schema_is_unsat_bottom = schema is Bottom(_)
  let mut matched = 0
  for elem in xs {
    match budget.consume_step() {
      Err(e) =>
        return ListMatchBottom([CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    match eval_list_prepare_concrete(elem, budget, validator?, unify_fn?) {
      ListConcreteBottom(errs) => return ListMatchBottom(errs)
      ListIncompleteVal => return ListMatchIncomplete
      ListConcrete(ce) =>
        if !schema_is_unsat_bottom {
          match
            pattern_matches_concrete_impl(
              ce,
              schema,
              budget,
              validator?,
              unify_fn?,
            ) {
            Ok(true) => matched += 1
            Ok(false) => ()
            Err(fatal) => return ListMatchBottom(fatal)
          }
        }
    }
  }
  ListMatchedCount(matched)
}

///|
fn eval_list_count_satisfies(
  matched : Int32,
  eff_count : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
) -> Result[Bool, Array[CueError]] {
  let u = unify(Int(BigInt::from_int(matched)), eff_count, budget, validator?)
  let resolved = match resolve_default_rec(u, budget, validator?, unify_fn?) {
    Fatal(fatal) => return Err(fatal)
    Resolved(v) => v
  }
  let checked = validate_determined_constraints_impl(
    resolved,
    budget,
    validator?,
  )
  match checked {
    Bottom(errs) =>
      match extract_match_fatal_errors(errs) {
        Some(fatal) => Err(fatal)
        None => Ok(false)
      }
    _ => Ok(true)
  }
}

///|
/// Validates 2-argument `list.MatchN(count, schema)` against `cand`, using the
/// active evaluator context on `budget` when invoked inside `Evaluator`.
pub fn eval_list_matchn_validator(
  cand : Value,
  args : Array[Value],
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> BuiltinValidationResult {
  if args.length() != 2 {
    return Fail([
      CueError::new(
        InvalidArg,
        "list.MatchN: expected 2 arguments, got \{args.length()}",
      ),
    ])
  }
  let (eff_validator, eff_unify) = match budget.active_ctx {
    Some(ctx) => (ctx.validator, Some(ctx.unify_fn))
    None => (validator, None)
  }
  let eff_count = match
    eval_list_validate_count_constraint(
      args[0],
      budget,
      validator?=eff_validator,
      unify_fn?=eff_unify,
    ) {
    Ok(c) => c
    Err(Bottom(errs)) => return Fail(errs)
    Err(_) =>
      return Fail([CueError::new(InvalidArg, "list.MatchN: invalid count")])
  }
  match cand {
    List(l) =>
      match
        eval_list_count_schema_matches(
          l.elems,
          args[1],
          budget,
          validator?=eff_validator,
          unify_fn?=eff_unify,
        ) {
        ListMatchBottom(errs) => Fail(errs)
        ListMatchIncomplete => Pending
        ListMatchedCount(cnt) =>
          if l.tail is Some(_) {
            Pending
          } else {
            match
              eval_list_count_satisfies(
                cnt,
                eff_count,
                budget,
                validator?=eff_validator,
                unify_fn?=eff_unify,
              ) {
              Ok(true) => Pass
              Ok(false) =>
                Fail([
                  CueError::new(
                    ValueConflict,
                    "list.MatchN: matched \{cnt} element(s), did not satisfy constraint",
                  ),
                ])
              Err(errs) => Fail(errs)
            }
          }
      }
    Top | Disjunction(_) => Pending
    Bottom(errs) => Fail(errs)
    _ =>
      Fail([
        CueError::new(TypeConflict, "list.MatchN: candidate must be a list"),
      ])
  }
}

///|
/// Evaluates the 3-argument `list.MatchN(list, count, schema)` predicate, using
/// the active evaluator context on `budget` when invoked inside `Evaluator`.
pub fn eval_list_matchn_predicate(
  raw_xs : Value,
  raw_count : Value,
  schema_val : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Value {
  let (eff_validator, eff_unify) = match budget.active_ctx {
    Some(ctx) => (ctx.validator, Some(ctx.unify_fn))
    None => (validator, None)
  }
  let resolved_xs = match
    resolve_default_rec(
      raw_xs,
      budget,
      validator?=eff_validator,
      unify_fn?=eff_unify,
    ) {
    Fatal(fatal) => {
      budget.record_matcher_fatal(fatal)
      return Bottom(fatal)
    }
    Resolved(v) => v
  }
  let clean_xs = match resolved_xs {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => return Bottom([rl])
        None => return Bottom(errs)
      }
    _ => eval_list_unwrap_constrained(resolved_xs)
  }
  let xs = match clean_xs {
    List(l) =>
      match l.tail {
        Some(_) =>
          return bottom_err(
            Incomplete,
            "list.MatchN: list must be a closed list",
          )
        None => l.elems
      }
    Bottom(errs) => return Bottom(errs)
    Top | Disjunction(_) =>
      return bottom_err(Incomplete, "list.MatchN: incomplete list argument")
    _ => return bottom_err(InvalidArg, "list.MatchN: list must be a list")
  }
  let eff_count = match
    eval_list_validate_count_constraint(
      raw_count,
      budget,
      validator?=eff_validator,
      unify_fn?=eff_unify,
    ) {
    Ok(c) => c
    Err(Bottom(errs)) => {
      match extract_match_fatal_errors(errs) {
        Some(fatal) => budget.record_matcher_fatal(fatal)
        None => ()
      }
      return Bottom(errs)
    }
    Err(b) => return b
  }
  match
    eval_list_count_schema_matches(
      xs,
      schema_val,
      budget,
      validator?=eff_validator,
      unify_fn?=eff_unify,
    ) {
    ListMatchBottom(errs) => {
      match extract_match_fatal_errors(errs) {
        Some(fatal) => budget.record_matcher_fatal(fatal)
        None => ()
      }
      Bottom(errs)
    }
    ListMatchIncomplete =>
      bottom_err(Incomplete, "list.MatchN: list contains non-concrete element")
    ListMatchedCount(cnt) =>
      match
        eval_list_count_satisfies(
          cnt,
          eff_count,
          budget,
          validator?=eff_validator,
          unify_fn?=eff_unify,
        ) {
        Ok(ok) => Bool(ok)
        Err(errs) => {
          match extract_match_fatal_errors(errs) {
            Some(fatal) => budget.record_matcher_fatal(fatal)
            None => ()
          }
          Bottom(errs)
        }
      }
  }
}

///|
fn validate_matchn_value_impl(
  candidate : Value,
  constraints : Array[ValidatorConstraint],
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
) -> Result[Value, Array[CueError]] {
  let int_domain : Value = NumKind(NumBounds::of_kind(Int))
  let raw_errs : Array[CueError] = []
  for c in constraints {
    match c {
      MatchN(count_constraint, patterns) => {
        let eff_count = unify(count_constraint, int_domain, budget, validator?)
        match eff_count {
          Bottom(errs) => {
            match first_resource_limit_error(errs) {
              Some(rl) => return Err([rl])
              None => ()
            }
            for e in normalize_bottom_errors(errs) {
              raw_errs.push(e)
            }
            continue
          }
          _ => ()
        }
        let mut matched = 0
        for pat in patterns {
          match
            pattern_matches_concrete_impl(
              candidate,
              pat,
              budget,
              validator?,
              unify_fn?,
            ) {
            Err(fatal) => return Err(fatal)
            Ok(true) => matched += 1
            Ok(false) => ()
          }
        }
        let count_check = match
          resolve_default_rec(
            unify(Int(BigInt::from_int(matched)), eff_count, budget, validator?),
            budget,
            validator?,
            unify_fn?,
          ) {
          Fatal(fatal) => return Err(fatal)
          Resolved(v) => v
        }
        match count_check {
          Bottom(errs) => {
            match first_resource_limit_error(errs) {
              Some(rl) => return Err([rl])
              None => ()
            }
            let expected = format_count_constraint(eff_count)
            raw_errs.push(
              CueError::new(
                ValueConflict,
                "matchN: matched \{matched} pattern(s), expected \{expected}",
              ),
            )
          }
          _ => ()
        }
      }
      Builtin(pkg, name, args) =>
        match validator {
          Some(vf) =>
            match vf(pkg, name, args, candidate, budget) {
              Pass => ()
              Fail(errs) => {
                match first_resource_limit_error(errs) {
                  Some(rl) => return Err([rl])
                  None => ()
                }
                for e in normalize_bottom_errors(errs) {
                  raw_errs.push(e)
                }
              }
              Pending =>
                raw_errs.push(
                  CueError::new(
                    Incomplete,
                    "incomplete value for validator `\{pkg}.\{name}`",
                  ),
                )
              Unknown =>
                raw_errs.push(
                  CueError::new(InvalidOp, "unknown validator `\{pkg}.\{name}`"),
                )
            }
          None =>
            raw_errs.push(
              CueError::new(
                InvalidOp,
                "stdlib validator `\{pkg}.\{name}` requires a validator resolver",
              ),
            )
        }
    }
  }
  if raw_errs.is_empty() {
    Ok(candidate)
  } else {
    Err(dedup_sorted_errors(raw_errs))
  }
}

///|
/// Validates a concrete `candidate` against all attached validator `constraints`
/// (`matchN` and stdlib `Builtin` validators).
pub fn validate_matchn_value(
  candidate : Value,
  constraints : Array[ValidatorConstraint],
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Value, Array[CueError]] {
  validate_matchn_value_impl(candidate, constraints, budget, validator?)
}

///|
/// Alias for `validate_matchn_value` validating all attached `ValidatorConstraint`s.
pub fn validate_constraints_value(
  candidate : Value,
  constraints : Array[ValidatorConstraint],
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Value, Array[CueError]] {
  validate_matchn_value(candidate, constraints, budget, validator?)
}

///|
/// Validates determined builtin constraints across `val` without resolving
/// defaults or requiring full concreteness.
///
/// Leaves incomplete/open schemas and multi-branch disjunctions intact while
/// turning determined `Fail`/`Unknown` builtin constraints into `Bottom` at
/// their exact field/element location so `collect_errors` reports full paths.
pub fn validate_determined_constraints(
  val : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Value {
  validate_determined_constraints_impl(val, budget, validator?)
}

///|
fn validate_determined_constraints_impl(
  val : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Value {
  match budget.consume_step() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res : Value = match val {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Bottom([rl])
        None => val
      }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.fields {
        if (f.kind == Regular || f.kind == Hidden) && f.constraint == Normal {
          let fv = validate_determined_constraints_impl(
            f.value,
            budget,
            validator?,
          )
          match fv {
            Bottom(errs) =>
              match first_resource_limit_error(errs) {
                Some(rl) => {
                  budget.leave_depth()
                  return Bottom([rl])
                }
                None => ()
              }
            _ => ()
          }
          new_fields.push({ ..f, value: fv, })
        } else {
          new_fields.push(f)
        }
      }
      let out_s : StructValue = { ..s, fields: new_fields, }
      if !out_s.closed_rules.is_empty() && !out_s.allow_ellipsis {
        match check_struct_closedness(out_s, budget, validator?) {
          Bottom(cerrs) => {
            match first_resource_limit_error(cerrs) {
              Some(rl) => {
                budget.leave_depth()
                return Bottom([rl])
              }
              None => ()
            }
            let combined_errs = merge_errors(
              collect_errors(Struct(out_s)),
              cerrs,
            )
            Bottom(dedup_sorted_errors(combined_errs))
          }
          _ => Struct(out_s)
        }
      } else {
        Struct(out_s)
      }
    }
    List(l) => {
      let new_elems : Array[Value] = []
      for elem in l.elems {
        let ev = validate_determined_constraints_impl(elem, budget, validator?)
        match ev {
          Bottom(errs) =>
            match first_resource_limit_error(errs) {
              Some(rl) => {
                budget.leave_depth()
                return Bottom([rl])
              }
              None => ()
            }
          _ => ()
        }
        new_elems.push(ev)
      }
      List({ elems: new_elems, tail: l.tail, })
    }
    Disjunction(d) =>
      if d.items.length() == 1 {
        let only = d.items[0]
        let v = validate_determined_constraints_impl(
          only.value,
          budget,
          validator?,
        )
        match v {
          Bottom(errs) =>
            match first_resource_limit_error(errs) {
              Some(rl) => Bottom([rl])
              None => Disjunction({ ..d, items: [{ ..only, value: v, }], })
            }
          _ => Disjunction({ ..d, items: [{ ..only, value: v, }], })
        }
      } else {
        val
      }
    Constrained(inner, cs) => {
      let scan_depth = resource_scan_depth(budget)
      match
        check_resource_scan(
          scan_constraints_resource_limit(
            cs,
            RESOURCE_SCAN_MAX_VISITS,
            scan_depth,
          ),
          "resource limit scan exhausted while inspecting validator constraints",
        ) {
        Some(rl) => {
          budget.leave_depth()
          return Bottom([rl])
        }
        None => ()
      }
      let inner_v = validate_determined_constraints_impl(
        inner,
        budget,
        validator?,
      )
      match inner_v {
        Bottom(errs) => Bottom(normalize_bottom_errors(errs))
        _ => {
          let raw_errs : Array[CueError] = []
          for c in cs {
            match c {
              Builtin(pkg, name, args) =>
                match validator {
                  Some(vf) =>
                    match vf(pkg, name, args, inner_v, budget) {
                      Pass | Pending => ()
                      Fail(errs) => {
                        match first_resource_limit_error(errs) {
                          Some(rl) => {
                            budget.leave_depth()
                            return Bottom([rl])
                          }
                          None => ()
                        }
                        for e in normalize_bottom_errors(errs) {
                          raw_errs.push(e)
                        }
                      }
                      Unknown =>
                        raw_errs.push(
                          CueError::new(
                            InvalidOp,
                            "unknown validator `\{pkg}.\{name}`",
                          ),
                        )
                    }
                  None => ()
                }
              MatchN(_, _) => ()
            }
          }
          if raw_errs.is_empty() {
            Constrained(inner_v, cs)
          } else {
            let inner_errs = collect_errors(inner_v)
            for e in inner_errs {
              raw_errs.push(e)
            }
            Bottom(dedup_sorted_errors(raw_errs))
          }
        }
      }
    }
    _ => val
  }
  budget.leave_depth()
  res
}

///|
fn clone_error_detached(err : CueError) -> CueError {
  { ..err, path: err.path.copy(), }
}

///|
fn charge_clone_units(
  used : Ref[Int32],
  limit : Int32,
  units : Int32,
) -> Result[Unit, CueError] {
  if units <= 0 {
    return Ok(())
  }
  if limit < 0 || used.val >= limit || units > limit - used.val {
    let attempted = if used.val < 0 {
      units
    } else if units > 2147483647 - used.val {
      2147483647
    } else {
      used.val + units
    }
    return Err(
      CueError::new(
        ResourceLimit,
        LimitError::EvalStepsExceeded(attempted, limit).message(),
      ),
    )
  }
  used.val = used.val + units
  Ok(())
}

///|
fn clone_value_detached_rec(
  val : Value,
  depth : Int32,
  max_depth : Int32,
  used : Ref[Int32],
  max_steps : Int32,
) -> Result[Value, CueError] {
  if depth >= max_depth {
    let attempted = if max_depth < 0 {
      1
    } else if max_depth == 2147483647 {
      2147483647
    } else {
      max_depth + 1
    }
    return Err(
      CueError::new(
        ResourceLimit,
        LimitError::MaxDepthExceeded(attempted, max_depth).message(),
      ),
    )
  }
  match charge_clone_units(used, max_steps, 1) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }
  let next_depth = depth + 1
  match val {
    Top
    | Null
    | BoolKind
    | Bool(_)
    | Int(_)
    | Float(_)
    | String(_)
    | Bytes(_) => Ok(val)
    Bottom(errs) => {
      match charge_clone_units(used, max_steps, errs.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let cloned : Array[CueError] = []
      for err in errs {
        match charge_clone_units(used, max_steps, err.path.length()) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        cloned.push(clone_error_detached(err))
      }
      Ok(Bottom(cloned))
    }
    NumKind(nb) => {
      match charge_clone_units(used, max_steps, nb.excluded.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      Ok(NumKind({ ..nb, excluded: nb.excluded.copy(), }))
    }
    StringKind(sb, rx) => {
      match charge_clone_units(used, max_steps, sb.excluded.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match charge_clone_units(used, max_steps, rx.positive.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match charge_clone_units(used, max_steps, rx.negative.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      Ok(
        StringKind({ ..sb, excluded: sb.excluded.copy(), }, {
          positive: rx.positive.copy(),
          negative: rx.negative.copy(),
        }),
      )
    }
    BytesKind(bb) => {
      match charge_clone_units(used, max_steps, bb.excluded.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      Ok(BytesKind({ ..bb, excluded: bb.excluded.copy(), }))
    }
    Struct(s) => {
      match charge_clone_units(used, max_steps, s.fields.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match charge_clone_units(used, max_steps, s.patterns.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match charge_clone_units(used, max_steps, s.closed_rules.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      match charge_clone_units(used, max_steps, s.deferred_ids.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let fields : Array[StructField] = []
      for f in s.fields {
        match
          clone_value_detached_rec(
            f.value,
            next_depth,
            max_depth,
            used,
            max_steps,
          ) {
          Ok(fv) => fields.push({ ..f, value: fv, })
          Err(e) => return Err(e)
        }
      }
      let patterns : Array[PatternConstraint] = []
      for p in s.patterns {
        let kc = match
          clone_value_detached_rec(
            p.key_constraint,
            next_depth,
            max_depth,
            used,
            max_steps,
          ) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        let vc = match
          clone_value_detached_rec(
            p.value_constraint,
            next_depth,
            max_depth,
            used,
            max_steps,
          ) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        patterns.push({
          key_constraint: kc,
          value_constraint: vc,
          alias_name: p.alias_name,
        })
      }
      let closed_rules : Array[AllowedSet] = []
      for r in s.closed_rules {
        match charge_clone_units(used, max_steps, r.fields.length()) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        match charge_clone_units(used, max_steps, r.patterns.length()) {
          Ok(_) => ()
          Err(e) => return Err(e)
        }
        let pats : Array[Value] = []
        for pat in r.patterns {
          match
            clone_value_detached_rec(
              pat, next_depth, max_depth, used, max_steps,
            ) {
            Ok(pv) => pats.push(pv)
            Err(e) => return Err(e)
          }
        }
        closed_rules.push({
          fields: r.fields.copy(),
          patterns: pats,
          allow_all: r.allow_all,
        })
      }
      Ok(
        Struct({
          fields,
          iteration_order: s.iteration_order,
          patterns,
          closed_rules,
          allow_ellipsis: s.allow_ellipsis,
          deferred_ids: s.deferred_ids.copy(),
        }),
      )
    }
    List(l) => {
      match charge_clone_units(used, max_steps, l.elems.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let elems : Array[Value] = []
      for elem in l.elems {
        match
          clone_value_detached_rec(elem, next_depth, max_depth, used, max_steps) {
          Ok(ev) => elems.push(ev)
          Err(e) => return Err(e)
        }
      }
      let tail = match l.tail {
        Some(t) =>
          match
            clone_value_detached_rec(t, next_depth, max_depth, used, max_steps) {
            Ok(tv) => Some(tv)
            Err(e) => return Err(e)
          }
        None => None
      }
      Ok(List({ elems, tail, }))
    }
    Disjunction(d) => {
      match charge_clone_units(used, max_steps, d.items.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let items : Array[Disjunct] = []
      for item in d.items {
        match
          clone_value_detached_rec(
            item.value,
            next_depth,
            max_depth,
            used,
            max_steps,
          ) {
          Ok(iv) => items.push({ value: iv, is_default: item.is_default, })
          Err(e) => return Err(e)
        }
      }
      Ok(Disjunction({ items, default_eliminated: d.default_eliminated, }))
    }
    Constrained(inner, cs) => {
      match charge_clone_units(used, max_steps, cs.length()) {
        Ok(_) => ()
        Err(e) => return Err(e)
      }
      let inner2 = match
        clone_value_detached_rec(inner, next_depth, max_depth, used, max_steps) {
        Ok(v) => v
        Err(e) => return Err(e)
      }
      let cloned_cs : Array[ValidatorConstraint] = []
      for c in cs {
        match c {
          MatchN(count_c, pats) => {
            match charge_clone_units(used, max_steps, pats.length()) {
              Ok(_) => ()
              Err(e) => return Err(e)
            }
            let cc = match
              clone_value_detached_rec(
                count_c, next_depth, max_depth, used, max_steps,
              ) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            let cloned_pats : Array[Value] = []
            for p in pats {
              match
                clone_value_detached_rec(
                  p, next_depth, max_depth, used, max_steps,
                ) {
                Ok(pv) => cloned_pats.push(pv)
                Err(e) => return Err(e)
              }
            }
            cloned_cs.push(MatchN(cc, cloned_pats))
          }
          Builtin(pkg, name, args) => {
            match charge_clone_units(used, max_steps, args.length()) {
              Ok(_) => ()
              Err(e) => return Err(e)
            }
            let cloned_args : Array[Value] = []
            for a in args {
              match
                clone_value_detached_rec(
                  a, next_depth, max_depth, used, max_steps,
                ) {
                Ok(av) => cloned_args.push(av)
                Err(e) => return Err(e)
              }
            }
            cloned_cs.push(Builtin(pkg, name, cloned_args))
          }
        }
      }
      Ok(Constrained(inner2, cloned_cs))
    }
  }
}

///|
fn clone_value_detached(
  val : Value,
  max_depth : Int32,
  max_steps : Int32,
) -> Value {
  match val {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => return Bottom([clone_error_detached(rl)])
        None => ()
      }
    _ => ()
  }
  let used : Ref[Int32] = { val: 0, }
  match clone_value_detached_rec(val, 0, max_depth, used, max_steps) {
    Ok(v) => v
    Err(err) => Bottom([err])
  }
}
