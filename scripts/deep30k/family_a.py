"""Graph-first 4A family generators (A01-A10)."""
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


def _common_params(rng: Any, tier: str) -> dict[str, Any]:
    return {
        "v": rng.randint(1, 100000),
        "k": rng.randint(2, 19),
        "w": rng.randint(1, 100000),
        "a0": rng.randint(1, 100000),
        "a1": rng.randint(1, 100000),
        "n": rng.randint(2, 5),
        "chain": rng.randint(1, 3),
        "ops": [rng.choice(["+", "-", "*"]) for _ in range(3)],
        "tier": tier,
    }


def propose_recipe(family: str, rng: Any, target_tier: str, slot: int, attempt: int) -> dict[str, Any]:
    p = _common_params(rng, target_tier)
    if family == "A01":
        p["template"] = rng.randrange(2)
        p["instances"] = rng.randint(1, 3)
        p["split"] = rng.randint(1, 3)
    elif family == "A02":
        p["template"] = rng.randrange(2)
        p["instances"] = rng.randint(2, 4)
        p["letn"] = rng.randint(1, 2)
        p["derived"] = rng.randint(1, 2)
        p["cost_op"] = rng.choice(["mul", "mul_add", "add_mul"])
    elif family == "A03":
        p["template"] = rng.randrange(2)
        p["nb"] = rng.randint(2, 3)
        p["chain"] = rng.randint(1, 3)
        p["style"] = rng.choice(["left", "mul", "right"])
        p["split_local"] = rng.randrange(2)
    elif family == "A04":
        p["template"] = rng.randrange(3)
        p["list_len"] = rng.randint(2, 4)
        p["index"] = rng.randint(0, 2)
        p["depth"] = rng.randint(1, 2)
        p["projs"] = rng.choice(["all", "sel_idx", "sel_slice", "idx_slice"])
        p["nidx"] = rng.randint(1, 2)
        p["nslices"] = rng.randint(1, 2)
    elif family == "A05":
        p["template"] = rng.randrange(2)
        p["pattern"] = rng.choice(["int", "struct"])
        p["pfields"] = rng.randint(1, 2)
        p["chain"] = rng.randint(1, 2)
        p["req"] = rng.randint(1, 2)
        p["instances"] = rng.randint(1, 2)
    elif family == "A06":
        p["template"] = rng.randrange(3)
        p["nested"] = rng.randint(1, 3)
        p["fields"] = rng.randint(2, 5)
        p["nopen"] = rng.randint(1, 4)
        p["ofields"] = rng.randint(1, 4)
        p["open_derived"] = rng.randrange(2)
        p["open_op"] = rng.choice(["+", "*", "-"])
        p["neg_extra"] = rng.randint(1, 2)
    elif family == "A07":
        p["template"] = rng.randrange(3)
        p["arms"] = rng.randint(2, 5)
        p["fields"] = rng.randint(1, 3)
        p["depth"] = rng.randint(1, 2)
        p["tag"] = rng.choice(["a", "b", "c", "d"])
    elif family == "A08":
        p["template"] = rng.randrange(3)
        p["list_len"] = rng.randint(2, 5)
        p["lo"] = rng.randint(0, 2)
        p["hi"] = rng.randint(2, 4)
        p["nidx"] = rng.randint(1, 2)
        p["nslices"] = rng.randint(1, 2)
    elif family == "A09":
        p["template"] = rng.randrange(4)
        p["list_len"] = rng.randint(1, 4)
        p["cond"] = rng.choice(["true", "false"])
        p["filt"] = rng.choice(["gt0", "eq1", "true", "lt0"])
        p["body"] = rng.choice(["x", "add", "mul"])
        p["depth"] = rng.randint(1, 2)
    elif family == "A10":
        p["template"] = rng.randrange(4)
        p["depth"] = rng.randint(1, 4)
        p["kind"] = rng.choice(["value", "type", "list"])
        p["wrap"] = rng.choice(["struct", "list", "conj", "list2"])
        p["tag"] = rng.choice(["n", "m", "p", "q"])
    else:
        raise ValueError(family)
    p["family"] = family
    return p


def _build_main(b: CaseBuilder, group: str, family: str) -> tuple[str, int, int]:
    name, fscope, root = b.add_file("main.cue")
    return name, fscope, root


def _tag(b: CaseBuilder, nid: int, mechanism: str, group: str = "4A") -> None:
    b.tag(nid, mechanism, group)


