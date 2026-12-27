from __future__ import annotations

from typing import Any

from .generators import facts, make_base


def _feature(family: str, label: str) -> list[str]:
    return [f"{family}_{label}"]


def generate_expr(ctx, expected_type: str, depth: int) -> tuple[str, dict[str, Any]]:
    rng = ctx["rng"]
    if depth >= ctx["max_depth"]:
        return generate_terminal(ctx, expected_type)
    if expected_type == "int":
        choices = ["const", "ref", "arith", "call_len"]
    elif expected_type == "string":
        choices = ["const", "interp", "concat"]
    elif expected_type == "bool":
        choices = ["const", "cmp", "logic"]
    elif expected_type == "struct":
        choices = ["struct"]
    elif expected_type == "list":
        choices = ["list", "comp"]
    else:
        choices = ["const"]
    production = rng.choice(choices)
    if production == "const":
        if expected_type == "int":
            return generate_terminal(ctx, "int")
        if expected_type == "string":
            return generate_terminal(ctx, "string")
        if expected_type == "bool":
            return generate_terminal(ctx, "bool")
        return generate_terminal(ctx, "int")
    if production == "ref":
        if ctx["refs"]:
            name = rng.choice(ctx["refs"])
            return name, {"kind": "ref"}
        return generate_terminal(ctx, "int")
    if production == "arith":
        op = rng.choice(["+", "-", "*"])
        a, ai = generate_expr(ctx, "int", depth + 1)
        b, bi = generate_expr(ctx, "int", depth + 1)
        return f"({a} {op} {b})", {"kind": "binary", "op": op, "children": [ai, bi]}
    if production == "call_len":
        items = rng.randint(1, 3)
        vals = [generate_expr(ctx, "int", depth + 1) for _ in range(items)]
        return "len([" + ", ".join(v[0] for v in vals) + "])", {
            "kind": "call",
            "fn": "len",
            "children": [v[1] for v in vals],
        }
    if production == "interp":
        a, ai = generate_expr(ctx, "int", depth + 1)
        b, bi = generate_expr(ctx, "string", depth + 1) if rng.random() < 0.3 else (None, None)
        if b is None:
            return f'"v=\\({a})"', {"kind": "interp", "children": [ai]}
        return f'"{b}:\\({a})"', {"kind": "interp", "children": [bi, ai]}
    if production == "concat":
        a, ai = generate_expr(ctx, "string", depth + 1)
        b, bi = generate_expr(ctx, "string", depth + 1)
        return f"({a} + {b})", {"kind": "concat", "children": [ai, bi]}
    if production == "cmp":
        op = rng.choice(["==", "!=", "<", ">", "<=", ">="])
        a, ai = generate_expr(ctx, "int", depth + 1)
        b, bi = generate_expr(ctx, "int", depth + 1)
        return f"({a} {op} {b})", {"kind": "compare", "op": op, "children": [ai, bi]}
    if production == "logic":
        op = rng.choice(["&&", "||"])
        a, ai = generate_expr(ctx, "bool", depth + 1)
        b, bi = generate_expr(ctx, "int", depth + 1)
        return f"({a} {op} {b} > 0)", {
            "kind": "logic",
            "op": op,
            "children": [ai, {"kind": "compare", "op": ">", "children": [bi, {"kind": "lit"}]}],
        }
    if production == "struct":
        n = rng.randint(1, ctx.get("max_fields", 3))
        fields = []
        children = []
        for i in range(n):
            typ = rng.choice(["int", "string", "bool"])
            val, vi = generate_expr(ctx, typ, depth + 1)
            fields.append(f"f{i}: {val}")
            children.append(vi)
        return "{\n" + "\n".join(fields) + "\n}", {"kind": "struct", "fields": n, "children": children}
    if production == "list":
        n = rng.randint(1, 3)
        vals = [generate_expr(ctx, "int", depth + 1) for _ in range(n)]
        return "[" + ", ".join(v[0] for v in vals) + "]", {
            "kind": "list",
            "length": n,
            "children": [v[1] for v in vals],
        }
    if production == "comp":
        n = rng.randint(1, 3)
        vals = ", ".join(str(rng.randint(1, 9)) for _ in range(n))
        body, bi = generate_expr(ctx, "int", depth + 1)
        return f"[for x in [{vals}] if x > 0 {{{body}}}]", {
            "kind": "comprehension",
            "length": n,
            "children": [bi],
        }
    return generate_terminal(ctx, expected_type)


