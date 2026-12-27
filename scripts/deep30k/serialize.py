"""Serialize SemanticCase objects into manifest-compatible case dictionaries."""
from __future__ import annotations

from typing import Any

from . import canonical
from .generation_validation import validate_semantic_case
from .render import render_case
from .semantic_graph import (
    build_semantic_graph,
    compute_complexity,
    extract_mechanism_witnesses,
    extract_semantic_slice,
    validate_d04,
)
from .semantic_ir import GenerationIntent, NodeKind, SemanticCase


def _ast_depth(case: SemanticCase) -> int:
    def depth(nid: int) -> int:
        n = case.nodes.get(nid)
        if n is None:
            return 0
        if not n.children:
            return 1
        return 1 + max(depth(c) for c in n.children)

    return max((depth(f.root_node) for f in case.files), default=0)


def _scope_depth(case: SemanticCase) -> int:
    best = 0
    for sc in case.scopes.values():
        cur = sc
        d = 0
        seen = set()
        while cur is not None and cur.scope_id not in seen:
            seen.add(cur.scope_id)
            d += 1
            cur = case.scopes.get(cur.parent_scope) if cur.parent_scope is not None else None
        best = max(best, d)
    return best


def _max_comprehension_depth(case: SemanticCase) -> int:
    def visit(nid: int, cur: int) -> int:
        n = case.nodes.get(nid)
        if n is None:
            return cur
        nxt = cur + (1 if n.kind is NodeKind.COMPREHENSION else 0)
        best = nxt
        for c in n.children:
            best = max(best, visit(c, nxt))
        return best

    return max((visit(f.root_node, 0) for f in case.files), default=0)


def case_base_dict(case: SemanticCase) -> dict[str, Any]:
    validation = validate_semantic_case(case)
    files = validation["rendered"]
    graph = validation["graph"]
    relevant = validation["relevant"]
    witnesses = validation["mechanism_witnesses"]
    complexity = validation["complexity"]
    d04 = validation.get("d04")
    if d04 is None and case.family == "D04":
        d04 = validate_d04(case)
    mode = str(case.recipe.get("mode", "single"))
    inputs = list(case.recipe.get("inputs") or [])
    if not inputs:
        if mode == "single":
            inputs = [f.name for f in case.files if f.name.endswith(".cue") and not f.is_module_metadata] or [case.files[0].name]
        else:
            inputs = sorted(f.name for f in case.files if f.name.endswith(".cue") and not f.is_module_metadata)
    features = sorted(witnesses)
    intent_str = "positive" if case.intent is GenerationIntent.SEMANTIC_POSITIVE else "negative"
    facts = {
        "features": features,
        "mechanisms": sorted(witnesses.keys()),
        "mechanism_witness_counts": {k: len(v) for k, v in sorted(witnesses.items())},
        "ast_depth": _ast_depth(case),
        "dependency_depth": complexity["dependency_depth"],
        "scope_depth": _scope_depth(case),
        "projection_depth": sum(1 for n in case.nodes.values() if n.kind in (NodeKind.SELECTOR, NodeKind.INDEX, NodeKind.SLICE)),
        "comprehension_depth": _max_comprehension_depth(case),
        "choice_count": sum(1 for n in case.nodes.values() if n.kind in (NodeKind.DISJUNCTION, NodeKind.DEFAULT_ARM)),
        "declaration_count": sum(1 for n in case.nodes.values() if n.kind in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD, NodeKind.LET_DECL)),
        "list_position_count": sum(1 for n in case.nodes.values() if n.kind in (NodeKind.LIST, NodeKind.LIST_TAIL)),
        "file_count": len(case.files),
        "binding_count": len(case.bindings),
        "semantic_groups": sorted({name.split("_", 1)[0] for name in witnesses if name.startswith(("4A_", "4B_", "4C_"))}),
        "complexity_class": complexity["tier"],
        "connected_mechanism_count": complexity["connected_mechanism_count"],
        "interaction_depth": complexity["interaction_depth"],
        "recursive_scc_count": complexity["recursive_scc_count"],
        "d04_connected": bool(d04 and d04.get("connected")),
        "validation_errors": validation["errors"],
    }
    structural_ir = {
        "family": case.family,
        "connected": bool(d04["connected"]) if d04 else bool(relevant),
        "d04_connected": bool(d04["connected"]) if d04 else None,
        "intended_mechanisms": list(case.intended_mechanisms),
        "mechanisms": sorted(witnesses.keys()),
        "observation_roots": [
            {
                "node_id": r.node_id,
                "kind": r.kind.value,
                "output_path": list(r.output_path),
                "expected_phase": r.expected_phase,
            }
            for r in case.observation_roots
        ],
        "negative_witness": None
        if case.negative_witness is None
        else {
            "kind": case.negative_witness.kind,
            "target_node": case.negative_witness.target_node,
            "involved_nodes": list(case.negative_witness.involved_nodes),
            "expected_phase": case.negative_witness.expected_phase,
        },
        "complexity": complexity,
        "relevant_node_count": len(relevant),
        "graph_node_count": len(graph.nodes),
        "graph_edge_count": len(graph.edges),
        "graph_edges": [[e.source, e.target, e.kind.value] for e in graph.edges],
    }
    if case.family == "G04":
        structural_ir["activation"] = int(case.recipe.get("template", -1))
    if case.family == "G07":
        structural_ir["deleted_use"] = int(case.recipe.get("template", -1))
    core_fp = canonical.semantic_core_fingerprint(case)
    shape_fp = canonical.dependency_shape_fingerprint(case)
    out: dict[str, Any] = {
        "files": files,
        "inputs": inputs,
        "mode": mode,
        "features": features,
        "intent": intent_str,
        "generation_intent": case.intent.value,
        "coverage_facts": facts,
        "structural_ir": structural_ir,
        "semantic_recipe": case.recipe,
        "semantic_core_fingerprint": core_fp,
        "dependency_shape_fingerprint": shape_fp,
        "validation_errors": validation["errors"],
        "target_tier": case.target_tier,
        "actual_tier": complexity["tier"],
    }
    if case.negative_witness is not None:
        out["negative_witness"] = structural_ir["negative_witness"]
    if case.relation is not None:
        out["relation"] = case.relation.to_dict()
    return out
