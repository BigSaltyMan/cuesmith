"""Independent mechanism witness derivation from published program facts.

No generator mechanism/group label is read as evidence. Witnesses are derived
from the published declaration tree, rebuilt lexical bindings, type facts,
actual dependency edges and observation slices.
"""
from __future__ import annotations

from collections import defaultdict, deque
from dataclasses import dataclass, replace
from typing import Any

from .bindings import BindingKind
from .semantic_ir import NodeKind, SemanticCase
from .semantic_slice import extract_semantic_slice_demands
from .type_analysis import (
    TypeEnvironment,
    TypeKind,
    build_type_environment,
    resolve_iteration_source_identity,
)

GROUP_REQUIREMENTS = {
    "D01": ("4A", "4B"),
    "D02": ("4A", "4C"),
    "D03": ("4B", "4C"),
    "D04": ("4A", "4B", "4C"),
}


@dataclass(frozen=True)
class MechanismWitness:
    kind: str
    group: str | None
    subject_nodes: tuple[int, ...]
    supporting_edges: tuple[Any, ...]
    binding_ids: tuple[int, ...]
    observation_node: int | None
    evidence_kind: str


def _decl_binding(case: SemanticCase, node_id: int) -> int | None:
    for bid, b in case.bindings.items():
        if b.declaration_node == node_id and b.kind in (
            BindingKind.FIELD, BindingKind.DEFINITION, BindingKind.HIDDEN_FIELD,
        ):
            return bid
    return None


def _binding_decl(case: SemanticCase, bid: int | None) -> int | None:
    if bid is None:
        return None
    b = case.bindings.get(bid)
    return b.declaration_node if b is not None else None


def _independent_list_basis(case: SemanticCase, decl_node: int, env: TypeEnvironment, seen: set[int] | None = None) -> bool:
    if seen is None:
        seen = set()
    if decl_node in seen or decl_node not in case.nodes:
        return False
    seen = seen | {decl_node}
    n = case.nodes[decl_node]
    if not n.children:
        return False
    child = n.children[0]
    cn = case.nodes.get(child)
    if cn is None:
        return False
    if cn.kind is NodeKind.LIST:
        return all(case.nodes[c].kind != NodeKind.COMPREHENSION for c in cn.children)
    if cn.kind is NodeKind.IDENT and cn.referenced_binding is not None:
        target = _binding_decl(case, cn.referenced_binding)
        if target is not None:
            return _independent_list_basis(case, target, env, seen)
    if cn.kind in (NodeKind.CONJUNCTION, NodeKind.DISJUNCTION):
        return any(_independent_list_basis_node(case, c, env, seen) for c in cn.children)
    return False


def _independent_list_basis_node(case: SemanticCase, node_id: int, env: TypeEnvironment, seen: set[int]) -> bool:
    n = case.nodes.get(node_id)
    if n is None or node_id in seen:
        return False
    if n.kind is NodeKind.LIST:
        return all(case.nodes[c].kind != NodeKind.COMPREHENSION for c in n.children)
    if n.kind is NodeKind.IDENT and n.referenced_binding is not None:
        target = _binding_decl(case, n.referenced_binding)
        return target is not None and _independent_list_basis(case, target, env, seen | {node_id})
    return False


