"""Derived semantic dependency graph, slices and actual complexity.

Important: the graph is derived from the final SemanticCase IR. Generator
metadata such as intended_mechanisms/features/target tier is only checked
afterwards and never used to create edges.
"""
from __future__ import annotations

from collections import defaultdict, deque
from dataclasses import dataclass
from typing import Any

from .bindings import GenBinding, GenScope, resolve_binding_id, scope_chain
from .semantic_ir import (
    BindingKind,
    EdgeKind,
    NodeKind,
    SemanticCase,
    SemanticNode,
)

NODE_MECHANISM_MAP = {
    NodeKind.DEFAULT_ARM: "default_selection",
    NodeKind.DISJUNCTION: "disjunction",
    NodeKind.CONJUNCTION: "conjunction",
    NodeKind.EMBED: "embedding",
    NodeKind.SELECTOR: "projection",
    NodeKind.INDEX: "index_projection",
    NodeKind.SLICE: "slice_projection",
    NodeKind.LIST: "list",
    NodeKind.LIST_TAIL: "open_tail",
    NodeKind.COMPREHENSION: "list_comprehension",
    NodeKind.FOR_CLAUSE: "iteration",
    NodeKind.IF_CLAUSE: "filter_condition",
    NodeKind.LET_CLAUSE: "clause_let",
    NodeKind.LET_DECL: "let_binding",
    NodeKind.PATTERN_FIELD: "pattern_alias",
    NodeKind.STRING_INTERPOLATION: "string_interpolation",
    NodeKind.BYTES_INTERPOLATION: "bytes_interpolation",
    NodeKind.BINARY: "binary_expression",
    NodeKind.UNARY: "unary_expression",
    NodeKind.DYNAMIC_LABEL: "dynamic_label",
    NodeKind.CONDITIONAL: "conditional_declaration",
    NodeKind.FIELD_ALIAS: "field_alias",
    NodeKind.EXPR_ALIAS: "expr_alias",
}

EDGE_MECHANISM_MAP = {
    EdgeKind.CONJUNCTION: "conjunction",
    EdgeKind.EMBEDDING: "embedding",
    EdgeKind.DEFAULT_SELECTION: "default_selection",
    EdgeKind.DISJUNCTION_ARM: "disjunction",
    EdgeKind.OPTIONAL_ACTIVATION: "optional_activation",
    EdgeKind.REQUIRED_CONSTRAINT: "required_constraint",
    EdgeKind.LIST_ITERATION: "list_iteration",
    EdgeKind.LIST_TAIL: "open_tail",
    EdgeKind.FILTER_CONDITION: "filter_condition",
    EdgeKind.DYNAMIC_KEY: "dynamic_key",
    EdgeKind.PROJECTION: "projection",
    EdgeKind.SCOPE_SHADOWING: "scope_shadowing",
    EdgeKind.STATIC_USAGE: "static_usage",
    EdgeKind.IMPORT_REFERENCE: "module_import",
    EdgeKind.PACKAGE_REFERENCE: "package_reference",
    EdgeKind.LEXICAL_REFERENCE: "lexical_reference",
}

SEMANTIC_EDGE_KINDS = {
    EdgeKind.VALUE_READ,
    EdgeKind.LEXICAL_REFERENCE,
    EdgeKind.CONJUNCTION,
    EdgeKind.EMBEDDING,
    EdgeKind.DEFAULT_SELECTION,
    EdgeKind.DISJUNCTION_ARM,
    EdgeKind.OPTIONAL_ACTIVATION,
    EdgeKind.REQUIRED_CONSTRAINT,
    EdgeKind.LIST_BASIS,
    EdgeKind.LIST_ITERATION,
    EdgeKind.LIST_POSITION,
    EdgeKind.LIST_TAIL,
    EdgeKind.FILTER_CONDITION,
    EdgeKind.DYNAMIC_KEY,
    EdgeKind.PROJECTION,
    EdgeKind.DERIVED_VALUE,
    EdgeKind.STATIC_USAGE,
    EdgeKind.SCOPE_SHADOWING,
    EdgeKind.PACKAGE_REFERENCE,
    EdgeKind.IMPORT_REFERENCE,
}


@dataclass(frozen=True)
class SemanticEdge:
    source: int
    target: int
    kind: EdgeKind
    witness_nodes: tuple[int, ...] = ()


