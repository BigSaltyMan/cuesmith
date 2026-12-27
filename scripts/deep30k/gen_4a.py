from __future__ import annotations

from typing import Any

from .generators import facts, make_base


def _f(family: str, label: str) -> list[str]:
    return [f"{family}_{label}"]


def _ops(rng, n: int) -> list[str]:
    return [rng.choice(["+", "-", "*"]) for _ in range(n)]


def _a01(rng, slot, attempt, tier):
    depth = rng.randint(1, 2 if tier != "deep" else 3)
    template = rng.randrange(5)
    ops = _ops(rng, depth)
    order = rng.choice(["default_first", "derived_first", "interleaved"])
    n_inst = rng.randint(1, 3)
    stale = rng.random() < 0.25
    split = rng.choice([1, 2, 3])
    lines: list[str] = []
    q = rng.randint(1, 80)
    p = rng.randint(2, 19)
    extra = rng.randint(1, 30)
    a0, a1 = rng.randint(1, 60), rng.randint(1, 60)
    if template == 0:
        body = [f"qty: *{q} | int", f"price: {p}"]
        prev = "qty"
        for i, op in enumerate(ops):
            cur = f"c{i}"
            body.append(f"{cur}: {prev} {op} {'price' if i % 2 == 0 else str(extra)}")
            prev = cur
        body.append(f"total: {prev} + 3")
        if order == "derived_first":
            body = [body[-1]] + body[:-1]
        elif order == "interleaved":
            body = [body[0], body[-1]] + body[1:-1]
        lines = ["#Item: {", *["  " + x for x in body], "}"]
        lines.append(f"a: #Item & {{qty: {a0}}}")
        if n_inst >= 2:
            lines.append(f"b: #Item & {{qty: {a1}}}")
        if n_inst >= 3:
            lines.append(f"c: #Item & {{qty: {a0 + 1}}}")
    elif template == 1:
        body = [f"qty: *{q} | int", f"base: {p}"]
        prev = "qty"
        for i, op in enumerate(ops):
            cur = f"v{i}"
            body.append(f"{cur}: {prev} {op} base")
            prev = cur
        lines = ["#Item: {", *["  " + x for x in body], "}", f"a: #Item & {{qty: {a0}}}"]
    elif template == 2:
        lines = [
            "#Base: {",
            f"  qty: *{q} | int",
            f"  price: {p}",
            "}",
            "#Item: #Base & {",
            f"  cost: qty * price + {extra}",
            "}",
            f"a: #Item & {{qty: {a0}}}",
        ]
    elif template == 3:
        parts = [
            f"qty: *{q} | int",
            f"price: {p}",
            f"cost: qty * price",
            f"total: cost + {extra}",
        ]
        k = min(split, len(parts))
        chunks = [parts[i::k] for i in range(k)]
        lines = []
        for i, chunk in enumerate(chunks):
            lines.append(f"#Item{'_base' if i == 0 else i}: {{")
            lines.extend("  " + x for x in chunk)
            lines.append("}")
        lines[-1] = lines[-1] + " & " + " & ".join(
            "#Item" + ("" if i == 0 else str(i)) for i in range(1, k)
        )
        lines.append(f"a: #Item & {{qty: {a0}}}")
    else:
        lines = [
            "#Item: {",
            f"  qty: *{q} | int",
            f"  price: {p}",
            f"  cost: qty * price",
            "}",
            f"a: #Item & {{qty: {a0}}}",
        ]
    if stale:
        lines.append(f"old: #Item & {{qty: {a1}, cost: {extra + 1000}}}")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A01",
        "template": template,
        "depth": depth,
        "ops": ops,
        "order": order,
        "instances": n_inst,
        "stale": stale,
        "split": split,
    }
    return make_base(
        group="A",
        family="A01",
        files={"main.cue": src},
        features=_f("A01", "default_recompute"),
        intent="negative" if stale else "positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=depth + 1,
            declaration_count=2 + n_inst + (1 if stale else 0),
        ),
        ir=ir,
    )


