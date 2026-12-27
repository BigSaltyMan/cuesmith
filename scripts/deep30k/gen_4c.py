from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Any

from .generators import facts, make_base


@dataclass
class GenBinding:
    binding_id: int
    name: str
    kind: str
    owner_scope_id: int
    usage_policy: str


@dataclass
class GenScope:
    scope_id: int
    parent_id: int | None
    bindings: list[GenBinding] = field(default_factory=list)


def _feature(family: str, label: str) -> list[str]:
    return [f"{family}_{label}"]


def _scope_ir(scopes: list[GenScope]) -> list[dict[str, Any]]:
    return [
        {
            "scope_id": s.scope_id,
            "parent_id": s.parent_id,
            "bindings": [
                {
                    "binding_id": b.binding_id,
                    "name": b.name,
                    "kind": b.kind,
                    "owner_scope_id": b.owner_scope_id,
                    "usage_policy": b.usage_policy,
                }
                for b in s.bindings
            ],
        }
        for s in scopes
    ]


def _c01(rng, slot, attempt, tier):
    template = rng.randrange(4)
    n_unused = rng.randint(1, 3)
    n_used = rng.randint(0, 3)
    v = rng.randint(1, 80)
    scopes = [GenScope(0, None)]
    bindings: list[GenBinding] = []
    lines: list[str] = ["u: {"]
    bid = 0
    for i in range(n_unused):
        name = f"unused_{i}"
        bindings.append(GenBinding(bid, name, "DeclLet", 0, "RequireReference"))
        bid += 1
        lines.append(f"  let {name} = {v + i}")
    for i in range(n_used):
        name = f"used_{i}"
        bindings.append(GenBinding(bid, name, "DeclLet", 0, "RequireReference"))
        bid += 1
        lines.append(f"  let {name} = {v + i + 1}")
        lines.append(f"  f{i}: {name}")
    if template == 3 and n_unused > 0:
        lines.append("  extra: 1")
    lines.append("}")
    if template == 1:
        lines.insert(1, f"  a: {v}")
    elif template == 2:
        lines.insert(1, f"  aa: {v}")
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C01",
        "template": template,
        "unused": n_unused,
        "used": n_used,
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C01",
        files={"main.cue": src},
        features=_feature("C01", "unused_let_vs_reference"),
        intent="negative" if n_unused > 0 else "positive",
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=1,
            scope_depth=1,
            declaration_count=1 + n_unused + n_used,
        ),
        ir=ir,
    )


def _c02(rng, slot, attempt, tier):
    chain = rng.randint(1, 3)
    order = rng.choice(["forward", "backward"])
    v = rng.randint(1, 80)
    scopes = [GenScope(0, None)]
    bindings: list[GenBinding] = []
    decls: list[str] = []
    for i in range(chain):
        prev = "a" if i == 0 else f"x{i - 1}"
        bindings.append(GenBinding(i, f"x{i}", "DeclLet", 0, "RequireReference"))
        decls.append(f"  let x{i} = {v + i}" if i == 0 else f"  let x{i} = {prev} + {i}")
    fields: list[str] = []
    # forward top field references final chain binding
    fields.append(f"  a: x{chain - 1}")
    if rng.random() < 0.5:
        fields.append(f"  b: x0")
    lines = ["u: {"]
    if order == "forward":
        lines.extend(fields)
        lines.extend(decls)
    else:
        lines.extend(decls)
        lines.extend(fields)
    lines.append("}")
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C02",
        "chain": chain,
        "order": order,
        "extra_use": len(fields) > 1,
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C02",
        files={"main.cue": src},
        features=_feature("C02", "forward_order_chain"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=chain,
            scope_depth=1,
            declaration_count=1 + chain,
        ),
        ir=ir,
    )


