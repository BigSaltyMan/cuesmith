"""Static validation of semantic cases before admission/freezing."""
from __future__ import annotations

from typing import Any

from . import fingerprints as fp_mod
from .bindings import resolve_binding_id, validate_binding_identity
from .render import render_case, render_case_with_witness
from .program_validation import (
    collect_render_reachability,
    validate_declaration_ownership,
    validate_published_lexical_identity,
    validate_rendered_program,
)
from .type_analysis import build_type_environment, validate_expression_types
from .mechanism_witness import validate_case_combination
from .semantic_graph import (
    build_semantic_graph,
    compute_complexity,
    extract_mechanism_witnesses,
    extract_semantic_slice,
    validate_d04,
)
from .semantic_ir import (
    BindingKind,
    GenerationIntent,
    NegativeWitness,
    NodeKind,
    SemanticCase,
    SemanticNode,
)


def _validate_rendered_balance(src: str) -> list[str]:
    toks = fp_mod.tokenize_cue(src)
    if toks is None:
        return ["RENDER_TOKENIZATION_FAILED"]
    errors: list[str] = []
    stack: list[str] = []
    pairs = {")": "(", "]": "[", "}": "{"}
    for kind, lex in toks:
        if kind == "PUNCT" and lex == ";":
            errors.append("ILLEGAL_SEMICOLON_DECLARATION_SEPARATOR")
        if kind == "PUNCT" and lex in "([{":
            stack.append(lex)
        elif kind == "PUNCT" and lex in ")]}":
            if not stack or stack[-1] != pairs[lex]:
                errors.append(f"UNBALANCED_DELIMITER:{lex}")
                break
            stack.pop()
    if stack:
        errors.append("UNCLOSED_DELIMITER:" + "".join(stack))
    return errors


def validate_rendered_case(case: SemanticCase) -> tuple[list[str], dict[str, str]]:
    errors: list[str] = []
    try:
        witness = render_case_with_witness(case)
        rendered = witness.files
    except Exception as exc:
        return [f"RENDER_EXCEPTION:{type(exc).__name__}:{exc}"], {}
    if set(rendered) != {f.name for f in case.files}:
        errors.append("RENDER_FILE_SET_MISMATCH")
    errors.extend(validate_rendered_program(case, witness))
    for name, src in rendered.items():
        if not src.endswith("\n"):
            errors.append(f"FILE_MISSING_TRAILING_NEWLINE:{name}")
        errors.extend(f"{name}:{e}" for e in _validate_rendered_balance(src))
        # Conditionals must be declaration-position nodes, never rendered as a
        # bare value fragment like `v: if true { ... }`.
        if ": if " in src or ":if " in src:
            errors.append(f"CONDITION_IN_VALUE_POSITION:{name}")
    return errors, rendered


def _check_reverse_transform(case, witness):
    """Remove just the mutated constraint and compare with a fresh positive."""
    from dataclasses import replace
    from .canonical import semantic_core_fingerprint
    from .families import build_case

    plan = dict(case.recipe)
    if plan.pop("mutation", None) != witness.kind:
        return False
    original = build_case(plan)
    nodes = dict(case.nodes)
    def revise(n, children):
        nodes[n.node_id] = replace(n, children=tuple(children))

    if witness.kind == "STALE_DERIVED_VALUE":
        target = nodes[witness.target_node]
        if target.kind != NodeKind.FIELD or target.attributes["name"] not in ("cost", "total"):
            return False
        owner = next(n for n in nodes.values() if witness.target_node in n.children)
        revise(owner, [i for i in owner.children if i != witness.target_node])
    else:
        basis_id, template_id, comp_id = witness.involved_nodes
        basis, template, comp = nodes[basis_id], nodes[template_id], nodes[comp_id]
        if comp_id not in template.children or comp.kind != NodeKind.COMPREHENSION:
            return False
        if case.family in ("B01", "B02"):
            body = nodes[comp.children[-1]]
            if body.kind != NodeKind.BINARY or nodes[body.children[1]].attributes["value"] <= 0:
                return False
            revise(comp, [*comp.children[:-1], body.children[0]])
        else:
            fields = list(basis.children)
            if fields and nodes[fields[-1]].kind == NodeKind.LIST_TAIL:
                fields.pop()
            prefix = [i for i in template.children if nodes[i].kind == NodeKind.LITERAL]
            delta = next(nodes[i].attributes["value"] for i in nodes[comp.children[-1]].children
                         if nodes[i].kind == NodeKind.LITERAL)
            expected = nodes[prefix[-1]].attributes["value"] + delta
            if witness.kind == "MISSING_POSITION":
                new_id = max(nodes) + 1
                nodes[new_id] = replace(nodes[prefix[-1]], node_id=new_id,
                                        attributes={"literal_kind": "int", "value": expected})
                revise(basis, [*fields, new_id])
            else:
                last = nodes[fields[-1]]
                if last.attributes["value"] == expected:
                    return False
                nodes[last.node_id] = replace(last, attributes={**last.attributes, "value": expected})
    restored = replace(case, nodes=nodes, intent=GenerationIntent.SEMANTIC_POSITIVE,
                       negative_witness=None, recipe=plan)
    return (render_case(restored) == render_case(original)
            and semantic_core_fingerprint(restored) == semantic_core_fingerprint(original))


