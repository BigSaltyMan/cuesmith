"""Graph-first 4B list comprehension family generators (B01-B10)."""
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
        "k": rng.randint(1, 19),
        "n": rng.choice([0, 1, 2, 3, 4, 5]),
        "prefix": rng.randint(0, 3),
        "suffix": rng.randint(0, 2),
        "comps": rng.randint(1, 3),
        "body": rng.choice(["x", "add", "struct"]),
        "filter": rng.choice(["true", "eq1", "gt0", "false"]),
        "template": rng.randrange(4),
        "bad": rng.random() < 0.3,
        "order": rng.choice(["opt_first", "normal_first"]),
    }
    if family in ("B01", "B02", "B04", "B05", "B06") and rng.random() < 0.68:
        p["mutation"] = "ELEMENT_CONSTRAINT_CONFLICT"
        if family in ("B04", "B05") and rng.randrange(2):
            p["mutation"] = "MISSING_POSITION"
    elif family == "B07":
        p["nfields"] = rng.randint(1, 3)
        p["body_kind"] = rng.choice(["conj1", "conj2", "direct"])
        p["usefilter"] = rng.randrange(2)
        p["tmpl"] = rng.randrange(2)
    elif family == "B08":
        p["template"] = rng.randrange(4)
        p["extra"] = rng.randint(0, 2)
        p["elem_count"] = rng.randint(2, 3)
        p["filt"] = rng.choice(["eq1", "gt0", "true"])
        p["nprefix"] = rng.randint(0, 2)
        p["list_len"] = rng.randint(3, 9)
        p["tag"] = rng.choice(["a", "b", "c", "d"])
    elif family == "B09":
        p["template"] = rng.randrange(3)
        p["instances"] = rng.randint(2, 3)
        p["nbase"] = rng.randint(2, 14)
        p["extra"] = rng.randint(0, 1)
        p["letn"] = rng.randint(1, 2)
    elif family == "B10":
        p["template"] = rng.randrange(3)
        p["n"] = rng.randint(1, 12)
    return p


def _lits(b: CaseBuilder, scope: int, count: int, base: int) -> list[int]:
    return [b.lit(scope, base + i * 7) for i in range(max(0, count))]


def _cond(b: CaseBuilder, scope: int, var: str, kind: str) -> int:
    if kind == "true":
        return b.lit(scope, True, "bool")
    if kind == "false":
        return b.lit(scope, False, "bool")
    if kind == "eq1":
        return b.binary(scope, "==", b.ident(scope, var), b.lit(scope, 1))
    return b.binary(scope, ">", b.ident(scope, var), b.lit(scope, 0))


def _comp_list(
    b: CaseBuilder,
    parent_scope: int,
    source_scope: int,
    source_expr: int,
    fname: str,
    *,
    var: str = "x",
    filter_kind: str | None = "gt0",
    body_kind: str = "x",
    body_val: int = 0,
    mechanisms: tuple[str, ...] = ("4B_list_comprehension",),
    groups: tuple[str, ...] = ("4B",),
    extra_clauses=None,
) -> int:
    cs = b.new_scope(parent_scope, fname)
    clauses = []
    for_node = b.add_for_clause(cs, source_scope, source_expr, [var], file_id=fname, mechanisms=mechanisms, groups=groups)
    clauses.append(for_node)
    if filter_kind is not None:
        clauses.append(b.add_if_clause(cs, _cond(b, cs, var, filter_kind)))
    if extra_clauses:
        clauses.extend(extra_clauses(cs))
    if body_kind == "x":
        body = b.ident(cs, var)
    elif body_kind == "add":
        body = b.binary(cs, "+", b.ident(cs, var), b.lit(cs, body_val))
    else:
        bs = b.new_scope(cs, fname)
        vf = b.add_field(bs, fname, "v", b.ident(bs, var), mechanisms=mechanisms, groups=groups)
        body = b.struct(bs, [vf], mechanisms=("4B_struct_body",), groups=groups)
    comp = b.add_comprehension(parent_scope, clauses, body, mechanisms=mechanisms, groups=groups)
    return b.list_expr(parent_scope, [comp])