def derive_mechanism_witnesses(
    case: SemanticCase,
    graph: Any,
    relevant: set[int],
    env: TypeEnvironment | None = None,
    observation_node: int | None = None,
) -> list[MechanismWitness]:
    if env is None:
        env = build_type_environment(case, relevant)
    witnesses: list[MechanismWitness] = []
    sub = graph.induced(relevant)
    out_edges: dict[int, list[Any]] = defaultdict(list)
    for e in sub.edges:
        out_edges[e.source].append(e)

    def add(kind: str, group: str | None, nodes: list[int] | tuple[int, ...], edges: list[Any] | tuple[Any, ...] = (), bids: tuple[int, ...] = (), evidence: str = "published_ir"):
        uniq = tuple(sorted(set(int(x) for x in nodes)))
        witnesses.append(MechanismWitness(kind, group, uniq, tuple(edges), bids, observation_node, evidence))

    for nid in sorted(relevant):
        n = case.nodes.get(nid)
        if n is None:
            continue
        k = n.kind
        if k is NodeKind.DEFAULT_ARM:
            add("default_selection", None, [nid])
        elif k is NodeKind.DISJUNCTION:
            add("disjunction", None, [nid])
        elif k is NodeKind.CONJUNCTION:
            add("conjunction", None, [nid])
        elif k is NodeKind.EMBED:
            add("embedding", None, [nid])
        elif k is NodeKind.SELECTOR or k is NodeKind.INDEX or k is NodeKind.SLICE:
            add("projection", None, [nid])
        elif k is NodeKind.LIST:
            add("list", None, [nid])
        elif k is NodeKind.LIST_TAIL:
            add("open_tail", None, [nid])
        elif k is NodeKind.COMPREHENSION:
            add("list_comprehension", None, [nid])
        elif k is NodeKind.IF_CLAUSE:
            add("filter", None, [nid])
        elif k is NodeKind.LET_CLAUSE:
            add("clause_let", None, [nid])
        elif k is NodeKind.LET_DECL:
            add("let_binding", None, [nid])
        elif k is NodeKind.PATTERN_FIELD:
            add("pattern_alias", None, [nid])
        elif k is NodeKind.DYNAMIC_LABEL:
            add("dynamic_label", None, [nid])
        elif k is NodeKind.FIELD_ALIAS or k is NodeKind.EXPR_ALIAS:
            add("alias", None, [nid])
        elif k is NodeKind.CONDITIONAL:
            add("conditional", None, [nid])
        elif k is NodeKind.STRING_INTERPOLATION or k is NodeKind.BYTES_INTERPOLATION:
            add("interpolation", None, [nid])
        elif k is NodeKind.BINARY or k is NodeKind.UNARY:
            add("derived_expression", None, [nid])
        elif k is NodeKind.CALL:
            fn = str(n.attributes.get("fn", ""))
            add("closedness" if fn == "close" else "call", None, [nid])
        elif k in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD):
            if n.attributes.get("optional"):
                add("optional", None, [nid])
            if n.attributes.get("required"):
                add("required", None, [nid])
            if n.attributes.get("alias_name"):
                add("alias", None, [nid])
            if n.attributes.get("definition"):
                add("definition", None, [nid])
            if n.attributes.get("hidden"):
                add("hidden", None, [nid])
    from .semantic_graph import EdgeKind

    for e in sub.edges:
        if e.kind is EdgeKind.SCOPE_SHADOWING:
            add("scope_shadowing", None, [e.source, e.target], [e])
        elif e.kind is EdgeKind.STATIC_USAGE:
            add("static_usage", None, [e.source, e.target], [e])
        elif e.kind is EdgeKind.OPTIONAL_ACTIVATION:
            add("optional", None, [e.source, e.target], [e])
        elif e.kind is EdgeKind.REQUIRED_CONSTRAINT:
            add("required", None, [e.source, e.target], [e])

    # 4A witness: default-bearing field + real derived dependency.
    parent_of = {}
    for pid, pnode in case.nodes.items():
        for cid in pnode.children:
            parent_of[cid] = pid

    def is_ancestor(ancestor: int, descendant: int) -> bool:
        cur = descendant
        while cur in parent_of:
            cur = parent_of[cur]
            if cur == ancestor:
                return True
        return False

    for nid in sorted(relevant):
        n = case.nodes.get(nid)
        if n is None or n.kind not in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD):
            continue
        if not n.children:
            continue
        has_default = False
        stack = [n.children[0]]
        seen_nodes = set()
        while stack:
            x = stack.pop()
            if x in seen_nodes:
                continue
            seen_nodes.add(x)
            xn = case.nodes.get(x)
            if xn is None:
                continue
            if xn.kind is NodeKind.DEFAULT_ARM:
                has_default = True
                break
            if xn.kind in (NodeKind.DISJUNCTION, NodeKind.CONJUNCTION):
                stack.extend(xn.children)
        if not has_default:
            continue
        bid = _decl_binding(case, nid)
        if bid is None:
            continue
        dependent = []
        for other_id in sorted(relevant):
            on = case.nodes.get(other_id)
            if on is None or on.kind not in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD):
                continue
            if other_id == nid or is_ancestor(other_id, nid):
                continue
            stack2 = list(on.children)
            seen2 = set()
            found = False
            while stack2:
                cur = stack2.pop()
                if cur in seen2:
                    continue
                seen2.add(cur)
                cn = case.nodes.get(cur)
                if cn is None:
                    continue
                if cn.kind is NodeKind.IDENT and cn.referenced_binding == bid:
                    found = True
                    break
                stack2.extend(cn.children)
            if found:
                dependent.append(other_id)
        overrides = [e.source for e in sub.edges if e.target == nid
                     and e.kind == EdgeKind.FIELD_CONTRIBUTION and nid not in case.nodes[e.source].children
                     and not case.nodes[e.source].attributes.get("optional")]
        if dependent and overrides:
            add("4A_default_recompute", "4A", [nid, *overrides, *dependent], (), (bid,), "default_override_derived_path")

    # 4B witness: direct binding identity + independent list basis.
    for nid in sorted(relevant):
        n = case.nodes.get(nid)
        if n is None or n.kind is not NodeKind.FOR_CLAUSE or not n.children:
            continue
        ident_info = resolve_iteration_source_identity(case, n.children[0], env)
        if ident_info.get("kind") != "DIRECT_BINDING":
            continue
        bid = ident_info.get("binding_id")
        decl = _binding_decl(case, bid)
        if decl is None:
            continue
        src_t = env.iteration_source_fact(nid)
        if src_t.kind is not TypeKind.LIST and src_t.kind is not TypeKind.UNKNOWN:
            continue
        source = case.nodes[decl]
        self_read = any(
            node in relevant and is_ancestor(node, nid)
            and candidate.kind == NodeKind.FIELD
            and candidate.scope_id == source.scope_id
            and candidate.attributes.get("name") == source.attributes.get("name")
            for node, candidate in case.nodes.items()
        )
        if self_read and src_t.kind == TypeKind.LIST and _independent_list_basis(case, decl, env):
            add("4B_list_self_ref", "4B", [nid, decl], (), (bid,) if bid is not None else (), "direct_binding_identity_with_independent_list_basis")
        else:
            add("4B_other_list_iteration", None, [nid, decl], (), (bid,) if bid is not None else (), "direct_binding_without_list_basis")

    # 4C witness: actual published lexical reference in slice.
    for nid in sorted(relevant):
        n = case.nodes.get(nid)
        if n is None or n.kind not in (NodeKind.LET_DECL, NodeKind.LET_CLAUSE):
            continue
        bids = [b.binding_id for b in case.bindings.values() if b.declaration_node == nid]
        refs = []
        for rid in relevant:
            rn = case.nodes.get(rid)
            if rn is not None and rn.kind is NodeKind.IDENT and rn.referenced_binding in bids:
                refs.append(rid)
        if refs:
            add("4C_lexical_dependency", "4C", [nid, *refs], (), tuple(bids), "published_lexical_reference")
        elif case.negative_witness is not None and case.negative_witness.target_node == nid:
            add("4C_static_unused_witness", "4C", [nid], (), tuple(bids), "explicit_static_witness")

    for nid in sorted(relevant):
        n = case.nodes.get(nid)
        if n is not None and n.kind is NodeKind.CONDITIONAL and n.children:
            cond = case.nodes.get(n.children[0])
            if cond is not None and cond.kind is NodeKind.LITERAL and cond.attributes.get("literal_kind") == "bool" and cond.attributes.get("value") is False:
                if any(case.nodes[j].kind == NodeKind.IDENT and case.nodes[j].referenced_binding is not None and is_ancestor(nid, j) for j in relevant):
                    add("4C_static_reference", "4C", [nid, *n.children[1:]], (), (), "unexecuted_conditional_reference")

    return witnesses


