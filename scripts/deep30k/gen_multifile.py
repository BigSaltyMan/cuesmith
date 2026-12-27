from __future__ import annotations

from typing import Any

from .generators import facts, make_base


def _feature(family: str, label: str) -> list[str]:
    return [f"{family}_{label}"]


def _f01(rng, slot, attempt, tier):
    n = rng.randint(2, 4)
    files = {}
    lines_a = ["package demo", ""]
    lines_b = ["package demo", ""]
    for i in range(n):
        v = rng.randint(1, 50)
        if i % 2 == 0:
            lines_a.append(f"f{i}: {v}")
            lines_b.append(f"f{i}: {v}")
        else:
            lines_a.append(f"f{i}: int")
            lines_b.append(f"f{i}: {v}")
    if rng.random() < 0.5:
        lines_a.append(f"derived: f0 + 1")
    files["a.cue"] = "\n".join(lines_a) + "\n"
    files["b.cue"] = "\n".join(lines_b) + "\n"
    if rng.random() < 0.4:
        files["c.cue"] = f"package demo\n\nc: {rng.randint(1, 30)}\n"
    mode = "multi_file"
    inputs = sorted(k for k in files if k.endswith(".cue"))
    ir = {
        "family": "F01",
        "files": len(files),
        "fields": n,
        "derived": "derived:" in files["a.cue"],
        "order": "a_b" if files["a.cue"] else "dyn",
    }
    return make_base(
        group="F",
        family="F01",
        files=files,
        mode=mode,
        inputs=inputs,
        features=_feature("F01", "package_fields"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=2,
            scope_depth=1,
            declaration_count=n + 2,
            file_count=len(files),
        ),
        ir=ir,
    )


def _f02(rng, slot, attempt, tier):
    v = rng.randint(1, 50)
    template = rng.randrange(3)
    if template == 0:
        files = {
            "a.cue": f"package p\n\nlet x = {v}\na: x\n",
            "b.cue": f"package p\n\nlet x = {v + 1}\nb: x\n",
        }
        intent = "positive"
    elif template == 1:
        files = {
            "a.cue": f"package p\n\nlet x = {v}\na: x\n",
            "b.cue": f"package p\n\nlet x = {v + 1}\nb: 2\n",
        }
        intent = "negative"
    else:
        files = {
            "a.cue": f"package p\n\nlet secret = {v}\na: secret + 1\n",
            "b.cue": f"package p\n\nlet other = {v + 2}\nb: other\n",
        }
        intent = "positive"
    inputs = ["a.cue", "b.cue"]
    ir = {
        "family": "F02",
        "template": template,
        "files": 2,
        "unused_cross_file": template == 1,
    }
    return make_base(
        group="F",
        family="F02",
        files=files,
        mode="multi_file",
        inputs=inputs,
        features=_feature("F02", "file_private_let"),
        intent=intent,
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=1,
            scope_depth=1,
            declaration_count=2,
            file_count=2,
        ),
        ir=ir,
    )


def _f03(rng, slot, attempt, tier):
    v = rng.randint(1, 40)
    template = rng.randrange(3)
    if template == 0:
        files = {
            "a.cue": f"package p\n\nlet rate = {v}\nitem: {{ qty: *1 | int, cost: qty * rate }}\n",
            "b.cue": f"package p\n\nlet rate = {v + 1}\nother: rate\nitem: {{qty: 4}}\n",
        }
    elif template == 1:
        files = {
            "a.cue": f"package p\n\nlet x = {v}\nshared: 1\n",
            "b.cue": "package p\n\nlet x = 2\na: x\nb: shared\n",
        }
    else:
        files = {
            "a.cue": f"package p\n\nlet base = {v}\nitem: {{ a: base }}\n",
            "b.cue": "package p\n\nlet base = 7\nother: base\nitem: { b: 1 }\n",
        }
    inputs = ["a.cue", "b.cue"]
    ir = {
        "family": "F03",
        "template": template,
        "files": 2,
        "same_name_lets": 2,
        "shared_field": template == 1,
    }
    return make_base(
        group="F",
        family="F03",
        files=files,
        mode="multi_file",
        inputs=inputs,
        features=_feature("F03", "same_binding_isolation"),
        intent="positive",
        facts_dict=facts(
            ast_depth=2,
            dependency_depth=2,
            scope_depth=1,
            declaration_count=3,
            file_count=2,
        ),
        ir=ir,
    )


