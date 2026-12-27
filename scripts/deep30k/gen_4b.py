from __future__ import annotations

from dataclasses import asdict, dataclass
from typing import Any

from .generators import facts, make_base


@dataclass(frozen=True)
class ListBasisSpec:
    explicit_positions: tuple
    open_tail: object | None
    source_kind: str
    constraint_kind: str
    owner_reference: str


@dataclass(frozen=True)
class ListTemplateSpec:
    prefix: tuple
    comprehensions: tuple
    suffix: tuple
    owner_binding: str
    declaration_order: tuple


@dataclass(frozen=True)
class ComprehensionSpec:
    source: object
    key_binding: str | None
    value_binding: str
    clauses: tuple
    body: object


def _feature(family: str, label: str) -> list[str]:
    return [f"{family}_{label}"]


def _basis_text(spec: ListBasisSpec) -> str:
    elems = [str(x) for x in spec.explicit_positions]
    if spec.open_tail is not None:
        elems.append(str(spec.open_tail))
    return "[" + ", ".join(elems) + "]"


def _comp_text(comp: ComprehensionSpec) -> str:
    clauses = [f"for {comp.value_binding} in {comp.source}"]
    clauses.extend(comp.clauses)
    return " ".join(clauses) + " {" + str(comp.body) + "}"


def _template_text(spec: ListTemplateSpec) -> str:
    elems = [str(x) for x in spec.prefix]
    elems.extend(_comp_text(c) for c in spec.comprehensions)
    elems.extend(str(x) for x in spec.suffix)
    return "[" + ", ".join(elems) + "]"


def _b01(rng, slot, attempt, tier):
    n = rng.choice([0, 1, 2, 3, 4, 8])
    vals = [rng.randint(1, 9) for _ in range(n)]
    kind = rng.choice(["same_field", "conjunction", "direct"])
    body = rng.choice(["x", "x + 1", "{v: x}"])
    filt = rng.choice(["true", "x == 1", "x > 0"])
    basis = ListBasisSpec(tuple(vals), None, "literal", kind, "xs")
    comp = ComprehensionSpec("xs", None, "x", (f"if {filt}",), body)
    tpl = ListTemplateSpec((), (comp,), (), "xs", ("owner", "xs"))
    if kind == "same_field":
        src = f"u: {{\n  xs?: {_basis_text(basis)}\n  xs: {_template_text(tpl)}\n}}\n"
    elif kind == "conjunction":
        src = f"xs: {_basis_text(basis)} & {_template_text(tpl)}\n"
    else:
        src = f"u: {{\n  xs: {_template_text(tpl)} & {_basis_text(basis)}\n}}\n"
    ir = {
        "family": "B01",
        "basis": asdict(basis),
        "template": {
            "prefix": len(tpl.prefix),
            "suffix": len(tpl.suffix),
            "comps": 1,
            "order": list(tpl.declaration_order),
            "body": body,
            "filter": filt,
        },
        "variant": kind,
    }
    return make_base(
        group="B",
        family="B01",
        files={"main.cue": src},
        features=_feature("B01", "basis_direct_self"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            scope_depth=1,
            comprehension_depth=1,
            declaration_count=2,
            list_position_count=n,
        ),
        ir=ir,
    )


def _b02(rng, slot, attempt, tier):
    n = rng.choice([1, 2, 3, 4])
    vals = [rng.randint(1, 20) for _ in range(n)]
    order = rng.choice(["opt_first", "normal_first", "separate"])
    body = rng.choice(["x", "x + 2", "{v: x}"])
    basis = ListBasisSpec(tuple(vals), None, "literal", "optional", "xs")
    comp = ComprehensionSpec("xs", None, "x", ("if x > 0",), body)
    tpl = ListTemplateSpec((), (comp,), (), "xs", ("xs", "optional"))
    if order == "opt_first":
        src = f"u: {{\n  xs?: {_basis_text(basis)}\n  xs: {_template_text(tpl)}\n}}\n"
    elif order == "normal_first":
        src = f"u: {{\n  xs: {_template_text(tpl)}\n  xs?: {_basis_text(basis)}\n}}\n"
    else:
        src = f"base: {_basis_text(basis)}\nu: {{\n  xs?: base\n  xs: {_template_text(tpl)}\n}}\n"
    ir = {
        "family": "B02",
        "basis": asdict(basis),
        "order": order,
        "comps": 1,
        "body": body,
        "separate": order == "separate",
    }
    return make_base(
        group="B",
        family="B02",
        files={"main.cue": src},
        features=_feature("B02", "optional_order"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2,
            scope_depth=1,
            comprehension_depth=1,
            declaration_count=2,
            list_position_count=n,
        ),
        ir=ir,
    )