def _c03(rng, slot, attempt, tier):
    depth = rng.randint(1, 2 if tier != "deep" else 3)
    mode = rng.choice(["outer_unused", "inner_unused", "both_used", "sibling"])
    v = rng.randint(1, 80)
    scopes = [GenScope(0, None)]
    bindings: list[GenBinding] = []
    bid = 0
    lines = ["u: {"]
    lines.append(f"  let x = {v}")
    bindings.append(GenBinding(bid, "x", "DeclLet", 0, "RequireReference"))
    bid += 1
    outer_used_ref = False
    if mode in ("both_used", "sibling"):
        lines.append("  outer: x")
        outer_used_ref = True
    parent = 0
    for d in range(1, depth + 1):
        scopes.append(GenScope(d, parent))
        lines.append("  " * (d + 1) + f"c{d}: {{")
        lines.append("  " * (d + 2) + f"let x = {v + d}")
        bindings.append(GenBinding(bid, f"x_d{d}", "DeclLet", d, "RequireReference"))
        bid += 1
        used_inner = mode != "inner_unused" or d < depth
        if used_inner:
            lines.append("  " * (d + 2) + f"a: x + {d}")
        else:
            lines.append("  " * (d + 2) + f"a: {d}")
        lines.append("  " * (d + 1) + "}")
        parent = d
    if mode == "sibling":
        lines.append("v: {")
        lines.append(f"  let x = {v + 9}")
        lines.append("  a: x")
        lines.append("}")
        scopes.append(GenScope(depth + 1, 0))
        bindings.append(GenBinding(bid, "x_sibling", "DeclLet", depth + 1, "RequireReference"))
    lines.append("}")
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C03",
        "depth": depth,
        "mode": mode,
        "outer_ref": outer_used_ref,
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C03",
        files={"main.cue": src},
        features=_feature("C03", "scope_shadow"),
        intent="negative" if mode == "outer_unused" or (mode == "inner_unused" and depth > 1) else "positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=1 + depth,
            scope_depth=1 + depth,
            declaration_count=3 + depth,
        ),
        ir=ir,
    )


def _c04(rng, slot, attempt, tier):
    template = rng.randrange(4)
    v = rng.randint(1, 50)
    scopes = [GenScope(0, None)]
    bindings: list[GenBinding] = []
    if template == 0:
        lines = ["u: {", f"  A=a: {v}", "  b: A", "}"]
        bindings.append(GenBinding(0, "A", "FieldAlias", 0, "RequireReference"))
        intent = "positive"
    elif template == 1:
        lines = ["u: {", f"  A=a: {v}", "}"]
        bindings.append(GenBinding(0, "A", "FieldAlias", 0, "RequireReference"))
        intent = "negative"
    elif template == 2:
        lines = ["u: {", f"  a: A={v}", "  c: A", "}"]
        bindings.append(GenBinding(0, "A", "ExprAlias", 0, "RequireReference"))
        intent = "positive"
    else:
        lines = ["u: {", f"  a: A={{b: {v}}}", f"  b: B={v}", "  c: A.b + B", "}"]
        bindings.extend(
            [
                GenBinding(0, "A", "ExprAlias", 0, "RequireReference"),
                GenBinding(1, "B", "ExprAlias", 0, "RequireReference"),
            ]
        )
        intent = "positive"
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C04",
        "template": template,
        "aliases": len(bindings),
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C04",
        files={"main.cue": src},
        features=_feature("C04", "field_expr_alias"),
        intent=intent,
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=1,
            scope_depth=1,
            declaration_count=2 + len(bindings),
        ),
        ir=ir,
    )