def build_a01(p: dict[str, Any]) -> SemanticCase:
    tier = p.get("tier", "deep")
    b = CaseBuilder("A", "A01", recipe=p, target_tier=tier)
    fname, fscope, root = _build_main(b, "A", "A01")
    s = b.new_scope(fscope, fname)
    int_t = b.builtin_type(s, "int")
    qty_val = b.default_arm(s, b.lit(s, p["v"]))
    qty_dis = b.disjunction(s, [qty_val, int_t])
    qty = b.add_field(s, fname, "qty", qty_dis, mechanisms=("A01_default_recompute", "4A_default_recompute"), groups=("4A",))
    _tag(b, qty_val, "A01_default_recompute")
    _tag(b, qty, "A01_default_recompute")
    price = b.add_field(s, fname, "price", b.lit(s, p["k"]), mechanisms=("4A_support",), groups=("4A",))
    prev_name = "qty"
    prev_node = qty
    derived_fields: list[int] = []
    ops = list(p.get("ops") or ["+"])
    for i in range(max(1, int(p.get("chain", 1)))):
        op = ops[i % len(ops)]
        rhs_ident = b.ident(s, "price")
        expr = b.binary(s, op, b.ident(s, "qty"), rhs_ident if op in ("+", "-") else b.ident(s, "price"))
        f = b.add_field(
            s,
            fname,
            f"cost_{i}" if i else "cost",
            expr,
            mechanisms=("A01_derived_recompute", "4A_derived_value"),
            groups=("4A",),
            derived=True,
        )
        _tag(b, expr, "A01_derived_recompute")
        derived_fields.append(f)
    cost_total = derived_fields[-1]
    # Optional true downstream derived field using the last derived value.
    expr_total = b.binary(s, "+", b.ident(s, "cost" if len(derived_fields) == 1 else f"cost_{len(derived_fields)-1}"), b.lit(s, p["w"]))
    total = b.add_field(
        s,
        fname,
        "total",
        expr_total,
        mechanisms=("A01_derived_recompute", "4A_derived_value"),
        groups=("4A",),
        derived=True,
    )
    _tag(b, expr_total, "A01_derived_recompute")
    st = b.struct(s, [qty, price, *derived_fields, total], mechanisms=("A01_struct",), groups=("4A",))
    item_def = b.add_definition(fscope, fname, "#Item", st, mechanisms=("A01_definition",), groups=("4A",))
    _tag(b, item_def, "A01_default_recompute", "4A")
    inst_count = max(1, int(p.get("instances", 1)))
    roots: list[int] = []
    for idx in range(inst_count):
        name = ["a", "b", "c", "d"][idx]
        os_scope = b.new_scope(fscope, fname)
        ov = b.add_field(os_scope, fname, "qty", b.lit(os_scope, p["a0"] + idx * 7), mechanisms=("4A_external_override",), groups=("4A",))
        ov_struct = b.struct(os_scope, [ov], mechanisms=("A01_override_struct",), groups=("4A",))
        conj = b.conjunction(fscope, [b.ident(fscope, "#Item"), ov_struct])
        _tag(b, conj, "A01_default_recompute")
        inst = b.add_field(fscope, fname, name, conj, mechanisms=("A01_instance",), groups=("4A",))
        roots.append(inst)
        b.observe(inst, ObservationKind.DERIVED_FIELD, (name, "total"))
    b.add_intended("A01_default_recompute", "4A_default_recompute", "4A_derived_value")
    return b.build()


def build_a02(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A02", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A02")
    s = b.new_scope(fscope, fname)
    qty = b.add_field(s, fname, "qty", b.disjunction(s, [b.default_arm(s, b.lit(s, p["v"])), b.builtin_type(s, "int")]), mechanisms=("A02_multi_instance_lexical",), groups=("4A",))
    price = b.add_field(s, fname, "price", b.lit(s, p["k"]), mechanisms=("4A_support",), groups=("4A",))
    let_n = int(p.get("letn", 1))
    factor = b.add_let(s, fname, "factor", b.ident(s, "price"), mechanisms=("A02_let_binding", "4C_static_let"), groups=("4A", "4C"))
    decls = [qty, price, factor]
    last_let = "factor"
    if let_n >= 2:
        scale = b.add_let(s, fname, "scale", b.binary(s, "+", b.ident(s, "factor"), b.lit(s, p["k"])), mechanisms=("A02_let_binding",), groups=("4A", "4C"))
        decls.append(scale)
        last_let = "scale"
    op = str(p.get("cost_op", "mul"))
    qref = b.ident(s, "qty")
    lref = b.ident(s, last_let)
    if op == "mul":
        cost_expr = b.binary(s, "*", qref, lref)
    elif op == "mul_add":
        cost_expr = b.binary(s, "+", b.binary(s, "*", b.ident(s, "qty"), b.ident(s, last_let)), b.lit(s, p["w"]))
    else:
        cost_expr = b.binary(s, "*", b.binary(s, "+", b.ident(s, "qty"), b.lit(s, p["k"])), b.ident(s, last_let))
    cost = b.add_field(s, fname, "cost", cost_expr, mechanisms=("A02_derived_cost",), groups=("4A",), derived=True)
    decls.append(cost)
    last_derived = "cost"
    if int(p.get("derived", 1)) >= 2:
        tax_expr = b.binary(s, "+", b.ident(s, "cost"), b.lit(s, p["w"]))
        tax = b.add_field(s, fname, "tax", tax_expr, mechanisms=("A02_derived_cost",), groups=("4A",), derived=True)
        decls.append(tax)
        last_derived = "tax"
    st = b.struct(s, decls, mechanisms=("A02_struct",), groups=("4A",))
    b.add_definition(fscope, fname, "#Item", st, mechanisms=("A02_definition",), groups=("4A",))
    names = ["a", "b", "c", "d"]
    tmpl = int(p.get("template", 0))
    for idx in range(int(p.get("instances", 2))):
        nm = names[idx]
        os_scope = b.new_scope(fscope, fname)
        ov = b.add_field(os_scope, fname, "qty", b.lit(os_scope, p["a0"] + idx * 11), mechanisms=("4A_external_override",), groups=("4A",))
        odecls = [ov]
        ov_struct = b.struct(os_scope, odecls, mechanisms=("A02_override_struct",), groups=("4A",))
        val = b.conjunction(fscope, [b.ident(fscope, "#Item"), ov_struct])
        inst = b.add_field(fscope, fname, nm, val, mechanisms=("A02_instance",), groups=("4A",))
        b.observe(inst, ObservationKind.DERIVED_FIELD, (nm, last_derived))
    b.tag(s, "A02_multi_instance_lexical", "4A")
    b.add_intended("A02_multi_instance_lexical")
    return b.build()