def _b03(rng, slot, attempt, tier):
    p = rng.choice([0, 1, 2, 3])
    prefix = tuple(rng.randint(1, 20) for _ in range(p))
    filt = rng.choice(["false", "x > 99", "x == 1", "x == 999"])
    body = rng.choice(["x", "x + 1"])
    basis = ListBasisSpec(tuple([rng.randint(1, 9) for _ in range(rng.choice([1, 2, 3]))]), None, "literal", "same_field", "xs")
    comp = ComprehensionSpec("xs", None, "x", (f"if {filt}",), body)
    tpl = ListTemplateSpec(prefix, (comp,), (), "xs", ("owner", "xs"))
    src = f"u: {{\n  xs?: {_basis_text(basis)}\n  xs: {_template_text(tpl)}\n}}\n"
    ir = {
        "family": "B03",
        "basis": asdict(basis),
        "prefix": p,
        "filter": filt,
        "body": body,
        "comps": 1,
    }
    return make_base(
        group="B",
        family="B03",
        files={"main.cue": src},
        features=_feature("B03", "prefix_zero_output"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            comprehension_depth=1,
            declaration_count=2,
            list_position_count=p + len(basis.explicit_positions),
        ),
        ir=ir,
    )


def _b04(rng, slot, attempt, tier):
    p = rng.choice([0, 1, 2])
    prefix = tuple(rng.randint(1, 9) for _ in range(p))
    filt = rng.choice(["x == 1", "x > 0", "true"])
    body = rng.choice(["x + 1", "2", "{v: x}"])
    basis_vals = [rng.randint(1, 9) for _ in range(rng.choice([2, 3, 4]))]
    open_or_abs = rng.choice(["concrete", "abstract"])
    if open_or_abs == "concrete":
        basis = ListBasisSpec(tuple(basis_vals), None, "literal", "conjunction", "xs")
        suffix_expr = f" & {_basis_text(basis)}"
    else:
        basis = ListBasisSpec(("int", "int"), None, "abstract", "conjunction", "xs")
        suffix_expr = " & [int, int]"
    comp = ComprehensionSpec("xs", None, "x", (f"if {filt}",), body)
    tpl = ListTemplateSpec(prefix, (comp,), (), "xs", ("owner", "xs"))
    src = f"xs: {_template_text(tpl)}{suffix_expr}\n"
    ir = {
        "family": "B04",
        "basis": asdict(basis),
        "prefix": p,
        "filter": filt,
        "body": body,
        "comps": 1,
    }
    return make_base(
        group="B",
        family="B04",
        files={"main.cue": src},
        features=_feature("B04", "nonzero_position_support"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            comprehension_depth=1,
            declaration_count=1,
            list_position_count=p + len(basis.explicit_positions),
        ),
        ir=ir,
    )


def _b05(rng, slot, attempt, tier):
    ncomp = rng.choice([1, 2, 3])
    p = rng.choice([0, 1, 2])
    s = rng.choice([0, 1, 2])
    prefix = tuple(rng.randint(1, 20) for _ in range(p))
    suffix = tuple(rng.randint(1, 20) for _ in range(s))
    comps = []
    for i in range(ncomp):
        filt = rng.choice(["false", "x == 1", "x > 0"])
        body = rng.choice(["x", "x + 1", "{v: x}"])
        comps.append(ComprehensionSpec("xs", None, "x", (f"if {filt}",), body))
    basis_vals = [rng.randint(1, 9) for _ in range(rng.choice([1, 2, 3]))]
    basis = ListBasisSpec(tuple(basis_vals), None, "literal", "same_field", "xs")
    tpl = ListTemplateSpec(prefix, tuple(comps), suffix, "xs", ("owner", "xs"))
    src = f"u: {{\n  xs?: {_basis_text(basis)}\n  xs: {_template_text(tpl)}\n}}\n"
    ir = {
        "family": "B05",
        "basis": asdict(basis),
        "prefix": p,
        "suffix": s,
        "comps": ncomp,
        "order": "suffix_multi",
    }
    return make_base(
        group="B",
        family="B05",
        files={"main.cue": src},
        features=_feature("B05", "suffix_multi_comprehension"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            comprehension_depth=1,
            declaration_count=2,
            list_position_count=p + s + len(basis.explicit_positions),
        ),
        ir=ir,
    )


