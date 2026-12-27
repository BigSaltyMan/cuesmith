from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

CAMPAIGN_NAME = "deep30k"
CAMPAIGN_VERSION = "deep30k-v1"
GENERATOR_VERSION = "deep30k-gen-v3"
MASTER_SEED = 2026122601
PREFLIGHT_SEED = 2026122699
TOTAL = 30000
PREFLIGHT_MAX = 300

GROUP_QUOTAS = {
    "A": 6000,
    "B": 6000,
    "C": 4000,
    "D": 4000,
    "E": 3000,
    "F": 3000,
    "G": 4000,
}

FAMILY_QUOTAS: dict[str, dict[str, int]] = {
    "A": {
        "A01": 700,
        "A02": 600,
        "A03": 600,
        "A04": 600,
        "A05": 700,
        "A06": 500,
        "A07": 600,
        "A08": 600,
        "A09": 600,
        "A10": 500,
    },
    "B": {
        "B01": 700,
        "B02": 600,
        "B03": 650,
        "B04": 650,
        "B05": 600,
        "B06": 600,
        "B07": 600,
        "B08": 600,
        "B09": 500,
        "B10": 500,
    },
    "C": {
        "C01": 500,
        "C02": 450,
        "C03": 550,
        "C04": 400,
        "C05": 350,
        "C06": 500,
        "C07": 500,
        "C08": 400,
        "C09": 350,
    },
    "D": {"D01": 900, "D02": 800, "D03": 800, "D04": 1500},
    "E": {"E01": 600, "E02": 500, "E03": 500, "E04": 450, "E05": 450, "E06": 500},
    "F": {"F01": 500, "F02": 500, "F03": 400, "F04": 500, "F05": 600, "F06": 500},
    "G": {"G01": 600, "G02": 500, "G03": 500, "G04": 600, "G05": 600, "G06": 600, "G07": 600},
}

G_PAIR_FAMILY_QUOTAS = {
    fam: quota // 2 for fam, quota in FAMILY_QUOTAS["G"].items()
}

RELATION_KINDS = {
    "G01": "EQUIVALENT_JSON",
    "G02": "EQUIVALENT_JSON",
    "G03": "EQUIVALENT_JSON",
    "G04": "ACCEPT_TO_REJECT",
    "G05": "ACCEPT_TO_REJECT|EXPECTED_FIELD_CHANGE",
    "G06": "ACCEPT_TO_REJECT",
    "G07": "ACCEPT_TO_REJECT|STATIC_REFERENCE_PRESERVED",
}

COMPLEXITY_TIERS = ("basic", "two", "three_plus", "deep")
COMPLEXITY_QUOTAS = {
    "basic": 4500,
    "two": 7500,
    "three_plus": 12000,
    "deep": 6000,
}

# Exact tier allocation per group; D constraints handled by family-specific rules.
GROUP_TIER_INPUT_QUOTAS = {
    "A": {"basic": 1000, "two": 1600, "three_plus": 2700, "deep": 700},
    "B": {"basic": 1000, "two": 1600, "three_plus": 2700, "deep": 700},
    "C": {"basic": 700, "two": 1100, "three_plus": 1700, "deep": 500},
    "E": {"basic": 500, "two": 800, "three_plus": 1300, "deep": 400},
    "F": {"basic": 500, "two": 800, "three_plus": 1300, "deep": 400},
    "G": {"basic": 800, "two": 1100, "three_plus": 1800, "deep": 300},
    "D": {"basic": 0, "two": 500, "three_plus": 500, "deep": 3000},
}


@dataclass(frozen=True)
class CoverageFacts:
    features: tuple[str, ...]
    ast_depth: int
    dependency_depth: int
    scope_depth: int
    projection_depth: int
    comprehension_depth: int
    choice_count: int
    declaration_count: int
    list_position_count: int
    file_count: int

    def to_dict(self) -> dict[str, Any]:
        return {
            "features": list(self.features),
            "ast_depth": self.ast_depth,
            "dependency_depth": self.dependency_depth,
            "scope_depth": self.scope_depth,
            "projection_depth": self.projection_depth,
            "comprehension_depth": self.comprehension_depth,
            "choice_count": self.choice_count,
            "declaration_count": self.declaration_count,
            "list_position_count": self.list_position_count,
            "file_count": self.file_count,
        }


@dataclass(frozen=True)
class Relation:
    pair_id: str
    relation_kind: str
    member_index: int
    expected_relation: str
    preconditions: tuple[str, ...]


@dataclass
class GenNode:
    kind: str
    feature_tags: frozenset[str] = frozenset()
    children: list["GenNode"] = field(default_factory=list)
    consumes: tuple[str, ...] = ()
    produces: tuple[str, ...] = ()
    attrs: dict[str, Any] = field(default_factory=dict)

    def to_ir(self) -> dict[str, Any]:
        return {
            "kind": self.kind,
            "features": sorted(self.feature_tags),
            "children": [c.to_ir() for c in self.children],
            "consumes": list(self.consumes),
            "produces": list(self.produces),
            "attrs": self.attrs,
        }


@dataclass(frozen=True)
class ComplexitySpec:
    tier: str
    aux_kinds: tuple[str, ...]
    deep_depth: int = 0


@dataclass(frozen=True)
class FamilySpec:
    group: str
    family: str
    quota: int
    pair_quota: int | None = None
