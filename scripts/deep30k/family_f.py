"""Graph-first multi-file / package_dir family generators (F01-F06)."""
from __future__ import annotations

from typing import Any

from .builder import CaseBuilder
from .semantic_ir import (
    BindingKind,
    GenerationIntent,
    NegativeWitness,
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
        "n": rng.randint(2, 4),
        "template": rng.randrange(3),
        "bad": rng.random() < 0.3,
        "chain": rng.randint(1, 3),
        "mode": "multi_file",
        "inputs": [],
    }
    if family == "F01":
        p["template"] = rng.randrange(3)
        p["chain"] = rng.randint(1, 3)
        p["ops"] = [rng.choice(["+", "-", "*"]) for _ in range(3)]
        p["n"] = rng.randint(2, 4)
    elif family == "F02":
        p["template"] = rng.randrange(4)
        p["bad"] = p["template"] == 1
        p["fields"] = rng.randint(1, 2)
        p["letn"] = rng.randint(1, 2)
        p["op"] = rng.choice(["ident", "add"])
        p["tag"] = rng.choice(["e", "q", "r", "s"])
    elif family == "F03":
        p["template"] = rng.randrange(3)
        p["chain"] = rng.randint(1, 3)
        p["extra"] = rng.randint(0, 2)
        p["tag"] = rng.choice(["e", "q", "r", "s"])
        p.update(template=2, nlit=0, chain=rng.randint(1, 6), extra=rng.randint(0, 4))
    elif family == "F04":
        p["template"] = rng.randrange(3)
        p["fields"] = rng.randint(1, 2)
        p["body"] = rng.choice(["x", "struct"])
        p["instances"] = rng.randint(1, 2)
        p["order"] = rng.choice(["opt_first", "normal_first"])
        p["basis_len"] = rng.randint(1, 3)
    elif family == "F05":
        p["mode"] = "package_dir"
        p["inputs"] = ["app"]
        p["template"] = rng.randrange(3)
        p["chain"] = rng.randint(1, 3)
        p["fields"] = rng.randint(1, 2)
        p["letform"] = rng.randrange(2)
        p["ops"] = rng.choices(["+", "-", "*"], k=4)
        if target_tier == "deep":
            p.update(chain=3, letform=1)
    elif family == "F06":
        p["template"] = rng.randrange(3)
        p["bad"] = p["template"] == 2
        p["fields"] = rng.randint(1, 3)
        p["optional_fields"] = rng.randint(0, 1)
        p["neg_extra"] = rng.randint(1, 2)
        p["tag"] = rng.choice(["e", "q", "r", "s"])
    return p


def _pfield(b: CaseBuilder, fscope: int, fname: str, name: str, value: int, **kw: Any) -> int:
    return b.add_field(fscope, fname, name, value, binding_scope_id=b.package_scope, **kw)


def _pdef(b: CaseBuilder, fscope: int, fname: str, name: str, value: int, **kw: Any) -> int:
    return b.add_definition(fscope, fname, name, value, binding_scope_id=b.package_scope, **kw)


