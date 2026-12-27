"""Round 2 generator facade: graph-first recipes, semantic cases and dict serialization."""
from __future__ import annotations

import random
from typing import Any

from . import families, mutations
from .serialize import case_base_dict
from .semantic_ir import SemanticCase


def generate_base_case(
    *,
    group: str,
    family: str,
    slot: int,
    attempt: int,
    tier: str,
    rng: Any,
    pair_slot: int | None = None,
) -> dict[str, Any]:
    recipe = families.propose_recipe(group, family, rng, tier, slot, attempt, pair_slot=pair_slot)
    case = families.build_case(recipe)
    return case_base_dict(case)


def propose_recipe(
    group: str,
    family: str,
    rng: Any,
    target_tier: str,
    slot: int,
    attempt: int,
    *,
    pair_slot: int | None = None,
) -> dict[str, Any]:
    return families.propose_recipe(
        group, family, rng, target_tier, slot, attempt, pair_slot=pair_slot
    )


def rebuild_case_from_recipe(recipe: dict[str, Any]) -> SemanticCase:
    return families.build_case(recipe)


def generate_pair_bases(
    *,
    family: str,
    pair_slot: int,
    attempt: int,
    tier: str,
    rng: Any,
):
    return mutations.generate_pair(family, pair_slot, attempt, rng, tier)


def propose_pair_recipe(family: str, pair_slot: int, attempt: int, tier: str, rng: Any) -> dict[str, Any]:
    return mutations.propose_pair_recipe(family, pair_slot, attempt, rng, tier)


def build_pair_cases(recipe: dict[str, Any]):
    return mutations.build_pair(recipe)


def semantic_case_to_dict(case: SemanticCase) -> dict[str, Any]:
    return case_base_dict(case)