def generate_terminal(ctx, expected_type: str) -> tuple[str, dict[str, Any]]:
    rng = ctx["rng"]
    if expected_type == "int":
        return str(rng.randint(1, 99)), {"kind": "lit_int"}
    if expected_type == "string":
        return f'"s{rng.randint(1, 99)}"', {"kind": "lit_string"}
    if expected_type == "bool":
        return rng.choice(["true", "false"]), {"kind": "lit_bool"}
    if expected_type == "list":
        return f"[{rng.randint(1, 9)}, {rng.randint(1, 9)}]", {"kind": "lit_list", "length": 2}
    return f"{{v: {rng.randint(1, 9)}}}", {"kind": "lit_struct", "fields": 1}


def _ctx(rng, refs=None, max_depth=3, max_fields=3):
    return {
        "rng": rng,
        "refs": list(refs or []),
        "max_depth": max_depth,
        "max_fields": max_fields,
    }


def _e01(rng, slot, attempt, tier):
    depth = rng.randint(1, 3)
    field_count = rng.randint(2, 5)
    lines = ["#D: {"]
    ir_fields = []
    for i in range(field_count):
        typ = rng.choice(["int", "string", "bool"])
        if typ == "int" and rng.random() < 0.5:
            val = f"*{rng.randint(1, 50)} | int"
            kind = "default_int"
        else:
            val, expr_ir = generate_expr(_ctx(rng, max_depth=1), typ, 0)
            kind = typ
            ir_fields.append(expr_ir)
        opt = "?" if rng.random() < 0.3 else ""
        lines.append(f"  f{i}{opt}: {val}")
    lines.append("}")
    lines.append(f"u: #D & {{f0: {rng.randint(1, 30)}}}")
    if depth >= 2:
        lines.append(f"v: {{ nested: {{ a: {rng.randint(1, 30)}, b: \"x\" }} }}")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "E01",
        "fields": field_count,
        "depth": depth,
        "optional_count": src.count("?"),
        "expr_field_kinds": [x.get("kind") for x in ir_fields],
    }
    return make_base(
        group="E",
        family="E01",
        files={"main.cue": src},
        features=_feature("E01", "struct_grammar"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=2,
            scope_depth=2 if depth >= 2 else 1,
            declaration_count=2 + field_count,
        ),
        ir=ir,
    )


def _e02(rng, slot, attempt, tier):
    depth = rng.randint(1, 2 if tier != "deep" else 3)
    typ = rng.choice(["int", "string", "bool"])
    expr, eir = generate_expr(_ctx(rng, max_depth=depth), typ, 0)
    expr2, eir2 = generate_expr(_ctx(rng, max_depth=max(1, depth - 1)), typ, 0)
    lines = [f"u: {{ a: {expr}, b: {expr2} }}"]
    if rng.random() < 0.4:
        lines.append(f"v: len([{rng.randint(1, 5)}, {rng.randint(1, 5)}])")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "E02",
        "type": typ,
        "depth": depth,
        "expr": eir,
        "expr2": eir2,
        "extra_len": "v:" in src,
    }
    return make_base(
        group="E",
        family="E02",
        files={"main.cue": src},
        features=_feature("E02", "arith_bool_string_interp"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=1 + depth,
            declaration_count=2,
        ),
        ir=ir,
    )


def _e03(rng, slot, attempt, tier):
    depth = rng.randint(0, 2 if tier != "deep" else 3)
    n = rng.randint(1, 4)
    typ = rng.choice(["list", "struct"])
    if typ == "list":
        vals = [str(rng.randint(1, 20)) for _ in range(n)]
        expr = "[" + ", ".join(vals) + "]"
        for i in range(depth):
            expr = f"[{expr}, {i + 1}]" if i % 2 == 0 else f"{{v: {expr}}}"
    else:
        expr = "{" + ", ".join(f"f{i}: {i + 1}" for i in range(n)) + "}"
        for i in range(depth):
            expr = f"{{nested: {expr}, extra: {i}}}"
    lines = [f"u: {expr}"]
    if rng.random() < 0.4:
        lines.append(f"v: [for x in [{', '.join(str(i + 1) for i in range(n))}] {{x + 1}}]")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "E03",
        "container": typ,
        "depth": depth,
        "length": n,
        "has_comp": "v:" in src,
    }
    return make_base(
        group="E",
        family="E03",
        files={"main.cue": src},
        features=_feature("E03", "list_nested_container"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=1 + depth,
            comprehension_depth=1 if "v:" in src else 0,
            declaration_count=2,
            list_position_count=n,
        ),
        ir=ir,
    )


