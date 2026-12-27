"""Graph-first 4C lexical binding/scope family generators (C01-C09)."""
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
        "n": rng.randint(1, 4),
        "chain": rng.randint(1, 3),
        "ops": [rng.choice(["+", "-", "*"]) for _ in range(4)],
        "template": rng.randrange(4),
        "unused": rng.randint(1, 3),
        "body": rng.choice(["x", "add", "struct"]),
        "order": rng.choice(["forward", "shallow", "deep"]),
    }
    if family == "C01":
        p["template"] = rng.randrange(2)
        p["unused"] = rng.randint(1, 3)
        p["chain"] = rng.randint(1, 3)
        p["op"] = rng.choice(["+", "-", "*"])
        p["pack"] = rng.randrange(2)
        p["tag"] = rng.choice(["a", "b", "c", "d"])
    elif family == "C03":
        p["depth"] = rng.randint(2, 5)
        p["extras"] = rng.randint(0, 2)
        p["style"] = rng.choice(["ident", "binary", "mul"])
    elif family == "C04":
        p["template"] = rng.randrange(3)
        p["chain"] = rng.randint(1, 4)
    elif family == "C05":
        p["template"] = rng.randrange(4)
        p["plen"] = rng.randint(1, 2)
        p["fields"] = rng.randint(1, 3)
        p["wrap"] = rng.randrange(2)
        p["nlit"] = rng.randint(0, 3)
    elif family == "C06":
        p["template"] = rng.randrange(3)
        p["list_len"] = rng.randint(1, 3)
        p["letn"] = rng.randint(1, 2)
        p["fields"] = rng.randint(1, 2)
        p["filt"] = rng.randrange(2)
    elif family == "C07":
        p["template"] = rng.randrange(3)
        p["fields"] = rng.randint(1, 3)
        p["optional"] = rng.randrange(2)
        p["lets"] = rng.randint(1, 2)
        p["tag"] = rng.choice(["a", "b", "c", "d"])
        p["nlit"] = rng.randint(0, 2)
    elif family == "C08":
        p["template"] = rng.randrange(6)
        p["fields"] = rng.randint(1, 3)
        p["parts"] = rng.randint(2, 3)
        p["list_len"] = rng.randint(3, 5)
        p["nsel"] = rng.randint(1, 2)
    elif family == "C09":
        p["template"] = rng.randrange(4)
        p["n"] = rng.randint(2, 5)
        p["extra"] = rng.randint(1, 2)
        p["litn"] = rng.randint(0, 2)
    return p


def _neg_unreferenced(b: CaseBuilder, target_let: int, involved: tuple[int, ...]) -> None:
    b.set_intent(
        GenerationIntent.STATIC_NEGATIVE,
        NegativeWitness("UNREFERENCED_DECLARATION", target_let, involved, "static"),
    )