def witness_groups(witnesses: list[MechanismWitness]) -> dict[str, set[int]]:
    groups: dict[str, set[int]] = {"4A": set(), "4B": set(), "4C": set()}
    for w in witnesses:
        if w.group in groups:
            groups[w.group].update(w.subject_nodes)
    return groups


def validate_combination_with_slice(
    case: SemanticCase,
    required_modules: tuple[str, ...],
    graph: Any,
    relevant: set[int],
    env: TypeEnvironment | None = None,
    observation_node: int | None = None,
) -> dict[str, Any]:
    if env is None:
        env = build_type_environment(case, relevant)
    witnesses = derive_mechanism_witnesses(case, graph, relevant, env, observation_node)
    groups = witness_groups(witnesses)
    present = all(bool(groups.get(g)) for g in required_modules)
    sub = graph.induced(relevant)
    allowed_edges = {
        "FIELD_CONTRIBUTION", "VALUE_READ", "LEXICAL_REFERENCE",
        "CONJUNCTION", "EMBEDDING", "DEFAULT_SELECTION", "DISJUNCTION_ARM",
        "OPTIONAL_ACTIVATION", "REQUIRED_CONSTRAINT", "LIST_BASIS",
        "LIST_ITERATION", "LIST_POSITION", "LIST_TAIL", "FILTER_CONDITION",
        "DYNAMIC_KEY", "PROJECTION", "DERIVED_VALUE", "STATIC_USAGE",
        "SCOPE_SHADOWING", "PACKAGE_REFERENCE", "IMPORT_REFERENCE",
    }
    adj: dict[int, set[int]] = defaultdict(set)
    for e in sub.edges:
        if e.kind.value not in allowed_edges:
            continue
        sn = case.nodes.get(e.source)
        tn = case.nodes.get(e.target)
        if sn is None or tn is None:
            continue
        if sn.kind is NodeKind.FILE or tn.kind is NodeKind.FILE:
            continue
        if sn.kind in (NodeKind.STRUCT, NodeKind.CONDITIONAL):
            continue
        adj[e.source].add(e.target)
        adj[e.target].add(e.source)
    # Follow xs[i].field into the actual element constraint. Membership of a
    # common struct (including a named definition) is not a dependency.
    for nid in relevant:
        n = case.nodes[nid]
        if n.kind != NodeKind.SELECTOR:
            continue
        pending = [n.children[0]]
        traced = set()
        while pending:
            i = pending.pop()
            if i in traced or i not in relevant:
                continue
            traced.add(i)
            node = case.nodes[i]
            if node.kind == NodeKind.STRUCT:
                for field in node.children:
                    if field in relevant and case.nodes[field].attributes.get("name") == n.attributes["field"]:
                        adj[nid].add(field)
                        adj[field].add(nid)
            elif node.kind == NodeKind.IDENT:
                decl = _binding_decl(case, node.referenced_binding)
                if decl is not None:
                    pending.append(decl)
            elif node.kind == NodeKind.INDEX:
                pending.append(node.children[0])
            elif node.kind in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.LIST,
                               NodeKind.CONJUNCTION, NodeKind.LET_DECL, NodeKind.EXPR_ALIAS):
                pending.extend(node.children)
    joint = False
    component: list[int] = []
    if present:
        for start in sorted(groups[required_modules[0]]):
            if start not in relevant:
                continue
            seen: set[int] = {start}
            q = deque([start])
            while q:
                cur = q.popleft()
                for nxt in adj.get(cur, ()):
                    if nxt not in seen:
                        seen.add(nxt)
                        q.append(nxt)
            if all(any(n in seen for n in groups[g]) for g in required_modules):
                joint = True
                component = sorted(n for n in seen if n in relevant)
                break
    return {
        "present": present,
        "connected": bool(present and joint),
        "groups": {g: sorted(v) for g, v in groups.items()},
        "joint_component": component,
        "witnesses": [
            {
                "kind": w.kind, "group": w.group, "subject_nodes": list(w.subject_nodes),
                "binding_ids": list(w.binding_ids), "evidence_kind": w.evidence_kind,
            }
            for w in witnesses
        ],
    }


def extract_semantic_slice_demands_single(case: SemanticCase, observation: Any) -> set[int]:
    single = replace(case, observation_roots=(observation,))
    return extract_semantic_slice_demands(single).relevant


def validate_case_combination(case: SemanticCase, graph: Any) -> dict[str, Any] | None:
    required = GROUP_REQUIREMENTS.get(case.family)
    if required is None:
        return None
    any_present = False
    last: dict[str, Any] | None = None
    for obs in case.observation_roots:
        if obs.node_id not in case.nodes:
            continue
        relevant = extract_semantic_slice_demands_single(case, obs)
        env = build_type_environment(case, relevant)
        res = validate_combination_with_slice(case, required, graph, relevant, env, obs.node_id)
        any_present = any_present or res["present"]
        last = res
        if res["connected"]:
            return res
    if last is None:
        return {"present": False, "connected": False, "groups": {}, "joint_component": [], "witnesses": []}
    last["present"] = any_present
    return last