class DependencyGraph:
    def __init__(self) -> None:
        self.nodes: set[int] = set()
        self.edges: list[SemanticEdge] = []
        self.out: dict[int, list[SemanticEdge]] = defaultdict(list)
        self._seen: set[tuple[int, int, EdgeKind]] = set()

    def add_node(self, node_id: int) -> None:
        self.nodes.add(node_id)

    def add_edge(
        self,
        source: int,
        target: int,
        kind: EdgeKind,
        witness_nodes: tuple[int, ...] | None = None,
    ) -> None:
        if source == target:
            return
        key = (source, target, kind)
        if key in self._seen:
            return
        self._seen.add(key)
        edge = SemanticEdge(source, target, kind, tuple(witness_nodes or (source, target)))
        self.edges.append(edge)
        self.out[source].append(edge)

    def induced(self, subset: set[int]) -> "DependencyGraph":
        g = DependencyGraph()
        for n in subset:
            g.add_node(n)
        for e in self.edges:
            if e.source in subset and e.target in subset:
                g.add_edge(e.source, e.target, e.kind, e.witness_nodes)
        return g


def _edge_kind_for(parent: SemanticNode, child: SemanticNode) -> EdgeKind:
    pk = parent.kind
    ck = child.kind
    if pk is NodeKind.STRUCT:
        return EdgeKind.FIELD_CONTRIBUTION
    if pk in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD, NodeKind.FIELD_ALIAS, NodeKind.PATTERN_FIELD):
        if ck in (NodeKind.BINARY, NodeKind.UNARY, NodeKind.SELECTOR, NodeKind.INDEX):
            return EdgeKind.DERIVED_VALUE
        return EdgeKind.FIELD_CONTRIBUTION
    if pk is NodeKind.LET_DECL:
        return EdgeKind.VALUE_READ
    if pk is NodeKind.LET_CLAUSE:
        return EdgeKind.VALUE_READ
    if pk is NodeKind.CONJUNCTION:
        return EdgeKind.CONJUNCTION
    if pk is NodeKind.DISJUNCTION:
        return EdgeKind.DISJUNCTION_ARM
    if pk is NodeKind.DEFAULT_ARM:
        return EdgeKind.DEFAULT_SELECTION
    if pk is NodeKind.EMBED:
        return EdgeKind.EMBEDDING
    if pk is NodeKind.SELECTOR:
        return EdgeKind.PROJECTION
    if pk is NodeKind.INDEX:
        return EdgeKind.PROJECTION if child is parent.children[0] else EdgeKind.VALUE_READ
    if pk is NodeKind.SLICE:
        return EdgeKind.PROJECTION if child is parent.children[0] else EdgeKind.VALUE_READ
    if pk is NodeKind.LIST:
        if ck is NodeKind.LIST_TAIL:
            return EdgeKind.LIST_TAIL
        if ck is NodeKind.COMPREHENSION:
            return EdgeKind.LIST_ITERATION
        return EdgeKind.LIST_POSITION
    if pk is NodeKind.LIST_TAIL:
        return EdgeKind.LIST_TAIL
    if pk is NodeKind.COMPREHENSION:
        if ck is NodeKind.FOR_CLAUSE:
            return EdgeKind.LIST_ITERATION
        if ck is NodeKind.IF_CLAUSE:
            return EdgeKind.FILTER_CONDITION
        if ck is NodeKind.LET_CLAUSE:
            return EdgeKind.VALUE_READ
        return EdgeKind.LIST_POSITION
    if pk is NodeKind.FOR_CLAUSE:
        return EdgeKind.LIST_BASIS
    if pk is NodeKind.IF_CLAUSE:
        return EdgeKind.FILTER_CONDITION
    if pk is NodeKind.LET_CLAUSE:
        return EdgeKind.VALUE_READ
    if pk is NodeKind.STRING_INTERPOLATION or pk is NodeKind.BYTES_INTERPOLATION:
        return EdgeKind.VALUE_READ
    if pk is NodeKind.DYNAMIC_LABEL:
        return EdgeKind.DYNAMIC_KEY
    if pk is NodeKind.CONDITIONAL:
        if child.node_id == parent.children[0]:
            return EdgeKind.FILTER_CONDITION
        return EdgeKind.FIELD_CONTRIBUTION
    if pk is NodeKind.EXPR_ALIAS:
        return EdgeKind.FIELD_CONTRIBUTION
    if pk is NodeKind.CALL:
        if parent.attributes.get("fn") == "close":
            return EdgeKind.REQUIRED_CONSTRAINT
        return EdgeKind.VALUE_READ
    if pk is NodeKind.BINARY or pk is NodeKind.UNARY:
        return EdgeKind.DERIVED_VALUE
    if pk is NodeKind.FILE:
        return EdgeKind.FIELD_CONTRIBUTION
    return EdgeKind.VALUE_READ