def _b06(rng, slot, attempt, tier):
    p = rng.choice([0, 1, 2])
    prefix = tuple(rng.randint(1, 9) for _ in range(p))
    tail = rng.choice(["...int", "..."])
    n_vals = rng.choice([1, 2, 3])
    basis_vals = [rng.randint(1, 9) for _ in range(n_vals)]
    basis = ListBasisSpec(tuple(basis_vals), tail, "open", "conjunction", "xs")
    filt = rng.choice(["x == 1", "x > 0", "false"])
    comp = ComprehensionSpec("xs", None, "x", (f"if {filt}",), rng.choice(["x", "x + 1"]))
    tpl = ListTemplateSpec(prefix, (comp,), (), "xs", ("owner", "xs"))
    src = f"xs: {_template_text(tpl)} & {_basis_text(basis)}\n"
    if rng.random() < 0.3:
        src += "bad: [1, 2] & [int, int, int]\n"
    ir = {
        "family": "B06",
        "basis": asdict(basis),
        "prefix": p,
        "tail": tail,
        "filter": filt,
        "length": n_vals,
    }
    return make_base(
        group="B",
        family="B06",
        files={"main.cue": src},
        features=_feature("B06", "open_tail_length_conflict"),
        intent="negative" if "bad:" in src else "positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            comprehension_depth=1,
            declaration_count=2,
            list_position_count=p + n_vals,
        ),
        ir=ir,
    )


def _b07(rng, slot, attempt, tier):
    d = rng.randint(1, 60)
    k = rng.randint(1, 15)
    extra = rng.randint(1, 30)
    n_fields = rng.choice([1, 2, 3])
    template = rng.randrange(3)
    if template == 0:
        src = (
            "#Item: {\n"
            f"  x: *{d} | int\n"
            f"  y: x + {k}\n"
            "}\n"
            "u: {\n"
            "  xs?: [#Item]\n"
            "  xs: [for v in xs {v}]\n"
            f"  xs: [{{x: {extra}}}]\n"
            "}\n"
        )
    elif template == 1:
        fields = "\n".join(f"  f{i}: y + {i}" for i in range(n_fields))
        src = (
            "#Item: {\n"
            f"  x: *{d} | int\n"
            f"  y: x * {k}\n"
            f"{fields}\n"
            "}\n"
            f"xs?: [#Item]\n"
            "xs: [for v in xs {v & {x: 2}}]\n"
            f"xs: [{{x: {extra}}}]\n"
        )
    else:
        src = (
            "#Item: {\n"
            f"  x: {d}\n"
            f"  y: x + {k}\n"
            "}\n"
            "u: {\n"
            f"  xs: [{{x: {extra}}}, {d}]\n"
            "  ys: [for v in xs {v}]\n"
            "}\n"
        )
    ir = {
        "family": "B07",
        "template": template,
        "fields": n_fields,
        "has_optional": template == 0,
        "has_override": template in (0, 1),
        "extra": extra % 5,
    }
    return make_base(
        group="B",
        family="B07",
        files={"main.cue": src},
        features=_feature("B07", "struct_elements"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2,
            comprehension_depth=1,
            declaration_count=2 + n_fields,
            list_position_count=2,
        ),
        ir=ir,
    )