def _c05(rng, slot, attempt, tier):
    template = rng.randrange(4)
    v = rng.randint(1, 40)
    scopes = [GenScope(0, None)]
    bindings: list[GenBinding] = []
    if template == 0:
        lines = ["u: {", "  [K=string]: int", f"  a: {v}", "}"]
        bindings.append(GenBinding(0, "K", "PatternAlias", 0, "ResolveOnly"))
        intent = "positive"
    elif template == 1:
        lines = ["u: {", "  [K=string]: { key: K }", f"  a: {{key: \"a\"}}", "}"]
        bindings.append(GenBinding(0, "K", "PatternAlias", 0, "ResolveOnly"))
        intent = "positive"
    elif template == 2:
        lines = ["u: {", f"  let x = \"k\"", "  (x): 2", "}"]
        bindings.append(GenBinding(0, "x", "DeclLet", 0, "RequireReference"))
        intent = "positive"
    else:
        lines = ["u: {", f"  let x = \"k\"", f"  obj: {{k: {v}}}", "  a: obj[x]", "}"]
        bindings.append(GenBinding(0, "x", "DeclLet", 0, "RequireReference"))
        intent = "positive"
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C05",
        "template": template,
        "pattern": template < 2,
        "dynamic": template in (2, 3),
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C05",
        files={"main.cue": src},
        features=_feature("C05", "pattern_dynamic_label"),
        intent=intent,
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=1,
            scope_depth=1,
            declaration_count=2 + len(bindings),
            comprehension_depth=0,
        ),
        ir=ir,
    )


def _c06(rng, slot, attempt, tier):
    template = rng.randrange(4)
    n = rng.randint(1, 3)
    v = rng.randint(1, 30)
    scopes = [GenScope(0, None), GenScope(1, 0)]
    bindings = [GenBinding(0, "x", "IterationValue", 1, "ResolveOnly")]
    if template == 0:
        lines = [f"u: [for x in [1] let y = {v} {{x}}]"]
        bindings.append(GenBinding(1, "y", "ClauseLet", 1, "ResolveOnly"))
    elif template == 1:
        lines = [
            "u: {",
            f"  for x in [1] let y = {v} {{",
            "    a: x",
            "  }",
            "}",
        ]
        bindings.append(GenBinding(1, "y", "ClauseLet", 1, "ResolveOnly"))
    elif template == 2:
        lines = [
            "u: [for x in [1] {",
            "  let y = 2",
            "  a: x",
            "}]",
        ]
        bindings.append(GenBinding(1, "y", "DeclLet", 1, "RequireReference"))
    else:
        vals = ", ".join(str(i + 1) for i in range(n))
        lines = [f"u: {{ for x in [{vals}] let z = x + 1 {{ a: z }} }}"]
        bindings.append(GenBinding(1, "z", "ClauseLet", 1, "ResolveOnly"))
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C06",
        "template": template,
        "length": n,
        "body_decl": template == 2,
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C06",
        files={"main.cue": src},
        features=_feature("C06", "for_clause_comp_body"),
        intent="negative" if template == 2 else "positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            scope_depth=2,
            comprehension_depth=1,
            declaration_count=2,
            list_position_count=n,
        ),
        ir=ir,
    )


def _c07(rng, slot, attempt, tier):
    template = rng.randrange(5)
    v = rng.randint(1, 50)
    cond = rng.choice(["false", "true || x == 1", "false && x == 1", "true"])
    scopes = [GenScope(0, None)]
    bindings = [GenBinding(0, "x", "DeclLet", 0, "RequireReference")]
    if template == 0:
        lines = ["u: {", f"  let x = {v}", "  if false {", "    a: x", "  }", "}"]
        intent = "positive"
    elif template == 1:
        lines = ["u: {", f"  let x = {v}", f"  if {cond} {{", "    a: 1", "  }", "}"]
        intent = "positive"
    elif template == 2:
        lines = ["u: {", "  if false {", f"    let x = {v}", "    a: 2", "  }", "}"]
        bindings = [GenBinding(0, "x", "DeclLet", 1, "RequireReference")]
        intent = "negative"
    elif template == 3:
        lines = ["u: {", f"  let x = {v}", "  a?: x", "}"]
        intent = "positive"
    else:
        lines = [
            "u: {",
            "  a?: int",
            f"  let t = a",
            "  if false {",
            "    x: t",
            "  }",
            "}",
        ]
        bindings = [GenBinding(0, "t", "DeclLet", 0, "RequireReference")]
        intent = "positive"
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C07",
        "template": template,
        "condition": cond,
        "nested": template in (0, 2, 4),
        "optional": template in (3, 4),
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C07",
        files={"main.cue": src},
        features=_feature("C07", "shortcircuit_unexecuted_optional"),
        intent=intent,
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=1,
            scope_depth=2 if template in (0, 2, 4) else 1,
            declaration_count=2,
        ),
        ir=ir,
    )


