"""Canonical semantic-core and dependency-shape extraction."""
from __future__ import annotations

import hashlib
import json
from typing import Any

from .bindings import scope_chain
from .semantic_graph import build_semantic_graph, extract_semantic_slice
from .semantic_ir import BindingKind, NodeKind, SemanticCase

LOCAL_KINDS = {
    BindingKind.DECL_LET,
    BindingKind.CLAUSE_LET,
    BindingKind.ITERATION_KEY,
    BindingKind.ITERATION_VALUE,
    BindingKind.PATTERN_ALIAS,
    BindingKind.FIELD_ALIAS,
}


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def _binding_local_map(case: SemanticCase, relevant: set[int]) -> dict[int, str]:
    """Assign stable local binding keys in declaration traversal order."""
    order: list[int] = []
    seen: set[int] = set()

    def visit(node_id: int) -> None:
        if node_id in seen:
            return
        seen.add(node_id)
        node = case.nodes.get(node_id)
        if node is None:
            return
        if node_id in relevant:
            for bid, b in case.bindings.items():
                if b.declaration_node == node_id and b.kind in LOCAL_KINDS:
                    if bid not in order:
                        order.append(bid)
        for c in node.children:
            visit(c)

    for f in case.files:
        visit(f.root_node)
    # Include any local binding whose declaration node is reached through
    # observation slice but not through file tree roots (defensive).
    for bid, b in sorted(case.bindings.items()):
        if b.kind in LOCAL_KINDS and b.declaration_node in relevant and bid not in order:
            order.append(bid)
    return {bid: f"L{i}" for i, bid in enumerate(order)}


def _node_is_relevant_or_ancestor(case: SemanticCase, node_id: int, relevant: set[int], cache: dict[int, bool]) -> bool:
    if node_id in cache:
        return cache[node_id]
    node = case.nodes.get(node_id)
    if node is None:
        cache[node_id] = False
        return False
    ok = node_id in relevant
    if not ok:
        for c in node.children:
            if _node_is_relevant_or_ancestor(case, c, relevant, cache):
                ok = True
                break
    cache[node_id] = ok
    return ok


def _canon_node(
    case: SemanticCase,
    node_id: int,
    relevant: set[int],
    local_map: dict[int, str],
    *,
    shape: bool,
    literal_symbols: dict[tuple[str, Any], str] | None = None,
) -> Any:
    node = case.nodes[node_id]
    k = node.kind
    a = node.attributes
    if literal_symbols is None:
        literal_symbols = {}

    def literal_repr(lk: str, val: Any) -> Any:
        if not shape:
            return {"literal_kind": lk, "value": val}
        key = (lk, repr(val))
        if key not in literal_symbols:
            literal_symbols[key] = f"N{len(literal_symbols)}"
        return {"literal_kind": lk, "symbol": literal_symbols[key]}

    base: dict[str, Any] = {"kind": k.value}
    children = [
        c
        for c in node.children
        if _node_is_relevant_or_ancestor(case, c, relevant, {})
    ]
    if k is NodeKind.LITERAL:
        base.update(literal_repr(str(a.get("literal_kind", "int")), a.get("value")))
        return base
    if k is NodeKind.IDENT:
        if a.get("builtin"):
            base["ident"] = "builtin"
            base["name"] = str(a.get("name", ""))
        elif node.referenced_binding is not None:
            b = case.bindings.get(node.referenced_binding)
            if b is not None and b.kind in LOCAL_KINDS:
                base["ident"] = "local"
                base["binding"] = local_map.get(b.binding_id, f"L?{b.binding_id}")
                base["binding_kind"] = b.kind.value
            else:
                base["ident"] = "public"
                base["name"] = b.name if b is not None else str(a.get("name", ""))
                if b is not None:
                    base["binding_kind"] = b.kind.value
        else:
            base["ident"] = "undefined"
            base["name"] = str(a.get("name", ""))
        return base
    if k is NodeKind.STRING_INTERPOLATION or k is NodeKind.BYTES_INTERPOLATION:
        parts = list(a.get("text_parts", []))
        if shape:
            rendered_parts: list[Any] = []
            for p in parts:
                key = ("string_text", repr(p))
                if key not in literal_symbols:
                    literal_symbols[key] = f"N{len(literal_symbols)}"
                rendered_parts.append(literal_symbols[key])
            base["text_parts"] = rendered_parts
        else:
            base["text_parts"] = parts
        base["children"] = [
            _canon_node(case, c, relevant, local_map, shape=shape, literal_symbols=literal_symbols)
            for c in children
        ]
        return base
    # Declaration/structural attributes.
    for key in (
        "name", "optional", "required", "definition", "hidden", "alias_name",
        "field", "op", "prefix_bound", "fn", "pattern_type", "open_struct",
        "list_comp", "names",
    ):
        if key in a and a[key] not in (None, False, [], (), ""):
            base[key] = a[key]
    if k in (NodeKind.LET_DECL, NodeKind.LET_CLAUSE, NodeKind.FOR_CLAUSE):
        if "name" in base:
            base.pop("name", None)
        if "names" in base:
            base.pop("names", None)
        decl_bindings = [
            b.binding_id
            for b in sorted(case.bindings.values(), key=lambda x: x.binding_id)
            if b.declaration_node == node_id and b.kind in LOCAL_KINDS
        ]
        base["bindings"] = [local_map.get(bid, f"L?{bid}") for bid in decl_bindings]
    if k is NodeKind.EXPR_ALIAS or (k in (NodeKind.FIELD, NodeKind.FIELD_ALIAS) and a.get("alias_name")):
        # Alias bindings are local identities; keep kind, normalize name.
        alias_names = []
        for b in sorted(case.bindings.values(), key=lambda x: x.binding_id):
            if b.declaration_node == node_id and b.kind in LOCAL_KINDS:
                alias_names.append(local_map.get(b.binding_id, f"L?{b.binding_id}"))
        if alias_names:
            base["alias_bindings"] = alias_names
            base.pop("alias_name", None)
    if a.get("dynamic_expr") is not None:
        # dynamic label expression is part of the declaration
        de = int(a["dynamic_expr"])
        if de in case.nodes and _node_is_relevant_or_ancestor(case, de, relevant, {}):
            base["dynamic_label"] = _canon_node(
                case, de, relevant, local_map, shape=shape, literal_symbols=literal_symbols
            )
    base["children"] = [
        _canon_node(case, c, relevant, local_map, shape=shape, literal_symbols=literal_symbols)
        for c in children
    ]
    return base