def _b08(rng, slot, attempt, tier):
    template = rng.randrange(4)
    a, b = rng.randint(1, 20), rng.randint(1, 20)
    if template == 0:
        choice = rng.choice(["1 | 2", "int | 3", f"{a} | {b}"])
        src = f"xs: [{choice}, {b}] & [1, 2]\n"
    elif template == 1:
        src = f"xs: [1, for x in xs if x == 1 {{2}}] & [int, 2]\n"
    elif template == 2:
        src = f"xs: [1, 2, 3][0:2]\n"
    else:
        src = f"xs: and([[1], [1, 2]]) & [1, 2]\n"
    ir = {
        "family": "B08",
        "template": template,
        "choice": "|" in src,
        "slice": ":2]" in src,
        "and_basis": "and(" in src,
    }
    return make_base(
        group="B",
        family="B08",
        files={"main.cue": src},
        features=_feature("B08", "choice_slice_and_or_basis"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            comprehension_depth=1 if "for " in src else 0,
            declaration_count=1,
            list_position_count=2,
            choice_count=1 if " | " in src else 0,
        ),
        ir=ir,
    )


def _b09(rng, slot, attempt, tier):
    d = rng.randint(1, 50)
    k = rng.randint(1, 10)
    template = rng.randrange(3)
    if template == 0:
        src = (
            f"#Box: {{\n  let base = [{d}, {d + 1}]\n  xs?: base\n  xs: [for x in xs {{x + {k}}}]\n}}\n"
            f"a: #Box & {{xs: [{d + 2}]}}\n"
            f"b: #Box\n"
        )
    elif template == 1:
        src = (
            "u: {\n"
            f"  let xs = [{d}, {d + 1}]\n"
            "  ys: [for x in xs {x + 1}]\n"
            "}\n"
            "v: {\n"
            f"  xs?: [{d + 1}]\n"
            "  xs: [for x in xs {x}]\n"
            "}\n"
        )
    else:
        src = (
            f"#Base: {{ vals: [{d}, {d + 1}] }}\n"
            f"a: {{\n  let alias = #Base\n  xs?: alias.vals\n  xs: [for x in xs {{x}}]\n}}\n"
        )
    ir = {
        "family": "B09",
        "template": template,
        "instances": 2 if template == 0 else 1,
        "alias": template == 2,
        "shadow": template == 1,
    }
    return make_base(
        group="B",
        family="B09",
        files={"main.cue": src},
        features=_feature("B09", "multi_instance_alias_shadow"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2,
            scope_depth=2,
            comprehension_depth=1,
            declaration_count=3,
            list_position_count=2,
        ),
        ir=ir,
    )


def _b10(rng, slot, attempt, tier):
    template = rng.randrange(5)
    d = rng.randint(1, 9)
    if template == 0:
        src = f"u: {{\n  xs?: [{d}]\n  xs: [for x in xs {{x}}]\n}}\n"
    elif template == 1:
        src = f"u: {{\n  xs?: [{d}]\n  ys: [for x in xs {{x}}]\n  xs: [for y in ys {{y}}]\n}}\n"
    elif template == 2:
        src = f"xs: [for x in xs {{x}}]\n"
    elif template == 3:
        src = f"u: {{\n  xs?: [{d}]\n  xs: [for x in xs if false {{x}}]\n}}\n"
    else:
        src = (
            f"#Item: {{ x: {d} }}\n"
            "u: {\n  xs?: [#Item]\n  xs: [for v in xs {v}]\n}\n"
        )
    ir = {
        "family": "B10",
        "template": template,
        "mutual": template == 1,
        "no_basis": template == 2,
        "nested": template == 4,
        "filter_false": template == 3,
    }
    return make_base(
        group="B",
        family="B10",
        files={"main.cue": src},
        features=_feature("B10", "cycle_safety_recovery"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2 if template == 1 else 1,
            comprehension_depth=1,
            scope_depth=1,
            declaration_count=2,
            list_position_count=1,
        ),
        ir=ir,
    )


_DISPATCH = {
    "B01": _b01,
    "B02": _b02,
    "B03": _b03,
    "B04": _b04,
    "B05": _b05,
    "B06": _b06,
    "B07": _b07,
    "B08": _b08,
    "B09": _b09,
    "B10": _b10,
}


def generate(family: str, slot: int, attempt: int, rng, tier: str) -> dict[str, Any]:
    return _DISPATCH[family](rng, slot, attempt, tier)