def _supported_list(p: dict[str, Any]) -> SemanticCase:
    """Build the basis from the actual filter, prefix and emitted positions."""
    family = p["family"]
    b = CaseBuilder("B", family, recipe=p, target_tier=p["tier"])
    fname, root, _ = b.add_file("main.cue")
    direct = family == "B01"
    s = root if direct else b.new_scope(root, fname)
    width = 1 + p["n"]
    if family in ("B01", "B02"):
        width += 1
    prefix = [p["v"] + i for i in range(width)]
    count = 1 + p["suffix"] if family == "B05" else 1
    step = width + p["k"]
    # A closed list is its own identity projection in B01/02. Other families
    # select only the fixed prefix, so generated elements cannot feed back.
    identity = family in ("B01", "B02")
    support = prefix.copy()
    if not identity and family != "B03":
        for j in range(count):
            support.extend(v + step * (j + 1) for v in prefix)
    mutation = p.get("mutation")
    if mutation == "MISSING_POSITION":
        support.pop()
    elif not identity and mutation == "ELEMENT_CONSTRAINT_CONFLICT":
        support[-1] += 1
    tail = b.list_tail(s, b.builtin_type(s, "int")) if family == "B06" else None
    basis = b.list_expr(s, [b.lit(s, v) for v in support], tail=tail)
    if direct:
        owner = b.reserve()
        b.declare_binding(s, "xs", BindingKind.FIELD, owner, fname)
    else:
        owner = b.add_field(s, fname, "xs", basis, optional=True)
    items = [] if identity else [b.lit(s, v) for v in prefix]
    for j in range(count):
        cs = b.new_scope(s, fname)
        loop = b.add_for_clause(cs, s, b.ident(s, "xs"), ["x"], file_id=fname)
        x = b.ident(cs, "x")
        op = ("<", "<=", ">", ">=")[p["template"]]
        if identity:
            rhs = (prefix[-1] + 1, prefix[-1], prefix[0] - 1, prefix[0])[p["template"]]
        elif family == "B03":
            rhs = (prefix[0], prefix[0] - 1, prefix[-1], prefix[-1] + 1)[p["template"]]
        else:
            op = "<" if p["template"] % 2 else "<="
            rhs = prefix[-1] + int(op == "<")
        guard = b.add_if_clause(cs, b.binary(cs, op, x, b.lit(cs, rhs)))
        body = b.ident(cs, "x")
        if not identity:
            delta = b.lit(cs, step * (j + 1))
            body = b.binary(cs, "+", body, delta) if p["template"] < 2 else b.binary(cs, "+", delta, body)
        elif mutation == "ELEMENT_CONSTRAINT_CONFLICT":
            body = b.binary(cs, "+", body, b.lit(cs, p["k"]))
        comp = b.add_comprehension(s, [loop, guard], body)
        items.append(comp)
    template = b.list_expr(s, items)
    if direct:
        parts = [basis, template] if p["order"] == "opt_first" else [template, basis]
        target = b.finish_field(owner, s, "xs", b.conjunction(s, parts))
        b.observe(target, ObservationKind.LIST_POSITION, ("xs",))
    else:
        target = b.add_field(s, fname, "xs", template, declare_binding=False)
        fields = [owner, target] if p["order"] == "opt_first" else [target, owner]
        u = b.add_field(root, fname, "u", b.struct(s, fields))
        b.observe(u, ObservationKind.LIST_POSITION, ("u", "xs"))
    if mutation:
        b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE,
                     NegativeWitness(mutation, target, (basis, template, comp), "semantic"))
    return b.build()


