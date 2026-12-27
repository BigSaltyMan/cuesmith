"""Graph-first combination generators D01-D04 with real dependency witnesses."""
from __future__ import annotations

from typing import Any

from .builder import CaseBuilder
from .semantic_ir import (
    BindingKind,
    GenerationIntent,
    NegativeWitness,
    NodeKind,
    ObservationKind,
    SemanticCase,
)


def propose_recipe(family: str, rng: Any, target_tier: str, slot: int, attempt: int) -> dict[str, Any]:
    p: dict[str, Any] = {
        "family": family,
        "tier": target_tier,
        "v": rng.randint(1, 100000),
        "w": rng.randint(1, 100000),
        "k": rng.randint(2, 19),
        "chain": rng.randint(1, 4),
        "ops": [rng.choice(["+", "-", "*"]) for _ in range(5)],
        "n": rng.randint(0, 4),
        "prefix": rng.randint(0, 3),
        "filter": rng.choice(["gt0", "true", "eq1"]),
        "instances": rng.randint(1, 3),
        "template": rng.randrange(4),
        "clause_lets": rng.randint(1, 2),
    }
    if family == "D01":
        p["template"] = rng.randrange(3)
    elif family == "D02":
        p["template"] = rng.randrange(2)
        p["instances"] = rng.randint(2, 4)
    elif family == "D03":
        p["template"] = rng.randrange(2)
        p["instances"] = rng.randint(1, 3)
    elif family == "D04":
        # Exact topology counts: 300/250/250/250/250/200.
        if slot <= 300:
            p["topology"] = 0
        elif slot <= 550:
            p["topology"] = 1
        elif slot <= 800:
            p["topology"] = 2
        elif slot <= 1050:
            p["topology"] = 3
        elif slot <= 1300:
            p["topology"] = 4
        else:
            p["topology"] = 5
        p["template"] = p["topology"]
    if p["v"] == p["w"]:
        p["w"] += 1
    p["filter"] = rng.choice(["gt0", "true"])
    return p


def _build_item_def(
    b: CaseBuilder,
    fscope: int,
    fname: str,
    p: dict[str, Any],
    *,
    with_factor: bool = False,
    groups: tuple[str, ...] = ("4A",),
) -> int:
    s = b.new_scope(fscope, fname)
    qty_val = b.disjunction(s, [b.default_arm(s, b.lit(s, p["v"])), b.builtin_type(s, "int")])
    qty = b.add_field(s, fname, "qty", qty_val, mechanisms=("4A_default_recompute",), groups=("4A",))
    price_expr = b.lit(s, p["k"])
    if p["family"] == "D01":
        for i, op in enumerate(p["ops"][:p["chain"]]):
            price_expr = b.binary(s, op, price_expr, b.lit(s, i + 1))
    price = b.add_field(s, fname, "price", price_expr, mechanisms=("4A_support",), groups=("4A",))
    factor_name = "price"
    let_nodes: list[int] = []
    if with_factor or p["family"] == "D04":
        prev = "price"
        for i in range(int(p.get("chain", 1))):
            op = (p.get("ops") or ["+"])[i % len(p.get("ops") or ["+"])]
            nm = f"factor_{i}"
            expr = b.binary(s, op, b.ident(s, prev), b.lit(s, p["w"] + i))
            let_nodes.append(b.add_let(s, fname, nm, expr, mechanisms=("4C_static_let", "D_4C_let_binding"), groups=("4A", "4C")))
            prev = nm
        factor_name = prev
    cost_expr = b.binary(s, "*", b.ident(s, "qty"), b.ident(s, factor_name))
    cost = b.add_field(s, fname, "cost", cost_expr, mechanisms=("4A_derived_value",), groups=("4A",), derived=True)
    prev = "cost"
    fields = [qty, price, *let_nodes, cost]
    for i in range(int(p.get("chain", 1))):
        op = (p.get("ops") or ["+"])[(i + 1) % len(p.get("ops") or ["+"])]
        nm = f"c{i}"
        expr = b.binary(s, op, b.ident(s, prev), b.lit(s, p["k"] + i + 1))
        fields.append(b.add_field(s, fname, nm, expr, mechanisms=("4A_derived_value",), groups=("4A",), derived=True))
        prev = nm
    total = b.add_field(s, fname, "total", b.binary(s, "+", b.ident(s, prev), b.lit(s, 1)), mechanisms=("4A_derived_value",), groups=("4A",), derived=True)
    fields.append(total)
    b.add_definition(fscope, fname, "#Item", b.struct(s, fields, mechanisms=("4A_definition",), groups=("4A",)), mechanisms=("4A_definition",), groups=("4A",))
    return s