def _build_tree(case: SemanticCase, relevant: set[int], local_map: dict[int, str], *, shape: bool) -> Any:
    lit_symbols: dict[tuple[str, Any], str] = {}
    cache: dict[int, bool] = {}
    files_out = []
    for f in case.files:
        include_file = f.is_module_metadata
        root = case.nodes[f.root_node]
        child_canons = []
        for c in root.children:
            cn = case.nodes.get(c)
            if cn is None:
                continue
            if f.is_module_metadata or _node_is_relevant_or_ancestor(case, c, relevant, cache):
                child_canons.append(
                    _canon_node(case, c, relevant, local_map, shape=shape, literal_symbols=lit_symbols)
                )
        if f.is_module_metadata or child_canons:
            files_out.append(
                {
                    "file": f.name,
                    "package": f.package,
                    "module_metadata": f.is_module_metadata,
                    "declarations": child_canons,
                }
            )
    return {"files": files_out}


def _canon_graph_edges(case: SemanticCase, relevant: set[int], local_map: dict[int, str], shape: bool) -> list[Any]:
    graph = build_semantic_graph(case)
    # canonical index by AST traversal order over relevant/ancestor nodes
    order: list[int] = []
    seen: set[int] = set()

    def visit(nid: int) -> None:
        if nid in seen:
            return
        seen.add(nid)
        if nid in relevant:
            order.append(nid)
        for c in case.nodes[nid].children:
            visit(c)

    for f in case.files:
        visit(f.root_node)
    for nid in sorted(relevant):
        if nid not in seen:
            seen.add(nid)
            order.append(nid)
    idx = {nid: i for i, nid in enumerate(order)}
    edges = []
    for e in graph.edges:
        if e.source in idx and e.target in idx:
            edges.append([idx[e.source], idx[e.target], e.kind.value])
    edges.sort()
    return edges


def semantic_core_model(case: SemanticCase) -> dict[str, Any]:
    graph = build_semantic_graph(case)
    relevant = extract_semantic_slice(case, graph)
    local_map = _binding_local_map(case, relevant)
    tree = _build_tree(case, relevant, local_map, shape=False)
    return {"schema": "deep30k-semantic-core-v1", "tree": tree}


def dependency_shape_model(case: SemanticCase) -> dict[str, Any]:
    graph = build_semantic_graph(case)
    relevant = extract_semantic_slice(case, graph)
    local_map = _binding_local_map(case, relevant)
    tree = _build_tree(case, relevant, local_map, shape=True)
    edges = _canon_graph_edges(case, relevant, local_map, shape=True)
    return {"schema": "deep30k-dependency-shape-v1", "tree": tree, "edges": edges}


def semantic_core_fingerprint(case: SemanticCase) -> str:
    return hashlib.sha256(canonical_json(semantic_core_model(case)).encode("utf-8")).hexdigest()


def dependency_shape_fingerprint(case: SemanticCase) -> str:
    return hashlib.sha256(canonical_json(dependency_shape_model(case)).encode("utf-8")).hexdigest()