def build_a03(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A03", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A03")
    nb = int(p.get("nb", 2))
    base_names = ["x", "y"] + (["q"] if nb >= 3 else [])
    sb = b.new_scope(fscope, fname)
    base_fields = [b.add_field(sb, fname, nm, b.builtin_type(sb, "int"), mechanisms=("A03_base_field",), groups=("4A",)) for nm in base_names]
    base_struct = b.struct(sb, [*base_fields, b.list_tail(sb, open_struct=True)], mechanisms=("A03_definition",), groups=("4A",))
    b.add_definition(fscope, fname, "#Base", base_struct, mechanisms=("A03_definition",), groups=("4A",))
    se = b.new_scope(fscope, fname)
    zfield = b.add_field(se, fname, "z", b.builtin_type(se, "int"), mechanisms=("A03_extra_def",), groups=("4A",))
    extra_struct = b.struct(se, [zfield, b.list_tail(se, open_struct=True)], mechanisms=("A03_definition",), groups=("4A",))
    b.add_definition(fscope, fname, "#Extra", extra_struct, mechanisms=("A03_definition",), groups=("4A",))
    si = b.new_scope(fscope, fname)
    override_names = [*base_names, "z"]
    override_fields = []
    for nm in override_names:
        if nm == "z":
            lit_val = p["w"]
        elif nm == "q":
            lit_val = p["k"]
        elif nm == "y":
            lit_val = p["a1"]
        else:
            lit_val = p["a0"]
        override_fields.append(b.add_field(si, fname, nm, b.lit(si, lit_val), mechanisms=("4A_override",), groups=("4A",)))
    style = str(p.get("style", "left"))
    chain = int(p.get("chain", 1))
    terms = override_names[1:]
    sum_name = "sum"
    sumf = None
    sum_fields: list[int] = []
    if style == "right":
        def right_fold(names, idx):
            if idx >= len(names) - 1:
                return b.ident(si, names[idx])
            return b.binary(si, "+", b.ident(si, names[idx]), right_fold(names, idx + 1))
        names = override_names[: min(len(override_names), chain + 1)]
        sumf = b.add_field(si, fname, "sum", right_fold(names, 0), mechanisms=("A03_duplicate_conjunction",), groups=("4A",), derived=True)
        sum_fields.append(sumf)
    else:
        op = "*" if style == "mul" else "+"
        expr = b.ident(si, "x")
        for i in range(chain):
            expr = b.binary(si, op, expr, b.ident(si, terms[i % len(terms)]))
            nm = "sum" if i == 0 else f"sum_{i}"
            sumf = b.add_field(si, fname, nm, expr, mechanisms=("A03_duplicate_conjunction",), groups=("4A",), derived=True)
            sum_fields.append(sumf)
            sum_name = nm
            expr = b.ident(si, nm)
    local_struct = b.struct(si, [*override_fields, *sum_fields], mechanisms=("A03_local_struct",), groups=("4A",))
    if int(p.get("split_local", 0)) == 1:
        b.add_definition(fscope, fname, "#Override", local_struct, mechanisms=("A03_local_struct",), groups=("4A",))
        item_val = b.conjunction(fscope, [b.ident(fscope, "#Base"), b.ident(fscope, "#Extra"), b.ident(fscope, "#Override")])
    else:
        item_val = b.conjunction(fscope, [b.ident(fscope, "#Base"), b.ident(fscope, "#Extra"), local_struct])
    _tag(b, item_val, "A03_duplicate_conjunction")
    item_def = b.add_definition(fscope, fname, "#Item", item_val, mechanisms=("A03_duplicate_conjunction",), groups=("4A",))
    if p.get("template") == 1:
        sw = b.new_scope(fscope, fname)
        emb = b.embed(sw, b.ident(sw, "#Base"))
        zz = b.add_field(sw, fname, "z2", b.lit(sw, p["w"]), mechanisms=("A03_embedded_struct",), groups=("4A",))
        concrete = [b.add_field(sw, fname, name, b.lit(sw, p["v"] + i)) for i, name in enumerate(base_names)]
        wrap_struct = b.struct(sw, [emb, zz, *concrete], mechanisms=("A03_embed",), groups=("4A",))
        b.add_definition(fscope, fname, "#Wrap", wrap_struct, mechanisms=("A03_embed",), groups=("4A",))
    a = b.add_field(fscope, fname, "a", b.ident(fscope, "#Item"), mechanisms=("A03_instance",), groups=("4A",))
    b.observe(a, ObservationKind.DERIVED_FIELD, ("a", sum_name))
    if p.get("template") == 1:
        wobs = b.add_field(fscope, fname, "w", b.ident(fscope, "#Wrap"), mechanisms=("A03_instance",), groups=("4A",))
        b.observe(wobs, ObservationKind.OUTPUT_FIELD, ("w",))
    b.add_intended("A03_duplicate_conjunction_embed")
    b.tag(item_def, "A03_duplicate_conjunction_embed", "4A")
    return b.build()


