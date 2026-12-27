"""Graph-first independent grammar family generators (E01-E06)."""
from __future__ import annotations

import random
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
        "n": rng.randint(2, 5),
        "depth": rng.randint(1, 3),
        "ty": rng.choice(["int", "string", "bool"]),
        "template": rng.randrange(4),
        "seed": rng.randint(1, 10**9),
        "bad": rng.random() < 0.18,
        "fields": rng.randint(1, 4),
    }
    if family == "E01":
        p["template"] = rng.randrange(4)
        p["derived"] = 0 if target_tier == "two" else rng.randint(1, 2)
        p["n"] = rng.randint(2, 5)
        p["depth"] = rng.randint(1, 3)
        p["tag"] = rng.choice(["a", "b", "c", "d"])
        if target_tier == "two":
            p.update(template=rng.choice([0,2]), depth=1, n=rng.randint(2,8))
    elif family == "E04":
        p["template"] = rng.randrange(3)
        p["depth"] = rng.randint(1, 3)
        p["fields"] = rng.randint(1, 2)
        p["extra_leaf"] = rng.randint(1, 2)
        p["chain"] = rng.randint(0, 2)
        p["instances"] = rng.randint(1, 2)
    elif family == "E05":
        p["template"] = rng.randrange(4)
        p["bad"] = False
        p["fields"] = rng.randint(1, 4)
        p["bounds"] = rng.randint(1, 4)
        p["arms"] = rng.randint(2, 4)
        p["defined"] = rng.randrange(2)
        p["order"] = rng.randrange(2)
        p["armstyle"] = rng.randrange(2)
    elif family == "E06":
        p["template"] = rng.randrange(2)
    return p


def _expr(b: CaseBuilder, scope: int, rng: random.Random, typ: str, depth: int) -> int:
    if depth <= 0:
        if typ == "int":
            return b.lit(scope, rng.randint(1, 100))
        if typ == "string":
            return b.lit(scope, f"s{rng.randint(1, 100)}")
        if typ == "bool":
            return b.lit(scope, rng.choice([True, False]), "bool")
        if typ == "struct":
            s2 = b.new_scope(scope, "main.cue")
            f = b.add_field(s2, "main.cue", "v", b.lit(s2, rng.randint(1, 99)), mechanisms=("E02_struct_expression",), groups=("E",))
            return b.struct(s2, [f], mechanisms=("E02_struct_expression",), groups=("E",))
        return b.list_expr(scope, [b.lit(scope, rng.randint(1, 99))])
    forms = {
        "int": ["lit", "binary", "len", "ref_or_lit"],
        "string": ["lit", "interp", "concat"],
        "bool": ["lit", "cmp", "andor"],
        "struct": ["struct"],
        "list": ["list", "comp"],
    }[typ]
    form = rng.choice(forms)
    if form == "lit":
        return _expr(b, scope, rng, typ, 0)
    if form == "ref_or_lit":
        return _expr(b, scope, rng, "int", 0)
    if form == "binary":
        op = rng.choice(["+", "-", "*"])
        return b.binary(scope, op, _expr(b, scope, rng, "int", depth - 1), _expr(b, scope, rng, "int", depth - 1))
    if form == "len":
        elems = [_expr(b, scope, rng, "int", depth - 1) for _ in range(rng.randint(1, 3))]
        return b.call(scope, "len", [b.list_expr(scope, elems)])
    if form == "interp":
        inner = _expr(b, scope, rng, "int", depth - 1)
        return b.string_interp(scope, ["v=", ""], [inner])
    if form == "concat":
        return b.binary(scope, "+", _expr(b, scope, rng, "string", depth - 1), _expr(b, scope, rng, "string", depth - 1))
    if form == "cmp":
        op = rng.choice(["==", "!=", "<", ">", "<=", ">="])
        return b.binary(scope, op, _expr(b, scope, rng, "int", depth - 1), _expr(b, scope, rng, "int", depth - 1))
    if form == "andor":
        op = rng.choice(["&&", "||"])
        return b.binary(scope, op, _expr(b, scope, rng, "bool", depth - 1), _expr(b, scope, rng, "bool", depth - 1))
    if form == "struct":
        nfields = rng.randint(1, 3)
        s2 = b.new_scope(scope, "main.cue")
        decls = []
        for i in range(nfields):
            t = rng.choice(["int", "string", "bool"])
            decls.append(b.add_field(s2, "main.cue", f"f{i}", _expr(b, s2, rng, t, depth - 1), mechanisms=("E02_struct_expression",), groups=("E",)))
        return b.struct(s2, decls, mechanisms=("E02_struct_expression",), groups=("E",))
    if form == "list":
        elems = [_expr(b, scope, rng, "int", depth - 1) for _ in range(rng.randint(1, 3))]
        return b.list_expr(scope, elems)
    # comp
    cs = b.new_scope(scope, "main.cue")
    vals = [b.lit(scope, rng.randint(1, 9)) for _ in range(rng.randint(1, 3))]
    src = b.list_expr(scope, vals)
    fn = b.add_for_clause(cs, scope, src, ["x"], file_id="main.cue", mechanisms=("E02_comprehension",), groups=("E",))
    if rng.random() < 0.5:
        ifn = b.add_if_clause(cs, b.binary(cs, ">", b.ident(cs, "x"), b.lit(cs, 0)))
        clauses = [fn, ifn]
    else:
        clauses = [fn]
    comp = b.add_comprehension(scope, clauses, b.ident(cs, "x"), mechanisms=("E02_comprehension",), groups=("E",))
    return b.list_expr(scope, [comp])


