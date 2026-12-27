from __future__ import annotations

from typing import Any

from .generators import facts, make_base
from .model import GenNode


def _node_graph_payload(root: GenNode) -> dict[str, Any]:
    return root.to_ir()


def validate_connected_feature_path(root: GenNode, required_features: set[str]) -> bool:
    """Check one token-dependency component carries all required features."""
    nodes: list[GenNode] = []

    def walk(n: GenNode) -> None:
        nodes.append(n)
        for ch in n.children:
            walk(ch)

    walk(root)
    if not nodes:
        return False
    # Token-level dependency graph: producer node -> consumer node.
    adj: dict[int, set[int]] = {i: set() for i in range(len(nodes))}
    for i, a in enumerate(nodes):
        for j, b in enumerate(nodes):
            if i != j and set(a.produces) & set(b.consumes):
                adj[i].add(j)
                adj[j].add(i)
    visited: set[int] = set()
    for start in range(len(nodes)):
        if start in visited:
            continue
        stack = [start]
        comp: set[int] = set()
        while stack:
            cur = stack.pop()
            if cur in comp:
                continue
            comp.add(cur)
            stack.extend(adj[cur] - comp)
        visited |= comp
        tags = set()
        for idx in comp:
            tags |= set(nodes[idx].feature_tags)
        if required_features <= tags:
            return True
    return False


def _d01(rng, slot, attempt, tier):
    v = rng.randint(1, 70)
    k = rng.randint(2, 15)
    m = rng.randint(1, 8)
    template = rng.randrange(3)
    if template == 0:
        src = (
            "#Item: {\n"
            f"  qty: *{v} | int\n"
            f"  cost: qty * {k}\n"
            "}\n"
            "#Box: {\n"
            "  xs?: [#Item]\n"
            "  xs: [for item in xs {item}]\n"
            f"  total: xs[0].cost + {m}\n"
            "}\n"
            f"a: #Box & {{xs: [{{qty: {v + 1}}}]}}\n"
            f"b: #Box & {{xs: [{{qty: {v + 2}}}]}}\n"
        )
    elif template == 1:
        src = (
            "#Item: {\n"
            f"  qty: *{v} | int\n"
            f"  price: {m}\n"
            f"  cost: qty * price\n"
            "}\n"
            "#Box: {\n"
            f"  let base = [#Item]\n"
            "  xs?: base\n"
            "  xs: [for item in xs {item}]\n"
            "  head: xs[0]\n"
            "}\n"
            f"a: #Box & {{xs: [{{qty: {v + 1}}}]}}\n"
        )
    else:
        src = (
            "#Item: {\n"
            f"  qty: *{v} | int\n"
            f"  cost: qty + {k}\n"
            "}\n"
            "u: {\n"
            "  xs?: [#Item]\n"
            "  xs: [for item in xs {item}]\n"
            "  nested: { a: xs[0].cost }\n"
            "}\n"
            f"b: u & {{xs: [{{qty: {v + 3}}}]}}\n"
        )
    root = GenNode(
        kind="struct",
        feature_tags=frozenset(["4A_default_recompute", "4B_list_self_ref"]),
        children=[
            GenNode(kind="item_def", feature_tags=frozenset(["4A_default_recompute"]), produces=("item_schema",)),
            GenNode(kind="list_basis", feature_tags=frozenset(["4B_list_self_ref"]), consumes=("item_schema",), produces=("xs_value",)),
            GenNode(kind="projection", feature_tags=frozenset(["4A_default_recompute"]), consumes=("xs_value",), produces=("total_value",)),
        ],
    )
    ok = validate_connected_feature_path(root, {"4A_default_recompute", "4B_list_self_ref"})
    ir = {
        "family": "D01",
        "template": template,
        "connected": ok,
        "node_graph": _node_graph_payload(root),
        "fields": 2 if template == 2 else 1,
        "instances": 2 if template == 0 else 1,
    }
    return make_base(
        group="D",
        family="D01",
        files={"main.cue": src},
        features=["4A_default_recompute", "4B_list_self_ref"],
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=3,
            scope_depth=1,
            comprehension_depth=1,
            projection_depth=1,
            declaration_count=4,
            list_position_count=1,
        ),
        ir=ir,
    )


