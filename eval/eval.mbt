///|
priv enum EvalState {
  Unstarted
  Evaluating
  Evaluated(Value, Array[CueError]?)
}

///|
#derive(Eq)
priv enum EvalDemand {
  OrdinaryValue
  ProjectionAvailability
  ProjectionRead
  SourceConsistency
  CandidateViability
}

///|
#derive(Eq)
priv enum OperandOrigin {
  ConcreteOperand
  PredeclaredConstraint
  BoundConstraint(String)
  DerivedConstraint
  PendingOperand
}

///|
priv struct BinaryOperandEvidence {
  origin : OperandOrigin
  concrete : Bool
  span : @syntax.Span?
}

///|
priv struct BinaryFailureEvidence {
  op : @syntax.BinaryOp
  lhs : BinaryOperandEvidence
  rhs : BinaryOperandEvidence
}

///|
priv enum BinaryOperandSide {
  LeftOperand
  RightOperand
}

///|
priv enum OperandRequirement {
  Satisfied
  NeedsBoundValue
  InvalidConstraintOperand
  OperandWaiting
  ExistingFailure
}

///|
priv enum BinaryDisposition {
  BinaryReject
  BinaryWaiting
  BinaryNonConcrete
  BinaryFatal
  BinaryOrdinary
}

///|
priv enum EvalCause {
  ConstraintConflict
  MissingProjection
  AbsentOptionalRead
  NonConcreteInterpolation
  NonConcreteOperation
  InvalidOperand
  StaticReferenceError
  UnresolvedDependency
  AmbiguousChoice
  ResourceFailure
  MatcherFatal
  OtherFailure
}

///|
priv struct EvalFailure {
  cause : EvalCause
  errors : Array[CueError]
  origin_span : @syntax.Span?
  origin_binding : String?
  origin_slot : String?
  origin_operand : OperandOrigin?
  binary_evidence : BinaryFailureEvidence?
  container_depth : Int32
}

///|
priv enum EvalOutcome {
  EvalReady(Value)
  EvalFailed(Array[EvalFailure])
  EvalWaiting
  EvalFatal(Value)
}

///|
#derive(Eq)
priv enum FieldValueOrigin {
  FieldValueIndependent
  FieldValueDerived
}

///|
priv enum FieldEntryPayload {
  FieldExpr(@syntax.Expr)
  FieldValue(Value, FieldValueOrigin, Int32)
}

///|
priv struct FieldEntry {
  scope : Scope
  payload : FieldEntryPayload
}

///|
priv struct FieldGroup {
  name : String
  kind : @syntax.IdentKind
  mut constraint : @syntax.FieldConstraint
  entries : Array[FieldEntry]
  mut state : EvalState
  mut plan_ctx_id : Int32
  mut plan_slot_idx : Int32
}

///|
priv struct LetBinding {
  name : String
  expr : @syntax.Expr
  decl_scope : Scope
  mut state : EvalState
}

///|
priv enum AliasTarget {
  FieldAlias(Scope, @syntax.IdentKind, String)
  ExprAlias(Scope, @syntax.Expr)
  SelfStructAlias(Scope)
  ValueAlias(Value)
}

///|
priv struct AliasBinding {
  name : String
  target : AliasTarget
  mut state : EvalState
}

///|
#derive(Eq)
priv enum HostPhase {
  HostCollecting
  HostBuildingContext
  HostReady
}

///|
priv struct HostBinding {
  host_id : Int32
  owner_scope_id : Int32
  key : FieldKey
  owner_pkg : Int32
  parent_host_id : Int32
}

///|
priv struct HostSlotEnv {
  binding : HostBinding
  view_generation : Int32
  slot_groups : Array[FieldGroup]
  slot_owner_scopes : Array[Scope]
  slot_index : Map[String, Int32]
  phase : HostPhase
  selection_identity : String
  ctx_id : Int32
  potential_fields : Array[String]
  dynamic_sources : Bool
  dynamic_keys : Map[Int32, FieldKey]
}

///|
priv struct HostFrame {
  binding : HostBinding
  mut env : HostSlotEnv?
  mut prep : PreparedInstance?
}

///|
/// Evaluation options combining resource limits and an optional stdlib package resolver.
pub(all) struct EvalOptions {
  limits : EvalLimits
  pkg_resolver : ((String, String, Array[Value], EvalBudget) -> Value?)?
}

///|
/// Returns default evaluation options with default limits and no package resolver.
pub fn EvalOptions::default() -> EvalOptions {
  { limits: EvalLimits::default(), pkg_resolver: None, }
}

///|
/// A pre-parsed CUE package unit for cross-package import resolution.
#derive(Eq, Debug)
pub(all) struct PackageUnit {
  import_path : String
  pkg_name : String
  files : Array[@syntax.File]
}

///|
/// Full evaluation configuration supporting resource limits, stdlib function
/// resolver, stdlib constant/member value resolver, builtin validator resolver,
/// and pre-parsed package dependencies.
pub(all) struct EvalConfig {
  limits : EvalLimits
  pkg_resolver : ((String, String, Array[Value], EvalBudget) -> Value?)?
  pkg_value_resolver : ((String, String, EvalBudget) -> Value?)?
  validator_resolver : ((String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult)?
  package_deps : Array[PackageUnit]
  tags : Map[String, String?]
}

///|
/// Returns default evaluation configuration with default limits and no resolvers.
pub fn EvalConfig::default() -> EvalConfig {
  {
    limits: EvalLimits::default(),
    pkg_resolver: None,
    pkg_value_resolver: None,
    validator_resolver: None,
    package_deps: [],
    tags: Map([]),
  }
}

///|
/// Constructs an `EvalConfig` with optional limits, resolver callbacks,
/// pre-parsed package dependencies, and explicit `@tag` injections.
pub fn EvalConfig::new(
  limits~ : EvalLimits = EvalLimits::default(),
  pkg_resolver? : (String, String, Array[Value], EvalBudget) -> Value?,
  pkg_value_resolver? : (String, String, EvalBudget) -> Value?,
  validator_resolver? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  package_deps~ : Array[PackageUnit] = [],
  tags~ : Map[String, String?] = Map([]),
) -> EvalConfig {
  {
    limits,
    pkg_resolver,
    pkg_value_resolver,
    validator_resolver,
    package_deps,
    tags,
  }
}

///|
/// Converts legacy `EvalOptions` into an `EvalConfig`.
pub fn EvalConfig::from_options(options : EvalOptions) -> EvalConfig {
  {
    limits: options.limits,
    pkg_resolver: options.pkg_resolver,
    pkg_value_resolver: None,
    validator_resolver: None,
    package_deps: [],
    tags: Map([]),
  }
}

///|
/// Returns a copy of `self` with `package_deps` replaced.
pub fn EvalConfig::with_package_deps(
  self : EvalConfig,
  package_deps : Array[PackageUnit],
) -> EvalConfig {
  { ..self, package_deps, }
}

///|
/// Returns a copy of `self` with explicit `@tag` injections replaced.
pub fn EvalConfig::with_tags(
  self : EvalConfig,
  tags : Map[String, String?],
) -> EvalConfig {
  { ..self, tags, }
}

///|
priv struct EmbedEntry {
  scope : Scope
  expr : @syntax.Expr
  close_result : Bool
  mut state : EvalState
}

///|
priv struct ListSourceUse {
  occurrence : Int32
  source : String
  contribution : String
  path : Array[String]
  rhs : @syntax.Expr
  mut blocked : Bool
  mut concrete : Bool
  mut source_reads : Array[Array[String]]
}

///|
priv struct ListContributionRoute {
  source : String
  contribution : String
  reads : Array[Array[String]]
  mask_inherited : Bool
}

///|
priv struct ListOccurrence {
  occurrence : Int32
  prefix : Array[String]
  route : ListContributionRoute?
  track_ordinary : Bool
  origin : Int32
  parts : Map[Int32, Bool]
  reads : Array[Array[String]]
}

///|
priv struct Scope {
  list_occurrence : ListOccurrence?
  list_support_use : ListSourceUse?
  list_consumed_bindings : Map[String, Array[String]]
  element_terms : Map[String, Int32]
  id : Int32
  parent : Scope?
  fields : Array[FieldGroup]
  lets : Array[LetBinding]
  aliases : Array[AliasBinding]
  embeds : Array[EmbedEntry]
  imports : Array[(String, String)]
  skip_optional_local : Bool
  mut owner_pkg_id : Int32
  lexical_fields : Array[(@syntax.IdentKind, String)]
  mut static_checked : Bool
  mut static_errors : Array[CueError]
  mut close_field_values : Bool
  mut body_binding_context : BodyBindingContext?
  iteration_bindings : Array[(String, String)]
}

///|
priv struct DeferredOptField {
  name : String
  kind : @syntax.IdentKind
  entries : Array[FieldEntry]
  owner_pkg_id : Int32
}

///|
priv struct Evaluator {
  budget : EvalBudget
  pkg_resolver : ((String, String, Array[Value], EvalBudget) -> Value?)?
  pkg_value_resolver : ((String, String, EvalBudget) -> Value?)?
  validator_resolver : ((String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult)?
  imported_packages : Map[String, Value]
  imported_plan_scopes : Map[String, Scope]
  imported_plan_roots : Map[String, Int32]
  mut current_pkg_id : Int32
  mut next_scope_id : Int32
  mut next_template_id : Int32
  active_keys : Array[(Int32, String)]
  mut min_cycle_depth : Int32
  mut optional_cycle_depth : Int32
  deferred_opt_templates : Map[Int32, Array[DeferredOptField]]
  aliased_raw_patterns : Map[Int32, Array[RawPattern]]
  plan_nodes : Array[PlanNode]
  plan_list_bindings : Map[Int32, (Scope, FieldGroup)]
  list_frames : Array[ListForceFrame]
  effective_list_cache : Map[String, EffectiveListOutcome]
  effective_list_building : Map[String, Bool]
  mut next_list_preparation_id : Int32
  plan_node_class : Array[Int32]
  plan_contexts : Array[PlanInstanceCtx]
  mut plan_pending : Bool
  mut plan_eval_depth : Int32
  mut next_plan_instance_id : Int32
  mut plan_active_instance_id : Int32
  plan_projection_active : Map[String, Bool]
  plan_constraint_head_active : Map[String, Bool]
  plan_choice_meta : Map[Int32, PlanChoiceMeta]
  plan_arc_choice_delay : Map[Int32, Map[Int32, Bool]]
  mut plan_choice_selection : Map[String, Int32]
  mut plan_choice_request : PlanChoiceRequest?
  mut plan_choice_selected_fields : Map[Int32, Array[String]]
  plan_structural_active : Map[String, Bool]
  plan_selected_hosts : Map[String, Int32]
  plan_support_stack : Array[PlanSupportFrame]
  host_frames : Array[HostFrame]
  mut next_host_id : Int32
  mut next_host_view_generation : Int32
  eval_failures : Map[String, EvalFailure]
  list_read_frames : Array[ListReadFrame]
  list_use_checks : Array[Array[Array[ListSourceUse]]]
  list_actual_supports : Array[Array[ListSourceUse]]
  list_direct_dynamic_checks : Array[Array[String]]
  mut next_list_occurrence : Int32
  list_projection_contribs : Map[Int32, ListOccurrence]
  list_element_binding_ids : Map[Int32, Bool]
  list_origin_projection_ids : Map[Int32, (Int32, Array[String])]
}

///|
fn Evaluator::new_with_config(config : EvalConfig) -> Evaluator {
  Evaluator::new_with_config_and_budget(config, EvalBudget::new(config.limits))
}

///|
fn Evaluator::new_with_config_and_budget(
  config : EvalConfig,
  budget : EvalBudget,
) -> Evaluator {
  {
    budget,
    pkg_resolver: config.pkg_resolver,
    pkg_value_resolver: config.pkg_value_resolver,
    validator_resolver: config.validator_resolver,
    imported_packages: Map([]),
    imported_plan_scopes: Map([]),
    imported_plan_roots: Map([]),
    current_pkg_id: 0,
    next_scope_id: 1,
    next_template_id: 1,
    active_keys: [],
    min_cycle_depth: -1,
    optional_cycle_depth: 0,
    deferred_opt_templates: Map([]),
    aliased_raw_patterns: Map([]),
    plan_nodes: [],
    plan_list_bindings: Map([]),
    list_frames: [],
    effective_list_cache: Map([]),
    effective_list_building: Map([]),
    next_list_preparation_id: 1,
    plan_node_class: [],
    plan_contexts: [],
    plan_pending: false,
    plan_eval_depth: 0,
    next_plan_instance_id: 1,
    plan_active_instance_id: 0,
    plan_projection_active: Map([]),
    plan_constraint_head_active: Map([]),
    plan_choice_meta: Map([]),
    plan_arc_choice_delay: Map([]),
    plan_choice_selection: Map([]),
    plan_choice_request: None,
    plan_choice_selected_fields: Map([]),
    plan_structural_active: Map([]),
    plan_selected_hosts: Map([]),
    plan_support_stack: [],
    host_frames: [],
    next_host_id: 1,
    next_host_view_generation: 1,
    eval_failures: Map([]),
    list_read_frames: [],
    list_use_checks: [],
    list_actual_supports: [],
    list_direct_dynamic_checks: [],
    next_list_occurrence: 1,
    list_projection_contribs: Map([]),
    list_element_binding_ids: Map([]),
    list_origin_projection_ids: Map([]),
  }
}

///|
fn eval_error_kind_tag(kind : CueErrorKind) -> String {
  match kind {
    SyntaxError => "syntax"
    TypeConflict => "type_conflict"
    ValueConflict => "value_conflict"
    BoundsConflict => "bounds_conflict"
    RegexConflict => "regex_conflict"
    FieldNotAllowed => "field_not_allowed"
    MissingRequired => "missing_required"
    Incomplete => "incomplete"
    AmbiguousDefault => "ambiguous_default"
    CycleError => "cycle"
    UndefinedRef => "undefined_ref"
    InvalidOp => "invalid_op"
    ResourceLimit => "resource_limit"
    InvalidArg => "invalid_arg"
  }
}

///|
fn eval_error_span_key(span : @syntax.Span?) -> String {
  match span {
    Some(sp) =>
      "\{sp.start.offset}:\{sp.start.line}:\{sp.start.column}-\{sp.end.offset}:\{sp.end.line}:\{sp.end.column}"
    None => ""
  }
}

///|
fn eval_error_key_with_path(err : CueError, path : Array[String]) -> String {
  let parts : Array[String] = [eval_error_kind_tag(err.kind)]
  for seg in path {
    parts.push(seg)
  }
  parts.push(err.message)
  parts.push(eval_error_span_key(err.span))
  plan_encoded_key(parts)
}

///|
fn eval_error_key(err : CueError) -> String {
  eval_error_key_with_path(err, err.path)
}

///|
fn Evaluator::record_error_failure(
  self : Evaluator,
  err : CueError,
  cause : EvalCause,
  origin_span? : @syntax.Span,
  origin_binding? : String,
  origin_slot? : String,
  origin_operand? : OperandOrigin,
  binary_evidence? : BinaryFailureEvidence,
  depth~ : Int32 = 0,
  overwrite~ : Bool = false,
) -> EvalFailure {
  let key = eval_error_key(err)
  match self.eval_failures.get(key) {
    Some(existing) if !overwrite => existing
    _ => {
      let failure : EvalFailure = {
        cause,
        errors: [err],
        origin_span,
        origin_binding,
        origin_slot,
        origin_operand,
        binary_evidence,
        container_depth: depth,
      }
      self.eval_failures.set(key, failure)
      failure
    }
  }
}

///|
fn Evaluator::record_value_failures(
  self : Evaluator,
  v : Value,
  cause : EvalCause,
  origin_span? : @syntax.Span,
  origin_binding? : String,
  origin_slot? : String,
  origin_operand? : OperandOrigin,
  depth~ : Int32 = 0,
  overwrite~ : Bool = false,
) -> Unit {
  match v {
    Bottom(errs) =>
      for err in errs {
        ignore(
          self.record_error_failure(
            err,
            cause,
            origin_span?,
            origin_binding?,
            origin_slot?,
            origin_operand?,
            depth~,
            overwrite~,
          ),
        )
      }
    _ => ()
  }
}

///|
fn eval_fallback_cause(err : CueError) -> (EvalCause, OperandOrigin?) {
  match err.kind {
    ResourceLimit => (ResourceFailure, None)
    SyntaxError => (StaticReferenceError, None)
    UndefinedRef => (MissingProjection, None)
    ValueConflict
    | TypeConflict
    | BoundsConflict
    | RegexConflict
    | FieldNotAllowed
    | MissingRequired => (ConstraintConflict, None)
    AmbiguousDefault => (AmbiguousChoice, None)
    CycleError => (UnresolvedDependency, None)
    Incomplete => (NonConcreteOperation, Some(DerivedConstraint))
    InvalidOp | InvalidArg => (InvalidOperand, Some(ConcreteOperand))
  }
}

///|
fn Evaluator::lookup_eval_failure(
  self : Evaluator,
  err : CueError,
) -> EvalFailure? {
  let exact = eval_error_key(err)
  match self.eval_failures.get(exact) {
    Some(f) => Some({ ..f, errors: [err], })
    None => {
      let n = err.path.length()
      let mut start = 1
      while start <= n {
        let path : Array[String] = []
        for i in start..<n {
          path.push(err.path[i])
        }
        let key = eval_error_key_with_path(err, path)
        match self.eval_failures.get(key) {
          Some(f) =>
            return Some({
              ..f,
              errors: [err],
              container_depth: f.container_depth + start,
            })
          None => ()
        }
        start += 1
      }
      None
    }
  }
}

///|
fn Evaluator::ensure_eval_failure(
  self : Evaluator,
  err : CueError,
) -> EvalFailure {
  match self.lookup_eval_failure(err) {
    Some(f) => f
    None => {
      let (cause, origin_operand) = eval_fallback_cause(err)
      self.record_error_failure(err, cause, origin_operand?)
    }
  }
}

///|
fn Evaluator::prefix_eval_failure_error(
  self : Evaluator,
  err : CueError,
  seg : String,
) -> CueError {
  let base = self.ensure_eval_failure(err)
  let new_err = err.with_prefix(seg)
  let failure : EvalFailure = {
    ..base,
    errors: [new_err],
    container_depth: base.container_depth + 1,
  }
  self.eval_failures.set(eval_error_key(new_err), failure)
  new_err
}

///|
fn Evaluator::eval_bottom_failure(
  self : Evaluator,
  cause : EvalCause,
  kind : CueErrorKind,
  message : String,
  span? : @syntax.Span,
  origin_binding? : String,
  origin_slot? : String,
  origin_operand? : OperandOrigin,
) -> Value {
  let err = CueError::new(kind, message, span?)
  ignore(
    self.record_error_failure(
      err,
      cause,
      origin_span?=span,
      origin_binding?,
      origin_slot?,
      origin_operand?,
    ),
  )
  Bottom([err])
}

///|
fn Evaluator::outcome_of_value(
  self : Evaluator,
  v : Value,
  demand : EvalDemand,
) -> EvalOutcome {
  let _ = demand
  match v {
    Bottom(errs) => {
      let failures : Array[EvalFailure] = []
      let mut fatal = false
      for err in errs {
        let f = self.ensure_eval_failure(err)
        match f.cause {
          ResourceFailure | MatcherFatal => fatal = true
          _ => ()
        }
        failures.push(f)
      }
      if errs.is_empty() {
        failures.push({
          cause: OtherFailure,
          errors: [],
          origin_span: None,
          origin_binding: None,
          origin_slot: None,
          origin_operand: None,
          binary_evidence: None,
          container_depth: 0,
        })
      }
      if fatal {
        EvalFatal(v)
      } else {
        EvalFailed(failures)
      }
    }
    _ => EvalReady(v)
  }
}

///|
fn Evaluator::eval_outcome_to_value(
  self : Evaluator,
  outcome : EvalOutcome,
) -> Value {
  let _ = self
  match outcome {
    EvalReady(v) | EvalFatal(v) => v
    EvalFailed(failures) => {
      let errs : Array[CueError] = []
      for f in failures {
        for err in f.errors {
          errs.push(err)
        }
      }
      if errs.is_empty() {
        Bottom([CueError::new(ValueConflict, "bottom value")])
      } else {
        Bottom(errs)
      }
    }
    EvalWaiting => Top
  }
}

///|
fn Evaluator::eval_failures_of_errors(
  self : Evaluator,
  errs : Array[CueError],
) -> Array[EvalFailure] {
  let out : Array[EvalFailure] = []
  for err in errs {
    out.push(self.ensure_eval_failure(err))
  }
  out
}

///|
fn Evaluator::errors_are_absent_optional(
  self : Evaluator,
  errs : Array[CueError],
) -> Bool {
  if errs.is_empty() {
    return false
  }
  for err in errs {
    match self.lookup_eval_failure(err) {
      Some(f) =>
        match (f.cause, f.origin_binding) {
          (AbsentOptionalRead, Some(_)) =>
            if !err.path.is_empty() {
              return false
            }
          _ => return false
        }
      None => return false
    }
  }
  true
}

///|
fn[T] Evaluator::with_eval_ctx(self : Evaluator, body : () -> T) -> T {
  self.budget.with_eval_context(
    Some({
      unify_fn: fn(a, b) { self.unify_with_deferred(a, b) },
      validator: self.validator_resolver,
    }),
    body,
  )
}

///|
fn pick_trapped_fatal(trapped : Array[CueError]) -> Array[CueError] {
  match first_resource_limit_error(trapped) {
    Some(rl) => [rl]
    None => dedup_sorted_errors(trapped)
  }
}

///|
fn prefix_trapped_fatal(
  trapped : Array[CueError],
  seg : String,
) -> Array[CueError] {
  match first_resource_limit_error(trapped) {
    Some(rl) => [rl]
    None => {
      let out : Array[CueError] = []
      for e in trapped {
        out.push(e.with_prefix(seg))
      }
      dedup_sorted_errors(out)
    }
  }
}

///|
fn Evaluator::new_scope(
  self : Evaluator,
  parent : Scope?,
  skip_optional_local~ : Bool = false,
) -> Scope {
  let id = self.next_scope_id
  self.next_scope_id += 1
  let owner_pkg_id = match parent {
    Some(p) => p.owner_pkg_id
    None => self.current_pkg_id
  }
  {
    id,
    list_support_use: None,
    list_consumed_bindings: Map([]),
    list_occurrence: match parent {
      Some(p) => p.list_occurrence
      None => None
    },
    element_terms: Map([]),
    parent,
    fields: [],
    lets: [],
    aliases: [],
    embeds: [],
    imports: [],
    skip_optional_local,
    owner_pkg_id,
    lexical_fields: [],
    static_checked: false,
    static_errors: [],
    close_field_values: false,
    body_binding_context: None,
    iteration_bindings: [],
  }
}

///|
fn Evaluator::record_cycle_target(
  self : Evaluator,
  scope_id : Int32,
  key : String,
) -> Unit {
  for i, pair in self.active_keys {
    if pair.0 == scope_id && pair.1 == key {
      if self.min_cycle_depth < 0 || i < self.min_cycle_depth {
        self.min_cycle_depth = i
      }
      return
    }
  }
  // Plan materialization shares one slot FieldGroup across participant
  // instance scopes; a self-reference may be resolved from a sibling scope
  // while the group's active key was entered under the slot's owner scope.
  for i, pair in self.active_keys {
    if pair.1 == key {
      if self.min_cycle_depth < 0 || i < self.min_cycle_depth {
        self.min_cycle_depth = i
      }
      return
    }
  }
}

///|
fn Evaluator::has_active_def(self : Evaluator) -> Bool {
  for pair in self.active_keys {
    if pair.1.has_prefix("D:") || pair.1.has_prefix("HD:") {
      return true
    }
  }
  false
}

///|
fn Evaluator::enter_active(
  self : Evaluator,
  scope_id : Int32,
  key : String,
  label : String,
  span : @syntax.Span?,
) -> Result[Unit, Value] {
  for i, pair in self.active_keys {
    if pair.0 == scope_id && pair.1 == key {
      if self.min_cycle_depth < 0 || i < self.min_cycle_depth {
        self.min_cycle_depth = i
      }
      return Err(
        bottom_err(CycleError, "cyclic reference involving `\{label}`", span?),
      )
    }
  }
  self.active_keys.push((scope_id, key))
  Ok(())
}

///|
fn Evaluator::leave_active(self : Evaluator) -> Unit {
  if !self.active_keys.is_empty() {
    ignore(self.active_keys.pop())
  }
}

///|
fn Evaluator::alloc_template_id(self : Evaluator) -> Int32 {
  let id = self.next_template_id
  self.next_template_id += 1
  id
}

///|
fn Evaluator::has_any_deferred_templates(self : Evaluator) -> Bool {
  !self.deferred_opt_templates.is_empty() ||
  !self.aliased_raw_patterns.is_empty()
}

///|
fn Evaluator::register_deferred_opt_id(
  self : Evaluator,
  fields : Array[DeferredOptField],
) -> Int32? {
  if fields.is_empty() {
    return None
  }
  let id = self.alloc_template_id()
  self.deferred_opt_templates.set(id, fields)
  Some(id)
}

///|
fn Evaluator::register_aliased_patterns_id(
  self : Evaluator,
  raw_patterns : Array[RawPattern],
) -> Int32? {
  let aliased : Array[RawPattern] = []
  for rp in raw_patterns {
    if rp.alias_name is Some(_) {
      aliased.push(rp)
    }
  }
  if aliased.is_empty() {
    return None
  }
  let id = self.alloc_template_id()
  self.aliased_raw_patterns.set(id, aliased)
  Some(id)
}

///|
fn Evaluator::find_deferred_opt(
  self : Evaluator,
  sv : StructValue,
) -> Array[DeferredOptField] {
  if sv.deferred_ids.is_empty() || self.deferred_opt_templates.is_empty() {
    return []
  }
  let merged : Array[DeferredOptField] = []
  for id in sv.deferred_ids {
    match self.deferred_opt_templates.get(id) {
      Some(fields) =>
        for df in fields {
          let mut found = false
          for j, existing in merged {
            if existing.kind == df.kind && existing.name == df.name {
              let entries = existing.entries.copy()
              for e in df.entries {
                entries.push(e)
              }
              merged[j] = { ..existing, entries, }
              found = true
              break
            }
          }
          if !found {
            merged.push(df)
          }
        }
      None => ()
    }
  }
  merged
}

///|
fn Evaluator::find_aliased_raw_patterns(
  self : Evaluator,
  sv : StructValue,
) -> Array[RawPattern] {
  if sv.deferred_ids.is_empty() || self.aliased_raw_patterns.is_empty() {
    return []
  }
  let out : Array[RawPattern] = []
  for id in sv.deferred_ids {
    match self.aliased_raw_patterns.get(id) {
      Some(rps) =>
        for rp in rps {
          out.push(rp)
        }
      None => ()
    }
  }
  out
}

///|
fn Evaluator::value_has_deferred(
  self : Evaluator,
  v : Value,
) -> Result[Bool, CueError] {
  if !self.has_any_deferred_templates() {
    return Ok(false)
  }
  let stack : Array[Value] = [v]
  while !stack.is_empty() {
    match self.budget.consume_step() {
      Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match stack.pop().unwrap() {
      Struct(s) => {
        if !s.deferred_ids.is_empty() {
          return Ok(true)
        }
        for f in s.fields {
          stack.push(f.value)
        }
        for p in s.patterns {
          stack.push(p.value_constraint)
        }
      }
      Disjunction(d) =>
        for item in d.items {
          stack.push(item.value)
        }
      List(l) => {
        for elem in l.elems {
          stack.push(elem)
        }
        match l.tail {
          Some(t) => stack.push(t)
          None => ()
        }
      }
      Constrained(inner, cs) => {
        stack.push(inner)
        for c in cs {
          match c {
            MatchN(count_c, pats) => {
              stack.push(count_c)
              for p in pats {
                stack.push(p)
              }
            }
            Builtin(_, _, args) =>
              for arg in args {
                stack.push(arg)
              }
          }
        }
      }
      _ => ()
    }
  }
  Ok(false)
}

///|
fn Evaluator::instantiate_aliased_pattern(
  self : Evaluator,
  rp : RawPattern,
  field_name : String,
) -> Value {
  let prev_pkg_id = self.current_pkg_id
  self.current_pkg_id = rp.owner_pkg_id
  let child = self.new_scope(Some(rp.decl_scope))
  match rp.alias_name {
    Some(alias_name) =>
      child.aliases.push({
        name: alias_name,
        target: ValueAlias(String(field_name)),
        state: Evaluated(String(field_name), None),
      })
    None => ()
  }
  let raw_val = self.eval_expr_in_scope(child, rp.value_expr)
  self.current_pkg_id = prev_pkg_id
  let inst_val = if rp.is_closed && !raw_val.is_bottom() {
    self.close_value_with_deferred(raw_val)
  } else {
    raw_val
  }
  if rp.owner_pkg_id != prev_pkg_id {
    match self.strip_hidden_fields(inst_val) {
      Ok(stripped) => stripped
      Err(ev) => ev
    }
  } else {
    inst_val
  }
}

///|
fn Evaluator::close_value_with_deferred(self : Evaluator, v : Value) -> Value {
  if self.aliased_raw_patterns.is_empty() {
    return close_value(v, self.budget)
  }
  match self.budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res = match v {
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.iteration_fields() {
        let closed_v = match f.kind {
          Regular => self.close_value_with_deferred(f.value)
          Def | Hidden | HiddenDef => f.value
        }
        match closed_v {
          Bottom(errs) if has_resource_limit_error(errs) => {
            self.budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_fields.push({ ..f, value: closed_v, })
      }
      let new_patterns : Array[PatternConstraint] = []
      for p in s.patterns {
        let closed_vc = self.close_value_with_deferred(p.value_constraint)
        match closed_vc {
          Bottom(errs) if has_resource_limit_error(errs) => {
            self.budget.leave_depth()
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
      let new_deferred_ids : Array[Int32] = []
      for id in s.deferred_ids {
        match self.aliased_raw_patterns.get(id) {
          Some(rps) => {
            let cloned : Array[RawPattern] = []
            for rp in rps {
              cloned.push({ ..rp, is_closed: true, })
            }
            let new_id = self.alloc_template_id()
            self.aliased_raw_patterns.set(new_id, cloned)
            new_deferred_ids.push(new_id)
          }
          None => new_deferred_ids.push(id)
        }
      }
      let dedup_pats = match
        dedup_patterns_preserving_deferred(new_patterns, self.budget) {
        Ok(ps) => ps
        Err(rl) => {
          self.budget.leave_depth()
          return Bottom([rl])
        }
      }
      Struct(
        StructValue::normalized(
          new_fields,
          dedup_pats,
          rules,
          s.allow_ellipsis,
          deferred_ids=new_deferred_ids,
        ).inherit_registration(s),
      )
    }
    List(l) => {
      let new_elems : Array[Value] = []
      for elem in l.elems {
        let closed_e = self.close_value_with_deferred(elem)
        match closed_e {
          Bottom(errs) if has_resource_limit_error(errs) => {
            self.budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_elems.push(closed_e)
      }
      let new_tail = match l.tail {
        Some(t) => {
          let closed_t = self.close_value_with_deferred(t)
          match closed_t {
            Bottom(errs) if has_resource_limit_error(errs) => {
              self.budget.leave_depth()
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
        let cv = self.close_value_with_deferred(item.value)
        match cv {
          Bottom(errs) if has_resource_limit_error(errs) => {
            self.budget.leave_depth()
            return Bottom(errs)
          }
          _ => ()
        }
        new_items.push({ ..item, value: cv, })
      }
      make_disjunction_with_flag(
        new_items,
        d.default_eliminated || has_any_default(d.items),
        self.budget,
      )
    }
    Constrained(inner, cs) => {
      let closed_inner = self.close_value_with_deferred(inner)
      match closed_inner {
        Bottom(errs) if has_resource_limit_error(errs) => {
          self.budget.leave_depth()
          return Bottom(errs)
        }
        _ => make_constrained(closed_inner, cs, self.budget)
      }
    }
    _ => v
  }
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::expand_deferred_on_struct(
  self : Evaluator,
  sv : StructValue,
) -> Value {
  let deferred = self.find_deferred_opt(sv)
  if deferred.is_empty() {
    return Struct(sv)
  }
  let fields = sv.iteration_fields().to_array()
  let remaining : Array[DeferredOptField] = []
  let mut errs : Array[CueError] = []
  let mut expanded_any = false
  for df in deferred {
    if df.owner_pkg_id != self.current_pkg_id &&
      (
        df.kind == @syntax.IdentKind::Hidden ||
        df.kind == @syntax.IdentKind::HiddenDef
      ) {
      continue
    }
    match find_field_index(fields, df.kind, df.name) {
      Some(fidx) if fields[fidx].constraint != Optional => {
        expanded_any = true
        match self.budget.consume_step() {
          Err(e) => return bottom_err(ResourceLimit, e.message())
          Ok(_) => ()
        }
        match self.budget.enter_depth() {
          Err(e) => return bottom_err(ResourceLimit, e.message())
          Ok(_) => ()
        }
        let prev_pkg_id = self.current_pkg_id
        self.current_pkg_id = df.owner_pkg_id
        let mut cval : Value = Top
        for entry in df.entries {
          let ev = match entry.payload {
            FieldExpr(expr) => self.eval_expr_in_scope(entry.scope, expr)
            FieldValue(value, _, _) => value
          }
          cval = self.unify_with_deferred(cval, ev)
          match cval {
            Bottom(cerrs) if has_resource_limit_error(cerrs) => {
              self.current_pkg_id = prev_pkg_id
              self.budget.leave_depth()
              return Bottom(cerrs)
            }
            _ => ()
          }
        }
        self.current_pkg_id = prev_pkg_id
        if df.owner_pkg_id != prev_pkg_id {
          match self.strip_hidden_fields(cval) {
            Err(ev) => {
              self.budget.leave_depth()
              return ev
            }
            Ok(stripped) => cval = stripped
          }
        }
        let expanded = self.unify_with_deferred(fields[fidx].value, cval)
        self.budget.leave_depth()
        match expanded {
          Bottom(ferrs) => {
            if has_resource_limit_error(ferrs) {
              return Bottom(ferrs)
            }
            for err in ferrs {
              errs = merge_errors(errs, [
                self.prefix_eval_failure_error(err, df.name),
              ])
            }
            fields[fidx] = { ..fields[fidx], value: expanded, }
          }
          _ => fields[fidx] = { ..fields[fidx], value: expanded, }
        }
      }
      _ => remaining.push(df)
    }
  }
  if !errs.is_empty() {
    return Bottom(errs)
  }
  if !expanded_any {
    return Struct(sv)
  }
  let next_ids : Array[Int32] = []
  for id in sv.deferred_ids {
    if self.aliased_raw_patterns.contains(id) {
      next_ids.push(id)
    }
  }
  match self.register_deferred_opt_id(remaining) {
    Some(new_id) => next_ids.push(new_id)
    None => ()
  }
  Struct(
    StructValue::normalized(
      fields,
      sv.patterns,
      sv.closed_rules,
      sv.allow_ellipsis,
      deferred_ids=next_ids,
    ).inherit_registration(sv),
  )
}

///|
fn Evaluator::unify_bare(self : Evaluator, a : Value, b : Value) -> Value {
  let v = self.with_eval_ctx(fn() {
    unify(a, b, self.budget, validator?=self.validator_resolver)
  })
  self.tag_unify_result(v)
  v
}

///|
fn Evaluator::tag_unify_result(self : Evaluator, v : Value) -> Unit {
  match v {
    Bottom(errs) =>
      for err in errs {
        if self.lookup_eval_failure(err) is None {
          let (cause, origin_operand) = eval_fallback_cause(err)
          ignore(self.record_error_failure(err, cause, origin_operand?))
        }
      }
    _ => ()
  }
}

///|
fn Evaluator::unify_with_deferred(
  self : Evaluator,
  a : Value,
  b : Value,
) -> Value {
  match (a, b) {
    (Bottom(_), _) | (_, Bottom(_)) => return self.unify_bare(a, b)
    (Top, v) | (v, Top) => return v
    _ => ()
  }
  if !self.has_any_deferred_templates() {
    return self.unify_bare(a, b)
  }
  let a_has = match self.value_has_deferred(a) {
    Err(limit_err) => return Bottom([limit_err])
    Ok(flag) => flag
  }
  let b_has = if a_has {
    false
  } else {
    match self.value_has_deferred(b) {
      Err(limit_err) => return Bottom([limit_err])
      Ok(flag) => flag
    }
  }
  if !a_has && !b_has {
    return self.unify_bare(a, b)
  }
  match (a, b) {
    (Disjunction(_), _) | (_, Disjunction(_)) => {
      match self.budget.enter_depth() {
        Err(e) => return bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      let left = as_disjuncts(a)
      let right = as_disjuncts(b)
      let limit = self.budget.limits().max_disjunction_branches
      if left.length() > 0 && right.length() > limit / left.length() {
        self.budget.leave_depth()
        let prod = left.length() * right.length()
        return bottom_err(
          ResourceLimit,
          LimitError::DisjunctionBranchesExceeded(prod, limit).message(),
        )
      }
      let left_has_def = value_had_defaults(a)
      let right_has_def = value_had_defaults(b)
      let any_def = left_has_def || right_has_def
      let results : Array[Disjunct] = []
      for l in left {
        for r in right {
          let (unified, trapped) = self.budget.with_matcher_fatal_trap(fn() {
            self.unify_with_deferred(l.value, r.value)
          })
          if !trapped.is_empty() {
            let fatal = pick_trapped_fatal(trapped)
            self.budget.record_matcher_fatal(fatal)
            self.budget.leave_depth()
            return Bottom(fatal)
          }
          match unified {
            Bottom(errs) if has_resource_limit_error(errs) => {
              self.budget.leave_depth()
              return Bottom(errs)
            }
            _ => ()
          }
          let is_def = any_def &&
            (!left_has_def || l.is_default) &&
            (!right_has_def || r.is_default)
          results.push({ value: unified, is_default: is_def, })
        }
      }
      self.budget.leave_depth()
      make_disjunction_with_flag(results, any_def, self.budget)
    }
    (Constrained(va, ca), Constrained(vb, cb)) => {
      match self.budget.enter_depth() {
        Err(e) => return bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      let combined : Array[ValidatorConstraint] = []
      for c in ca {
        combined.push(c)
      }
      for c in cb {
        combined.push(c)
      }
      let uv = self.unify_with_deferred(va, vb)
      self.budget.leave_depth()
      make_constrained(uv, combined, self.budget)
    }
    (Constrained(va, ca), other) => {
      match self.budget.enter_depth() {
        Err(e) => return bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      let uv = self.unify_with_deferred(va, other)
      self.budget.leave_depth()
      make_constrained(uv, ca, self.budget)
    }
    (other, Constrained(vb, cb)) => {
      match self.budget.enter_depth() {
        Err(e) => return bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      let uv = self.unify_with_deferred(other, vb)
      self.budget.leave_depth()
      make_constrained(uv, cb, self.budget)
    }
    (Struct(sa), Struct(sb)) => {
      let base = self.unify_bare(Struct(sa), Struct(sb))
      let res_s = match base {
        Struct(s) => s
        _ => return base
      }
      let fields = res_s.fields.copy()
      let mut errs : Array[CueError] = []
      for i, f in fields {
        match
          (
            find_field_index(sa.fields, f.kind, f.name),
            find_field_index(sb.fields, f.kind, f.name),
          ) {
          (Some(ia), Some(ib)) => {
            let va = sa.fields[ia].value
            let vb = sb.fields[ib].value
            let va_def = match self.value_has_deferred(va) {
              Err(limit_err) => return Bottom([limit_err])
              Ok(flag) => flag
            }
            let vb_def = if va_def {
              false
            } else {
              match self.value_has_deferred(vb) {
                Err(limit_err) => return Bottom([limit_err])
                Ok(flag) => flag
              }
            }
            if va_def || vb_def {
              match self.budget.enter_depth() {
                Err(e) => return bottom_err(ResourceLimit, e.message())
                Ok(_) => ()
              }
              let uv = if f.constraint == Optional {
                let (inner_uv, trapped) = self.budget.with_matcher_fatal_trap(fn() {
                  self.unify_with_deferred(va, vb)
                })
                self.budget.mark_deferred_matcher_fatal(inner_uv, trapped)
              } else {
                self.unify_with_deferred(va, vb)
              }
              self.budget.leave_depth()
              match uv {
                Bottom(ferrs) => {
                  if has_resource_limit_error(ferrs) {
                    return Bottom(ferrs)
                  }
                  if f.constraint != Optional {
                    match
                      self.budget.replay_deferred_matcher_fatal_prefixed(
                        ferrs,
                        f.name,
                      ) {
                      Some(rl) => return Bottom([rl])
                      None => ()
                    }
                    if !is_def_incomplete_only(f.kind, ferrs) {
                      for err in ferrs {
                        errs = merge_errors(errs, [
                          self.prefix_eval_failure_error(err, f.name),
                        ])
                      }
                    }
                  }
                  fields[i] = { ..f, value: uv, }
                }
                _ => fields[i] = { ..f, value: uv, }
              }
            }
          }
          _ => ()
        }
      }
      if !errs.is_empty() {
        return Bottom(errs)
      }
      let aliased_raw = self.find_aliased_raw_patterns(res_s)
      for i, f in fields {
        if f.kind != Regular {
          continue
        }
        let mut cur_val = f.value
        let mut changed = false
        for pat in res_s.patterns {
          if has_matching_raw_aliased_pattern(aliased_raw, pat) {
            continue
          }
          let pat_has_def = match
            self.value_has_deferred(pat.value_constraint) {
            Err(limit_err) => return Bottom([limit_err])
            Ok(flag) => flag
          }
          if !pat_has_def {
            continue
          }
          match
            key_matches(
              pat.key_constraint,
              f.name,
              self.budget,
              validator?=self.validator_resolver,
            ) {
            Err(limit_err) => return Bottom([limit_err])
            Ok(true) => {
              match self.budget.enter_depth() {
                Err(e) => return bottom_err(ResourceLimit, e.message())
                Ok(_) => ()
              }
              cur_val = if f.constraint == Optional {
                let (inner_uv, trapped) = self.budget.with_matcher_fatal_trap(fn() {
                  self.unify_with_deferred(cur_val, pat.value_constraint)
                })
                self.budget.mark_deferred_matcher_fatal(inner_uv, trapped)
              } else {
                self.unify_with_deferred(cur_val, pat.value_constraint)
              }
              self.budget.leave_depth()
              changed = true
              match cur_val {
                Bottom(ferrs) if has_resource_limit_error(ferrs) =>
                  return Bottom(ferrs)
                _ => ()
              }
            }
            Ok(false) => ()
          }
        }
        for rp in aliased_raw {
          if rp.alias_name is Some(_) {
            match
              key_matches(
                rp.key_constraint,
                f.name,
                self.budget,
                validator?=self.validator_resolver,
              ) {
              Err(limit_err) => return Bottom([limit_err])
              Ok(true) => {
                match self.budget.enter_depth() {
                  Err(e) => return bottom_err(ResourceLimit, e.message())
                  Ok(_) => ()
                }
                cur_val = if f.constraint == Optional {
                  let (inner_uv, trapped) = self.budget.with_matcher_fatal_trap(fn() {
                      let inst_val = self.instantiate_aliased_pattern(
                        rp,
                        f.name,
                      )
                      self.unify_with_deferred(cur_val, inst_val)
                    },
                  )
                  self.budget.mark_deferred_matcher_fatal(inner_uv, trapped)
                } else {
                  let inst_val = self.instantiate_aliased_pattern(rp, f.name)
                  self.unify_with_deferred(cur_val, inst_val)
                }
                self.budget.leave_depth()
                changed = true
                match cur_val {
                  Bottom(ferrs) if has_resource_limit_error(ferrs) =>
                    return Bottom(ferrs)
                  _ => ()
                }
              }
              Ok(false) => ()
            }
          }
        }
        if changed {
          match cur_val {
            Bottom(ferrs) => {
              if f.constraint != Optional {
                match
                  self.budget.replay_deferred_matcher_fatal_prefixed(
                    ferrs,
                    f.name,
                  ) {
                  Some(rl) => return Bottom([rl])
                  None => ()
                }
                for err in ferrs {
                  errs = merge_errors(errs, [
                    self.prefix_eval_failure_error(err, f.name),
                  ])
                }
              }
              fields[i] = { ..f, value: cur_val, }
            }
            _ => fields[i] = { ..f, value: cur_val, }
          }
        }
      }
      if !errs.is_empty() {
        return Bottom(errs)
      }
      let next_s : StructValue = { ..res_s, fields, }
      self.expand_deferred_on_struct(next_s)
    }
    (List(la), List(lb)) => {
      let base = self.unify_bare(a, b)
      let rl = match base {
        List(l) => l
        _ => return base
      }
      let elems = rl.elems.copy()
      let mut errs : Array[CueError] = []
      for i in 0..<elems.length() {
        let va = if i < la.elems.length() {
          la.elems[i]
        } else {
          la.tail.unwrap_or(Top)
        }
        let vb = if i < lb.elems.length() {
          lb.elems[i]
        } else {
          lb.tail.unwrap_or(Top)
        }
        let va_def = match self.value_has_deferred(va) {
          Err(limit_err) => return Bottom([limit_err])
          Ok(flag) => flag
        }
        let vb_def = if va_def {
          false
        } else {
          match self.value_has_deferred(vb) {
            Err(limit_err) => return Bottom([limit_err])
            Ok(flag) => flag
          }
        }
        if va_def || vb_def {
          match self.budget.enter_depth() {
            Err(e) => return bottom_err(ResourceLimit, e.message())
            Ok(_) => ()
          }
          let uv = self.unify_with_deferred(va, vb)
          self.budget.leave_depth()
          match uv {
            Bottom(eerrs) => {
              if has_resource_limit_error(eerrs) {
                return Bottom(eerrs)
              }
              let seg = i.to_string()
              match
                self.budget.replay_deferred_matcher_fatal_prefixed(eerrs, seg) {
                Some(rl) => return Bottom([rl])
                None => ()
              }
              for err in eerrs {
                errs = merge_errors(errs, [
                  self.prefix_eval_failure_error(err, seg),
                ])
              }
            }
            _ => elems[i] = uv
          }
        }
      }
      if !errs.is_empty() {
        return Bottom(errs)
      }
      let tail = match (la.tail, lb.tail) {
        (Some(ta), Some(tb)) => {
          let ta_def = match self.value_has_deferred(ta) {
            Err(limit_err) => return Bottom([limit_err])
            Ok(flag) => flag
          }
          let tb_def = if ta_def {
            false
          } else {
            match self.value_has_deferred(tb) {
              Err(limit_err) => return Bottom([limit_err])
              Ok(flag) => flag
            }
          }
          if ta_def || tb_def {
            match self.budget.enter_depth() {
              Err(e) => return bottom_err(ResourceLimit, e.message())
              Ok(_) => ()
            }
            let (ut, trapped) = self.budget.with_matcher_fatal_trap(fn() {
              self.unify_with_deferred(ta, tb)
            })
            self.budget.leave_depth()
            let marked = self.budget.mark_deferred_matcher_fatal(ut, trapped)
            match marked {
              Bottom(terrs) if has_resource_limit_error(terrs) =>
                return Bottom(terrs)
              _ => Some(marked)
            }
          } else {
            rl.tail
          }
        }
        _ => rl.tail
      }
      List({ elems, tail, })
    }
    _ => self.unify_bare(a, b)
  }
}

///|
fn utf8_byte_len(s : String) -> Int64 {
  let mut total : Int64 = 0L
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7F {
      total += 1L
    } else if code <= 0x7FF {
      total += 2L
    } else if code <= 0xFFFF {
      total += 3L
    } else {
      total += 4L
    }
  }
  total
}

///|
fn add_utf8_bytes_bounded(
  running_total : Int64,
  s : String,
  limit : Int64,
) -> Int64 {
  let mut total = running_total
  if limit < 0L || total > limit {
    return total
  }
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7F {
      total += 1L
    } else if code <= 0x7FF {
      total += 2L
    } else if code <= 0xFFFF {
      total += 3L
    } else {
      total += 4L
    }
    if total > limit {
      return total
    }
  }
  total
}

///|
fn check_output_bytes_i64(
  total_bytes : Int64,
  max_bytes : Int32,
  span : @syntax.Span,
) -> Value? {
  let max_i64 = max_bytes.to_int64()
  if max_i64 < 0L || total_bytes > max_i64 {
    let msg = if total_bytes <= 2147483647L {
      LimitError::OutputBytesExceeded(total_bytes.to_int(), max_bytes).message()
    } else {
      "output size (>2147483647 bytes) exceeds limit (\{max_bytes} bytes)"
    }
    Some(bottom_err(ResourceLimit, msg, span~))
  } else {
    None
  }
}

///|
fn encode_utf8_bytes(s : String, out : Array[Byte]) -> Unit {
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7F {
      out.push(code.to_byte())
    } else if code <= 0x7FF {
      out.push((0xC0 | (code >> 6)).to_byte())
      out.push((0x80 | (code & 0x3F)).to_byte())
    } else if code <= 0xFFFF {
      out.push((0xE0 | (code >> 12)).to_byte())
      out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (code & 0x3F)).to_byte())
    } else {
      out.push((0xF0 | (code >> 18)).to_byte())
      out.push((0x80 | ((code >> 12) & 0x3F)).to_byte())
      out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
      out.push((0x80 | (code & 0x3F)).to_byte())
    }
  }
}

///|
fn bigint_to_decimal_bounded(
  n : BigInt,
  budget : EvalBudget,
  span : @syntax.Span,
) -> Result[Decimal, Value] {
  match check_bigint_bits(n.bit_length().to_int64(), budget, span) {
    Err(v) => Err(v)
    Ok(_) =>
      match Decimal::from_bigint(n) {
        Ok(d) => Ok(d)
        Err(msg) => Err(bottom_err(InvalidOp, msg, span~))
      }
  }
}

///|
fn eval_decimal_result(
  res : Result[Decimal, String],
  span : @syntax.Span,
) -> Value {
  match res {
    Ok(d) => Float(d)
    Err(msg) => bottom_err(InvalidOp, msg, span~)
  }
}

///|
fn bigint_to_nonneg_int(n : BigInt, max_val : Int32) -> Int32? {
  let zero = BigInt::from_int(0)
  if n < zero || n > BigInt::from_int(max_val) {
    None
  } else {
    Some(n.to_int())
  }
}

///|
fn check_bigint_bits(
  bits : Int64,
  budget : EvalBudget,
  span : @syntax.Span,
) -> Result[Unit, Value] {
  let limit_bytes = budget.limits().max_output_bytes
  let max_bits = limit_bytes.to_int64() * 8L
  if bits > max_bits {
    let est_bytes = (bits + 7L) / 8L
    let actual = if est_bytes > 2_147_483_647L {
      2_147_483_647
    } else {
      est_bytes.to_int()
    }
    Err(
      bottom_err(
        ResourceLimit,
        LimitError::OutputBytesExceeded(actual, limit_bytes).message(),
        span~,
      ),
    )
  } else {
    Ok(())
  }
}

///|
fn int_quo_rem(
  a : BigInt,
  b : BigInt,
  span : @syntax.Span?,
) -> Result[(BigInt, BigInt), Value] {
  if b.is_zero() {
    return Err(bottom_err(InvalidOp, "division by zero", span?))
  }
  let zero = BigInt::from_int(0)
  let a_neg = a < zero
  let b_neg = b < zero
  let ua = if a_neg { -a } else { a }
  let ub = if b_neg { -b } else { b }
  let uq = ua / ub
  let ur = ua % ub
  let q = if a_neg != b_neg { -uq } else { uq }
  let r = if a_neg { -ur } else { ur }
  Ok((q, r))
}

///|
fn int_div_mod(
  a : BigInt,
  b : BigInt,
  span : @syntax.Span?,
) -> Result[(BigInt, BigInt), Value] {
  let (q0, r0) = match int_quo_rem(a, b, span) {
    Ok(pair) => pair
    Err(v) => return Err(v)
  }
  let zero = BigInt::from_int(0)
  let one = BigInt::from_int(1)
  if r0 < zero {
    if b > zero {
      Ok((q0 - one, r0 + b))
    } else {
      Ok((q0 + one, r0 - b))
    }
  } else {
    Ok((q0, r0))
  }
}

///|
fn field_active_key(kind : @syntax.IdentKind, name : String) -> String {
  let prefix = match kind {
    Regular => "R:"
    Def => "D:"
    Hidden => "H:"
    HiddenDef => "HD:"
  }
  prefix + name
}

///|
fn unwrap_constrained(v : Value) -> Value {
  let mut cur = v
  while cur is Constrained(inner, _) {
    cur = inner
  }
  cur
}

///|
fn Evaluator::resolve_for_op(self : Evaluator, v : Value) -> Value {
  unwrap_constrained(
    self.with_eval_ctx(fn() {
      resolve_default_impl(v, self.budget, validator?=self.validator_resolver, unify_fn=fn(
        a,
        b,
      ) {
        self.unify_with_deferred(a, b)
      })
    }),
  )
}

///|
fn is_concrete_value(v : Value) -> Bool {
  match v {
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => true
    List(l) => l.tail is None
    Struct(_) => true
    Constrained(inner, _) => is_concrete_value(inner)
    _ => false
  }
}

///|
fn syntax_error_to_bottom(err : @syntax.SyntaxError) -> Value {
  bottom_err(SyntaxError, err.message(), span=err.span())
}

///|
fn import_alias_name(spec : @syntax.ImportSpec) -> String {
  match spec.alias_name {
    Some(a) => a
    None => {
      let mut last_slash = -1
      let chars = spec.path.to_array()
      for i, ch in chars {
        if ch == '/' {
          last_slash = i
        }
      }
      let start = last_slash + 1
      let buf = StringBuilder()
      for i in start..<chars.length() {
        if chars[i] == ':' {
          buf.reset()
        } else {
          buf.write_char(chars[i])
        }
      }
      buf.to_string()
    }
  }
}

///|
fn last_path_segment(import_path : String) -> String {
  let chars = import_path.to_array()
  let mut last_slash = -1
  for i, ch in chars {
    if ch == '/' {
      last_slash = i
    }
  }
  let buf = StringBuilder()
  for i in (last_slash + 1)..<chars.length() {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn saturate_ast_inc(limit : Int32) -> Int32 {
  if limit == 2147483647 {
    2147483647
  } else {
    limit + 1
  }
}

///|
fn check_package_ast_budget_count(
  deps : Array[PackageUnit],
  files : Array[@syntax.File],
  expr : @syntax.Expr?,
  max_nodes : Int32,
) -> Result[Int32, Value] {
  let mut total_nodes = 0
  let count_file = fn(file : @syntax.File) -> Result[Unit, Value] {
    let remaining = if total_nodes >= max_nodes {
      0
    } else {
      max_nodes - total_nodes
    }
    match count_file_ast_nodes(file, remaining) {
      Err(_) =>
        Err(
          bottom_err(
            ResourceLimit,
            LimitError::AstNodesExceeded(saturate_ast_inc(max_nodes), max_nodes).message(),
          ),
        )
      Ok(n) => {
        total_nodes += n
        Ok(())
      }
    }
  }
  for dep in deps {
    for file in dep.files {
      match count_file(file) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
    }
  }
  for file in files {
    match count_file(file) {
      Err(v) => return Err(v)
      Ok(_) => ()
    }
  }
  match expr {
    Some(e) => {
      let remaining = if total_nodes >= max_nodes {
        0
      } else {
        max_nodes - total_nodes
      }
      match count_expr_ast_nodes(e, remaining) {
        Err(_) =>
          return Err(
            bottom_err(
              ResourceLimit,
              LimitError::AstNodesExceeded(
                saturate_ast_inc(max_nodes),
                max_nodes,
              ).message(),
            ),
          )
        Ok(n) => total_nodes += n
      }
    }
    None => ()
  }
  Ok(total_nodes)
}

///|
fn Evaluator::strip_hidden_fields(
  self : Evaluator,
  val : Value,
) -> Result[Value, Value] {
  let budget = self.budget
  match budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Value, Value] = match val {
    Struct(s) => {
      let new_fields : Array[StructField] = []
      let new_patterns : Array[PatternConstraint] = []
      let mut err_v : Value? = None
      for f in s.fields {
        if f.kind == @syntax.IdentKind::Hidden ||
          f.kind == @syntax.IdentKind::HiddenDef {
          continue
        }
        match self.strip_hidden_fields(f.value) {
          Err(ev) => {
            err_v = Some(ev)
            break
          }
          Ok(nv) => new_fields.push({ ..f, value: nv, })
        }
      }
      if err_v is None {
        for pat in s.patterns {
          let new_kc = match self.strip_hidden_fields(pat.key_constraint) {
            Err(ev) => {
              err_v = Some(ev)
              break
            }
            Ok(nk) => nk
          }
          let new_vc = match self.strip_hidden_fields(pat.value_constraint) {
            Err(ev) => {
              err_v = Some(ev)
              break
            }
            Ok(nv) => nv
          }
          new_patterns.push({
            ..pat,
            key_constraint: new_kc,
            value_constraint: new_vc,
          })
        }
      }
      match err_v {
        Some(ev) => Err(ev)
        None => {
          let out = { ..s, fields: new_fields, patterns: new_patterns, }
          let removed = new_fields.length() != s.fields.length()
          let projected = if !removed {
            out
          } else {
            let visible = []
            for f in s.iteration_fields() {
              if f.kind != Hidden && f.kind != HiddenDef {
                visible.push((f.kind, f.name))
              }
            }
            out.observe_as(visible)
          }
          if s.iteration_order.registration is Some(arcs) {
            let iter = {
              indices: projected.iteration_order.indices,
              registration: Some(arcs.without_hidden()),
            }
            Ok(Struct({ ..projected, iteration_order: iter, }))
          } else {
            Ok(Struct(projected))
          }
        }
      }
    }
    List(l) => {
      let new_elems : Array[Value] = []
      let mut err_v : Value? = None
      for elem in l.elems {
        match self.strip_hidden_fields(elem) {
          Err(ev) => {
            err_v = Some(ev)
            break
          }
          Ok(nv) => new_elems.push(nv)
        }
      }
      match err_v {
        Some(ev) => Err(ev)
        None =>
          match l.tail {
            None => Ok(List({ elems: new_elems, tail: None, }))
            Some(t) =>
              match self.strip_hidden_fields(t) {
                Err(ev) => Err(ev)
                Ok(nt) => Ok(List({ elems: new_elems, tail: Some(nt), }))
              }
          }
      }
    }
    Disjunction(d) => {
      let new_items : Array[Disjunct] = []
      let mut err_v : Value? = None
      for item in d.items {
        match self.strip_hidden_fields(item.value) {
          Err(ev) => {
            err_v = Some(ev)
            break
          }
          Ok(nv) => new_items.push({ ..item, value: nv, })
        }
      }
      match err_v {
        Some(ev) => Err(ev)
        None => Ok(Disjunction({ ..d, items: new_items, }))
      }
    }
    Constrained(inner, cs) =>
      match self.strip_hidden_fields(inner) {
        Err(ev) => Err(ev)
        Ok(new_inner) => Ok(Constrained(new_inner, cs))
      }
    _ => Ok(val)
  }
  budget.leave_depth()
  res
}

///|
fn Evaluator::preload_package_deps(
  self : Evaluator,
  deps : Array[PackageUnit],
  tags : Map[String, String?],
) -> Result[Unit, Value] {
  for i, dep in deps {
    self.current_pkg_id = i + 1
    let mut plan_source_files : Array[@syntax.File] = []
    let raw_val = if dep.files.is_empty() {
      Struct(StructValue::normalized([], [], [], false))
    } else {
      let eff_dep_files = match
        rewrite_files_with_tags(dep.files, tags, self.budget) {
        Ok(fs) => fs
        Err(err) => {
          self.current_pkg_id = 0
          return Err(Bottom([err]))
        }
      }
      plan_source_files = eff_dep_files
      self.eval_files_impl(eff_dep_files)
    }
    let checked = self.validate_determined_in_eval(raw_val)
    let errs = filter_determined_errors(collect_errors(checked))
    if !errs.is_empty() {
      self.current_pkg_id = 0
      return Err(Bottom(errs))
    }
    let stripped = match self.strip_hidden_fields(checked) {
      Err(ev) => {
        self.current_pkg_id = 0
        return Err(ev)
      }
      Ok(sv) => sv
    }
    let canon_key = "\{dep.import_path}:\{dep.pkg_name}"
    self.imported_packages.set(canon_key, stripped)
    let alias_install = !dep.import_path.contains(":") &&
      !dep.import_path.is_empty() &&
      dep.pkg_name == last_path_segment(dep.import_path)
    if alias_install {
      self.imported_packages.set(dep.import_path, stripped)
    }
    if plan_source_files.length() == 1 &&
      plan_source_files[0].imports.is_empty() &&
      plan_decls_compatible(plan_source_files[0].decls) {
      let tscope = self.new_scope(None)
      let scoped : Array[ScopedDecl] = []
      let cursor : Ref[Int32] = { val: 0, }
      register_decls_scoped(
        ev=Some(self),
        tscope,
        tscope,
        plan_source_files[0].decls,
        scoped,
        true,
        cursor,
      )
      let embeds_ok = match
        self.plan_decls_embeds_supported(
          Some(tscope),
          plan_source_files[0].decls,
          [],
        ) {
        Ok(flag) => flag
        Err(v) => {
          self.current_pkg_id = 0
          return Err(v)
        }
      }
      if embeds_ok {
        match
          self.plan_from_struct_decls(
            plan_source_files[0].decls,
            Some(tscope),
            i + 1,
          ) {
          Ok(pid) => {
            self.imported_plan_scopes.set(canon_key, tscope)
            self.imported_plan_roots.set(canon_key, pid)
            if alias_install {
              self.imported_plan_scopes.set(dep.import_path, tscope)
              self.imported_plan_roots.set(dep.import_path, pid)
            }
          }
          Err(v) => {
            self.current_pkg_id = 0
            return Err(v)
          }
        }
      }
    }
  }
  self.current_pkg_id = 0
  Ok(())
}

///|
/// Stateful schema evaluation session retaining the originating `Evaluator`
/// context (deferred recursive optional-field templates and aliased pattern
/// bindings), cumulative AST node count, and shared `EvalBudget`.
struct SchemaSession {
  ev : Evaluator
  schema : Value
  ast_nodes_used : Int32
  schema_plan : Int32?
  schema_scope : Scope?
}

///|
fn build_schema_session(
  files : Array[@syntax.File],
  expr : @syntax.Expr?,
  config : EvalConfig,
  budget : EvalBudget,
) -> SchemaSession {
  let ev = Evaluator::new_with_config_and_budget(config, budget)
  let ast_nodes_used = match
    check_package_ast_budget_count(
      config.package_deps,
      files,
      expr,
      budget.limits().max_ast_nodes,
    ) {
    Err(v) =>
      return {
        ev,
        schema: v,
        ast_nodes_used: 0,
        schema_plan: None,
        schema_scope: None,
      }
    Ok(n) => n
  }
  match ev.preload_package_deps(config.package_deps, config.tags) {
    Err(v) =>
      return {
        ev,
        schema: v,
        ast_nodes_used,
        schema_plan: None,
        schema_scope: None,
      }
    Ok(_) => ()
  }
  let mut plan_files : Array[@syntax.File] = []
  let schema : Value = match expr {
    Some(e) => {
      let eff_files = match
        rewrite_files_with_tags(files, config.tags, ev.budget) {
        Ok(fs) => fs
        Err(err) =>
          return {
            ev,
            schema: Bottom([err]),
            ast_nodes_used,
            schema_plan: None,
            schema_scope: None,
          }
      }
      ev.eval_files_expr_impl(eff_files, e)
    }
    None =>
      if files.is_empty() {
        Struct(StructValue::normalized([], [], [], false))
      } else {
        let eff_files = match
          rewrite_files_with_tags(files, config.tags, ev.budget) {
          Ok(fs) => fs
          Err(err) =>
            return {
              ev,
              schema: Bottom([err]),
              ast_nodes_used,
              schema_plan: None,
              schema_scope: None,
            }
        }
        plan_files = eff_files
        if eff_files.length() == 1 {
          let scope = ev.new_scope(None)
          match ev.register_file_imports(scope, eff_files[0]) {
            Err(v) => v
            Ok(_) =>
              ev.eval_struct_decls_in_scope(scope, eff_files[0].decls, None)
          }
        } else {
          ev.eval_files_impl(eff_files)
        }
      }
  }
  let mut schema_plan : Int32? = None
  let mut schema_scope : Scope? = None
  if plan_files.length() == 1 &&
    plan_files[0].imports.is_empty() &&
    plan_decls_compatible(plan_files[0].decls) {
    let tscope = ev.new_scope(None)
    let scoped : Array[ScopedDecl] = []
    let cursor : Ref[Int32] = { val: 0, }
    register_decls_scoped(
      tscope,
      tscope,
      plan_files[0].decls,
      scoped,
      true,
      cursor,
    )
    let embeds_ok = match
      ev.plan_decls_embeds_supported(Some(tscope), plan_files[0].decls, []) {
      Ok(flag) => flag
      Err(v) =>
        return {
          ev,
          schema: v,
          ast_nodes_used,
          schema_plan: None,
          schema_scope: None,
        }
    }
    if embeds_ok {
      match ev.plan_from_struct_decls(plan_files[0].decls, Some(tscope), 0) {
        Ok(pid) => {
          schema_plan = Some(pid)
          schema_scope = Some(tscope)
        }
        Err(v) =>
          return {
            ev,
            schema: v,
            ast_nodes_used,
            schema_plan: None,
            schema_scope: None,
          }
      }
    }
  }
  { ev, schema, ast_nodes_used, schema_plan, schema_scope, }
}

///|
/// Creates a `SchemaSession` by evaluating multiple `@syntax.File` ASTs in a
/// shared package scope with `config` and optional shared `budget`.
pub fn SchemaSession::from_files(
  files : Array[@syntax.File],
  config : EvalConfig,
  budget? : EvalBudget,
) -> SchemaSession {
  let eff_budget = budget.unwrap_or(EvalBudget::new(config.limits))
  build_schema_session(files, None, config, eff_budget)
}

///|
/// Creates a `SchemaSession` by evaluating a single `@syntax.File` AST with
/// `config` and optional shared `budget`.
pub fn SchemaSession::from_file(
  file : @syntax.File,
  config : EvalConfig,
  budget? : EvalBudget,
) -> SchemaSession {
  SchemaSession::from_files([file], config, budget?)
}

///|
/// Creates a `SchemaSession` by evaluating `expr` inside the shared package
/// scope of `files` with `config` and optional shared `budget`.
pub fn SchemaSession::from_files_expr(
  files : Array[@syntax.File],
  expr : @syntax.Expr,
  config : EvalConfig,
  budget? : EvalBudget,
) -> SchemaSession {
  let eff_budget = budget.unwrap_or(EvalBudget::new(config.limits))
  build_schema_session(files, Some(expr), config, eff_budget)
}

///|
fn Evaluator::snapshot_max_depth(self : Evaluator) -> Int32 {
  let md = self.budget.limits().max_depth
  if md < 1024 {
    1024
  } else if md > 2147483647 - 64 {
    2147483647
  } else {
    md + 64
  }
}

///|
/// Returns a deeply detached snapshot of the schema `Value` held by this session.
pub fn SchemaSession::value(self : SchemaSession) -> Value {
  clone_value_detached(
    self.schema,
    self.ev.snapshot_max_depth(),
    self.ev.budget.limits().max_eval_steps,
  )
}

///|
/// Returns the `EvalBudget` shared by this session.
pub fn SchemaSession::budget(self : SchemaSession) -> EvalBudget {
  self.ev.budget
}

///|
fn Evaluator::validate_determined_in_eval(
  self : Evaluator,
  val : Value,
) -> Value {
  self.with_eval_ctx(fn() {
    validate_determined_constraints_impl(
      val,
      self.budget,
      validator?=self.validator_resolver,
    )
  })
}

///|
fn Evaluator::resolve_default_in_eval(
  self : Evaluator,
  val : Value,
  final_projection~ : Bool = false,
) -> Value {
  self.with_eval_ctx(fn() {
    resolve_default_impl(
      val,
      self.budget,
      final_projection~,
      validator?=self.validator_resolver,
      unify_fn=fn(a, b) { self.unify_with_deferred(a, b) },
    )
  })
}

///|
fn Evaluator::strip_validated_constraints_in_eval(
  self : Evaluator,
  val : Value,
) -> Result[Value, Array[CueError]] {
  match self.budget.consume_step() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let res : Result[Value, Array[CueError]] = match val {
    Constrained(inner, cs) =>
      match self.strip_validated_constraints_in_eval(inner) {
        Err(errs) => Err(errs)
        Ok(inner2) =>
          match is_deeply_concrete(inner2, self.budget) {
            Err(rl) => Err([rl])
            Ok(false) => Ok(Constrained(inner2, cs))
            Ok(true) =>
              match
                self.with_eval_ctx(fn() {
                  validate_matchn_value_impl(
                    inner2,
                    cs,
                    self.budget,
                    validator?=self.validator_resolver,
                    unify_fn=fn(a, b) { self.unify_with_deferred(a, b) },
                  )
                }) {
                Ok(_) => Ok(inner2)
                Err(errs) =>
                  if has_resource_limit_error(errs) {
                    Err(errs)
                  } else {
                    match extract_match_fatal_errors(errs) {
                      Some(fatal) => Err(fatal)
                      None => Ok(Constrained(inner2, cs))
                    }
                  }
              }
          }
      }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      let mut err_opt : Array[CueError]? = None
      for f in s.fields {
        match f.kind {
          Def | HiddenDef => new_fields.push(f)
          Regular | Hidden =>
            match f.constraint {
              Optional | Required => new_fields.push(f)
              Normal =>
                match self.strip_validated_constraints_in_eval(f.value) {
                  Err(errs) => {
                    err_opt = Some(errs)
                    break
                  }
                  Ok(sv) => new_fields.push({ ..f, value: sv, })
                }
            }
        }
      }
      match err_opt {
        Some(errs) => Err(errs)
        None => Ok(Struct({ ..s, fields: new_fields, }))
      }
    }
    List(l) => {
      let new_elems : Array[Value] = []
      let mut err_opt : Array[CueError]? = None
      for elem in l.elems {
        match self.strip_validated_constraints_in_eval(elem) {
          Err(errs) => {
            err_opt = Some(errs)
            break
          }
          Ok(se) => new_elems.push(se)
        }
      }
      match err_opt {
        Some(errs) => Err(errs)
        None => Ok(List({ elems: new_elems, tail: l.tail, }))
      }
    }
    _ => Ok(val)
  }
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::resolve_for_concrete_rec(
  self : Evaluator,
  val : Value,
) -> (Value, Bool) {
  match self.budget.consume_step() {
    Err(e) => return (bottom_err(ResourceLimit, e.message()), false)
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return (bottom_err(ResourceLimit, e.message()), false)
    Ok(_) => ()
  }
  let scan_depth = resource_scan_depth(self.budget)
  let scan_val = fn(v : Value) -> Value? {
    match
      check_resource_scan(
        scan_resource_limit(v, RESOURCE_SCAN_MAX_VISITS, scan_depth),
        "resource limit scan exhausted while inspecting value",
      ) {
      Some(rl) => Some(Bottom([rl]))
      None => None
    }
  }
  let result : (Value, Bool) = match val {
    Bottom(_) => (val, false)
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => (val, true)
    Top | BoolKind | NumKind(_) | StringKind(_, _) | BytesKind(_) =>
      (val, false)
    Disjunction(d) => {
      let mut rl_opt : Value? = None
      for item in d.items {
        match scan_val(item.value) {
          Some(rl_v) => {
            rl_opt = Some(rl_v)
            break
          }
          None => ()
        }
      }
      match rl_opt {
        Some(rl_v) => (rl_v, false)
        None =>
          if d.items.length() == 1 {
            self.resolve_for_concrete_rec(d.items[0].value)
          } else {
            let mut first_opt : Value? = None
            let mut all_equal = true
            let mut fatal_errs : Array[CueError]? = None
            for item in d.items {
              match self.strip_validated_constraints_in_eval(item.value) {
                Err(errs) => {
                  fatal_errs = Some(errs)
                  break
                }
                Ok(Bottom(_)) => {
                  all_equal = false
                  break
                }
                Ok(sv) =>
                  match first_opt {
                    None => first_opt = Some(sv)
                    Some(first) =>
                      if sv != first {
                        all_equal = false
                        break
                      }
                  }
              }
            }
            match fatal_errs {
              Some(errs) => (Bottom(errs), false)
              None =>
                match (all_equal, first_opt) {
                  (true, Some(first)) => self.resolve_for_concrete_rec(first)
                  _ => (val, false)
                }
            }
          }
      }
    }
    Constrained(inner, cs) =>
      match
        check_resource_scan(
          scan_constraints_resource_limit(
            cs,
            RESOURCE_SCAN_MAX_VISITS,
            scan_depth,
          ),
          "resource limit scan exhausted while inspecting validator constraints",
        ) {
        Some(rl) => (Bottom([rl]), false)
        None =>
          match inner {
            Top => (val, false)
            _ => {
              let (cv, ok) = self.resolve_for_concrete_rec(inner)
              if !ok {
                match cv {
                  Bottom(errs) if has_resource_limit_error(errs) => (cv, false)
                  _ => (Constrained(cv, cs), false)
                }
              } else {
                match
                  self.with_eval_ctx(fn() {
                    validate_matchn_value_impl(
                      cv,
                      cs,
                      self.budget,
                      validator?=self.validator_resolver,
                      unify_fn=fn(a, b) { self.unify_with_deferred(a, b) },
                    )
                  }) {
                  Ok(validated) => (validated, true)
                  Err(val_errs) => (Bottom(val_errs), false)
                }
              }
            }
          }
      }
    Struct(s) => {
      let concrete_fields : Array[StructField] = []
      let all_fields : Array[StructField] = []
      let mut all_ok = true
      let mut rl_opt : Value? = None
      for f in s.iteration_fields() {
        match f.kind {
          Def | Hidden | HiddenDef =>
            match scan_val(f.value) {
              Some(rl_v) => {
                rl_opt = Some(rl_v)
                break
              }
              None => all_fields.push(f)
            }
          Regular =>
            match f.constraint {
              Optional =>
                match scan_val(f.value) {
                  Some(rl_v) => {
                    rl_opt = Some(rl_v)
                    break
                  }
                  None => all_fields.push(f)
                }
              Required =>
                match scan_val(f.value) {
                  Some(rl_v) => {
                    rl_opt = Some(rl_v)
                    break
                  }
                  None => {
                    all_ok = false
                    all_fields.push(f)
                  }
                }
              Normal => {
                let (fv, fok) = self.resolve_for_concrete_rec(f.value)
                match fv {
                  Bottom(errs) if has_resource_limit_error(errs) => {
                    rl_opt = Some(Bottom(errs))
                    break
                  }
                  _ => ()
                }
                if !fok {
                  all_ok = false
                }
                let nf : StructField = { ..f, value: fv, }
                concrete_fields.push(nf)
                all_fields.push(nf)
              }
            }
        }
      }
      if rl_opt is None {
        for p in s.patterns {
          match scan_val(p.key_constraint) {
            Some(rl_v) => {
              rl_opt = Some(rl_v)
              break
            }
            None => ()
          }
          match scan_val(p.value_constraint) {
            Some(rl_v) => {
              rl_opt = Some(rl_v)
              break
            }
            None => ()
          }
        }
      }
      if rl_opt is None {
        for r in s.closed_rules {
          for pat in r.patterns {
            match scan_val(pat) {
              Some(rl_v) => {
                rl_opt = Some(rl_v)
                break
              }
              None => ()
            }
          }
          if rl_opt is Some(_) {
            break
          }
        }
      }
      match rl_opt {
        Some(rl_v) => (rl_v, false)
        None =>
          if all_ok {
            (
              Struct(
                StructValue::normalized(concrete_fields, [], [], false).inherit_registration(
                  s,
                ),
              ),
              true,
            )
          } else {
            (
              Struct(
                StructValue::normalized(
                  all_fields,
                  s.patterns,
                  s.closed_rules,
                  s.allow_ellipsis,
                  deferred_ids=s.deferred_ids,
                ).inherit_registration(s),
              ),
              false,
            )
          }
      }
    }
    List(l) => {
      let concrete_elems : Array[Value] = []
      let mut all_ok = true
      let mut rl_opt : Value? = None
      for elem in l.elems {
        let (ev, eok) = self.resolve_for_concrete_rec(elem)
        match ev {
          Bottom(errs) if has_resource_limit_error(errs) => {
            rl_opt = Some(Bottom(errs))
            break
          }
          _ => ()
        }
        if !eok {
          all_ok = false
        }
        concrete_elems.push(ev)
      }
      if rl_opt is None {
        match l.tail {
          Some(t) =>
            match scan_val(t) {
              Some(rl_v) => rl_opt = Some(rl_v)
              None => ()
            }
          None => ()
        }
      }
      match rl_opt {
        Some(rl_v) => (rl_v, false)
        None => (List({ elems: concrete_elems, tail: None, }), all_ok)
      }
    }
  }
  self.budget.leave_depth()
  result
}

///|
/// Resolves defaults on the session's active schema using this session's
/// `Evaluator` context so deferred recursive templates inside `matchN` and
/// `list.MatchN` are preserved.
pub fn SchemaSession::resolve_default(self : SchemaSession) -> SchemaSession {
  let base = match self.schema_plan {
    Some(pid) => self.ev.materialize_plan(pid)
    None => self.schema
  }
  let resolved = self.ev.resolve_default_in_eval(base)
  { ..self, schema: resolved, schema_plan: None, schema_scope: None, }
}

///|
/// Resolves defaults and evaluates concrete validator constraints (`matchN` and
/// `list.MatchN`) within this session's `Evaluator` context, returning a value
/// ready for structural concreteness checking.
pub fn SchemaSession::resolve_for_concrete(self : SchemaSession) -> Value {
  let base = match self.schema_plan {
    Some(pid) => self.ev.materialize_plan(pid)
    None => self.schema
  }
  let resolved = self.ev.resolve_default_in_eval(base, final_projection=true)
  clone_value_detached(
    self.ev.resolve_for_concrete_rec(resolved).0,
    self.ev.snapshot_max_depth(),
    self.ev.budget.limits().max_eval_steps,
  )
}

///|
/// Validates determined constraints on the session schema and rejects any root
/// or nested errors before data unification.
pub fn SchemaSession::validate_schema(
  self : SchemaSession,
) -> Result[SchemaSession, Array[CueError]] {
  match self.schema_plan {
    Some(pid) => {
      let static_errs = self.ev.plan_static_errors(pid)
      if !static_errs.is_empty() {
        return Err(static_errs)
      }
      let (snapshot, active_scope) = self.ev.materialize_plan_with_scope(pid)
      let checked = self.ev.validate_determined_in_eval(snapshot)
      let errs = filter_determined_errors(collect_errors(checked))
      if !errs.is_empty() {
        Err(errs)
      } else {
        Ok({ ..self, schema: checked, schema_scope: Some(active_scope), })
      }
    }
    None => {
      let checked = self.ev.validate_determined_in_eval(self.schema)
      let errs = collect_errors(checked)
      if !errs.is_empty() {
        Err(errs)
      } else {
        Ok({ ..self, schema: checked, })
      }
    }
  }
}

///|
/// Checks root schema errors first, then selects the exact `(def_name, kind)`
/// top-level field as the session's active schema while preserving its
/// `Evaluator` context.
pub fn SchemaSession::select_def(
  self : SchemaSession,
  def_name : String,
  kind : @syntax.IdentKind,
) -> Result[SchemaSession, Array[CueError]] {
  match self.schema_plan {
    Some(pid) => {
      let static_errs = self.ev.plan_static_errors(pid)
      if !static_errs.is_empty() {
        return Err(static_errs)
      }
      let (root_val, root_scope) = self.ev.materialize_plan_with_scope(pid)
      let root_errs = filter_determined_errors(collect_errors(root_val))
      if !root_errs.is_empty() {
        return Err(root_errs)
      }
      let not_found : Array[CueError] = [
        CueError::new(
          UndefinedRef,
          "definition `\{def_name}` not found in schema",
        ),
      ]
      let lookup_scope = match self.schema_scope {
        Some(sc) => sc
        None => root_scope
      }
      match find_field_group(lookup_scope, kind, def_name) {
        Some(fg) =>
          match self.ev.plan_from_field_group(fg) {
            Err(v) => Err(plan_failure_errors(v))
            Ok(Some(subpid)) => {
              let (snapshot, sub_scope) = self.ev.materialize_plan_with_scope(
                subpid,
              )
              return Ok({
                ..self,
                schema: snapshot,
                schema_plan: Some(subpid),
                schema_scope: Some(sub_scope),
              })
            }
            Ok(None) =>
              match root_val {
                Struct(s) => {
                  for f in s.fields {
                    if f.name == def_name && f.kind == kind {
                      return Ok({
                        ..self,
                        schema: f.value,
                        schema_plan: None,
                        schema_scope: None,
                      })
                    }
                  }
                  Err(not_found)
                }
                _ => Err(not_found)
              }
          }
        None => Err(not_found)
      }
    }
    None => {
      let schema_errs = collect_errors(self.schema)
      if !schema_errs.is_empty() {
        return Err(schema_errs)
      }
      match self.schema {
        Struct(s) => {
          for f in s.fields {
            if f.name == def_name && f.kind == kind {
              return Ok({ ..self, schema: f.value, })
            }
          }
          Err([
            CueError::new(
              UndefinedRef,
              "definition `\{def_name}` not found in schema",
            ),
          ])
        }
        _ =>
          Err([
            CueError::new(
              UndefinedRef,
              "definition `\{def_name}` not found in schema",
            ),
          ])
      }
    }
  }
}

///|
/// Evaluates standalone `data_expr` in an isolated fresh root scope (checking
/// cumulative AST nodes against `max_ast_nodes`) and unifies it with the
/// session schema, returning an updated `SchemaSession`.
pub fn SchemaSession::unify_expr(
  self : SchemaSession,
  data_expr : @syntax.Expr,
) -> SchemaSession {
  match self.schema {
    Bottom(errs) if has_resource_limit_error(errs) => return self
    _ => ()
  }
  let max_nodes = self.ev.budget.limits().max_ast_nodes
  let remaining = if self.ast_nodes_used >= max_nodes {
    0
  } else {
    max_nodes - self.ast_nodes_used
  }
  let expr_nodes = match count_expr_ast_nodes(data_expr, remaining) {
    Err(_) =>
      return {
        ..self,
        schema: bottom_err(
          ResourceLimit,
          LimitError::AstNodesExceeded(saturate_ast_inc(max_nodes), max_nodes).message(),
        ),
        schema_plan: None,
        schema_scope: None,
      }
    Ok(n) => n
  }
  let scope = self.ev.new_scope(None)
  match self.schema_plan {
    Some(pid) => {
      let data_pid = match self.ev.plan_term_for_expr(scope, data_expr) {
        Err(v) =>
          return {
            ..self,
            schema: v,
            schema_plan: None,
            schema_scope: None,
            ast_nodes_used: self.ast_nodes_used + expr_nodes,
          }
        Ok(Some(id)) => id
        Ok(None) =>
          match self.ev.alloc_plan(PExpr(scope, data_expr)) {
            Err(v) =>
              return {
                ..self,
                schema: v,
                schema_plan: None,
                schema_scope: None,
                ast_nodes_used: self.ast_nodes_used + expr_nodes,
              }
            Ok(id) => id
          }
      }
      let combined = match self.ev.conjoin_plan_ids(pid, data_pid) {
        Err(v) =>
          return {
            ..self,
            schema: v,
            schema_plan: None,
            schema_scope: None,
            ast_nodes_used: self.ast_nodes_used + expr_nodes,
          }
        Ok(id) => id
      }
      let (snapshot, active_scope) = self.ev.materialize_plan_with_scope(
        combined,
      )
      {
        ..self,
        schema: snapshot,
        schema_plan: Some(combined),
        schema_scope: Some(active_scope),
        ast_nodes_used: self.ast_nodes_used + expr_nodes,
      }
    }
    None => {
      let data_val = self.ev.eval_expr_in_scope(scope, data_expr)
      {
        ..self,
        schema: self.ev.unify_with_deferred(self.schema, data_val),
        schema_plan: None,
        schema_scope: None,
        ast_nodes_used: self.ast_nodes_used + expr_nodes,
      }
    }
  }
}

///|
/// Evaluates `data_file` in an isolated fresh root scope sharing this session's
/// preloaded `package_deps` (checking cumulative AST nodes against
/// `max_ast_nodes`) and unifies it with the session schema, returning an
/// updated `SchemaSession`.
pub fn SchemaSession::unify_file(
  self : SchemaSession,
  data_file : @syntax.File,
  tags~ : Map[String, String?] = Map([]),
) -> SchemaSession {
  match self.schema {
    Bottom(errs) if has_resource_limit_error(errs) => return self
    _ => ()
  }
  let max_nodes = self.ev.budget.limits().max_ast_nodes
  let remaining = if self.ast_nodes_used >= max_nodes {
    0
  } else {
    max_nodes - self.ast_nodes_used
  }
  let file_nodes = match count_file_ast_nodes(data_file, remaining) {
    Err(_) =>
      return {
        ..self,
        schema: bottom_err(
          ResourceLimit,
          LimitError::AstNodesExceeded(saturate_ast_inc(max_nodes), max_nodes).message(),
        ),
        schema_plan: None,
        schema_scope: None,
      }
    Ok(n) => n
  }
  let eff_file = match
    rewrite_files_with_tags([data_file], tags, self.ev.budget) {
    Ok(fs) => fs[0]
    Err(err) =>
      return {
        ..self,
        schema: Bottom([err]),
        schema_plan: None,
        schema_scope: None,
      }
  }
  match self.schema_plan {
    Some(pid) => {
      let data_plan_ok = if eff_file.imports.is_empty() &&
        plan_decls_compatible(eff_file.decls) {
        match self.ev.plan_decls_embeds_supported(None, eff_file.decls, []) {
          Ok(flag) => flag
          Err(v) =>
            return {
              ..self,
              schema: v,
              schema_plan: None,
              schema_scope: None,
              ast_nodes_used: self.ast_nodes_used + file_nodes,
            }
        }
      } else {
        false
      }
      if data_plan_ok {
        match self.ev.plan_from_struct_decls(eff_file.decls, None, 0) {
          Err(v) =>
            return {
              ..self,
              schema: v,
              schema_plan: None,
              schema_scope: None,
              ast_nodes_used: self.ast_nodes_used + file_nodes,
            }
          Ok(data_pid) =>
            match self.ev.conjoin_plan_ids(pid, data_pid) {
              Err(v) =>
                return {
                  ..self,
                  schema: v,
                  schema_plan: None,
                  schema_scope: None,
                  ast_nodes_used: self.ast_nodes_used + file_nodes,
                }
              Ok(combined) => {
                let (snapshot, active_scope) = self.ev.materialize_plan_with_scope(
                  combined,
                )
                {
                  ..self,
                  schema: snapshot,
                  schema_plan: Some(combined),
                  schema_scope: Some(active_scope),
                  ast_nodes_used: self.ast_nodes_used + file_nodes,
                }
              }
            }
        }
      } else {
        let scope = self.ev.new_scope(None)
        match self.ev.register_file_imports(scope, eff_file) {
          Err(v) =>
            return { ..self, schema: v, schema_plan: None, schema_scope: None, }
          Ok(_) => ()
        }
        let data_val = self.ev.eval_struct_decls_in_scope(
          scope,
          eff_file.decls,
          None,
        )
        let base = self.ev.materialize_plan(pid)
        {
          ..self,
          schema: self.ev.unify_with_deferred(base, data_val),
          schema_plan: None,
          schema_scope: None,
          ast_nodes_used: self.ast_nodes_used + file_nodes,
        }
      }
    }
    None => {
      let scope = self.ev.new_scope(None)
      match self.ev.register_file_imports(scope, eff_file) {
        Err(v) => return { ..self, schema: v, }
        Ok(_) => ()
      }
      let data_val = self.ev.eval_struct_decls_in_scope(
        scope,
        eff_file.decls,
        None,
      )
      {
        ..self,
        schema: self.ev.unify_with_deferred(self.schema, data_val),
        schema_plan: None,
        schema_scope: None,
        ast_nodes_used: self.ast_nodes_used + file_nodes,
      }
    }
  }
}

///|
/// Creates a `SchemaSession` by parsing and evaluating `sources` in a shared
/// package scope with `config` and optional shared `budget`, checking
/// cumulative UTF-8 source bytes against `budget.limits().max_source_bytes`.
pub fn SchemaSession::from_sources(
  sources : Array[String],
  config : EvalConfig,
  budget? : EvalBudget,
) -> SchemaSession {
  let eff_budget = budget.unwrap_or(EvalBudget::new(config.limits))
  let max_bytes = eff_budget.limits().max_source_bytes
  let max_i64 = max_bytes.to_int64()
  let mut total_bytes : Int64 = 0L
  for src in sources {
    total_bytes = add_utf8_bytes_bounded(total_bytes, src, max_i64)
    match check_cumulative_source_bytes(total_bytes, max_bytes) {
      Some(err_v) =>
        return {
          ev: Evaluator::new_with_config_and_budget(config, eff_budget),
          schema: err_v,
          ast_nodes_used: 0,
          schema_plan: None,
          schema_scope: None,
        }
      None => ()
    }
  }
  let files : Array[@syntax.File] = []
  for src in sources {
    match @syntax.parse_file(src) {
      Err(err) =>
        return {
          ev: Evaluator::new_with_config_and_budget(config, eff_budget),
          schema: syntax_error_to_bottom(err),
          ast_nodes_used: 0,
          schema_plan: None,
          schema_scope: None,
        }
      Ok(file) => files.push(file)
    }
  }
  build_schema_session(files, None, config, eff_budget)
}

///|
/// Evaluates a parsed `@syntax.File` AST into a CUE `Value` using `config`.
pub fn eval_file_with_config(file : @syntax.File, config : EvalConfig) -> Value {
  SchemaSession::from_file(file, config).schema
}

///|
/// Evaluates a parsed `@syntax.File` AST into a CUE `Value` using `options`.
pub fn eval_file_with_options(
  file : @syntax.File,
  options : EvalOptions,
) -> Value {
  eval_file_with_config(file, EvalConfig::from_options(options))
}

///|
/// Evaluates a parsed `@syntax.File` AST into a CUE `Value`.
pub fn eval_file(file : @syntax.File, limits? : EvalLimits) -> Value {
  let eff_limits = limits.unwrap_or(EvalLimits::default())
  eval_file_with_config(file, { ..EvalConfig::default(), limits: eff_limits, })
}

///|
/// Evaluates multiple parsed `@syntax.File` ASTs belonging to the same package using `config`.
pub fn eval_files_with_config(
  files : Array[@syntax.File],
  config : EvalConfig,
) -> Value {
  SchemaSession::from_files(files, config).schema
}

///|
/// Evaluates multiple parsed `@syntax.File` ASTs belonging to the same package using `options`.
pub fn eval_files_with_options(
  files : Array[@syntax.File],
  options : EvalOptions,
) -> Value {
  eval_files_with_config(files, EvalConfig::from_options(options))
}

///|
/// Evaluates multiple parsed `@syntax.File` ASTs belonging to the same package.
///
/// Package-level fields and definitions are shared across files while `let`
/// bindings remain file-scoped and each file's closedness conjunct is unified
/// via conjunction.
pub fn eval_files(files : Array[@syntax.File], limits? : EvalLimits) -> Value {
  let eff_limits = limits.unwrap_or(EvalLimits::default())
  eval_files_with_config(files, { ..EvalConfig::default(), limits: eff_limits, })
}

///|
/// Evaluates `expr` inside the shared package scope of `files` using `config`.
///
/// Counts AST nodes cumulatively across all `files` and `expr` against
/// `config.limits.max_ast_nodes`. Package-level fields, definitions, expanded
/// comprehensions, and root embeddings are visible to `expr`, while each file's
/// `let` bindings and `import` aliases remain isolated to that file.
pub fn eval_files_expr_with_config(
  files : Array[@syntax.File],
  expr : @syntax.Expr,
  config : EvalConfig,
) -> Value {
  SchemaSession::from_files_expr(files, expr, config).schema
}

///|
/// Evaluates a root package `root_files` (or optional `expr`) with topological
/// dependency packages `deps` preloaded into `config`.
pub fn eval_package_graph_with_config(
  deps : Array[PackageUnit],
  root_files : Array[@syntax.File],
  config : EvalConfig,
  expr? : @syntax.Expr,
) -> Value {
  let cfg = config.with_package_deps(deps)
  match expr {
    Some(e) => eval_files_expr_with_config(root_files, e, cfg)
    None => eval_files_with_config(root_files, cfg)
  }
}

///|
fn check_cumulative_source_bytes(
  total_bytes : Int64,
  max_bytes : Int32,
) -> Value? {
  let max_i64 = max_bytes.to_int64()
  if max_i64 < 0L || total_bytes > max_i64 {
    let msg = if total_bytes <= 2147483647L {
      LimitError::SourceBytesExceeded(total_bytes.to_int(), max_bytes).message()
    } else {
      "source size (>2147483647 bytes) exceeds limit (\{max_bytes} bytes)"
    }
    Some(bottom_err(ResourceLimit, msg))
  } else {
    None
  }
}

///|
/// Parses and evaluates `expr_source` inside the shared package scope of
/// `sources` using `config`.
///
/// Enforces `config.limits.max_source_bytes` cumulatively across all `sources`
/// and `expr_source`, and `config.limits.max_ast_nodes` cumulatively across all
/// parsed files and the parsed expression.
pub fn eval_sources_expr_with_config(
  sources : Array[String],
  expr_source : String,
  config : EvalConfig,
) -> Value {
  let max_bytes = config.limits.max_source_bytes
  let max_i64 = max_bytes.to_int64()
  let mut total_bytes : Int64 = 0L
  for src in sources {
    total_bytes = add_utf8_bytes_bounded(total_bytes, src, max_i64)
    match check_cumulative_source_bytes(total_bytes, max_bytes) {
      Some(err_v) => return err_v
      None => ()
    }
  }
  total_bytes = add_utf8_bytes_bounded(total_bytes, expr_source, max_i64)
  match check_cumulative_source_bytes(total_bytes, max_bytes) {
    Some(err_v) => return err_v
    None => ()
  }
  let files : Array[@syntax.File] = []
  for src in sources {
    match @syntax.parse_file(src) {
      Err(err) => return syntax_error_to_bottom(err)
      Ok(file) => files.push(file)
    }
  }
  let expr = match @syntax.parse_expr(expr_source) {
    Err(err) => return syntax_error_to_bottom(err)
    Ok(e) => e
  }
  eval_files_expr_with_config(files, expr, config)
}

///|
/// Evaluates a standalone `@syntax.Expr` AST into a CUE `Value` using `config`.
pub fn eval_expr_with_config(expr : @syntax.Expr, config : EvalConfig) -> Value {
  match count_expr_ast_nodes(expr, config.limits.max_ast_nodes) {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let ev = Evaluator::new_with_config(config)
  let scope = ev.new_scope(None)
  ev.eval_expr_in_scope(scope, expr)
}

///|
/// Evaluates a standalone `@syntax.Expr` AST into a CUE `Value` using `options`.
pub fn eval_expr_with_options(
  expr : @syntax.Expr,
  options : EvalOptions,
) -> Value {
  eval_expr_with_config(expr, EvalConfig::from_options(options))
}

///|
/// Evaluates a standalone `@syntax.Expr` AST into a CUE `Value`.
pub fn eval_expr(expr : @syntax.Expr, limits? : EvalLimits) -> Value {
  let eff_limits = limits.unwrap_or(EvalLimits::default())
  eval_expr_with_config(expr, { ..EvalConfig::default(), limits: eff_limits, })
}

///|
/// Parses and evaluates a single CUE source string into a CUE `Value` using `config`.
pub fn eval_source_with_config(source : String, config : EvalConfig) -> Value {
  let max_bytes = config.limits.max_source_bytes
  let total_bytes = add_utf8_bytes_bounded(0L, source, max_bytes.to_int64())
  match check_cumulative_source_bytes(total_bytes, max_bytes) {
    Some(err_v) => return err_v
    None => ()
  }
  match @syntax.parse_file(source) {
    Err(err) => syntax_error_to_bottom(err)
    Ok(file) => eval_file_with_config(file, config)
  }
}

///|
/// Parses and evaluates a single CUE source string into a CUE `Value` using `options`.
pub fn eval_source_with_options(
  source : String,
  options : EvalOptions,
) -> Value {
  eval_source_with_config(source, EvalConfig::from_options(options))
}

///|
/// Parses and evaluates a single CUE source string into a CUE `Value`.
pub fn eval_source(source : String, limits? : EvalLimits) -> Value {
  let eff_limits = limits.unwrap_or(EvalLimits::default())
  eval_source_with_config(source, {
    ..EvalConfig::default(),
    limits: eff_limits,
  })
}

///|
/// Parses and evaluates multiple CUE source strings in the same package using `config`.
pub fn eval_sources_with_config(
  sources : Array[String],
  config : EvalConfig,
) -> Value {
  SchemaSession::from_sources(sources, config).schema
}

///|
/// Parses and evaluates multiple CUE source strings in the same package using `options`.
pub fn eval_sources_with_options(
  sources : Array[String],
  options : EvalOptions,
) -> Value {
  eval_sources_with_config(sources, EvalConfig::from_options(options))
}

///|
/// Parses and evaluates multiple CUE source strings in the same package.
pub fn eval_sources(sources : Array[String], limits? : EvalLimits) -> Value {
  let eff_limits = limits.unwrap_or(EvalLimits::default())
  eval_sources_with_config(sources, {
    ..EvalConfig::default(),
    limits: eff_limits,
  })
}

///|
fn find_scope_import(scope : Scope, alias_name : String) -> String? {
  for pair in scope.imports {
    if pair.0 == alias_name {
      return Some(pair.1)
    }
  }
  None
}

///|
fn has_any_import_named(scope : Scope, alias_name : String) -> Bool {
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    if find_scope_import(sc, alias_name) is Some(_) {
      return true
    }
    cur = sc.parent
  }
  false
}

///|
fn Evaluator::register_file_imports(
  self : Evaluator,
  scope : Scope,
  file : @syntax.File,
) -> Result[Unit, Value] {
  let _ = self
  for imp in file.imports {
    for spec in imp.specs {
      let name = import_alias_name(spec)
      if !name.is_empty() {
        match find_scope_import(scope, name) {
          Some(existing_path) =>
            if existing_path != spec.path {
              return Err(
                bottom_err(
                  InvalidOp,
                  "conflicting import alias `\{name}` for `\{existing_path}` and `\{spec.path}`",
                  span=spec.span,
                ),
              )
            }
          None => scope.imports.push((name, spec.path))
        }
      }
    }
  }
  Ok(())
}

///|
fn desugar_chained_field(
  labels : Array[@syntax.FieldLabel],
  value : @syntax.Expr,
  attrs : Array[@syntax.Attribute],
  span : @syntax.Span,
) -> (@syntax.FieldLabel, @syntax.Expr) {
  let first = labels[0]
  if labels.length() <= 1 {
    (first, value)
  } else {
    let rest : Array[@syntax.FieldLabel] = []
    for i in 1..<labels.length() {
      rest.push(labels[i])
    }
    let nested_decl = @syntax.Decl::Field(rest, value, attrs, span)
    (first, @syntax.Expr::Struct([nested_decl], span))
  }
}

///|
fn find_field_group(
  scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
) -> FieldGroup? {
  for fg in scope.fields {
    if fg.kind == kind && fg.name == name {
      return Some(fg)
    }
  }
  None
}

///|
fn Evaluator::push_field_host_frame(
  self : Evaluator,
  scope : Scope,
  fg : FieldGroup,
) -> HostBinding {
  let parent_host_id = if self.host_frames.is_empty() {
    0
  } else {
    self.host_frames[self.host_frames.length() - 1].binding.host_id
  }
  let host_id = self.next_host_id
  self.next_host_id += 1
  let host_binding : HostBinding = {
    host_id,
    owner_scope_id: scope.id,
    key: FieldKey::new(fg.kind, fg.name, scope.owner_pkg_id),
    owner_pkg: scope.owner_pkg_id,
    parent_host_id,
  }
  self.host_frames.push({ binding: host_binding, env: None, prep: None, })
  host_binding
}

///|
fn Evaluator::eval_field_group(
  self : Evaluator,
  scope : Scope,
  fg : FieldGroup,
  ref_span : @syntax.Span?,
) -> Value {
  if fg.plan_ctx_id > 0 &&
    self.plan_contexts[fg.plan_ctx_id - 1].intercept_slots[fg.plan_slot_idx] {
    let host_binding = self.push_field_host_frame(scope, fg)
    let list_owner = if fg.constraint == Normal {
      Some(self.make_list_owner_context(scope, fg, Some(host_binding)))
    } else {
      None
    }
    let value = self.eval_plan_direct_slot(
      fg.plan_ctx_id,
      fg.plan_slot_idx,
      ref_span,
      host=Some(host_binding),
      owner=list_owner,
    )
    ignore(self.host_frames.pop())
    return value
  }
  self.list_register_actual_group(fg)
  let key = field_active_key(fg.kind, fg.name)
  match fg.state {
    Evaluated(v, fatal_opt) => {
      match fatal_opt {
        Some(fatal) => self.budget.record_matcher_fatal(fatal)
        None => ()
      }
      return v
    }
    Evaluating => {
      self.record_cycle_target(scope.id, key)
      return bottom_err(
        CycleError,
        "cyclic reference involving `\{fg.name}`",
        span?=ref_span,
      )
    }
    Unstarted => ()
  }
  match self.enter_active(scope.id, key, fg.name, ref_span) {
    Err(v) => return v
    Ok(_) => ()
  }
  let my_depth = self.active_keys.length() - 1
  let host_binding = self.push_field_host_frame(scope, fg)
  let prev_min_cycle = self.min_cycle_depth
  self.min_cycle_depth = -1
  fg.state = Evaluating
  let (final_val, trapped) = self.budget.with_matcher_fatal_trap(fn() {
    match self.try_plan_field_group(scope, fg, host=Some(host_binding)) {
      Some(v) => v
      None => {
        let mut acc : Value = Top
        for entry in fg.entries {
          let saved_pkg = self.current_pkg_id
          self.current_pkg_id = entry.scope.owner_pkg_id
          let raw_val = match entry.payload {
            FieldExpr(expr) => self.eval_expr_in_scope(entry.scope, expr)
            FieldValue(value, _, _) => value
          }
          let ev_val = if entry.scope.close_field_values && !raw_val.is_bottom() {
            self.close_value_with_deferred(raw_val)
          } else {
            raw_val
          }
          self.current_pkg_id = saved_pkg
          acc = self.unify_with_deferred(acc, ev_val)
          match acc {
            Bottom(errs) if has_resource_limit_error(errs) => break
            _ => ()
          }
        }
        match fg.kind {
          Def | HiddenDef =>
            if acc.is_bottom() {
              acc
            } else {
              self.close_value_with_deferred(acc)
            }
          Regular | Hidden => acc
        }
      }
    }
  })
  if self.plan_pending {
    fg.state = Unstarted
    self.min_cycle_depth = prev_min_cycle
    self.leave_active()
    ignore(self.host_frames.pop())
    if self.plan_eval_depth > 0 {
      return Top
    }
    self.plan_pending = false
    return bottom_err(
      CycleError,
      "cyclic reference involving `\{fg.name}`",
      span?=ref_span,
    )
  }
  let fatal_opt : Array[CueError]? = if trapped.is_empty() {
    None
  } else {
    Some(pick_trapped_fatal(trapped))
  }
  let hit_outer_cycle = self.min_cycle_depth >= 0 &&
    self.min_cycle_depth < my_depth
  if hit_outer_cycle {
    fg.state = Unstarted
  } else {
    fg.state = Evaluated(final_val, fatal_opt)
  }
  if hit_outer_cycle {
    if prev_min_cycle >= 0 && prev_min_cycle < self.min_cycle_depth {
      self.min_cycle_depth = prev_min_cycle
    }
  } else {
    self.min_cycle_depth = prev_min_cycle
  }
  self.leave_active()
  match fatal_opt {
    Some(fatal) => self.budget.record_matcher_fatal(fatal)
    None => ()
  }
  ignore(self.host_frames.pop())
  final_val
}

///|
fn Evaluator::eval_let_binding(
  self : Evaluator,
  scope : Scope,
  lb : LetBinding,
  ref_span : @syntax.Span?,
) -> Value {
  let key = "L:" + lb.name
  match lb.state {
    Evaluated(v, fatal_opt) => {
      match fatal_opt {
        Some(fatal) => self.budget.record_matcher_fatal(fatal)
        None => ()
      }
      return v
    }
    Evaluating => {
      self.record_cycle_target(scope.id, key)
      return self.eval_bottom_failure(
        StaticReferenceError,
        CycleError,
        "cyclic reference involving `\{lb.name}`",
        span?=ref_span,
        origin_binding=lb.name,
      )
    }
    Unstarted => ()
  }
  match self.enter_active(scope.id, key, lb.name, ref_span) {
    Err(v) => return v
    Ok(_) => ()
  }
  let my_depth = self.active_keys.length() - 1
  let prev_min_cycle = self.min_cycle_depth
  self.min_cycle_depth = -1
  lb.state = Evaluating
  let (v, trapped) = self.budget.with_matcher_fatal_trap(fn() {
    self.eval_expr_in_scope(lb.decl_scope, lb.expr)
  })
  if self.plan_pending {
    lb.state = Unstarted
    self.min_cycle_depth = prev_min_cycle
    self.leave_active()
    if self.plan_eval_depth > 0 {
      return Top
    }
    self.plan_pending = false
    return bottom_err(
      CycleError,
      "cyclic reference involving `\{lb.name}`",
      span?=ref_span,
    )
  }
  let fatal_opt : Array[CueError]? = if trapped.is_empty() {
    None
  } else {
    Some(pick_trapped_fatal(trapped))
  }
  let hit_outer_cycle = self.min_cycle_depth >= 0 &&
    self.min_cycle_depth < my_depth
  if hit_outer_cycle {
    lb.state = Unstarted
  } else {
    lb.state = Evaluated(v, fatal_opt)
  }
  if hit_outer_cycle {
    if prev_min_cycle >= 0 && prev_min_cycle < self.min_cycle_depth {
      self.min_cycle_depth = prev_min_cycle
    }
  } else {
    self.min_cycle_depth = prev_min_cycle
  }
  self.leave_active()
  match fatal_opt {
    Some(fatal) => self.budget.record_matcher_fatal(fatal)
    None => ()
  }
  v
}

///|
priv enum OptionalReadPresence {
  OptionalReadReadable
  OptionalReadAbsent
}

///|
priv enum ReadUse {
  Ordinary
  ConditionOperand
}

///|
priv enum ReadOrigin {
  DirectAbsent
  Bound(String)
  Other
}

///|
priv struct LexicalReadResult {
  found : Bool
  saw_optional_local : Bool
  value : Value
  origin : ReadOrigin
}

///|
fn eval_state_has_fatal(state : EvalState) -> Bool {
  match state {
    Evaluated(_, Some(_)) => true
    _ => false
  }
}

///|
fn Evaluator::optional_read_presence(
  self : Evaluator,
  group : FieldGroup,
) -> OptionalReadPresence {
  let _ = self
  if group.constraint != Optional {
    OptionalReadReadable
  } else {
    OptionalReadAbsent
  }
}

///|
/// Unified value-read admission: lexical binding is resolved first, then only
/// the effective non-Optional constraint group is readable. Intermediate plan
/// source errors are stored per round in SourceResult.errors and recomputed
/// against fresh views; only stable absence reaches an instance/result. When
/// evaluating a definition body as a schema rather than an instance, absence
/// stays deferred (Top) so unused definitions do not poison the host.
fn Evaluator::read_bound_field(
  self : Evaluator,
  owner : Scope,
  group : FieldGroup,
  span : @syntax.Span?,
) -> Value {
  match self.optional_read_presence(group) {
    OptionalReadReadable => self.eval_field_group(owner, group, span)
    OptionalReadAbsent =>
      if self.has_active_def() {
        Top
      } else {
        self.eval_bottom_failure(
          AbsentOptionalRead,
          UndefinedRef,
          "cannot reference optional field: \{group.name}",
          span?,
          origin_binding=group.name,
        )
      }
  }
}

///|
fn Evaluator::eval_alias_binding(
  self : Evaluator,
  scope : Scope,
  ab : AliasBinding,
  ref_span : @syntax.Span?,
) -> Value {
  let key = "A:" + ab.name
  match ab.state {
    Evaluated(v, fatal_opt) => {
      match fatal_opt {
        Some(fatal) => self.budget.record_matcher_fatal(fatal)
        None => ()
      }
      return v
    }
    Evaluating => {
      self.record_cycle_target(scope.id, key)
      return bottom_err(
        CycleError,
        "cyclic reference involving `\{ab.name}`",
        span?=ref_span,
      )
    }
    Unstarted => ()
  }
  match self.enter_active(scope.id, key, ab.name, ref_span) {
    Err(v) => return v
    Ok(_) => ()
  }
  let my_depth = self.active_keys.length() - 1
  let prev_min_cycle = self.min_cycle_depth
  self.min_cycle_depth = -1
  ab.state = Evaluating
  let (v, trapped) = self.budget.with_matcher_fatal_trap(fn() {
    match ab.target {
      ValueAlias(val) => val
      ExprAlias(target_scope, expr) =>
        self.eval_expr_in_scope(target_scope, expr)
      SelfStructAlias(_) =>
        bottom_err(
          CycleError,
          "cyclic reference involving `\{ab.name}`",
          span?=ref_span,
        )
      FieldAlias(field_scope, kind, fname) =>
        match find_field_group(field_scope, kind, fname) {
          Some(fg) => self.read_bound_field(field_scope, fg, ref_span)
          None =>
            self.eval_bottom_failure(
              StaticReferenceError,
              UndefinedRef,
              "undefined reference `\{fname}`",
              span?=ref_span,
            )
        }
    }
  })
  if self.plan_pending {
    ab.state = Unstarted
    self.min_cycle_depth = prev_min_cycle
    self.leave_active()
    if self.plan_eval_depth > 0 {
      return Top
    }
    self.plan_pending = false
    return bottom_err(
      CycleError,
      "cyclic reference involving `\{ab.name}`",
      span?=ref_span,
    )
  }
  let fatal_opt : Array[CueError]? = if trapped.is_empty() {
    None
  } else {
    Some(pick_trapped_fatal(trapped))
  }
  let hit_outer_cycle = self.min_cycle_depth >= 0 &&
    self.min_cycle_depth < my_depth
  if hit_outer_cycle {
    ab.state = Unstarted
  } else {
    ab.state = Evaluated(v, fatal_opt)
  }
  if hit_outer_cycle {
    if prev_min_cycle >= 0 && prev_min_cycle < self.min_cycle_depth {
      self.min_cycle_depth = prev_min_cycle
    }
  } else {
    self.min_cycle_depth = prev_min_cycle
  }
  self.leave_active()
  match fatal_opt {
    Some(fatal) => self.budget.record_matcher_fatal(fatal)
    None => ()
  }
  v
}

///|
fn has_cycle_error(errs : Array[CueError]) -> Bool {
  for err in errs {
    if err.kind == CycleError {
      return true
    }
  }
  false
}

///|
priv enum OptionalCycleScan {
  NoCycle
  DeferredCycle
  HasResourceLimit(Array[CueError])
}

///|
/// Scans a field value produced while evaluating an optional field inside an
/// active definition. Always inspects the entire bounded subtree before
/// reporting `DeferredCycle` so any nested `ResourceLimit` fails closed
/// immediately.
fn Evaluator::inspect_optional_cycle(
  self : Evaluator,
  v : Value,
) -> OptionalCycleScan {
  match v {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => HasResourceLimit([rl])
        None => if has_cycle_error(errs) { DeferredCycle } else { NoCycle }
      }
    Top
    | Null
    | BoolKind
    | Bool(_)
    | NumKind(_)
    | Int(_)
    | Float(_)
    | StringKind(_, _)
    | String(_)
    | BytesKind(_)
    | Bytes(_) => NoCycle
    Struct(_) | List(_) | Disjunction(_) | Constrained(_, _) => {
      match self.budget.consume_step() {
        Err(e) =>
          return HasResourceLimit([CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      match self.budget.enter_depth() {
        Err(e) =>
          return HasResourceLimit([CueError::new(ResourceLimit, e.message())])
        Ok(_) => ()
      }
      let mut saw_cycle = false
      let check = fn(child : Value) -> Array[CueError]? {
        match self.inspect_optional_cycle(child) {
          HasResourceLimit(errs) => Some(errs)
          DeferredCycle => {
            saw_cycle = true
            None
          }
          NoCycle => None
        }
      }
      let rl_opt : Array[CueError]? = match v {
        Struct(s) => {
          let mut rl : Array[CueError]? = None
          for f in s.fields {
            rl = check(f.value)
            if rl is Some(_) {
              break
            }
          }
          if rl is None {
            for p in s.patterns {
              rl = check(p.key_constraint)
              if rl is Some(_) {
                break
              }
              rl = check(p.value_constraint)
              if rl is Some(_) {
                break
              }
            }
          }
          if rl is None {
            for r in s.closed_rules {
              for pat in r.patterns {
                rl = check(pat)
                if rl is Some(_) {
                  break
                }
              }
              if rl is Some(_) {
                break
              }
            }
          }
          rl
        }
        List(l) => {
          let mut rl : Array[CueError]? = None
          for elem in l.elems {
            rl = check(elem)
            if rl is Some(_) {
              break
            }
          }
          if rl is None {
            match l.tail {
              Some(t) => rl = check(t)
              None => ()
            }
          }
          rl
        }
        Disjunction(d) => {
          let mut rl : Array[CueError]? = None
          for item in d.items {
            rl = check(item.value)
            if rl is Some(_) {
              break
            }
          }
          rl
        }
        Constrained(inner, cs) => {
          let mut rl = check(inner)
          if rl is None {
            for c in cs {
              match c {
                MatchN(count_c, pats) => {
                  rl = check(count_c)
                  if rl is Some(_) {
                    break
                  }
                  for p in pats {
                    rl = check(p)
                    if rl is Some(_) {
                      break
                    }
                  }
                }
                Builtin(_, _, args) =>
                  for arg in args {
                    rl = check(arg)
                    if rl is Some(_) {
                      break
                    }
                  }
              }
              if rl is Some(_) {
                break
              }
            }
          }
          rl
        }
        _ => None
      }
      self.budget.leave_depth()
      match rl_opt {
        Some(errs) => HasResourceLimit(errs)
        None => if saw_cycle { DeferredCycle } else { NoCycle }
      }
    }
  }
}

///|
fn Evaluator::eval_field_rhs_for_constraint(
  self : Evaluator,
  constraint : @syntax.FieldConstraint,
  field_name : String,
  eval_fn : () -> Value,
) -> Value {
  if constraint == Optional {
    let track_cycle = self.has_active_def() || self.plan_eval_depth > 0
    if track_cycle {
      self.optional_cycle_depth += 1
    }
    let (ov, trapped) = self.budget.with_matcher_fatal_trap(eval_fn)
    if track_cycle {
      self.optional_cycle_depth -= 1
    }
    self.budget.mark_deferred_matcher_fatal(ov, trapped)
  } else {
    let (nv, trapped) = self.budget.with_matcher_fatal_trap(eval_fn)
    if !trapped.is_empty() {
      self.budget.record_matcher_fatal(
        prefix_trapped_fatal(trapped, field_name),
      )
    }
    nv
  }
}

///|
fn Evaluator::push_evaluated_field(
  self : Evaluator,
  local_fields : Array[StructField],
  local_deferred : Array[DeferredOptField],
  name : String,
  kind : @syntax.IdentKind,
  constraint : @syntax.FieldConstraint,
  v : Value,
  entries_fn : () -> Array[FieldEntry],
) -> Result[Unit, Value] {
  match v {
    Bottom(verrs) if has_resource_limit_error(verrs) =>
      return Err(Bottom(verrs))
    _ => ()
  }
  if constraint == Optional && self.has_active_def() {
    match self.inspect_optional_cycle(v) {
      HasResourceLimit(verrs) => return Err(Bottom(verrs))
      DeferredCycle => {
        local_deferred.push({
          name,
          kind,
          entries: entries_fn(),
          owner_pkg_id: self.current_pkg_id,
        })
        local_fields.push({ name, kind, constraint, value: Top, })
        return Ok(())
      }
      NoCycle => ()
    }
  }
  local_fields.push({ name, kind, constraint, value: v, })
  Ok(())
}

///|
fn Evaluator::eval_embed_entry(
  self : Evaluator,
  scope : Scope,
  idx : Int32,
  ref_span : @syntax.Span?,
) -> Value {
  let emb = scope.embeds[idx]
  let key = "E:" + idx.to_string()
  match emb.state {
    Evaluated(v, fatal_opt) => {
      match fatal_opt {
        Some(fatal) => self.budget.record_matcher_fatal(fatal)
        None => ()
      }
      return v
    }
    Evaluating => {
      self.record_cycle_target(scope.id, key)
      return bottom_err(
        CycleError,
        "cyclic reference in embedded expression",
        span?=ref_span,
      )
    }
    Unstarted => ()
  }
  match self.enter_active(scope.id, key, "<embed>", ref_span) {
    Err(v) => return v
    Ok(_) => ()
  }
  let my_depth = self.active_keys.length() - 1
  let prev_min_cycle = self.min_cycle_depth
  self.min_cycle_depth = -1
  emb.state = Evaluating
  let (v, trapped) = self.budget.with_matcher_fatal_trap(fn() {
    let raw_v = self.eval_expr_in_scope(emb.scope, emb.expr)
    if emb.close_result && !raw_v.is_bottom() {
      self.close_value_with_deferred(raw_v)
    } else {
      raw_v
    }
  })
  let fatal_opt : Array[CueError]? = if trapped.is_empty() {
    None
  } else {
    Some(pick_trapped_fatal(trapped))
  }
  let has_cyc = match v {
    Bottom(errs) => has_cycle_error(errs)
    _ => false
  }
  let hit_outer_cycle = self.min_cycle_depth >= 0 &&
    self.min_cycle_depth < my_depth
  if has_cyc || hit_outer_cycle {
    emb.state = Unstarted
  } else {
    emb.state = Evaluated(v, fatal_opt)
  }
  if hit_outer_cycle {
    if prev_min_cycle >= 0 && prev_min_cycle < self.min_cycle_depth {
      self.min_cycle_depth = prev_min_cycle
    }
  } else {
    self.min_cycle_depth = prev_min_cycle
  }
  self.leave_active()
  match fatal_opt {
    Some(fatal) => self.budget.record_matcher_fatal(fatal)
    None => ()
  }
  v
}

///|
fn lookup_predeclared(name : String) -> Value? {
  // The official absolute spelling is not a new type or value. Resolve it
  // using exactly the existing predeclared value registry.
  let name = if name.has_prefix("__") {
    let bare = name.clamped_view(start=2).to_owned()
    if bare.has_prefix("_") || bare == "null" {
      return None
    }
    bare
  } else {
    name
  }
  match name {
    "_" => Some(Top)
    "null" => Some(Null)
    "bool" => Some(BoolKind)
    "string" => Some(StringKind(StringBounds::any(), RegexConstraints::empty()))
    "bytes" => Some(BytesKind(BytesBounds::any()))
    _ =>
      match predeclared_num_bounds(name) {
        Some(nb) => Some(NumKind(nb))
        None => None
      }
  }
}

///|
/// The definition-document linker must distinguish value-position predeclared
/// names from function-position predeclared names (an import alias is not a
/// lexical field/let for a bare builtin call). Only established registry
/// entries can be emitted with their official absolute spelling.
pub fn definition_document_predeclared(name : String, callee~ : Bool) -> Bool {
  if name.has_prefix("_") || name == "null" {
    false
  } else if callee {
    static_builtin_function_name(name)
  } else {
    lookup_predeclared(name) is Some(_)
  }
}

///|
fn absolute_builtin_function(name : String) -> String? {
  if name.has_prefix("__") {
    let bare = name.clamped_view(start=2).to_owned()
    if !bare.has_prefix("_") && static_builtin_function_name(bare) {
      Some(bare)
    } else {
      None
    }
  } else {
    None
  }
}

///|
fn is_bound_in_scope(
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
) -> Bool {
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    if kind == Regular {
      if sc.list_consumed_bindings.contains(name) {
        return true
      }
      for ab in sc.aliases {
        if ab.name == name {
          return true
        }
      }
      for lb in sc.lets {
        if lb.name == name {
          return true
        }
      }
    }
    if scope_has_lexical_field(sc, kind, name) {
      match find_lexical_field_group_owner(sc, kind, name) {
        Some((_, fg)) =>
          if !(sc.skip_optional_local && fg.constraint == Optional) {
            return true
          }
        None => ()
      }
    }
    cur = sc.parent
  }
  false
}

///|
fn embed_expr_may_provide_field(
  expr : @syntax.Expr,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  let mut cur = expr
  while cur is Paren(inner, _) {
    cur = inner
  }
  match cur {
    Struct(decls, _) => {
      for decl in decls {
        match decl {
          Embed(_, _, _) | Comprehension(_, _, _) => return true
          Field(labels, _, _, _) =>
            if !labels.is_empty() {
              match labels[0].label {
                Ident(n, k, _) => if k == kind && n == name { return true }
                StringLit(n, _) =>
                  if kind == Regular && n == name {
                    return true
                  }
                DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) =>
                  return true
              }
            }
          Let(_, _, _) | Ellipsis(_) | Attribute(_) => ()
        }
      }
      false
    }
    _ => true
  }
}

///|
fn extract_embed_field(
  ev : Value,
  kind : @syntax.IdentKind,
  name : String,
  budget : EvalBudget,
) -> Result[Value?, Value] {
  match ev {
    Struct(s) =>
      match find_field_index(s.fields, kind, name) {
        Some(fidx) =>
          if s.fields[fidx].constraint != Optional {
            Ok(Some(s.fields[fidx].value))
          } else {
            Ok(None)
          }
        None => Ok(None)
      }
    Disjunction(d) => {
      if d.items.is_empty() {
        return Ok(None)
      }
      match budget.enter_depth() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let branch_vals : Array[Disjunct] = []
      for item in d.items {
        match extract_embed_field(item.value, kind, name, budget) {
          Err(limit_v) => {
            budget.leave_depth()
            return Err(limit_v)
          }
          Ok(Some(bv)) =>
            branch_vals.push({ value: bv, is_default: item.is_default, })
          Ok(None) => {
            budget.leave_depth()
            return Ok(None)
          }
        }
      }
      budget.leave_depth()
      let disj = make_disjunction_with_flag(
        branch_vals,
        d.default_eliminated || has_any_default(d.items),
        budget,
      )
      match disj {
        Bottom(errs) if has_resource_limit_error(errs) => Err(Bottom(errs))
        _ => Ok(Some(disj))
      }
    }
    Constrained(inner, _) => extract_embed_field(inner, kind, name, budget)
    Bottom(errs) if has_resource_limit_error(errs) => Err(Bottom(errs))
    _ => Ok(None)
  }
}

///|
fn Evaluator::lookup_field_in_single_scope(
  self : Evaluator,
  sc : Scope,
  kind : @syntax.IdentKind,
  name : String,
  span : @syntax.Span,
  skip_optional_local : Bool,
) -> Result[(Bool, Bool, Value), Value] {
  let mut found = false
  let mut saw_optional_local = false
  let mut acc : Value = Top
  match find_field_group(sc, kind, name) {
    Some(fg) =>
      if skip_optional_local && fg.constraint == Optional {
        saw_optional_local = true
      } else {
        let v = self.read_bound_field(sc, fg, Some(span))
        match v {
          Bottom(errs) if has_resource_limit_error(errs) =>
            return Err(Bottom(errs))
          Bottom(_) if fg.constraint == Optional => return Err(v)
          _ => ()
        }
        acc = v
        found = true
      }
    None => ()
  }
  for i in 0..<sc.embeds.length() {
    match sc.embeds[i].state {
      Evaluating => continue
      Unstarted =>
        if !embed_expr_may_provide_field(sc.embeds[i].expr, kind, name) {
          continue
        }
      Evaluated(_, _) => ()
    }
    let ev = self.eval_embed_entry(sc, i, Some(span))
    match extract_embed_field(ev, kind, name, self.budget) {
      Err(limit_v) => return Err(limit_v)
      Ok(Some(fv)) => {
        acc = if found { self.unify_with_deferred(acc, fv) } else { fv }
        found = true
        match acc {
          Bottom(errs) if has_resource_limit_error(errs) =>
            return Err(Bottom(errs))
          _ => ()
        }
      }
      Ok(None) => ()
    }
  }
  Ok((found, saw_optional_local, acc))
}

///|
fn Evaluator::lookup_lexical_field_in_single_scope(
  self : Evaluator,
  sc : Scope,
  kind : @syntax.IdentKind,
  name : String,
  span : @syntax.Span,
  skip_optional_local : Bool,
) -> Result[(Bool, Bool, Value), Value] {
  match
    self.lookup_lexical_field_with_origin(
      sc, kind, name, span, skip_optional_local,
    ) {
    Ok(r) => Ok((r.found, r.saw_optional_local, r.value))
    Err(pair) => Err(pair.0)
  }
}

///|
fn Evaluator::lookup_lexical_field_with_origin(
  self : Evaluator,
  sc : Scope,
  kind : @syntax.IdentKind,
  name : String,
  span : @syntax.Span,
  skip_optional_local : Bool,
) -> Result[LexicalReadResult, (Value, ReadOrigin)] {
  let mut found = false
  let mut saw_optional_local = false
  let mut acc : Value = Top
  let mut origin : ReadOrigin = Other
  if scope_has_lexical_field(sc, kind, name) {
    match find_lexical_field_group_owner(sc, kind, name) {
      Some((owner, fg)) => {
        self.list_record_lexical_read(sc.id, owner.id, name)
        let mut optional_without_local_presence = false
        if skip_optional_local && fg.constraint == Optional {
          saw_optional_local = true
        } else if fg.constraint == Optional {
          optional_without_local_presence = true
        } else {
          let v = self.read_bound_field(owner, fg, Some(span))
          let read_origin = if eval_state_has_fatal(fg.state) {
            Other
          } else {
            Bound(name)
          }
          match v {
            Bottom(errs) if has_resource_limit_error(errs) =>
              return Err((Bottom(errs), read_origin))
            _ => ()
          }
          acc = v
          found = true
          origin = read_origin
        }
        // An explicitly declared lexical field still receives constraints from
        // embedded values in the same struct; embedded fields themselves never
        // create new lexical bindings.
        for i in 0..<owner.embeds.length() {
          match owner.embeds[i].state {
            Evaluating => continue
            Unstarted =>
              if !embed_expr_may_provide_field(owner.embeds[i].expr, kind, name) {
                continue
              }
            Evaluated(_, _) => ()
          }
          let ev = self.eval_embed_entry(owner, i, Some(span))
          match extract_embed_field(ev, kind, name, self.budget) {
            Err(limit_v) => return Err((limit_v, origin))
            Ok(Some(fv)) => {
              if optional_without_local_presence && !found {
                let own = self.eval_field_group(owner, fg, Some(span))
                let own_origin = if eval_state_has_fatal(fg.state) {
                  Other
                } else {
                  Bound(name)
                }
                match own {
                  Bottom(errs) if has_resource_limit_error(errs) =>
                    return Err((Bottom(errs), own_origin))
                  _ => ()
                }
                acc = own
                found = true
                origin = own_origin
              }
              acc = if found { self.unify_with_deferred(acc, fv) } else { fv }
              found = true
              match acc {
                Bottom(errs) if has_resource_limit_error(errs) =>
                  return Err((Bottom(errs), origin))
                _ => ()
              }
            }
            Ok(None) => ()
          }
        }
        if optional_without_local_presence && !found {
          let absent = self.read_bound_field(owner, fg, Some(span))
          match absent {
            Bottom(errs) => return Err((Bottom(errs), DirectAbsent))
            _ => {
              acc = absent
              found = true
              origin = DirectAbsent
            }
          }
        }
      }
      None => ()
    }
  }
  Ok({ found, saw_optional_local, value: acc, origin, })
}

///|
fn Evaluator::alias_read_origin(
  self : Evaluator,
  ab : AliasBinding,
) -> ReadOrigin {
  let _ = self
  match ab.target {
    FieldAlias(field_scope, kind, fname) =>
      match find_field_group(field_scope, kind, fname) {
        Some(fg) =>
          if fg.constraint == Optional {
            DirectAbsent
          } else {
            Bound(fname)
          }
        None => Other
      }
    ExprAlias(_, _) | SelfStructAlias(_) | ValueAlias(_) => Other
  }
}

///|
fn Evaluator::lookup_ident_with_origin(
  self : Evaluator,
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
  span : @syntax.Span,
) -> (Value, ReadOrigin) {
  if kind == Regular && name.has_prefix("__") {
    if lookup_predeclared(name) is Some(v) {
      return (v, Other)
    }
    return (
      self.eval_bottom_failure(
        StaticReferenceError,
        UndefinedRef,
        "undefined reference `\{name}`",
        span~,
      ),
      Other,
    )
  }
  let mut cur : Scope? = Some(scope)
  let mut saw_optional_local = false
  while cur is Some(sc) {
    if kind == Regular {
      if sc.list_consumed_bindings.get(name) is Some(path) {
        match self.list_consumed_plan(sc, path) {
          Ok(pid) => return (self.force_list_term(pid), Other)
          Err(v) => return (v, Other)
        }
      }
      if sc.element_terms.get(name) is Some(pid) {
        return (self.force_list_term(pid), Other)
      }
    }
    if kind == Regular {
      for ab in sc.aliases {
        if ab.name == name {
          let v = self.eval_alias_binding(sc, ab, Some(span))
          let origin = if eval_state_has_fatal(ab.state) {
            Other
          } else {
            self.alias_read_origin(ab)
          }
          return (v, origin)
        }
      }
      for lb in sc.lets {
        if lb.name == name {
          let v = self.eval_let_binding(sc, lb, Some(span))
          let origin = if eval_state_has_fatal(lb.state) {
            Other
          } else {
            Bound(lb.name)
          }
          return (v, origin)
        }
      }
    }
    match
      self.lookup_lexical_field_with_origin(
        sc,
        kind,
        name,
        span,
        sc.skip_optional_local,
      ) {
      Err(pair) => return pair
      Ok(r) =>
        if r.found {
          return (r.value, r.origin)
        } else if r.saw_optional_local {
          saw_optional_local = true
        } else if scope_has_lexical_field(sc, kind, name) {
          // A lexical declaration in this scope shadows any outer field even
          // if its shared slot is not ready yet.
          return (
            self.eval_bottom_failure(
              StaticReferenceError,
              UndefinedRef,
              "undefined reference `\{name}`",
              span~,
            ),
            Other,
          )
        }
    }
    if kind == Regular {
      match find_scope_import(sc, name) {
        Some(full_path) =>
          match self.imported_packages.get(full_path) {
            Some(pkg_val) => return (pkg_val, Other)
            None =>
              return (
                self.eval_bottom_failure(
                  InvalidOperand,
                  InvalidOp,
                  "imported package `\{full_path}` cannot be used as a value",
                  span~,
                  origin_operand=ConcreteOperand,
                ),
                Other,
              )
          }
        None => ()
      }
    }
    cur = sc.parent
  }
  if kind == Regular {
    match lookup_predeclared(name) {
      Some(v) => return (v, Other)
      None => ()
    }
  }
  if saw_optional_local {
    (
      self.eval_bottom_failure(
        AbsentOptionalRead,
        UndefinedRef,
        "optional field `\{name}` is not present",
        span~,
      ),
      DirectAbsent,
    )
  } else {
    (
      self.eval_bottom_failure(
        StaticReferenceError,
        UndefinedRef,
        "undefined reference `\{name}`",
        span~,
      ),
      Other,
    )
  }
}

///|
fn Evaluator::lookup_ident_with_use(
  self : Evaluator,
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
  span : @syntax.Span,
  read_use : ReadUse,
) -> Value {
  let (v, origin) = self.lookup_ident_with_origin(scope, name, kind, span)
  self.annotate_read_cause(read_use, origin, v)
}

///|
priv struct RawPattern {
  alias_name : String?
  key_constraint : Value
  value_expr : @syntax.Expr
  decl_scope : Scope
  is_closed : Bool
  owner_pkg_id : Int32
}

///|
fn merge_allowed_sets_or(a : AllowedSet, b : AllowedSet) -> AllowedSet {
  if a.allow_all || b.allow_all {
    return { fields: [], patterns: [], allow_all: true, }
  }
  let fields : Array[String] = []
  for f in a.fields {
    fields.push(f)
  }
  for f in b.fields {
    fields.push(f)
  }
  let patterns : Array[Value] = []
  for p in a.patterns {
    patterns.push(p)
  }
  for p in b.patterns {
    patterns.push(p)
  }
  normalize_allowed_set({ fields, patterns, allow_all: false, })
}

///|
fn combine_closed_rules_or(
  rules_a : Array[AllowedSet],
  rules_b : Array[AllowedSet],
  budget : EvalBudget,
) -> Result[Array[AllowedSet], CueError] {
  if rules_a.is_empty() || rules_b.is_empty() {
    return Ok([])
  }
  let limit = budget.limits().max_disjunction_branches
  if rules_a.length() > 0 && rules_b.length() > limit / rules_a.length() {
    let prod = rules_a.length() * rules_b.length()
    return Err(
      CueError::new(
        ResourceLimit,
        LimitError::DisjunctionBranchesExceeded(prod, limit).message(),
      ),
    )
  }
  let out : Array[AllowedSet] = []
  for ra in rules_a {
    for rb in rules_b {
      let merged = merge_allowed_sets_or(ra, rb)
      if !merged.allow_all && !out.contains(merged) {
        out.push(merged)
      }
    }
  }
  Ok(out)
}

///|
fn embed_allowed_rules(emb : StructValue) -> Array[AllowedSet] {
  if emb.allow_ellipsis {
    []
  } else if emb.closed_rules.is_empty() {
    [emb.allowed_set_from_literal()]
  } else {
    emb.closed_rules
  }
}

///|
fn has_incomplete_error(errs : Array[CueError]) -> Bool {
  for err in errs {
    if err.kind == Incomplete {
      return true
    }
  }
  false
}

///|
fn has_matching_raw_aliased_pattern(
  raw_patterns : Array[RawPattern],
  pat : PatternConstraint,
) -> Bool {
  match pat.alias_name {
    Some(aname) => {
      for rp in raw_patterns {
        if rp.alias_name == Some(aname) &&
          rp.key_constraint == pat.key_constraint {
          return true
        }
      }
      false
    }
    None => false
  }
}

///|
fn is_root_optional_absent_error(err : CueError) -> Bool {
  err.kind == UndefinedRef && err.path.is_empty()
}

///|
/// Legacy direct-helper annotation kept for the existing b46 unit test.
/// Engine reads use `annotate_read_cause`, which follows recorded causes.
#warnings("-unused_value")
fn annotate_read(read_use : ReadUse, origin : ReadOrigin, v : Value) -> Value {
  match (read_use, origin) {
    (ConditionOperand, Bound(name)) =>
      match v {
        Bottom(errs) => {
          if has_resource_limit_error(errs) {
            return Bottom(errs)
          }
          let out : Array[CueError] = []
          for e in errs {
            if is_root_optional_absent_error(e) {
              out.push(e.with_prefix(name))
            } else {
              out.push(e)
            }
          }
          Bottom(out)
        }
        _ => v
      }
    (ConditionOperand, DirectAbsent)
    | (ConditionOperand, Other)
    | (Ordinary, _) => v
  }
}

///|
fn merge_struct_fields_and_patterns(
  fields : Array[StructField],
  patterns : Array[PatternConstraint],
  raw_patterns : Array[RawPattern],
  ev : Evaluator,
  closed_rules : Array[AllowedSet],
  allow_ellipsis : Bool,
  deferred_ids : Array[Int32],
  preserve_root_optional_errors~ : Bool = false,
) -> Value {
  let merged_fields : Array[StructField] = []
  for f in fields {
    match find_field_index(merged_fields, f.kind, f.name) {
      Some(idx) => {
        let prev = merged_fields[idx]
        let merged_constraint = merge_field_constraint(
          prev.constraint,
          f.constraint,
        )
        let unified_val = if merged_constraint == Optional {
          let (uv, trapped) = ev.budget.with_matcher_fatal_trap(fn() {
            ev.unify_with_deferred(prev.value, f.value)
          })
          ev.budget.mark_deferred_matcher_fatal(uv, trapped)
        } else {
          ev.unify_with_deferred(prev.value, f.value)
        }
        match unified_val {
          Bottom(errs) if has_resource_limit_error(errs) => return Bottom(errs)
          _ => ()
        }
        merged_fields[idx] = {
          name: prev.name,
          kind: prev.kind,
          constraint: merged_constraint,
          value: unified_val,
        }
      }
      None => merged_fields.push(f)
    }
  }
  let dedup_pats = match
    dedup_patterns_preserving_deferred(patterns, ev.budget) {
    Ok(ps) => ps
    Err(rl) => return Bottom([rl])
  }
  let norm = StructValue::normalized(
    merged_fields,
    dedup_pats,
    closed_rules,
    allow_ellipsis,
    deferred_ids~,
  )
  let final_fields = norm.fields.copy()
  for i, f in final_fields {
    if f.kind != Regular {
      continue
    }
    let mut cur_val = f.value
    for pat in norm.patterns {
      if has_matching_raw_aliased_pattern(raw_patterns, pat) {
        continue
      }
      match
        key_matches(
          pat.key_constraint,
          f.name,
          ev.budget,
          validator?=ev.validator_resolver,
        ) {
        Err(limit_err) => return Bottom([limit_err])
        Ok(true) => {
          cur_val = if f.constraint == Optional {
            let (uv, trapped) = ev.budget.with_matcher_fatal_trap(fn() {
              ev.unify_with_deferred(cur_val, pat.value_constraint)
            })
            ev.budget.mark_deferred_matcher_fatal(uv, trapped)
          } else {
            ev.unify_with_deferred(cur_val, pat.value_constraint)
          }
          match cur_val {
            Bottom(errs) if has_resource_limit_error(errs) =>
              return Bottom(errs)
            _ => ()
          }
        }
        Ok(false) => ()
      }
    }
    for rp in raw_patterns {
      if rp.alias_name is Some(_) {
        match
          key_matches(
            rp.key_constraint,
            f.name,
            ev.budget,
            validator?=ev.validator_resolver,
          ) {
          Err(limit_err) => return Bottom([limit_err])
          Ok(true) => {
            cur_val = if f.constraint == Optional {
              let (uv, trapped) = ev.budget.with_matcher_fatal_trap(fn() {
                let inst_val = ev.instantiate_aliased_pattern(rp, f.name)
                ev.unify_with_deferred(cur_val, inst_val)
              })
              ev.budget.mark_deferred_matcher_fatal(uv, trapped)
            } else {
              let inst_val = ev.instantiate_aliased_pattern(rp, f.name)
              ev.unify_with_deferred(cur_val, inst_val)
            }
            match cur_val {
              Bottom(errs) if has_resource_limit_error(errs) =>
                return Bottom(errs)
              _ => ()
            }
          }
          Ok(false) => ()
        }
      }
    }
    final_fields[i] = { ..f, value: cur_val, }
  }
  let result_struct : StructValue = { ..norm, fields: final_fields, }
  let mut errs : Array[CueError] = []
  for f in result_struct.fields {
    if f.constraint == Optional {
      continue
    }
    match f.value {
      Bottom(ferrs) => {
        match ev.budget.replay_deferred_matcher_fatal_prefixed(ferrs, f.name) {
          Some(rl) => return Bottom([rl])
          None => ()
        }
        if !is_def_incomplete_only(f.kind, ferrs) &&
          !(preserve_root_optional_errors &&
          ev.errors_are_absent_optional(ferrs)) {
          for err in ferrs {
            errs = merge_errors(errs, [
              ev.prefix_eval_failure_error(err, f.name),
            ])
          }
        }
      }
      _ => ()
    }
  }
  match
    check_struct_closedness(
      result_struct,
      ev.budget,
      validator?=ev.validator_resolver,
    ) {
    Bottom(cerrs) => {
      if has_resource_limit_error(cerrs) {
        return Bottom(cerrs)
      }
      ev.record_value_failures(Bottom(cerrs), ConstraintConflict)
      errs = merge_errors(errs, cerrs)
    }
    _ => ()
  }
  if errs.is_empty() {
    Struct(result_struct)
  } else {
    Bottom(errs)
  }
}

///|
priv struct RawDisjunctResult {
  items : Array[Disjunct]
  had_default : Bool
}

///|
fn raw_single(v : Value) -> RawDisjunctResult {
  { items: [{ value: v, is_default: false, }], had_default: false, }
}

///|
fn finalize_raw_disjuncts(
  raw : RawDisjunctResult,
  budget : EvalBudget,
) -> Value {
  if raw.items.length() == 1 && !raw.had_default {
    raw.items[0].value
  } else {
    make_disjunction_with_flag(raw.items, raw.had_default, budget)
  }
}

///|
fn Evaluator::combine_struct_with_embeds_raw(
  self : Evaluator,
  local_fields : Array[StructField],
  local_patterns : Array[PatternConstraint],
  raw_patterns : Array[RawPattern],
  local_deferred : Array[DeferredOptField],
  local_allow_ellipsis : Bool,
  embed_values : Array[Value],
  embed_idx : Int32,
  accum_structs : Array[StructValue],
  had_any_embed : Bool,
  preserve_root_optional_errors~ : Bool = false,
) -> Result[RawDisjunctResult, Value] {
  let structs = accum_structs.copy()
  let scalars : Array[Value] = []
  let embed_constraints : Array[ValidatorConstraint] = []
  let mut saw_embed = had_any_embed || !embed_values.is_empty()
  for i in embed_idx..<embed_values.length() {
    saw_embed = true
    let ev = embed_values[i]
    match ev {
      Bottom(errs) => return Ok(raw_single(Bottom(errs)))
      Top => continue
      Struct(s) => structs.push(s)
      Constrained(inner, cs) => {
        for c in cs {
          embed_constraints.push(c)
        }
        match inner {
          Top => ()
          Struct(s) => structs.push(s)
          Bottom(errs) => return Ok(raw_single(Bottom(errs)))
          _ => scalars.push(inner)
        }
      }
      Disjunction(d) => {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match self.budget.enter_depth() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match self.budget.check_branches(d.items.length()) {
          Err(e) => {
            self.budget.leave_depth()
            return Err(bottom_err(ResourceLimit, e.message()))
          }
          Ok(_) => ()
        }
        let outer_has_def = d.default_eliminated || has_any_default(d.items)
        let mut any_def = outer_has_def
        let results : Array[Disjunct] = []
        for item in d.items {
          let next_embeds : Array[Value] = []
          for sv in scalars {
            next_embeds.push(sv)
          }
          if !embed_constraints.is_empty() {
            next_embeds.push(
              make_constrained(Top, embed_constraints, self.budget),
            )
          }
          next_embeds.push(item.value)
          for j in (i + 1)..<embed_values.length() {
            next_embeds.push(embed_values[j])
          }
          let (inner_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
            self.combine_struct_with_embeds_raw(
              local_fields,
              local_patterns,
              raw_patterns,
              local_deferred,
              local_allow_ellipsis,
              next_embeds,
              0,
              structs,
              saw_embed,
              preserve_root_optional_errors~,
            )
          })
          if !trapped.is_empty() {
            let fatal = pick_trapped_fatal(trapped)
            self.budget.record_matcher_fatal(fatal)
            self.budget.leave_depth()
            return Err(Bottom(fatal))
          }
          let inner = match inner_res {
            Err(limit_v) => {
              self.budget.leave_depth()
              return Err(limit_v)
            }
            Ok(r) => r
          }
          match
            self.budget.check_branches(results.length() + inner.items.length()) {
            Err(e) => {
              self.budget.leave_depth()
              return Err(bottom_err(ResourceLimit, e.message()))
            }
            Ok(_) => ()
          }
          let branch_any_def = outer_has_def || inner.had_default
          if branch_any_def {
            any_def = true
          }
          for sub in inner.items {
            match sub.value {
              Bottom(errs) if has_resource_limit_error(errs) => {
                self.budget.leave_depth()
                return Err(Bottom(errs))
              }
              _ => ()
            }
            let is_def = branch_any_def &&
              (!outer_has_def || item.is_default) &&
              (!inner.had_default || sub.is_default)
            results.push({ value: sub.value, is_default: is_def, })
          }
        }
        self.budget.leave_depth()
        return Ok({ items: results, had_default: any_def, })
      }
      _ => scalars.push(ev)
    }
  }
  let has_local_decls = !local_fields.is_empty() ||
    !local_patterns.is_empty() ||
    local_allow_ellipsis
  if !scalars.is_empty() {
    let mut scalar_val = scalars[0]
    for i in 1..<scalars.length() {
      scalar_val = self.unify_with_deferred(scalar_val, scalars[i])
      match scalar_val {
        Bottom(errs) if has_resource_limit_error(errs) =>
          return Err(Bottom(errs))
        _ => ()
      }
    }
    if !has_local_decls && structs.is_empty() {
      return Ok(
        raw_single(make_constrained(scalar_val, embed_constraints, self.budget)),
      )
    }
    let struct_raw = match
      self.combine_struct_with_embeds_raw(
        local_fields,
        local_patterns,
        raw_patterns,
        local_deferred,
        local_allow_ellipsis,
        [],
        0,
        structs,
        false,
        preserve_root_optional_errors~,
      ) {
      Err(limit_v) => return Err(limit_v)
      Ok(r) => r
    }
    let struct_val = finalize_raw_disjuncts(struct_raw, self.budget)
    let combined_v = self.unify_with_deferred(scalar_val, struct_val)
    return Ok(
      raw_single(make_constrained(combined_v, embed_constraints, self.budget)),
    )
  }
  if structs.is_empty() {
    if !has_local_decls && saw_embed {
      return Ok(
        raw_single(make_constrained(Top, embed_constraints, self.budget)),
      )
    }
    let all_deferred_ids : Array[Int32] = []
    match self.register_deferred_opt_id(local_deferred) {
      Some(id) => all_deferred_ids.push(id)
      None => ()
    }
    match self.register_aliased_patterns_id(raw_patterns) {
      Some(id) => all_deferred_ids.push(id)
      None => ()
    }
    let merged = merge_struct_fields_and_patterns(
      local_fields,
      local_patterns,
      raw_patterns,
      self,
      [],
      local_allow_ellipsis,
      all_deferred_ids,
      preserve_root_optional_errors~,
    )
    let res = match merged {
      Struct(rs) => self.expand_deferred_on_struct(rs)
      _ => merged
    }
    return Ok(raw_single(make_constrained(res, embed_constraints, self.budget)))
  }
  let mut any_closed = false
  let mut any_embed_ellipsis = false
  for emb in structs {
    if !emb.closed_rules.is_empty() {
      any_closed = true
    }
    if emb.allow_ellipsis {
      any_embed_ellipsis = true
    }
  }
  let all_fields : Array[StructField] = []
  let all_patterns : Array[PatternConstraint] = []
  let all_raw_patterns : Array[RawPattern] = []
  let all_deferred_ids : Array[Int32] = []
  for emb in structs {
    for f in emb.iteration_fields() {
      all_fields.push(f)
    }
    for p in emb.patterns {
      all_patterns.push(p)
    }
    for id in emb.deferred_ids {
      all_deferred_ids.push(id)
    }
    for rp in self.find_aliased_raw_patterns(emb) {
      all_raw_patterns.push(rp)
    }
  }
  for f in local_fields {
    all_fields.push(f)
  }
  for p in local_patterns {
    all_patterns.push(p)
  }
  for rp in raw_patterns {
    all_raw_patterns.push(rp)
  }
  match self.register_deferred_opt_id(local_deferred) {
    Some(id) => all_deferred_ids.push(id)
    None => ()
  }
  match self.register_aliased_patterns_id(raw_patterns) {
    Some(id) => all_deferred_ids.push(id)
    None => ()
  }
  let closed_rules : Array[AllowedSet] = if !any_closed || local_allow_ellipsis {
    []
  } else {
    let mut or_rules : Array[AllowedSet] = embed_allowed_rules(structs[0])
    for i in 1..<structs.length() {
      match
        combine_closed_rules_or(
          or_rules,
          embed_allowed_rules(structs[i]),
          self.budget,
        ) {
        Err(limit_err) => return Err(Bottom([limit_err]))
        Ok(next) => or_rules = next
      }
    }
    if has_local_decls {
      let local_struct = StructValue::normalized(
        local_fields,
        local_patterns,
        [],
        local_allow_ellipsis,
      )
      let local_allowed = local_struct.allowed_set_from_literal()
      match combine_closed_rules_or(or_rules, [local_allowed], self.budget) {
        Err(limit_err) => return Err(Bottom([limit_err]))
        Ok(next) => or_rules = next
      }
    }
    or_rules
  }
  let eff_ellipsis = (local_allow_ellipsis || any_embed_ellipsis) &&
    closed_rules.is_empty()
  let merged = merge_struct_fields_and_patterns(
    all_fields,
    all_patterns,
    all_raw_patterns,
    self,
    closed_rules,
    eff_ellipsis,
    all_deferred_ids,
    preserve_root_optional_errors~,
  )
  let res = match merged {
    Struct(rs) => self.expand_deferred_on_struct(rs)
    _ => merged
  }
  Ok(raw_single(make_constrained(res, embed_constraints, self.budget)))
}

///|
fn decls_have_sibling_decls(decls : Array[@syntax.Decl]) -> Bool {
  let mut embed_count = 0
  for decl in decls {
    match decl {
      Field(_, _, _, _) | Comprehension(_, _, _) => return true
      Embed(_, _, _) => {
        embed_count += 1
        if embed_count > 1 {
          return true
        }
      }
      _ => ()
    }
  }
  false
}

///|
priv struct AstBranchChoice {
  is_default : Bool
  scope : Scope
  expr : @syntax.Expr
  close_result : Bool
}

///|
priv enum EmbedPin {
  PinAst(Int32, Int32?, Scope?, @syntax.Expr, Bool)
  PinVal(Int32, Value)
}

///|
fn extract_embed_ast_branches(
  scope : Scope,
  expr : @syntax.Expr,
  close_result : Bool,
  visited : Array[(Int32, String)],
  budget : EvalBudget,
) -> Result[(Array[AstBranchChoice], Bool)?, Value] {
  match budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let mut cur = expr
  while cur is Paren(inner, _) {
    cur = inner
  }
  let res : Result[(Array[AstBranchChoice], Bool)?, Value] = match cur {
    Binary(Or, left, right, _) => {
      let branches : Array[(Bool, @syntax.Expr)] = []
      match collect_or_branches(left, branches, budget) {
        Err(v) => Err(v)
        Ok(_) =>
          match collect_or_branches(right, branches, budget) {
            Err(v) => Err(v)
            Ok(_) =>
              if branches.length() < 2 {
                Ok(None)
              } else {
                let out : Array[AstBranchChoice] = []
                let mut had_def = false
                for pair in branches {
                  if pair.0 {
                    had_def = true
                  }
                  out.push({
                    is_default: pair.0,
                    scope,
                    expr: pair.1,
                    close_result,
                  })
                }
                Ok(Some((out, had_def)))
              }
          }
      }
    }
    Binary(And, left, right, span) =>
      match extract_embed_ast_branches(scope, left, false, visited, budget) {
        Err(v) => Err(v)
        Ok(Some((lbs, ldef))) => {
          let mut all_local = true
          for lb in lbs {
            if lb.scope.id != scope.id || lb.close_result {
              all_local = false
              break
            }
          }
          if all_local {
            let mapped : Array[AstBranchChoice] = []
            for lb in lbs {
              mapped.push({
                is_default: lb.is_default,
                scope,
                expr: @syntax.Expr::Binary(And, lb.expr, right, span),
                close_result,
              })
            }
            Ok(Some((mapped, ldef)))
          } else {
            Ok(None)
          }
        }
        Ok(None) =>
          match
            extract_embed_ast_branches(scope, right, false, visited, budget) {
            Err(v) => Err(v)
            Ok(Some((rbs, rdef))) => {
              let mut all_local = true
              for rb in rbs {
                if rb.scope.id != scope.id || rb.close_result {
                  all_local = false
                  break
                }
              }
              if all_local {
                let mapped : Array[AstBranchChoice] = []
                for rb in rbs {
                  mapped.push({
                    is_default: rb.is_default,
                    scope,
                    expr: @syntax.Expr::Binary(And, left, rb.expr, span),
                    close_result,
                  })
                }
                Ok(Some((mapped, rdef)))
              } else {
                Ok(None)
              }
            }
            Ok(None) => Ok(None)
          }
      }
    Ident(name, kind, _) => {
      let mut found : Result[(Array[AstBranchChoice], Bool)?, Value] = Ok(None)
      let mut sc_opt : Scope? = Some(scope)
      while sc_opt is Some(sc) {
        if kind == Regular {
          let mut matched_alias = false
          for ab in sc.aliases {
            if ab.name == name {
              matched_alias = true
              let key = (sc.id, "A:" + name)
              if !visited.contains(key) {
                visited.push(key)
                found = match ab.target {
                  ExprAlias(ts, te) =>
                    extract_embed_ast_branches(
                      ts, te, close_result, visited, budget,
                    )
                  FieldAlias(fs, fk, fn_name) =>
                    match find_field_group(fs, fk, fn_name) {
                      Some(fg) if fg.entries.length() == 1 =>
                        match fg.entries[0].payload {
                          FieldExpr(expr) => {
                            let nc = close_result ||
                              fk == Def ||
                              fk == HiddenDef
                            extract_embed_ast_branches(
                              fg.entries[0].scope,
                              expr,
                              nc,
                              visited,
                              budget,
                            )
                          }
                          FieldValue(_, _, _) => Ok(None)
                        }
                      _ => Ok(None)
                    }
                  _ => Ok(None)
                }
                ignore(visited.pop())
              }
              break
            }
          }
          if matched_alias {
            break
          }
          let mut matched_let = false
          for lb in sc.lets {
            if lb.name == name {
              matched_let = true
              let key = (sc.id, "L:" + name)
              if !visited.contains(key) {
                visited.push(key)
                found = extract_embed_ast_branches(
                  lb.decl_scope,
                  lb.expr,
                  close_result,
                  visited,
                  budget,
                )
                ignore(visited.pop())
              }
              break
            }
          }
          if matched_let {
            break
          }
        }
        match find_field_group(sc, kind, name) {
          Some(fg) => {
            let key = (sc.id, field_active_key(kind, name))
            if !visited.contains(key) && fg.entries.length() == 1 {
              match fg.entries[0].payload {
                FieldExpr(expr) => {
                  visited.push(key)
                  let nc = close_result || kind == Def || kind == HiddenDef
                  found = extract_embed_ast_branches(
                    fg.entries[0].scope,
                    expr,
                    nc,
                    visited,
                    budget,
                  )
                  ignore(visited.pop())
                }
                FieldValue(_, _, _) => ()
              }
            }
            break
          }
          None => ()
        }
        sc_opt = sc.parent
      }
      found
    }
    _ => Ok(None)
  }
  budget.leave_depth()
  res
}

///|
fn check_ast_sources_product(
  sources : Array[(Int32, Array[AstBranchChoice], Bool)],
  budget : EvalBudget,
) -> Result[Unit, Value] {
  let limit = budget.limits().max_disjunction_branches
  let mut total = 1
  for src in sources {
    let n = src.1.length()
    if n > 0 && total > limit / n {
      let prod = total * n
      return Err(
        bottom_err(
          ResourceLimit,
          LimitError::DisjunctionBranchesExceeded(prod, limit).message(),
        ),
      )
    }
    total = total * n
  }
  Ok(())
}

///|
fn build_embed_pin_combinations(
  sources : Array[(Int32, Array[AstBranchChoice], Bool)],
  src_idx : Int32,
  cur_pins : Array[EmbedPin],
  cur_is_def : Bool,
  any_def : Bool,
  scope_to_tag : (Scope) -> Int32?,
  out : Array[(Array[EmbedPin], Bool)],
) -> Unit {
  if src_idx >= sources.length() {
    out.push((cur_pins.copy(), any_def && cur_is_def))
    return
  }
  let (emb_idx, branches, src_has_def) = sources[src_idx]
  for br in branches {
    let tag = scope_to_tag(br.scope)
    let outer_scope : Scope? = match tag {
      Some(_) => None
      None => Some(br.scope)
    }
    cur_pins.push(PinAst(emb_idx, tag, outer_scope, br.expr, br.close_result))
    let next_is_def = cur_is_def && (!src_has_def || br.is_default)
    build_embed_pin_combinations(
      sources,
      src_idx + 1,
      cur_pins,
      next_is_def,
      any_def,
      scope_to_tag,
      out,
    )
    ignore(cur_pins.pop())
  }
}

///|
fn collect_ast_disj_embeds(
  embeds : Array[EmbedEntry],
  budget : EvalBudget,
) -> Result[Array[(Int32, Array[AstBranchChoice], Bool)], Value] {
  let sources : Array[(Int32, Array[AstBranchChoice], Bool)] = []
  for idx, emb in embeds {
    match emb.state {
      Evaluated(_, _) => continue
      _ => ()
    }
    match
      extract_embed_ast_branches(
        emb.scope,
        emb.expr,
        emb.close_result,
        [],
        budget,
      ) {
      Err(limit_v) => return Err(limit_v)
      Ok(Some((branches, had_def))) => sources.push((idx, branches, had_def))
      Ok(None) => ()
    }
  }
  Ok(sources)
}

///|
fn Evaluator::eval_struct_decls_in_scope(
  self : Evaluator,
  scope : Scope,
  decls : Array[@syntax.Decl],
  pkg_scope : Scope?,
  pre_scoped~ : Array[ScopedDecl]? = None,
) -> Value {
  match self.eval_struct_decls_raw(scope, decls, pkg_scope, pre_scoped~) {
    Err(limit_v) => limit_v
    Ok(raw) => finalize_raw_disjuncts(raw, self.budget)
  }
}

///|
fn Evaluator::eval_struct_decls_raw(
  self : Evaluator,
  scope : Scope,
  decls : Array[@syntax.Decl],
  pkg_scope : Scope?,
  pre_scoped~ : Array[ScopedDecl]? = None,
  pinned_embeds~ : Array[EmbedPin] = [],
) -> Result[RawDisjunctResult, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let lookup_field_scope = match pkg_scope {
    Some(ps) => ps
    None => scope
  }
  let scoped_decls : Array[ScopedDecl] = []
  let mut errs : Array[CueError] = []
  let has_siblings = pkg_scope is None && decls_have_sibling_decls(decls)
  match pre_scoped {
    Some(sd) =>
      for item in sd {
        scoped_decls.push(item)
      }
    None => {
      let emb_cursor : Ref[Int32] = { val: 0, }
      register_decls_scoped(
        ev=Some(self),
        lookup_field_scope,
        scope,
        decls,
        scoped_decls,
        pkg_scope is None,
        emb_cursor,
      )
      let static_errs = static_check_scope_for_decls(scope, decls, self.budget)
      if !static_errs.is_empty() {
        self.tag_static_errors(static_errs)
        self.budget.leave_depth()
        if has_resource_limit_error(static_errs) {
          return Err(Bottom(static_errs))
        }
        return Ok(raw_single(Bottom(static_errs)))
      }
      if pkg_scope is None {
        for pin in pinned_embeds {
          match pin {
            PinAst(idx, tag, outer_sc, expr, close_res) =>
              if idx < lookup_field_scope.embeds.length() {
                let target_sc = match tag {
                  Some(_) => scope
                  None => outer_sc.unwrap_or(scope)
                }
                lookup_field_scope.embeds[idx] = {
                  scope: target_sc,
                  expr,
                  close_result: close_res,
                  state: Unstarted,
                }
              }
            PinVal(idx, v) =>
              if idx < lookup_field_scope.embeds.length() {
                lookup_field_scope.embeds[idx].state = Evaluated(v, None)
              }
          }
        }
        if has_siblings && !lookup_field_scope.embeds.is_empty() {
          let ast_sources = match
            collect_ast_disj_embeds(lookup_field_scope.embeds, self.budget) {
            Err(limit_v) => {
              self.budget.leave_depth()
              return Err(limit_v)
            }
            Ok(s) => s
          }
          if !ast_sources.is_empty() {
            match check_ast_sources_product(ast_sources, self.budget) {
              Err(limit_v) => {
                self.budget.leave_depth()
                return Err(limit_v)
              }
              Ok(_) => ()
            }
            let mut outer_has_def = false
            for src in ast_sources {
              if src.2 {
                outer_has_def = true
              }
            }
            let combos : Array[(Array[EmbedPin], Bool)] = []
            let base_pins = pinned_embeds.copy()
            build_embed_pin_combinations(
              ast_sources,
              0,
              base_pins,
              true,
              outer_has_def,
              fn(sc) { if sc.id == scope.id { Some(-1) } else { None } },
              combos,
            )
            let mut any_def = outer_has_def
            let branch_results : Array[Disjunct] = []
            for combo in combos {
              let (next_pinned, combo_is_def) = combo
              let bscope = self.new_scope(scope.parent)
              for imp in scope.imports {
                bscope.imports.push(imp)
              }
              for ab in scope.aliases {
                match ab.target {
                  SelfStructAlias(ts) if ts.id == scope.id =>
                    bscope.aliases.push({
                      name: ab.name,
                      target: SelfStructAlias(bscope),
                      state: Unstarted,
                    })
                  _ => ()
                }
              }
              let (inner_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
                self.eval_struct_decls_raw(
                  bscope,
                  decls,
                  None,
                  pinned_embeds=next_pinned,
                )
              })
              if !trapped.is_empty() {
                let fatal = pick_trapped_fatal(trapped)
                self.budget.record_matcher_fatal(fatal)
                self.budget.leave_depth()
                return Err(Bottom(fatal))
              }
              let inner = match inner_res {
                Err(limit_v) => {
                  self.budget.leave_depth()
                  return Err(limit_v)
                }
                Ok(r) => r
              }
              match
                self.budget.check_branches(
                  branch_results.length() + inner.items.length(),
                ) {
                Err(e) => {
                  self.budget.leave_depth()
                  return Err(bottom_err(ResourceLimit, e.message()))
                }
                Ok(_) => ()
              }
              let branch_any_def = outer_has_def || inner.had_default
              if branch_any_def {
                any_def = true
              }
              for sub in inner.items {
                match sub.value {
                  Bottom(berrs) if has_resource_limit_error(berrs) => {
                    self.budget.leave_depth()
                    return Err(Bottom(berrs))
                  }
                  _ => ()
                }
                let is_def = branch_any_def &&
                  (!outer_has_def || combo_is_def) &&
                  (!inner.had_default || sub.is_default)
                branch_results.push({ value: sub.value, is_default: is_def, })
              }
            }
            self.budget.leave_depth()
            return Ok({ items: branch_results, had_default: any_def, })
          }
        }
        let reapply_pins = fn() {
          for pin in pinned_embeds {
            match pin {
              PinVal(idx, v) =>
                if idx < lookup_field_scope.embeds.length() {
                  lookup_field_scope.embeds[idx].state = Evaluated(v, None)
                }
              PinAst(_, _, _, _, _) => ()
            }
          }
        }
        let tracked_scopes : Array[Scope] = []
        let reset_states = fn() {
          reset_evaluated_scope_states(lookup_field_scope)
          if scope.id != lookup_field_scope.id {
            reset_evaluated_scope_states(scope)
          }
          for ts in tracked_scopes {
            reset_evaluated_scope_states(ts)
          }
          reapply_pins()
        }
        let comp_errs : Array[CueError] = []
        let dirty : Ref[Bool] = { val: false, }
        match
          self.expand_struct_comprehensions(
            lookup_field_scope,
            scope,
            decls,
            scoped_decls,
            comp_errs,
            dirty,
            tracked_scopes,
            reset_states,
            self_field_depth=current_field_active_depth(self),
          ) {
          Err(limit_v) => {
            self.budget.leave_depth()
            return Err(limit_v)
          }
          Ok(_) => ()
        }
        if !comp_errs.is_empty() {
          errs = merge_errors(errs, comp_errs)
        }
        if dirty.val {
          reset_states()
        } else {
          reapply_pins()
        }
      }
    }
  }
  let local_fields : Array[StructField] = []
  let local_patterns : Array[PatternConstraint] = []
  let raw_patterns : Array[RawPattern] = []
  let local_deferred : Array[DeferredOptField] = []
  let embed_values : Array[Value] = []
  let mut allow_ellipsis = false
  let ordered_labels : Array[(@syntax.IdentKind, String)] = []
  let dynamic_labels : Array[(@syntax.IdentKind, String)] = []
  let raw_events : Array[FrozenArc] = []
  let mut deferred_embed = false
  fn record_fixed(kind : @syntax.IdentKind, name : String) {
    ordered_labels.push((kind, name))
    raw_events.push(FrozenLabel(kind, name))
  }
  let observed_embeds : Map[Int32, Value] = Map([])
  let seen_static : Array[String] = []
  if errs.is_empty() {
    for sd in scoped_decls {
      match sd {
        ScopedEmbed(emb_scope, expr, cur_idx, span) => {
          let ev = if cur_idx < lookup_field_scope.embeds.length() {
            self.eval_embed_entry(lookup_field_scope, cur_idx, Some(span))
          } else {
            self.eval_expr_in_scope(emb_scope, expr)
          }
          match ev {
            Bottom(eerrs) if has_resource_limit_error(eerrs) => {
              self.budget.leave_depth()
              return Err(Bottom(eerrs))
            }
            Disjunction(d) if has_siblings => {
              match self.budget.check_branches(d.items.length()) {
                Err(e) => {
                  self.budget.leave_depth()
                  return Err(bottom_err(ResourceLimit, e.message()))
                }
                Ok(_) => ()
              }
              let outer_has_def = d.default_eliminated ||
                has_any_default(d.items)
              let mut any_def = outer_has_def
              let branch_results : Array[Disjunct] = []
              for item in d.items {
                let bscope = self.new_scope(scope.parent)
                for imp in scope.imports {
                  bscope.imports.push(imp)
                }
                for ab in scope.aliases {
                  match ab.target {
                    SelfStructAlias(ts) if ts.id == scope.id =>
                      bscope.aliases.push({
                        name: ab.name,
                        target: SelfStructAlias(bscope),
                        state: Unstarted,
                      })
                    _ => ()
                  }
                }
                let next_pinned = pinned_embeds.copy()
                next_pinned.push(PinVal(cur_idx, item.value))
                let (inner_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
                  self.eval_struct_decls_raw(
                    bscope,
                    decls,
                    None,
                    pinned_embeds=next_pinned,
                  )
                })
                if !trapped.is_empty() {
                  let fatal = pick_trapped_fatal(trapped)
                  self.budget.record_matcher_fatal(fatal)
                  self.budget.leave_depth()
                  return Err(Bottom(fatal))
                }
                let inner = match inner_res {
                  Err(limit_v) => {
                    self.budget.leave_depth()
                    return Err(limit_v)
                  }
                  Ok(r) => r
                }
                match
                  self.budget.check_branches(
                    branch_results.length() + inner.items.length(),
                  ) {
                  Err(e) => {
                    self.budget.leave_depth()
                    return Err(bottom_err(ResourceLimit, e.message()))
                  }
                  Ok(_) => ()
                }
                let branch_any_def = outer_has_def || inner.had_default
                if branch_any_def {
                  any_def = true
                }
                for sub in inner.items {
                  match sub.value {
                    Bottom(berrs) if has_resource_limit_error(berrs) => {
                      self.budget.leave_depth()
                      return Err(Bottom(berrs))
                    }
                    _ => ()
                  }
                  let is_def = branch_any_def &&
                    (!outer_has_def || item.is_default) &&
                    (!inner.had_default || sub.is_default)
                  branch_results.push({ value: sub.value, is_default: is_def, })
                }
              }
              self.budget.leave_depth()
              return Ok({ items: branch_results, had_default: any_def, })
            }
            _ => {
              observed_embeds.set(cur_idx, ev)
              embed_values.push(ev)
            }
          }
        }
        _ => ()
      }
    }
    for sd in scoped_decls {
      match sd {
        ScopedEllipsis => allow_ellipsis = true
        FieldReservation(kind, name) => record_fixed(kind, name)
        ScopedEmbed(_, _, idx, _) =>
          if observed_embeds.get(idx) is Some(Struct(embedded)) {
            if embedded.iteration_order.registration is Some(saved) {
              for event in saved.events {
                raw_events.push(event)
              }
              deferred_embed = true
            } else {
              for f in embedded.iteration_fields() {
                record_fixed(f.kind, f.name)
              }
            }
          }
        StaticField(dscope, kind, name, decl_constraint, rhs, span) => {
          record_fixed(kind, name)
          let key = field_active_key(kind, name)
          if !seen_static.contains(key) {
            seen_static.push(key)
            let fg_opt = find_field_group(lookup_field_scope, kind, name)
            let constraint = match fg_opt {
              Some(fg) if pkg_scope is None => fg.constraint
              _ => decl_constraint
            }
            let v = self.eval_field_rhs_for_constraint(constraint, name, fn() {
              match fg_opt {
                Some(fg) =>
                  self.eval_field_group(lookup_field_scope, fg, Some(span))
                None => self.eval_expr_in_scope(dscope, rhs)
              }
            })
            match
              self.push_evaluated_field(
                local_fields,
                local_deferred,
                name,
                kind,
                constraint,
                v,
                fn() {
                  match fg_opt {
                    Some(fg) => fg.entries.copy()
                    None => [{ scope: dscope, payload: FieldExpr(rhs), }]
                  }
                },
              ) {
              Err(limit_v) => {
                self.budget.leave_depth()
                return Err(limit_v)
              }
              Ok(_) => ()
            }
          } else if pkg_scope is Some(_) {
            match find_field_index(local_fields, kind, name) {
              Some(idx) => {
                let prev = local_fields[idx]
                let next_constraint = merge_field_constraint(
                  prev.constraint,
                  decl_constraint,
                )
                if prev.constraint == Optional && next_constraint != Optional {
                  match prev.value {
                    Bottom(verrs) =>
                      match
                        self.budget.replay_deferred_matcher_fatal_prefixed(
                          verrs, name,
                        ) {
                        Some(rl) => {
                          self.budget.leave_depth()
                          return Err(Bottom([rl]))
                        }
                        None => ()
                      }
                    _ => ()
                  }
                }
                local_fields[idx] = { ..prev, constraint: next_constraint, }
              }
              None => ()
            }
          }
        }
        DynamicField(dscope, first, rhs) =>
          match first.label {
            DynamicExpr(label_expr, lspan) => {
              let key_val = self.resolve_for_op(
                self.eval_expr_in_scope(dscope, label_expr),
              )
              match key_val {
                Bottom(kerrs) => {
                  if has_resource_limit_error(kerrs) {
                    self.budget.leave_depth()
                    return Err(Bottom(kerrs))
                  }
                  errs = merge_errors(errs, kerrs)
                }
                String(dyn_name) => {
                  dynamic_labels.push((Regular, dyn_name))
                  let v = self.eval_field_rhs_for_constraint(
                    first.constraint,
                    dyn_name,
                    fn() { self.eval_expr_in_scope(dscope, rhs) },
                  )
                  match
                    self.push_evaluated_field(
                      local_fields,
                      local_deferred,
                      dyn_name,
                      Regular,
                      first.constraint,
                      v,
                      fn() { [{ scope: dscope, payload: FieldExpr(rhs), }] },
                    ) {
                    Err(limit_v) => {
                      self.budget.leave_depth()
                      return Err(limit_v)
                    }
                    Ok(_) => ()
                  }
                }
                _ => {
                  let kind = if is_concrete_value(key_val) {
                    TypeConflict
                  } else {
                    Incomplete
                  }
                  errs = merge_errors(errs, [
                    CueError::new(
                      kind,
                      "dynamic field label must evaluate to a concrete string",
                      span=lspan,
                    ),
                  ])
                }
              }
            }
            DynamicInterp(parts, lspan) => {
              let key_val = self.eval_string_interp(dscope, parts, lspan)
              match key_val {
                Bottom(kerrs) => {
                  if has_resource_limit_error(kerrs) {
                    self.budget.leave_depth()
                    return Err(Bottom(kerrs))
                  }
                  errs = merge_errors(errs, kerrs)
                }
                String(dyn_name) => {
                  dynamic_labels.push((Regular, dyn_name))
                  let v = self.eval_field_rhs_for_constraint(
                    first.constraint,
                    dyn_name,
                    fn() { self.eval_expr_in_scope(dscope, rhs) },
                  )
                  match
                    self.push_evaluated_field(
                      local_fields,
                      local_deferred,
                      dyn_name,
                      Regular,
                      first.constraint,
                      v,
                      fn() { [{ scope: dscope, payload: FieldExpr(rhs), }] },
                    ) {
                    Err(limit_v) => {
                      self.budget.leave_depth()
                      return Err(limit_v)
                    }
                    Ok(_) => ()
                  }
                }
                _ =>
                  errs = merge_errors(errs, [
                    CueError::new(
                      TypeConflict,
                      "dynamic interpolated label must evaluate to a string",
                      span=lspan,
                    ),
                  ])
              }
            }
            _ => ()
          }
        PatternField(dscope, alias_opt, key_expr, rhs) => {
          let key_constraint = self.eval_expr_in_scope(dscope, key_expr)
          match key_constraint {
            Bottom(kerrs) if has_resource_limit_error(kerrs) => {
              self.budget.leave_depth()
              return Err(Bottom(kerrs))
            }
            _ => ()
          }
          let (raw_val_constraint, trapped) = self.budget.with_matcher_fatal_trap(fn() {
              match alias_opt {
                Some(alias_name) => {
                  let child = self.new_scope(Some(dscope))
                  child.aliases.push({
                    name: alias_name,
                    target: ValueAlias(key_constraint),
                    state: Evaluated(key_constraint, None),
                  })
                  self.eval_expr_in_scope(child, rhs)
                }
                None => self.eval_expr_in_scope(dscope, rhs)
              }
            },
          )
          let val_constraint = match first_resource_limit_error(trapped) {
            Some(rl) => {
              self.budget.leave_depth()
              return Err(Bottom([rl]))
            }
            None =>
              match raw_val_constraint {
                Bottom(verrs) if has_resource_limit_error(verrs) => {
                  self.budget.leave_depth()
                  return Err(Bottom(verrs))
                }
                Bottom(verrs) if alias_opt is Some(_) &&
                  has_incomplete_error(verrs) => Top
                _ =>
                  self.budget.mark_deferred_matcher_fatal(
                    raw_val_constraint, trapped,
                  )
              }
          }
          local_patterns.push({
            key_constraint,
            value_constraint: val_constraint,
            alias_name: alias_opt,
          })
          raw_patterns.push({
            alias_name: alias_opt,
            key_constraint,
            value_expr: rhs,
            decl_scope: dscope,
            is_closed: false,
            owner_pkg_id: self.current_pkg_id,
          })
        }
      }
    }
  }
  let res = if !errs.is_empty() {
    Ok(raw_single(Bottom(errs)))
  } else {
    self.combine_struct_with_embeds_raw(
      local_fields,
      local_patterns,
      raw_patterns,
      local_deferred,
      allow_ellipsis,
      embed_values,
      0,
      [],
      false,
      preserve_root_optional_errors=pkg_scope is Some(_) || scope.parent is None,
    )
  }
  self.budget.leave_depth()
  let has_deferred = deferred_embed || !dynamic_labels.is_empty()
  if !dynamic_labels.is_empty() {
    let dyns = []
    for x in dynamic_labels {
      dyns.push(FrozenLabel(x.0, x.1))
    }
    raw_events.push(FrozenDynamic(dyns))
  }
  let names = if deferred_embed {
    flatten_frozen_arcs([raw_events])
  } else {
    for label in dynamic_labels {
      ordered_labels.push(label)
    }
    ordered_labels
  }
  match res {
    Ok(result) => {
      for i, arm in result.items {
        if arm.value is Struct(s) {
          let observed = s.observe_as(names)
          result.items[i] = {
            ..arm,
            value: Struct(
              observed.with_registration({ events: raw_events, has_deferred, }),
            ),
          }
        }
      }
      Ok(result)
    }
    Err(v) => Err(v)
  }
}

///|
fn files_have_siblings(files : Array[@syntax.File], pkg_scope : Scope) -> Bool {
  if pkg_scope.embeds.length() > 1 || !pkg_scope.fields.is_empty() {
    return true
  }
  for file in files {
    for decl in file.decls {
      match decl {
        Field(_, _, _, _) | Comprehension(_, _, _) => return true
        _ => ()
      }
    }
  }
  false
}

///|
fn Evaluator::eval_files_raw(
  self : Evaluator,
  files : Array[@syntax.File],
  pinned_embeds : Array[EmbedPin],
) -> Result[RawDisjunctResult, Value] {
  self.eval_files_raw_with_expr(files, None, pinned_embeds)
}

///|
fn Evaluator::eval_files_raw_with_expr(
  self : Evaluator,
  files : Array[@syntax.File],
  target_expr : @syntax.Expr?,
  pinned_embeds : Array[EmbedPin],
) -> Result[RawDisjunctResult, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let pkg_scope = self.new_scope(None)
  let file_scopes : Array[Scope] = []
  let file_scoped_decls : Array[Array[ScopedDecl]] = []
  let emb_cursor : Ref[Int32] = { val: 0, }
  for file in files {
    let fscope = self.new_scope(Some(pkg_scope))
    match self.register_file_imports(fscope, file) {
      Err(v) => {
        self.budget.leave_depth()
        return Ok(raw_single(v))
      }
      Ok(_) => ()
    }
    let sd : Array[ScopedDecl] = []
    register_decls_scoped(
      ev=Some(self),
      pkg_scope,
      fscope,
      file.decls,
      sd,
      true,
      emb_cursor,
    )
    file_scopes.push(fscope)
    file_scoped_decls.push(sd)
  }
  let mut static_errs : Array[CueError] = []
  for i, file in files {
    static_errs = merge_errors(
      static_errs,
      static_check_scope_for_decls(file_scopes[i], file.decls, self.budget),
    )
  }
  if !static_errs.is_empty() {
    self.tag_static_errors(static_errs)
    self.budget.leave_depth()
    let sorted = dedup_sorted_errors(static_errs)
    if has_resource_limit_error(sorted) {
      return Err(Bottom(sorted))
    }
    return Ok(raw_single(Bottom(sorted)))
  }
  for pin in pinned_embeds {
    match pin {
      PinAst(idx, tag, outer_sc, expr, close_res) =>
        if idx < pkg_scope.embeds.length() {
          let target_sc = match tag {
            Some(-1) => pkg_scope
            Some(fi) if fi >= 0 && fi < file_scopes.length() => file_scopes[fi]
            _ => outer_sc.unwrap_or(pkg_scope)
          }
          pkg_scope.embeds[idx] = {
            scope: target_sc,
            expr,
            close_result: close_res,
            state: Unstarted,
          }
        }
      PinVal(idx, v) =>
        if idx < pkg_scope.embeds.length() {
          pkg_scope.embeds[idx].state = Evaluated(v, None)
        }
    }
  }
  let has_siblings = target_expr is Some(_) ||
    files_have_siblings(files, pkg_scope)
  if has_siblings && !pkg_scope.embeds.is_empty() {
    let ast_sources = match
      collect_ast_disj_embeds(pkg_scope.embeds, self.budget) {
      Err(limit_v) => {
        self.budget.leave_depth()
        return Err(limit_v)
      }
      Ok(s) => s
    }
    if !ast_sources.is_empty() {
      match check_ast_sources_product(ast_sources, self.budget) {
        Err(limit_v) => {
          self.budget.leave_depth()
          return Err(limit_v)
        }
        Ok(_) => ()
      }
      let mut outer_has_def = false
      for src in ast_sources {
        if src.2 {
          outer_has_def = true
        }
      }
      let combos : Array[(Array[EmbedPin], Bool)] = []
      let base_pins = pinned_embeds.copy()
      build_embed_pin_combinations(
        ast_sources,
        0,
        base_pins,
        true,
        outer_has_def,
        fn(sc) {
          if sc.id == pkg_scope.id {
            Some(-1)
          } else {
            for fi, fs in file_scopes {
              if fs.id == sc.id {
                return Some(fi)
              }
            }
            None
          }
        },
        combos,
      )
      let mut any_def = outer_has_def
      let branch_results : Array[Disjunct] = []
      for combo in combos {
        let (next_pinned, combo_is_def) = combo
        let (inner_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
          self.eval_files_raw_with_expr(files, target_expr, next_pinned)
        })
        if !trapped.is_empty() {
          let fatal = pick_trapped_fatal(trapped)
          self.budget.record_matcher_fatal(fatal)
          self.budget.leave_depth()
          return Err(Bottom(fatal))
        }
        let inner = match inner_res {
          Err(limit_v) => {
            self.budget.leave_depth()
            return Err(limit_v)
          }
          Ok(r) => r
        }
        match
          self.budget.check_branches(
            branch_results.length() + inner.items.length(),
          ) {
          Err(e) => {
            self.budget.leave_depth()
            return Err(bottom_err(ResourceLimit, e.message()))
          }
          Ok(_) => ()
        }
        let branch_any_def = outer_has_def || inner.had_default
        if branch_any_def {
          any_def = true
        }
        for sub in inner.items {
          match sub.value {
            Bottom(berrs) if has_resource_limit_error(berrs) => {
              self.budget.leave_depth()
              return Err(Bottom(berrs))
            }
            _ => ()
          }
          let is_def = branch_any_def &&
            (!outer_has_def || combo_is_def) &&
            (!inner.had_default || sub.is_default)
          branch_results.push({ value: sub.value, is_default: is_def, })
        }
      }
      self.budget.leave_depth()
      return Ok({ items: branch_results, had_default: any_def, })
    }
  }
  let reapply_pins = fn() {
    for pin in pinned_embeds {
      match pin {
        PinVal(idx, v) =>
          if idx < pkg_scope.embeds.length() {
            pkg_scope.embeds[idx].state = Evaluated(v, None)
          }
        PinAst(_, _, _, _, _) => ()
      }
    }
  }
  let tracked_scopes : Array[Scope] = []
  let reset_states = fn() {
    reset_evaluated_scope_states(pkg_scope)
    for fs in file_scopes {
      reset_evaluated_scope_states(fs)
    }
    for ts in tracked_scopes {
      reset_evaluated_scope_states(ts)
    }
    reapply_pins()
  }
  let comp_sources : Array[(Scope, Array[@syntax.Decl], Array[ScopedDecl])] = []
  for i, file in files {
    comp_sources.push((file_scopes[i], file.decls, file_scoped_decls[i]))
  }
  let comp_errs : Array[CueError] = []
  let dirty : Ref[Bool] = { val: false, }
  match
    self.expand_struct_comprehensions_multi(
      pkg_scope, comp_sources, comp_errs, dirty, tracked_scopes, reset_states,
    ) {
    Err(limit_v) => {
      self.budget.leave_depth()
      return Err(limit_v)
    }
    Ok(_) => ()
  }
  if !comp_errs.is_empty() {
    self.budget.leave_depth()
    return Ok(raw_single(Bottom(dedup_sorted_errors(comp_errs))))
  }
  if dirty.val {
    reset_states()
  } else {
    reapply_pins()
  }
  if has_siblings && !pkg_scope.embeds.is_empty() {
    for cur_idx in 0..<pkg_scope.embeds.length() {
      let ev = self.eval_embed_entry(pkg_scope, cur_idx, None)
      match ev {
        Bottom(eerrs) if has_resource_limit_error(eerrs) => {
          self.budget.leave_depth()
          return Err(Bottom(eerrs))
        }
        Disjunction(d) => {
          match self.budget.check_branches(d.items.length()) {
            Err(e) => {
              self.budget.leave_depth()
              return Err(bottom_err(ResourceLimit, e.message()))
            }
            Ok(_) => ()
          }
          let outer_has_def = d.default_eliminated || has_any_default(d.items)
          let mut any_def = outer_has_def
          let branch_results : Array[Disjunct] = []
          for item in d.items {
            let next_pinned = pinned_embeds.copy()
            next_pinned.push(PinVal(cur_idx, item.value))
            let (inner_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
              self.eval_files_raw_with_expr(files, target_expr, next_pinned)
            })
            if !trapped.is_empty() {
              let fatal = pick_trapped_fatal(trapped)
              self.budget.record_matcher_fatal(fatal)
              self.budget.leave_depth()
              return Err(Bottom(fatal))
            }
            let inner = match inner_res {
              Err(limit_v) => {
                self.budget.leave_depth()
                return Err(limit_v)
              }
              Ok(r) => r
            }
            match
              self.budget.check_branches(
                branch_results.length() + inner.items.length(),
              ) {
              Err(e) => {
                self.budget.leave_depth()
                return Err(bottom_err(ResourceLimit, e.message()))
              }
              Ok(_) => ()
            }
            let branch_any_def = outer_has_def || inner.had_default
            if branch_any_def {
              any_def = true
            }
            for sub in inner.items {
              match sub.value {
                Bottom(berrs) if has_resource_limit_error(berrs) => {
                  self.budget.leave_depth()
                  return Err(Bottom(berrs))
                }
                _ => ()
              }
              let is_def = branch_any_def &&
                (!outer_has_def || item.is_default) &&
                (!inner.had_default || sub.is_default)
              branch_results.push({ value: sub.value, is_default: is_def, })
            }
          }
          self.budget.leave_depth()
          return Ok({ items: branch_results, had_default: any_def, })
        }
        _ => ()
      }
    }
  }
  let mut acc : Value = Top
  for i, file in files {
    let fval = self.eval_struct_decls_in_scope(
      file_scopes[i],
      file.decls,
      Some(pkg_scope),
      pre_scoped=Some(file_scoped_decls[i]),
    )
    acc = self.unify_with_deferred(acc, fval)
    match acc {
      Bottom(errs) if has_resource_limit_error(errs) => {
        self.budget.leave_depth()
        return Err(Bottom(errs))
      }
      _ => ()
    }
  }
  match target_expr {
    None => {
      self.budget.leave_depth()
      Ok(raw_single(acc))
    }
    Some(expr) => {
      let res = self.eval_expr_against_root_value(acc, expr)
      self.budget.leave_depth()
      res
    }
  }
}

///|
fn Evaluator::eval_expr_against_root_value(
  self : Evaluator,
  root_val : Value,
  expr : @syntax.Expr,
) -> Result[RawDisjunctResult, Value] {
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let out : Result[RawDisjunctResult, Value] = match root_val {
    Bottom(errs) =>
      if has_resource_limit_error(errs) {
        Err(Bottom(errs))
      } else {
        Ok(raw_single(Bottom(errs)))
      }
    Constrained(inner, _) => self.eval_expr_against_root_value(inner, expr)
    Disjunction(d) =>
      match self.budget.check_branches(d.items.length()) {
        Err(e) => Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => {
          let outer_has_def = d.default_eliminated || has_any_default(d.items)
          let mut any_def = outer_has_def
          let branch_results : Array[Disjunct] = []
          let mut limit_err : Value? = None
          for item in d.items {
            match self.eval_expr_against_root_value(item.value, expr) {
              Err(limit_v) => {
                limit_err = Some(limit_v)
                break
              }
              Ok(inner) => {
                match
                  self.budget.check_branches(
                    branch_results.length() + inner.items.length(),
                  ) {
                  Err(e) => {
                    limit_err = Some(bottom_err(ResourceLimit, e.message()))
                    break
                  }
                  Ok(_) => ()
                }
                let branch_any_def = outer_has_def || inner.had_default
                if branch_any_def {
                  any_def = true
                }
                for sub in inner.items {
                  match sub.value {
                    Bottom(berrs) if has_resource_limit_error(berrs) => {
                      limit_err = Some(Bottom(berrs))
                      break
                    }
                    _ => ()
                  }
                  let is_def = branch_any_def &&
                    (!outer_has_def || item.is_default) &&
                    (!inner.had_default || sub.is_default)
                  branch_results.push({ value: sub.value, is_default: is_def, })
                }
                if limit_err is Some(_) {
                  break
                }
              }
            }
          }
          match limit_err {
            Some(lv) => Err(lv)
            None => Ok({ items: branch_results, had_default: any_def, })
          }
        }
      }
    Struct(root_s) => {
      let eval_scope = self.new_scope(None, skip_optional_local=true)
      for f in root_s.fields {
        add_lexical_field(eval_scope, f.kind, f.name)
        eval_scope.fields.push({
          name: f.name,
          kind: f.kind,
          constraint: f.constraint,
          entries: [],
          state: Evaluated(f.value, None),
          plan_ctx_id: 0,
          plan_slot_idx: -1,
        })
      }
      let res = self.eval_expr_in_scope(eval_scope, expr)
      match res {
        Bottom(errs) if has_resource_limit_error(errs) => Err(Bottom(errs))
        _ => Ok(raw_single(res))
      }
    }
    _ => {
      let eval_scope = self.new_scope(None)
      let res = self.eval_expr_in_scope(eval_scope, expr)
      match res {
        Bottom(errs) if has_resource_limit_error(errs) => Err(Bottom(errs))
        _ => Ok(raw_single(res))
      }
    }
  }
  self.budget.leave_depth()
  out
}

///|
fn Evaluator::eval_files_impl(
  self : Evaluator,
  files : Array[@syntax.File],
) -> Value {
  match self.eval_files_raw(files, []) {
    Err(limit_v) => limit_v
    Ok(raw) => finalize_raw_disjuncts(raw, self.budget)
  }
}

///|
fn Evaluator::eval_files_expr_impl(
  self : Evaluator,
  files : Array[@syntax.File],
  expr : @syntax.Expr,
) -> Value {
  match self.eval_files_raw_with_expr(files, Some(expr), []) {
    Err(limit_v) => limit_v
    Ok(raw) => finalize_raw_disjuncts(raw, self.budget)
  }
}

///|
fn decode_utf8_bytes(bs : Bytes, span : @syntax.Span) -> Result[String, Value] {
  let buf = StringBuilder()
  let len = bs.length()
  let mut i = 0
  while i < len {
    let b0 = bs[i].to_int()
    if b0 <= 0x7F {
      buf.write_char(b0.to_char().unwrap())
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= len {
        return Err(
          bottom_err(
            InvalidOp,
            "cannot interpolate invalid UTF-8 bytes into string",
            span~,
          ),
        )
      }
      let b1 = bs[i + 1].to_int()
      if b1 < 0x80 || b1 > 0xBF {
        return Err(
          bottom_err(
            InvalidOp,
            "cannot interpolate invalid UTF-8 bytes into string",
            span~,
          ),
        )
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 2
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 >= len {
        return Err(
          bottom_err(
            InvalidOp,
            "cannot interpolate invalid UTF-8 bytes into string",
            span~,
          ),
        )
      }
      let b1 = bs[i + 1].to_int()
      let b2 = bs[i + 2].to_int()
      let b1_ok = if b0 == 0xE0 {
        b1 >= 0xA0 && b1 <= 0xBF
      } else if b0 == 0xED {
        b1 >= 0x80 && b1 <= 0x9F
      } else {
        b1 >= 0x80 && b1 <= 0xBF
      }
      if !b1_ok || b2 < 0x80 || b2 > 0xBF {
        return Err(
          bottom_err(
            InvalidOp,
            "cannot interpolate invalid UTF-8 bytes into string",
            span~,
          ),
        )
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 3
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 >= len {
        return Err(
          bottom_err(
            InvalidOp,
            "cannot interpolate invalid UTF-8 bytes into string",
            span~,
          ),
        )
      }
      let b1 = bs[i + 1].to_int()
      let b2 = bs[i + 2].to_int()
      let b3 = bs[i + 3].to_int()
      let b1_ok = if b0 == 0xF0 {
        b1 >= 0x90 && b1 <= 0xBF
      } else if b0 == 0xF4 {
        b1 >= 0x80 && b1 <= 0x8F
      } else {
        b1 >= 0x80 && b1 <= 0xBF
      }
      if !b1_ok || b2 < 0x80 || b2 > 0xBF || b3 < 0x80 || b3 > 0xBF {
        return Err(
          bottom_err(
            InvalidOp,
            "cannot interpolate invalid UTF-8 bytes into string",
            span~,
          ),
        )
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      buf.write_char(cp.to_char().unwrap())
      i += 4
    } else {
      return Err(
        bottom_err(
          InvalidOp,
          "cannot interpolate invalid UTF-8 bytes into string",
          span~,
        ),
      )
    }
  }
  Ok(buf.to_string())
}

///|
fn format_interp_scalar(
  ev : Evaluator,
  v : Value,
  span : @syntax.Span,
) -> Result[String, Value] {
  match v {
    Bottom(errs) => Err(Bottom(errs))
    String(s) => Ok(s)
    Int(n) => Ok(n.to_string())
    Float(d) => Ok(NumValue::Float(d).format())
    Bool(b) => Ok(if b { "true" } else { "false" })
    Null => Ok("null")
    Bytes(bs) => decode_utf8_bytes(bs, span)
    Struct(_) | List(_) => {
      let err_v = bottom_err(
        InvalidOp,
        "cannot interpolate \{value_kind_name(v)} into string",
        span~,
      )
      ev.record_value_failures(
        err_v,
        InvalidOperand,
        origin_span=span,
        origin_operand=ConcreteOperand,
      )
      Err(err_v)
    }
    _ => {
      let err_v = bottom_err(
        Incomplete,
        "cannot interpolate non-concrete value (\{value_kind_name(v)})",
        span~,
      )
      ev.record_value_failures(
        err_v,
        NonConcreteInterpolation,
        origin_span=span,
        origin_operand=DerivedConstraint,
      )
      Err(err_v)
    }
  }
}

///|
fn Evaluator::eval_string_interp(
  self : Evaluator,
  scope : Scope,
  parts : Array[@syntax.StringInterpPart],
  span : @syntax.Span,
) -> Value {
  let buf = StringBuilder()
  let max_out = self.budget.limits().max_output_bytes
  let max_out_i64 = max_out.to_int64()
  let mut total_bytes : Int64 = 0L
  for part in parts {
    match part {
      Text(t) => {
        total_bytes = add_utf8_bytes_bounded(total_bytes, t, max_out_i64)
        match check_output_bytes_i64(total_bytes, max_out, span) {
          Some(err_v) => return err_v
          None => ()
        }
        buf.write_string(t)
      }
      Expr(expr) => {
        let raw = self.eval_expr_in_scope(scope, expr)
        let resolved = self.resolve_for_op(raw)
        match format_interp_scalar(self, resolved, expr.span()) {
          Err(err_val) => return err_val
          Ok(text) => {
            total_bytes = add_utf8_bytes_bounded(total_bytes, text, max_out_i64)
            match check_output_bytes_i64(total_bytes, max_out, span) {
              Some(err_v) => return err_v
              None => ()
            }
            buf.write_string(text)
          }
        }
      }
    }
  }
  String(buf.to_string())
}

///|
fn Evaluator::eval_bytes_interp(
  self : Evaluator,
  scope : Scope,
  parts : Array[@syntax.BytesInterpPart],
  span : @syntax.Span,
) -> Value {
  let out : Array[Byte] = []
  for part in parts {
    match part {
      BytesChunk(bs) => {
        match self.budget.check_output_bytes(out.length() + bs.length()) {
          Err(e) => return bottom_err(ResourceLimit, e.message(), span~)
          Ok(_) => ()
        }
        for b in bs {
          out.push(b)
        }
      }
      Expr(expr) => {
        let raw = self.eval_expr_in_scope(scope, expr)
        let resolved = self.resolve_for_op(raw)
        match resolved {
          Bottom(errs) => return Bottom(errs)
          Bytes(bs) => {
            match self.budget.check_output_bytes(out.length() + bs.length()) {
              Err(e) => return bottom_err(ResourceLimit, e.message(), span~)
              Ok(_) => ()
            }
            for b in bs {
              out.push(b)
            }
          }
          _ =>
            match format_interp_scalar(self, resolved, expr.span()) {
              Err(err_val) => return err_val
              Ok(text) => {
                let max_out = self.budget.limits().max_output_bytes
                let total = add_utf8_bytes_bounded(
                  out.length().to_int64(),
                  text,
                  max_out.to_int64(),
                )
                match check_output_bytes_i64(total, max_out, span) {
                  Some(err_v) => return err_v
                  None => ()
                }
                encode_utf8_bytes(text, out)
              }
            }
        }
      }
    }
  }
  Bytes(Bytes::from_array(out))
}

///|
fn Evaluator::list_choice_leaf_arms(
  self : Evaluator,
  choice_pid : Int32,
) -> Array[(Int32, Bool)] {
  let out : Array[(Int32, Bool)] = []
  let stack : Array[(Int32, Bool)] = [(choice_pid, false)]
  let max_steps = self.budget.limits().max_depth * 8 + 1024
  let mut steps = 0
  while stack.length() > 0 && steps < max_steps {
    steps += 1
    let pair = stack.pop().unwrap()
    let (pid, inherited) = pair
    let cur = self.plan_unwrap_bindings(pid)
    match self.plan_nodes[cur] {
      PChoice(arms, _) => {
        let n = arms.length()
        for i in 0..<n {
          let arm = arms[n - 1 - i]
          stack.push((arm.plan, inherited || arm.is_default))
        }
      }
      _ => out.push((cur, inherited))
    }
  }
  out
}

///|
fn Evaluator::expand_list_for_positions(
  self : Evaluator,
  cur_scope : Scope,
  clauses : Array[@syntax.Clause],
  idx : Int32,
  body_expr : @syntax.Expr,
  key_opt : String?,
  val_name : String,
  positions : Array[Int32],
  start : ListExpansionState,
  self_field_depth~ : Int32 = -1,
  preparation~ : ListPreparationContext? = None,
  owner_iteration~ : Bool = false,
) -> Result[Array[ListExpansionState], Value] {
  let mut acc : Array[ListExpansionState] = [start]
  for i, pos in positions {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let mut rest_has_for = false
    for j in (idx + 1)..<clauses.length() {
      if clauses[j] is For(_, _, _, _) {
        rest_has_for = true
      }
    }
    let next : Array[ListExpansionState] = []
    for prefix in acc {
      let child = self.new_scope(Some(cur_scope))
      match key_opt {
        Some(kname) if kname != "_" => {
          let kv = Value::Int(BigInt::from_int(i))
          child.aliases.push({
            name: kname,
            target: ValueAlias(kv),
            state: Evaluated(kv, None),
          })
        }
        _ => ()
      }
      // Use a genuine per-binding plan token. Shared raw positions may denote
      // different elements/owners. Never route a read by the raw id alone.
      let position_binding = if owner_iteration {
        match self.plan_bind_ref(child.id, val_name, pos, Map([])) {
          Ok(id) => id
          Err(v) => return Err(v)
        }
      } else {
        pos
      }
      if owner_iteration {
        self.list_element_binding_ids.set(position_binding, true)
      }
      if val_name != "_" {
        let elem_val = Top
        child.aliases.push({
          name: val_name,
          target: ValueAlias(elem_val),
          state: Evaluated(elem_val, None),
        })
        child.element_terms.set(val_name, position_binding)
      }
      let frame_opt : ListReadFrame? = if owner_iteration {
        let origin_plan = position_binding
        let origin_parts : Map[Int32, Bool] = Map([(position_binding, true)])
        let frame : ListReadFrame = {
          origin_plan,
          origin_parts,
          reads: [],
          slot_prefixes: Map([]),
          recording: false,
          dep_stack: [],
          violation: None,
        }
        self.list_read_frames.push(frame)
        Some(frame)
      } else {
        None
      }
      let step_res : Result[Array[ListExpansionState], Value] = if rest_has_for ||
        prefix.support is Some(_) {
        self.expand_list_comp_variants(
          child,
          clauses,
          idx + 1,
          body_expr,
          prefix,
          self_field_depth~,
          preparation~,
        )
      } else {
        let fast_positions : Array[Int32] = []
        let fast_errs : Array[CueError] = []
        match
          self.eval_list_comp_clauses(
            child,
            clauses,
            idx + 1,
            body_expr,
            fast_positions,
            fast_errs,
            self_field_depth~,
            preparation~,
          ) {
          Err(v) => Err(v)
          Ok(_) =>
            if !fast_errs.is_empty() {
              Err(Bottom(dedup_sorted_errors(fast_errs)))
            } else {
              let terms = prefix.terms.copy()
              for term in fast_positions {
                terms.push(term)
              }
              let state : ListExpansionState = {
                support: prefix.support,
                terms,
                self_iteration_seen: prefix.self_iteration_seen,
                first_self_output_index: prefix.first_self_output_index,
                is_default: prefix.is_default,
              }
              Ok([state])
            }
        }
      }
      match frame_opt {
        Some(_) => ignore(self.list_read_frames.pop())
        None => ()
      }
      let step = match step_res {
        Ok(vs) => {
          match frame_opt {
            Some(f) =>
              match f.violation {
                Some(err) => return Err(Bottom([err]))
                None => ()
              }
            None => ()
          }
          vs
        }
        Err(Bottom(errs)) if owner_iteration => {
          let wrapped : Array[CueError] = []
          let seg = i.to_string()
          for err in errs {
            if err.kind == ValueConflict && err.path.is_empty() {
              wrapped.push(err.with_prefix(seg))
            } else {
              wrapped.push(err)
            }
          }
          return Err(Bottom(wrapped))
        }
        Err(v) => return Err(v)
      }
      for state in step {
        next.push(state)
      }
    }
    match self.budget.check_branches(next.length()) {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    acc = next
  }
  Ok(acc)
}

///|
fn Evaluator::expand_list_for_choice(
  self : Evaluator,
  cur_scope : Scope,
  clauses : Array[@syntax.Clause],
  idx : Int32,
  body_expr : @syntax.Expr,
  key_opt : String?,
  val_name : String,
  choice_pid : Int32,
  inherited : Bool,
  start : ListExpansionState,
  self_field_depth~ : Int32 = -1,
  preparation~ : ListPreparationContext? = None,
  owner_iteration~ : Bool = false,
) -> Result[Array[ListExpansionState], Value] {
  let arms = self.list_choice_leaf_arms(choice_pid)
  let out : Array[ListExpansionState] = []
  for pair in arms {
    let (arm_pid, arm_def) = pair
    let effective_def = inherited || arm_def
    match
      self.resolve_effective_list(arm_pid, demand=EffectiveListDemandIteration) {
      EffectiveListReady(shape) => {
        let vs = match
          self.expand_list_for_positions(
            cur_scope,
            clauses,
            idx,
            body_expr,
            key_opt,
            val_name,
            shape.positions,
            start,
            self_field_depth~,
            preparation~,
            owner_iteration~,
          ) {
          Err(v) => return Err(v)
          Ok(vs) => vs
        }
        for v in vs {
          out.push(list_expansion_with_default(v, effective_def))
        }
      }
      EffectiveListChoice(inner) | EffectiveListEquivalent(inner) => {
        let vs = match
          self.expand_list_for_choice(
            cur_scope,
            clauses,
            idx,
            body_expr,
            key_opt,
            val_name,
            inner,
            effective_def,
            start,
            self_field_depth~,
            preparation~,
            owner_iteration~,
          ) {
          Err(v) => return Err(v)
          Ok(vs) => vs
        }
        for v in vs {
          out.push(v)
        }
      }
      EffectiveListNeedChoice(v) => return Err(v)
      EffectiveListWaiting =>
        return Err(
          bottom_err(Incomplete, "incomplete list source in comprehension"),
        )
      EffectiveListFailed(v) => return Err(v)
      EffectiveListNotList =>
        return Err(
          bottom_err(TypeConflict, "cannot iterate over non-list source"),
        )
    }
  }
  Ok(out)
}

///|
fn Evaluator::expand_list_comp_variants(
  self : Evaluator,
  cur_scope : Scope,
  clauses : Array[@syntax.Clause],
  idx : Int32,
  body_expr : @syntax.Expr,
  start : ListExpansionState,
  self_field_depth~ : Int32 = -1,
  preparation~ : ListPreparationContext? = None,
) -> Result[Array[ListExpansionState], Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if idx >= clauses.length() {
    match self.budget.check_output_bytes(1) {
      Err(e) =>
        return Err(
          bottom_err(ResourceLimit, e.message(), span=body_expr.span()),
        )
      Ok(_) => ()
    }
    let term = match self.plan_or_expr(cur_scope, body_expr, Map([])) {
      Err(v) => return Err(v)
      Ok(term) => term
    }
    self.list_check_body_contribs(term, body_expr)
    let term = match self.list_yield_term(term) {
      Err(v) => return Err(v)
      Ok(id) => id
    }
    match self.append_supported_list_term(start, term) {
      Err(v) => return Err(v)
      Ok(state) => return Ok([state])
    }
  }
  match clauses[idx] {
    If(cond_expr, span) => {
      let frame_opt = if self.list_read_frames.length() > 0 {
        Some(self.list_read_frames[self.list_read_frames.length() - 1])
      } else {
        None
      }
      let previous = frame_opt is Some(active) && active.recording
      match frame_opt {
        Some(f) => f.recording = true
        None => ()
      }
      let cond_val = self.resolve_for_op(
        self.eval_expr_in_scope(cur_scope, cond_expr),
      )
      match frame_opt {
        Some(f) => f.recording = previous
        None => ()
      }
      match cond_val {
        Bottom(cerrs) if has_resource_limit_error(cerrs) => Err(Bottom(cerrs))
        Bottom(cerrs) => Err(Bottom(cerrs))
        Bool(true) =>
          self.expand_list_comp_variants(
            cur_scope,
            clauses,
            idx + 1,
            body_expr,
            start,
            self_field_depth~,
            preparation~,
          )
        Bool(false) => Ok([start])
        _ => {
          let kind = if is_concrete_value(cond_val) {
            TypeConflict
          } else {
            Incomplete
          }
          Err(
            Bottom([
              CueError::new(
                kind,
                "`if` condition must be bool, got \{value_kind_name(cond_val)}",
                span~,
              ),
            ]),
          )
        }
      }
    }
    Let(name, expr, _) => {
      let child = self.new_scope(Some(cur_scope))
      child.lets.push({ name, expr, decl_scope: cur_scope, state: Unstarted, })
      self.expand_list_comp_variants(
        child,
        clauses,
        idx + 1,
        body_expr,
        start,
        self_field_depth~,
        preparation~,
      )
    }
    For(key_opt, val_name, source_expr, cspan) => {
      match preparation {
        Some(prep) =>
          match
            self.resolve_owned_iteration_input(
              cur_scope, source_expr, prep, start,
            ) {
            Err(v) => return Err(v)
            Ok(NotOwnedIteration) => ()
            Ok(OwnedPositions(snapshot)) => {
              let next_state = list_expansion_mark_self_iteration(start)
              return self.expand_list_for_positions(
                cur_scope,
                clauses,
                idx,
                body_expr,
                key_opt,
                val_name,
                snapshot.positions,
                next_state,
                self_field_depth~,
                preparation~,
                owner_iteration=true,
              )
            }
            Ok(OwnedChoice(choice_pid)) =>
              return self.expand_list_for_choice(
                cur_scope,
                clauses,
                idx,
                body_expr,
                key_opt,
                val_name,
                choice_pid,
                false,
                start,
                self_field_depth~,
                preparation~,
                owner_iteration=true,
              )
            Ok(OwnedWaiting) => {
              self.plan_pending = true
              return Err(
                bottom_err(
                  Incomplete,
                  "incomplete list source in comprehension",
                ),
              )
            }
            Ok(OwnedFailed(v)) => return Err(v)
          }
        None => ()
      }
      let planned = match
        self.plan_operand_with_boundary(cur_scope, source_expr, [], Map([])) {
        Err(v) => return Err(v)
        Ok(None) => EffectiveListNotList
        Ok(Some(op)) =>
          match self.admit_planned_operand(op, OperandIteration) {
            OperandReady(id) =>
              self.resolve_effective_list(
                id,
                demand=EffectiveListDemandIteration,
                owner=None,
                preparation=None,
              )
            OperandWaiting => EffectiveListWaiting
            OperandFailed(v) => EffectiveListFailed(v)
          }
      }
      match planned {
        EffectiveListReady(shape) =>
          self.expand_list_for_positions(
            cur_scope,
            clauses,
            idx,
            body_expr,
            key_opt,
            val_name,
            shape.positions,
            start,
            self_field_depth~,
            preparation~,
          )
        EffectiveListChoice(choice_pid) | EffectiveListEquivalent(choice_pid) =>
          self.expand_list_for_choice(
            cur_scope,
            clauses,
            idx,
            body_expr,
            key_opt,
            val_name,
            choice_pid,
            false,
            start,
            self_field_depth~,
            preparation~,
          )
        EffectiveListNeedChoice(v) => Err(v)
        EffectiveListWaiting =>
          Err(bottom_err(Incomplete, "incomplete list source in comprehension"))
        EffectiveListFailed(v) => Err(v)
        EffectiveListNotList => {
          let prev_min_cycle = self.min_cycle_depth
          self.min_cycle_depth = -1
          let src = self.resolve_for_op(
            self.eval_expr_in_scope(cur_scope, source_expr),
          )
          let hit_min_cycle = self.min_cycle_depth
          self.min_cycle_depth = merge_min_cycle_depth(
            prev_min_cycle, hit_min_cycle,
          )
          match src {
            Bottom(errs) if has_resource_limit_error(errs) => Err(Bottom(errs))
            Bottom(errs) =>
              if all_cycle_errors(errs) {
                Err(
                  Bottom([
                    CueError::new(
                      CycleError,
                      "comprehension source references itself",
                      span=cspan,
                    ),
                  ]),
                )
              } else {
                Err(Bottom(errs))
              }
            Struct(s) => {
              let mut acc : Array[ListExpansionState] = [start]
              for f in s.iteration_fields() {
                if struct_iter_required_error(f, cspan) is Some(err) {
                  return Err(err)
                }
                if f.kind != Regular || f.constraint != Normal {
                  continue
                }
                match self.budget.consume_step() {
                  Err(e) =>
                    return Err(
                      bottom_err(ResourceLimit, e.message(), span=cspan),
                    )
                  Ok(_) => ()
                }
                let bindings : Array[(String, Value)] = []
                match key_opt {
                  Some(kname) if kname != "_" =>
                    bindings.push((kname, String(f.name)))
                  _ => ()
                }
                if val_name != "_" {
                  bindings.push((val_name, f.value))
                }
                let next : Array[ListExpansionState] = []
                for prefix in acc {
                  let child = self.new_scope(Some(cur_scope))
                  for pair in bindings {
                    let (bname, bval) = pair
                    child.aliases.push({
                      name: bname,
                      target: ValueAlias(bval),
                      state: Evaluated(bval, None),
                    })
                  }
                  let step = match
                    self.expand_list_comp_variants(
                      child,
                      clauses,
                      idx + 1,
                      body_expr,
                      prefix,
                      self_field_depth~,
                      preparation~,
                    ) {
                    Err(v) => return Err(v)
                    Ok(vs) => vs
                  }
                  for state in step {
                    next.push(state)
                  }
                }
                acc = next
              }
              Ok(acc)
            }
            List(l) => {
              let mut acc : Array[ListExpansionState] = [start]
              for i, elem in l.elems {
                match self.budget.consume_step() {
                  Err(e) =>
                    return Err(
                      bottom_err(ResourceLimit, e.message(), span=cspan),
                    )
                  Ok(_) => ()
                }
                let bindings : Array[(String, Value)] = []
                match key_opt {
                  Some(kname) if kname != "_" => {
                    let kv = Value::Int(BigInt::from_int(i))
                    bindings.push((kname, kv))
                  }
                  _ => ()
                }
                if val_name != "_" {
                  bindings.push((val_name, elem))
                }
                let next : Array[ListExpansionState] = []
                for prefix in acc {
                  let child = self.new_scope(Some(cur_scope))
                  for pair in bindings {
                    let (bname, bval) = pair
                    child.aliases.push({
                      name: bname,
                      target: ValueAlias(bval),
                      state: Evaluated(bval, None),
                    })
                  }
                  let step = match
                    self.expand_list_comp_variants(
                      child,
                      clauses,
                      idx + 1,
                      body_expr,
                      prefix,
                      self_field_depth~,
                      preparation~,
                    ) {
                    Err(v) => return Err(v)
                    Ok(vs) => vs
                  }
                  for state in step {
                    next.push(state)
                  }
                }
                acc = next
              }
              Ok(acc)
            }
            other => {
              let kind = if is_concrete_value(other) {
                TypeConflict
              } else {
                Incomplete
              }
              Err(
                Bottom([
                  CueError::new(
                    kind,
                    "cannot iterate over \{value_kind_name(other)} in `for` clause",
                    span=cspan,
                  ),
                ]),
              )
            }
          }
        }
      }
    }
  }
}

///|
fn Evaluator::expand_list_template(
  self : Evaluator,
  scope : Scope,
  elems : Array[@syntax.ListElem],
  tail : @syntax.Expr?,
  open_list : Bool,
  preparation~ : ListPreparationContext? = None,
) -> Result[EffectiveListOutcome, Value] {
  let initial = match self.initialize_list_expansion_state(preparation) {
    Err(v) => return Err(v)
    Ok(state) => state
  }
  let mut variants : Array[ListExpansionState] = [initial]
  for elem in elems {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match elem {
      Expr(e) => {
        let id = match self.plan_or_expr(scope, e, Map([])) {
          Err(v) => return Err(v)
          Ok(id) => id
        }
        let next : Array[ListExpansionState] = []
        for prefix in variants {
          match self.append_supported_list_term(prefix, id) {
            Err(v) => return Err(v)
            Ok(state) => next.push(state)
          }
        }
        variants = next
      }
      Comprehension(clauses, body, _) => {
        let limit = self.budget.limits().max_disjunction_branches
        let limit64 = limit.to_int64()
        let next : Array[ListExpansionState] = []
        for prefix in variants {
          let comp_variants = match
            self.expand_list_comp_variants(
              scope,
              clauses,
              0,
              body,
              prefix,
              self_field_depth=current_field_active_depth(self),
              preparation~,
            ) {
            Err(v) => return Err(v)
            Ok(vs) => vs
          }
          for next_variant in comp_variants {
            let new_len = next.length().to_int64() + 1
            if new_len > limit64 {
              let actual : Int32 = if new_len > 2147483647L {
                2147483647
              } else {
                new_len.to_int()
              }
              return Err(
                bottom_err(
                  ResourceLimit,
                  LimitError::DisjunctionBranchesExceeded(actual, limit).message(),
                ),
              )
            }
            next.push(next_variant)
          }
        }
        variants = next
      }
    }
  }
  let tails : Array[Int32] = []
  if tail is Some(e) {
    match self.plan_or_expr(scope, e, Map([])) {
      Err(v) => return Err(v)
      Ok(id) => tails.push(id)
    }
  }
  if variants.length() == 1 {
    return Ok(
      EffectiveListReady({ positions: variants[0].terms, tails, open_list, }),
    )
  }
  let arms : Array[PlanChoiceArm] = []
  let mut had_default = false
  for v in variants {
    let pid = match self.alloc_plan(PList(v.terms)) {
      Err(v) => return Err(v)
      Ok(id) => id
    }
    if v.is_default {
      had_default = true
    }
    arms.push({ plan: pid, is_default: v.is_default, })
  }
  let choice_pid = match self.alloc_plan(PChoice(arms, had_default)) {
    Err(v) => return Err(v)
    Ok(id) => id
  }
  Ok(EffectiveListChoice(choice_pid))
}

///|
fn find_self_struct_alias(scope : Scope, name : String) -> Scope? {
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    for ab in sc.aliases {
      if ab.name == name {
        return match ab.target {
          SelfStructAlias(target_scope) => Some(target_scope)
          _ => None
        }
      }
    }
    cur = sc.parent
  }
  None
}

///|
fn Evaluator::select_from_value(
  self : Evaluator,
  raw_target : Value,
  label : @syntax.SelectorLabel,
  span : @syntax.Span,
) -> Value {
  let target = self.resolve_for_op(raw_target)
  match target {
    Bottom(errs) => Bottom(errs)
    Struct(s) => {
      let (kind, name) = match label {
        Ident(n, k) => (k, n)
        StringLit(n) => (@syntax.IdentKind::Regular, n)
      }
      match find_field_index(s.fields, kind, name) {
        Some(idx) => {
          let f = s.fields[idx]
          if f.constraint == Optional {
            self.eval_bottom_failure(
              AbsentOptionalRead,
              UndefinedRef,
              "optional field `\{name}` is not present",
              span~,
              origin_slot=name,
            )
          } else {
            f.value
          }
        }
        None =>
          self.eval_bottom_failure(
            MissingProjection,
            UndefinedRef,
            "field `\{name}` not found",
            span~,
            origin_slot=name,
          )
      }
    }
    _ =>
      if is_concrete_value(target) {
        self.eval_bottom_failure(
          InvalidOperand,
          InvalidOp,
          "cannot select field on \{value_kind_name(target)}",
          span~,
          origin_operand=ConcreteOperand,
        )
      } else {
        self.eval_bottom_failure(
          NonConcreteOperation,
          Incomplete,
          "cannot select field on non-concrete \{value_kind_name(target)}",
          span~,
          origin_operand=DerivedConstraint,
        )
      }
  }
}

///|
fn Evaluator::eval_selector_with_use(
  self : Evaluator,
  scope : Scope,
  target_expr : @syntax.Expr,
  label : @syntax.SelectorLabel,
  span : @syntax.Span,
  read_use : ReadUse,
) -> Value {
  match target_expr {
    Ident(aname, Regular, _) => {
      match find_self_struct_alias(scope, aname) {
        Some(target_scope) => {
          let (kind, name) = match label {
            Ident(n, k) => (k, n)
            StringLit(n) => (@syntax.IdentKind::Regular, n)
          }
          match
            self.lookup_field_in_single_scope(
              target_scope, kind, name, span, true,
            ) {
            Err(limit_v) => return limit_v
            Ok((true, _, acc)) => return acc
            Ok((false, true, _)) =>
              return self.eval_bottom_failure(
                AbsentOptionalRead,
                UndefinedRef,
                "optional field `\{name}` is not present",
                span~,
                origin_slot=name,
              )
            Ok((false, false, _)) =>
              return self.eval_bottom_failure(
                MissingProjection,
                UndefinedRef,
                "field `\{name}` not found",
                span~,
                origin_slot=name,
              )
          }
        }
        None => ()
      }
      match self.resolve_import_for_call(scope, aname, span) {
        Err(limit_v) => return limit_v
        Ok(Some(full_path)) =>
          match self.imported_packages.get(full_path) {
            Some(pkg_val) =>
              match label {
                Ident(member_name, Hidden) | Ident(member_name, HiddenDef) =>
                  return self.eval_bottom_failure(
                    StaticReferenceError,
                    UndefinedRef,
                    "cannot reference hidden identifier `\{member_name}` from imported package `\{full_path}`",
                    span~,
                  )
                _ => return self.select_from_value(pkg_val, label, span)
              }
            None =>
              match label {
                Ident(member_name, Regular) =>
                  match self.pkg_value_resolver {
                    Some(resolver) =>
                      match resolver(full_path, member_name, self.budget) {
                        Some(v) => return v
                        None =>
                          return self.eval_bottom_failure(
                            InvalidOperand,
                            InvalidOp,
                            "unknown stdlib member `\{full_path}.\{member_name}`",
                            span~,
                            origin_operand=ConcreteOperand,
                          )
                      }
                    None =>
                      return bottom_err(
                        InvalidOp,
                        "stdlib member `\{full_path}.\{member_name}` requires a package value resolver",
                        span~,
                      )
                  }
                Ident(member_name, Def) =>
                  return bottom_err(
                    InvalidOp,
                    "unknown stdlib member `\{full_path}.#\{member_name}`",
                    span~,
                  )
                Ident(member_name, Hidden) | Ident(member_name, HiddenDef) =>
                  return bottom_err(
                    InvalidOp,
                    "unknown stdlib member `\{full_path}.\{member_name}`",
                    span~,
                  )
                StringLit(member_name) =>
                  return bottom_err(
                    InvalidOp,
                    "unknown stdlib member `\{full_path}.\"\{member_name}\"`",
                    span~,
                  )
              }
          }
        Ok(None) => ()
      }
    }
    _ => ()
  }
  let raw_target = self.eval_expr_in_scope_with_use(
    scope, target_expr, read_use,
  )
  self.select_from_value(raw_target, label, span)
}

///|
fn Evaluator::open_index_result(
  self : Evaluator,
  tail : Value?,
  idx : Int32,
) -> Value {
  // Preserve the abstract constraint for schema inspection and replay any
  // deferred matcher failures. A concrete tail never creates a position.
  if tail is Some(t) {
    if t is Bottom(errs) {
      if self.budget.replay_deferred_matcher_fatal(errs) is Some(limit) {
        return Bottom([limit])
      }
      return t
    }
    if !is_concrete_value(t) {
      return t
    }
  }
  bottom_err(InvalidOp, "list index \{idx} out of bounds")
}

///|
fn Evaluator::eval_index_with_use(
  self : Evaluator,
  scope : Scope,
  target_expr : @syntax.Expr,
  index_expr : @syntax.Expr,
  span : @syntax.Span,
  read_use : ReadUse,
) -> Value {
  if !self.list_frames.is_empty() &&
    unwrap_plan_parens(target_expr) is Ident(name, kind, _) {
    let mut cur : Scope? = Some(scope)
    while cur is Some(sc) {
      if kind == Regular &&
        (
          sc.aliases.any(fn(a) { a.name == name }) ||
          sc.lets.any(fn(l) { l.name == name })
        ) {
        break
      }
      if scope_has_lexical_field(sc, kind, name) {
        if find_lexical_field_group_owner(sc, kind, name) is Some((_, fg)) {
          for frame in self.list_frames {
            if frame.owner is Some(owner) && physical_equal(owner, fg) {
              let key = self.resolve_for_op(
                self.eval_expr_in_scope_with_use(scope, index_expr, read_use),
              )
              guard key is Int(n) else {
                return if key.is_bottom() {
                  key
                } else {
                  bottom_err(InvalidOp, "list index must be integer")
                }
              }
              if n < 0N || n >= BigInt::from_int(frame.shape.positions.length()) {
                return bottom_err(InvalidOp, "list index out of bounds")
              }
              return match self.force_list_position(frame, n.to_int()) {
                PlanReady(v, _) => v
                PlanPending => {
                  self.plan_pending = true
                  Top
                }
              }
            }
          }
        }
        break
      }
      cur = sc.parent
    }
  }
  let target = self.resolve_for_op(
    self.eval_expr_in_scope_with_use(scope, target_expr, read_use),
  )
  let index = self.resolve_for_op(
    self.eval_expr_in_scope_with_use(scope, index_expr, read_use),
  )
  match (target, index) {
    (Bottom(ea), Bottom(eb)) => Bottom(merge_errors(ea, eb))
    (Bottom(e), _) | (_, Bottom(e)) => Bottom(e)
    (List(l), Int(i)) => {
      let zero = BigInt::from_int(0)
      if i < zero {
        return bottom_err(
          InvalidOp,
          "list index \{i.to_string()} out of bounds",
          span~,
        )
      }
      let len_big = BigInt::from_int(l.elems.length())
      if i < len_big {
        l.elems[i.to_int()]
      } else {
        self.open_index_result(l.tail, i.to_int())
      }
    }
    (Struct(s), String(name)) =>
      match find_field_index(s.fields, Regular, name) {
        Some(idx) => {
          let f = s.fields[idx]
          if f.constraint == Optional {
            bottom_err(
              UndefinedRef,
              "optional field `\{name}` is not present",
              span~,
            )
          } else {
            f.value
          }
        }
        None => bottom_err(UndefinedRef, "field `\{name}` not found", span~)
      }
    _ =>
      if !is_concrete_value(target) || !is_concrete_value(index) {
        bottom_err(
          Incomplete,
          "indexing requires concrete target and index",
          span~,
        )
      } else {
        bottom_err(
          InvalidOp,
          "cannot index \{value_kind_name(target)} with \{value_kind_name(index)}",
          span~,
        )
      }
  }
}

///|
fn Evaluator::eval_slice_with_use(
  self : Evaluator,
  scope : Scope,
  target_expr : @syntax.Expr,
  low_expr : @syntax.Expr?,
  high_expr : @syntax.Expr?,
  span : @syntax.Span,
  read_use : ReadUse,
) -> Value {
  let slice_expr = @syntax.Expr::Slice(target_expr, low_expr, high_expr, span)
  match self.plan_term_for_expr(scope, slice_expr) {
    Err(v) => return v
    Ok(Some(pid)) =>
      match self.plan_slice_expr_supported(pid) {
        Err(v) => return v
        Ok(true) => return self.materialize_plan(pid)
        Ok(false) => ()
      }
    Ok(None) => ()
  }
  let target = self.resolve_for_op(
    self.eval_expr_in_scope_with_use(scope, target_expr, read_use),
  )
  let elems = match target {
    Bottom(errs) => return Bottom(errs)
    List(l) => l.elems
    _ =>
      if is_concrete_value(target) {
        return bottom_err(
          InvalidOp,
          "cannot slice \{value_kind_name(target)}",
          span~,
        )
      } else {
        return bottom_err(
          Incomplete,
          "cannot slice non-concrete \{value_kind_name(target)}",
          span~,
        )
      }
  }
  let len = elems.length()
  let lo = match low_expr {
    None => 0
    Some(le) => {
      let lv = self.resolve_for_op(
        self.eval_expr_in_scope_with_use(scope, le, read_use),
      )
      match lv {
        Bottom(errs) => return Bottom(errs)
        Int(n) =>
          match bigint_to_nonneg_int(n, len) {
            Some(v) => v
            None =>
              return bottom_err(
                InvalidOp,
                "slice lower bound \{n.to_string()} out of range [0:\{len}]",
                span~,
              )
          }
        _ =>
          return bottom_err(
            if is_concrete_value(lv) {
              InvalidOp
            } else {
              Incomplete
            },
            "slice lower bound must be an integer",
            span~,
          )
      }
    }
  }
  let hi = match high_expr {
    None => len
    Some(he) => {
      let hv = self.resolve_for_op(
        self.eval_expr_in_scope_with_use(scope, he, read_use),
      )
      match hv {
        Bottom(errs) => return Bottom(errs)
        Int(n) =>
          match bigint_to_nonneg_int(n, len) {
            Some(v) => v
            None =>
              return bottom_err(
                InvalidOp,
                "slice upper bound \{n.to_string()} out of range [0:\{len}]",
                span~,
              )
          }
        _ =>
          return bottom_err(
            if is_concrete_value(hv) {
              InvalidOp
            } else {
              Incomplete
            },
            "slice upper bound must be an integer",
            span~,
          )
      }
    }
  }
  if lo > hi {
    return bottom_err(InvalidOp, "invalid slice bounds [\{lo}:\{hi}]", span~)
  }
  let sliced : Array[Value] = []
  for i in lo..<hi {
    sliced.push(elems[i])
  }
  List({ elems: sliced, tail: None, })
}

///|
fn Evaluator::eval_builtin_call(
  self : Evaluator,
  scope : Scope,
  name : String,
  spelling : String,
  args : Array[@syntax.Expr],
  span : @syntax.Span,
) -> Value {
  match name {
    "close" => {
      if args.length() != 1 {
        return bottom_err(
          InvalidArg,
          "close() expects 1 argument, got \{args.length()}",
          span~,
        )
      }
      let v = self.eval_expr_in_scope(scope, args[0])
      if v.is_bottom() {
        v
      } else {
        self.close_argument_value(v)
      }
    }
    "len" => {
      if args.length() != 1 {
        return bottom_err(
          InvalidArg,
          "len() expects 1 argument, got \{args.length()}",
          span~,
        )
      }
      let (raw_or, trapped) = self.budget.with_matcher_fatal_trap(fn() {
        self.eval_expr_in_scope(scope, args[0])
      })
      if !trapped.is_empty() {
        let fatal = pick_trapped_fatal(trapped)
        self.budget.record_matcher_fatal(fatal)
        return Bottom(fatal)
      }
      let v = self.resolve_for_op(raw_or)
      match v {
        Bottom(errs) => Bottom(errs)
        String(s) => Int(BigInt::from_int64(utf8_byte_len(s)))
        Bytes(bs) => Int(BigInt::from_int(bs.length()))
        List(l) =>
          match l.tail {
            Some(_) =>
              bottom_err(Incomplete, "len() requires a closed list", span~)
            None => Int(BigInt::from_int(l.elems.length()))
          }
        Struct(s) => {
          let mut count = 0
          for f in s.fields {
            if f.kind == Regular && f.constraint != Optional {
              count += 1
            }
          }
          Int(BigInt::from_int(count))
        }
        _ =>
          if is_concrete_value(v) {
            bottom_err(
              InvalidArg,
              "len() does not support \{value_kind_name(v)}",
              span~,
            )
          } else {
            bottom_err(Incomplete, "len() requires a concrete value", span~)
          }
      }
    }
    "and" => {
      if args.length() != 1 {
        return bottom_err(
          InvalidArg,
          "and() expects 1 argument, got \{args.length()}",
          span~,
        )
      }
      let call_expr = @syntax.Expr::Call(
        @syntax.Expr::Ident(spelling, @syntax.IdentKind::Regular, span),
        args,
        span,
      )
      match self.plan_term_for_expr(scope, call_expr) {
        Err(v) => return v
        Ok(Some(pid)) => return self.materialize_plan(pid)
        Ok(None) => ()
      }
      let (raw_or, trapped) = self.budget.with_matcher_fatal_trap(fn() {
        self.eval_expr_in_scope(scope, args[0])
      })
      if !trapped.is_empty() {
        let fatal = pick_trapped_fatal(trapped)
        self.budget.record_matcher_fatal(fatal)
        return Bottom(fatal)
      }
      let v = self.resolve_for_op(raw_or)
      match v {
        Bottom(errs) => Bottom(errs)
        List(l) => {
          let mut acc : Value = Top
          for elem in l.elems {
            acc = self.unify_with_deferred(acc, elem)
            match acc {
              Bottom(errs) if has_resource_limit_error(errs) =>
                return Bottom(errs)
              _ => ()
            }
          }
          acc
        }
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidArg
            } else {
              Incomplete
            },
            "and() expects a list argument",
            span~,
          )
      }
    }
    "or" => {
      if args.length() != 1 {
        return bottom_err(
          InvalidArg,
          "or() expects 1 argument, got \{args.length()}",
          span~,
        )
      }
      let call_expr = @syntax.Expr::Call(
        @syntax.Expr::Ident(spelling, @syntax.IdentKind::Regular, span),
        args,
        span,
      )
      match self.plan_term_for_expr(scope, call_expr) {
        Err(v) => return v
        Ok(Some(pid)) => return self.materialize_plan(pid)
        Ok(None) => ()
      }
      let (raw_or, trapped) = self.budget.with_matcher_fatal_trap(fn() {
        self.eval_expr_in_scope(scope, args[0])
      })
      if !trapped.is_empty() {
        let fatal = pick_trapped_fatal(trapped)
        self.budget.record_matcher_fatal(fatal)
        return Bottom(fatal)
      }
      let v = self.resolve_for_op(raw_or)
      match v {
        Bottom(errs) => Bottom(errs)
        List(l) => {
          if l.elems.is_empty() {
            return bottom_err(ValueConflict, "empty list in call to or", span~)
          }
          let items : Array[Disjunct] = []
          for elem in l.elems {
            items.push({ value: elem, is_default: false, })
          }
          make_disjunction(items, self.budget)
        }
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidArg
            } else {
              Incomplete
            },
            "or() expects a list argument",
            span~,
          )
      }
    }
    "matchN" => {
      if args.length() != 2 {
        return bottom_err(
          InvalidArg,
          "matchN() expects 2 arguments, got \{args.length()}",
          span~,
        )
      }
      let count_arg = self.eval_expr_in_scope(scope, args[0])
      match count_arg {
        Bottom(errs) => return Bottom(errs)
        _ => ()
      }
      let int_domain : Value = NumKind(NumBounds::of_kind(Int))
      let eff_count = self.unify_with_deferred(count_arg, int_domain)
      match eff_count {
        Bottom(errs) => {
          if has_resource_limit_error(errs) {
            return Bottom(errs)
          }
          return bottom_err(
            InvalidArg,
            "matchN() count argument must be compatible with int",
            span~,
          )
        }
        _ => ()
      }
      let patterns_val : Value = match args[1] {
        List(list_elems, None, false, _) => {
          let mut all_simple = true
          for le in list_elems {
            if !(le is Expr(_)) {
              all_simple = false
              break
            }
          }
          if all_simple {
            let pat_vals : Array[Value] = []
            let pat_errs : Array[CueError] = []
            for i, le in list_elems {
              match le {
                Expr(pe) => {
                  let pv = self.eval_expr_in_scope(scope, pe)
                  match pv {
                    Bottom(verrs) => {
                      if has_resource_limit_error(verrs) {
                        return Bottom(verrs)
                      }
                      for err in verrs {
                        match err.kind {
                          ValueConflict
                          | TypeConflict
                          | BoundsConflict
                          | RegexConflict
                          | FieldNotAllowed
                          | MissingRequired => ()
                          _ =>
                            pat_errs.push(
                              self.prefix_eval_failure_error(err, i.to_string()),
                            )
                        }
                      }
                      pat_vals.push(pv)
                    }
                    _ => pat_vals.push(pv)
                  }
                }
                _ => ()
              }
            }
            if !pat_errs.is_empty() {
              Bottom(dedup_sorted_errors(pat_errs))
            } else {
              List({ elems: pat_vals, tail: None, })
            }
          } else {
            let raw_patterns = self.eval_expr_in_scope(scope, args[1])
            match raw_patterns {
              List(_) | Bottom(_) => raw_patterns
              _ => self.resolve_for_op(raw_patterns)
            }
          }
        }
        _ => {
          let raw_patterns = self.eval_expr_in_scope(scope, args[1])
          match raw_patterns {
            List(_) | Bottom(_) => raw_patterns
            _ => self.resolve_for_op(raw_patterns)
          }
        }
      }
      match patterns_val {
        Bottom(errs) => Bottom(errs)
        List(l) =>
          match l.tail {
            Some(_) =>
              bottom_err(
                InvalidArg,
                "matchN() patterns argument must be a closed list",
                span~,
              )
            None =>
              make_constrained(Top, [MatchN(eff_count, l.elems)], self.budget)
          }
        _ =>
          bottom_err(
            if is_concrete_value(patterns_val) {
              InvalidArg
            } else {
              Incomplete
            },
            "matchN() patterns argument must be a list",
            span~,
          )
      }
    }
    "div" | "mod" | "quo" | "rem" => {
      if args.length() != 2 {
        return bottom_err(
          InvalidArg,
          "\{name}() expects 2 arguments, got \{args.length()}",
          span~,
        )
      }
      let lhs = self.resolve_for_op(self.eval_expr_in_scope(scope, args[0]))
      let rhs = self.resolve_for_op(self.eval_expr_in_scope(scope, args[1]))
      eval_int_div_op(name, lhs, rhs, span)
    }
    _ =>
      bottom_err(
        InvalidOp,
        "builtin or function `\{name}` is not supported",
        span~,
      )
  }
}

///|
fn Evaluator::resolve_import_for_call(
  self : Evaluator,
  scope : Scope,
  alias_name : String,
  span : @syntax.Span,
) -> Result[String?, Value] {
  if !has_any_import_named(scope, alias_name) {
    return Ok(None)
  }
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    for ab in sc.aliases {
      if ab.name == alias_name {
        return Ok(None)
      }
    }
    for lb in sc.lets {
      if lb.name == alias_name {
        return Ok(None)
      }
    }
    match
      self.lookup_lexical_field_in_single_scope(
        sc,
        Regular,
        alias_name,
        span,
        sc.skip_optional_local,
      ) {
      Err(limit_v) => return Err(limit_v)
      Ok((true, _, _)) => return Ok(None)
      Ok((false, _, _)) => ()
    }
    match find_scope_import(sc, alias_name) {
      Some(full_path) => return Ok(Some(full_path))
      None => ()
    }
    cur = sc.parent
  }
  Ok(None)
}

///|
priv enum CmpTemplateDecl {
  AstDecl(Scope, @syntax.Decl)
  ValueSchema(StructValue)
}

///|
priv enum CmpTemplateResult {
  FastOrder
  Template(Array[CmpTemplateDecl])
}

///|
fn list_comparer_struct_value() -> StructValue {
  StructValue::normalized(
    [
      { name: "T", kind: Regular, constraint: Normal, value: Top, },
      { name: "x", kind: Regular, constraint: Normal, value: Top, },
      { name: "y", kind: Regular, constraint: Normal, value: Top, },
      { name: "less", kind: Regular, constraint: Normal, value: BoolKind, },
    ],
    [],
    [],
    false,
  )
}

///|
fn cmp_label_matches_selector(
  fl : @syntax.FieldLabel,
  sel : @syntax.SelectorLabel,
) -> Bool {
  match (fl.label, sel) {
    (Ident(n1, k1, _), Ident(n2, k2)) => k1 == k2 && n1 == n2
    (StringLit(n1, _), Ident(n2, Regular)) => n1 == n2
    (StringLit(n1, _), StringLit(n2)) => n1 == n2
    (Ident(n1, Regular, _), StringLit(n2)) => n1 == n2
    _ => false
  }
}

///|
fn cmp_selector_label_parts(
  sel : @syntax.SelectorLabel,
) -> (@syntax.IdentKind, String) {
  match sel {
    Ident(n, k) => (k, n)
    StringLit(n) => (Regular, n)
  }
}

///|
fn cmp_merge_template_results(
  results : Array[CmpTemplateResult],
  fn_name : String,
  span : @syntax.Span,
) -> Result[CmpTemplateResult, Array[CueError]] {
  if results.is_empty() {
    return Err([
      CueError::new(
        InvalidArg,
        "list.\{fn_name}: comparator must be a struct or list.Ascending / list.Descending",
        span~,
      ),
    ])
  }
  if results.length() == 1 {
    return Ok(results[0])
  }
  let merged : Array[CmpTemplateDecl] = []
  for r in results {
    match r {
      FastOrder =>
        return Err([
          CueError::new(
            InvalidArg,
            "list.\{fn_name}: cannot combine order constant in comparator",
            span~,
          ),
        ])
      Template(decls) =>
        for d in decls {
          merged.push(d)
        }
    }
  }
  Ok(Template(merged))
}

///|
fn Evaluator::resolve_cmp_field_group(
  self : Evaluator,
  fg : FieldGroup,
  span : @syntax.Span,
  fn_name : String,
  visited : Array[(Int32, String)],
) -> Result[CmpTemplateResult, Array[CueError]] {
  if fg.entries.is_empty() {
    return Err([
      CueError::new(
        InvalidArg,
        "list.\{fn_name}: comparator must be a struct or list.Ascending / list.Descending",
        span~,
      ),
    ])
  }
  let parts : Array[CmpTemplateResult] = []
  for entry in fg.entries {
    let expr = match entry.payload {
      FieldExpr(expr) => expr
      FieldValue(_, _, _) =>
        return Err([
          CueError::new(
            InvalidArg,
            "list.\{fn_name}: comparator entry must be an expression",
            span~,
          ),
        ])
    }
    match
      self.resolve_cmp_template_expr(entry.scope, expr, span, fn_name, visited) {
      Ok(r) => parts.push(r)
      Err(errs) => return Err(errs)
    }
  }
  cmp_merge_template_results(parts, fn_name, span)
}

///|
fn Evaluator::resolve_cmp_selector(
  self : Evaluator,
  scope : Scope,
  recv : @syntax.Expr,
  label : @syntax.SelectorLabel,
  span : @syntax.Span,
  fn_name : String,
  visited : Array[(Int32, String)],
) -> Result[CmpTemplateResult, Array[CueError]] {
  match recv {
    Ident(alias_name, Regular, _) => {
      match self.resolve_import_for_call(scope, alias_name, span) {
        Err(Bottom(errs)) => return Err(errs)
        Err(_) => ()
        Ok(Some(full_path)) => {
          if full_path == "list" {
            match label {
              Ident("Ascending", Regular) => return Ok(FastOrder)
              Ident("Descending", Regular) => return Ok(FastOrder)
              Ident("Comparer", Regular) =>
                return Ok(Template([ValueSchema(list_comparer_struct_value())]))
              _ =>
                return Err([
                  CueError::new(
                    InvalidArg,
                    "list.\{fn_name}: invalid comparator `list.\{cmp_selector_label_parts(label).1}`",
                    span~,
                  ),
                ])
            }
          }
          return Err([
            CueError::new(
              InvalidArg,
              "list.\{fn_name}: comparator must be a struct or list.Ascending / list.Descending",
              span~,
            ),
          ])
        }
        Ok(None) => ()
      }
      match find_self_struct_alias(scope, alias_name) {
        Some(target_scope) => {
          let (kind, fname) = cmp_selector_label_parts(label)
          match find_field_group(target_scope, kind, fname) {
            Some(fg) if fg.constraint != Optional =>
              return self.resolve_cmp_field_group(fg, span, fn_name, visited)
            _ =>
              return Err([
                CueError::new(
                  UndefinedRef,
                  "field `\{fname}` not found in comparator selector",
                  span~,
                ),
              ])
          }
        }
        None => ()
      }
    }
    _ => ()
  }
  let recv_tmpl = match
    self.resolve_cmp_template_expr(scope, recv, span, fn_name, visited) {
    Err(errs) => return Err(errs)
    Ok(FastOrder) =>
      return Err([
        CueError::new(
          InvalidArg,
          "list.\{fn_name}: cannot select field from order constant",
          span~,
        ),
      ])
    Ok(Template(decls)) => decls
  }
  let matched : Array[CmpTemplateResult] = []
  let mut recv_scope_opt : Scope? = None
  for td in recv_tmpl {
    match td {
      AstDecl(dscope, Field(labels, rhs, attrs, fsp)) =>
        if !labels.is_empty() {
          let (first, inner_rhs) = desugar_chained_field(
            labels, rhs, attrs, fsp,
          )
          if cmp_label_matches_selector(first, label) {
            let eff_dscope = match recv_scope_opt {
              Some(rs) => rs
              None => {
                let rs = self.new_scope(Some(dscope))
                for td2 in recv_tmpl {
                  match td2 {
                    AstDecl(ds2, Field(lbs2, rhs2, attrs2, sp2)) =>
                      if !lbs2.is_empty() {
                        let (f2, ir2) = desugar_chained_field(
                          lbs2, rhs2, attrs2, sp2,
                        )
                        match f2.label {
                          Ident(n2, k2, _) => {
                            add_lexical_field(rs, k2, n2)
                            let _ = add_field_entry_checked(
                              ev=Some(self),
                              rs,
                              ds2,
                              k2,
                              n2,
                              f2.constraint,
                              ir2,
                            )
                          }
                          StringLit(n2, _) => {
                            let _ = add_field_entry_checked(
                              ev=Some(self),
                              rs,
                              ds2,
                              Regular,
                              n2,
                              f2.constraint,
                              ir2,
                            )
                          }
                          _ => ()
                        }
                      }
                    AstDecl(ds2, Let(ln, le, _)) =>
                      rs.lets.push({
                        name: ln,
                        expr: le,
                        decl_scope: ds2,
                        state: Unstarted,
                      })
                    _ => ()
                  }
                }
                recv_scope_opt = Some(rs)
                rs
              }
            }
            match
              self.resolve_cmp_template_expr(
                eff_dscope, inner_rhs, span, fn_name, visited,
              ) {
              Ok(r) => matched.push(r)
              Err(errs) => return Err(errs)
            }
          }
        }
      ValueSchema(sv) => {
        let (kind, fname) = cmp_selector_label_parts(label)
        for f in sv.fields {
          if f.kind == kind && f.name == fname && f.constraint != Optional {
            match f.value {
              Struct(sub_sv) => matched.push(Template([ValueSchema(sub_sv)]))
              _ =>
                return Err([
                  CueError::new(
                    InvalidArg,
                    "list.\{fn_name}: comparator must be a struct or list.Ascending / list.Descending",
                    span~,
                  ),
                ])
            }
          }
        }
      }
      _ => ()
    }
  }
  if matched.is_empty() {
    let (_, fname) = cmp_selector_label_parts(label)
    return Err([
      CueError::new(
        UndefinedRef,
        "undefined field `\{fname}` in comparator",
        span~,
      ),
    ])
  }
  cmp_merge_template_results(matched, fn_name, span)
}

///|
fn Evaluator::resolve_cmp_ident(
  self : Evaluator,
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
  span : @syntax.Span,
  fn_name : String,
  visited : Array[(Int32, String)],
) -> Result[CmpTemplateResult, Array[CueError]] {
  let key = field_active_key(kind, name)
  let mut cur : Scope? = Some(scope)
  let mut saw_optional_local = false
  while cur is Some(sc) {
    let visit_key = (sc.id, key)
    if visited.contains(visit_key) {
      return Err([
        CueError::new(CycleError, "cyclic reference involving `\{name}`", span~),
      ])
    }
    if kind == Regular {
      for ab in sc.aliases {
        if ab.name == name {
          let next_vis = visited.copy()
          next_vis.push(visit_key)
          return match ab.target {
            ExprAlias(ts, te) =>
              self.resolve_cmp_template_expr(ts, te, span, fn_name, next_vis)
            FieldAlias(fs, fk, fn_target) =>
              match find_field_group(fs, fk, fn_target) {
                Some(fg) =>
                  self.resolve_cmp_field_group(fg, span, fn_name, next_vis)
                None =>
                  Err([
                    CueError::new(
                      UndefinedRef,
                      "undefined reference `\{fn_target}`",
                      span~,
                    ),
                  ])
              }
            ValueAlias(Struct(sv)) => Ok(Template([ValueSchema(sv)]))
            _ =>
              Err([
                CueError::new(
                  InvalidArg,
                  "list.\{fn_name}: comparator must be a struct or list.Ascending / list.Descending",
                  span~,
                ),
              ])
          }
        }
      }
      for lb in sc.lets {
        if lb.name == name {
          let next_vis = visited.copy()
          next_vis.push(visit_key)
          return self.resolve_cmp_template_expr(
            lb.decl_scope,
            lb.expr,
            span,
            fn_name,
            next_vis,
          )
        }
      }
    }
    match find_field_group(sc, kind, name) {
      Some(fg) =>
        if sc.skip_optional_local && fg.constraint == Optional {
          saw_optional_local = true
        } else {
          let next_vis = visited.copy()
          next_vis.push(visit_key)
          return self.resolve_cmp_field_group(fg, span, fn_name, next_vis)
        }
      None => ()
    }
    // Also check struct embeds in `sc` that declare `(kind, name)`.
    let emb_matches : Array[CmpTemplateResult] = []
    for emb in sc.embeds {
      if embed_expr_may_provide_field(emb.expr, kind, name) {
        let next_vis = visited.copy()
        next_vis.push(visit_key)
        match
          self.resolve_cmp_template_expr(
            emb.scope,
            emb.expr,
            span,
            fn_name,
            next_vis,
          ) {
          Ok(Template(edecls)) =>
            for td in edecls {
              match td {
                AstDecl(dscope, Field(labels, rhs, attrs, fsp)) =>
                  if !labels.is_empty() {
                    let (first, inner_rhs) = desugar_chained_field(
                      labels, rhs, attrs, fsp,
                    )
                    let matches = match first.label {
                      Ident(n, k, _) => k == kind && n == name
                      StringLit(n, _) => kind == Regular && n == name
                      _ => false
                    }
                    if matches && first.constraint != Optional {
                      match
                        self.resolve_cmp_template_expr(
                          dscope, inner_rhs, span, fn_name, next_vis,
                        ) {
                        Ok(r) => emb_matches.push(r)
                        Err(errs) => return Err(errs)
                      }
                    }
                  }
                _ => ()
              }
            }
          _ => ()
        }
      }
    }
    if !emb_matches.is_empty() {
      return cmp_merge_template_results(emb_matches, fn_name, span)
    }
    cur = sc.parent
  }
  if saw_optional_local {
    Err([
      CueError::new(
        UndefinedRef,
        "optional field `\{name}` is not present",
        span~,
      ),
    ])
  } else {
    Err([CueError::new(UndefinedRef, "undefined reference `\{name}`", span~)])
  }
}

///|
fn Evaluator::resolve_cmp_template_expr(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  span : @syntax.Span,
  fn_name : String,
  visited : Array[(Int32, String)],
) -> Result[CmpTemplateResult, Array[CueError]] {
  match self.budget.consume_step() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message(), span~)])
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message(), span~)])
    Ok(_) => ()
  }
  let res : Result[CmpTemplateResult, Array[CueError]] = match expr {
    Paren(inner, _) | Unary(Default, inner, _) =>
      self.resolve_cmp_template_expr(scope, inner, span, fn_name, visited)
    Struct(decls, _) => {
      let out : Array[CmpTemplateDecl] = []
      let mut err_opt : Array[CueError]? = None
      for decl in decls {
        match decl {
          Embed(emb_expr, _, _) =>
            match
              self.resolve_cmp_template_expr(
                scope, emb_expr, span, fn_name, visited,
              ) {
              Ok(Template(sub)) =>
                for s in sub {
                  out.push(s)
                }
              Ok(FastOrder) => {
                err_opt = Some([
                  CueError::new(
                    InvalidArg,
                    "list.\{fn_name}: cannot embed order constant inside comparator struct",
                    span~,
                  ),
                ])
                break
              }
              Err(errs) => {
                err_opt = Some(errs)
                break
              }
            }
          _ => out.push(AstDecl(scope, decl))
        }
      }
      match err_opt {
        Some(errs) => Err(errs)
        None => Ok(Template(out))
      }
    }
    Binary(And, lhs, rhs, _) =>
      match self.resolve_cmp_template_expr(scope, lhs, span, fn_name, visited) {
        Err(errs) => Err(errs)
        Ok(lr) =>
          match
            self.resolve_cmp_template_expr(scope, rhs, span, fn_name, visited) {
            Err(errs) => Err(errs)
            Ok(rr) => cmp_merge_template_results([lr, rr], fn_name, span)
          }
      }
    Binary(Or, _, _, _) => {
      let branches : Array[(Bool, @syntax.Expr)] = []
      match collect_or_branches(expr, branches, self.budget) {
        Err(Bottom(errs)) => Err(errs)
        Err(_) =>
          Err([
            CueError::new(
              InvalidArg,
              "list.\{fn_name}: invalid comparator disjunction",
              span~,
            ),
          ])
        Ok(_) => {
          let def_branches : Array[@syntax.Expr] = []
          for pair in branches {
            if pair.0 {
              def_branches.push(pair.1)
            }
          }
          if def_branches.length() == 1 {
            self.resolve_cmp_template_expr(
              scope,
              def_branches[0],
              span,
              fn_name,
              visited,
            )
          } else if branches.length() == 1 {
            self.resolve_cmp_template_expr(
              scope,
              branches[0].1,
              span,
              fn_name,
              visited,
            )
          } else {
            Err([
              CueError::new(
                Incomplete,
                "list.\{fn_name}: ambiguous comparator disjunction",
                span~,
              ),
            ])
          }
        }
      }
    }
    Selector(recv, label, _) =>
      self.resolve_cmp_selector(scope, recv, label, span, fn_name, visited)
    Ident(name, kind, _) =>
      self.resolve_cmp_ident(scope, name, kind, span, fn_name, visited)
    _ =>
      Err([
        CueError::new(
          InvalidArg,
          "list.\{fn_name}: comparator must be a struct or list.Ascending / list.Descending",
          span~,
        ),
      ])
  }
  self.budget.leave_depth()
  res
}

///|
fn cmp_template_has_less(decls : Array[CmpTemplateDecl]) -> Bool {
  for td in decls {
    match td {
      AstDecl(_, Comprehension(_, _, _)) => return true
      AstDecl(_, Field(labels, _, _, _)) =>
        if !labels.is_empty() {
          let first = labels[0]
          match first.label {
            Ident("less", Regular, _) | StringLit("less", _) =>
              if first.constraint != Optional {
                return true
              }
            DynamicExpr(_, _) | DynamicInterp(_, _) => return true
            _ => ()
          }
        }
      ValueSchema(sv) =>
        for f in sv.fields {
          if f.kind == Regular && f.name == "less" && f.constraint != Optional {
            return true
          }
        }
      _ => ()
    }
  }
  false
}

///|
fn Evaluator::eval_custom_cmp_less(
  self : Evaluator,
  scope : Scope,
  template_decls : Array[CmpTemplateDecl],
  a_val : Value,
  b_val : Value,
  fn_name : String,
  span : @syntax.Span,
) -> Result[Bool, Array[CueError]] {
  match self.budget.consume_step() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message(), span~)])
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err([CueError::new(ResourceLimit, e.message(), span~)])
    Ok(_) => ()
  }
  let cmp_scope = self.new_scope(Some(scope))
  let wrapper_scopes : Array[(Int32, Scope)] = []
  let get_eff_scope = fn(orig : Scope) -> Scope {
    if orig.id == scope.id {
      return cmp_scope
    }
    for pair in wrapper_scopes {
      if pair.0 == orig.id {
        return pair.1
      }
    }
    let w = self.new_scope(Some(orig))
    wrapper_scopes.push((orig.id, w))
    w
  }
  let x_ast : Array[(Scope, @syntax.Expr)] = []
  let x_vals : Array[Value] = []
  let y_ast : Array[(Scope, @syntax.Expr)] = []
  let y_vals : Array[Value] = []
  let x_aliases : Array[(Scope, String)] = []
  let y_aliases : Array[(Scope, String)] = []
  let pre_field_vals : Map[String, Value] = Map([])
  let comp_by_scope : Array[(Scope, Array[@syntax.Decl])] = []
  let dyn_fields : Array[(Scope, @syntax.FieldLabel, @syntax.Expr)] = []
  for td in template_decls {
    match td {
      ValueSchema(sv) =>
        for f in sv.fields {
          if f.kind == Regular && f.name == "x" {
            x_vals.push(f.value)
          } else if f.kind == Regular && f.name == "y" {
            y_vals.push(f.value)
          } else if f.constraint != Optional {
            let key = field_active_key(f.kind, f.name)
            if find_field_group(cmp_scope, f.kind, f.name) is None {
              cmp_scope.fields.push({
                name: f.name,
                kind: f.kind,
                constraint: f.constraint,
                entries: [],
                state: Unstarted,
                plan_ctx_id: 0,
                plan_slot_idx: -1,
              })
            }
            match pre_field_vals.get(key) {
              Some(prev) =>
                pre_field_vals.set(key, self.unify_with_deferred(prev, f.value))
              None => pre_field_vals.set(key, f.value)
            }
          }
        }
      AstDecl(orig_scope, decl) => {
        let eff_scope = get_eff_scope(orig_scope)
        match decl {
          Field(labels, rhs, attrs, fsp) =>
            if !labels.is_empty() {
              let (first, inner_rhs) = desugar_chained_field(
                labels, rhs, attrs, fsp,
              )
              match first.label {
                Ident("x", Regular, _) | StringLit("x", _) => {
                  x_ast.push((eff_scope, inner_rhs))
                  match first.alias_name {
                    Some(an) => x_aliases.push((eff_scope, an))
                    None => ()
                  }
                }
                Ident("y", Regular, _) | StringLit("y", _) => {
                  y_ast.push((eff_scope, inner_rhs))
                  match first.alias_name {
                    Some(an) => y_aliases.push((eff_scope, an))
                    None => ()
                  }
                }
                Ident(name, kind, _) => {
                  let _ = add_field_entry_checked(
                    ev=Some(self),
                    cmp_scope,
                    eff_scope,
                    kind,
                    name,
                    first.constraint,
                    inner_rhs,
                  )
                  match first.alias_name {
                    Some(an) =>
                      eff_scope.aliases.push({
                        name: an,
                        target: FieldAlias(cmp_scope, kind, name),
                        state: Unstarted,
                      })
                    None => ()
                  }
                }
                StringLit(name, _) => {
                  let _ = add_field_entry_checked(
                    ev=Some(self),
                    cmp_scope,
                    eff_scope,
                    Regular,
                    name,
                    first.constraint,
                    inner_rhs,
                  )
                  match first.alias_name {
                    Some(an) =>
                      eff_scope.aliases.push({
                        name: an,
                        target: FieldAlias(cmp_scope, Regular, name),
                        state: Unstarted,
                      })
                    None => ()
                  }
                }
                DynamicExpr(_, _) | DynamicInterp(_, _) => {
                  dyn_fields.push((eff_scope, first, inner_rhs))
                  match first.alias_name {
                    Some(an) =>
                      eff_scope.aliases.push({
                        name: an,
                        target: ExprAlias(eff_scope, inner_rhs),
                        state: Unstarted,
                      })
                    None => ()
                  }
                }
                Pattern(_, _, _) => ()
              }
            }
          Let(name, lexpr, _) => {
            let lb : LetBinding = {
              name,
              expr: lexpr,
              decl_scope: eff_scope,
              state: Unstarted,
            }
            cmp_scope.lets.push(lb)
            if eff_scope.id != cmp_scope.id {
              eff_scope.lets.push(lb)
            }
          }
          Comprehension(_, _, _) => {
            let mut found = false
            for pair in comp_by_scope {
              if pair.0.id == eff_scope.id {
                pair.1.push(decl)
                found = true
                break
              }
            }
            if !found {
              comp_by_scope.push((eff_scope, [decl]))
            }
          }
          Ellipsis(_) | Attribute(_) | Embed(_, _, _) => ()
        }
      }
    }
  }
  let fg_x : FieldGroup = match find_field_group(cmp_scope, Regular, "x") {
    Some(fg) => fg
    None => {
      let fg : FieldGroup = {
        name: "x",
        kind: Regular,
        constraint: Normal,
        entries: [],
        state: Unstarted,
        plan_ctx_id: 0,
        plan_slot_idx: -1,
      }
      cmp_scope.fields.push(fg)
      fg
    }
  }
  let fg_y : FieldGroup = match find_field_group(cmp_scope, Regular, "y") {
    Some(fg) => fg
    None => {
      let fg : FieldGroup = {
        name: "y",
        kind: Regular,
        constraint: Normal,
        entries: [],
        state: Unstarted,
        plan_ctx_id: 0,
        plan_slot_idx: -1,
      }
      cmp_scope.fields.push(fg)
      fg
    }
  }
  for pair in x_aliases {
    pair.0.aliases.push({
      name: pair.1,
      target: FieldAlias(cmp_scope, Regular, "x"),
      state: Unstarted,
    })
  }
  for pair in y_aliases {
    pair.0.aliases.push({
      name: pair.1,
      target: FieldAlias(cmp_scope, Regular, "y"),
      state: Unstarted,
    })
  }
  for fg in cmp_scope.fields {
    add_lexical_field(cmp_scope, fg.kind, fg.name)
  }
  for pair in wrapper_scopes {
    let w = pair.1
    for fg in cmp_scope.fields {
      w.fields.push(fg)
      add_lexical_field(w, fg.kind, fg.name)
    }
    for lb in cmp_scope.lets {
      w.lets.push(lb)
    }
  }
  let apply_pre_fields = fn() {
    for kv in pre_field_vals {
      for fg in cmp_scope.fields {
        if field_active_key(fg.kind, fg.name) == kv.0 && fg.entries.is_empty() {
          fg.state = Evaluated(kv.1, None)
        }
      }
    }
  }
  apply_pre_fields()
  // Evaluate x and y field constraints and unify with a_val / b_val.
  let mut x_c : Value = Top
  for xv in x_vals {
    x_c = self.unify_with_deferred(x_c, xv)
  }
  for pair in x_ast {
    let xv = self.eval_expr_in_scope(pair.0, pair.1)
    x_c = self.unify_with_deferred(x_c, xv)
    match x_c {
      Bottom(errs) if has_resource_limit_error(errs) => {
        self.budget.leave_depth()
        return Err(errs)
      }
      _ => ()
    }
  }
  let x_bound = self.validate_determined_in_eval(
    self.unify_with_deferred(x_c, a_val),
  )
  let x_errs = collect_errors(x_bound)
  if !x_errs.is_empty() {
    self.budget.leave_depth()
    return Err(x_errs)
  }
  let mut y_c : Value = Top
  for yv in y_vals {
    y_c = self.unify_with_deferred(y_c, yv)
  }
  for pair in y_ast {
    let yv = self.eval_expr_in_scope(pair.0, pair.1)
    y_c = self.unify_with_deferred(y_c, yv)
    match y_c {
      Bottom(errs) if has_resource_limit_error(errs) => {
        self.budget.leave_depth()
        return Err(errs)
      }
      _ => ()
    }
  }
  let y_bound = self.validate_determined_in_eval(
    self.unify_with_deferred(y_c, b_val),
  )
  let y_errs = collect_errors(y_bound)
  if !y_errs.is_empty() {
    self.budget.leave_depth()
    return Err(y_errs)
  }
  fg_x.state = Evaluated(x_bound, None)
  fg_y.state = Evaluated(y_bound, None)
  if !comp_by_scope.is_empty() {
    let tracked_scopes : Array[Scope] = []
    let reset_states = fn() {
      reset_evaluated_scope_states(cmp_scope)
      for ts in tracked_scopes {
        reset_evaluated_scope_states(ts)
      }
      for pair in wrapper_scopes {
        reset_evaluated_scope_states(pair.1)
      }
      apply_pre_fields()
      fg_x.state = Evaluated(x_bound, None)
      fg_y.state = Evaluated(y_bound, None)
    }
    let comp_errs : Array[CueError] = []
    let dirty : Ref[Bool] = { val: false, }
    let sources : Array[(Scope, Array[@syntax.Decl], Array[ScopedDecl])] = []
    for pair in comp_by_scope {
      sources.push((pair.0, pair.1, []))
    }
    match
      self.expand_struct_comprehensions_multi(
        cmp_scope, sources, comp_errs, dirty, tracked_scopes, reset_states,
      ) {
      Err(Bottom(errs)) => {
        self.budget.leave_depth()
        return Err(errs)
      }
      Err(_) => {
        self.budget.leave_depth()
        return Err([
          CueError::new(
            InvalidOp,
            "list.\{fn_name}: comprehension expansion failed",
            span~,
          ),
        ])
      }
      Ok(_) => ()
    }
    if !comp_errs.is_empty() {
      self.budget.leave_depth()
      return Err(comp_errs)
    }
    if dirty.val {
      reset_states()
    }
  }
  for df in dyn_fields {
    let (dscope, fl, rhs) = df
    let key_val = match fl.label {
      DynamicExpr(le, _) =>
        self.resolve_for_op(self.eval_expr_in_scope(dscope, le))
      DynamicInterp(parts, lsp) => self.eval_string_interp(dscope, parts, lsp)
      _ => continue
    }
    match key_val {
      Bottom(kerrs) => {
        self.budget.leave_depth()
        return Err(kerrs)
      }
      String(dyn_name) => {
        let _ = add_field_entry_checked(
          ev=Some(self),
          cmp_scope,
          dscope,
          Regular,
          dyn_name,
          fl.constraint,
          rhs,
        )
      }
      _ => {
        self.budget.leave_depth()
        return Err([
          CueError::new(
            TypeConflict,
            "dynamic field label must evaluate to a concrete string",
            span~,
          ),
        ])
      }
    }
  }
  let less_res : Result[Bool, Array[CueError]] = match
    find_field_group(cmp_scope, Regular, "less") {
    None =>
      Err([
        CueError::new(
          InvalidArg,
          "list.\{fn_name}: comparator struct missing `less` field",
          span~,
        ),
      ])
    Some(less_fg) =>
      if less_fg.constraint == Optional {
        Err([
          CueError::new(
            InvalidArg,
            "list.\{fn_name}: comparator struct missing `less` field",
            span~,
          ),
        ])
      } else {
        let mut less_val = self.eval_field_group(cmp_scope, less_fg, Some(span))
        if !less_fg.entries.is_empty() {
          match pre_field_vals.get("R:less") {
            Some(pv) => less_val = self.unify_with_deferred(less_val, pv)
            None => ()
          }
        }
        let resolved_less = self.resolve_default_in_eval(less_val)
        let validated_less = self.validate_determined_in_eval(resolved_less)
        let lerrs = collect_errors(validated_less)
        if !lerrs.is_empty() {
          Err(lerrs)
        } else {
          match unwrap_constrained(validated_less) {
            Bool(b) => Ok(b)
            BoolKind | Top | Disjunction(_) =>
              Err([
                CueError::new(
                  Incomplete,
                  "list.\{fn_name}: comparator `less` field did not evaluate to a concrete bool",
                  span~,
                ),
              ])
            other =>
              Err([
                CueError::new(
                  TypeConflict,
                  "list.\{fn_name}: comparator `less` field must be bool, got \{value_kind_name(other)}",
                  span~,
                ),
              ])
          }
        }
      }
  }
  self.budget.leave_depth()
  less_res
}

///|
fn Evaluator::custom_cmp_merge_sort_rec(
  self : Evaluator,
  scope : Scope,
  template_decls : Array[CmpTemplateDecl],
  items : Array[Value],
  lo : Int32,
  hi : Int32,
  buf : Array[Value],
  fn_name : String,
  span : @syntax.Span,
) -> Value? {
  if hi - lo <= 1 {
    return None
  }
  match self.budget.consume_step() {
    Err(e) => return Some(bottom_err(ResourceLimit, e.message(), span~))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Some(bottom_err(ResourceLimit, e.message(), span~))
    Ok(_) => ()
  }
  let mid = lo + (hi - lo) / 2
  match
    self.custom_cmp_merge_sort_rec(
      scope, template_decls, items, lo, mid, buf, fn_name, span,
    ) {
    Some(err) => {
      self.budget.leave_depth()
      return Some(err)
    }
    None => ()
  }
  match
    self.custom_cmp_merge_sort_rec(
      scope, template_decls, items, mid, hi, buf, fn_name, span,
    ) {
    Some(err) => {
      self.budget.leave_depth()
      return Some(err)
    }
    None => ()
  }
  let mut i = lo
  let mut j = mid
  let mut k = lo
  while i < mid && j < hi {
    // Compare right[j] < left[i] so equal elements preserve left-before-right stability.
    let right_less = match
      self.eval_custom_cmp_less(
        scope,
        template_decls,
        items[j],
        items[i],
        fn_name,
        span,
      ) {
      Ok(b) => b
      Err(errs) => {
        self.budget.leave_depth()
        return Some(Bottom(errs))
      }
    }
    if right_less {
      buf[k] = items[j]
      j += 1
    } else {
      buf[k] = items[i]
      i += 1
    }
    k += 1
  }
  while i < mid {
    buf[k] = items[i]
    i += 1
    k += 1
  }
  while j < hi {
    buf[k] = items[j]
    j += 1
    k += 1
  }
  for idx in lo..<hi {
    items[idx] = buf[idx]
  }
  self.budget.leave_depth()
  None
}

///|
fn Evaluator::try_eval_list_sort_call(
  self : Evaluator,
  scope : Scope,
  fn_name : String,
  args : Array[@syntax.Expr],
  span : @syntax.Span,
) -> Value? {
  match args[1] {
    Selector(Ident(alias_name, Regular, _), Ident(member_name, Regular), _) if member_name ==
      "Ascending" ||
      member_name == "Descending" =>
      match self.resolve_import_for_call(scope, alias_name, span) {
        Err(limit_v) => return Some(limit_v)
        Ok(Some("list")) => return None
        _ => ()
      }
    _ => ()
  }
  let tmpl_res = self.resolve_cmp_template_expr(scope, args[1], span, fn_name, [])
  match tmpl_res {
    Ok(FastOrder) => return None
    _ => ()
  }
  let validated_list = self.validate_determined_in_eval(
    self.resolve_default_in_eval(self.eval_expr_in_scope(scope, args[0])),
  )
  let raw_list = unwrap_constrained(validated_list)
  let elems : Array[Value] = match raw_list {
    Bottom(errs) => return Some(Bottom(errs))
    List(l) =>
      match l.tail {
        Some(_) =>
          return Some(
            bottom_err(
              Incomplete,
              "list.\{fn_name}: list must be a closed list",
              span~,
            ),
          )
        None => l.elems
      }
    Top | Disjunction(_) =>
      return Some(
        bottom_err(
          Incomplete,
          "list.\{fn_name}: incomplete list argument",
          span~,
        ),
      )
    _ =>
      return Some(
        bottom_err(InvalidArg, "list.\{fn_name}: list must be a list", span~),
      )
  }
  let template_decls = match tmpl_res {
    Err(errs) => return Some(Bottom(errs))
    Ok(FastOrder) => return None
    Ok(Template(decls)) => decls
  }
  if !cmp_template_has_less(template_decls) {
    return Some(
      bottom_err(
        InvalidArg,
        "list.\{fn_name}: comparator struct missing `less` field",
        span~,
      ),
    )
  }
  if elems.length() <= 1 {
    if fn_name == "IsSorted" {
      return Some(Bool(true))
    }
    return Some(List({ elems: elems.copy(), tail: None, }))
  }
  let resolved_elems : Array[Value] = []
  for raw in elems {
    match self.budget.consume_step() {
      Err(e) => return Some(bottom_err(ResourceLimit, e.message(), span~))
      Ok(_) => ()
    }
    let rv = self.resolve_default_in_eval(raw)
    match rv {
      Bottom(errs) if has_resource_limit_error(errs) =>
        return Some(Bottom(errs))
      _ => ()
    }
    resolved_elems.push(rv)
  }
  if fn_name == "IsSorted" {
    for i in 0..<(resolved_elems.length() - 1) {
      match self.budget.consume_step() {
        Err(e) => return Some(bottom_err(ResourceLimit, e.message(), span~))
        Ok(_) => ()
      }
      match
        self.eval_custom_cmp_less(
          scope,
          template_decls,
          resolved_elems[i + 1],
          resolved_elems[i],
          fn_name,
          span,
        ) {
        Err(errs) => return Some(Bottom(errs))
        Ok(true) => return Some(Bool(false))
        Ok(false) => ()
      }
    }
    return Some(Bool(true))
  }
  match self.budget.check_output_bytes(resolved_elems.length()) {
    Err(e) => return Some(bottom_err(ResourceLimit, e.message(), span~))
    Ok(_) => ()
  }
  let buf = resolved_elems.copy()
  match
    self.custom_cmp_merge_sort_rec(
      scope,
      template_decls,
      resolved_elems,
      0,
      resolved_elems.length(),
      buf,
      fn_name,
      span,
    ) {
    Some(err) => Some(err)
    None => Some(List({ elems: resolved_elems, tail: None, }))
  }
}

///|
fn Evaluator::eval_call(
  self : Evaluator,
  scope : Scope,
  callee : @syntax.Expr,
  args : Array[@syntax.Expr],
  span : @syntax.Span,
) -> Value {
  match callee {
    Ident(name, Regular, _) =>
      if absolute_builtin_function(name) is Some(builtin) {
        return self.eval_builtin_call(scope, builtin, name, args, span)
      } else if !is_bound_in_scope(scope, name, Regular) &&
        static_builtin_function_name(name) {
        return self.eval_builtin_call(scope, name, name, args, span)
      }
    Selector(Ident(alias_name, Regular, _), Ident(fn_name, Regular), _) =>
      match self.resolve_import_for_call(scope, alias_name, span) {
        Err(limit_v) => return limit_v
        Ok(Some(full_path)) => {
          if self.imported_packages.contains(full_path) {
            return bottom_err(
              InvalidOp,
              "cannot call member `\{fn_name}` of imported package `\{full_path}`",
              span~,
            )
          }
          if full_path == "list" &&
            (
              fn_name == "Sort" ||
              fn_name == "SortStable" ||
              fn_name == "IsSorted"
            ) &&
            args.length() == 2 &&
            self.pkg_resolver is Some(_) {
            match self.try_eval_list_sort_call(scope, fn_name, args, span) {
              Some(v) => return v
              None => ()
            }
          }
          let allow_unsat_matchn_schema = full_path == "list" &&
            fn_name == "MatchN"
          let eval_args : Array[Value] = []
          let mut arg_errs : Array[CueError] = []
          for i, arg in args {
            let av = self.eval_expr_in_scope(scope, arg)
            let is_schema_arg = allow_unsat_matchn_schema &&
              ((args.length() == 2 && i == 1) || (args.length() == 3 && i == 2))
            match av {
              Bottom(errs) => {
                if has_resource_limit_error(errs) {
                  return Bottom(errs)
                }
                if is_schema_arg {
                  for err in errs {
                    match err.kind {
                      ValueConflict
                      | TypeConflict
                      | BoundsConflict
                      | RegexConflict
                      | FieldNotAllowed
                      | MissingRequired => ()
                      _ => arg_errs = merge_errors(arg_errs, [err])
                    }
                  }
                } else {
                  arg_errs = merge_errors(arg_errs, errs)
                }
              }
              _ => ()
            }
            eval_args.push(av)
          }
          if !arg_errs.is_empty() {
            return Bottom(arg_errs)
          }
          match self.pkg_resolver {
            Some(resolver) =>
              match
                self.with_eval_ctx(fn() {
                  resolver(full_path, fn_name, eval_args, self.budget)
                }) {
                Some(v) => return v
                None =>
                  return bottom_err(
                    InvalidOp,
                    "unknown stdlib function `\{full_path}.\{fn_name}`",
                    span~,
                  )
              }
            None =>
              return bottom_err(
                InvalidOp,
                "stdlib function `\{full_path}.\{fn_name}` requires a package resolver",
                span~,
              )
          }
        }
        Ok(None) => ()
      }
    _ => ()
  }
  let callee_val = self.eval_expr_in_scope(scope, callee)
  match callee_val {
    Bottom(errs) => Bottom(errs)
    _ =>
      bottom_err(
        InvalidOp,
        "cannot call value of type \{value_kind_name(callee_val)}",
        span~,
      )
  }
}

///|
fn eval_int_div_op(
  op_name : String,
  lhs : Value,
  rhs : Value,
  span : @syntax.Span,
) -> Value {
  match (lhs, rhs) {
    (Bottom(ea), Bottom(eb)) => Bottom(merge_errors(ea, eb))
    (Bottom(e), _) | (_, Bottom(e)) => Bottom(e)
    (Int(a), Int(b)) =>
      match op_name {
        "div" =>
          match int_div_mod(a, b, Some(span)) {
            Ok((q, _)) => Int(q)
            Err(v) => v
          }
        "mod" =>
          match int_div_mod(a, b, Some(span)) {
            Ok((_, r)) => Int(r)
            Err(v) => v
          }
        "quo" =>
          match int_quo_rem(a, b, Some(span)) {
            Ok((q, _)) => Int(q)
            Err(v) => v
          }
        "rem" =>
          match int_quo_rem(a, b, Some(span)) {
            Ok((_, r)) => Int(r)
            Err(v) => v
          }
        _ =>
          bottom_err(
            InvalidOp,
            "unknown integer division op `\{op_name}`",
            span~,
          )
      }
    _ =>
      if !is_concrete_value(lhs) || !is_concrete_value(rhs) {
        bottom_err(
          Incomplete,
          "\{op_name} requires concrete integer operands",
          span~,
        )
      } else {
        bottom_err(
          InvalidOp,
          "\{op_name} requires integer operands, got \{value_kind_name(lhs)} and \{value_kind_name(rhs)}",
          span~,
        )
      }
  }
}

///|
fn unary_bound_op(op : @syntax.UnaryOp) -> BoundOp? {
  match op {
    Lt => Some(BoundOp::Lt)
    Le => Some(BoundOp::Le)
    Gt => Some(BoundOp::Gt)
    Ge => Some(BoundOp::Ge)
    Neq => Some(BoundOp::Neq)
    _ => None
  }
}

///|
fn Evaluator::eval_unary_with_use(
  self : Evaluator,
  scope : Scope,
  op : @syntax.UnaryOp,
  operand : @syntax.Expr,
  span : @syntax.Span,
  read_use : ReadUse,
) -> Value {
  match op {
    Default => return self.eval_expr_in_scope_with_use(scope, operand, read_use)
    _ => ()
  }
  let v = self.resolve_for_op(
    self.eval_expr_in_scope_with_use(scope, operand, read_use),
  )
  match v {
    Bottom(errs) => return Bottom(errs)
    _ => ()
  }
  match op {
    Plus =>
      match v {
        Int(n) => Int(n)
        Float(d) => Float(d)
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidOp
            } else {
              Incomplete
            },
            "unary `+` requires a number, got \{value_kind_name(v)}",
            span~,
          )
      }
    Minus =>
      match v {
        Int(n) => Int(-n)
        Float(d) => Float(d.neg())
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidOp
            } else {
              Incomplete
            },
            "unary `-` requires a number, got \{value_kind_name(v)}",
            span~,
          )
      }
    Not =>
      match v {
        Bool(b) => Bool(!b)
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidOp
            } else {
              Incomplete
            },
            "unary `!` requires a bool, got \{value_kind_name(v)}",
            span~,
          )
      }
    Match =>
      match v {
        String(pat) =>
          match RegexConstraints::from_match(pat) {
            Ok(rc) => StringKind(StringBounds::any(), rc)
            Err(msg) => bottom_err(RegexConflict, msg, span~)
          }
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidOp
            } else {
              Incomplete
            },
            "regex constraint `=~` requires a string pattern, got \{value_kind_name(v)}",
            span~,
          )
      }
    NotMatch =>
      match v {
        String(pat) =>
          match RegexConstraints::from_not_match(pat) {
            Ok(rc) => StringKind(StringBounds::any(), rc)
            Err(msg) => bottom_err(RegexConflict, msg, span~)
          }
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidOp
            } else {
              Incomplete
            },
            "regex constraint `!~` requires a string pattern, got \{value_kind_name(v)}",
            span~,
          )
      }
    Lt | Le | Gt | Ge | Neq => {
      let bop = unary_bound_op(op).unwrap()
      match v {
        Int(n) =>
          match NumBounds::from_bound(bop, NumValue::int(n)) {
            Ok(nb) => NumKind(nb)
            Err(msg) => bottom_err(BoundsConflict, msg, span~)
          }
        Float(d) =>
          match NumBounds::from_bound(bop, NumValue::Float(d)) {
            Ok(nb) => NumKind(nb)
            Err(msg) => bottom_err(BoundsConflict, msg, span~)
          }
        String(s) =>
          StringKind(
            StringBounds::from_bound(bop, s),
            RegexConstraints::empty(),
          )
        Bytes(bs) => BytesKind(BytesBounds::from_bound(bop, bs))
        _ =>
          bottom_err(
            if is_concrete_value(v) {
              InvalidOp
            } else {
              Incomplete
            },
            "unary bound operator not supported for \{value_kind_name(v)}",
            span~,
          )
      }
    }
    Default => v
  }
}

///|
fn collect_or_branches(
  expr : @syntax.Expr,
  out : Array[(Bool, @syntax.Expr)],
  budget : EvalBudget,
) -> Result[Unit, Value] {
  let stack : Array[@syntax.Expr] = [expr]
  while !stack.is_empty() {
    match budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let mut cur = stack.pop().unwrap()
    while cur is Paren(inner, _) {
      match budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      cur = inner
    }
    match cur {
      Binary(Or, left, right, _) => {
        stack.push(right)
        stack.push(left)
      }
      Unary(Default, inner, _) => {
        out.push((true, inner))
        match budget.check_branches(out.length()) {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
      }
      _ => {
        out.push((false, cur))
        match budget.check_branches(out.length()) {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::eval_disjunction_expr(
  self : Evaluator,
  scope : Scope,
  left : @syntax.Expr,
  right : @syntax.Expr,
) -> Value {
  let branches : Array[(Bool, @syntax.Expr)] = []
  match collect_or_branches(left, branches, self.budget) {
    Err(v) => return v
    Ok(_) => ()
  }
  match collect_or_branches(right, branches, self.budget) {
    Err(v) => return v
    Ok(_) => ()
  }
  let items : Array[Disjunct] = []
  let mut cycle_errs : Array[CueError] = []
  for pair in branches {
    let (is_default, br_expr) = pair
    let (v, trapped) = self.budget.with_matcher_fatal_trap(fn() {
      self.eval_expr_in_scope(scope, br_expr)
    })
    if !trapped.is_empty() {
      let fatal = pick_trapped_fatal(trapped)
      self.budget.record_matcher_fatal(fatal)
      return Bottom(fatal)
    }
    match v {
      Bottom(errs) => {
        if has_resource_limit_error(errs) {
          return Bottom(errs)
        }
        if self.optional_cycle_depth > 0 &&
          self.has_active_def() &&
          has_cycle_error(errs) {
          cycle_errs = merge_errors(cycle_errs, errs)
        }
      }
      _ => ()
    }
    items.push({ value: v, is_default, })
  }
  if !cycle_errs.is_empty() {
    return Bottom(cycle_errs)
  }
  make_disjunction(items, self.budget)
}

///|
fn Evaluator::eval_values_equal(
  self : Evaluator,
  a : Value,
  b : Value,
  span : @syntax.Span,
) -> Result[Bool, Value] {
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message(), span~))
    Ok(_) => ()
  }
  let res : Result[Bool, Value] = match (a, b) {
    (Bottom(ea), Bottom(eb)) => Err(Bottom(merge_errors(ea, eb)))
    (Bottom(e), _) | (_, Bottom(e)) => Err(Bottom(e))
    (Null, Null) => Ok(true)
    (Bool(x), Bool(y)) => Ok(x == y)
    (Int(x), Int(y)) => Ok(x == y)
    (Float(x), Float(y)) => Ok(x == y)
    (Int(x), Float(y)) => Ok(compare_num(Int(x), Float(y)) == 0)
    (Float(x), Int(y)) => Ok(compare_num(Float(x), Int(y)) == 0)
    (String(x), String(y)) => Ok(x == y)
    (Bytes(x), Bytes(y)) => Ok(x == y)
    (List(la), List(lb)) =>
      if la.tail is Some(_) || lb.tail is Some(_) {
        Err(
          bottom_err(
            Incomplete,
            "cannot compare open lists for equality",
            span~,
          ),
        )
      } else if la.elems.length() != lb.elems.length() {
        Ok(false)
      } else {
        let mut eq = true
        for i in 0..<la.elems.length() {
          let ea = self.resolve_for_op(la.elems[i])
          let eb = self.resolve_for_op(lb.elems[i])
          match self.eval_values_equal(ea, eb, span) {
            Err(err_val) => {
              self.budget.leave_depth()
              return Err(err_val)
            }
            Ok(false) => {
              eq = false
              break
            }
            Ok(true) => ()
          }
        }
        Ok(eq)
      }
    (Struct(sa), Struct(sb)) => {
      let fa : Array[StructField] = []
      for f in sa.fields {
        if f.kind == Regular && f.constraint != Optional {
          fa.push(f)
        }
      }
      let fb : Array[StructField] = []
      for f in sb.fields {
        if f.kind == Regular && f.constraint != Optional {
          fb.push(f)
        }
      }
      if fa.length() != fb.length() {
        Ok(false)
      } else {
        let mut eq = true
        for i in 0..<fa.length() {
          if fa[i].name != fb[i].name {
            eq = false
            break
          }
          let va = self.resolve_for_op(fa[i].value)
          let vb = self.resolve_for_op(fb[i].value)
          match self.eval_values_equal(va, vb, span) {
            Err(err_val) => {
              self.budget.leave_depth()
              return Err(err_val)
            }
            Ok(false) => {
              eq = false
              break
            }
            Ok(true) => ()
          }
        }
        Ok(eq)
      }
    }
    (Null, other) | (other, Null) =>
      if is_concrete_value(other) {
        Ok(false)
      } else {
        Err(
          bottom_err(
            Incomplete,
            "cannot compare non-concrete values for equality",
            span~,
          ),
        )
      }
    _ =>
      if !is_concrete_value(a) || !is_concrete_value(b) {
        Err(
          bottom_err(
            Incomplete,
            "cannot compare non-concrete values for equality",
            span~,
          ),
        )
      } else {
        Err(
          bottom_err(
            InvalidOp,
            "cannot compare \{value_kind_name(a)} and \{value_kind_name(b)} for equality",
            span~,
          ),
        )
      }
  }
  self.budget.leave_depth()
  res
}

///|
fn eval_ordered_compare(
  a : Value,
  b : Value,
  span : @syntax.Span,
) -> Result[Int32, Value] {
  match (a, b) {
    (Bottom(ea), Bottom(eb)) => Err(Bottom(merge_errors(ea, eb)))
    (Bottom(e), _) | (_, Bottom(e)) => Err(Bottom(e))
    (Int(x), Int(y)) => Ok(compare_num(Int(x), Int(y)))
    (Float(x), Float(y)) => Ok(compare_num(Float(x), Float(y)))
    (Int(x), Float(y)) => Ok(compare_num(Int(x), Float(y)))
    (Float(x), Int(y)) => Ok(compare_num(Float(x), Int(y)))
    (String(x), String(y)) => Ok(compare_cue_string(x, y))
    (Bytes(x), Bytes(y)) => Ok(compare_cue_bytes(x, y))
    _ =>
      if !is_concrete_value(a) || !is_concrete_value(b) {
        Err(
          bottom_err(Incomplete, "comparison requires concrete operands", span~),
        )
      } else {
        Err(
          bottom_err(
            InvalidOp,
            "cannot compare \{value_kind_name(a)} and \{value_kind_name(b)}",
            span~,
          ),
        )
      }
  }
}

///|
fn Evaluator::repeat_string(
  self : Evaluator,
  s : String,
  n : BigInt,
  span : @syntax.Span,
) -> Value {
  let zero = BigInt::from_int(0)
  if n < zero {
    return bottom_err(
      InvalidOp,
      "negative string repeat count \{n.to_string()}",
      span~,
    )
  }
  if n.is_zero() || s.is_empty() {
    return String("")
  }
  let limit = self.budget.limits().max_output_bytes
  let limit_i64 = limit.to_int64()
  let unit_bytes = add_utf8_bytes_bounded(0L, s, limit_i64)
  match check_output_bytes_i64(unit_bytes, limit, span) {
    Some(err_v) => return err_v
    None => ()
  }
  let max_count = (limit_i64 / unit_bytes).to_int()
  match bigint_to_nonneg_int(n, max_count) {
    None =>
      bottom_err(
        ResourceLimit,
        LimitError::OutputBytesExceeded(limit + 1, limit).message(),
        span~,
      )
    Some(count) => {
      match check_output_bytes_i64(unit_bytes * count.to_int64(), limit, span) {
        Some(err_v) => return err_v
        None => ()
      }
      let buf = StringBuilder()
      for _ in 0..<count {
        buf.write_string(s)
      }
      String(buf.to_string())
    }
  }
}

///|
fn Evaluator::repeat_bytes(
  self : Evaluator,
  bs : Bytes,
  n : BigInt,
  span : @syntax.Span,
) -> Value {
  let zero = BigInt::from_int(0)
  if n < zero {
    return bottom_err(
      InvalidOp,
      "negative bytes repeat count \{n.to_string()}",
      span~,
    )
  }
  if n.is_zero() || bs.is_empty() {
    return Bytes(Bytes::from_array([]))
  }
  let unit_bytes = bs.length()
  let limit = self.budget.limits().max_output_bytes
  let max_count = limit / unit_bytes
  match bigint_to_nonneg_int(n, max_count) {
    None =>
      bottom_err(
        ResourceLimit,
        LimitError::OutputBytesExceeded(limit + 1, limit).message(),
        span~,
      )
    Some(count) => {
      match self.budget.check_output_bytes(unit_bytes * count) {
        Err(e) => return bottom_err(ResourceLimit, e.message(), span~)
        Ok(_) => ()
      }
      let out : Array[Byte] = []
      for _ in 0..<count {
        for b in bs {
          out.push(b)
        }
      }
      Bytes(Bytes::from_array(out))
    }
  }
}

///|
fn Evaluator::repeat_list(
  self : Evaluator,
  l : ListValue,
  n : BigInt,
  span : @syntax.Span,
) -> Value {
  if l.tail is Some(_) {
    return bottom_err(Incomplete, "cannot repeat open list", span~)
  }
  let zero = BigInt::from_int(0)
  if n < zero {
    return bottom_err(
      InvalidOp,
      "negative list repeat count \{n.to_string()}",
      span~,
    )
  }
  if n.is_zero() || l.elems.is_empty() {
    return List({ elems: [], tail: None, })
  }
  let unit = l.elems.length()
  let limit = self.budget.limits().max_output_bytes
  let max_count = limit / unit
  match bigint_to_nonneg_int(n, max_count) {
    None =>
      bottom_err(
        ResourceLimit,
        LimitError::OutputBytesExceeded(limit + 1, limit).message(),
        span~,
      )
    Some(count) => {
      let out : Array[Value] = []
      for _ in 0..<count {
        for elem in l.elems {
          out.push(elem)
        }
      }
      List({ elems: out, tail: None, })
    }
  }
}

///|
fn Evaluator::eval_binary_with_use(
  self : Evaluator,
  scope : Scope,
  op : @syntax.BinaryOp,
  left_expr : @syntax.Expr,
  right_expr : @syntax.Expr,
  span : @syntax.Span,
  read_use : ReadUse,
) -> Value {
  match op {
    Or => return self.eval_disjunction_expr(scope, left_expr, right_expr)
    And => {
      let cache : Map[String, Int32] = Map([])
      let lid = match self.plan_or_expr(scope, left_expr, cache) {
        Err(v) => return v
        Ok(id) => id
      }
      let rid = match self.plan_or_expr(scope, right_expr, cache) {
        Err(v) => return v
        Ok(id) => id
      }
      match self.conjoin_plan_ids(lid, rid) {
        Err(v) => return v
        Ok(root) => return self.materialize_plan(root)
      }
    }
    Lor => {
      let l = self.resolve_for_op(
        self.eval_expr_in_scope_with_use(scope, left_expr, read_use),
      )
      match l {
        Bottom(e) => return Bottom(e)
        Bool(true) => return Bool(true)
        Bool(false) => {
          let r = self.resolve_for_op(
            self.eval_expr_in_scope_with_use(scope, right_expr, read_use),
          )
          return match r {
            Bottom(e) => Bottom(e)
            Bool(b) => Bool(b)
            _ =>
              bottom_err(
                if is_concrete_value(r) {
                  InvalidOp
                } else {
                  Incomplete
                },
                "`||` requires bool operands, got \{value_kind_name(r)}",
                span~,
              )
          }
        }
        _ =>
          return bottom_err(
            if is_concrete_value(l) {
              InvalidOp
            } else {
              Incomplete
            },
            "`||` requires bool operands, got \{value_kind_name(l)}",
            span~,
          )
      }
    }
    Land => {
      let l = self.resolve_for_op(
        self.eval_expr_in_scope_with_use(scope, left_expr, read_use),
      )
      match l {
        Bottom(e) => return Bottom(e)
        Bool(false) => return Bool(false)
        Bool(true) => {
          let r = self.resolve_for_op(
            self.eval_expr_in_scope_with_use(scope, right_expr, read_use),
          )
          return match r {
            Bottom(e) => Bottom(e)
            Bool(b) => Bool(b)
            _ =>
              bottom_err(
                if is_concrete_value(r) {
                  InvalidOp
                } else {
                  Incomplete
                },
                "`&&` requires bool operands, got \{value_kind_name(r)}",
                span~,
              )
          }
        }
        _ =>
          return bottom_err(
            if is_concrete_value(l) {
              InvalidOp
            } else {
              Incomplete
            },
            "`&&` requires bool operands, got \{value_kind_name(l)}",
            span~,
          )
      }
    }
    _ => ()
  }
  let lhs = self.resolve_for_op(
    self.eval_expr_in_scope_with_use(scope, left_expr, read_use),
  )
  match lhs {
    Bottom(errs) if has_resource_limit_error(errs) => return Bottom(errs)
    _ => ()
  }
  let rhs = self.resolve_for_op(
    self.eval_expr_in_scope_with_use(scope, right_expr, read_use),
  )
  match (lhs, rhs) {
    (Bottom(ea), Bottom(eb)) => return Bottom(merge_errors(ea, eb))
    (Bottom(e), _) | (_, Bottom(e)) => return Bottom(e)
    _ => ()
  }
  let lhs_origin = self.operand_origin_for(scope, left_expr, lhs)
  let rhs_origin = self.operand_origin_for(scope, right_expr, rhs)
  let op_result = match op {
    Eq =>
      match self.eval_values_equal(lhs, rhs, span) {
        Ok(b) => Bool(b)
        Err(v) => v
      }
    Neq =>
      match self.eval_values_equal(lhs, rhs, span) {
        Ok(b) => Bool(!b)
        Err(v) => v
      }
    Lt | Le | Gt | Ge =>
      match eval_ordered_compare(lhs, rhs, span) {
        Err(v) => v
        Ok(cmp) =>
          Bool(
            match op {
              Lt => cmp < 0
              Le => cmp <= 0
              Gt => cmp > 0
              Ge => cmp >= 0
              _ => false
            },
          )
      }
    Match | NotMatch =>
      match (lhs, rhs) {
        (String(input), String(pat)) =>
          match regex_match(pat, input) {
            Ok(matched) => Bool(if op == Match { matched } else { !matched })
            Err(msg) => bottom_err(RegexConflict, msg, span~)
          }
        _ =>
          bottom_err(
            if is_concrete_value(lhs) && is_concrete_value(rhs) {
              InvalidOp
            } else {
              Incomplete
            },
            "regex operator requires string operands",
            span~,
          )
      }
    Add =>
      match (lhs, rhs) {
        (Int(a), Int(b)) => {
          match
            check_bigint_bits(a.bit_length().to_int64(), self.budget, span) {
            Err(v) => return v
            Ok(_) => ()
          }
          match
            check_bigint_bits(b.bit_length().to_int64(), self.budget, span) {
            Err(v) => return v
            Ok(_) => ()
          }
          let res = a + b
          match
            check_bigint_bits(res.bit_length().to_int64(), self.budget, span) {
            Err(v) => return v
            Ok(_) => Int(res)
          }
        }
        (Float(a), Float(b)) =>
          eval_decimal_result(
            a.add(b, max_digits=self.budget.limits().max_output_bytes),
            span,
          )
        (Int(a), Float(b)) =>
          match bigint_to_decimal_bounded(a, self.budget, span) {
            Ok(da) =>
              eval_decimal_result(
                da.add(b, max_digits=self.budget.limits().max_output_bytes),
                span,
              )
            Err(v) => v
          }
        (Float(a), Int(b)) =>
          match bigint_to_decimal_bounded(b, self.budget, span) {
            Ok(db) =>
              eval_decimal_result(
                a.add(db, max_digits=self.budget.limits().max_output_bytes),
                span,
              )
            Err(v) => v
          }
        (String(a), String(b)) => {
          let max_out = self.budget.limits().max_output_bytes
          let max_out_i64 = max_out.to_int64()
          let mut total = add_utf8_bytes_bounded(0L, a, max_out_i64)
          total = add_utf8_bytes_bounded(total, b, max_out_i64)
          match check_output_bytes_i64(total, max_out, span) {
            Some(err_v) => return err_v
            None => ()
          }
          String(a + b)
        }
        (Bytes(a), Bytes(b)) => {
          match self.budget.check_output_bytes(a.length() + b.length()) {
            Err(e) => return bottom_err(ResourceLimit, e.message(), span~)
            Ok(_) => ()
          }
          let out : Array[Byte] = []
          for byte in a {
            out.push(byte)
          }
          for byte in b {
            out.push(byte)
          }
          Bytes(Bytes::from_array(out))
        }
        (List(_), List(_)) =>
          bottom_err(
            InvalidOp,
            "addition of lists is superseded by list.Concat",
            span~,
          )
        _ =>
          bottom_err(
            if is_concrete_value(lhs) && is_concrete_value(rhs) {
              InvalidOp
            } else {
              Incomplete
            },
            "cannot apply `+` to \{value_kind_name(lhs)} and \{value_kind_name(rhs)}",
            span~,
          )
      }
    Sub =>
      match (lhs, rhs) {
        (Int(a), Int(b)) => {
          match
            check_bigint_bits(a.bit_length().to_int64(), self.budget, span) {
            Err(v) => return v
            Ok(_) => ()
          }
          match
            check_bigint_bits(b.bit_length().to_int64(), self.budget, span) {
            Err(v) => return v
            Ok(_) => ()
          }
          let res = a - b
          match
            check_bigint_bits(res.bit_length().to_int64(), self.budget, span) {
            Err(v) => return v
            Ok(_) => Int(res)
          }
        }
        (Float(a), Float(b)) =>
          eval_decimal_result(
            a.sub(b, max_digits=self.budget.limits().max_output_bytes),
            span,
          )
        (Int(a), Float(b)) =>
          match bigint_to_decimal_bounded(a, self.budget, span) {
            Ok(da) =>
              eval_decimal_result(
                da.sub(b, max_digits=self.budget.limits().max_output_bytes),
                span,
              )
            Err(v) => v
          }
        (Float(a), Int(b)) =>
          match bigint_to_decimal_bounded(b, self.budget, span) {
            Ok(db) =>
              eval_decimal_result(
                a.sub(db, max_digits=self.budget.limits().max_output_bytes),
                span,
              )
            Err(v) => v
          }
        _ =>
          bottom_err(
            if is_concrete_value(lhs) && is_concrete_value(rhs) {
              InvalidOp
            } else {
              Incomplete
            },
            "cannot apply `-` to \{value_kind_name(lhs)} and \{value_kind_name(rhs)}",
            span~,
          )
      }
    Mul =>
      match (lhs, rhs) {
        (Int(a), Int(b)) =>
          if a.is_zero() || b.is_zero() {
            Int(BigInt::from_int(0))
          } else {
            let one = BigInt::from_int(1)
            let neg_one = BigInt::from_int(-1)
            if a == one || a == neg_one || b == one || b == neg_one {
              let res = a * b
              match
                check_bigint_bits(
                  res.bit_length().to_int64(),
                  self.budget,
                  span,
                ) {
                Err(v) => return v
                Ok(_) => Int(res)
              }
            } else {
              let ab = a.bit_length().to_int64()
              let bb = b.bit_length().to_int64()
              let max_bits = self.budget.limits().max_output_bytes.to_int64() *
                8L
              match check_bigint_bits(ab, self.budget, span) {
                Err(v) => return v
                Ok(_) => ()
              }
              match check_bigint_bits(bb, self.budget, span) {
                Err(v) => return v
                Ok(_) => ()
              }
              if ab + bb > max_bits + 1L {
                match check_bigint_bits(ab + bb - 1L, self.budget, span) {
                  Err(v) => return v
                  Ok(_) => ()
                }
              }
              let res = a * b
              match
                check_bigint_bits(
                  res.bit_length().to_int64(),
                  self.budget,
                  span,
                ) {
                Err(v) => return v
                Ok(_) => Int(res)
              }
            }
          }
        (Float(a), Float(b)) =>
          eval_decimal_result(
            a.mul(b, max_digits=self.budget.limits().max_output_bytes),
            span,
          )
        (Int(a), Float(b)) =>
          match bigint_to_decimal_bounded(a, self.budget, span) {
            Ok(da) =>
              eval_decimal_result(
                da.mul(b, max_digits=self.budget.limits().max_output_bytes),
                span,
              )
            Err(v) => v
          }
        (Float(a), Int(b)) =>
          match bigint_to_decimal_bounded(b, self.budget, span) {
            Ok(db) =>
              eval_decimal_result(
                a.mul(db, max_digits=self.budget.limits().max_output_bytes),
                span,
              )
            Err(v) => v
          }
        (String(s), Int(n)) | (Int(n), String(s)) =>
          self.repeat_string(s, n, span)
        (Bytes(bs), Int(n)) | (Int(n), Bytes(bs)) =>
          self.repeat_bytes(bs, n, span)
        (List(l), Int(n)) | (Int(n), List(l)) => self.repeat_list(l, n, span)
        _ =>
          bottom_err(
            if is_concrete_value(lhs) && is_concrete_value(rhs) {
              InvalidOp
            } else {
              Incomplete
            },
            "cannot apply `*` to \{value_kind_name(lhs)} and \{value_kind_name(rhs)}",
            span~,
          )
      }
    QuoSlash => {
      let da_res : Result[Decimal, Value] = match lhs {
        Float(d) => Ok(d)
        Int(n) => bigint_to_decimal_bounded(n, self.budget, span)
        _ =>
          Err(
            bottom_err(
              if is_concrete_value(lhs) {
                InvalidOp
              } else {
                Incomplete
              },
              "operator `/` requires numeric operands",
              span~,
            ),
          )
      }
      let db_res : Result[Decimal, Value] = match rhs {
        Float(d) => Ok(d)
        Int(n) => bigint_to_decimal_bounded(n, self.budget, span)
        _ =>
          Err(
            bottom_err(
              if is_concrete_value(rhs) {
                InvalidOp
              } else {
                Incomplete
              },
              "operator `/` requires numeric operands",
              span~,
            ),
          )
      }
      match (da_res, db_res) {
        (Err(v), _) | (_, Err(v)) => v
        (Ok(da), Ok(db)) => eval_decimal_result(da.div(db), span)
      }
    }
    Div => eval_int_div_op("div", lhs, rhs, span)
    Mod => eval_int_div_op("mod", lhs, rhs, span)
    Quo => eval_int_div_op("quo", lhs, rhs, span)
    Rem => eval_int_div_op("rem", lhs, rhs, span)
    Or | And | Lor | Land =>
      bottom_err(InvalidOp, "unreachable binary op", span~)
  }
  self.tag_binary_failure(
    op_result,
    op,
    lhs,
    rhs,
    lhs_origin,
    rhs_origin,
    span,
    Some(left_expr.span()),
    Some(right_expr.span()),
  )
}

///|
fn Evaluator::eval_expr_in_scope(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
) -> Value {
  self.eval_expr_in_scope_with_use(scope, expr, Ordinary)
}

///|
fn Evaluator::eval_expr_outcome(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  read_use : ReadUse,
  demand : EvalDemand,
) -> EvalOutcome {
  match self.budget.consume_step() {
    Err(e) => return EvalFatal(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return EvalFatal(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let proof_frame : ListReadFrame? = if scope.list_support_use is Some(proof) &&
    scope.list_occurrence is Some(link) &&
    expr.span() == proof.rhs.span() {
    proof.concrete = false
    if link.route is Some(route) {
      proof.source_reads = route.reads.copy()
      proof.blocked = list_path_contains(route.reads, proof.path)
    }
    let frame : ListReadFrame = {
      origin_plan: link.origin,
      origin_parts: link.parts,
      reads: [],
      slot_prefixes: Map([]),
      recording: true,
      dep_stack: [],
      violation: None,
    }
    self.list_read_frames.push(frame)
    Some(frame)
  } else {
    None
  }
  let was_pending = self.plan_pending
  let res = match expr {
    Null(_) => Null
    Bool(b, _) => Bool(b)
    Int(raw, span) =>
      match parse_int_literal(raw) {
        Ok(n) => Int(n)
        Err(msg) => bottom_err(SyntaxError, msg, span~)
      }
    Float(raw, span) =>
      match parse_decimal_literal(raw) {
        Ok(d) => Float(d)
        Err(msg) => bottom_err(SyntaxError, msg, span~)
      }
    String(s, _) => String(s)
    Bytes(bs, _) => Bytes(bs)
    Bottom(span) =>
      self.eval_bottom_failure(
        ConstraintConflict,
        ValueConflict,
        "explicit bottom `_|_`",
        span~,
      )
    StringInterp(parts, span) => self.eval_string_interp(scope, parts, span)
    BytesInterp(parts, span) => self.eval_bytes_interp(scope, parts, span)
    Ident(name, kind, span) =>
      self.lookup_ident_with_use(scope, name, kind, span, read_use)
    Unary(op, inner, span) =>
      self.eval_unary_with_use(scope, op, inner, span, read_use)
    Binary(op, left, right, span) =>
      self.eval_binary_with_use(scope, op, left, right, span, read_use)
    Struct(decls, _) => {
      let struct_scope = self.new_scope(Some(scope))
      self.eval_struct_decls_in_scope(struct_scope, decls, None)
    }
    List(_, _, _, _) =>
      match self.plan_or_expr(scope, expr, Map([])) {
        Err(v) => v
        Ok(pid) => self.force_list_term(pid)
      }
    Selector(target, label, span) =>
      match self.plan_term_for_expr(scope, expr) {
        Err(v) => v
        Ok(Some(pid)) =>
          match self.plan_projection_supported(pid) {
            Err(v) => v
            Ok(true) => self.materialize_plan(pid)
            Ok(false) =>
              self.eval_selector_with_use(scope, target, label, span, read_use)
          }
        Ok(None) =>
          self.eval_selector_with_use(scope, target, label, span, read_use)
      }
    Index(target, index, span) =>
      match self.plan_term_for_expr(scope, expr) {
        Err(v) => v
        Ok(Some(pid)) =>
          match self.plan_projection_supported(pid) {
            Err(v) => v
            Ok(true) => self.materialize_plan(pid)
            Ok(false) =>
              self.eval_index_with_use(scope, target, index, span, read_use)
          }
        Ok(None) =>
          self.eval_index_with_use(scope, target, index, span, read_use)
      }
    Slice(target, low, high, span) =>
      self.eval_slice_with_use(scope, target, low, high, span, read_use)
    Call(callee, args, span) => self.eval_call(scope, callee, args, span)
    Paren(inner, _) => self.eval_expr_in_scope_with_use(scope, inner, read_use)
    Alias(name, inner, _) =>
      match inner {
        Struct(decls, _) => {
          let struct_scope = self.new_scope(Some(scope))
          struct_scope.aliases.push({
            name,
            target: SelfStructAlias(struct_scope),
            state: Unstarted,
          })
          self.eval_struct_decls_in_scope(struct_scope, decls, None)
        }
        _ => {
          let child = self.new_scope(Some(scope))
          child.aliases.push({
            name,
            target: ExprAlias(scope, inner),
            state: Unstarted,
          })
          self.eval_expr_in_scope(child, inner)
        }
      }
  }
  self.budget.leave_depth()
  let hit_pending = self.plan_pending && !was_pending
  if proof_frame is Some(read_frame) {
    ignore(self.list_read_frames.pop())
    if !hit_pending && scope.list_support_use is Some(proof) {
      let deps = proof.source_reads.copy()
      for path in read_frame.reads {
        list_path_add_unique(deps, path)
      }
      proof.source_reads = deps
      if list_path_contains(deps, proof.path) {
        proof.blocked = true
      }
    }
  }
  if !hit_pending &&
    scope.list_support_use is Some(proof) &&
    expr.span() == proof.rhs.span() &&
    is_concrete_value(res) &&
    !res.is_bottom() {
    proof.concrete = true
  }
  if hit_pending && res.is_top() {
    EvalWaiting
  } else {
    self.outcome_of_value(res, demand)
  }
}

///|
fn Evaluator::eval_expr_in_scope_with_use(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  read_use : ReadUse,
) -> Value {
  let outcome = self.eval_expr_outcome(scope, expr, read_use, OrdinaryValue)
  self.eval_outcome_to_value(outcome)
}

///|
fn Evaluator::operand_origin_expr(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  depth : Int32,
) -> OperandOrigin {
  if depth > 64 {
    return DerivedConstraint
  }
  match expr {
    Paren(inner, _) | Alias(_, inner, _) | Unary(Default, inner, _) =>
      self.operand_origin_expr(scope, inner, depth + 1)
    Ident(name, kind, _) => {
      if kind == Regular && name.has_prefix("__") {
        return if lookup_predeclared(name) is Some(_) {
          PredeclaredConstraint
        } else {
          DerivedConstraint
        }
      }
      let mut cur : Scope? = Some(scope)
      while cur is Some(sc) {
        if kind == Regular &&
          (
            sc.element_terms.contains(name) ||
            sc.list_consumed_bindings.contains(name)
          ) {
          return DerivedConstraint
        }
        if kind == Regular {
          for ab in sc.aliases {
            if ab.name == name {
              return match ab.target {
                ValueAlias(v) =>
                  if is_concrete_value(v) {
                    ConcreteOperand
                  } else {
                    DerivedConstraint
                  }
                ExprAlias(target_scope, texpr) =>
                  self.operand_origin_expr(target_scope, texpr, depth + 1)
                FieldAlias(field_scope, fkind, fname) =>
                  BoundConstraint(
                    "field:\{field_scope.id}:\{plan_ident_kind_tag(fkind)}:\{fname}",
                  )
                SelfStructAlias(target_scope) =>
                  BoundConstraint("self:\{target_scope.id}")
              }
            }
          }
          for lb in sc.lets {
            if lb.name == name {
              return BoundConstraint("let:\{sc.id}:\{name}")
            }
          }
        }
        if scope_has_lexical_field(sc, kind, name) {
          if find_lexical_field_group_owner(sc, kind, name) is Some(_) {
            return BoundConstraint(
              "field:\{sc.id}:\{plan_ident_kind_tag(kind)}:\{name}",
            )
          }
        }
        cur = sc.parent
      }
      if kind == Regular && lookup_predeclared(name) is Some(_) {
        PredeclaredConstraint
      } else {
        DerivedConstraint
      }
    }
    _ => DerivedConstraint
  }
}

///|
fn Evaluator::operand_origin_for(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  v : Value,
) -> OperandOrigin {
  if is_concrete_value(v) {
    ConcreteOperand
  } else if v.is_bottom() {
    DerivedConstraint
  } else if v is Top {
    PendingOperand
  } else {
    self.operand_origin_expr(scope, expr, 0)
  }
}

///|
fn classify_predeclared_requirement(
  op : @syntax.BinaryOp,
  side : BinaryOperandSide,
  ev : BinaryOperandEvidence,
) -> OperandRequirement {
  let _ = ev
  match op {
    Eq
    | Neq
    | Lt
    | Le
    | Gt
    | Ge
    | Add
    | Sub
    | Mul
    | QuoSlash
    | Div
    | Mod
    | Quo
    | Rem
    | Match
    | NotMatch =>
      match side {
        LeftOperand | RightOperand => InvalidConstraintOperand
      }
    Or | And | Lor | Land => Satisfied
  }
}

///|
fn classify_derived_requirement(
  op : @syntax.BinaryOp,
  side : BinaryOperandSide,
  ev : BinaryOperandEvidence,
) -> OperandRequirement {
  let _ = op
  if ev.concrete {
    return Satisfied
  }
  match side {
    LeftOperand | RightOperand =>
      if ev.origin == DerivedConstraint {
        NeedsBoundValue
      } else {
        ExistingFailure
      }
  }
}

///|
fn classify_operand_requirement(
  op : @syntax.BinaryOp,
  side : BinaryOperandSide,
  ev : BinaryOperandEvidence,
) -> OperandRequirement {
  if ev.concrete {
    return Satisfied
  }
  match ev.origin {
    ConcreteOperand => ExistingFailure
    PredeclaredConstraint => classify_predeclared_requirement(op, side, ev)
    BoundConstraint(_) => NeedsBoundValue
    DerivedConstraint => classify_derived_requirement(op, side, ev)
    PendingOperand => OperandWaiting
  }
}

///|
fn classify_binary_failure(
  evidence : BinaryFailureEvidence,
  err : CueError,
) -> BinaryDisposition {
  if err.kind == ResourceLimit {
    return BinaryFatal
  }
  let lreq = classify_operand_requirement(
    evidence.op,
    LeftOperand,
    evidence.lhs,
  )
  let rreq = classify_operand_requirement(
    evidence.op,
    RightOperand,
    evidence.rhs,
  )
  let mut invalid = false
  let mut waiting = false
  let mut bound = false
  let mut existing = false
  match lreq {
    InvalidConstraintOperand => invalid = true
    OperandWaiting => waiting = true
    NeedsBoundValue => bound = true
    ExistingFailure => existing = true
    Satisfied => ()
  }
  match rreq {
    InvalidConstraintOperand => invalid = true
    OperandWaiting => waiting = true
    NeedsBoundValue => bound = true
    ExistingFailure => existing = true
    Satisfied => ()
  }
  if invalid {
    return BinaryReject
  }
  if waiting {
    return BinaryWaiting
  }
  if bound || existing {
    return BinaryNonConcrete
  }
  BinaryOrdinary
}

///|
fn binary_evidence_primary_origin(
  evidence : BinaryFailureEvidence,
  disposition : BinaryDisposition,
  err : CueError,
) -> OperandOrigin? {
  match disposition {
    BinaryReject => Some(PredeclaredConstraint)
    BinaryWaiting => Some(PendingOperand)
    BinaryFatal => None
    BinaryNonConcrete =>
      if !evidence.lhs.concrete && evidence.lhs.origin != ConcreteOperand {
        Some(evidence.lhs.origin)
      } else if !evidence.rhs.concrete && evidence.rhs.origin != ConcreteOperand {
        Some(evidence.rhs.origin)
      } else {
        Some(DerivedConstraint)
      }
    BinaryOrdinary =>
      if evidence.lhs.concrete && evidence.rhs.concrete {
        match err.kind {
          Incomplete => Some(DerivedConstraint)
          InvalidOp | InvalidArg => Some(ConcreteOperand)
          _ => None
        }
      } else if !evidence.lhs.concrete && evidence.lhs.origin != ConcreteOperand {
        Some(evidence.lhs.origin)
      } else if !evidence.rhs.concrete && evidence.rhs.origin != ConcreteOperand {
        Some(evidence.rhs.origin)
      } else {
        None
      }
  }
}

///|
fn binary_failure_cause(
  evidence : BinaryFailureEvidence,
  disposition : BinaryDisposition,
  err : CueError,
) -> EvalCause {
  if err.kind == ResourceLimit {
    return ResourceFailure
  }
  match disposition {
    BinaryReject => InvalidOperand
    BinaryWaiting => UnresolvedDependency
    BinaryFatal => ResourceFailure
    BinaryNonConcrete => NonConcreteOperation
    BinaryOrdinary =>
      match err.kind {
        Incomplete => NonConcreteOperation
        InvalidOp | InvalidArg =>
          if evidence.lhs.concrete && evidence.rhs.concrete {
            InvalidOperand
          } else {
            NonConcreteOperation
          }
        ValueConflict
        | TypeConflict
        | BoundsConflict
        | RegexConflict
        | FieldNotAllowed
        | MissingRequired => ConstraintConflict
        _ => {
          let (cause, _) = eval_fallback_cause(err)
          cause
        }
      }
  }
}

///|
fn failure_requires_global_rejection(f : EvalFailure) -> Bool {
  match f.binary_evidence {
    Some(ev) =>
      if f.errors.is_empty() {
        false
      } else {
        classify_binary_failure(ev, f.errors[0]) is BinaryReject
      }
    None =>
      match f.cause {
        InvalidOperand | NonConcreteOperation =>
          match f.origin_operand {
            Some(PredeclaredConstraint) => true
            _ => false
          }
        _ => false
      }
  }
}

///|
fn Evaluator::tag_binary_failure(
  self : Evaluator,
  result : Value,
  op : @syntax.BinaryOp,
  lhs : Value,
  rhs : Value,
  lhs_origin : OperandOrigin,
  rhs_origin : OperandOrigin,
  span : @syntax.Span,
  lhs_span : @syntax.Span?,
  rhs_span : @syntax.Span?,
) -> Value {
  match result {
    Bottom(errs) => {
      let evidence : BinaryFailureEvidence = {
        op,
        lhs: {
          origin: lhs_origin,
          concrete: is_concrete_value(lhs),
          span: lhs_span,
        },
        rhs: {
          origin: rhs_origin,
          concrete: is_concrete_value(rhs),
          span: rhs_span,
        },
      }
      for err in errs {
        let existing = self.lookup_eval_failure(err)
        let already = match existing {
          Some(f) => f.binary_evidence is Some(_)
          None => false
        }
        if already {
          continue
        }
        let disposition = classify_binary_failure(evidence, err)
        let cause = binary_failure_cause(evidence, disposition, err)
        let origin_operand = binary_evidence_primary_origin(
          evidence, disposition, err,
        )
        let record_span = match disposition {
          BinaryReject =>
            if !evidence.lhs.concrete &&
              evidence.lhs.origin == PredeclaredConstraint {
              match evidence.lhs.span {
                Some(sp) => sp
                None => span
              }
            } else {
              match evidence.rhs.span {
                Some(sp) => sp
                None => span
              }
            }
          _ =>
            match evidence.lhs.span {
              Some(sp) => sp
              None => span
            }
        }
        match existing {
          Some(base) => {
            let keep_cause = match base.cause {
              ResourceFailure | MatcherFatal | StaticReferenceError => true
              _ => false
            }
            let failure : EvalFailure = {
              ..base,
              cause: if keep_cause {
                base.cause
              } else {
                cause
              },
              errors: [err],
              origin_span: Some(record_span),
              origin_operand: if keep_cause {
                base.origin_operand
              } else {
                origin_operand
              },
              binary_evidence: Some(evidence),
            }
            self.eval_failures.set(eval_error_key(err), failure)
          }
          None =>
            ignore(
              self.record_error_failure(
                err,
                cause,
                origin_span=record_span,
                origin_operand?,
                binary_evidence=evidence,
              ),
            )
        }
      }
    }
    _ => ()
  }
  result
}

///|
fn Evaluator::tag_static_errors(
  self : Evaluator,
  errs : Array[CueError],
) -> Unit {
  for err in errs {
    if self.lookup_eval_failure(err) is None {
      let cause = match err.kind {
        ResourceLimit => ResourceFailure
        _ => StaticReferenceError
      }
      ignore(self.record_error_failure(err, cause))
    }
  }
}

///|
fn Evaluator::is_root_optional_absent_failure(
  self : Evaluator,
  err : CueError,
) -> Bool {
  match self.lookup_eval_failure(err) {
    Some(f) =>
      match (f.cause, f.origin_binding) {
        (AbsentOptionalRead, Some(_)) => err.path.is_empty()
        _ => false
      }
    None => false
  }
}

///|
fn Evaluator::annotate_read_cause(
  self : Evaluator,
  read_use : ReadUse,
  origin : ReadOrigin,
  v : Value,
) -> Value {
  match (read_use, origin) {
    (ConditionOperand, Bound(name)) =>
      match v {
        Bottom(errs) => {
          if has_resource_limit_error(errs) {
            return Bottom(errs)
          }
          let out : Array[CueError] = []
          for e in errs {
            if self.is_root_optional_absent_failure(e) {
              let next = e.with_prefix(name)
              match self.lookup_eval_failure(e) {
                Some(f) =>
                  self.eval_failures.set(eval_error_key(next), {
                    ..f,
                    errors: [next],
                  })
                None => ()
              }
              out.push(next)
            } else {
              out.push(e)
            }
          }
          Bottom(out)
        }
        _ => v
      }
    (ConditionOperand, DirectAbsent)
    | (ConditionOperand, Other)
    | (Ordinary, _) => v
  }
}

///|
priv struct ListDepContext {
  prefix : Array[String]
  scopes : Map[Int32, Bool]
}

///|
priv struct ListReadFrame {
  origin_plan : Int32
  origin_parts : Map[Int32, Bool]
  reads : Array[Array[String]]
  slot_prefixes : Map[String, Array[String]]
  mut recording : Bool
  dep_stack : Array[ListDepContext]
  mut violation : CueError?
}

///|
fn list_path_eq(a : Array[String], b : Array[String]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if a[i] != b[i] {
      return false
    }
  }
  true
}

///|
fn list_path_add(prefix : Array[String], name : String) -> Array[String] {
  let out = prefix.copy()
  out.push(name)
  out
}

///|
fn list_path_contains(
  paths : Array[Array[String]],
  path : Array[String],
) -> Bool {
  for p in paths {
    if list_path_eq(p, path) {
      return true
    }
  }
  false
}

///|
fn list_path_add_unique(
  paths : Array[Array[String]],
  path : Array[String],
) -> Unit {
  if !list_path_contains(paths, path) {
    paths.push(path)
  }
}

///|
fn list_slot_key(prep_id : Int32, si : Int32) -> String {
  prep_id.to_string() + ":" + si.to_string()
}

///|
fn Evaluator::list_read_record(
  self : Evaluator,
  frame : ListReadFrame,
  path : Array[String],
) -> Unit {
  let _ = self
  if frame.recording {
    list_path_add_unique(frame.reads, path.copy())
  }
}

///|
fn Evaluator::list_find_origin_frame(
  self : Evaluator,
  target : Int32,
) -> ListReadFrame? {
  let mut t = target
  while true {
    for i = self.list_read_frames.length(); i > 0; i = i - 1 {
      let frame = self.list_read_frames[i - 1]
      if frame.recording && frame.origin_parts.contains(t) {
        return Some(frame)
      }
    }
    match self.plan_nodes[t] {
      PBinding(inner, _) => t = inner
      _ => break
    }
  }
  None
}

///|
fn Evaluator::list_find_slot_context(
  self : Evaluator,
  key : String,
) -> (ListReadFrame, Array[String])? {
  let mut i = self.list_read_frames.length()
  while i > 0 {
    i -= 1
    let frame = self.list_read_frames[i]
    if frame.recording {
      if frame.slot_prefixes.get(key) is Some(prefix) {
        return Some((frame, prefix))
      }
    }
  }
  None
}

///|
fn Evaluator::list_record_lexical_read(
  self : Evaluator,
  sc_id : Int32,
  owner_id : Int32,
  name : String,
) -> Unit {
  let mut i = self.list_read_frames.length()
  while i > 0 {
    i -= 1
    let frame = self.list_read_frames[i]
    if !frame.recording {
      continue
    }
    let mut j = frame.dep_stack.length()
    while j > 0 {
      j -= 1
      let ctx = frame.dep_stack[j]
      if ctx.scopes.contains(sc_id) || ctx.scopes.contains(owner_id) {
        self.list_read_record(frame, list_path_add(ctx.prefix, name))
        return
      }
    }
  }
}

///|
priv suberror DocumentProjectionFailure {
  DocumentProjectionFailure(CueError)
}

///|
fn document_projection_step(
  b : EvalBudget,
) -> Unit raise DocumentProjectionFailure {
  if b.consume_step() is Err(e) {
    raise DocumentProjectionFailure(CueError::new(ResourceLimit, e.message()))
  }
}

///|
fn document_projection_copy(
  v : Value,
  b : EvalBudget,
) -> Value raise DocumentProjectionFailure {
  document_projection_step(b)
  if b.enter_depth() is Err(e) {
    raise DocumentProjectionFailure(CueError::new(ResourceLimit, e.message()))
  }
  defer b.leave_depth()
  match v {
    Struct(s) => {
      let fields : Array[StructField] = []
      for f in s.iteration_fields() {
        if f.kind != Hidden && f.kind != HiddenDef {
          fields.push({ ..f, value: document_projection_copy(f.value, b), })
        }
      }
      let patterns : Array[PatternConstraint] = []
      for pat in s.patterns {
        patterns.push({
          ..pat,
          key_constraint: document_projection_copy(pat.key_constraint, b),
          value_constraint: document_projection_copy(pat.value_constraint, b),
        })
      }
      let closed_rules : Array[AllowedSet] = []
      for rule in s.closed_rules {
        let ps : Array[Value] = []
        for x in rule.patterns {
          ps.push(document_projection_copy(x, b))
        }
        let allowed : Array[String] = []
        for n in rule.fields {
          document_projection_step(b)
          allowed.push(n)
        }
        closed_rules.push({ ..rule, fields: allowed, patterns: ps, })
      }
      Struct(
        StructValue::normalized(
          fields,
          patterns,
          closed_rules,
          s.allow_ellipsis,
        ).inherit_registration(s),
      )
    }
    List(l) => {
      let elems : Array[Value] = []
      for x in l.elems {
        elems.push(document_projection_copy(x, b))
      }
      let tail = match l.tail {
        Some(t) => Some(document_projection_copy(t, b))
        None => None
      }
      List({ elems, tail, })
    }
    Disjunction(d) => {
      let items : Array[Disjunct] = []
      for arm in d.items {
        items.push({ ..arm, value: document_projection_copy(arm.value, b), })
      }
      Disjunction({ ..d, items, })
    }
    Constrained(inner, cs) => {
      let out : Array[ValidatorConstraint] = []
      for c in cs {
        match c {
          Builtin(p, n, args) => {
            let a = []
            for x in args {
              a.push(document_projection_copy(x, b))
            }
            out.push(Builtin(p, n, a))
          }
          MatchN(x, vs) => {
            let arr = []
            for a in vs {
              arr.push(document_projection_copy(a, b))
            }
            out.push(MatchN(document_projection_copy(x, b), arr))
          }
        }
      }
      Constrained(document_projection_copy(inner, b), out)
    }
    _ => {
      let used : Ref[Int32] = { val: b.steps_used(), }
      let copy = clone_value_detached_rec(
        v,
        b.current_depth() - 1,
        b.limits().max_depth,
        used,
        b.limits().max_eval_steps,
      )
      while b.steps_used() < used.val {
        document_projection_step(b)
      }
      match copy {
        Ok(value) => value
        Err(e) => raise DocumentProjectionFailure(e)
      }
    }
  }
}

///|
/// A detached, public import snapshot and the names with a retained lexical
/// field plan. Used only when exporting a standalone definition document;
/// no owner id, evaluation scope, cache or mutable session storage escapes.
/// A missing path is not an imported local package (e.g. a standard library).
pub fn SchemaSession::definition_document_view(
  self : SchemaSession,
  path : String,
) -> Result[(Value, Array[(@syntax.IdentKind, String)])?, CueError] {
  let ev = self.ev
  try {
    document_projection_step(ev.budget)
    let snap = match ev.imported_packages.get(path) {
      Some(v) => v
      None => return Ok(None)
    }
    let live : Array[(@syntax.IdentKind, String)] = []
    if ev.imported_plan_scopes.get(path) is Some(scope) &&
      ev.imported_plan_roots.get(path) is Some(pid) &&
      ev.plan_nodes[pid] is PStruct(_) &&
      snap is Struct(s) {
      for f in s.fields {
        document_projection_step(ev.budget)
        if find_field_group(scope, f.kind, f.name) is Some(g) &&
          g.constraint == Normal &&
          !g.entries.is_empty() {
          let mut is_live = true
          if f.kind == Regular {
            for entry in g.entries {
              match entry.payload {
                FieldExpr(e) if plan_expr_has_hidden(e) => is_live = false
                FieldValue(v, _, _) if plan_value_has_hidden(v) =>
                  is_live = false
                _ => ()
              }
            }
          }
          if is_live {
            live.push((f.kind, f.name))
          }
        }
      }
    }
    Ok(Some((document_projection_copy(snap, ev.budget), live)))
  } catch {
    DocumentProjectionFailure(e) => Err(e)
  }
}