def build_e01(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("E", "E01", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    s = b.new_scope(fscope, fname)
    decls = []
    tmpl = int(p.get("template", 0))
    tag = str(p.get("tag", "a"))
    un, vn = f"u_{tag}", f"v_{tag}"
    n = int(p["n"])
    for i in range(n):
        typ = ["int", "string", "bool"][i % 3]
        if i == 0 or (tmpl == 2 and i == 1):
            val = b.disjunction(s, [b.default_arm(s, b.lit(s, p["v"] + i)), b.builtin_type(s, typ)])
        else:
            val = _expr(b, s, random.Random(p["seed"] + i), typ, 1 if int(p.get("depth", 1)) > 1 else 0)
        opt = (i == n - 1 and tmpl in (1, 3))
        decls.append(b.add_field(s, fname, f"f{i}", val, optional=opt, mechanisms=("E01_struct_grammar",), groups=("E",)))
    for j in range(int(p.get("derived", 0))):
        decls.append(b.add_field(s, fname, f"d{j}", b.binary(s, "+", b.ident(s, "f0"), b.lit(s, p["k"] + j)), mechanisms=("E01_derived_chain",), groups=("E",), derived=True))
    if int(p.get("depth", 1)) >= 2:
        ns = b.new_scope(s, fname)
        ndecls = [b.add_field(ns, fname, "nested", _expr(b, ns, random.Random(p["seed"] + 99), "struct", 0), mechanisms=("E01_nested",), groups=("E",))]
        if int(p.get("depth", 1)) >= 3:
            ndecls.append(b.add_field(ns, fname, "inner", _expr(b, ns, random.Random(p["seed"] + 199), "list", 0), mechanisms=("E01_nested",), groups=("E",)))
        decls.append(b.add_field(s, fname, "wrap", b.struct(ns, ndecls, mechanisms=("E01_nested",), groups=("E",)), mechanisms=("E01_nested",), groups=("E",)))
    st = b.struct(s, decls, mechanisms=("E01_struct_grammar",), groups=("E",))
    b.add_definition(fscope, fname, "#D", st, mechanisms=("E01_struct_grammar",), groups=("E",))
    os = b.new_scope(fscope, fname)
    ov = b.add_field(os, fname, "f0", b.lit(os, p["w"]), mechanisms=("E01_override",), groups=("E",))
    u = b.add_field(fscope, fname, un, b.conjunction(fscope, [b.ident(fscope, "#D"), b.struct(os, [ov])]), mechanisms=("E01_struct_grammar",), groups=("E",))
    b.observe(u, ObservationKind.OUTPUT_FIELD, (un,))
    if tmpl == 3:
        os2 = b.new_scope(fscope, fname)
        ov2 = b.add_field(os2, fname, "f0", b.lit(os2, p["w"] + 1), mechanisms=("E01_override",), groups=("E",))
        v = b.add_field(fscope, fname, vn, b.conjunction(fscope, [b.ident(fscope, "#D"), b.struct(os2, [ov2])]), mechanisms=("E01_struct_grammar",), groups=("E",))
        b.observe(v, ObservationKind.OUTPUT_FIELD, (vn,))
    b.add_intended("E01_struct_grammar")
    return b.build()


def build_e02(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("E", "E02", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    rng = random.Random(p["seed"])
    us = b.new_scope(fscope, fname)
    decls = []
    for i, typ in enumerate(["int", "bool", "string"]):
        expr = _expr(b, us, rng, typ, int(p.get("depth", 1)))
        decls.append(b.add_field(us, fname, ["a", "b", "c"][i], expr, mechanisms=("E02_arith_bool_string_interp",), groups=("E",)))
    u = b.add_field(fscope, fname, "u", b.struct(us, decls, mechanisms=("E02_arith_bool_string_interp",), groups=("E",)), mechanisms=("E02_arith_bool_string_interp",), groups=("E",))
    b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.add_intended("E02_arith_bool_string_interp")
    return b.build()


def build_e03(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("E", "E03", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    rng = random.Random(p["seed"])
    us = b.new_scope(fscope, fname)

    def container(scope: int, depth: int) -> int:
        if depth <= 0:
            return b.lit(scope, rng.randint(1, 99))
        if depth % 2 == 0:
            s2 = b.new_scope(scope, fname)
            d = [b.add_field(s2, fname, f"k{i}", container(s2, depth - 1), mechanisms=("E03_list_nested_container",), groups=("E",)) for i in range(rng.randint(1, 3))]
            return b.struct(s2, d, mechanisms=("E03_list_nested_container",), groups=("E",))
        return b.list_expr(scope, [container(scope, depth - 1) for _ in range(rng.randint(1, 3))], mechanisms=("E03_list_nested_container",), groups=("E",))

    val = container(us, int(p.get("depth", 2)))
    f = b.add_field(us, fname, "u", val, mechanisms=("E03_list_nested_container",), groups=("E",))
    top = b.add_field(fscope, fname, "root", b.struct(us, [f]), mechanisms=("E03_list_nested_container",), groups=("E",))
    b.observe(top, ObservationKind.OUTPUT_FIELD, ("root",))
    b.add_intended("E03_list_nested_container")
    return b.build()


def build_e04(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("E", "E04", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    tmpl = int(p.get("template", 0))
    depth = int(p.get("depth", 1))
    fields = int(p.get("fields", 1))
    extra_leaf = int(p.get("extra_leaf", 1))
    chain = int(p.get("chain", 0))
    instances = int(p.get("instances", 1))
    node_handle = b.reserve_declaration(
        owner_scope=fscope,
        owner_container_id=root,
        file_id=fname,
        name="#Node",
        kind=NodeKind.DEFINITION,
    )
    s = b.new_scope(fscope, fname)
    decls = []
    if tmpl == 0:
        val = b.disjunction(s, [b.default_arm(s, b.lit(s, p["v"])), b.builtin_type(s, "int")])
    elif tmpl == 1:
        val = b.builtin_type(s, "int")
    else:
        val = b.lit(s, p["v"])
    decls.append(b.add_field(s, fname, "val", val, optional=True, mechanisms=("E04_definition_recursion",), groups=("E",)))
    if fields >= 2:
        decls.append(b.add_field(s, fname, "tag", b.binary(s, "+", b.ident(s, "val"), b.lit(s, p["k"])), optional=True, mechanisms=("E04_definition_recursion",), groups=("E",), derived=True))
    prev = "val"
    for j in range(chain):
        nm = "d" if j == 0 else f"d{j}"
        decls.append(b.add_field(s, fname, nm, b.binary(s, "+", b.ident(s, prev), b.lit(s, p["k"] + j)), optional=True, mechanisms=("E04_definition_recursion",), groups=("E",), derived=True))
        prev = nm
    if depth >= 2:
        decls.append(b.add_field(s, fname, "child", b.ident(s, "#Node"), optional=True, mechanisms=("E04_definition_recursion",), groups=("E",)))
    if depth >= 3:
        ls = b.new_scope(s, fname)
        ldecls = [
            b.add_field(ls, fname, "x", b.disjunction(ls, [b.default_arm(ls, b.lit(ls, 1)), b.builtin_type(ls, "int")]), mechanisms=("E04_leaf",), groups=("E",)),
            b.add_field(ls, fname, "y", b.binary(ls, "+", b.ident(ls, "x"), b.lit(ls, 1)), mechanisms=("E04_leaf",), groups=("E",), derived=True),
        ]
        for j in range(1, extra_leaf):
            ldecls.append(b.add_field(ls, fname, f"z{j}", b.lit(ls, p["w"] + j), mechanisms=("E04_leaf",), groups=("E",)))
        decls.append(b.add_field(s, fname, "leaf", b.struct(ls, ldecls), optional=True, mechanisms=("E04_leaf",), groups=("E",)))
    b.define_declaration(node_handle, b.struct(s, decls, mechanisms=("E04_definition_recursion",), groups=("E",)), mechanisms=("E04_definition_recursion",), groups=("E",))
    os = b.new_scope(fscope, fname)
    ov = b.add_field(os, fname, "val", b.lit(os, p["w"]), mechanisms=("E04_instance",), groups=("E",))
    rootf = b.add_field(fscope, fname, "root", b.conjunction(fscope, [b.ident(fscope, "#Node"), b.struct(os, [ov])]), mechanisms=("E04_definition_recursion",), groups=("E",))
    b.observe(rootf, ObservationKind.OUTPUT_FIELD, ("root",))
    if depth >= 2:
        for k in range(instances):
            nm = "nested" if k == 0 else f"nested{k}"
            ns = b.new_scope(fscope, fname)
            nv = b.add_field(ns, fname, "val", b.lit(ns, p["w"] + 1 + 2 * k), mechanisms=("E04_recursive_instance",), groups=("E",))
            cs = b.new_scope(ns, fname)
            cv = b.add_field(cs, fname, "val", b.lit(cs, p["w"] + 2 + 2 * k), mechanisms=("E04_recursive_instance",), groups=("E",))
            child = b.add_field(ns, fname, "child", b.struct(cs, [cv]), mechanisms=("E04_recursive_instance",), groups=("E",))
            nested = b.add_field(fscope, fname, nm, b.conjunction(fscope, [b.ident(fscope, "#Node"), b.struct(ns, [nv, child])]), mechanisms=("E04_recursive_instance",), groups=("E",))
            b.observe(nested, ObservationKind.OUTPUT_FIELD, (nm,))
    b.add_intended("E04_definition_recursion")
    return b.build()


def build_e05(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("E", "E05", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    tmpl = int(p.get("template", 0))
    nf = int(p.get("fields", 1))
    nbounds = int(p.get("bounds", 2))
    narms = int(p.get("arms", 2))
    defined = int(p.get("defined", 0))
    order = int(p.get("order", 0))
    armstyle = int(p.get("armstyle", 0))
    if tmpl == 0:
        us = b.new_scope(fscope, fname)
        rexpr = b.unary(us, "=~", b.lit(us, "^[a-z]+$"), prefix_bound=True)
        val = b.conjunction(us, [b.builtin_type(us, "string"), rexpr])
        sf = b.add_field(us, fname, "s", val, mechanisms=("E05_regex_bounds_type_conjunction",), groups=("E",))
        fields = []
        for j in range(nf):
            nm = "a" if j == 0 else f"a{j}"
            fields.append(b.add_field(us, fname, nm, b.lit(us, "abc"), mechanisms=("E05_regex",), groups=("E",)))
        decls = [sf] + (fields[::-1] if order else fields)
        u = b.add_field(fscope, fname, "u", b.struct(us, decls), mechanisms=("E05_regex",), groups=("E",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    elif tmpl == 1:
        bounds = [b.builtin_type(fscope, "int")]
        for j in range(nbounds):
            if j == 0:
                bounds.append(b.unary(fscope, ">", b.lit(fscope, max(0, p["v"] - 1)), prefix_bound=True))
            elif j == 1:
                bounds.append(b.unary(fscope, "<", b.lit(fscope, p["v"] + 3), prefix_bound=True))
            elif j == 2:
                bounds.append(b.unary(fscope, "!=", b.lit(fscope, p["v"] + 5), prefix_bound=True))
            else:
                bounds.append(b.unary(fscope, "!=", b.lit(fscope, p["v"] + 7), prefix_bound=True))
        if order:
            bounds = [bounds[0]] + bounds[1:][::-1]
        val = b.conjunction(fscope, bounds)
        if defined:
            b.add_definition(fscope, fname, "#Range", val, mechanisms=("E05_bounds",), groups=("E",))
            u = b.add_field(fscope, fname, "u", b.conjunction(fscope, [b.ident(fscope, "#Range"), b.lit(fscope, p["v"])]), mechanisms=("E05_bounds",), groups=("E",))
        else:
            u = b.add_field(fscope, fname, "u", val, mechanisms=("E05_bounds",), groups=("E",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    elif tmpl == 2:
        ds = b.new_scope(fscope, fname)
        bounds = [b.builtin_type(ds, "int")]
        for j in range(nbounds):
            if j == 0:
                bounds.append(b.unary(ds, ">", b.lit(ds, 0), prefix_bound=True))
            elif j == 1:
                bounds.append(b.unary(ds, "<", b.lit(ds, p["v"] + 1), prefix_bound=True))
            elif j == 2:
                bounds.append(b.unary(ds, "!=", b.lit(ds, p["v"] + 7), prefix_bound=True))
            else:
                bounds.append(b.unary(ds, "!=", b.lit(ds, p["v"] + 9), prefix_bound=True))
        if order:
            bounds = [bounds[0]] + bounds[1:][::-1]
        val = b.conjunction(ds, bounds)
        b.add_definition(fscope, fname, "#Small", val, mechanisms=("E05_bounds",), groups=("E",))
        u = b.add_field(fscope, fname, "u", b.conjunction(fscope, [b.ident(fscope, "#Small"), b.lit(fscope, max(1, p["v"]))]), mechanisms=("E05_bounds",), groups=("E",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
        if defined:
            v = b.add_field(fscope, fname, "v", b.lit(fscope, max(1, p["v"] + 1)), mechanisms=("E05_bounds",), groups=("E",))
            b.observe(v, ObservationKind.OUTPUT_FIELD, ("v",))
    else:
        arms = []
        for j in range(narms):
            if j % 2 == 0:
                lo = b.unary(fscope, ">", b.lit(fscope, p["v"] + j), prefix_bound=True)
                if armstyle == 0:
                    arms.append(b.conjunction(fscope, [b.builtin_type(fscope, "int"), lo]))
                else:
                    arms.append(lo)
            else:
                arms.append(b.builtin_type(fscope, "string"))
        if order:
            arms = arms[::-1]
        u = b.add_field(fscope, fname, "u", b.disjunction(fscope, arms), mechanisms=("E05_type_conjunction",), groups=("E",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.add_intended("E05_regex_bounds_type_conjunction")
    return b.build()


def build_e06(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("E", "E06", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    rng = random.Random(p["seed"])
    us = b.new_scope(fscope, fname)
    expr = _expr(b, us, rng, str(p.get("ty", "int")), int(p.get("depth", 1)))
    af = b.add_field(us, fname, "a", expr, mechanisms=("E06_mixed_expression",), groups=("E",))
    u = b.add_field(fscope, fname, "u", b.struct(us, [af]), mechanisms=("E06_mixed_expression",), groups=("E",))
    vs = b.new_scope(fscope, fname)
    cond = b.conditional(vs, b.lit(vs, True, "bool"), [b.add_field(vs, fname, "b", b.lit(vs, p["w"]), mechanisms=("E06_conditional",), groups=("E",))])
    v = b.add_field(fscope, fname, "v", b.struct(vs, [cond]), mechanisms=("E06_conditional",), groups=("E",))
    cs = b.new_scope(fscope, fname)
    fn = b.add_for_clause(cs, fscope, b.list_expr(fscope, [b.lit(fscope, 1), b.lit(fscope, 2)]), ["x"], file_id=fname, mechanisms=("E06_comp",), groups=("E",))
    comp = b.add_comprehension(fscope, [fn], b.binary(cs, "+", b.ident(cs, "x"), b.lit(cs, p["k"])), mechanisms=("E06_comp",), groups=("E",))
    w = b.add_field(fscope, fname, "w", b.list_expr(fscope, [comp]), mechanisms=("E06_comp",), groups=("E",))
    b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.observe(v, ObservationKind.OUTPUT_FIELD, ("v",))
    b.observe(w, ObservationKind.LIST_POSITION, ("w",))
    b.add_intended("E06_mixed_expression")
    return b.build()


BUILDERS = {
    "E01": build_e01,
    "E02": build_e02,
    "E03": build_e03,
    "E04": build_e04,
    "E05": build_e05,
    "E06": build_e06,
}
