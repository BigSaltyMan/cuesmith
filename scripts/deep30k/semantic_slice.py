"""Path- and demand-sensitive semantic slice extraction for Deep30K Round 3."""
from __future__ import annotations

from collections import deque
from dataclasses import dataclass, field
from enum import Enum
from typing import Any

from .semantic_ir import NodeKind, ObservationKind, SemanticCase


class DemandKind(str, Enum):
    WHOLE_VALUE = "WHOLE_VALUE"
    PROJECTED_VALUE = "PROJECTED_VALUE"
    FIELD_PRESENCE = "FIELD_PRESENCE"
    LIST_POSITION = "LIST_POSITION"
    LIST_SHAPE = "LIST_SHAPE"
    CONSTRAINT_CONSISTENCY = "CONSTRAINT_CONSISTENCY"
    STATIC_USAGE = "STATIC_USAGE"
    ERROR_WITNESS = "ERROR_WITNESS"


@dataclass(frozen=True)
class SemanticDemand:
    node_id: int
    path: tuple[str, ...]
    kind: DemandKind


@dataclass
class SemanticSlice:
    relevant: set[int] = field(default_factory=set)
    demands: set[SemanticDemand] = field(default_factory=set)
    witnesses: list[int] = field(default_factory=list)


OBS_KIND_MAP = {
    ObservationKind.OUTPUT_FIELD: DemandKind.WHOLE_VALUE,
    ObservationKind.DERIVED_FIELD: DemandKind.WHOLE_VALUE,
    ObservationKind.EXPORT_VALUE: DemandKind.WHOLE_VALUE,
    ObservationKind.CROSS_FILE_BINDING: DemandKind.WHOLE_VALUE,
    ObservationKind.FIELD_PRESENCE: DemandKind.FIELD_PRESENCE,
    ObservationKind.OPTIONAL_ABSENCE: DemandKind.FIELD_PRESENCE,
    ObservationKind.LIST_POSITION: DemandKind.LIST_POSITION,
    ObservationKind.LIST_LENGTH: DemandKind.LIST_SHAPE,
    ObservationKind.CONSTRAINT_CONFLICT: DemandKind.CONSTRAINT_CONSISTENCY,
    ObservationKind.STATIC_DECLARATION: DemandKind.STATIC_USAGE,
    ObservationKind.STATIC_REFERENCE: DemandKind.STATIC_USAGE,
}

DECL_NODE_KINDS = {
    NodeKind.FIELD,
    NodeKind.DEFINITION,
    NodeKind.HIDDEN_FIELD,
    NodeKind.LET_DECL,
    NodeKind.LET_CLAUSE,
    NodeKind.FIELD_ALIAS,
    NodeKind.EXPR_ALIAS,
    NodeKind.PATTERN_FIELD,
    NodeKind.PACKAGE,
    NodeKind.IMPORT,
}


def _own_name(node: Any) -> str | None:
    a = node.attributes
    for key in ("name", "alias_name"):
        v = a.get(key)
        if isinstance(v, str) and v:
            return v
    return None


def observation_to_demand(case: SemanticCase, observation: Any) -> SemanticDemand:
    node = case.nodes.get(observation.node_id)
    if node is None:
        return SemanticDemand(observation.node_id, tuple(observation.output_path), DemandKind.WHOLE_VALUE)
    kind = OBS_KIND_MAP.get(observation.kind, DemandKind.WHOLE_VALUE)
    path = tuple(str(x) for x in (observation.output_path or ()))
    if kind in (DemandKind.STATIC_USAGE, DemandKind.ERROR_WITNESS):
        path = ()
    elif path:
        own = _own_name(node)
        if node.kind in DECL_NODE_KINDS and own == path[0]:
            path = path[1:]
        elif node.kind is NodeKind.STRUCT:
            # Output path may already be anchored at the struct value.
            pass
        else:
            # Path is relative to node when it matches no own declaration label.
            pass
    if kind is DemandKind.PROJECTED_VALUE:
        kind = DemandKind.WHOLE_VALUE if not path else DemandKind.PROJECTED_VALUE
    return SemanticDemand(observation.node_id, path, kind)