def build_c01(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C01", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    us = b.new_scope(fscope, fname)
    tmpl = int(p.get("template", 0))
    op = str(p.get("op", "+"))
    pack = int(p.get("pack", 0))
    un = f"u_{p.get('tag', 'a')}"
    if tmpl == 0:
        lets = [b.add_let(us, fname, "x0", b.lit(us, p["v"]), mechanisms=("C01_unused_let_vs_reference", "4C_static_let"), groups=("4C",))]
        last = "x0"
        for i in range(1, int(p.get("chain", 1))):
            nm = f"x{i}"
            lets.append(b.add_let(us, fname, nm, b.binary(us, op, b.ident(us, last), b.lit(us, p["k"] + i)), mechanisms=("C01_unused_let_vs_reference", "4C_static_let"), groups=("4C",)))
            last = nm
        af = b.add_field(us, fname, "a", b.ident(us, last), mechanisms=("C01_reference",), groups=("4C",))
        st = b.struct(us, [*lets, af], mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
        if pack:
            ip = b.new_scope(fscope, fname)
            inner = b.add_field(ip, fname, "inner", st, mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
            u = b.add_field(fscope, fname, un, b.struct(ip, [inner], mechanisms=("C01_unused_let_vs_reference",), groups=("4C",)), mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
        else:
            u = b.add_field(fscope, fname, un, st, mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, (un,))
    else:
        unused_node = b.add_let(us, fname, "unused_0", b.lit(us, p["v"]), mechanisms=("C01_unused_let",), groups=("4C",))
        used = b.add_let(us, fname, "used", b.lit(us, p["w"]), mechanisms=("C01_reference",), groups=("4C",))
        af = b.add_field(us, fname, "a", b.ident(us, "used"), mechanisms=("C01_reference",), groups=("4C",))
        extra_lets = []
        for i in range(1, int(p.get("unused", 1))):
            extra_lets.append(b.add_let(us, fname, f"unused_{i}", b.lit(us, p["v"] + i), mechanisms=("C01_unused_let",), groups=("4C",)))
        decls = [unused_node, used, *extra_lets, af]
        if int(p.get("chain", 1)) >= 2:
            decls.append(b.add_field(us, fname, "b", b.binary(us, op, b.ident(us, "used"), b.lit(us, p["k"])), mechanisms=("C01_reference",), groups=("4C",), derived=True))
        st = b.struct(us, decls, mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
        if pack:
            ip = b.new_scope(fscope, fname)
            inner = b.add_field(ip, fname, "inner", st, mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
            u = b.add_field(fscope, fname, un, b.struct(ip, [inner], mechanisms=("C01_unused_let_vs_reference",), groups=("4C",)), mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
        else:
            u = b.add_field(fscope, fname, un, st, mechanisms=("C01_unused_let_vs_reference",), groups=("4C",))
        _neg_unreferenced(b, unused_node, (unused_node, u))
        b.observe(u, ObservationKind.STATIC_DECLARATION, (un,), "static")
        b.add_intended("C01_unused_let", "C01_reference")
    if tmpl == 0:
        b.add_intended("C01_unused_let_vs_reference")
    return b.build()


def build_c02(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C02", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    us = b.new_scope(fscope, fname)
    chain = int(p.get("chain", 2))
    names = [f"f{i}" for i in range(chain)] + ["z"]
    ids: dict[str, int] = {}
    for nm in names:
        ids[nm] = b.reserve()
    for nm in names:
        b.declare_binding(us, nm, BindingKind.FIELD, ids[nm], fname)
    ops = list(p.get("ops") or ["+", "*"])
    # forward references: f0 -> f1 -> ... -> z
    for i in range(chain):
        rhs_name = names[i + 1]
        op = ops[i % len(ops)]
        expr = b.binary(us, op, b.ident(us, rhs_name), b.lit(us, p["k"] + i))
        b.finish_field(ids[names[i]], us, names[i], expr, mechanisms=("C02_forward_order_chain",), groups=("4C",), derived=True)
    b.finish_field(ids["z"], us, "z", b.lit(us, p["v"]), mechanisms=("C02_forward_order_chain",), groups=("4C",))
    st = b.struct(us, [ids[nm] for nm in names], mechanisms=("C02_forward_order_chain",), groups=("4C",))
    u = b.add_field(fscope, fname, "u", st, mechanisms=("C02_forward_order_chain",), groups=("4C",))
    b.observe(u, ObservationKind.DERIVED_FIELD, ("u", "f0"))
    b.add_intended("C02_forward_order_chain")
    return b.build()


def build_c03(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C03", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    depth = int(p.get("depth", 2))
    extras = int(p.get("extras", 0))
    style = str(p.get("style", "ident"))

    def make_level(scope: int, lvl: int) -> int:
        let_x = b.add_let(scope, fname, "x", b.lit(scope, p["v"] + lvl * p["k"]), mechanisms=("C03_scope_shadow", "4C_static_let"), groups=("4C",))
        decls = [let_x]
        if style == "ident":
            ref = b.ident(scope, "x")
        elif style == "binary":
            ref = b.binary(scope, p["ops"][lvl % len(p["ops"])], b.ident(scope, "x"), b.lit(scope, p["w"] + lvl))
        else:
            ref = b.binary(scope, "*", b.ident(scope, "x"), b.lit(scope, lvl + 2))
        decls.append(b.add_field(scope, fname, f"ref{lvl}", ref, mechanisms=("C03_shadow_chain",), groups=("4C",), derived=(style != "ident")))
        for j in range(extras):
            decls.append(b.add_field(scope, fname, f"e{lvl}_{j}", b.binary(scope, "+", b.ident(scope, "x"), b.lit(scope, j + 1)), mechanisms=("C03_shadow_chain",), groups=("4C",), derived=True))
        if lvl + 1 < depth:
            inner_scope = b.new_scope(scope, fname)
            inner_struct = make_level(inner_scope, lvl + 1)
            decls.append(b.add_field(scope, fname, "nested", inner_struct, mechanisms=("C03_scope_shadow",), groups=("4C",)))
        return b.struct(scope, decls, mechanisms=("C03_scope_shadow",), groups=("4C",))

    us = b.new_scope(fscope, fname)
    st_val = make_level(us, 0)
    u = b.add_field(fscope, fname, "u", st_val, mechanisms=("C03_scope_shadow",), groups=("4C",))
    b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.add_intended("C03_scope_shadow")
    return b.build()


def build_c04(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C04", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    us = b.new_scope(fscope, fname)
    tmpl = int(p.get("template", 0))
    if tmpl == 0:
        a = b.add_field(us, fname, "a", b.lit(us, p["v"]), alias_name="A", mechanisms=("C04_field_expr_alias",), groups=("4C",))
        prev = "A"
        chain_fields = [a]
        for i in range(int(p.get("chain", 1))):
            nm = f"b{i}"
            op = (p.get("ops") or ["+"])[i % len(p.get("ops") or ["+"])]
            val = b.binary(us, op, b.ident(us, prev), b.lit(us, p["k"] + i))
            chain_fields.append(b.add_field(us, fname, nm, val, mechanisms=("C04_alias_reference",), groups=("4C",), derived=True))
            prev = nm
        st = b.struct(us, chain_fields, mechanisms=("C04_field_expr_alias",), groups=("4C",))
    elif tmpl == 1:
        inner = b.new_scope(us, fname)
        bf = b.add_field(inner, fname, "b", b.lit(inner, p["v"]), mechanisms=("C04_expr_alias",), groups=("4C",))
        c = b.add_field(inner, fname, "c", b.lit(inner, p["w"]), mechanisms=("C04_expr_alias",), groups=("4C",))
        inner_struct = b.struct(inner, [bf, c])
        alias_node = b.expr_alias(us, "A", inner_struct, file_id=fname)
        a = b.add_field(us, fname, "a", alias_node, mechanisms=("C04_expr_alias",), groups=("4C",))
        sel = b.selector(us, b.ident(us, "A"), "b")
        bfield = b.add_field(us, fname, "projected", sel, mechanisms=("C04_alias_projection",), groups=("4C",), derived=True)
        st = b.struct(us, [a, bfield], mechanisms=("C04_field_expr_alias",), groups=("4C",))
    else:
        # field alias with a struct value and a chain of references to the alias
        inner = b.new_scope(us, fname)
        kf = b.add_field(inner, fname, "k", b.lit(inner, p["v"]), mechanisms=("C04_field_alias",), groups=("4C",))
        kn = b.add_field(inner, fname, "n", b.lit(inner, p["w"]), mechanisms=("C04_field_alias",), groups=("4C",))
        val = b.struct(inner, [kf, kn])
        a = b.add_field(us, fname, "a", val, alias_name="A", mechanisms=("C04_field_alias",), groups=("4C",))
        sel = b.selector(us, b.ident(us, "A"), "k")
        bf = b.add_field(us, fname, "b", b.binary(us, "+", sel, b.lit(us, p["k"])), mechanisms=("C04_alias_projection",), groups=("4C",), derived=True)
        st = b.struct(us, [a, bf])
    u = b.add_field(fscope, fname, "u", st, mechanisms=("C04_field_expr_alias",), groups=("4C",))
    b.observe(u, ObservationKind.DERIVED_FIELD, ("u", prev if tmpl == 0 else ("projected" if tmpl == 1 else "b")))
    b.add_intended("C04_field_expr_alias")
    return b.build()


def build_c05(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C05", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    us = b.new_scope(fscope, fname)
    tmpl = int(p.get("template", 0))
    plen = int(p.get("plen", 1))
    nf = int(p.get("fields", 1))
    nlit = int(p.get("nlit", 0))
    if tmpl in (0, 1):
        pid = b.reserve()
        p_scope = b.new_scope(us, fname)
        b.declare_binding(p_scope, "K", BindingKind.PATTERN_ALIAS, pid, fname, value_type="string")
        if tmpl == 0:
            pval = b.builtin_type(p_scope, "int")
        else:
            ps2 = b.new_scope(p_scope, fname)
            pdecls = [b.add_field(ps2, fname, "key", b.ident(ps2, "K"), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))]
            for j in range(1, nf):
                pdecls.append(b.add_field(ps2, fname, f"f{j}", b.lit(ps2, p["v"] + j), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",)))
            pval = b.struct(ps2, pdecls)
        b.put(pid, NodeKind.PATTERN_FIELD, us, (pval,), alias_name="K", pattern_type="string", mechanisms=("C05_pattern_alias",), semantic_groups=("4C",))
        decls = [pid]
        if plen >= 2:
            pid2 = b.reserve()
            p2_scope = b.new_scope(us, fname)
            b.declare_binding(p2_scope, "L", BindingKind.PATTERN_ALIAS, pid2, fname, value_type="string")
            b.put(pid2, NodeKind.PATTERN_FIELD, us, (b.builtin_type(p2_scope, "string"),), alias_name="L", pattern_type="string", mechanisms=("C05_pattern_alias",), semantic_groups=("4C",))
            decls.append(pid2)
        if tmpl == 0:
            af = b.add_field(us, fname, "a", b.lit(us, p["v"]), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))
        else:
            as2 = b.new_scope(us, fname)
            adecls = [b.add_field(as2, fname, "key", b.lit(as2, "a"), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))]
            for j in range(1, nf):
                adecls.append(b.add_field(as2, fname, f"f{j}", b.lit(as2, p["w"] + j), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",)))
            af = b.add_field(us, fname, "a", b.struct(as2, adecls), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))
        decls.append(af)
        for j in range(nlit):
            decls.append(b.add_field(us, fname, f"l{j}", b.lit(us, p["w"] + j), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",)))
        st = b.struct(us, decls, mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))
    elif tmpl == 2:
        letx = b.add_let(us, fname, "x", b.lit(us, "k"), mechanisms=("C05_dynamic_label",), groups=("4C",))
        dyn = b.add_field(us, fname, "", b.lit(us, p["v"]), dynamic_expr=b.ident(us, "x"), declare_binding=False, mechanisms=("C05_dynamic_label",), groups=("4C",))
        decls = [letx, dyn]
        for j in range(1, nf):
            decls.append(b.add_field(us, fname, f"f{j}", b.lit(us, p["w"] + j), mechanisms=("C05_dynamic_label",), groups=("4C",)))
        for j in range(nlit):
            decls.append(b.add_field(us, fname, f"l{j}", b.lit(us, p["w"] + j + 5), mechanisms=("C05_dynamic_label",), groups=("4C",)))
        st = b.struct(us, decls, mechanisms=("C05_dynamic_label",), groups=("4C",))
    else:
        letx = b.add_let(us, fname, "x", b.lit(us, p["k"] % 2), mechanisms=("C05_dynamic_index",), groups=("4C",))
        obj_s = b.new_scope(us, fname)
        odecls = [b.add_field(obj_s, fname, "k", b.lit(obj_s, p["v"]), mechanisms=("C05_dynamic_label",), groups=("4C",))]
        for j in range(1, nf):
            odecls.append(b.add_field(obj_s, fname, f"f{j}", b.lit(obj_s, p["w"] + j), mechanisms=("C05_dynamic_label",), groups=("4C",)))
        obj = b.add_field(us, fname, "obj", b.struct(obj_s, odecls), mechanisms=("C05_dynamic_label",), groups=("4C",))
        idx = b.index(us, b.ident(us, "obj"), b.ident(us, "x"))
        af = b.add_field(us, fname, "a", idx, mechanisms=("C05_dynamic_index",), groups=("4C",), derived=True)
        decls3 = [letx, obj, af]
        for j in range(nlit):
            decls3.append(b.add_field(us, fname, f"l{j}", b.lit(us, p["w"] + j + 5), mechanisms=("C05_dynamic_label",), groups=("4C",)))
        st = b.struct(us, decls3, mechanisms=("C05_dynamic_label",), groups=("4C",))
    if int(p.get("wrap", 0)) == 1:
        ws = b.new_scope(fscope, fname)
        inner = b.add_field(ws, fname, "inner", st, mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))
        u = b.add_field(fscope, fname, "u", b.struct(ws, [inner], mechanisms=("C05_pattern_dynamic_label",), groups=("4C",)), mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))
    else:
        u = b.add_field(fscope, fname, "u", st, mechanisms=("C05_pattern_dynamic_label",), groups=("4C",))
    b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.add_intended("C05_pattern_dynamic_label")
    return b.build()


def build_c06(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C06", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    tmpl = int(p.get("template", 0))
    list_len = int(p.get("list_len", 1))
    letn = int(p.get("letn", 1))
    nf = int(p.get("fields", 1))
    filt = int(p.get("filt", 0))
    src = b.list_expr(fscope, [b.lit(fscope, 1 + i) for i in range(max(1, list_len))])
    if tmpl == 0:
        cs = b.new_scope(fscope, fname)
        for_node = b.add_for_clause(cs, fscope, src, ["x"], file_id=fname, mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        clauses = [for_node]
        if filt:
            clauses.append(b.add_if_clause(cs, b.binary(cs, ">", b.ident(cs, "x"), b.lit(cs, 0))))
        letnode = b.add_clause_let(cs, fname, "y", b.lit(cs, p["v"]), mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        clauses.append(letnode)
        last = "y"
        if letn >= 2:
            letnode2 = b.add_clause_let(cs, fname, "z", b.binary(cs, "+", b.ident(cs, "y"), b.lit(cs, p["k"])), mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
            clauses.append(letnode2)
            last = "z"
        body = b.binary(cs, "+", b.ident(cs, "x"), b.ident(cs, last))
        comp = b.add_comprehension(fscope, clauses, body, mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        u = b.add_field(fscope, fname, "u", b.list_expr(fscope, [comp]), mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        b.observe(u, ObservationKind.LIST_POSITION, ("u",))
    elif tmpl == 1:
        cs = b.new_scope(fscope, fname)
        for_node = b.add_for_clause(cs, fscope, src, ["x"], file_id=fname, mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        letnode = b.add_clause_let(cs, fname, "y", b.lit(cs, p["v"]), mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        clauses = [for_node, letnode]
        if filt:
            clauses.append(b.add_if_clause(cs, b.binary(cs, ">", b.ident(cs, "x"), b.lit(cs, 0))))
        bs = b.new_scope(cs, fname)
        bdecls = [b.add_field(bs, fname, "a", b.binary(bs, "+", b.ident(bs, "x"), b.ident(bs, "y")), mechanisms=("C06_comp_body",), groups=("4C",))]
        for j in range(1, nf):
            bdecls.append(b.add_field(bs, fname, f"b{j}", b.binary(bs, "*", b.ident(bs, "y"), b.lit(bs, p["k"] + j)), mechanisms=("C06_comp_body",), groups=("4C",), derived=True))
        body = b.struct(bs, bdecls)
        comp = b.add_comprehension(cs, clauses, body, list_comp=False, mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        us = b.new_scope(fscope, fname)
        u = b.add_field(fscope, fname, "u", b.struct(us, [comp]), mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    else:
        cs = b.new_scope(fscope, fname)
        for_node = b.add_for_clause(cs, fscope, src, ["x"], file_id=fname, mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        bs = b.new_scope(cs, fname)
        bdecls = []
        let_y = b.add_let(bs, fname, "y", b.lit(bs, 2), mechanisms=("C06_comp_body_decl_let",), groups=("4C",))
        bdecls.append(let_y)
        last = "y"
        if letn >= 2:
            let_z = b.add_let(bs, fname, "z", b.binary(bs, "+", b.ident(bs, "y"), b.lit(bs, p["k"])), mechanisms=("C06_comp_body_decl_let",), groups=("4C",))
            bdecls.append(let_z)
            last = "z"
        bdecls.append(b.add_field(bs, fname, "a", b.binary(bs, "+", b.ident(bs, "x"), b.ident(bs, last)), mechanisms=("C06_comp_body",), groups=("4C",)))
        for j in range(1, nf):
            bdecls.append(b.add_field(bs, fname, f"b{j}", b.binary(bs, "*", b.ident(bs, last), b.lit(bs, p["k"] + j)), mechanisms=("C06_comp_body",), groups=("4C",), derived=True))
        body = b.struct(bs, bdecls)
        clauses = [for_node]
        if filt:
            clauses.append(b.add_if_clause(cs, b.binary(cs, ">", b.ident(cs, "x"), b.lit(cs, 0))))
        comp = b.add_comprehension(fscope, clauses, body, mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        u = b.add_field(fscope, fname, "u", b.list_expr(fscope, [comp]), mechanisms=("C06_for_clause_comp_body",), groups=("4C",))
        b.observe(u, ObservationKind.LIST_POSITION, ("u",))
    b.add_intended("C06_for_clause_comp_body")
    return b.build()


def build_c07(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C07", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    us = b.new_scope(fscope, fname)
    tmpl = int(p.get("template", 0))
    nf = int(p.get("fields", 1))
    lets = int(p.get("lets", 1))
    opt = int(p.get("optional", 0))
    un = f"u_{p.get('tag', 'a')}"
    nlit = int(p.get("nlit", 0))
    if tmpl == 0:
        letx = b.add_let(us, fname, "x", b.lit(us, p["v"]), mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",))
        decls = [letx]
        ref = "x"
        if lets >= 2:
            decls.append(b.add_let(us, fname, "y", b.binary(us, "+", b.ident(us, "x"), b.lit(us, p["k"])), mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",)))
            ref = "y"
        bs = b.new_scope(us, fname)
        fdecls = []
        for j in range(nf):
            nm = "a" if j == 0 else f"a{j}"
            fdecls.append(b.add_field(bs, fname, nm, b.binary(bs, "+", b.ident(bs, ref), b.lit(bs, j + 1)), optional=bool(opt), mechanisms=("C07_unexecuted_reference",), groups=("4C",)))
        cond = b.conditional(us, b.lit(us, False, "bool"), fdecls)
        decls.append(cond)
        for j in range(nlit):
            decls.append(b.add_field(us, fname, f"lit{j}", b.lit(us, p["w"] + j), mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",)))
        st = b.struct(us, decls, mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",))
        u = b.add_field(fscope, fname, un, st, mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, (un,))
    elif tmpl == 1:
        af_opt = b.add_field(us, fname, "a", b.builtin_type(us, "int"), optional=True, mechanisms=("C07_optional",), groups=("4C",))
        lett = b.add_let(us, fname, "t", b.ident(us, "a"), mechanisms=("C07_optional_reference",), groups=("4C",))
        decls = [af_opt, lett]
        bs = b.new_scope(us, fname)
        fdecls = []
        for j in range(nf):
            nm = "x" if j == 0 else f"x{j}"
            fdecls.append(b.add_field(bs, fname, nm, b.binary(bs, "+", b.ident(bs, "t"), b.lit(bs, j + 1)), optional=bool(opt), mechanisms=("C07_unexecuted_reference",), groups=("4C",)))
        cond = b.conditional(us, b.lit(us, False, "bool"), fdecls)
        decls.append(cond)
        for j in range(nlit):
            decls.append(b.add_field(us, fname, f"lit{j}", b.lit(us, p["w"] + j), mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",)))
        st = b.struct(us, decls, mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",))
        u = b.add_field(fscope, fname, un, st, mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, (un,))
    else:
        bs = b.new_scope(us, fname)
        bdecls = []
        unused = b.add_let(bs, fname, "unused", b.lit(bs, p["v"]), mechanisms=("C07_unused_in_unexecuted",), groups=("4C",))
        bdecls.append(unused)
        for j in range(nf):
            nm = "a" if j == 0 else f"a{j}"
            bdecls.append(b.add_field(bs, fname, nm, b.lit(bs, 2 + j), optional=bool(opt), mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",)))
        lit_fields = [b.add_field(us, fname, f"lit{j}", b.lit(us, p["w"] + j), mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",)) for j in range(nlit)]
        cond = b.conditional(us, b.lit(us, False, "bool"), bdecls)
        st = b.struct(us, [cond] + lit_fields, mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",))
        u = b.add_field(fscope, fname, un, st, mechanisms=("C07_shortcircuit_unexecuted_optional",), groups=("4C",))
        _neg_unreferenced(b, unused, (unused, cond, u))
        b.observe(u, ObservationKind.STATIC_DECLARATION, (un,), "static")
        b.add_intended("C07_unused_in_unexecuted", "C07_shortcircuit_unexecuted_optional")
        return b.build()
    b.add_intended("C07_shortcircuit_unexecuted_optional")
    return b.build()


def build_c08(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C08", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    us = b.new_scope(fscope, fname)
    tmpl = int(p.get("template", 0))
    nf = int(p.get("fields", 1))
    parts = int(p.get("parts", 2))
    list_len = int(p.get("list_len", 3))
    if tmpl == 0:
        letx = b.add_let(us, fname, "x", b.lit(us, p["v"]), mechanisms=("C08_selector_label_not_reference",), groups=("4C",))
        inner = b.new_scope(us, fname)
        idecls = [b.add_field(inner, fname, "x", b.lit(inner, 2), mechanisms=("C08_selector",), groups=("4C",))]
        for j in range(1, nf):
            idecls.append(b.add_field(inner, fname, f"f{j}", b.lit(inner, p["k"] + j), mechanisms=("C08_selector",), groups=("4C",)))
        af = b.add_field(us, fname, "a", b.struct(inner, idecls), mechanisms=("C08_selector",), groups=("4C",))
        bf = b.add_field(us, fname, "b", b.selector(us, b.ident(us, "a"), "x"), mechanisms=("C08_selector",), groups=("4C",), derived=True)
        decls = [letx, af, bf]
        for j in range(1, int(p.get("nsel", 1))):
            decls.append(b.add_field(us, fname, f"c{j}", b.selector(us, b.ident(us, "a"), "x"), mechanisms=("C08_selector",), groups=("4C",), derived=True))
        st = b.struct(us, decls, mechanisms=("C08_selector_label_not_reference",), groups=("4C",))
        u = b.add_field(fscope, fname, "u", st, mechanisms=("C08_selector_index_interp_call",), groups=("4C",))
        _neg_unreferenced(b, letx, (letx, u))
        b.observe(u, ObservationKind.STATIC_DECLARATION, ("u",), "static")
        b.add_intended("C08_selector_label_not_reference")
        return b.build()
    if tmpl == 1:
        letx = b.add_let(us, fname, "x", b.lit(us, "x"), mechanisms=("C08_index",), groups=("4C",))
        inner = b.new_scope(us, fname)
        idecls = [b.add_field(inner, fname, "x", b.lit(inner, 2), mechanisms=("C08_index",), groups=("4C",))]
        for j in range(1, nf):
            idecls.append(b.add_field(inner, fname, f"f{j}", b.lit(inner, p["k"] + j), mechanisms=("C08_index",), groups=("4C",)))
        af = b.add_field(us, fname, "a", b.struct(inner, idecls), mechanisms=("C08_index",), groups=("4C",))
        bf = b.add_field(us, fname, "b", b.index(us, b.ident(us, "a"), b.ident(us, "x")), mechanisms=("C08_index",), groups=("4C",), derived=True)
        st = b.struct(us, [letx, af, bf], mechanisms=("C08_index",), groups=("4C",))
    elif tmpl == 2 or tmpl == 3:
        letx = b.add_let(us, fname, "x", b.lit(us, p["v"]), mechanisms=("C08_interp",), groups=("4C",))
        text_parts = [f"value={i}:" for i in range(parts)]
        text_parts[-1] = "end="
        exprs = [b.ident(us, "x") for _ in range(parts - 1)]
        s = b.string_interp(us, text_parts, exprs, bytes_mode=(tmpl == 3))
        af = b.add_field(us, fname, "a", s, mechanisms=("C08_bytes_interp" if tmpl == 3 else "C08_interp",), groups=("4C",))
        decls = [letx, af]
        for j in range(1, nf):
            decls.append(b.add_field(us, fname, f"g{j}", b.lit(us, p["k"] + j), mechanisms=("C08_interp",), groups=("4C",)))
        st = b.struct(us, decls, mechanisms=("C08_interp",), groups=("4C",))
    elif tmpl == 4:
        letx = b.add_let(us, fname, "x", b.lit(us, p["v"]), mechanisms=("C08_call",), groups=("4C",))
        elems = [b.ident(us, "x")] + [b.lit(us, p["k"] + j) for j in range(max(0, nf - 1))]
        call = b.call(us, "len", [b.list_expr(us, elems)])
        af = b.add_field(us, fname, "a", call, mechanisms=("C08_call",), groups=("4C",), derived=True)
        st = b.struct(us, [letx, af], mechanisms=("C08_call",), groups=("4C",))
    else:
        lo = b.add_let(us, fname, "lo", b.lit(us, 0), mechanisms=("C08_slice",), groups=("4C",))
        hi = b.add_let(us, fname, "hi", b.lit(us, min(2, list_len)), mechanisms=("C08_slice",), groups=("4C",))
        xs = b.add_field(us, fname, "xs", b.list_expr(us, [b.lit(us, i + 1) for i in range(list_len)]), mechanisms=("C08_slice",), groups=("4C",))
        af = b.add_field(us, fname, "a", b.slice(us, b.ident(us, "xs"), b.ident(us, "lo"), b.ident(us, "hi")), mechanisms=("C08_slice",), groups=("4C",), derived=True)
        decls = [lo, hi, xs, af]
        for j in range(1, nf):
            decls.append(b.add_field(us, fname, f"g{j}", b.lit(us, p["k"] + j), mechanisms=("C08_slice",), groups=("4C",)))
        st = b.struct(us, decls, mechanisms=("C08_slice",), groups=("4C",))
    u = b.add_field(fscope, fname, "u", st, mechanisms=("C08_selector_index_interp_call",), groups=("4C",))
    b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.add_intended("C08_selector_index_interp_call")
    return b.build()


def build_c09(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("C", "C09", recipe=p, target_tier=p.get("tier", "deep"))
    fname, fscope, root = b.add_file("main.cue")
    us = b.new_scope(fscope, fname)
    n = int(p.get("n", 2))
    tmpl = int(p.get("template", 0))
    lets = []
    for i in range(n):
        lets.append(b.add_let(us, fname, f"x{i}", b.lit(us, p["v"] + i), mechanisms=("C09_priority_multi_decl", "4C_static_let"), groups=("4C",)))
    extra = []
    if tmpl == 0:
        af = b.add_field(us, fname, "a", b.lit(us, p["v"]), mechanisms=("C09_priority_multi_decl",), groups=("4C",))
        target = lets[0]
        extra = [af]
        for j in range(1, int(p.get("extra", 1))):
            extra.append(b.add_field(us, fname, f"b{j}", b.lit(us, p["w"] + j), mechanisms=("C09_priority_multi_decl",), groups=("4C",)))
    elif tmpl == 1:
        af_opt = b.add_field(us, fname, "a", b.builtin_type(us, "int"), optional=True, mechanisms=("C09_optional_priority",), groups=("4C",))
        lett = b.add_let(us, fname, "t", b.ident(us, "a"), mechanisms=("C09_optional_priority",), groups=("4C",))
        xf = b.add_field(us, fname, "x", b.lit(us, 2), mechanisms=("C09_priority_multi_decl",), groups=("4C",))
        extra = [af_opt, lett, xf]
        target = lets[0]
    elif tmpl == 2:
        af = b.add_field(us, fname, "a", b.ident(us, "x0"), mechanisms=("C09_reference",), groups=("4C",))
        bf = b.add_field(us, fname, "b", b.lit(us, p["v"]), mechanisms=("C09_priority_multi_decl",), groups=("4C",))
        extra = [af, bf]
        for j in range(1, int(p.get("extra", 1))):
            extra.append(b.add_field(us, fname, f"c{j}", b.binary(us, "+", b.ident(us, "x0"), b.lit(us, p["k"] + j)), mechanisms=("C09_reference",), groups=("4C",), derived=True))
        target = lets[1]
    else:
        bs = b.new_scope(us, fname)
        branch_let = b.add_let(bs, fname, "y", b.lit(bs, 1), mechanisms=("C09_unused_branch",), groups=("4C",))
        branch_a = b.add_field(bs, fname, "a", b.lit(bs, 2), mechanisms=("C09_priority_multi_decl",), groups=("4C",))
        branch_decls = [branch_let, branch_a]
        for j in range(1, int(p.get("extra", 1))):
            branch_decls.append(b.add_field(bs, fname, f"b{j}", b.lit(bs, 3 + j), mechanisms=("C09_priority_multi_decl",), groups=("4C",)))
        cond = b.conditional(us, b.lit(us, False, "bool"), branch_decls)
        extra = [cond]
        target = branch_let
    litn = int(p.get("litn", 0))
    lit_fields = [b.add_field(us, fname, f"lit{j}", b.lit(us, p["w"] + j + 9), mechanisms=("C09_priority_multi_decl",), groups=("4C",)) for j in range(litn)]
    st_children = [*lets, *extra, *lit_fields]
    st = b.struct(us, st_children, mechanisms=("C09_priority_multi_decl",), groups=("4C",))
    u = b.add_field(fscope, fname, "u", st, mechanisms=("C09_priority_multi_decl",), groups=("4C",))
    _neg_unreferenced(b, target, (target, u))
    b.observe(u, ObservationKind.STATIC_DECLARATION, ("u",), "static")
    b.add_intended("C09_priority_multi_decl")
    return b.build()


BUILDERS = {
    "C01": build_c01,
    "C02": build_c02,
    "C03": build_c03,
    "C04": build_c04,
    "C05": build_c05,
    "C06": build_c06,
    "C07": build_c07,
    "C08": build_c08,
    "C09": build_c09,
}