def _d02(rng, slot, attempt, tier):
    v = rng.randint(1, 70)
    k = rng.randint(2, 15)
    template = rng.randrange(3)
    if template == 0:
        src = (
            "#Cfg: {\n"
            f"  x: *{v} | int\n"
            f"  y: x + {k}\n"
            "}\n"
            "u: {\n"
            f"  let x = {v + 3}\n"
            "  i: #Cfg & {x: x}\n"
            "  a: i.y\n"
            "}\n"
        )
    elif template == 1:
        src = (
            "#Cfg: {\n"
            f"  qty: *{v} | int\n"
            f"  cost: qty * {k}\n"
            "}\n"
            "u: {\n"
            f"  let alias = #Cfg\n"
            "  i: alias & {qty: 4}\n"
            "  j: i.cost\n"
            "}\n"
        )
    else:
        src = (
            "#Cfg: {\n"
            f"  x: *{v} | int\n"
            f"  y: x + {k}\n"
            "}\n"
            "u: {\n"
            "  let key = \"a\"\n"
            f"  (key): #Cfg & {{x: {v + 1}}}\n"
            "  z: a.y\n"
            "}\n"
        )
    root = GenNode(
        kind="struct",
        feature_tags=frozenset(["4A_default_recompute", "4C_static_let"]),
        children=[
            GenNode(kind="default_def", feature_tags=frozenset(["4A_default_recompute"]), produces=("cfg_schema",)),
            GenNode(kind="let_binding", feature_tags=frozenset(["4C_static_let"]), consumes=("cfg_schema",), produces=("cfg_alias",)),
            GenNode(kind="projection", feature_tags=frozenset(["4A_default_recompute"]), consumes=("cfg_alias",), produces=("derived",)),
        ],
    )
    ok = validate_connected_feature_path(root, {"4A_default_recompute", "4C_static_let"})
    ir = {
        "family": "D02",
        "template": template,
        "connected": ok,
        "node_graph": _node_graph_payload(root),
        "dynamic": template == 2,
        "alias": template == 1,
    }
    return make_base(
        group="D",
        family="D02",
        files={"main.cue": src},
        features=["4A_default_recompute", "4C_static_let"],
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=3,
            scope_depth=2 if template == 0 else 1,
            projection_depth=1,
            declaration_count=3,
        ),
        ir=ir,
    )


def _d03(rng, slot, attempt, tier):
    v = rng.randint(1, 70)
    k = rng.randint(1, 10)
    template = rng.randrange(3)
    if template == 0:
        src = (
            "#Box: {\n"
            f"  let seed = [{v}]\n"
            "  xs?: seed\n"
            "  xs: [for x in xs {x}]\n"
            "}\n"
            "a: #Box\n"
        )
    elif template == 1:
        src = (
            "u: {\n"
            f"  let items = [{v}, {v + 1}]\n"
            "  xs: [for x in items {x + 1}]\n"
            "  a: xs[0]\n"
            "}\n"
        )
    else:
        src = (
            "#Box: {\n"
            f"  let base = [{v}]\n"
            "  xs?: base\n"
            "  xs: [for x in xs {x}]\n"
            "}\n"
            "a: {\n"
            "  let local = #Box\n"
            "  b: local\n"
            "}\n"
        )
    root = GenNode(
        kind="struct",
        feature_tags=frozenset(["4B_list_self_ref", "4C_static_let"]),
        children=[
            GenNode(kind="let_binding", feature_tags=frozenset(["4C_static_let"]), produces=("basis",)),
            GenNode(kind="list_basis", feature_tags=frozenset(["4B_list_self_ref"]), consumes=("basis",), produces=("xs_value",)),
        ],
    )
    ok = validate_connected_feature_path(root, {"4B_list_self_ref", "4C_static_let"})
    ir = {
        "family": "D03",
        "template": template,
        "connected": ok,
        "node_graph": _node_graph_payload(root),
        "nested": template == 2,
    }
    return make_base(
        group="D",
        family="D03",
        files={"main.cue": src},
        features=["4B_list_self_ref", "4C_static_let"],
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2,
            scope_depth=2 if template == 2 else 1,
            comprehension_depth=1,
            declaration_count=3,
            list_position_count=1,
        ),
        ir=ir,
    )