def _definition_struct_scope(case: SemanticCase, binding: GenBinding) -> int | None:
    decl = case.nodes.get(binding.declaration_node)
    if decl is None or not decl.children:
        return None
    val = case.nodes.get(decl.children[0])
    if val is not None and val.kind is NodeKind.STRUCT:
        return val.scope_id
    return None


def _definition_field_nodes(case: SemanticCase, struct_scope_id: int) -> dict[str, int]:
    out: dict[str, int] = {}
    sc = case.scopes.get(struct_scope_id)
    if sc is None:
        return out
    for name, ids in sc.bindings.items():
        if not ids:
            continue
        b = case.bindings[ids[-1]]
        node = case.nodes.get(b.declaration_node)
        if node is not None and node.kind in (
            NodeKind.FIELD,
            NodeKind.DEFINITION,
            NodeKind.HIDDEN_FIELD,
            NodeKind.FIELD_ALIAS,
        ):
            out[name] = node.node_id
    # A literal true conditional publishes its declarations into this value.
    for node in case.nodes.values():
        if node.scope_id != struct_scope_id or node.kind != NodeKind.CONDITIONAL:
            continue
        condition = case.nodes[node.children[0]]
        if condition.kind == NodeKind.LITERAL and condition.attributes.get("value") is True:
            for child in node.children[1:]:
                field = case.nodes[child]
                if field.kind == NodeKind.FIELD:
                    out.setdefault(field.attributes["name"], child)
    return out


def build_semantic_graph(case: SemanticCase) -> DependencyGraph:
    g = DependencyGraph()
    for nid in case.nodes:
        g.add_node(nid)
    for nid, node in sorted(case.nodes.items()):
        for child in node.children:
            if child in case.nodes:
                g.add_edge(nid, child, _edge_kind_for(node, case.nodes[child]))
        if node.kind is NodeKind.IDENT and node.referenced_binding is not None:
            b = case.bindings.get(node.referenced_binding)
            if b is not None:
                decl = case.nodes.get(b.declaration_node)
                if decl is not None:
                    kind = EdgeKind.LEXICAL_REFERENCE
                    if b.kind is BindingKind.IMPORT:
                        kind = EdgeKind.IMPORT_REFERENCE
                    elif b.private:
                        kind = EdgeKind.PACKAGE_REFERENCE if b.kind is not BindingKind.DECL_LET else EdgeKind.LEXICAL_REFERENCE
                    g.add_edge(nid, decl.node_id, kind, (nid, decl.node_id))
                    if decl.kind is NodeKind.LET_DECL or b.kind in (
                        BindingKind.DECL_LET,
                        BindingKind.CLAUSE_LET,
                    ):
                        g.add_edge(nid, decl.node_id, EdgeKind.STATIC_USAGE, (nid, decl.node_id))
                    if decl.attributes.get("optional"):
                        g.add_edge(nid, decl.node_id, EdgeKind.OPTIONAL_ACTIVATION, (nid, decl.node_id))
                    if decl.attributes.get("required"):
                        g.add_edge(nid, decl.node_id, EdgeKind.REQUIRED_CONSTRAINT, (nid, decl.node_id))
        if node.attributes.get("dynamic_expr") is not None:
            exprid = int(node.attributes["dynamic_expr"])
            if exprid in case.nodes:
                g.add_edge(nid, exprid, EdgeKind.DYNAMIC_KEY, (nid, exprid))
        if node.kind is NodeKind.CONJUNCTION:
            def_parts: list[tuple[GenBinding, dict[str, int]]] = []
            for cid in node.children:
                cn = case.nodes.get(cid)
                if cn is not None and cn.kind is NodeKind.IDENT and cn.referenced_binding is not None:
                    b = case.bindings.get(cn.referenced_binding)
                    if b is not None and b.kind is BindingKind.DEFINITION:
                        scope_id = _definition_struct_scope(case, b)
                        if scope_id is not None:
                            def_parts.append((b, _definition_field_nodes(case, scope_id)))
            if def_parts:
                for cid in node.children:
                    cn = case.nodes.get(cid)
                    if cn is None:
                        continue
                    candidate_structs: list[SemanticNode] = []
                    if cn.kind is NodeKind.STRUCT:
                        candidate_structs.append(cn)
                    elif cn.kind is NodeKind.LIST:
                        for elid in cn.children:
                            el = case.nodes.get(elid)
                            if el is not None and el.kind is NodeKind.STRUCT:
                                candidate_structs.append(el)
                            elif el is not None and el.kind is NodeKind.CONJUNCTION:
                                for subid in el.children:
                                    sub = case.nodes.get(subid)
                                    if sub is not None and sub.kind is NodeKind.STRUCT:
                                        candidate_structs.append(sub)
                    for st in candidate_structs:
                        for name, fnode_id in _definition_field_nodes(case, st.scope_id).items():
                            for _b, def_fields in def_parts:
                                target = def_fields.get(name)
                                if target is not None and target != fnode_id:
                                    g.add_edge(fnode_id, target, EdgeKind.FIELD_CONTRIBUTION, (fnode_id, target))
        # CONDITIONAL: condition + declarations already added as parent-child.
    # Scope shadowing edges from actual scopes/bindings.
    for bid, b in sorted(case.bindings.items()):
        sc = case.scopes.get(b.owner_scope)
        if sc is None or sc.parent_scope is None:
            continue
        outer_bid = resolve_binding_id(case.scopes, case.bindings, sc.parent_scope, b.name)
        if outer_bid is not None and outer_bid != bid:
            outer = case.bindings[outer_bid]
            g.add_edge(b.declaration_node, outer.declaration_node, EdgeKind.SCOPE_SHADOWING, (b.declaration_node, outer.declaration_node))
    return g