def _c08(rng, slot, attempt, tier):
    template = rng.randrange(6)
    v = rng.randint(1, 30)
    scopes = [GenScope(0, None)]
    bindings = [GenBinding(0, "x", "DeclLet", 0, "RequireReference")]
    if template == 0:
        lines = ["u: {", f"  let x = {v}", "  a: {\"x\": 2}", "  b: a.x", "}"]
        intent = "negative"
    elif template == 1:
        lines = ["u: {", f"  let x = {v}", "  a: {\"x\": 2}", "  b: a[x]", "}"]
        intent = "positive"
    elif template == 2:
        lines = ["u: {", f"  let x = {v}", "  a: \"value=\\(x)\"", "}"]
        intent = "positive"
    elif template == 3:
        lines = ["u: {", f"  let x = {v}", "  a: 'value=\\(x)'", "}"]
        intent = "positive"
    elif template == 4:
        lines = ["u: {", f"  let x = {v}", "  a: len([x])", "}"]
        intent = "positive"
    else:
        lines = ["u: {", f"  let lo = 0", f"  let hi = 1", "  xs: [1, 2]", "  a: xs[lo:hi]", "}"]
        bindings = [
            GenBinding(0, "lo", "DeclLet", 0, "RequireReference"),
            GenBinding(1, "hi", "DeclLet", 0, "RequireReference"),
        ]
        intent = "positive"
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C08",
        "template": template,
        "selector": template == 0,
        "index": template == 1,
        "interp": template in (2, 3),
        "call": template == 4,
        "slice": template == 5,
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C08",
        files={"main.cue": src},
        features=_feature("C08", "selector_index_interp_call"),
        intent=intent,
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=1,
            scope_depth=1,
            declaration_count=2 + len(bindings),
        ),
        ir=ir,
    )


def _c09(rng, slot, attempt, tier):
    n = rng.randint(2, 4)
    template = rng.randrange(4)
    v = rng.randint(1, 40)
    scopes = [GenScope(0, None)]
    bindings = []
    lines = ["u: {"]
    for i in range(n):
        lines.append(f"  let x{i} = {v + i}")
        bindings.append(GenBinding(i, f"x{i}", "DeclLet", 0, "RequireReference"))
    if template == 0:
        lines.append(f"  a: {v}")
    elif template == 1:
        lines.append("  a?: int")
        lines.append("  let t = a")
        bindings.append(GenBinding(n, "t", "DeclLet", 0, "RequireReference"))
        lines.append("  x: 2")
    elif template == 2:
        lines.append(f"  a: x0")
        lines.append(f"  b: {v}")
    else:
        lines.append("  if false {")
        lines.append("    let y = 1")
        lines.append("    a: 2")
        lines.append("  }")
        bindings.append(GenBinding(n, "y", "DeclLet", 1, "RequireReference"))
    lines.append("}")
    scopes[0].bindings = bindings
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "C09",
        "template": template,
        "unused": n if template != 2 else n - 1,
        "priority_optional": template == 1,
        "scopes": _scope_ir(scopes),
    }
    return make_base(
        group="C",
        family="C09",
        files={"main.cue": src},
        features=_feature("C09", "priority_multi_decl"),
        intent="negative" if template != 2 else "negative",
        facts_dict=facts(
            ast_depth=3 if template == 3 else 2,
            dependency_depth=1,
            scope_depth=2 if template == 3 else 1,
            declaration_count=2 + n,
        ),
        ir=ir,
    )


_DISPATCH = {
    "C01": _c01,
    "C02": _c02,
    "C03": _c03,
    "C04": _c04,
    "C05": _c05,
    "C06": _c06,
    "C07": _c07,
    "C08": _c08,
    "C09": _c09,
}


def generate(family: str, slot: int, attempt: int, rng, tier: str) -> dict[str, Any]:
    return _DISPATCH[family](rng, slot, attempt, tier)