def _f04(rng, slot, attempt, tier):
    v = rng.randint(1, 40)
    k = rng.randint(2, 9)
    template = rng.randrange(3)
    if template == 0:
        files = {
            "a.cue": f"package p\n\n#Item: {{ x: *{v} | int, y: x + {k} }}\n",
            "b.cue": f"package p\n\nxs?: [#Item]\nxs: [for item in xs {{item}}]\na: #Item & {{x: {v + 1}}}\n",
        }
    elif template == 1:
        files = {
            "a.cue": f"package p\n\n#Item: {{ x: {v}, y: x + {k} }}\n",
            "b.cue": "package p\n\nxs: [{x: 3}, {x: 4}]\nys: [for v in xs {v}]\n",
        }
    else:
        files = {
            "a.cue": f"package p\n\n#Item: {{ x: *{v} | int, y: x * {k} }}\n",
            "b.cue": f"package p\n\nxs?: [{v}]\nxs: [for x in xs {{x + 1}}]\na: #Item\n",
        }
    inputs = ["a.cue", "b.cue"]
    ir = {
        "family": "F04",
        "template": template,
        "files": 2,
        "comprehension": True,
        "optional": template == 2,
    }
    return make_base(
        group="F",
        family="F04",
        files=files,
        mode="multi_file",
        inputs=inputs,
        features=_feature("F04", "cross_file_list_comp"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2,
            comprehension_depth=1,
            declaration_count=3,
            list_position_count=2,
            file_count=2,
        ),
        ir=ir,
    )


def _f05(rng, slot, attempt, tier):
    v = rng.randint(1, 40)
    k = rng.randint(2, 9)
    template = rng.randrange(3)
    module_cue = 'module: "example.com/m@v0"\nlanguage: {\n  version: "v0.9.0"\n}\n'
    if template == 0:
        dep = f"package dep\n\n#D: {{\n  x: *{v} | int\n  y: x + {k}\n}}\n"
        app = (
            "package app\n"
            'import "example.com/m/dep"\n\n'
            f"a: dep.#D & {{x: {v + 1}}}\n"
        )
    elif template == 1:
        dep = f"package dep\n\nlet rate = {k}\nitem: {{ qty: *1 | int, cost: qty * rate }}\n"
        app = (
            "package app\n"
            'import "example.com/m/dep"\n\n'
            f"item: dep.item & {{qty: {v % 7 + 1}}}\n"
        )
    else:
        dep = f"package dep\n\n#D: {{ x: *{v} | int, y: x + {k} }}\n"
        app = (
            "package app\n"
            'import "example.com/m/dep"\n\n'
            "u: {\n"
            "  let base = dep.#D\n"
            f"  a: base & {{x: {v + 2}}}\n"
            "}\n"
        )
    files = {
        "cue.mod/module.cue": module_cue,
        "dep/dep.cue": dep,
        "app/main.cue": app,
    }
    ir = {
        "family": "F05",
        "template": template,
        "files": 3,
        "imports": True,
        "private_let": template == 1,
    }
    return make_base(
        group="F",
        family="F05",
        files=files,
        mode="package_dir",
        inputs=["app"],
        features=_feature("F05", "local_module_import"),
        intent="positive",
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2,
            scope_depth=2,
            declaration_count=4,
            file_count=3,
        ),
        ir=ir,
    )


def _f06(rng, slot, attempt, tier):
    v = rng.randint(1, 40)
    template = rng.randrange(3)
    if template == 0:
        files = {
            "a.cue": f"package p\n\n#Def: close({{x: int, y?: string}})\n",
            "b.cue": "package p\n\nu: #Def & {x: 1, y: \"a\"}\n",
        }
    elif template == 1:
        files = {
            "a.cue": f"package p\n\n#Def: {{ x: {v}, hidden: {{z: 1}} }}\n#Open: {{a: int, ...}}\n",
            "b.cue": "package p\n\nu: #Def & {x: 2}\nw: #Open & {a: 3, b: 4}\n",
        }
    else:
        files = {
            "a.cue": f"package p\n\n#Def: close({{x: int}})\n#Wrap: {{inner?: #Def}}\n",
            "b.cue": "package p\n\nu: #Wrap & {inner: {x: 1}}\nbad: #Def & {extra: 2}\n",
        }
    inputs = ["a.cue", "b.cue"]
    intent = "negative" if template == 2 else "positive"
    ir = {
        "family": "F06",
        "template": template,
        "files": 2,
        "close": template in (0, 2),
        "hidden": template == 1,
        "optional": template == 2,
    }
    return make_base(
        group="F",
        family="F06",
        files=files,
        mode="multi_file",
        inputs=inputs,
        features=_feature("F06", "cross_file_def_close_hidden"),
        intent=intent,
        facts_dict=facts(
            ast_depth=3,
            dependency_depth=2,
            scope_depth=2,
            declaration_count=3,
            file_count=2,
        ),
        ir=ir,
    )


_DISPATCH = {
    "F01": _f01,
    "F02": _f02,
    "F03": _f03,
    "F04": _f04,
    "F05": _f05,
    "F06": _f06,
}


def generate(family: str, slot: int, attempt: int, rng, tier: str) -> dict[str, Any]:
    return _DISPATCH[family](rng, slot, attempt, tier)