def build_a04(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A04", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A04")
    us = b.new_scope(fscope, fname)
    depth = int(p.get("depth", 1))
    cs = b.new_scope(us, fname)
    if depth >= 2:
        gs = b.new_scope(us, fname)
        gx = b.add_field(gs, fname, "x", b.lit(gs, p["w"]), mechanisms=("A04_selector_index_projection",), groups=("4A",))
        gy = b.add_field(gs, fname, "y", b.lit(gs, p["v"] + 3), mechanisms=("A04_nested_struct",), groups=("4A",))
        gstruct = b.struct(gs, [gx, gy], mechanisms=("A04_nested_struct",), groups=("4A",))
        cg = b.add_field(cs, fname, "g", gstruct, mechanisms=("A04_nested_struct",), groups=("4A",))
        cy = b.add_field(cs, fname, "y", b.lit(cs, p["w"]), mechanisms=("A04_selector_index_projection",), groups=("4A",))
        child_fields = [cg, cy]
    else:
        cx = b.add_field(cs, fname, "x", b.lit(cs, p["v"]), mechanisms=("A04_selector_index_projection",), groups=("4A",))
        cy = b.add_field(cs, fname, "y", b.lit(cs, p["w"]), mechanisms=("A04_selector_index_projection",), groups=("4A",))
        child_fields = [cx, cy]
    child_struct = b.struct(cs, child_fields, mechanisms=("A04_nested_struct",), groups=("4A",))
    child_f = b.add_field(us, fname, "child", child_struct, mechanisms=("A04_nested_struct",), groups=("4A",))
    n = int(p.get("list_len", 3))
    elems = [b.lit(us, p["v"] + i) for i in range(n)]
    if p.get("template") == 2:
        es = b.new_scope(us, fname)
        ef = b.add_field(es, fname, "k", b.lit(es, p["w"]), mechanisms=("A04_nested_struct",), groups=("4A",))
        elems[-1] = b.struct(es, [ef], mechanisms=("A04_struct_element",), groups=("4A",))
    items_list = b.list_expr(us, elems)
    items_f = b.add_field(us, fname, "items", items_list, mechanisms=("A04_list",), groups=("4A",))
    ustruct = b.struct(us, [child_f, items_f], mechanisms=("A04_struct",), groups=("4A",))
    u = b.add_field(fscope, fname, "u", ustruct, mechanisms=("A04_selector_index_projection",), groups=("4A",))
    projs = str(p.get("projs", "all"))
    sel_items = b.selector(fscope, b.ident(fscope, "u"), "items")
    if projs in ("all", "sel_idx", "sel_slice"):
        sel = b.selector(fscope, b.ident(fscope, "u"), "child")
        if depth >= 2:
            sel = b.selector(fscope, sel, "g")
        sel2 = b.selector(fscope, sel, "x")
        p_field = b.add_field(fscope, fname, "proj", sel2, mechanisms=("A04_selector_projection",), groups=("4A",), derived=True)
        b.observe(p_field, ObservationKind.DERIVED_FIELD, ("proj",))
    if projs in ("all", "sel_idx", "idx_slice"):
        idx_items = b.index(fscope, sel_items, b.lit(fscope, int(p.get("index", 0)) % n))
        q_field = b.add_field(fscope, fname, "item_at", idx_items, mechanisms=("A04_index_projection",), groups=("4A",), derived=True)
        b.observe(q_field, ObservationKind.DERIVED_FIELD, ("item_at",))
        for j in range(1, int(p.get("nidx", 1))):
            extra_idx = b.add_field(fscope, fname, f"item_at_{j}", b.index(fscope, sel_items, b.lit(fscope, (int(p.get("index", 0)) + j) % n)), mechanisms=("A04_index_projection",), groups=("4A",), derived=True)
            b.observe(extra_idx, ObservationKind.DERIVED_FIELD, (f"item_at_{j}",))
    if projs in ("all", "sel_slice", "idx_slice"):
        sl = b.slice(fscope, sel_items, b.lit(fscope, 0), b.lit(fscope, min(2, n)))
        s_field = b.add_field(fscope, fname, "prefix", sl, mechanisms=("A04_slice_projection",), groups=("4A",), derived=True)
        b.observe(s_field, ObservationKind.DERIVED_FIELD, ("prefix",))
        for j in range(1, int(p.get("nslices", 1))):
            lo2 = min(j, n - 1)
            extra_sl = b.add_field(fscope, fname, f"prefix_{j}", b.slice(fscope, sel_items, b.lit(fscope, lo2), b.lit(fscope, n)), mechanisms=("A04_slice_projection",), groups=("4A",), derived=True)
            b.observe(extra_sl, ObservationKind.DERIVED_FIELD, (f"prefix_{j}",))
    b.add_intended("A04_selector_index_projection")
    return b.build()


def build_a05(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A05", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A05")
    s = b.new_scope(fscope, fname)
    a_val = b.disjunction(s, [b.default_arm(s, b.lit(s, p["v"])), b.builtin_type(s, "int")])
    af = b.add_field(s, fname, "a", a_val, mechanisms=("A05_optional_required_pattern",), groups=("4A",))
    decls = [af]
    prev = "a"
    for i in range(int(p.get("chain", 1))):
        nm = "b" if i == 0 else f"b_{i}"
        bf = b.add_field(s, fname, nm, b.binary(s, "+", b.ident(s, prev), b.lit(s, 1 + i)), optional=True, mechanisms=("A05_optional",), groups=("4A",), derived=True)
        decls.append(bf)
        prev = nm
    req_names = ["c"] + (["d"] if int(p.get("req", 1)) >= 2 else [])
    for nm in req_names:
        cf = b.reserve()
        b.finish_field(cf, s, nm, b.builtin_type(s, "int"), required=True, mechanisms=("A05_required",), groups=("4A",))
        b.declare_binding(s, nm, BindingKind.FIELD, cf, fname)
        decls.append(cf)
    st = b.struct(s, decls, mechanisms=("A05_struct",), groups=("4A",))
    b.add_definition(fscope, fname, "#Item", st, mechanisms=("A05_definition",), groups=("4A",))
    ps = b.new_scope(fscope, fname)
    p_scope = b.new_scope(ps, fname)
    pid = b.reserve()
    b.declare_binding(p_scope, "K", BindingKind.PATTERN_ALIAS, pid, fname, value_type="string")
    if p.get("pattern") == "int":
        pval = b.builtin_type(p_scope, "int")
    else:
        s2 = b.new_scope(p_scope, fname)
        pdecls = [b.add_field(s2, fname, "key", b.ident(s2, "K"), mechanisms=("A05_pattern_alias",), groups=("4A",))]
        if int(p.get("pfields", 1)) >= 2:
            pdecls.append(b.add_field(s2, fname, "extra", b.lit(s2, p["w"]), mechanisms=("A05_pattern_alias",), groups=("4A",)))
        pval = b.struct(s2, pdecls, mechanisms=("A05_pattern_struct",), groups=("4A",))
    b.put(pid, NodeKind.PATTERN_FIELD, ps, (pval,), alias_name="K", pattern_type="string", mechanisms=("A05_pattern_alias",), semantic_groups=("4A",))
    pfield = b.add_field(fscope, fname, "p", b.struct(ps, [pid], mechanisms=("A05_pattern_alias",), groups=("4A",)), mechanisms=("A05_pattern_alias",), groups=("4A",))
    for idx in range(int(p.get("instances", 1))):
        nm = "a" if idx == 0 else "b"
        os_scope = b.new_scope(fscope, fname)
        odecls = []
        for j, rn in enumerate(req_names):
            odecls.append(b.add_field(os_scope, fname, rn, b.lit(os_scope, p["w"] + idx + j), mechanisms=("4A_required_fulfilled",), groups=("4A",)))
        ov = b.struct(os_scope, odecls, mechanisms=("A05_override_struct",), groups=("4A",))
        inst = b.add_field(fscope, fname, nm, b.conjunction(fscope, [b.ident(fscope, "#Item"), ov]), mechanisms=("A05_instance",), groups=("4A",))
        b.observe(inst, ObservationKind.OUTPUT_FIELD, (nm,))
    b.observe(pfield, ObservationKind.OUTPUT_FIELD, ("p",))
    b.add_intended("A05_optional_required_pattern")
    return b.build()


