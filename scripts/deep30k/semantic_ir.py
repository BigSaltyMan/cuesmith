"""Unified semantic IR for Deep30K Round 2.

The IR is the source of truth for generation: CUE source is rendered only after
the typed graph of declarations, bindings, expressions and observations has been
constructed. Node ids are inspection handles only and never participate in
structural fingerprints.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum
from typing import Any


class NodeKind(str, Enum):
    FILE = "FILE"
    PACKAGE = "PACKAGE"
    IMPORT = "IMPORT"
    STRUCT = "STRUCT"
    FIELD = "FIELD"
    DEFINITION = "DEFINITION"
    HIDDEN_FIELD = "HIDDEN_FIELD"
    LET_DECL = "LET_DECL"
    FIELD_ALIAS = "FIELD_ALIAS"
    EXPR_ALIAS = "EXPR_ALIAS"
    PATTERN_FIELD = "PATTERN_FIELD"
    IDENT = "IDENT"
    LITERAL = "LITERAL"
    SELECTOR = "SELECTOR"
    INDEX = "INDEX"
    SLICE = "SLICE"
    CONJUNCTION = "CONJUNCTION"
    DISJUNCTION = "DISJUNCTION"
    DEFAULT_ARM = "DEFAULT_ARM"
    CALL = "CALL"
    BINARY = "BINARY"
    UNARY = "UNARY"
    LIST = "LIST"
    LIST_TAIL = "LIST_TAIL"
    COMPREHENSION = "COMPREHENSION"
    FOR_CLAUSE = "FOR_CLAUSE"
    IF_CLAUSE = "IF_CLAUSE"
    LET_CLAUSE = "LET_CLAUSE"
    EMBED = "EMBED"
    DYNAMIC_LABEL = "DYNAMIC_LABEL"
    CONDITIONAL = "CONDITIONAL"
    STRING_INTERPOLATION = "STRING_INTERPOLATION"
    BYTES_INTERPOLATION = "BYTES_INTERPOLATION"


class EdgeKind(str, Enum):
    VALUE_READ = "VALUE_READ"
    LEXICAL_REFERENCE = "LEXICAL_REFERENCE"
    FIELD_CONTRIBUTION = "FIELD_CONTRIBUTION"
    CONJUNCTION = "CONJUNCTION"
    EMBEDDING = "EMBEDDING"
    DEFAULT_SELECTION = "DEFAULT_SELECTION"
    DISJUNCTION_ARM = "DISJUNCTION_ARM"
    OPTIONAL_ACTIVATION = "OPTIONAL_ACTIVATION"
    REQUIRED_CONSTRAINT = "REQUIRED_CONSTRAINT"
    LIST_BASIS = "LIST_BASIS"
    LIST_ITERATION = "LIST_ITERATION"
    LIST_POSITION = "LIST_POSITION"
    LIST_TAIL = "LIST_TAIL"
    FILTER_CONDITION = "FILTER_CONDITION"
    DYNAMIC_KEY = "DYNAMIC_KEY"
    PROJECTION = "PROJECTION"
    DERIVED_VALUE = "DERIVED_VALUE"
    STATIC_USAGE = "STATIC_USAGE"
    SCOPE_SHADOWING = "SCOPE_SHADOWING"
    PACKAGE_REFERENCE = "PACKAGE_REFERENCE"
    IMPORT_REFERENCE = "IMPORT_REFERENCE"


class BindingKind(str, Enum):
    FIELD = "FIELD"
    DEFINITION = "DEFINITION"
    HIDDEN_FIELD = "HIDDEN_FIELD"
    DECL_LET = "DECL_LET"
    FIELD_ALIAS = "FIELD_ALIAS"
    PATTERN_ALIAS = "PATTERN_ALIAS"
    CLAUSE_LET = "CLAUSE_LET"
    ITERATION_KEY = "ITERATION_KEY"
    ITERATION_VALUE = "ITERATION_VALUE"
    IMPORT = "IMPORT"
    PREDECLARED = "PREDECLARED"


class GenerationIntent(str, Enum):
    SEMANTIC_POSITIVE = "SEMANTIC_POSITIVE"
    SEMANTIC_NEGATIVE = "SEMANTIC_NEGATIVE"
    STATIC_NEGATIVE = "STATIC_NEGATIVE"


class ObservationKind(str, Enum):
    OUTPUT_FIELD = "OUTPUT_FIELD"
    FIELD_PRESENCE = "FIELD_PRESENCE"
    DERIVED_FIELD = "DERIVED_FIELD"
    LIST_POSITION = "LIST_POSITION"
    LIST_LENGTH = "LIST_LENGTH"
    CONSTRAINT_CONFLICT = "CONSTRAINT_CONFLICT"
    OPTIONAL_ABSENCE = "OPTIONAL_ABSENCE"
    STATIC_DECLARATION = "STATIC_DECLARATION"
    STATIC_REFERENCE = "STATIC_REFERENCE"
    CROSS_FILE_BINDING = "CROSS_FILE_BINDING"
    EXPORT_VALUE = "EXPORT_VALUE"


class RelationKind(str, Enum):
    EQUIVALENT_JSON = "EQUIVALENT_JSON"
    EQUIVALENT_REJECTION = "EQUIVALENT_REJECTION"
    ACCEPT_TO_REJECT = "ACCEPT_TO_REJECT"
    REJECT_TO_ACCEPT = "REJECT_TO_ACCEPT"
    EXPECTED_FIELD_CHANGE = "EXPECTED_FIELD_CHANGE"
    EXPECTED_DIAGNOSTIC_CHANGE = "EXPECTED_DIAGNOSTIC_CHANGE"
    STATIC_REFERENCE_PRESERVED = "STATIC_REFERENCE_PRESERVED"


class RelationOutcome(str, Enum):
    SATISFIED = "SATISFIED"
    VIOLATED = "VIOLATED"
    UNAVAILABLE = "UNAVAILABLE"


@dataclass(frozen=True)
class SemanticNode:
    node_id: int
    kind: NodeKind
    scope_id: int
    children: tuple[int, ...] = ()
    declared_binding: int | None = None
    referenced_binding: int | None = None
    attributes: dict[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class FileIR:
    name: str
    root_node: int
    package: str | None = None
    is_module_metadata: bool = False


@dataclass(frozen=True)
class ObservationRoot:
    node_id: int
    kind: ObservationKind
    output_path: tuple[str, ...]
    expected_phase: str = "final"


@dataclass(frozen=True)
class NegativeWitness:
    kind: str
    target_node: int
    involved_nodes: tuple[int, ...]
    expected_phase: str


@dataclass(frozen=True)
class RelationSpec:
    pair_id: str
    member_index: int
    kind: RelationKind
    expected_before: str
    expected_after: str
    observation_paths: tuple[tuple[str, ...], ...]
    invariant_paths: tuple[tuple[str, ...], ...]
    expected_error_kind: str | None
    expected_declaration: str | None
    transformation: dict[str, Any]
    preconditions: tuple[str, ...]
    expected_path: tuple[str, ...] | None = None
    expected_reason: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "pair_id": self.pair_id,
            "member_index": self.member_index,
            "relation_kind": self.kind.value,
            "expected_relation": self.kind.value,
            "expected_before": self.expected_before,
            "expected_after": self.expected_after,
            "observation_paths": [list(p) for p in self.observation_paths],
            "invariant_paths": [list(p) for p in self.invariant_paths],
            "expected_error_kind": self.expected_error_kind,
            "expected_declaration": self.expected_declaration,
            **({"expected_path": list(self.expected_path)} if self.expected_path is not None else {}),
            **({"expected_reason": self.expected_reason} if self.expected_reason is not None else {}),
            "transformation": self.transformation,
            "preconditions": list(self.preconditions),
        }


@dataclass
class SemanticCase:
    group: str
    family: str
    files: tuple[FileIR, ...]
    nodes: dict[int, SemanticNode]
    scopes: dict[int, Any]
    bindings: dict[int, Any]
    observation_roots: tuple[ObservationRoot, ...]
    intended_mechanisms: tuple[str, ...]
    intent: GenerationIntent
    negative_witness: NegativeWitness | None
    relation: RelationSpec | None
    recipe: dict[str, Any]
    target_tier: str
    package_name: str | None = None

    def node(self, node_id: int) -> SemanticNode:
        return self.nodes[node_id]