def _e04(rng, slot, attempt, tier):
    depth = rng.randint(1, 2 if tier != "deep" else 3)
    v = rng.randint(1, 50)
    lines = ["#Node: {"]
    if rng.random() < 0.5:
        lines.append(f"  val?: *{v} | int")
    else:
        lines.append(f"  val?: int")
    if depth >= 2:
        lines.append("  child?: #Node")
    if depth >= 3:
        lines.append("  leaf?: { x: *1 | int, y: x + 1 }")
    lines.append("}")
    lines.append(f"root: #Node & {{val: {v + 1}}}")
    if depth >= 2:
        lines.append(f"nested: #Node & {{val: {v + 2}, child: {{val: {v + 3}}}}}")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "E04",
        "depth": depth,
        "recursive": depth >= 2,
        "leaf_struct": depth >= 3,
    }
    return make_base(
        group="E",
        family="E04",
        files={"main.cue": src},
        features=_feature("E04", "definition_recursion"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=1 + depth,
            scope_depth=2,
            declaration_count=3,
        ),
        ir=ir,
    )


def _e05(rng, slot, attempt, tier):
    template = rng.randrange(4)
    v = rng.randint(1, 50)
    if template == 0:
        lines = [f"u: {{ s: string & =~\"^[a-z]+$\", a: \"abc\" }}"]
        if rng.random() < 0.5:
            lines[0] = f"u: {{ s: string & =~\"^[a-z]+$\", a: \"123\" }}"
            intent = "negative"
        else:
            intent = "positive"
    elif template == 1:
        op = rng.choice([">", "<", ">=", "<="])
        lines = [f"u: int & {op}{v} & {v + 2}"]
        intent = "positive"
    elif template == 2:
        lines = [f"#Small: int & >0 & <{v}", f"u: #Small & {v - 1}"]
        intent = "positive"
    else:
        lines = [f"u: {{ x: (int & >{v}) | string }}"]
        intent = "negative" if rng.random() < 0.5 else "positive"
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "E05",
        "template": template,
        "regex": template == 0,
        "bound": template in (1, 2),
        "conjunction": template in (2, 3),
    }
    return make_base(
        group="E",
        family="E05",
        files={"main.cue": src},
        features=_feature("E05", "regex_bounds_type_conjunction"),
        intent=intent,
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=1,
            choice_count=1 if "|" in src else 0,
            declaration_count=2 if template == 2 else 1,
        ),
        ir=ir,
    )


def _e06(rng, slot, attempt, tier):
    depth = rng.randint(1, 2 if tier != "deep" else 3)
    typ = rng.choice(["int", "string", "bool", "struct", "list"])
    expr, eir = generate_expr(_ctx(rng, max_depth=depth, max_fields=3), typ, 0)
    lines = [f"u: {{ a: {expr} }}"]
    if rng.random() < 0.5:
        lines.append(f"v: if true {{ b: {rng.randint(1, 30)} }}")
    if rng.random() < 0.4:
        lines.append(f"w: [for x in [1, 2] {{x + {rng.randint(1, 7)}}}]")
    src = "\n".join(lines) + "\n"
    ir = {
        "family": "E06",
        "type": typ,
        "depth": depth,
        "expr": eir,
        "conditional": "if true" in src,
        "comp": "for x in" in src,
    }
    return make_base(
        group="E",
        family="E06",
        files={"main.cue": src},
        features=_feature("E06", "mixed_expression"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2 + depth,
            dependency_depth=1 + depth,
            scope_depth=2 if "if true" in src else 1,
            comprehension_depth=1 if "for x in" in src else 0,
            declaration_count=2,
            list_position_count=2,
        ),
        ir=ir,
    )


_DISPATCH = {
    "E01": _e01,
    "E02": _e02,
    "E03": _e03,
    "E04": _e04,
    "E05": _e05,
    "E06": _e06,
}


def generate(family: str, slot: int, attempt: int, rng, tier: str) -> dict[str, Any]:
    return _DISPATCH[family](rng, slot, attempt, tier)