def validate_negative_witness(case: SemanticCase, relevant: set[int]) -> list[str]:
    errors: list[str] = []
    if case.intent is GenerationIntent.SEMANTIC_POSITIVE:
        if case.negative_witness is not None:
            errors.append("POSITIVE_CASE_HAS_NEGATIVE_WITNESS")
        return errors
    w = case.negative_witness
    if w is None:
        errors.append("NEGATIVE_CASE_MISSING_WITNESS")
        return errors
    if w.target_node not in case.nodes:
        errors.append("NEGATIVE_WITNESS_TARGET_MISSING")
        return errors
    for nid in w.involved_nodes:
        if nid not in case.nodes:
            errors.append(f"NEGATIVE_WITNESS_NODE_MISSING:{nid}")
    if w.kind in ("STALE_DERIVED_VALUE", "ELEMENT_CONSTRAINT_CONFLICT", "MISSING_POSITION"):
        if not set(w.involved_nodes) <= relevant or w.target_node not in relevant:
            errors.append("NEGATIVE_OUTSIDE_OBSERVATION")
        if not _check_reverse_transform(case, w):
            errors.append("NEGATIVE_NOT_REVERSIBLE")
    if w.kind == "UNREFERENCED_DECLARATION":
        target = case.nodes[w.target_node]
        if target.kind not in (NodeKind.LET_DECL, NodeKind.LET_CLAUSE):
            errors.append("UNREFERENCED_WITNESS_NOT_DECLARATION")
        b = next((b for b in case.bindings.values() if b.declaration_node == w.target_node), None)
        if b is None:
            errors.append("UNREFERENCED_WITNESS_BINDING_MISSING")
        else:
            refs = [
                n.node_id
                for n in case.nodes.values()
                if n.kind is NodeKind.IDENT and n.referenced_binding == b.binding_id
            ]
            if refs:
                errors.append("UNREFERENCED_WITNESS_ACTUALLY_REFERENCED")
    elif w.kind == "UNDEFINED_REFERENCE":
        target = case.nodes[w.target_node]
        if target.kind is not NodeKind.IDENT:
            errors.append("UNDEFINED_WITNESS_NOT_IDENT")
        name = str(target.attributes.get("name", ""))
        if target.attributes.get("builtin"):
            errors.append("UNDEFINED_WITNESS_BUILTIN")
        if resolve_binding_id(case.scopes, case.bindings, target.scope_id, name) is not None:
            errors.append("UNDEFINED_WITNESS_ACTUALLY_BOUND")
    elif w.kind == "TYPE_CONFLICT":
        involved = [case.nodes[i] for i in w.involved_nodes if i in case.nodes]
        names = {str(n.attributes.get("name")) for n in involved if n.kind is NodeKind.IDENT and n.attributes.get("builtin")}
        if not ({"int", "string"} <= names):
            errors.append("TYPE_CONFLICT_WITNESS_INCOMPLETE")
    elif w.kind == "VALUE_CONFLICT":
        involved = [case.nodes[i] for i in w.involved_nodes if i in case.nodes]
        if not any(n.kind is NodeKind.CONJUNCTION for n in involved) and case.nodes[w.target_node].kind is not NodeKind.CONJUNCTION:
            errors.append("VALUE_CONFLICT_WITNESS_NO_CONJUNCTION")
    elif w.kind == "CLOSEDNESS_CONFLICT":
        if not any(
            n.kind is NodeKind.CALL and n.attributes.get("fn") == "close"
            for n in case.nodes.values()
        ):
            errors.append("CLOSEDNESS_WITNESS_NO_CLOSE_CALL")
    elif w.kind in ("LIST_LENGTH_CONFLICT", "UNSUPPORTED_OUTPUT_POSITION"):
        involved = [case.nodes[i] for i in w.involved_nodes if i in case.nodes]
        if not any(n.kind in (NodeKind.LIST, NodeKind.COMPREHENSION, NodeKind.LIST_TAIL) for n in involved):
            errors.append("LIST_WITNESS_INCOMPLETE")
    elif w.kind == "INVALID_OPERAND":
        involved = [case.nodes[i] for i in w.involved_nodes if i in case.nodes]
        if not any(n.kind in (NodeKind.BINARY, NodeKind.UNARY) for n in involved):
            errors.append("INVALID_OPERAND_WITNESS_INCOMPLETE")
    if case.intent is GenerationIntent.STATIC_NEGATIVE and w.kind not in (
        "UNREFERENCED_DECLARATION",
        "UNDEFINED_REFERENCE",
        "TYPE_CONFLICT",
    ):
        # Static negatives may also be closedness/type conflicts; retain explicit witness.
        pass
    return errors