def backward_reachable(graph: DependencyGraph, roots: set[int]) -> set[int]:
    seen: set[int] = set()
    q: deque[int] = deque()
    for r in roots:
        if r in graph.nodes and r not in seen:
            seen.add(r)
            q.append(r)
    while q:
        cur = q.popleft()
        for e in graph.out.get(cur, []):
            if e.target in graph.nodes and e.target not in seen:
                seen.add(e.target)
                q.append(e.target)
    return seen


def extract_semantic_slice(case: SemanticCase, graph: DependencyGraph) -> set[int]:
    from .semantic_slice import extract_semantic_slice_demands

    return extract_semantic_slice_demands(case).relevant


def extract_mechanism_witnesses(
    case: SemanticCase,
    graph: DependencyGraph,
    relevant: set[int] | None = None,
) -> dict[str, list[int]]:
    from .mechanism_witness import derive_mechanism_witnesses

    if relevant is None:
        relevant = extract_semantic_slice(case, graph)
    wit: dict[str, list[int]] = defaultdict(list)
    for w in derive_mechanism_witnesses(case, graph, relevant):
        for nid in w.subject_nodes:
            if nid not in wit[w.kind]:
                wit[w.kind].append(nid)
    return dict(wit)


def _scc_condensation(graph: DependencyGraph) -> tuple[list[list[int]], dict[int, int], list[set[int]], list[list[int]]]:
    # Tarjan SCC
    index = 0
    stack: list[int] = []
    on_stack: set[int] = set()
    idx_map: dict[int, int] = {}
    low: dict[int, int] = {}
    comps: list[list[int]] = []

    def strongconnect(v: int) -> None:
        nonlocal index
        idx_map[v] = index
        low[v] = index
        index += 1
        stack.append(v)
        on_stack.add(v)
        for e in graph.out.get(v, []):
            w = e.target
            if w not in graph.nodes:
                continue
            if w not in idx_map:
                strongconnect(w)
                low[v] = min(low[v], low[w])
            elif w in on_stack:
                low[v] = min(low[v], idx_map[w])
        if low[v] == idx_map[v]:
            comp: list[int] = []
            while True:
                w = stack.pop()
                on_stack.remove(w)
                comp.append(w)
                if w == v:
                    break
            comps.append(comp)

    for v in sorted(graph.nodes):
        if v not in idx_map:
            strongconnect(v)
    comp_id: dict[int, int] = {}
    comp_tag_sets: list[set[int]] = []
    for ci, comp in enumerate(comps):
        tags: set[int] = set()
        for n in comp:
            comp_id[n] = ci
            tags.add(n)
        comp_tag_sets.append(tags)
    # build DAG edges (target dependency -> source dependent? Direction graph is
    # dependent -> dependency; longest path still works on DAG in either orientation.)
    dag: list[set[int]] = [set() for _ in comps]
    for e in graph.edges:
        if e.source not in graph.nodes or e.target not in graph.nodes:
            continue
        a, b = comp_id[e.source], comp_id[e.target]
        if a != b:
            dag[a].add(b)
    return comps, comp_id, comp_tag_sets, [sorted(x) for x in dag]


