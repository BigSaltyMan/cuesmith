"""Family dispatch for Round 2 graph-first generators."""
from __future__ import annotations

from typing import Any

from . import family_a, family_b, family_c, family_d, family_e, family_f, mutations
from .semantic_ir import SemanticCase

GROUP_MODULES = {
    "A": family_a,
    "B": family_b,
    "C": family_c,
    "D": family_d,
    "E": family_e,
    "F": family_f,
}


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
    if group == "G":
        return mutations.propose_pair_recipe(
            family, int(pair_slot if pair_slot is not None else (slot + 1) // 2), attempt, rng, target_tier
        )
    recipe = GROUP_MODULES[group].propose_recipe(family, rng, target_tier, slot, attempt)
    recipe.setdefault("family", family)
    recipe["slot"] = slot
    recipe["attempt"] = attempt
    if family in ("D01", "D02", "D04") and rng.random() < 0.80:
        recipe["mutation"] = "STALE_DERIVED_VALUE"
    return recipe


def build_case(recipe: dict[str, Any]) -> SemanticCase:
    family = recipe["family"]
    group = family[0]
    if group == "G":
        return mutations.BUILDERS[family](recipe, int(recipe.get("member_index", 0)))
    return GROUP_MODULES[group].BUILDERS[family](recipe)