def validate_semantic_case(case: SemanticCase) -> dict[str, Any]:
    errors: list[str] = []
    render_errors, rendered = validate_rendered_case(case)
    errors.extend(render_errors)
    errors.extend(validate_declaration_ownership(case))
    reach = collect_render_reachability(case).reachable
    errors.extend(validate_published_lexical_identity(case, reach))
    errors.extend(validate_binding_identity(case))
    env = build_type_environment(case, reach)
    errors.extend(validate_expression_types(case, env))
    graph = build_semantic_graph(case)
    relevant = extract_semantic_slice(case, graph)
    witnesses = extract_mechanism_witnesses(case, graph, relevant)
    errors.extend(validate_negative_witness(case, relevant))
    if case.recipe.get("mutation") == "STALE_DERIVED_VALUE" and "4A_default_recompute" not in witnesses:
        errors.append("MISSING_OVERRIDE_DEPENDENCY")
    if case.recipe.get("mutation") in ("ELEMENT_CONSTRAINT_CONFLICT", "MISSING_POSITION") and "4B_list_self_ref" not in witnesses:
        errors.append("MISSING_COMPREHENSION_DEPENDENCY")
    complexity = compute_complexity(case, graph, relevant)
    if case.target_tier and complexity["tier"] != case.target_tier:
        errors.append(f"COMPLEXITY_MISMATCH:target={case.target_tier}:actual={complexity['tier']}")
    combination = validate_case_combination(case, graph)
    d04 = None
    if case.family == "D04":
        d04 = combination
        if not d04["connected"]:
            errors.append("D04_DISCONNECTED_SEMANTIC_DEPENDENCY")
    elif combination is not None and not combination.get("connected"):
        errors.append(f"D_COMBINATION_DISCONNECTED:{case.family}")
    if case.relation is not None and case.relation.pair_id == "":
        errors.append("RELATION_MISSING_PAIR_ID")
    return {
        "valid": not errors,
        "errors": errors,
        "rendered": rendered,
        "graph": graph,
        "relevant": relevant,
        "mechanism_witnesses": witnesses,
        "type_environment": env,
        "complexity": complexity,
        "d04": d04,
        "combination": combination,
    }