def build_a06(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A06", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A06")
    tmpl = int(p.get("template", 0))
    nf = int(p.get("fields", 3))
    depth = int(p.get("nested", 1))
    if tmpl == 0:
        ds = b.new_scope(fscope, fname)
        decls = []
        decls.append(b.add_field(ds, fname, "x", b.builtin_type(ds, "int"), mechanisms=("A06_close",), groups=("4A",)))
        decls.append(b.add_field(ds, fname, "y", b.builtin_type(ds, "string"), optional=True, mechanisms=("A06_close",), groups=("4A",)))
        decls.append(b.add_field(ds, fname, "z", b.lit(ds, p["v"]), mechanisms=("A06_close",), groups=("4A",)))
        for i in range(nf - 1):
            decls.append(b.add_field(ds, fname, f"w{i}", b.binary(ds, "+", b.ident(ds, "z"), b.lit(ds, p["a0"] + i)), mechanisms=("A06_close",), groups=("4A",), derived=True))
        if depth >= 2:
            ns = b.new_scope(ds, fname)
            nx = b.add_field(ns, fname, "x", b.lit(ns, p["w"]), mechanisms=("A06_close",), groups=("4A",))
            decls.append(b.add_field(ds, fname, "nested", b.struct(ns, [nx], mechanisms=("A06_close",), groups=("4A",)), mechanisms=("A06_close",), groups=("4A",)))
        st = b.struct(ds, decls, mechanisms=("A06_close_boundary",), groups=("4A",))
        closed = b.call(ds, "close", [st])
        _tag(b, closed, "A06_close_boundary", "4A")
        b.add_definition(fscope, fname, "#D", closed, mechanisms=("A06_close",), groups=("4A",))
        os_scope = b.new_scope(fscope, fname)
        ox = b.add_field(os_scope, fname, "x", b.lit(os_scope, 1), mechanisms=("4A_override",), groups=("4A",))
        ov = b.struct(os_scope, [ox], mechanisms=("A06_override",), groups=("4A",))
        u = b.add_field(fscope, fname, "u", b.conjunction(fscope, [b.ident(fscope, "#D"), ov]), mechanisms=("A06_close_boundary",), groups=("4A",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
        b.add_intended("A06_close_def_open_boundary")
        return b.build()
    if tmpl == 1:
        for idx in range(int(p.get("nopen", 2))):
            nm = ["u", "v", "w", "t"][idx]
            s = b.new_scope(fscope, fname)
            base_name = "x" if idx == 0 else "y"
            decls = [b.add_field(s, fname, base_name, b.lit(s, p["v"] + idx), mechanisms=("A06_open_boundary",), groups=("4A",))]
            for j in range(1, int(p.get("ofields", 1))):
                decls.append(b.add_field(s, fname, f"{base_name}{j}", b.lit(s, p["v"] + idx + j), mechanisms=("A06_open_boundary",), groups=("4A",)))
            if int(p.get("open_derived", 0)) == 1:
                op = str(p.get("open_op", "+"))
                decls.append(b.add_field(s, fname, "d", b.binary(s, op, b.ident(s, base_name), b.lit(s, p["w"])), mechanisms=("A06_open_boundary",), groups=("4A",), derived=True))
            tail = b.list_tail(s, open_struct=True)
            st = b.struct(s, [*decls, tail], mechanisms=("A06_open_boundary",), groups=("4A",))
            h = b.add_field(fscope, fname, nm, st, mechanisms=("A06_open_boundary",), groups=("4A",))
            b.observe(h, ObservationKind.OUTPUT_FIELD, (nm,))
        b.add_intended("A06_close_def_open_boundary")
        return b.build()
    ds2 = b.new_scope(fscope, fname)
    decls2 = [b.add_field(ds2, fname, "x", b.builtin_type(ds2, "int"), mechanisms=("A06_close",), groups=("4A",))]
    if depth >= 2:
        ns = b.new_scope(ds2, fname)
        y2 = b.add_field(ns, fname, "y", b.lit(ns, p["w"]), mechanisms=("A06_nested",), groups=("4A",))
        decls2.append(b.add_field(ds2, fname, "nested", b.struct(ns, [y2], mechanisms=("A06_nested",), groups=("4A",)), mechanisms=("A06_nested",), groups=("4A",)))
    for i in range(nf - 1):
        decls2.append(b.add_field(ds2, fname, f"w{i}", b.lit(ds2, p["a1"] + i), mechanisms=("A06_close",), groups=("4A",)))
    st = b.struct(ds2, decls2, mechanisms=("A06_close_boundary",), groups=("4A",))
    closed = b.call(ds2, "close", [st])
    b.add_definition(fscope, fname, "#D", closed, mechanisms=("A06_close",), groups=("4A",))
    os_scope = b.new_scope(fscope, fname)
    ox = b.add_field(os_scope, fname, "x", b.lit(os_scope, p["v"]), mechanisms=("4A_override",), groups=("4A",))
    ov = b.struct(os_scope, [ox], mechanisms=("A06_override",), groups=("4A",))
    u = b.add_field(fscope, fname, "u", b.conjunction(fscope, [b.ident(fscope, "#D"), ov]), mechanisms=("A06_close_boundary",), groups=("4A",))
    bads = b.new_scope(fscope, fname)
    bad_decls = []
    for j in range(int(p.get("neg_extra", 1))):
        bad_decls.append(b.add_field(bads, fname, "extra" if j == 0 else f"extra{j}", b.lit(bads, p["w"] + j), mechanisms=("A06_closed_extra",), groups=("4A",)))
    bad_extra = bad_decls[0]
    bad_val = b.conjunction(fscope, [b.ident(fscope, "#D"), b.struct(bads, bad_decls, mechanisms=("A06_override",), groups=("4A",))])
    bad = b.add_field(fscope, fname, "bad", bad_val, mechanisms=("A06_closed_extra",), groups=("4A",))
    b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE, NegativeWitness("CLOSEDNESS_CONFLICT", bad_extra, (bad_extra, closed, bad_val), "static"))
    b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.observe(bad, ObservationKind.CONSTRAINT_CONFLICT, ("bad",), "static")
    b.add_intended("A06_close_def_open_boundary")
    return b.build()


def build_a07(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A07", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A07")
    tmpl = int(p.get("template", 0))
    arms = int(p.get("arms", 2))
    depth = int(p.get("depth", 1))
    tag = str(p.get("tag", "a"))
    xnm, ynm, znm = f"x_{tag}", f"y_{tag}", f"z_{tag}"
    if tmpl == 0:
        us = b.new_scope(fscope, fname)
        xt = b.default_arm(us, b.lit(us, p["v"]))
        xv = b.disjunction(us, [xt, b.builtin_type(us, "int")])
        xf = b.add_field(us, fname, xnm, xv, mechanisms=("A07_choice_default",), groups=("4A",))
        arm_nodes = [b.binary(us, "+", b.ident(us, xnm), b.lit(us, 1 + i)) for i in range(arms)]
        arm_nodes[0] = b.default_arm(us, arm_nodes[0])
        yv = b.disjunction(us, arm_nodes)
        yf = b.add_field(us, fname, ynm, yv, mechanisms=("A07_choice_arm",), groups=("4A",), derived=True)
        decls = [xf, yf]
        if depth >= 2:
            decls.append(b.add_field(us, fname, znm, b.binary(us, "*", b.ident(us, ynm), b.lit(us, p["k"])), mechanisms=("A07_choice_arm",), groups=("4A",), derived=True))
        st = b.struct(us, decls, mechanisms=("A07_choice_default",), groups=("4A",))
        u = b.add_field(fscope, fname, "u", st, mechanisms=("A07_choice_default",), groups=("4A",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    elif tmpl == 1:
        us = b.new_scope(fscope, fname)
        xt = b.default_arm(us, b.lit(us, p["v"]))
        xv = b.disjunction(us, [xt, b.builtin_type(us, "int")])
        xf = b.add_field(us, fname, xnm, xv, mechanisms=("A07_choice_default",), groups=("4A",))
        arm_nodes = []
        for i in range(arms):
            if i % 2 == 0:
                arm_nodes.append(b.binary(us, "+", b.ident(us, xnm), b.lit(us, p["k"] + i)))
            else:
                arm_nodes.append(b.binary(us, "*", b.ident(us, xnm), b.lit(us, 2 + i)))
        arm_nodes[0] = b.default_arm(us, arm_nodes[0])
        yv = b.disjunction(us, arm_nodes)
        yf = b.add_field(us, fname, ynm, yv, mechanisms=("A07_choice_arm",), groups=("4A",), derived=True)
        decls = [xf, yf]
        if depth >= 2:
            decls.append(b.add_field(us, fname, znm, b.binary(us, "+", b.ident(us, ynm), b.lit(us, p["w"])), mechanisms=("A07_choice_arm",), groups=("4A",), derived=True))
        st = b.struct(us, decls, mechanisms=("A07_choice_default",), groups=("4A",))
        u = b.add_field(fscope, fname, "u", st, mechanisms=("A07_choice_default",), groups=("4A",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    else:
        sfields = int(p.get("fields", 1))
        arm_nodes = []
        for i in range(arms):
            si = b.new_scope(fscope, fname)
            adecls = []
            for j in range(sfields):
                nm = f"{tag}{j}"
                adecls.append(b.add_field(si, fname, nm, b.lit(si, p["v"] + i * 7 + j), mechanisms=("A07_choice_arm",), groups=("4A",)))
            arm_nodes.append(b.struct(si, adecls, mechanisms=("A07_choice_arm",), groups=("4A",)))
        arm_nodes[0] = b.default_arm(fscope, arm_nodes[0])
        u = b.add_field(fscope, fname, "u", b.disjunction(fscope, arm_nodes), mechanisms=("A07_choice_default",), groups=("4A",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.add_intended("A07_choice_default")
    return b.build()


def build_a08(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A08", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A08")
    x = p["v"]
    y = p["w"]
    z = p["k"]
    n = int(p.get("list_len", 3))
    vals = [b.lit(fscope, x + i) for i in range(n)]
    xs = b.add_field(fscope, fname, "xs", b.list_expr(fscope, vals), mechanisms=("A08_list",), groups=("4A",))
    sel_items = b.ident(fscope, "xs")
    lo = min(int(p.get("lo", 0)), n - 1)
    hi = min(max(int(p.get("hi", 2)), lo + 1), n)
    sl = b.slice(fscope, sel_items, b.lit(fscope, lo), b.lit(fscope, hi))
    u = b.add_field(fscope, fname, "u", sl, mechanisms=("A08_slice",), groups=("4A",), derived=True)
    idx_fields = [b.add_field(fscope, fname, "v", b.index(fscope, b.ident(fscope, "xs"), b.lit(fscope, 0)), mechanisms=("A08_index",), groups=("4A",), derived=True)]
    for j in range(1, int(p.get("nidx", 1))):
        idx_fields.append(b.add_field(fscope, fname, f"v{j}", b.index(fscope, b.ident(fscope, "xs"), b.lit(fscope, min(j, n - 1))), mechanisms=("A08_index",), groups=("4A",), derived=True))
    if p.get("template") == 0:
        l1_elems = [b.lit(fscope, x), b.lit(fscope, y)]
        tail_t = b.builtin_type(fscope, "int")
        l1 = b.list_expr(fscope, l1_elems, open_tail_type=tail_t)
        l2_n = 2 + int(p.get("nslices", 1))
        l2 = b.list_expr(fscope, [b.builtin_type(fscope, "int") for _ in range(l2_n)])
        wv = b.conjunction(fscope, [l1, l2])
        w = b.add_field(fscope, fname, "w", wv, mechanisms=("A08_conjunction_open_tail",), groups=("4A",))
        b.observe(w, ObservationKind.OUTPUT_FIELD, ("w",))
    elif p.get("template") == 1:
        arms = [b.lit(fscope, x), b.lit(fscope, y)]
        if int(p.get("nidx", 1)) >= 2:
            arms.append(b.lit(fscope, z))
        arms.append(b.builtin_type(fscope, "int"))
        w = b.add_field(fscope, fname, "w", b.disjunction(fscope, arms), mechanisms=("A08_disjunction",), groups=("4A",))
        b.observe(w, ObservationKind.OUTPUT_FIELD, ("w",))
    else:
        parts = [b.builtin_type(fscope, "int"), b.lit(fscope, x), b.lit(fscope, y)]
        if int(p.get("nidx", 1)) >= 2:
            parts.append(b.lit(fscope, z))
        w = b.add_field(fscope, fname, "w", b.conjunction(fscope, parts), mechanisms=("A08_conjunction",), groups=("4A",))
        b.observe(w, ObservationKind.OUTPUT_FIELD, ("w",))
    b.observe(u, ObservationKind.DERIVED_FIELD, ("u",))
    for i, f in enumerate(idx_fields):
        b.observe(f, ObservationKind.DERIVED_FIELD, ("v" if i == 0 else f"v{i}",))
    b.add_intended("A08_and_or_slice_list")
    return b.build()


def build_a09(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A09", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A09")
    tmpl = int(p.get("template", 0))
    n = int(p.get("list_len", 3))
    filt = str(p.get("filt", "gt0"))
    body = str(p.get("body", "x"))
    depth = int(p.get("depth", 1))
    if tmpl == 0:
        us = b.new_scope(fscope, fname)
        cond = b.lit(us, True if p.get("cond", "true") == "true" else False, "bool")
        bs = b.new_scope(us, fname)
        letx = b.add_let(bs, fname, "x", b.lit(bs, p["v"]), mechanisms=("A09_conditional_let",), groups=("4A",))
        adecls = [letx]
        af = b.add_field(bs, fname, "a", b.binary(bs, "+", b.ident(bs, "x"), b.lit(bs, 1)), optional=True, mechanisms=("A09_conditional_optional",), groups=("4A",))
        adecls.append(af)
        if depth >= 2:
            ly = b.add_let(bs, fname, "y", b.binary(bs, "*", b.ident(bs, "x"), b.lit(bs, p["k"])), mechanisms=("A09_conditional_let",), groups=("4A",))
            bf = b.add_field(bs, fname, "b", b.binary(bs, "+", b.ident(bs, "y"), b.lit(bs, p["w"])), mechanisms=("A09_conditional_optional",), groups=("4A",), derived=True)
            adecls.extend([ly, bf])
        cond_node = b.conditional(us, cond, adecls)
        _tag(b, cond_node, "A09_conditional", "4A")
        st = b.struct(us, [cond_node], mechanisms=("A09_struct",), groups=("4A",))
        u = b.add_field(fscope, fname, "u", st, mechanisms=("A09_condition_comprehension_fixed_point",), groups=("4A",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    elif tmpl == 1:
        src_list = b.list_expr(fscope, [b.lit(fscope, p["v"] + i) for i in range(n)])
        cs = b.new_scope(fscope, fname)
        for_node = b.add_for_clause(cs, fscope, src_list, ["x"], file_id=fname, mechanisms=("A09_comprehension",), groups=("4A",))
        if filt == "gt0":
            cond = b.binary(cs, ">", b.ident(cs, "x"), b.lit(cs, 0))
        elif filt == "eq1":
            cond = b.binary(cs, "==", b.ident(cs, "x"), b.lit(cs, 1))
        elif filt == "lt0":
            cond = b.binary(cs, "<", b.ident(cs, "x"), b.lit(cs, 0))
        else:
            cond = b.lit(cs, True, "bool")
        if_node = b.add_if_clause(cs, cond)
        if body == "add":
            body_expr = b.binary(cs, "+", b.ident(cs, "x"), b.lit(cs, p["k"]))
        elif body == "mul":
            body_expr = b.binary(cs, "*", b.ident(cs, "x"), b.lit(cs, p["k"]))
        else:
            body_expr = b.ident(cs, "x")
        comp = b.add_comprehension(fscope, [for_node, if_node], body_expr, mechanisms=("A09_comprehension",), groups=("4A",))
        u = b.add_field(fscope, fname, "u", b.list_expr(fscope, [comp]), mechanisms=("A09_condition_comprehension_fixed_point",), groups=("4A",))
        b.observe(u, ObservationKind.LIST_POSITION, ("u",))
    elif tmpl == 2:
        cs = b.new_scope(fscope, fname)
        src = b.list_expr(fscope, [b.lit(fscope, p["v"] + i) for i in range(max(1, n))])
        for_node = b.add_for_clause(cs, fscope, src, ["x"], file_id=fname, mechanisms=("A09_comprehension",), groups=("4A",))
        clauses = [for_node]
        letnode = b.add_clause_let(cs, fname, "y", b.binary(cs, "+", b.ident(cs, "x"), b.lit(cs, 1)), mechanisms=("A09_clause_let",), groups=("4A",))
        clauses.append(letnode)
        last_name = "y"
        if depth >= 2:
            let2 = b.add_clause_let(cs, fname, "z", b.binary(cs, "*", b.ident(cs, "y"), b.lit(cs, p["k"])), mechanisms=("A09_clause_let",), groups=("4A",))
            clauses.append(let2)
            last_name = "z"
        bs = b.new_scope(cs, fname)
        bdecls = [b.add_field(bs, fname, "a", b.ident(bs, last_name), mechanisms=("A09_comp_body",), groups=("4A",))]
        if depth >= 2:
            bdecls.append(b.add_field(bs, fname, "b", b.binary(bs, "+", b.ident(bs, last_name), b.lit(bs, p["w"])), mechanisms=("A09_comp_body",), groups=("4A",), derived=True))
        body_struct = b.struct(bs, bdecls, mechanisms=("A09_comp_body",), groups=("4A",))
        comp = b.add_comprehension(cs, clauses, body_struct, list_comp=False, mechanisms=("A09_comprehension",), groups=("4A",))
        us = b.new_scope(fscope, fname)
        u = b.add_field(fscope, fname, "u", b.struct(us, [comp], mechanisms=("A09_struct",), groups=("4A",)), mechanisms=("A09_condition_comprehension_fixed_point",), groups=("4A",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    else:
        us = b.new_scope(fscope, fname)
        af = b.add_field(us, fname, "a", b.lit(us, p["v"]), mechanisms=("A09_fixed_point",), groups=("4A",))
        udecls = [af]
        prev = "a"
        for i in range(depth):
            nm = "b" if i == 0 else f"b_{i}"
            udecls.append(b.add_field(us, fname, nm, b.binary(us, "+", b.ident(us, prev), b.lit(us, 1 + i)), mechanisms=("A09_fixed_point",), groups=("4A",), derived=True))
            prev = nm
        u = b.add_field(fscope, fname, "u", b.struct(us, udecls, mechanisms=("A09_struct",), groups=("4A",)), mechanisms=("A09_fixed_point",), groups=("4A",))
        v_vals = [b.lit(fscope, p["v"]), b.lit(fscope, p["w"])]
        if n >= 3:
            v_vals.append(b.lit(fscope, p["k"]))
        v = b.add_field(fscope, fname, "v", b.list_expr(fscope, v_vals), mechanisms=("A09_fixed_point",), groups=("4A",))
        cs = b.new_scope(fscope, fname)
        for_node = b.add_for_clause(cs, fscope, b.ident(fscope, "v"), ["x"], file_id=fname, mechanisms=("A09_comprehension",), groups=("4A",))
        if filt == "true":
            if_node = b.add_if_clause(cs, b.binary(cs, "<", b.ident(cs, "x"), b.lit(cs, 0)))
        else:
            if_node = b.add_if_clause(cs, b.binary(cs, ">", b.ident(cs, "x"), b.lit(cs, 1000000)))
        comp = b.add_comprehension(fscope, [for_node, if_node], b.ident(cs, "x"), mechanisms=("A09_zero_output_filter",), groups=("4A",))
        w = b.add_field(fscope, fname, "w", b.list_expr(fscope, [comp]), mechanisms=("A09_zero_output_filter",), groups=("4A",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
        b.observe(v, ObservationKind.OUTPUT_FIELD, ("v",))
        b.observe(w, ObservationKind.LIST_LENGTH, ("w",))
    b.add_intended("A09_condition_comprehension_fixed_point")
    return b.build()


def build_a10(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("A", "A10", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = _build_main(b, "A", "A10")
    depth = int(p.get("depth", 1))
    kind = str(p.get("kind", "value"))
    wrap = str(p.get("wrap", "struct"))
    wraptag = str(p.get("tag", "n"))
    cur_scope = fscope
    outer_nodes: list[int] = []
    target_conj = None
    involved: list[int] = []
    conflict_kind = "VALUE_CONFLICT"
    if kind == "value":
        l1 = b.lit(cur_scope, p["v"])
        l2 = b.lit(cur_scope, p["v"] + 1)
        conj = b.conjunction(cur_scope, [l1, l2])
        target_conj = conj
        involved = [conj, l1, l2]
        expr = conj
    elif kind == "type":
        t1 = b.builtin_type(cur_scope, "int")
        t2 = b.builtin_type(cur_scope, "string")
        conj = b.conjunction(cur_scope, [t1, t2])
        target_conj = conj
        involved = [conj, t1, t2]
        conflict_kind = "TYPE_CONFLICT"
        expr = conj
    else:
        inner_scope = b.new_scope(cur_scope, fname)
        l1 = b.lit(inner_scope, p["v"])
        l2 = b.lit(inner_scope, p["v"] + 1)
        conj = b.conjunction(inner_scope, [l1, l2])
        target_conj = conj
        involved = [conj, l1, l2]
        expr = b.list_expr(cur_scope, [b.list_expr(cur_scope, [conj])])
    node_expr = expr
    scope_for_wrap = cur_scope
    for i in range(depth):
        ns = b.new_scope(scope_for_wrap, fname)
        if wrap == "list":
            node_expr = b.list_expr(ns, [node_expr])
            outer_nodes.append(node_expr)
        elif wrap == "list2":
            node_expr = b.list_expr(ns, [b.list_expr(ns, [node_expr])])
            outer_nodes.append(node_expr)
        elif wrap == "conj":
            ty = b.builtin_type(ns, "bool" if kind == "type" else "int")
            node_expr = b.conjunction(ns, [ty, node_expr])
            outer_nodes.append(node_expr)
        else:
            f = b.add_field(ns, fname, f"{wraptag}{i}", node_expr, mechanisms=("A10_error_propagation_nested",), groups=("4A",))
            node_expr = b.struct(ns, [f], mechanisms=("A10_nested_struct",), groups=("4A",))
            outer_nodes.append(f)
        scope_for_wrap = ns
    top = b.add_field(fscope, fname, "u", node_expr, mechanisms=("A10_error_propagation_nested",), groups=("4A",))
    b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE, NegativeWitness(conflict_kind, target_conj, tuple(involved), "semantic"))
    b.observe(top, ObservationKind.CONSTRAINT_CONFLICT, ("u",), "semantic")
    b.add_intended("A10_error_propagation_nested")
    return b.build()


BUILDERS = {
    "A01": build_a01,
    "A02": build_a02,
    "A03": build_a03,
    "A04": build_a04,
    "A05": build_a05,
    "A06": build_a06,
    "A07": build_a07,
    "A08": build_a08,
    "A09": build_a09,
    "A10": build_a10,
}