def _a02(rng, slot, attempt, tier):
    template = rng.randrange(4)
    v1, v2 = rng.randint(1, 90), rng.randint(1, 90)
    k = rng.randint(1, 20)
    n_fields = rng.randint(1, 3)
    depth = rng.randint(1, 2)
    lines: list[str] = []
    if template == 0:
        lines = [
            "#Cfg: {",
            f"  x: *{v1} | int",
            f"  y: x + {k}",
        ]
        for i in range(n_fields):
            lines.append(f"  f{i}: y + {i + 1}")
        lines += ["}", f"a: #Cfg & {{x: {v1 + 1}}}", f"b: #Cfg & {{x: {v2}}}"]
    elif template == 1:
        lines = [
            "#Cfg: {",
            f"  let base = {v1}",
            "  x: *base | int",
            f"  y: x + {k}",
            "}",
            f"a: #Cfg & {{x: {v1}}}",
            "nested: {",
            f"  let base = {v2}",
            "  x: base + 1",
            f"  y: x + {k}",
            "}",
        ]
    elif template == 2:
        lines = [
            "u: {",
            f"  let x = {v1}",
            "  child: {",
            f"    x: {v2}",
            "    a: x + 1",
            "  }",
            "  b: x + 2",
            "}",
        ]
    else:
        lines = [
            f"#A: {{ x: {v1}; y: x + {k} }}",
            f"#B: {{ x: {v2}; z: x + {k} }}",
            "a: #A",
            "b: #B",
            "c: { p: a.x, q: b.x }",
        ]
        if depth > 1:
            lines.append("d: { inner: { p: a.y, q: b.z } }")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A02",
        "template": template,
        "fields": n_fields,
        "depth": depth,
        "nested": template in (1, 2, 3),
    }
    return make_base(
        group="A",
        family="A02",
        files={"main.cue": src},
        features=_f("A02", "multi_instance_lexical"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=depth + 1,
            scope_depth=1 + depth,
            declaration_count=3 + n_fields,
        ),
        ir=ir,
    )


def _a03(rng, slot, attempt, tier):
    template = rng.randrange(4)
    n = rng.randint(2, 4)
    vals = [rng.randint(1, 40) for _ in range(n)]
    order = rng.sample(range(n), n)
    lines: list[str] = []
    if template == 0:
        for i, idx in enumerate(order):
            lines.append(f"u: {{ x: {vals[idx]}; f{i}: x + {i + 1} }}")
    elif template == 1:
        blocks = []
        for i in range(n):
            blocks.append(f"{{ x: {vals[i]}; y{i}: x + {i + 2} }}")
        lines.append("u: " + " & ".join(blocks))
    elif template == 2:
        lines = [
            f"#Base: {{ x: {vals[0]}; y: x + 1 }}",
            f"#Mix: #Base & {{ x: {vals[1]}; z: y + 2 }}",
            "u: #Mix & { w: 3 }",
        ]
    else:
        lines = [
            f"u: {{ x: {vals[0]}; a: {{ x: {vals[1]}; b: x + 1 }} }}",
            f"u: {{ x: {vals[0]}; c: 7 }}",
            f"v: {{ x: {vals[1]}; d: x * 2 }}",
        ]
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A03",
        "template": template,
        "blocks": n,
        "order": order,
        "nested": template == 3,
    }
    return make_base(
        group="A",
        family="A03",
        files={"main.cue": src},
        features=_f("A03", "duplicate_conjunction_embed"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + (1 if template == 3 else 0),
            dependency_depth=2,
            declaration_count=n + 2,
            scope_depth=2 if template == 3 else 1,
        ),
        ir=ir,
    )