def validate_d04(case: SemanticCase) -> dict[str, Any]:
    from .mechanism_witness import validate_combination_with_slice

    graph = build_semantic_graph(case)
    relevant = extract_semantic_slice(case, graph)
    return validate_combination_with_slice(case, ("4A", "4B", "4C"), graph, relevant)

# ---------------- Round 2 canonical complexity (overrides earlier helper) ----------------
CANON_NODE_MECH = {
    NodeKind.DEFAULT_ARM: "choice_default",
    NodeKind.DISJUNCTION: "choice_default",
    NodeKind.CONJUNCTION: "conjunction",
    NodeKind.EMBED: "embedding",
    NodeKind.SELECTOR: "projection",
    NodeKind.INDEX: "projection",
    NodeKind.SLICE: "projection",
    NodeKind.LIST: "list",
    NodeKind.LIST_TAIL: "open_tail",
    NodeKind.COMPREHENSION: "list_comprehension",
    NodeKind.IF_CLAUSE: "filter",
    NodeKind.LET_CLAUSE: "clause_let",
    NodeKind.LET_DECL: "let_binding",
    NodeKind.PATTERN_FIELD: "pattern_alias",
    NodeKind.DYNAMIC_LABEL: "dynamic_label",
    NodeKind.FIELD_ALIAS: "alias",
    NodeKind.EXPR_ALIAS: "alias",
    NodeKind.CONDITIONAL: "conditional",
    NodeKind.STRING_INTERPOLATION: "interpolation",
    NodeKind.BYTES_INTERPOLATION: "interpolation",
    NodeKind.BINARY: "derived_expression",
    NodeKind.UNARY: "derived_expression",
    NodeKind.CALL: "call",
}

CANON_EDGE_MECH = {
    EdgeKind.SCOPE_SHADOWING: "scope_shadowing",
    EdgeKind.STATIC_USAGE: "static_usage",
    EdgeKind.OPTIONAL_ACTIVATION: "optional",
    EdgeKind.REQUIRED_CONSTRAINT: "required",
}


def _canon_tags_for_node(case: SemanticCase, nid: int) -> set[str]:
    n = case.nodes.get(nid)
    if n is None:
        return set()
    tags: set[str] = set()
    if n.kind in CANON_NODE_MECH:
        tag = CANON_NODE_MECH[n.kind]
        if n.kind is NodeKind.CALL and n.attributes.get("fn") == "close":
            tag = "closedness"
        tags.add(tag)
    if n.kind in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD):
        if n.attributes.get("optional"):
            tags.add("optional")
        if n.attributes.get("required"):
            tags.add("required")
        if n.attributes.get("alias_name"):
            tags.add("alias")
    return tags


def _compress_graph(case: SemanticCase, sub: DependencyGraph) -> tuple[set[int], list[SemanticEdge]]:
    removed = {
        nid
        for nid in sub.nodes
        if case.nodes[nid].kind
        in (NodeKind.FILE, NodeKind.STRUCT, NodeKind.IDENT, NodeKind.LITERAL, NodeKind.PACKAGE, NodeKind.IMPORT)
    }
    kept = set(sub.nodes) - removed
    edges: list[SemanticEdge] = []
    seen: set[tuple[int, int, EdgeKind]] = set()
    for u in sorted(kept):
        visited_removed: set[int] = set()

        def walk(cur: int, kind: EdgeKind) -> None:
            for e in sub.out.get(cur, []):
                v = e.target
                if v in removed:
                    if v in visited_removed:
                        continue
                    visited_removed.add(v)
                    walk(v, e.kind)
                elif v in kept:
                    key = (u, v, e.kind)
                    if key not in seen and u != v:
                        seen.add(key)
                        edges.append(SemanticEdge(u, v, e.kind, (u, v)))

        walk(u, EdgeKind.VALUE_READ)
    return kept, edges


DECL_KINDS_FINAL = {
    NodeKind.FIELD,
    NodeKind.DEFINITION,
    NodeKind.HIDDEN_FIELD,
    NodeKind.LET_DECL,
}