def _d04(rng, slot, attempt, tier):
    v = rng.randint(1, 60)
    k = rng.randint(2, 12)
    m = rng.randint(1, 7)
    template = rng.randrange(4)
    if template == 0:
        src = (
            "#Item: {\n"
            f"  qty: *{v} | int\n"
            f"  cost: qty * {k}\n"
            "}\n"
            "#Box: {\n"
            "  let base = [#Item]\n"
            "  xs?: base\n"
            "  xs: [for item in xs {item}]\n"
            "  total: xs[0].cost\n"
            "}\n"
            f"a: #Box & {{xs: [{{qty: {v + 1}}}]}}\n"
            f"b: #Box & {{xs: [{{qty: {v + 2}}}]}}\n"
        )
    elif template == 1:
        src = (
            "#Item: {\n"
            f"  qty: *{v} | int\n"
            f"  price: {m}\n"
            f"  cost: qty * price\n"
            "}\n"
            "#Box: {\n"
            "  let base = [#Item]\n"
            "  xs?: base\n"
            "  xs: [for item in xs {item}]\n"
            "  head: xs[0]\n"
            "  total: head.cost + 1\n"
            "}\n"
            f"a: #Box & {{xs: [{{qty: {v + 3}}}]}}\n"
        )
    elif template == 2:
        src = (
            "#Item: {\n"
            f"  qty: *{v} | int\n"
            f"  cost: qty + {k}\n"
            "}\n"
            "u: {\n"
            "  let items = [#Item]\n"
            "  xs?: items\n"
            "  xs: [for item in xs {item}]\n"
            "  total: xs[0].cost\n"
            "}\n"
            f"v: u & {{xs: [{{qty: {v + 4}}}]}}\n"
        )
    else:
        src = (
            "#Item: {\n"
            f"  qty: *{v} | int\n"
            f"  cost: qty * {k}\n"
            "}\n"
            "u: {\n"
            f"  let base = [{v}]\n"
            "  let key = \"k\"\n"
            "  xs?: [#Item]\n"
            "  xs: [for item in xs {item}]\n"
            "  nested: {\n"
            f"    (key): xs[0].cost\n"
            "  }\n"
            "}\n"
            f"w: u & {{xs: [{{qty: {v + 5}}}]}}\n"
        )
    root = GenNode(
        kind="struct",
        feature_tags=frozenset(
            ["4A_default_recompute", "4B_list_self_ref", "4C_static_let"]
        ),
        children=[
            GenNode(kind="item_def", feature_tags=frozenset(["4A_default_recompute"]), produces=("item_schema",)),
            GenNode(kind="let_binding", feature_tags=frozenset(["4C_static_let"]), consumes=("item_schema",), produces=("base_list",)),
            GenNode(kind="list_comprehension", feature_tags=frozenset(["4B_list_self_ref"]), consumes=("base_list",), produces=("xs_value",)),
            GenNode(kind="projection", feature_tags=frozenset(["4A_default_recompute"]), consumes=("xs_value",), produces=("total_value",)),
        ],
    )
    ok = validate_connected_feature_path(
        root, {"4A_default_recompute", "4B_list_self_ref", "4C_static_let"}
    )
    ir = {
        "family": "D04",
        "template": template,
        "connected": ok,
        "node_graph": _node_graph_payload(root),
        "instances": 2 if template == 0 else 1,
        "nested": template in (1, 3),
        "optional": template != 0,
    }
    return make_base(
        group="D",
        family="D04",
        files={"main.cue": src},
        features=["4A_default_recompute", "4B_list_self_ref", "4C_static_let"],
        intent="positive",
        facts_dict=facts(
            ast_depth=4,
            dependency_depth=3,
            scope_depth=2 if template in (2, 3) else 1,
            comprehension_depth=1,
            projection_depth=1,
            declaration_count=5,
            list_position_count=1,
        ),
        ir=ir,
    )


_DISPATCH = {"D01": _d01, "D02": _d02, "D03": _d03, "D04": _d04}


def generate(family: str, slot: int, attempt: int, rng, tier: str) -> dict[str, Any]:
    case = _DISPATCH[family](rng, slot, attempt, tier)
    required = {
        "D01": {"4A_default_recompute", "4B_list_self_ref"},
        "D02": {"4A_default_recompute", "4C_static_let"},
        "D03": {"4B_list_self_ref", "4C_static_let"},
        "D04": {"4A_default_recompute", "4B_list_self_ref", "4C_static_let"},
    }[family]
    ir = case["structural_ir"]
    if not ir.get("connected"):
        raise RuntimeError(f"{family} generated disconnected feature graph")
    return case