def _build_box_d01(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> tuple[int, int]:
    bs = b.new_scope(fscope, fname)
    optional = b.add_field(bs, fname, "xs", b.list_expr(bs, [b.ident(bs, "#Item")]), optional=True, mechanisms=("4B_list_basis",), groups=("4B",))
    cs = b.new_scope(bs, fname)
    for_node = b.add_for_clause(cs, bs, b.ident(bs, "xs"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    if str(p.get("filter", "true")) == "true":
        filt = b.lit(cs, True, "bool")
    elif str(p.get("filter")) == "gt0":
        filt = b.binary(cs, ">", b.selector(cs, b.ident(cs, "item"), "qty"), b.lit(cs, 0))
    else:
        filt = b.binary(cs, "==", b.selector(cs, b.ident(cs, "item"), "qty"), b.lit(cs, 1))
    if_node = b.add_if_clause(cs, filt)
    body = b.ident(cs, "item")
    comp = b.add_comprehension(bs, [for_node, if_node], body, mechanisms=("4B_list_comprehension",), groups=("4B",))
    normal = b.add_field(bs, fname, "xs", b.list_expr(bs, [comp]), declare_binding=False, mechanisms=("4B_template",), groups=("4B",))
    total_expr = b.selector(bs, b.index(bs, b.ident(bs, "xs"), b.lit(bs, 0)), "cost")
    total = b.add_field(bs, fname, "total", total_expr, mechanisms=("4A_projection", "D01_4A_x_4B"), groups=("4A", "4B"), derived=True)
    boxst = b.struct(bs, [optional, normal, total], mechanisms=("D01_4A_x_4B",), groups=("4A", "4B"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D01_4A_x_4B",), groups=("4A", "4B"))
    return bs, boxst


def _override_fields(b, scope, fname, p, field, idx=0):
    fields = [field]
    if not p.get("mutation") or idx:
        return fields
    factor = p["k"]
    for i, op in enumerate(p["ops"][:p["chain"]]):
        rhs = i + 1 if p["family"] == "D01" else p["w"] + i
        factor = {"+": factor + rhs, "-": factor - rhs, "*": factor * rhs}[op]
    old = p["v"] * factor
    if p.get("topology") == 3:
        old *= 2
    if not factor or p["v"] == p["w"]:
        raise ValueError("override does not change cost")
    name = "cost" if p["family"] == "D02" else "total"
    stale = b.add_field(scope, fname, name, b.lit(scope, old))
    fields.append(stale)
    cost = next(i for i,n in b.nodes.items() if n.attributes.get("name") == "cost" and n.kind == NodeKind.FIELD)
    b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE,
                 NegativeWitness("STALE_DERIVED_VALUE", stale, (field, cost, stale), "semantic"))
    return fields


def build_d01(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("D", "D01", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    _build_item_def(b, fscope, fname, p)
    _build_box_d01(b, fscope, fname, p)
    for idx in range(max(1, int(p.get("instances", 1)))):
        nm = ["a", "b", "c"][idx]
        os = b.new_scope(fscope, fname)
        qty_s = b.new_scope(os, fname)
        qf = b.add_field(qty_s, fname, "qty", b.lit(qty_s, p["w"] + idx * 3), mechanisms=("4A_external_override",), groups=("4A",))
        elem = b.conjunction(os, [b.ident(os, "#Item"), b.struct(qty_s, [qf], mechanisms=("4A_override_struct",), groups=("4A",))])
        ov = b.add_field(os, fname, "xs", b.list_expr(os, [elem]), mechanisms=("4B_override_list",), groups=("4A", "4B"))
        inst = b.add_field(fscope, fname, nm, b.conjunction(fscope, [b.ident(fscope, "#Box"), b.struct(os, _override_fields(b, os, fname, p, ov, idx), mechanisms=("D01_override",), groups=("4A", "4B"))]), mechanisms=("D01_4A_x_4B",), groups=("4A", "4B"))
        b.observe(inst, ObservationKind.DERIVED_FIELD, (nm, "total"))
        b.observe(inst, ObservationKind.OUTPUT_FIELD, (nm, "xs"))
    b.add_intended("D01_4A_x_4B", "4A_default_recompute", "4B_list_self_ref")
    return b.build()


def build_d02(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("D", "D02", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    _build_item_def(b, fscope, fname, p, with_factor=True)
    for idx in range(max(1, int(p.get("instances", 2)))):
        nm = ["a", "b", "c", "d"][idx]
        os = b.new_scope(fscope, fname)
        qf = b.add_field(os, fname, "qty", b.lit(os, p["w"] + idx * 5), mechanisms=("4A_external_override",), groups=("4A",))
        inst = b.add_field(fscope, fname, nm, b.conjunction(fscope, [b.ident(fscope, "#Item"), b.struct(os, _override_fields(b, os, fname, p, qf, idx), mechanisms=("D02_override",), groups=("4A",))]), mechanisms=("D02_4A_x_4C",), groups=("4A", "4C"))
        b.observe(inst, ObservationKind.DERIVED_FIELD, (nm, "cost"))
        b.observe(inst, ObservationKind.OUTPUT_FIELD, (nm, "qty"))
    b.add_intended("D02_4A_x_4C", "4C_static_let")
    return b.build()


def _build_list_box_d03(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> tuple[int, int]:
    bs = b.new_scope(fscope, fname)
    prefix = 1 + (p["n"] + p["prefix"]) % p["k"]
    values = [p["v"] + i for i in range(prefix)]
    base_vals = [b.lit(bs, v) for v in values + [v + p["k"] for v in values]]
    let_base = b.add_let(bs, fname, "base", b.list_expr(bs, base_vals), mechanisms=("4C_static_let", "D03_4B_x_4C"), groups=("4B", "4C"))
    optional = b.add_field(bs, fname, "xs", b.ident(bs, "base"), optional=True, mechanisms=("4B_list_basis",), groups=("4B",))
    # template: fixed prefix + comprehension with clause let
    list_children: list[int] = [b.lit(bs, v) for v in values]
    cs = b.new_scope(bs, fname)
    for_node = b.add_for_clause(cs, bs, b.ident(bs, "xs"), ["x"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    let_clause = b.add_clause_let(cs, fname, "y", b.binary(cs, "+", b.ident(cs, "x"), b.lit(cs, p["k"])), mechanisms=("4C_clause_let",), groups=("4B", "4C"))
    body = b.ident(cs, "y")
    inclusive = p["filter"] == "true"
    guard = b.binary(cs, "<=" if inclusive else "<", b.ident(cs, "x"), b.lit(cs, p["v"] + prefix - int(inclusive)))
    clauses = [for_node, b.add_if_clause(cs, guard)]
    clauses.append(let_clause)
    comp = b.add_comprehension(bs, clauses, body, mechanisms=("4B_list_comprehension", "D03_4B_x_4C"), groups=("4B", "4C"))
    list_children.append(comp)
    normal = b.add_field(bs, fname, "xs", b.list_expr(bs, list_children), declare_binding=False, mechanisms=("4B_template",), groups=("4B",))
    total_expr = b.index(bs, b.ident(bs, "xs"), b.lit(bs, prefix))
    total = b.add_field(bs, fname, "first", total_expr, mechanisms=("D03_4B_x_4C",), groups=("4B", "4C"), derived=True)
    derived = b.add_field(bs, fname, "derived", b.binary(bs, "+", b.ident(bs, "first"), b.lit(bs, 1)), mechanisms=("D03_4B_x_4C",), groups=("4B", "4C"), derived=True)
    boxst = b.struct(bs, [let_base, optional, normal, total, derived], mechanisms=("D03_4B_x_4C",), groups=("4B", "4C"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D03_4B_x_4C",), groups=("4B", "4C"))
    return bs, boxst


def build_d03(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("D", "D03", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    _build_list_box_d03(b, fscope, fname, p)
    for idx in range(max(1, int(p.get("instances", 1)))):
        nm = ["a", "b", "c"][idx]
        inst = b.add_field(fscope, fname, nm, b.ident(fscope, "#Box"), mechanisms=("D03_4B_x_4C",), groups=("4B", "4C"))
        b.observe(inst, ObservationKind.DERIVED_FIELD, (nm, "derived"))
    b.add_intended("D03_4B_x_4C", "4B_list_self_ref", "4C_static_let")
    return b.build()


# ---------------- D04 six topologies ----------------
def _d04_instance_with_override(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any], idx: int = 0) -> int:
    nm = ["a", "b", "c"][idx]
    os = b.new_scope(fscope, fname)
    qty_s = b.new_scope(os, fname)
    qf = b.add_field(qty_s, fname, "qty", b.lit(qty_s, p["w"] + idx * 7), mechanisms=("4A_external_override",), groups=("4A",))
    elem = b.conjunction(os, [b.ident(os, "#Item"), b.struct(qty_s, [qf], mechanisms=("4A_override_struct",), groups=("4A",))])
    ov = b.add_field(os, fname, "xs", b.list_expr(os, [elem]), mechanisms=("4B_override_list",), groups=("4A", "4B", "4C"))
    return b.add_field(
        fscope,
        fname,
        nm,
        b.conjunction(fscope, [b.ident(fscope, "#Box"), b.struct(os, _override_fields(b, os, fname, p, ov), mechanisms=("D04_override",), groups=("4A", "4B", "4C"))]),
        mechanisms=("D04_4A_x_4B_x_4C",),
        groups=("4A", "4B", "4C"),
    )


def _d04_t0(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> int:
    _build_item_def(b, fscope, fname, p)
    bs = b.new_scope(fscope, fname)
    let_base = b.add_let(bs, fname, "base", b.list_expr(bs, [b.ident(bs, "#Item")]), mechanisms=("4C_static_let", "D04_4C_let"), groups=("4A", "4C"))
    optional = b.add_field(bs, fname, "xs", b.ident(bs, "base"), optional=True, mechanisms=("4B_list_basis", "D04_4B_basis"), groups=("4B", "4C"))
    cs = b.new_scope(bs, fname)
    for_node = b.add_for_clause(cs, bs, b.ident(bs, "xs"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension", "D04_4B_comp"), groups=("4B",))
    let_clause = b.add_clause_let(cs, fname, "current", b.ident(cs, "item"), mechanisms=("4C_clause_let", "D04_4C_clause_let"), groups=("4B", "4C"))
    body = b.ident(cs, "current")
    comp = b.add_comprehension(bs, [for_node, let_clause], body, mechanisms=("4B_list_comprehension", "D04_4B_comp"), groups=("4B", "4C"))
    normal = b.add_field(bs, fname, "xs", b.list_expr(bs, [comp]), declare_binding=False, mechanisms=("4B_template",), groups=("4B",))
    total = b.add_field(bs, fname, "total", b.selector(bs, b.index(bs, b.ident(bs, "xs"), b.lit(bs, 0)), "cost"), mechanisms=("4A_projection", "D04_4A_projection"), groups=("4A", "4B"), derived=True)
    boxst = b.struct(bs, [let_base, optional, normal, total], mechanisms=("D04_t0",), groups=("4A", "4B", "4C"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D04_t0",), groups=("4A", "4B", "4C"))
    inst = _d04_instance_with_override(b, fscope, fname, p, 0)
    b.observe(inst, ObservationKind.DERIVED_FIELD, ("a", "total"))
    b.observe(inst, ObservationKind.OUTPUT_FIELD, ("a", "xs"))
    return inst


def _d04_t1(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> int:
    _build_item_def(b, fscope, fname, p)
    bs = b.new_scope(fscope, fname)
    let_base = b.add_let(bs, fname, "base", b.list_expr(bs, [b.ident(bs, "#Item")]), mechanisms=("4C_static_let", "D04_4C_let"), groups=("4A", "4C"))
    branch = b.new_scope(bs, fname)
    let_active = b.add_let(branch, fname, "active", b.ident(branch, "base"), mechanisms=("4C_static_let", "D04_4C_activation"), groups=("4C",))
    optional = b.add_field(branch, fname, "xs", b.ident(branch, "active"), optional=True, mechanisms=("4B_list_basis", "D04_4B_activation"), groups=("4B", "4C"))
    cs = b.new_scope(branch, fname)
    for_node = b.add_for_clause(cs, branch, b.ident(branch, "xs"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    let_cur = b.add_clause_let(cs, fname, "current", b.ident(cs, "item"), mechanisms=("4C_clause_let",), groups=("4B", "4C"))
    comp = b.add_comprehension(branch, [for_node, let_cur], b.ident(cs, "current"), mechanisms=("4B_list_comprehension",), groups=("4B", "4C"))
    normal = b.add_field(branch, fname, "xs", b.list_expr(branch, [comp]), declare_binding=False, mechanisms=("4B_template",), groups=("4B",))
    total = b.add_field(branch, fname, "total", b.selector(branch, b.index(branch, b.ident(branch, "xs"), b.lit(branch, 0)), "cost"), mechanisms=("4A_projection",), groups=("4A", "4B"), derived=True)
    cond = b.conditional(bs, b.lit(bs, True, "bool"), [let_active, optional, normal, total])
    boxst = b.struct(bs, [let_base, cond], mechanisms=("D04_t1_condition_activation",), groups=("4A", "4B", "4C"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D04_t1_condition_activation",), groups=("4A", "4B", "4C"))
    inst = _d04_instance_with_override(b, fscope, fname, p)
    b.observe(inst, ObservationKind.DERIVED_FIELD, ("a", "total"))
    b.observe(inst, ObservationKind.OUTPUT_FIELD, ("a", "xs"))
    return inst


def _d04_t2(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> int:
    _build_item_def(b, fscope, fname, p)
    bs = b.new_scope(fscope, fname)
    optional = b.add_field(bs, fname, "xs", b.list_expr(bs, [b.ident(bs, "#Item")]), optional=True, mechanisms=("4B_list_basis", "D04_4B_basis"), groups=("4B",))
    cs = b.new_scope(bs, fname)
    for_node = b.add_for_clause(cs, bs, b.ident(bs, "xs"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    comp = b.add_comprehension(bs, [for_node], b.ident(cs, "item"), mechanisms=("4B_list_comprehension", "D04_4B_comp"), groups=("4B",))
    # Project the element passed through the alias.
    normal = b.add_field(bs, fname, "xs", b.list_expr(bs, [comp]), declare_binding=False, mechanisms=("4B_template_position",), groups=("4B",))
    total = b.add_field(bs, fname, "total", b.selector(bs, b.index(bs, b.ident(bs, "xs"), b.lit(bs, 0)), "cost"), mechanisms=("4A_projection",), groups=("4A", "4B"), derived=True)
    boxst = b.struct(bs, [optional, normal, total], mechanisms=("D04_t2",), groups=("4A", "4B"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D04_t2",), groups=("4A", "4B"))
    # alias projection at top-level
    os = b.new_scope(fscope, fname)
    qty_s = b.new_scope(os, fname)
    qf = b.add_field(qty_s, fname, "qty", b.lit(qty_s, p["w"]), mechanisms=("4A_external_override",), groups=("4A",))
    elem = b.conjunction(os, [b.ident(os, "#Item"), b.struct(qty_s, [qf])])
    ov = b.add_field(os, fname, "xs", b.list_expr(os, [elem]), mechanisms=("4B_override_list",), groups=("4A", "4B"))
    conj = b.conjunction(fscope, [b.ident(fscope, "#Box"), b.struct(os, _override_fields(b, os, fname, p, ov), mechanisms=("D04_override",), groups=("4B",))])
    alias_node = b.expr_alias(fscope, "A", conj, file_id=fname)
    b.tag(alias_node, "D04_4C_alias", "4C")
    a = b.add_field(fscope, fname, "a", alias_node, mechanisms=("D04_t2",), groups=("4A", "4B", "4C"))
    bproj = b.add_field(fscope, fname, "b", b.selector(fscope, b.ident(fscope, "A"), "total"), mechanisms=("4A_projection", "D04_4C_alias_projection"), groups=("4A", "4B", "4C"), derived=True)
    b.observe(a, ObservationKind.OUTPUT_FIELD, ("a", "xs"))
    b.observe(bproj, ObservationKind.DERIVED_FIELD, ("b",))
    return bproj


def _d04_t3(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> int:
    _build_item_def(b, fscope, fname, p)
    bs = b.new_scope(fscope, fname)
    let_base = b.add_let(bs, fname, "base", b.list_expr(bs, [b.ident(bs, "#Item")]), mechanisms=("4C_static_let", "D04_4C_outer_let"), groups=("4A", "4C"))
    optional = b.add_field(bs, fname, "xs", b.ident(bs, "base"), optional=True, mechanisms=("4B_list_basis",), groups=("4B",))
    cs = b.new_scope(bs, fname)
    for_node = b.add_for_clause(cs, bs, b.ident(bs, "xs"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    comp = b.add_comprehension(bs, [for_node], b.ident(cs, "item"), mechanisms=("4B_list_comprehension", "D04_4B_outer_comp"), groups=("4B",))
    normal = b.add_field(bs, fname, "xs", b.list_expr(bs, [comp]), declare_binding=False, mechanisms=("4B_template",), groups=("4B",))
    # nested shadowing scope
    ws = b.new_scope(bs, fname)
    inner_base = b.add_let(ws, fname, "base", b.list_expr(ws, [b.ident(ws, "#Item")]), mechanisms=("4C_static_let", "D04_4C_shadow_let"), groups=("4A", "4C"))
    inner_opt = b.add_field(ws, fname, "ys", b.ident(ws, "base"), optional=True, mechanisms=("4B_list_basis",), groups=("4B",))
    cws = b.new_scope(ws, fname)
    f2 = b.add_for_clause(cws, ws, b.ident(ws, "ys"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    comp2 = b.add_comprehension(ws, [f2], b.ident(cws, "item"), mechanisms=("4B_list_comprehension", "D04_4B_shadow_comp"), groups=("4B",))
    inner_normal = b.add_field(ws, fname, "ys", b.list_expr(ws, [comp2]), declare_binding=False, mechanisms=("4B_template",), groups=("4B",))
    inner_total = b.add_field(ws, fname, "total", b.selector(ws, b.index(ws, b.ident(ws, "ys"), b.lit(ws, 0)), "cost"), mechanisms=("4A_projection", "D04_4A_shadow_projection"), groups=("4A", "4B"), derived=True)
    wrap = b.add_field(bs, fname, "wrap", b.struct(ws, [inner_base, inner_opt, inner_normal, inner_total], mechanisms=("D04_t3_shadow",), groups=("4A", "4B", "4C")), mechanisms=("D04_t3_shadow",), groups=("4A", "4B", "4C"))
    combined = b.binary(bs, "+", b.selector(bs, b.ident(bs, "wrap"), "total"),
                        b.selector(bs, b.index(bs, b.ident(bs, "xs"), b.lit(bs, 0)), "cost"))
    total = b.add_field(bs, fname, "total", combined)
    boxst = b.struct(bs, [let_base, optional, normal, wrap, total], mechanisms=("D04_t3",), groups=("4A", "4B", "4C"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D04_t3",), groups=("4A", "4B", "4C"))
    inst = _d04_instance_with_override(b, fscope, fname, p, 0)
    b.observe(inst, ObservationKind.DERIVED_FIELD, ("a", "total"))
    b.observe(inst, ObservationKind.OUTPUT_FIELD, ("a", "xs"))
    return inst


def _d04_t4(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> int:
    _build_item_def(b, fscope, fname, p)
    bs = b.new_scope(fscope, fname)
    let_base = b.add_let(bs, fname, "base", b.list_expr(bs, [b.ident(bs, "#Item")]), mechanisms=("4C_static_let",), groups=("4A", "4C"))
    optional = b.add_field(bs, fname, "xs", b.ident(bs, "base"), optional=True, mechanisms=("4B_list_basis",), groups=("4B",))
    cs = b.new_scope(bs, fname)
    for_node = b.add_for_clause(cs, bs, b.ident(bs, "xs"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    cond = b.binary(cs, ">", b.selector(cs, b.ident(cs, "item"), "qty"), b.lit(cs, 0))
    if_node = b.add_if_clause(cs, cond)
    comp = b.add_comprehension(bs, [for_node, if_node], b.ident(cs, "item"), mechanisms=("4B_filter_output",), groups=("4B",))
    normal = b.add_field(bs, fname, "xs", b.list_expr(bs, [comp]), declare_binding=False, mechanisms=("4B_fixed_prefix",), groups=("4B",))
    total = b.add_field(bs, fname, "total", b.selector(bs, b.index(bs, b.ident(bs, "xs"), b.lit(bs, 0)), "cost"), mechanisms=("4A_projection",), groups=("4A", "4B"), derived=True)
    boxst = b.struct(bs, [let_base, optional, normal, total], mechanisms=("D04_t4",), groups=("4A", "4B", "4C"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D04_t4",), groups=("4A", "4B", "4C"))
    inst = _d04_instance_with_override(b, fscope, fname, p, 0)
    b.observe(inst, ObservationKind.DERIVED_FIELD, ("a", "total"))
    b.observe(inst, ObservationKind.OUTPUT_FIELD, ("a", "xs"))
    return inst


def _d04_t5(b: CaseBuilder, fscope: int, fname: str, p: dict[str, Any]) -> int:
    _build_item_def(b, fscope, fname, p)
    bs = b.new_scope(fscope, fname)
    let_base = b.add_let(bs, fname, "base", b.list_expr(bs, [b.ident(bs, "#Item")]), mechanisms=("4C_static_let",), groups=("4A", "4C"))
    optional = b.add_field(bs, fname, "xs", b.ident(bs, "base"), optional=True, mechanisms=("4B_list_basis",), groups=("4B",))
    cs = b.new_scope(bs, fname)
    for_node = b.add_for_clause(cs, bs, b.ident(bs, "xs"), ["item"], file_id=fname, mechanisms=("4B_list_comprehension",), groups=("4B",))
    let_cur = b.add_clause_let(cs, fname, "current", b.ident(cs, "item"), mechanisms=("4C_clause_let",), groups=("4B", "4C"))
    comp = b.add_comprehension(bs, [for_node, let_cur], b.ident(cs, "current"), mechanisms=("4B_list_comprehension",), groups=("4B", "4C"))
    normal = b.add_field(bs, fname, "xs", b.list_expr(bs, [comp]), declare_binding=False, mechanisms=("4B_template",), groups=("4B",))
    total = b.add_field(bs, fname, "total", b.selector(bs, b.index(bs, b.ident(bs, "xs"), b.lit(bs, 0)), "cost"), mechanisms=("4A_projection",), groups=("4A", "4B"), derived=True)
    # static reference survives in an unexecuted branch
    keep = b.add_let(bs, fname, "keep", b.ident(bs, "base"), mechanisms=("4C_static_let", "D04_static_usage"), groups=("4C",))
    branch = b.new_scope(bs, fname)
    branch_field = b.add_field(branch, fname, "tag", b.ident(branch, "keep"), mechanisms=("D04_static_usage",), groups=("4C", "4B"))
    cond_node = b.conditional(bs, b.lit(bs, False, "bool"), [branch_field])
    boxst = b.struct(bs, [let_base, optional, normal, total, keep, cond_node], mechanisms=("D04_t5",), groups=("4A", "4B", "4C"))
    b.add_definition(fscope, fname, "#Box", boxst, mechanisms=("D04_t5",), groups=("4A", "4B", "4C"))
    inst = _d04_instance_with_override(b, fscope, fname, p)
    b.observe(inst, ObservationKind.DERIVED_FIELD, ("a", "total"))
    b.observe(inst, ObservationKind.OUTPUT_FIELD, ("a", "xs"))
    return inst


def build_d04(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("D", "D04", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    topo = int(p.get("topology", 0))
    if topo == 0:
        _d04_t0(b, fscope, fname, p)
    elif topo == 1:
        _d04_t1(b, fscope, fname, p)
    elif topo == 2:
        _d04_t2(b, fscope, fname, p)
    elif topo == 3:
        _d04_t3(b, fscope, fname, p)
    elif topo == 4:
        _d04_t4(b, fscope, fname, p)
    else:
        _d04_t5(b, fscope, fname, p)
    b.add_intended("D04_4A_x_4B_x_4C", "4A_default_recompute", "4B_list_self_ref", "4C_static_let")
    return b.build()


BUILDERS = {
    "D01": build_d01,
    "D02": build_d02,
    "D03": build_d03,
    "D04": build_d04,
}