def compute_complexity(
    case: SemanticCase,
    graph: DependencyGraph | None = None,
    relevant: set[int] | None = None,
) -> dict[str, Any]:
    if graph is None:
        graph = build_semantic_graph(case)
    if relevant is None:
        relevant = extract_semantic_slice(case, graph)
    sub = graph.induced(relevant)
    if not sub.nodes:
        return {
            "dependency_depth": 0,
            "mechanism_count": 0,
            "connected_mechanism_count": 0,
            "interaction_depth": 0,
            "mechanisms": [],
            "has_nontrivial_interaction": False,
            "has_nested_interaction": False,
            "scc_count": 0,
            "recursive_scc_count": 0,
            "tier": "basic",
        }
    kept, compressed_edges = _compress_graph(case, sub)
    cg = DependencyGraph()
    for nid in kept:
        cg.add_node(nid)
    for e in compressed_edges:
        cg.add_edge(e.source, e.target, e.kind)
    comps0, _id0, _s0, _d0 = _scc_condensation(cg)
    node_tags: dict[int, set[str]] = {nid: _canon_tags_for_node(case, nid) for nid in cg.nodes}
    recursive_scc_count = 0
    for comp in comps0:
        is_rec = len(comp) > 1 or any(e.source in comp and e.target in comp for e in cg.edges)
        if is_rec:
            recursive_scc_count += 1
            for nid in comp:
                node_tags.setdefault(nid, set()).add("recursion")
    for e in cg.edges:
        tag = CANON_EDGE_MECH.get(e.kind)
        if tag:
            node_tags.setdefault(e.source, set()).add(tag)
            node_tags.setdefault(e.target, set()).add(tag)
    all_tags: set[str] = set()
    for tags in node_tags.values():
        all_tags |= tags
    declarations = {nid for nid in cg.nodes if case.nodes[nid].kind in DECL_KINDS_FINAL}
    if not declarations:
        declarations = set(cg.nodes)
    dg = DependencyGraph()
    for nid in declarations:
        dg.add_node(nid)
    decl_tags: dict[int, set[str]] = {nid: set(node_tags.get(nid, set())) for nid in declarations}
    for d in sorted(declarations):
        seen_non: set[int] = set()

        def walk_dep(cur: int) -> None:
            for e in cg.out.get(cur, []):
                v = e.target
                if v in declarations:
                    if v != d:
                        dg.add_edge(d, v, e.kind)
                elif v not in seen_non:
                    seen_non.add(v)
                    decl_tags[d] |= node_tags.get(v, set())
                    walk_dep(v)

        walk_dep(d)
    comps, comp_id, _sets, dag = _scc_condensation(dg)
    comp_tags: list[set[str]] = []
    for comp in comps:
        tags: set[str] = set()
        for nid in comp:
            tags |= decl_tags.get(nid, set())
        comp_tags.append(tags)
    memo: dict[int, int] = {}

    def longest(ci: int) -> int:
        if ci in memo:
            return memo[ci]
        best = 1
        for nxt in dag[ci]:
            best = max(best, 1 + longest(nxt))
        memo[ci] = best
        return best

    longest_nodes = max((longest(i) for i in range(len(comps))), default=0)
    memo2: dict[int, tuple[int, tuple[str, ...]]] = {}

    def mech_chain(ci: int) -> tuple[int, tuple[str, ...]]:
        if ci in memo2:
            return memo2[ci]
        best_tags = tuple(sorted(comp_tags[ci]))
        best_len = len(best_tags)
        for nxt in dag[ci]:
            _l, tags = mech_chain(nxt)
            merged = tuple(sorted(set(best_tags) | set(tags)))
            if len(merged) > best_len:
                best_len = len(merged)
                best_tags = merged
        memo2[ci] = (best_len, best_tags)
        return memo2[ci]

    interaction = max((mech_chain(i)[0] for i in range(len(comps))), default=0)
    decl_depth = max(1, longest_nodes - 2) if longest_nodes else 0
    depth = min(decl_depth, interaction) if interaction else decl_depth
    mechanism_count = len(all_tags)
    nontrivial = interaction >= 2 and (depth >= 2 or recursive_scc_count > 0)
    nested = interaction >= 2 and depth >= 4
    if (depth >= 4 and nontrivial) or (mechanism_count >= 4 and nested):
        tier = "deep"
    elif mechanism_count >= 3:
        tier = "three_plus"
    elif mechanism_count == 2:
        tier = "two"
    else:
        tier = "basic"
    return {
        "dependency_depth": depth,
        "mechanism_count": mechanism_count,
        "connected_mechanism_count": mechanism_count,
        "interaction_depth": interaction,
        "mechanisms": sorted(all_tags),
        "has_nontrivial_interaction": nontrivial,
        "has_nested_interaction": nested,
        "scc_count": len(comps),
        "recursive_scc_count": recursive_scc_count,
        "tier": tier,
    }