def build_b07(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("B", "B07", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    ds = b.new_scope(fscope, fname)
    x = b.add_field(ds, fname, "x", b.disjunction(ds, [b.default_arm(ds, b.lit(ds, p["v"])), b.builtin_type(ds, "int")]), mechanisms=("B07_struct_elements",), groups=("4B",))
    y = b.add_field(ds, fname, "y", b.binary(ds, "+", b.ident(ds, "x"), b.lit(ds, p["k"])), mechanisms=("B07_derived",), groups=("4B",), derived=True)
    fields = [x, y]
    for i in range(1, int(p.get("nfields", 1))):
        fi = b.add_field(ds, fname, f"f{i}", b.binary(ds, "+", b.ident(ds, "y"), b.lit(ds, i)), mechanisms=("B07_derived",), groups=("4B",), derived=True)
        fields.append(fi)
    b.add_definition(fscope, fname, "#Item", b.struct(ds, fields, mechanisms=("B07_item_def",), groups=("4B",)), mechanisms=("B07_item_def",), groups=("4B",))
    s = b.new_scope(fscope, fname)
    optional = b.add_field(s, fname, "xs", b.list_expr(s, [b.ident(s, "#Item")]), optional=True, mechanisms=("B07_struct_elements",), groups=("4B",))
    cs = b.new_scope(s, fname)
    src_ident = b.ident(s, "xs")
    for_node = b.add_for_clause(cs, s, src_ident, ["v"], file_id=fname, mechanisms=("B07_struct_elements",), groups=("4B",))
    clauses = [for_node]
    if int(p.get("usefilter", 0)) == 1:
        selx = b.selector(cs, b.ident(cs, "v"), "x")
        clauses.append(b.add_if_clause(cs, b.binary(cs, ">", selx, b.lit(cs, 0))))
    bk = str(p.get("body_kind", "conj1"))
    if bk == "direct":
        body = b.ident(cs, "v")
    else:
        es = b.new_scope(cs, fname)
        ef = b.add_field(es, fname, "x", b.lit(es, p["w"]), mechanisms=("B07_struct_elements",), groups=("4B",))
        edecls = [ef]
        if bk == "conj2":
            edecls.append(b.add_field(es, fname, "y", b.lit(es, p["w"] + p["k"]), mechanisms=("B07_struct_elements",), groups=("4B",)))
        body = b.conjunction(cs, [b.ident(cs, "v"), b.struct(es, edecls, mechanisms=("B07_override_struct",), groups=("4B",))])
    comp = b.add_comprehension(s, clauses, body, mechanisms=("B07_struct_elements",), groups=("4B",))
    normal = b.add_field(s, fname, "xs", b.list_expr(s, [comp]), declare_binding=False, mechanisms=("B07_struct_elements",), groups=("4B",))
    st_inner = b.struct(s, [optional, normal], mechanisms=("B07_struct_elements",), groups=("4B",))
    if int(p.get("tmpl", 0)) == 1:
        outer = b.new_scope(fscope, fname)
        inner_field = b.add_field(outer, fname, "inner", st_inner, mechanisms=("B07_struct_elements",), groups=("4B",))
        u = b.add_field(fscope, fname, "u", b.struct(outer, [inner_field], mechanisms=("B07_wrapper",), groups=("4B",)), mechanisms=("B07_struct_elements",), groups=("4B",))
        b.observe(u, ObservationKind.LIST_POSITION, ("u", "inner", "xs"))
    else:
        u = b.add_field(fscope, fname, "u", st_inner, mechanisms=("B07_struct_elements",), groups=("4B",))
        b.observe(u, ObservationKind.LIST_POSITION, ("u", "xs"))
    b.add_intended("B07_struct_elements")
    return b.build()


def build_b08(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("B", "B08", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    extra = int(p.get("extra", 0))
    elem_count = int(p.get("elem_count", 2))
    tmpl = int(p.get("template", 0))
    tag = str(p.get("tag", "a"))
    xs_name, ys_name = f"xs_{tag}", f"ys_{tag}"
    if tmpl == 0:
        elems1 = [b.disjunction(fscope, [b.lit(fscope, p["v"]), b.lit(fscope, p["w"])]), b.lit(fscope, p["w"])]
        for j in range(extra):
            elems1.append(b.lit(fscope, p["k"] + j))
        l1 = b.list_expr(fscope, elems1)
        l2 = b.list_expr(fscope, [b.builtin_type(fscope, "int") for _ in range(elem_count)])
        xs = b.add_field(fscope, fname, xs_name, b.conjunction(fscope, [l1, l2]), mechanisms=("B08_choice_slice_and_or_basis",), groups=("4B",))
    elif tmpl == 1:
        fid = b.reserve()
        b.declare_binding(fscope, xs_name, BindingKind.FIELD, fid, fname)
        comp_list = _comp_list(b, fscope, fscope, b.ident(fscope, xs_name), fname, var="x", filter_kind=str(p.get("filt", "eq1")), body_kind="x", mechanisms=("B08_and_basis",), groups=("4B",))
        lchildren = [b.lit(fscope, 1 + j) for j in range(int(p.get("nprefix", 0)) + 1)]
        lchildren.append(b.nodes[comp_list].children[0])
        l1 = b.list_expr(fscope, lchildren)
        l2 = b.list_expr(fscope, [b.builtin_type(fscope, "int") for _ in range(elem_count)])
        xs = b.finish_field(fid, fscope, xs_name, b.conjunction(fscope, [l1, l2]), mechanisms=("B08_choice_slice_and_or_basis",), groups=("4B",))
    elif tmpl == 2:
        n = int(p.get("list_len", 3))
        base = b.list_expr(fscope, _lits(b, fscope, n, p["v"]))
        lo = extra % max(1, n - 1)
        xs = b.add_field(fscope, fname, xs_name, b.slice(fscope, base, b.lit(fscope, lo), b.lit(fscope, n - extra % 2)), mechanisms=("B08_slice",), groups=("4B",))
        ys = b.add_field(fscope, fname, ys_name, b.slice(fscope, base, b.lit(fscope, 0), b.lit(fscope, max(1, n - 1))), mechanisms=("B08_slice",), groups=("4B",), derived=True)
        b.observe(ys, ObservationKind.LIST_POSITION, (ys_name,))
    else:
        tail_elems = [b.lit(fscope, p["v"] + j) for j in range(1 + extra)]
        l1 = b.list_expr(fscope, tail_elems, open_tail_type=b.builtin_type(fscope, "int"))
        l2_elems = [b.lit(fscope, p["v"])] + [b.lit(fscope, p["w"] + j) for j in range(elem_count - 1)]
        l2 = b.list_expr(fscope, l2_elems)
        xs = b.add_field(fscope, fname, xs_name, b.conjunction(fscope, [l1, l2]), mechanisms=("B08_choice_slice_and_or_basis",), groups=("4B",))
    b.observe(xs, ObservationKind.LIST_POSITION, (xs_name,))
    b.add_intended("B08_choice_slice_and_or_basis")
    return b.build()


def build_b09(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("B", "B09", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    tmpl = int(p.get("template", 0))
    nbase = int(p.get("nbase", 2))
    extra = int(p.get("extra", 0))
    letn = int(p.get("letn", 1))
    if tmpl == 0:
        ds = b.new_scope(fscope, fname)
        let_base = b.add_let(ds, fname, "base", b.list_expr(ds, _lits(b, ds, nbase, p["v"])), mechanisms=("B09_alias_basis", "4C_static_let"), groups=("4B", "4C"))
        def_decls = [let_base]
        xs_ident = "base"
        if letn >= 2:
            def_decls.append(b.add_let(ds, fname, "base2", b.ident(ds, "base"), mechanisms=("B09_alias_basis",), groups=("4B", "4C")))
            xs_ident = "base2"
        optional = b.add_field(ds, fname, "xs", b.ident(ds, xs_ident), optional=True, mechanisms=("B09_multi_instance_alias_shadow",), groups=("4B",))
        comp_list = _comp_list(b, ds, ds, b.ident(ds, "xs"), fname, filter_kind="gt0", body_kind="x", body_val=p["k"], mechanisms=("B09_multi_instance_alias_shadow",), groups=("4B",))
        normal = b.add_field(ds, fname, "xs", comp_list, declare_binding=False, mechanisms=("B09_template",), groups=("4B",))
        def_decls.extend([optional, normal])
        if extra:
            cnt = b.call(ds, "len", [b.ident(ds, "xs")])
            def_decls.append(b.add_field(ds, fname, "count", cnt, mechanisms=("B09_len_field",), groups=("4B",)))
        b.add_definition(fscope, fname, "#Box", b.struct(ds, def_decls, mechanisms=("B09_box_def",), groups=("4B",)), mechanisms=("B09_multi_instance_alias_shadow",), groups=("4B",))
        for i in range(int(p.get("instances", 2))):
            nm = ["a", "b", "c"][i]
            os = b.new_scope(fscope, fname)
            ov = b.add_field(os, fname, "xs", b.list_expr(os, [b.lit(os, p["v"] + j * 7) for j in range(nbase)]), mechanisms=("B09_override",), groups=("4B",))
            inst = b.add_field(fscope, fname, nm, b.conjunction(fscope, [b.ident(fscope, "#Box"), b.struct(os, [ov], mechanisms=("B09_override_struct",), groups=("4B",))]), mechanisms=("B09_multi_instance_alias_shadow",), groups=("4B",))
            b.observe(inst, ObservationKind.LIST_POSITION, (nm, "xs"))
    elif tmpl == 1:
        us = b.new_scope(fscope, fname)
        let_xs = b.add_let(us, fname, "xs", b.list_expr(us, _lits(b, us, nbase, p["v"])), mechanisms=("B09_shadow",), groups=("4B", "4C"))
        ys_list = _comp_list(b, us, us, b.ident(us, "xs"), fname, filter_kind=None, body_kind="x", mechanisms=("B09_shadow",), groups=("4B",))
        ys = b.add_field(us, fname, "ys", ys_list, mechanisms=("B09_shadow",), groups=("4B",))
        udecls = [let_xs, ys]
        if extra:
            cnt = b.call(us, "len", [b.ident(us, "ys")])
            udecls.append(b.add_field(us, fname, "count", cnt, mechanisms=("B09_len_field",), groups=("4B",)))
        u = b.add_field(fscope, fname, "u", b.struct(us, udecls), mechanisms=("B09_shadow",), groups=("4B",))
        vs = b.new_scope(fscope, fname)
        optional = b.add_field(vs, fname, "xs", b.list_expr(vs, _lits(b, vs, nbase, p["w"])), optional=True, mechanisms=("B09_shadow",), groups=("4B",))
        comp_list = _comp_list(b, vs, vs, b.ident(vs, "xs"), fname, filter_kind="gt0", body_kind="x", mechanisms=("B09_shadow",), groups=("4B",))
        normal = b.add_field(vs, fname, "xs", comp_list, declare_binding=False, mechanisms=("B09_shadow",), groups=("4B",))
        v_inst = b.add_field(fscope, fname, "v", b.struct(vs, [optional, normal]), mechanisms=("B09_shadow",), groups=("4B",))
        b.observe(u, ObservationKind.LIST_POSITION, ("u", "ys"))
        b.observe(v_inst, ObservationKind.LIST_POSITION, ("v", "xs"))
    else:
        base_s = b.new_scope(fscope, fname)
        vals = b.add_field(base_s, fname, "vals", b.list_expr(base_s, _lits(b, base_s, nbase, p["v"])), mechanisms=("B09_alias_basis",), groups=("4B",))
        b.add_definition(fscope, fname, "#Base", b.struct(base_s, [vals]), mechanisms=("B09_alias_basis",), groups=("4B",))
        ast = b.new_scope(fscope, fname)
        let_alias = b.add_let(ast, fname, "alias", b.ident(ast, "#Base"), mechanisms=("B09_alias_basis",), groups=("4B", "4C"))
        adecls = [let_alias]
        alias_name = "alias"
        if letn >= 2:
            adecls.append(b.add_let(ast, fname, "alias2", b.ident(ast, "alias"), mechanisms=("B09_alias_basis",), groups=("4B", "4C")))
            alias_name = "alias2"
        optional = b.add_field(ast, fname, "xs", b.selector(ast, b.ident(ast, alias_name), "vals"), optional=True, mechanisms=("B09_multi_instance_alias_shadow",), groups=("4B",))
        comp_list = _comp_list(b, ast, ast, b.ident(ast, "xs"), fname, filter_kind="gt0", body_kind="x", mechanisms=("B09_multi_instance_alias_shadow",), groups=("4B",))
        normal = b.add_field(ast, fname, "xs", comp_list, declare_binding=False, mechanisms=("B09_template",), groups=("4B",))
        adecls.extend([optional, normal])
        if extra:
            cnt = b.call(ast, "len", [b.ident(ast, "xs")])
            adecls.append(b.add_field(ast, fname, "count", cnt, mechanisms=("B09_len_field",), groups=("4B",)))
        a = b.add_field(fscope, fname, "a", b.struct(ast, adecls), mechanisms=("B09_alias_shadow",), groups=("4B",))
        b.observe(a, ObservationKind.LIST_POSITION, ("a", "xs"))
    b.add_intended("B09_multi_instance_alias_shadow")
    return b.build()


def build_b10(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("B", "B10", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    s = b.new_scope(fscope, fname)
    values = _lits(b, s, p["n"], p["v"])
    if p["template"] == 2:
        def item():
            inner = b.new_scope(s, fname)
            return b.struct(inner, [b.add_field(inner, fname, "v", b.lit(inner, p["v"]))])
        values = [item() for _ in values]
    optional = b.add_field(s, fname, "xs", b.list_expr(s, values), optional=True)
    comp_list = _comp_list(b, s, s, b.ident(s, "xs"), fname,
                           filter_kind=("gt0", "false", "true")[p["template"]])
    if p["template"] == 1:
        prefix = _lits(b, s, p["n"], p["v"])
        comp_list = b.list_expr(s, prefix + list(b.nodes[comp_list].children))
    normal = b.add_field(s, fname, "xs", comp_list, declare_binding=False, mechanisms=("B10_template",), groups=("4B",))
    u = b.add_field(fscope, fname, "u", b.struct(s, [optional, normal], mechanisms=("B10_cycle_safety_recovery",), groups=("4B",)), mechanisms=("B10_cycle_safety_recovery",), groups=("4B",))
    b.observe(u, ObservationKind.LIST_POSITION, ("u", "xs"))
    b.add_intended("B10_cycle_safety_recovery")
    return b.build()


BUILDERS = {
    "B01": _supported_list,
    "B02": _supported_list,
    "B03": _supported_list,
    "B04": _supported_list,
    "B05": _supported_list,
    "B06": _supported_list,
    "B07": build_b07,
    "B08": build_b08,
    "B09": build_b09,
    "B10": build_b10,
}