def _a04(rng, slot, attempt, tier):
    template = rng.randrange(6)
    a, b, c = rng.randint(1, 50), rng.randint(1, 20), rng.randint(1, 70)
    depth = rng.randint(1, 2 if tier != "deep" else 3)
    lines: list[str] = []
    if template == 0:
        lines = [
            "s: {",
            "  raw: [{",
            f"    x: *{a} | int",
            f"    y: x + {b}",
            "  }]",
            "}",
            f"z: s.raw[0] & {{x: {c}}}",
            "w: z.y",
        ]
    elif template == 1:
        for i in range(depth):
            lines.append(f"s{'' if i == 0 else str(i)}: {{")
            lines.append(f"  p: {a + i}")
            lines.append(f"  q: {b + i}")
            lines.append("}")
        lines.append("u: s.p + 1")
    elif template == 2:
        lines = [
            f"let key = \"k\"",
            "obj: { k: " + str(a) + ", m: " + str(b) + " }",
            "u: obj[key]",
            f"v: obj.k + {c}",
        ]
    elif template == 3:
        lines = [
            f"let k = \"dyn\"",
            f"(k): {a}",
            "u: dyn + 1",
        ]
    elif template == 4:
        lines = [
            "arr: [{ a: 1, b: 2 }, { a: 3, b: 4 }]",
            f"u: arr[{1 if depth > 1 else 0}].b",
        ]
    else:
        lines = [
            f"#D: {{ p: {{ q: {a} }}; r: p.q + {b} }}",
            "u: #D",
            f"v: #D & {{p: {{q: {c}}}}}",
        ]
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A04",
        "template": template,
        "depth": depth,
        "indexed": template in (0, 2, 3, 4),
        "dynamic_label": template == 3,
    }
    return make_base(
        group="A",
        family="A04",
        files={"main.cue": src},
        features=_f("A04", "selector_index_projection"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=depth + 1,
            projection_depth=depth,
            declaration_count=3 + depth,
        ),
        ir=ir,
    )


def _a05(rng, slot, attempt, tier):
    template = rng.randrange(5)
    n_opt = rng.randint(1, 4)
    n_req = rng.randint(0, 2)
    pat = rng.random() < 0.3
    ellipsis = rng.random() < 0.35
    v = rng.randint(1, 80)
    lines: list[str] = []
    if template == 0:
        lines.append("u: {")
        for i in range(n_opt):
            suffix = "?" if i % 2 == 0 else ""
            lines.append(f"  f{i}{suffix}: *{v + i} | int")
        for i in range(n_req):
            lines.append(f"  r{i}!: string")
        if pat:
            lines.append("  [K=string]: int")
        if ellipsis:
            lines.append("  ...")
        lines.append("}")
    elif template == 1:
        lines = [
            "u: {",
            f"  a?: int",
            f"  let t = a",
            f"  x: {v}",
            "  if false {",
            "    y: t",
            "  }",
            "}",
        ]
    elif template == 2:
        lines = [
            f"#D: {{ p: int, q?: string, [K=string]: int }}",
            f"u: #D & {{p: {v}}}",
        ]
    elif template == 3:
        lines = [
            f"u: {{ base: *{v} | int, req!: int }}",
            f"v: {{ b?: *{{x: {v}}} | {{y: {v + 1}}} }}",
        ]
    else:
        lines = [
            f"u: {{ a: {v}, b?: a + 1, c!: int }}",
            f"w: {{ a?: {v}, nested: {{ b?: a + 2 }} }}",
        ]
        if pat:
            lines.append("p: { [K=string]: { s: K } }")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A05",
        "template": template,
        "optional": n_opt,
        "required": n_req,
        "pattern": pat,
        "ellipsis": ellipsis,
        "nested": template in (1, 4),
    }
    return make_base(
        group="A",
        family="A05",
        files={"main.cue": src},
        features=_f("A05", "optional_required_pattern"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + (1 if template in (1, 3, 4) else 0),
            dependency_depth=2,
            scope_depth=2 if template in (1, 4) else 1,
            declaration_count=2 + n_opt + n_req,
        ),
        ir=ir,
    )