def extract_semantic_slice_demands(case: SemanticCase) -> SemanticSlice:
    result = SemanticSlice()
    pending: deque[SemanticDemand] = deque()
    if case.observation_roots:
        for obs in case.observation_roots:
            if obs.node_id in case.nodes:
                pending.append(observation_to_demand(case, obs))
    else:
        for b in case.bindings.values():
            if b.declaration_node in case.nodes:
                pending.append(SemanticDemand(b.declaration_node, (), DemandKind.WHOLE_VALUE))
    visited: set[SemanticDemand] = set()
    from .semantic_graph import build_semantic_graph, EdgeKind
    contributions = {}
    for edge in build_semantic_graph(case).edges:
        if edge.kind == EdgeKind.FIELD_CONTRIBUTION and edge.target not in case.nodes[edge.source].children:
            contributions.setdefault(edge.target, []).append(edge.source)
    parent_of: dict[int, int] = {}
    for pid, pnode in case.nodes.items():
        for cid in pnode.children:
            parent_of[cid] = pid

    def enqueue(node_id: int, path: tuple[str, ...], kind: DemandKind) -> None:
        if node_id not in case.nodes:
            return
        if len(path) > 24:
            path = path[:24]
        pending.append(SemanticDemand(node_id, path, kind))

    def demand_children_whole(node_id: int, kind: DemandKind = DemandKind.WHOLE_VALUE) -> None:
        n = case.nodes[node_id]
        for c in n.children:
            enqueue(c, (), kind)
        de = n.attributes.get("dynamic_expr")
        if de is not None and int(de) in case.nodes:
            enqueue(int(de), (), DemandKind.WHOLE_VALUE)

    while pending:
        dem = pending.popleft()
        if dem in visited:
            continue
        visited.add(dem)
        n = case.nodes.get(dem.node_id)
        if n is None:
            continue
        result.relevant.add(case.nodes[dem.node_id].node_id)
        result.demands.add(dem)
        k = n.kind
        if k in DECL_NODE_KINDS:
            for other in contributions.get(dem.node_id, ()):
                parent = parent_of.get(other)
                if parent in result.relevant or any(d.node_id == parent for d in pending):
                    enqueue(other, dem.path, dem.kind)
            if k in (NodeKind.PACKAGE, NodeKind.IMPORT, NodeKind.PATTERN_FIELD):
                if n.children:
                    enqueue(n.children[0], (), DemandKind.WHOLE_VALUE)
                continue
            own = _own_name(n)
            pid = parent_of.get(dem.node_id)
            if own and pid is not None and pid in case.nodes:
                pnode = case.nodes[pid]
                if pnode.kind in (NodeKind.STRUCT, NodeKind.CONDITIONAL):
                    for sib in pnode.children:
                        if sib == dem.node_id or sib not in case.nodes:
                            continue
                        sn = case.nodes[sib]
                        if sn.kind in (
                            NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD,
                            NodeKind.FIELD_ALIAS, NodeKind.PATTERN_FIELD,
                        ) and _own_name(sn) == own:
                            enqueue(sib, dem.path, dem.kind if dem.path else DemandKind.WHOLE_VALUE)
            if not n.children:
                continue
            val = n.children[0]
            if dem.path and k in (
                NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD,
                NodeKind.FIELD_ALIAS, NodeKind.EXPR_ALIAS, NodeKind.LET_DECL,
            ):
                # Traverse through the declaration value with the remaining path.
                enqueue(val, dem.path, dem.kind)
            else:
                # For LET_CLAUSE inside comprehensions and whole demands include value.
                enqueue(val, (), DemandKind.WHOLE_VALUE)
                if k is NodeKind.LET_CLAUSE:
                    # A clause let may participate in comprehension dependencies.
                    pass
            de = n.attributes.get("dynamic_expr")
            if de is not None and int(de) in case.nodes:
                enqueue(int(de), (), DemandKind.WHOLE_VALUE)
            continue
        if k is NodeKind.STRUCT:
            if dem.path:
                first = dem.path[0]
                rest = dem.path[1:]
                matched = False
                for c in n.children:
                    cn = case.nodes.get(c)
                    if cn is None:
                        continue
                    ck = cn.kind
                    if ck in (
                        NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD,
                        NodeKind.FIELD_ALIAS, NodeKind.PATTERN_FIELD,
                    ):
                        if _own_name(cn) == first:
                            matched = True
                            enqueue(c, rest, dem.kind if (rest or dem.kind is not DemandKind.PROJECTED_VALUE) else DemandKind.WHOLE_VALUE)
                    elif ck is NodeKind.EMBED:
                        enqueue(c, dem.path, dem.kind)
                    elif ck is NodeKind.CONDITIONAL:
                        enqueue(c, dem.path, dem.kind)
                    elif ck is NodeKind.PATTERN_FIELD:
                        enqueue(c, dem.path, dem.kind)
                if not matched:
                    # Pure struct literal projection without a public child:
                    # keep embed/pattern/dynamic constraints only.
                    for c in n.children:
                        cn = case.nodes.get(c)
                        if cn is not None and cn.kind in (NodeKind.EMBED, NodeKind.PATTERN_FIELD):
                            enqueue(c, (), DemandKind.WHOLE_VALUE)
                continue
            for c in n.children:
                enqueue(c, (), DemandKind.WHOLE_VALUE)
            continue
        if k is NodeKind.CONJUNCTION or k is NodeKind.DISJUNCTION:
            for c in n.children:
                if dem.path:
                    enqueue(c, dem.path, dem.kind)
                else:
                    enqueue(c, (), DemandKind.WHOLE_VALUE if dem.kind is not DemandKind.CONSTRAINT_CONSISTENCY else dem.kind)
            continue
        if k is NodeKind.DEFAULT_ARM:
            if n.children:
                enqueue(n.children[0], dem.path, dem.kind)
            continue
        if k is NodeKind.IDENT:
            bid = n.referenced_binding
            if bid is not None:
                b = case.bindings.get(bid)
                if b is not None and b.declaration_node in case.nodes:
                    enqueue(b.declaration_node, dem.path, dem.kind)
            continue
        if k is NodeKind.LIST:
            if dem.path and dem.path[0].isdigit() and all(
                case.nodes[c].kind not in (NodeKind.COMPREHENSION, NodeKind.LIST_TAIL)
                for c in n.children
            ):
                index = int(dem.path[0])
                if index < len(n.children):
                    enqueue(n.children[index], dem.path[1:], dem.kind)
                continue
            for c in n.children:
                enqueue(c, (), DemandKind.WHOLE_VALUE if dem.kind is DemandKind.WHOLE_VALUE else dem.kind)
            continue
        if k is NodeKind.COMPREHENSION:
            sel_children = list(n.children)
            body = None
            for i, c in enumerate(sel_children):
                cn = case.nodes.get(c)
                if cn is not None and cn.kind in (NodeKind.FOR_CLAUSE, NodeKind.IF_CLAUSE, NodeKind.LET_CLAUSE):
                    enqueue(c, (), DemandKind.WHOLE_VALUE)
                else:
                    body = c
                    break
            if body is not None:
                enqueue(body, (), DemandKind.WHOLE_VALUE)
            continue
        if k in (NodeKind.FOR_CLAUSE, NodeKind.IF_CLAUSE, NodeKind.LET_CLAUSE):
            demand_children_whole(dem.node_id)
            continue
        if k is NodeKind.CONDITIONAL:
            # Condition plus declarations demanded by path/whole.
            if n.children:
                enqueue(n.children[0], (), DemandKind.WHOLE_VALUE)
                if dem.path:
                    first = dem.path[0]
                    rest = dem.path[1:]
                    for c in n.children[1:]:
                        cn = case.nodes.get(c)
                        if cn is None:
                            continue
                        if _own_name(cn) == first:
                            enqueue(c, rest, dem.kind if rest else DemandKind.WHOLE_VALUE)
                    for c in n.children[1:]:
                        cn = case.nodes.get(c)
                        if cn is not None and cn.kind in (NodeKind.EMBED, NodeKind.PATTERN_FIELD):
                            enqueue(c, (), DemandKind.WHOLE_VALUE)
                else:
                    for c in n.children[1:]:
                        enqueue(c, (), DemandKind.WHOLE_VALUE)
            continue
        if k is NodeKind.SELECTOR:
            if n.children:
                enqueue(n.children[0], (str(n.attributes["field"]), *dem.path), DemandKind.PROJECTED_VALUE)
            continue
        if k is NodeKind.INDEX:
            if n.children:
                index = case.nodes[n.children[1]]
                if index.kind == NodeKind.LITERAL and type(index.attributes.get("value")) is int:
                    enqueue(n.children[0], (str(index.attributes["value"]), *dem.path), DemandKind.LIST_POSITION)
                else:
                    enqueue(n.children[0], (), DemandKind.WHOLE_VALUE)
                for c in n.children[1:]:
                    enqueue(c, (), DemandKind.WHOLE_VALUE)
            continue
        if k is NodeKind.SLICE:
            if n.children:
                enqueue(n.children[0], (), DemandKind.WHOLE_VALUE)
                for c in n.children[1:]:
                    enqueue(c, (), DemandKind.WHOLE_VALUE)
            continue
        # Generic expression nodes (binary/unary/call/list_tail/interpolation/alias/...):
        demand_children_whole(dem.node_id)
    return result


def extract_semantic_slice(case: SemanticCase, graph: Any | None = None) -> set[int]:
    return extract_semantic_slice_demands(case).relevant