def build_f01(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("F", "F01", recipe=p, target_tier=p.get("tier", "deep"))
    fa, fa_scope, ra = b.add_file("a.cue", package="demo")
    fb, fb_scope, rb = b.add_file("b.cue", package="demo")
    declared: list[str] = []
    tmpl = int(p.get("template", 0))
    for i in range(int(p["n"])):
        nm = f"f{i}"
        val = b.lit(fa_scope, p["v"] + i * 3) if i % 2 == 0 else b.builtin_type(fa_scope, "int")
        if i % 2 == 1 and tmpl >= 1:
            val = b.disjunction(fa_scope, [b.default_arm(fa_scope, b.lit(fa_scope, p["w"] + i)), b.builtin_type(fa_scope, "int")])
        _pfield(b, fa_scope, fa, nm, val, mechanisms=("F01_package_fields",), groups=("F",))
        declared.append(nm)
    ops = p.get("ops") or ["+", "-", "*"]
    chain = int(p.get("chain", 1))
    prev = declared[0]
    derived_nodes = []
    for i in range(chain):
        nm = "derived" if i == 0 else f"derived_{i}"
        rhs = declared[(i + 1) % len(declared)]
        op = ops[i % len(ops)]
        if op not in ("+", "-", "*"):
            op = "+"
        if i == 0:
            expr = b.binary(fb_scope, op, b.ident(fb_scope, prev), b.ident(fb_scope, rhs))
        else:
            rhs2 = declared[(i + 2) % len(declared)]
            expr = b.binary(fb_scope, op, b.ident(fb_scope, prev), b.ident(fb_scope, rhs2))
        d = _pfield(b, fb_scope, fb, nm, expr, mechanisms=("F01_package_fields",), groups=("F",), derived=True)
        derived_nodes.append((nm, d))
        prev = nm
    for nm, d in derived_nodes:
        b.observe(d, ObservationKind.DERIVED_FIELD, (nm,))
    if tmpl >= 1:
        fc, fc_scope, rc = b.add_file("c.cue", package="demo")
        cf = _pfield(b, fc_scope, fc, "c", b.lit(fc_scope, p["w"]), mechanisms=("F01_package_fields",), groups=("F",))
        b.observe(cf, ObservationKind.OUTPUT_FIELD, ("c",))
        if tmpl == 2:
            df = _pfield(b, fc_scope, fc, "d", b.binary(fc_scope, "+", b.ident(fc_scope, "c"), b.lit(fc_scope, p["k"])), mechanisms=("F01_package_fields",), groups=("F",), derived=True)
            b.observe(df, ObservationKind.DERIVED_FIELD, ("d",))
    b.add_intended("F01_package_fields")
    return b.build()


def build_f02(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("F", "F02", recipe=p, target_tier=p.get("tier", "deep"))
    fa, fa_scope, ra = b.add_file("a.cue", package="p")
    fb, fb_scope, rb = b.add_file("b.cue", package="p")
    tmpl = int(p.get("template", 0))
    nf = int(p.get("fields", 1))
    letn = int(p.get("letn", 1))
    op = str(p.get("op", "ident"))
    tag = str(p.get("tag", "e"))
    an, bn, cn = f"a_{tag}", f"b_{tag}", f"c_{tag}"
    let_a = b.add_let(fa_scope, fa, "x", b.lit(fa_scope, p["v"]), private=True, mechanisms=("F02_file_private_let",), groups=("F",))
    decls_a = []
    ref_a = "x"
    if letn >= 2:
        b.add_let(fa_scope, fa, "y", b.binary(fa_scope, "+", b.ident(fa_scope, "x"), b.lit(fa_scope, p["k"])), private=True, mechanisms=("F02_file_private_let",), groups=("F",))
        ref_a = "y"
    for j in range(nf):
        nm = an if j == 0 else f"{an}{j}"
        if j == 0 and op == "add":
            val = b.binary(fa_scope, "+", b.ident(fa_scope, ref_a), b.lit(fa_scope, p["k"]))
        else:
            val = b.ident(fa_scope, ref_a)
        decls_a.append(_pfield(b, fa_scope, fa, nm, val, mechanisms=("F02_file_private_let",), groups=("F",), derived=(j > 0 or op == "add")))
    let_b = b.add_let(fb_scope, fb, "x", b.lit(fb_scope, p["w"]), private=True, mechanisms=("F02_file_private_let",), groups=("F",))
    if tmpl == 1:
        bf = _pfield(b, fb_scope, fb, bn, b.lit(fb_scope, p["w"] + 1), mechanisms=("F02_file_private_let",), groups=("F",))
        b.set_intent(GenerationIntent.STATIC_NEGATIVE, NegativeWitness("UNREFERENCED_DECLARATION", let_b, (let_b, bf), "static"))
        b.observe(let_b, ObservationKind.STATIC_DECLARATION, (bn, "x"), "static")
        b.observe(bf, ObservationKind.STATIC_DECLARATION, (bn,), "static")
    else:
        bf = _pfield(b, fb_scope, fb, bn, b.ident(fb_scope, "x"), mechanisms=("F02_file_private_let",), groups=("F",))
        b.observe(bf, ObservationKind.DERIVED_FIELD, (bn,))
    if tmpl == 2:
        fc, fc_scope, rc = b.add_file("c.cue", package="p")
        b.add_let(fc_scope, fc, "x", b.lit(fc_scope, p["v"] + p["k"]), private=True, mechanisms=("F02_file_private_let",), groups=("F",))
        cf = _pfield(b, fc_scope, fc, cn, b.ident(fc_scope, "x"), mechanisms=("F02_file_private_let",), groups=("F",))
        b.observe(cf, ObservationKind.DERIVED_FIELD, (cn,))
    elif tmpl == 3:
        fc, fc_scope, rc = b.add_file("c.cue", package="p")
        let_c = b.add_let(fc_scope, fc, "x", b.lit(fc_scope, p["w"] + p["k"]), private=True, mechanisms=("F02_file_private_let",), groups=("F",))
        cf = _pfield(b, fc_scope, fc, cn, b.lit(fc_scope, p["k"]), mechanisms=("F02_file_private_let",), groups=("F",))
        b.set_intent(GenerationIntent.STATIC_NEGATIVE, NegativeWitness("UNREFERENCED_DECLARATION", let_c, (let_c, cf), "static"))
        b.observe(let_c, ObservationKind.STATIC_DECLARATION, (cn, "x"), "static")
        b.observe(cf, ObservationKind.STATIC_DECLARATION, (cn,), "static")
    for j, node in enumerate(decls_a):
        b.observe(node, ObservationKind.DERIVED_FIELD, (an if j == 0 else f"{an}{j}",))
    b.add_intended("F02_file_private_let")
    return b.build()


def build_f03(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("F", "F03", recipe=p, target_tier=p.get("tier", "deep"))
    fa, fa_scope, ra = b.add_file("a.cue", package="p")
    fb, fb_scope, rb = b.add_file("b.cue", package="p")
    tmpl = int(p.get("template", 0))
    chain = int(p.get("chain", 1))
    extra = int(p.get("extra", 0))
    tag = str(p.get("tag", "e"))
    litn = int(p.get("nlit", 0))
    if tmpl == 0:
        let_a = b.add_let(fa_scope, fa, "rate", b.lit(fa_scope, p["v"]), private=True, mechanisms=("F03_same_binding_isolation",), groups=("F",))
        si = b.new_scope(fa_scope, fa)
        qty = b.add_field(si, fa, "qty", b.lit(si, p["k"]), mechanisms=("F03_same_binding_isolation",), groups=("F",))
        decls_i = [qty]
        prev = "qty"
        for i in range(chain):
            nm = "cost" if i == 0 else f"cost_{i}"
            decls_i.append(b.add_field(si, fa, nm, b.binary(si, "*", b.ident(si, prev), b.ident(si, "rate")), mechanisms=("F03_same_binding_isolation",), groups=("F",), derived=True))
            prev = nm
        item = _pfield(b, fa_scope, fa, f"item_{tag}", b.struct(si, decls_i), mechanisms=("F03_same_binding_isolation",), groups=("F",))
        let_b = b.add_let(fb_scope, fb, "rate", b.lit(fb_scope, p["w"]), private=True, mechanisms=("F03_same_binding_isolation",), groups=("F",))
        other = _pfield(b, fb_scope, fb, f"other_{tag}", b.ident(fb_scope, "rate"), mechanisms=("F03_same_binding_isolation",), groups=("F",))
        shared = _pfield(b, fb_scope, fb, "shared", b.lit(fb_scope, p["k"]), mechanisms=("F03_package_field",), groups=("F",))
        bref = _pfield(b, fb_scope, fb, f"bref_{tag}", b.binary(fb_scope, "+", b.ident(fb_scope, "shared"), b.lit(fb_scope, 1)), mechanisms=("F03_same_binding_isolation",), groups=("F",), derived=True)
        roots = [item, other, bref]
        for j in range(extra):
            roots.append(_pfield(b, fb_scope, fb, f"more_{tag}{j}", b.binary(fb_scope, "+", b.ident(fb_scope, "shared"), b.lit(fb_scope, 2 + j)), mechanisms=("F03_same_binding_isolation",), groups=("F",), derived=True))
        for j in range(litn):
            roots.append(_pfield(b, fb_scope, fb, f"lit_{tag}{j}", b.lit(fb_scope, p["w"] + j * 3), mechanisms=("F03_same_binding_isolation",), groups=("F",)))
    elif tmpl == 1:
        let_a = b.add_let(fa_scope, fa, "x", b.lit(fa_scope, p["v"]), private=True, mechanisms=("F03_same_binding_isolation",), groups=("F",))
        shared = _pfield(b, fa_scope, fa, "shared", b.lit(fa_scope, p["k"]), mechanisms=("F03_package_field",), groups=("F",))
        let_b = b.add_let(fb_scope, fb, "x", b.lit(fb_scope, p["w"]), private=True, mechanisms=("F03_same_binding_isolation",), groups=("F",))
        af = _pfield(b, fb_scope, fb, f"a_{tag}", b.ident(fb_scope, "x"), mechanisms=("F03_same_binding_isolation",), groups=("F",))
        bf = _pfield(b, fb_scope, fb, f"b_{tag}", b.ident(fb_scope, "shared"), mechanisms=("F03_same_binding_isolation",), groups=("F",))
        roots = [af, bf]
        for j in range(extra):
            roots.append(_pfield(b, fb_scope, fb, f"c_{tag}{j}", b.binary(fb_scope, "+", b.ident(fb_scope, "shared"), b.lit(fb_scope, j + 1)), mechanisms=("F03_same_binding_isolation",), groups=("F",), derived=True))
        for i in range(1, chain):
            roots.append(_pfield(b, fb_scope, fb, f"d_{tag}{i}", b.binary(fb_scope, "*", b.ident(fb_scope, "x"), b.lit(fb_scope, i + 1)), mechanisms=("F03_same_binding_isolation",), groups=("F",), derived=True))
        for j in range(litn):
            roots.append(_pfield(b, fb_scope, fb, f"lit_{tag}{j}", b.lit(fb_scope, p["w"] + j * 3), mechanisms=("F03_same_binding_isolation",), groups=("F",)))
    else:
        let_a = b.add_let(fa_scope, fa, "base", b.lit(fa_scope, p["v"]), private=True, mechanisms=("F03_same_binding_isolation",), groups=("F",))
        si = b.new_scope(fa_scope, fa)
        idecls = [b.add_field(si, fa, "a", b.ident(si, "base"), mechanisms=("F03_same_binding_isolation",), groups=("F",))]
        for j in range(1, chain):
            prev = "a" if j == 1 else f"a{j-1}"
            idecls.append(b.add_field(si, fa, f"a{j}", b.ident(si, prev)))
        item = _pfield(b, fa_scope, fa, f"item_{tag}", b.struct(si, idecls), mechanisms=("F03_same_binding_isolation",), groups=("F",))
        let_b = b.add_let(fb_scope, fb, "base", b.lit(fb_scope, p["w"]), private=True, mechanisms=("F03_same_binding_isolation",), groups=("F",))
        other = _pfield(b, fb_scope, fb, f"other_{tag}", b.ident(fb_scope, "base"), mechanisms=("F03_same_binding_isolation",), groups=("F",))
        roots = [item, other]
        for j in range(extra):
            prev = f"other_{tag}" if not j else f"copy{j-1}"
            roots.append(_pfield(b, fb_scope, fb, f"copy{j}", b.ident(fb_scope, prev), mechanisms=("F03_same_binding_isolation",), groups=("F",)))
        for j in range(litn):
            roots.append(_pfield(b, fb_scope, fb, f"lit_{tag}{j}", b.lit(fb_scope, p["v"] + j * 3), mechanisms=("F03_same_binding_isolation",), groups=("F",)))
    for r in roots:
        b.observe(r, ObservationKind.OUTPUT_FIELD, (str(b.nodes[r].attributes.get("name")),))
    b.add_intended("F03_same_binding_isolation")
    return b.build()


def build_f04(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("F", "F04", recipe=p, target_tier=p.get("tier", "deep"))
    fa, fa_scope, ra = b.add_file("a.cue", package="p")
    fb, fb_scope, rb = b.add_file("b.cue", package="p")
    tmpl = int(p.get("template", 0))
    nf = int(p.get("fields", 1))
    body_kind = str(p.get("body", "x"))
    instances = int(p.get("instances", 1))
    order = str(p.get("order", "opt_first"))
    basis_len = int(p.get("basis_len", 1))
    ds = b.new_scope(fa_scope, fa)
    xf = b.add_field(ds, fa, "x", b.disjunction(ds, [b.default_arm(ds, b.lit(ds, p["v"])), b.builtin_type(ds, "int")]), mechanisms=("F04_cross_file_list_comp",), groups=("F",))
    yf = b.add_field(ds, fa, "y", b.binary(ds, "+", b.ident(ds, "x"), b.lit(ds, p["k"])), mechanisms=("F04_cross_file_list_comp",), groups=("F",), derived=True)
    idecls = [xf, yf]
    for j in range(1, nf):
        idecls.append(b.add_field(ds, fa, f"z{j}", b.binary(ds, "+", b.ident(ds, "y"), b.lit(ds, j)), mechanisms=("F04_cross_file_list_comp",), groups=("F",), derived=True))
    _pdef(b, fa_scope, fa, "#Item", b.struct(ds, idecls, mechanisms=("F04_cross_file_list_comp",), groups=("F",)), mechanisms=("F04_cross_file_list_comp",), groups=("F",))
    inner_scope = b.new_scope(fb_scope, fb)
    opt2 = b.add_field(inner_scope, fb, "xs", b.list_expr(inner_scope, [b.ident(inner_scope, "#Item") for _ in range(basis_len)]), optional=True, mechanisms=("F04_cross_file_list_comp",), groups=("F",))
    cs2 = b.new_scope(inner_scope, fb)
    fn2 = b.add_for_clause(cs2, inner_scope, b.ident(inner_scope, "xs"), ["item"], file_id=fb, mechanisms=("F04_cross_file_list_comp"), groups=("F",))
    if body_kind == "x":
        comp_body = b.ident(cs2, "item")
    else:
        bs2 = b.new_scope(cs2, fb)
        vf2 = b.add_field(bs2, fb, "x", b.selector(bs2, b.ident(bs2, "item"), "x"), mechanisms=("F04_cross_file_list_comp",), groups=("F",))
        comp_body = b.struct(bs2, [vf2])
    comp2 = b.add_comprehension(inner_scope, [fn2], comp_body, mechanisms=("F04_cross_file_list_comp",), groups=("F",))
    norm2 = b.add_field(inner_scope, fb, "xs", b.list_expr(inner_scope, [comp2]), declare_binding=False, mechanisms=("F04_cross_file_list_comp",), groups=("F",))
    children = [opt2, norm2] if order == "opt_first" else [norm2, opt2]
    if tmpl >= 1:
        cnt = b.call(inner_scope, "len", [b.ident(inner_scope, "xs")])
        children.append(b.add_field(inner_scope, fb, "count", cnt, mechanisms=("F04_cross_file_list_comp",), groups=("F",)))
    if tmpl == 2:
        children.append(b.add_field(inner_scope, fb, "tag", b.lit(inner_scope, p["k"]), mechanisms=("F04_cross_file_list_comp",), groups=("F",)))
    u = _pfield(b, fb_scope, fb, "u", b.struct(inner_scope, children, mechanisms=("F04_cross_file_list_comp",), groups=("F",)), mechanisms=("F04_cross_file_list_comp",), groups=("F",))
    for k in range(instances):
        os = b.new_scope(fb_scope, fb)
        ov = b.add_field(os, fb, "x", b.lit(os, p["w"] + k * 5), mechanisms=("F04_cross_file_list_comp",), groups=("F",))
        nm = "a" if k == 0 else "b"
        inst = _pfield(b, fb_scope, fb, nm, b.conjunction(fb_scope, [b.ident(fb_scope, "#Item"), b.struct(os, [ov])]), mechanisms=("F04_cross_file_list_comp",), groups=("F",))
        b.observe(inst, ObservationKind.DERIVED_FIELD, (nm, "y"))
    b.observe(u, ObservationKind.LIST_POSITION, ("u", "xs"))
    b.add_intended("F04_cross_file_list_comp")
    return b.build()


def build_f05(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("F", "F05", recipe=p, target_tier=p.get("tier", "deep"))
    fm, fm_scope, rm = b.add_file("cue.mod/module.cue", package=None, is_module_metadata=True)
    m1 = b.add_field(fm_scope, fm, "module", b.lit(fm_scope, "example.com/m@v0"), mechanisms=("F05_local_module_import",), groups=("F",))
    lang_s = b.new_scope(fm_scope, fm)
    ver = b.add_field(lang_s, fm, "version", b.lit(lang_s, "v0.9.0"), mechanisms=("F05_local_module_import",), groups=("F",))
    lang = b.add_field(fm_scope, fm, "language", b.struct(lang_s, [ver]), mechanisms=("F05_local_module_import",), groups=("F",))
    dep_pkg = b.new_scope(None, "__dep_package__")
    fd, fd_scope, rd = b.add_file("dep/dep.cue", package="dep")
    b.scopes[fd_scope].parent_scope = dep_pkg
    ds = b.new_scope(fd_scope, fd)
    tmpl = int(p.get("template", 0))
    chain = int(p.get("chain", 1))
    nf = int(p.get("fields", 1))
    letform = int(p.get("letform", 0))
    if letform == 0:
        xfield = b.add_field(ds, fd, "x", b.disjunction(ds, [b.default_arm(ds, b.lit(ds, p["v"])), b.builtin_type(ds, "int")]), mechanisms=("F05_local_module_import",), groups=("F",))
        ddecls = [xfield]
    else:
        let_init = b.add_let(ds, fd, "seed", b.lit(ds, p["v"]), mechanisms=("F05_local_module_import",), groups=("F",))
        xfield = b.add_field(ds, fd, "x", b.disjunction(ds, [b.default_arm(ds, b.ident(ds, "seed")), b.builtin_type(ds, "int")]), mechanisms=("F05_local_module_import",), groups=("F",))
        ddecls = [let_init, xfield]
    prev = "x"
    for i in range(chain):
        nm = "y" if i == 0 else f"y{i}"
        ddecls.append(b.add_field(ds, fd, nm, b.binary(ds, p["ops"][i], b.ident(ds, prev), b.lit(ds, p["k"] + i)), mechanisms=("F05_local_module_import",), groups=("F",), derived=True))
        prev = nm
    for j in range(1, nf):
        ddecls.append(b.add_field(ds, fd, f"t{j}", b.lit(ds, p["w"] + j), optional=True, mechanisms=("F05_local_module_import",), groups=("F",)))
    if tmpl == 2:
        ddecls.append(b.add_field(ds, fd, "extra", b.lit(ds, p["w"] + p["k"]), mechanisms=("F05_local_module_import",), groups=("F",)))
    def_node = b.finish_field(b.reserve(), fd_scope, "#D", b.struct(ds, ddecls, mechanisms=("F05_local_module_import",), groups=("F",)), definition=True, mechanisms=("F05_local_module_import",), groups=("F",))
    b.declare_binding(dep_pkg, "#D", BindingKind.DEFINITION, def_node, fd, value_type="definition")
    fa, fa_scope, ra = b.add_file("app/main.cue", package="app")
    imp = b.add_import(fa, "example.com/m/dep")
    os = b.new_scope(fa_scope, fa)
    odecls = [b.add_field(os, fa, "x", b.lit(os, p["w"]), mechanisms=("F05_local_module_import",), groups=("F",))]
    for j in range(1, nf):
        odecls.append(b.add_field(os, fa, f"t{j}", b.lit(os, p["w"] + j), mechanisms=("F05_local_module_import",), groups=("F",)))
    base = b.selector(fa_scope, b.ident(fa_scope, "dep"), "#D")
    a = _pfield(b, fa_scope, fa, "a", b.conjunction(fa_scope, [base, b.struct(os, odecls)]), mechanisms=("F05_local_module_import",), groups=("F",))
    b.observe(a, ObservationKind.DERIVED_FIELD, ("a", prev))
    b.observe(def_node, ObservationKind.OUTPUT_FIELD, ("#D",))
    if tmpl == 1:
        os2 = b.new_scope(fa_scope, fa)
        ov2 = b.add_field(os2, fa, "x", b.lit(os2, p["w"] + 7), mechanisms=("F05_local_module_import",), groups=("F",))
        c = _pfield(b, fa_scope, fa, "b", b.conjunction(fa_scope, [b.selector(fa_scope, b.ident(fa_scope, "dep"), "#D"), b.struct(os2, [ov2])]), mechanisms=("F05_local_module_import",), groups=("F",))
        b.observe(c, ObservationKind.DERIVED_FIELD, ("b", prev))
    b.add_intended("F05_local_module_import")
    return b.build()


def build_f06(p: dict[str, Any]) -> SemanticCase:
    b = CaseBuilder("F", "F06", recipe=p, target_tier=p.get("tier", "deep"))
    fa, fa_scope, ra = b.add_file("a.cue", package="p")
    fb, fb_scope, rb = b.add_file("b.cue", package="p")
    tmpl = int(p.get("template", 0))
    nf = int(p.get("fields", 1))
    optf = int(p.get("optional_fields", 0))
    neg_extra = int(p.get("neg_extra", 1))
    tag = str(p.get("tag", "e"))
    if tmpl == 0:
        ds = b.new_scope(fa_scope, fa)
        xf = b.add_field(ds, fa, "x", b.builtin_type(ds, "int"), mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",))
        decls = [xf]
        for j in range(nf):
            nm = f"y_{tag}{j}"
            decls.append(b.add_field(ds, fa, nm, b.builtin_type(ds, "string"), optional=bool(optf), mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",)))
        closed = b.call(ds, "close", [b.struct(ds, decls, mechanisms=("F06_close",), groups=("F",))])
        _pdef(b, fa_scope, fa, "#Def", closed, mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",))
        os = b.new_scope(fb_scope, fb)
        odecls = [b.add_field(os, fb, "x", b.lit(os, 1), mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",))]
        for j in range(nf):
            nm = f"y_{tag}{j}"
            odecls.append(b.add_field(os, fb, nm, b.lit(os, f"s{p['w'] + j}"), mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",)))
        u = _pfield(b, fb_scope, fb, "u", b.conjunction(fb_scope, [b.ident(fb_scope, "#Def"), b.struct(os, odecls)]), mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    elif tmpl == 1:
        ds = b.new_scope(fa_scope, fa)
        decls = [b.add_field(ds, fa, "x", b.builtin_type(ds, "int"), mechanisms=("F06_hidden_open_boundary",), groups=("F",))]
        for j in range(nf):
            hs = b.new_scope(ds, fa)
            hz = b.add_field(hs, fa, "_z", b.lit(hs, p["k"] + j), mechanisms=("F06_hidden_open_boundary",), groups=("F",))
            decls.append(b.add_field(ds, fa, f"_hidden_{tag}{j}", b.struct(hs, [hz]), mechanisms=("F06_hidden_open_boundary",), groups=("F",)))
        _pdef(b, fa_scope, fa, "#Def", b.struct(ds, decls, mechanisms=("F06_hidden_open_boundary",), groups=("F",)), mechanisms=("F06_hidden_open_boundary",), groups=("F",))
        os2 = b.new_scope(fa_scope, fa)
        odecls = [b.add_field(os2, fa, "a", b.builtin_type(os2, "int"), mechanisms=("F06_open_def",), groups=("F",))]
        for j in range(1, nf):
            odecls.append(b.add_field(os2, fa, f"f_{tag}{j}", b.builtin_type(os2, "int"), mechanisms=("F06_open_def",), groups=("F",)))
        tail = b.list_tail(os2, open_struct=True)
        _pdef(b, fa_scope, fa, "#Open", b.struct(os2, [*odecls, tail], mechanisms=("F06_open_def",), groups=("F",)), mechanisms=("F06_open_def",), groups=("F",))
        bs = b.new_scope(fb_scope, fb)
        bx = b.add_field(bs, fb, "x", b.lit(bs, p["w"]), mechanisms=("F06_hidden_open_boundary",), groups=("F",))
        u = _pfield(b, fb_scope, fb, "u", b.conjunction(fb_scope, [b.ident(fb_scope, "#Def"), b.struct(bs, [bx])]), mechanisms=("F06_hidden_open_boundary",), groups=("F",))
        ws = b.new_scope(fb_scope, fb)
        wdecls = [b.add_field(ws, fb, "a", b.lit(ws, p["v"]), mechanisms=("F06_open_def",), groups=("F",))]
        for j in range(1, nf):
            wdecls.append(b.add_field(ws, fb, f"f_{tag}{j}", b.lit(ws, p["v"] + j), mechanisms=("F06_open_def",), groups=("F",)))
        wdecls.append(b.add_field(ws, fb, "b", b.lit(ws, p["v"] + 7), mechanisms=("F06_open_def",), groups=("F",)))
        w = _pfield(b, fb_scope, fb, "w", b.conjunction(fb_scope, [b.ident(fb_scope, "#Open"), b.struct(ws, wdecls)]), mechanisms=("F06_open_def",), groups=("F",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
        b.observe(w, ObservationKind.OUTPUT_FIELD, ("w",))
    else:
        ds = b.new_scope(fa_scope, fa)
        decls = [b.add_field(ds, fa, "x", b.builtin_type(ds, "int"), mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",))]
        for j in range(nf - 1):
            decls.append(b.add_field(ds, fa, f"y_{tag}{j}", b.lit(ds, p["k"] + j), optional=bool(optf), mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",)))
        closed = b.call(ds, "close", [b.struct(ds, decls, mechanisms=("F06_close",), groups=("F",))])
        _pdef(b, fa_scope, fa, "#Def", closed, mechanisms=("F06_cross_file_def_close_hidden",), groups=("F",))
        ws = b.new_scope(fa_scope, fa)
        inner = b.add_field(ws, fa, "inner", b.ident(ws, "#Def"), optional=True, mechanisms=("F06_optional_wrap",), groups=("F",))
        _pdef(b, fa_scope, fa, "#Wrap", b.struct(ws, [inner], mechanisms=("F06_optional_wrap",), groups=("F",)), mechanisms=("F06_optional_wrap",), groups=("F",))
        us = b.new_scope(fb_scope, fb)
        iscope = b.new_scope(us, fb)
        ix = b.add_field(iscope, fb, "x", b.lit(iscope, p["w"]), mechanisms=("F06_optional_wrap",), groups=("F",))
        iwrap = b.add_field(us, fb, "inner", b.struct(iscope, [ix]), mechanisms=("F06_optional_wrap",), groups=("F",))
        u = _pfield(b, fb_scope, fb, "u", b.conjunction(fb_scope, [b.ident(fb_scope, "#Wrap"), b.struct(us, [iwrap])]), mechanisms=("F06_optional_wrap",), groups=("F",))
        bads = b.new_scope(fb_scope, fb)
        bdecls = []
        for j in range(neg_extra):
            bdecls.append(b.add_field(bads, fb, f"extra_{tag}{j}", b.lit(bads, p["w"] + 2 + j), mechanisms=("F06_closed_extra",), groups=("F",)))
        extra = bdecls[0]
        bad_conj = b.conjunction(fb_scope, [b.ident(fb_scope, "#Def"), b.struct(bads, bdecls, mechanisms=("F06_override",), groups=("F",))])
        bad = _pfield(b, fb_scope, fb, "bad", bad_conj, mechanisms=("F06_closed_extra",), groups=("F",))
        b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE, NegativeWitness("CLOSEDNESS_CONFLICT", extra, (extra, closed, bad_conj), "static"))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
        b.observe(bad, ObservationKind.CONSTRAINT_CONFLICT, ("bad",), "static")
    b.add_intended("F06_cross_file_def_close_hidden")
    return b.build()


BUILDERS = {
    "F01": build_f01,
    "F02": build_f02,
    "F03": build_f03,
    "F04": build_f04,
    "F05": build_f05,
    "F06": build_f06,
}