def _a06(rng, slot, attempt, tier):
    template = rng.randrange(4)
    v = rng.randint(1, 100)
    nested = rng.randint(1, 3)
    lines: list[str] = []
    if template == 0:
        lines = [
            f"#D: close({{ x: int, y?: string, z: {v} }})",
            "u: #D & { x: 1 }",
        ]
    elif template == 1:
        lines = [
            f"#Inner: {{ a: int, b: {v} }}",
            f"#D: close({{ x: #Inner & {{ a: 1 }}, y?: {v} }})",
            "u: #D",
        ]
    elif template == 2:
        lines = [
            "u: { x: int, ... }",
            f"v: {{ y: {v}, ... }}",
            "w: { z: 4, ... }",
        ]
    else:
        lines = [
            f"#D: close({{ x: int, nested: {{ y: {v} }} }})",
            f"u: #D & {{ x: {v}, nested: {{ y: 1 }} }}",
        ]
        if nested > 1:
            lines.append(f"bad: #D & {{ extra: {v} }}")
    src = "\n".join(lines) + "\n"
    intent = "negative" if template == 3 and nested > 1 else "positive"
    ir = {
        "family": "A06",
        "template": template,
        "close": template in (0, 1, 3),
        "open": template == 2,
        "nested_depth": nested,
    }
    return make_base(
        group="A",
        family="A06",
        files={"main.cue": src},
        features=_f("A06", "close_def_open_boundary"),
        intent=intent,
        facts_dict=facts(
            ast_depth=2 + nested,
            dependency_depth=2,
            scope_depth=1 + (1 if template in (1, 3) else 0),
            declaration_count=3,
        ),
        ir=ir,
    )


def _a07(rng, slot, attempt, tier):
    template = rng.randrange(6)
    n = rng.randint(2, 4)
    v = rng.randint(1, 100)
    depth = rng.randint(0, 2 if tier != "deep" else 3)
    lines: list[str] = []
    if template == 0:
        lines = [f"u: {{ x: *{v} | int }}"]
    elif template == 1:
        items = [str(v + i) for i in range(n)]
        s = " | ".join(items)
        if rng.random() < 0.5:
            s = "*" + s.split(" | ")[0] + " | " + " | ".join(items[1:])
        lines = [f"u: {{ x: {s} | int }}"]
    elif template == 2:
        expr = f"{v} | {v + 1}"
        if depth >= 1:
            expr = f"{{k: {expr}}} | {{k: {v + 2}}}"
        if depth >= 2:
            expr = f"[{expr}] | [int]"
        lines = [f"u: {expr}"]
    elif template == 3:
        lines = [f"u: {{ x: *{v} | int, y: (x + 1) | (x + 2) }}"]
    elif template == 4:
        lines = [f"u: {{ x: *{v} | {v + 1}, y: x | x }}"]
    else:
        lines = [f"u: {{ x: ({v} & {v}) | {v + 1} }}"]
        if depth >= 2:
            lines.append(f"v: {{ x: [1 & 2] | [3] }}")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A07",
        "template": template,
        "choices": n,
        "depth": depth,
        "defaulted": template in (0, 1, 3, 4),
    }
    return make_base(
        group="A",
        family="A07",
        files={"main.cue": src},
        features=_f("A07", "choice_default"),
        intent="negative" if template == 5 else "positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=1 + depth,
            choice_count=n,
            declaration_count=2,
        ),
        ir=ir,
    )


def _a08(rng, slot, attempt, tier):
    template = rng.randrange(5)
    a, b, c = rng.randint(1, 50), rng.randint(1, 50), rng.randint(1, 10)
    n = rng.randint(2, 4)
    lines: list[str] = []
    if template == 0:
        lines = [f"u: and([int, {a}])", f"v: or([{a}, {b}])"]
    elif template == 1:
        lines = [f"xs: [1, 2, 3, {a}]", f"u: xs[0:{min(c + 1, 3)}]"]
    elif template == 2:
        lines = [
            f"u: [{a}, {b}, ...int] & [int, int, int]",
            f"v: [int, ...int] & [{a}, {b}]",
        ]
    elif template == 3:
        vals = [rng.randint(1, 20) for _ in range(n)]
        lines = [f"u: and([int, {vals[0]}])"]
        lines.append(f"v: or([{vals[0]}, {vals[-1]}])")
    else:
        lines = [
            f"xs: [{a}, {b}, {c}]",
            f"u: xs[{0 if a % 2 == 0 else 1}:{n}]",
            f"v: xs[0:10]",
        ]
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A08",
        "template": template,
        "operands": n,
        "sliced": template in (1, 4),
    }
    return make_base(
        group="A",
        family="A08",
        files={"main.cue": src},
        features=_f("A08", "and_or_slice_list"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=2,
            declaration_count=2,
            list_position_count=n,
        ),
        ir=ir,
    )


def _a09(rng, slot, attempt, tier):
    template = rng.randrange(4)
    n = rng.randint(1, 4)
    v = rng.randint(1, 60)
    cond = rng.choice(["true", "false"])
    lines: list[str] = []
    if template == 0:
        lines = [
            "u: {",
            f"  if {cond} {{",
            f"    let x = {v}",
            "    a?: x + 1",
            "  }",
            "}",
        ]
    elif template == 1:
        vals = ", ".join(str(rng.randint(1, 20)) for _ in range(n))
        lines = [
            f"u: [for x in [{vals}] if x > 0 {{x * {v}}}]",
        ]
    elif template == 2:
        vals = ", ".join(str(rng.randint(1, 20)) for _ in range(n))
        lines = [
            "u: {",
            f"  for x in [{vals}] let y = x + 1 {{",
            "    a: y",
            "  }",
            "}",
        ]
    else:
        lines = [
            f"u: {{ a: {v}, b: a + 1 }}",
            f"v: [{v}, {v + 1}]",
            "w: [for x in v if x > 99 {x}]",
        ]
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A09",
        "template": template,
        "condition": cond,
        "length": n,
        "comp": template in (1, 2, 3),
    }
    return make_base(
        group="A",
        family="A09",
        files={"main.cue": src},
        features=_f("A09", "condition_comprehension_fixed_point"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + (1 if template in (0, 2, 3) else 0),
            dependency_depth=2,
            scope_depth=2 if template in (0, 2) else 1,
            comprehension_depth=1 if template in (1, 2, 3) else 0,
            declaration_count=2,
            list_position_count=n,
        ),
        ir=ir,
    )


def _a10(rng, slot, attempt, tier):
    template = rng.randrange(5)
    depth = rng.randint(0, 2 if tier != "deep" else 4)
    kind = rng.choice(["conflict", "type", "default", "optional", "list"])
    v = rng.randint(1, 20)
    expr = {
        "conflict": f"{v} & {v + 1}",
        "type": "int & string",
        "default": f"*\"x\" | {v}",
        "optional": "a & 1",
        "list": f"[[{v} & {v + 1}]]",
    }[kind]
    if template == 0:
        base = f"x: {expr}"
        for i in range(depth):
            base = f"n{i}: {{ {base} }}"
        lines = [base]
    elif template == 1:
        base = f"x: {expr}"
        for i in range(depth):
            base = f"n{i}: [{base}]"
        lines = [f"u: {{ {base} }}"]
    elif template == 2:
        lines = [
            "u: {",
            "  a?: int",
            "  let t = a",
            f"  x: {v}",
            "}",
        ]
    elif template == 3:
        lines = [
            "u: {",
            "  if true {",
            f"    let x = {v}",
            f"    a: x & {v + 1}",
            "  }",
            "}",
        ]
    else:
        lines = [f"u: {{ s: {{a: 1}}, bad: {expr} }}"]
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "A10",
        "template": template,
        "depth": depth,
        "kind": kind,
        "container": "list" if template == 1 else "struct",
    }
    return make_base(
        group="A",
        family="A10",
        files={"main.cue": src},
        features=_f("A10", "error_propagation_nested"),
        intent="negative",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=depth + 1,
            declaration_count=2,
            list_position_count=depth,
        ),
        ir=ir,
    )


_DISPATCH = {
    "A01": _a01,
    "A02": _a02,
    "A03": _a03,
    "A04": _a04,
    "A05": _a05,
    "A06": _a06,
    "A07": _a07,
    "A08": _a08,
    "A09": _a09,
    "A10": _a10,
}


def generate(family: str, slot: int, attempt: int, rng, tier: str) -> dict[str, Any]:
    return _DISPATCH[family](rng, slot, attempt, tier)
