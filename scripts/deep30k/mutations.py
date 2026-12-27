"""Strict G-group paired mutation generators (G01-G07), Round 2."""
from __future__ import annotations

from typing import Any

from .builder import CaseBuilder
from .semantic_ir import (
    BindingKind,
    GenerationIntent,
    NegativeWitness,
    ObservationKind,
    RelationKind,
    RelationSpec,
    SemanticCase,
)


def propose_pair_recipe(
    family: str, pair_slot: int, attempt: int, rng: Any, target_tier: str
) -> dict[str, Any]:
    p: dict[str, Any] = {
        "family": family,
        "tier": target_tier,
        "pair_id": f"deep30k-v1:G:{family}:pair:{pair_slot:04d}",
        "pair_slot": pair_slot,
        "attempt": attempt,
        "v": rng.randint(1, 1000000),
        "w": rng.randint(1, 1000000),
        "q0": rng.randint(1, 1000000),
        "q1": rng.randint(1, 1000000),
        "k": rng.randint(2, 19),
        "n": rng.randint(2, 6),
        "chain": rng.randint(1, 4),
        "ops": [rng.choice(["+", "-", "*"]) for _ in range(4)],
        "template": rng.randrange(3),
        "field": rng.choice(["a", "b", "c", "out"]),
        "order": list(range(6)),
        "delta": rng.randint(1, 50),
    }
    rng.shuffle(p["order"])
    if family == "G02":
        p["old_name"] = rng.choice(["x", "rate", "base", "tmp"])
        p["new_name"] = rng.choice(["renamed", "value2", "aliasx", "renamed_base"])
        if p["new_name"] == p["old_name"]:
            p["new_name"] = "renamed_value"
        p["template"] = rng.randrange(2)
        p["field"] = rng.choice(["a", "b", "result"])
        p["chain"] = rng.randint(1, 3)
        p["aux"] = rng.randrange(2)
        p["tag"] = rng.choice(["e", "q", "r", "s"])
    elif family == "G03":
        p["template"] = rng.randrange(4)
        p["n"] = rng.randint(2, 5)
        p["groups"] = rng.randint(2, 3)
        p["extra"] = rng.randint(1, 2)
        p["tag"] = rng.choice(["e", "q", "r", "s"])
    elif family == "G04":
        p["template"] = rng.randrange(4)
        p["arms"] = rng.randint(2, 12)
        p["tag"] = rng.choice(["e", "q", "r", "s"])
    elif family == "G05":
        p["template"] = rng.randrange(2)
        if p["q1"] == p["q0"]:
            p["q1"] += 1
    elif family == "G06":
        p["template"] = rng.randrange(2)
        p["width"] = rng.randint(1, 9)
        p["second_kind"] = rng.randrange(2)
    elif family == "G07":
        p["template"] = rng.randrange(3)
        p["nf"] = rng.randint(0, 9)
        p["tag"] = rng.choice(["e", "q", "r", "s", "t", "u"])
        p["extra_opt"] = rng.randrange(2)
    elif family == "G01":
        p["n"] = rng.randint(2, 6)
        p["order"] = list(range(p["n"]))
        rng.shuffle(p["order"])
        if p["order"] == list(range(p["n"])) and p["n"] >= 2:
            p["order"] = p["order"][1:] + p["order"][:1]
        p["nextra"] = rng.randint(0, 2)
        p["tag"] = rng.choice(["e", "q", "r", "s"])
        p["extra_opt"] = rng.randrange(2)
    return p


def _relation_kind(family: str, p: dict[str, Any]) -> RelationKind:
    if family in ("G01", "G02", "G03"):
        return RelationKind.EQUIVALENT_JSON
    if family == "G04":
        return RelationKind.ACCEPT_TO_REJECT
    if family == "G05":
        return RelationKind.ACCEPT_TO_REJECT if int(p["template"]) == 0 else RelationKind.EXPECTED_FIELD_CHANGE
    if family == "G06":
        return RelationKind.ACCEPT_TO_REJECT
    if family == "G07":
        return RelationKind.STATIC_REFERENCE_PRESERVED if int(p["template"]) == 2 else RelationKind.ACCEPT_TO_REJECT
    raise ValueError(family)


def relation_spec(recipe: dict[str, Any], member_index: int) -> RelationSpec:
    family = recipe["family"]
    kind = _relation_kind(family, recipe)
    p = recipe
    expected_before = "success"
    expected_after = "semantic_reject" if kind is RelationKind.ACCEPT_TO_REJECT else "success"
    obs_paths: list[tuple[str, ...]] = []
    invariants: list[tuple[str, ...]] = []
    error_kind: str | None = None
    decl: str | None = None
    diagnostic_path = None
    reason = None
    transformation: dict[str, Any] = {}
    preconditions: list[str] = []
    if family == "G01":
        obs_paths = [("u",)]
        invariants = [("u",)]
        transformation = {"kind": "reorder_fields", "order": list(p["order"]), "fields": list(range(int(p["n"])))}
        preconditions = ["independent_fields"]
    elif family == "G02":
        pub = str(p["field"])
        obs_paths = [("u", pub)]
        invariants = [("u", pub)]
        transformation = {
            "kind": "rename_local_binding",
            "old": p["old_name"],
            "new": p["new_name"],
            "public_field": pub,
            "operator": str(p["template"]),
        }
        preconditions = ["alpha_equiv_non_capturing"]
    elif family == "G03":
        obs_paths = [("u",)]
        invariants = [("u",)]
        transformation = {"kind": "regroup_constraints", "template": int(p["template"])}
        preconditions = ["same_constraints"]
    elif family == "G04":
        obs_paths = [("u",)]
        error_kind = "ValueConflict"
        diagnostic_path = {0: ("v", "b"), 2: ("v", "a", "x")}.get(int(p["template"]), ("v", "a"))
        reason = "value_conflict"
        transformation = {"kind": "optional_activation", "template": int(p["template"])}
        preconditions = ["optional_absent"] if member_index == 0 else ["external_activation"]
    elif family == "G05":
        obs_paths = [("a",)]
        invariants = []
        if kind is RelationKind.ACCEPT_TO_REJECT:
            error_kind = "ValueConflict"
            diagnostic_path = (*obs_paths[0], "cost")
            reason = "value_conflict"
            transformation = {"kind": "stale_derived_conflict", "qty": p["v"], "factor": p["k"], "bad_cost": p["v"] * p["k"] + 1}
            preconditions = ["derived_value"]
        else:
            obs_paths = [("a", "qty"), ("a", "cost")]
            transformation = {
                "kind": "multiply",
                "factor": p["k"],
                "before_qty": p["q0"],
                "after_qty": p["q1"],
                "expected_before_cost": p["q0"] * p["k"],
                "expected_after_cost": p["q1"] * p["k"],
            }
            preconditions = ["derived_value"]
    elif family == "G06":
        obs_paths = [("xs",)] if int(p["template"]) == 0 else [("u", "xs")]
        error_kind = "ValueConflict"
        diagnostic_path = obs_paths[0]
        reason = "unsupported_list_position"
        transformation = {"kind": "unsupported_list_position", "template": int(p["template"])}
        preconditions = ["supported_positions"] if member_index == 0 else ["unsupported_position"]
    elif family == "G07":
        obs_paths = [("u",)]
        if kind is RelationKind.STATIC_REFERENCE_PRESERVED:
            transformation = {
                "kind": "move_reference_to_unexecuted_branch",
                "static_declaration": "x",
                "reference_context": "if_false_branch",
                "before_output_path": ["u", "a"],
                "after_output_path": ["u", "b"],
                "expected_before_a": p["v"] + (p["k"] if p.get("member_target_tiers", [p["tier"]])[0] == "three_plus" else 0),
                "expected_after_b": 2,
            }
            preconditions = ["static_reference_present", "unexecuted_branch"]
        else:
            error_kind = "StaticError"
            decl = "x"
            diagnostic_path = obs_paths[0]
            reason = "unreferenced"
            template = int(p["template"])
            if template == 0:
                transformation = {"kind": "delete_last_static_reference", "declaration": "x"}
                preconditions = ["static_reference_present"] if member_index == 0 else ["static_reference_deleted"]
            else:
                transformation = {"kind": "literal_label_select_not_reference", "declaration": "x"}
                preconditions = ["static_reference_present"] if member_index == 0 else ["selector_label_not_reference"]
    return RelationSpec(
        pair_id=str(p["pair_id"]),
        member_index=member_index,
        kind=kind,
        expected_before=expected_before,
        expected_after=expected_after,
        observation_paths=tuple(obs_paths),
        invariant_paths=tuple(invariants),
        expected_error_kind=error_kind,
        expected_declaration=decl,
        expected_path=diagnostic_path,
        expected_reason=reason,
        transformation=transformation,
        preconditions=tuple(preconditions),
    )


def _new_builder(recipe: dict[str, Any], member_index: int) -> CaseBuilder:
    tiers = recipe.get("member_target_tiers") or [recipe.get("tier", "basic"), recipe.get("tier", "basic")]
    target = tiers[member_index] if member_index < len(tiers) else recipe.get("tier", "basic")
    b = CaseBuilder("G", recipe["family"], recipe={**recipe, "member_index": member_index}, target_tier=target)
    fname, fscope, root = b.add_file("main.cue")
    b._g_fname = fname  # type: ignore[attr-defined]
    b._g_fscope = fscope  # type: ignore[attr-defined]
    b._g_root = root  # type: ignore[attr-defined]
    return b


def _struct_u(b: CaseBuilder, decls: list[int]) -> int:
    fname = b._g_fname  # type: ignore[attr-defined]
    fscope = b._g_fscope  # type: ignore[attr-defined]
    s = b.new_scope(fscope, fname)

    def attach(nid: int) -> int:
        # declarations were built in fscope; re-scope them into s for a clean struct.
        b.nodes[nid] = b.nodes[nid].__class__(
            node_id=nid,
            kind=b.nodes[nid].kind,
            scope_id=s,
            children=b.nodes[nid].children,
            declared_binding=b.nodes[nid].declared_binding,
            referenced_binding=b.nodes[nid].referenced_binding,
            attributes=b.nodes[nid].attributes,
        )
        for bid, binding in list(b.bindings.items()):
            if binding.declaration_node == nid and binding.owner_scope != s:
                # move the binding into the struct scope
                old = b.scopes[binding.owner_scope]
                old.bindings.setdefault(binding.name, [])
                if bid in old.bindings[binding.name]:
                    old.bindings[binding.name].remove(bid)
                b.bindings[bid] = binding.__class__(
                    binding.binding_id, binding.name, binding.kind, s, binding.file_id,
                    binding.declaration_node, binding.value_type, binding.private,
                )
                b.scopes[s].add(bid, binding.name)
        return nid

    return s


def build_g01(recipe: dict[str, Any], member_index: int) -> SemanticCase:
    b = _new_builder(recipe, member_index)
    fname, fscope = b._g_fname, b._g_fscope  # type: ignore[attr-defined]
    s = b.new_scope(fscope, fname)
    n = int(recipe["n"])
    vals = [recipe["v"] + i * 101 for i in range(n)]
    order = list(range(n)) if member_index == 0 else list(recipe["order"])
    children = []
    for i in order:
        children.append(b.add_field(s, fname, f"f{i}", b.lit(s, vals[i]), mechanisms=("G01_equivalent_json",), groups=("G",)))
    tag = str(recipe.get("tag", "e"))
    extra_opt = bool(int(recipe.get("extra_opt", 0)))
    for j in range(int(recipe.get("nextra", 0))):
        children.append(b.add_field(s, fname, f"{tag}{j}", b.lit(s, recipe["w"] + j * 7), optional=extra_opt, mechanisms=("G01_equivalent_json",), groups=("G",)))
    st = b.struct(s, children)
    u = b.add_field(fscope, fname, "u", st, mechanisms=("G01_equivalent_json",), groups=("G",))
    b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.set_relation(relation_spec(recipe, member_index))
    b.add_intended("G01_equivalent_json")
    return b.build()


def build_g02(recipe: dict[str, Any], member_index: int) -> SemanticCase:
    b = _new_builder(recipe, member_index)
    fname, fscope = b._g_fname, b._g_fscope  # type: ignore[attr-defined]
    s = b.new_scope(fscope, fname)
    var_name = recipe["old_name"] if member_index == 0 else recipe["new_name"]
    pub = str(recipe["field"])
    tag = str(recipe.get("tag", "e"))
    let_node = b.add_let(s, fname, var_name, b.lit(s, recipe["v"]), mechanisms=("G02_equivalent_json",), groups=("G",))
    decls = [let_node]
    ref_name = var_name
    if int(recipe.get("aux", 0)) == 1:
        aux_name = f"{tag}aux"
        decls.append(b.add_let(s, fname, aux_name, b.binary(s, "+", b.ident(s, var_name), b.lit(s, recipe["w"])), mechanisms=("G02_equivalent_json",), groups=("G",)))
        ref_name = aux_name
    chain = int(recipe.get("chain", 1))
    tmpl = int(recipe.get("template", 0))
    prev = ref_name
    for i in range(chain):
        nm = pub if i == 0 else f"{pub}_{i}"
        if i == 0:
            op = "*" if tmpl == 1 else "+"
            lit_val = recipe["w"] if tmpl == 1 else recipe["k"]
        else:
            op = "+" if i % 2 else "*"
            lit_val = recipe["k"] + i
        decls.append(b.add_field(s, fname, nm, b.binary(s, op, b.ident(s, prev), b.lit(s, lit_val)), mechanisms=("G02_equivalent_json",), groups=("G",), derived=True))
        prev = nm
    st = b.struct(s, decls)
    u = b.add_field(fscope, fname, "u", st, mechanisms=("G02_equivalent_json",), groups=("G",))
    b.observe(u, ObservationKind.DERIVED_FIELD, ("u", prev))
    b.set_relation(relation_spec(recipe, member_index))
    b.add_intended("G02_equivalent_json")
    return b.build()


def build_g03(recipe: dict[str, Any], member_index: int) -> SemanticCase:
    b = _new_builder(recipe, member_index)
    fname, fscope = b._g_fname, b._g_fscope  # type: ignore[attr-defined]
    tmpl = int(recipe["template"])
    n = max(2, int(recipe["n"]))
    tag = str(recipe.get("tag", "e"))
    extra = int(recipe.get("extra", 1))

    def mkfield(scope: int, nm: str, value: Any) -> int:
        return b.add_field(scope, fname, nm, b.lit(scope, value), mechanisms=("G03_equivalent_json",), groups=("G",))

    if tmpl == 0:
        values1 = {f"k{i}": recipe["v"] + i * 17 for i in range(n)}
        names1 = [f"k{i}" for i in range(n)]
        if member_index == 1:
            names1 = names1[1:] + names1[:1]
        s1 = b.new_scope(fscope, fname)
        f1 = [mkfield(s1, nm, values1[nm]) for nm in names1]
        values2 = {f"{tag}{j}": recipe["w"] + j * 29 for j in range(extra)}
        names2 = [f"{tag}{j}" for j in range(extra)]
        if member_index == 1:
            names2 = names2[::-1]
        s2 = b.new_scope(fscope, fname)
        f2 = [mkfield(s2, nm, values2[nm]) for nm in names2]
        parts = [b.struct(s1, f1), b.struct(s2, f2)]
        if member_index == 1:
            parts = parts[::-1]
        u = b.add_field(fscope, fname, "u", b.conjunction(fscope, parts), mechanisms=("G03_equivalent_json",), groups=("G",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    elif tmpl == 1:
        sc = b.new_scope(fscope, fname)
        values = {f"{tag}{i}": recipe["v"] + i * 23 for i in range(n)}
        order = list(range(n))
        if member_index == 1:
            order = order[::-1]
        flds = [mkfield(sc, f"{tag}{i}", values[f"{tag}{i}"]) for i in order]
        u = b.add_field(fscope, fname, "u", b.struct(sc, flds), mechanisms=("G03_equivalent_json",), groups=("G",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    elif tmpl == 2:
        groups = int(recipe.get("groups", 2))
        parts = []
        for gidx in range(groups):
            sc = b.new_scope(fscope, fname)
            idxs = [i for i in range(n) if i % groups == gidx]
            if member_index == 1 and len(idxs) > 1:
                idxs = idxs[1:] + idxs[:1]
            flds = [mkfield(sc, f"k{i}", recipe["v"] + i * 31) for i in idxs]
            parts.append(b.struct(sc, flds))
        if member_index == 1 and len(parts) > 1:
            parts = parts[1:] + parts[:1]
        u = b.add_field(fscope, fname, "u", b.conjunction(fscope, parts), mechanisms=("G03_equivalent_json",), groups=("G",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    else:
        sc = b.new_scope(fscope, fname)
        flds = [mkfield(sc, f"k{i}", recipe["v"] + i * 37) for i in range(n)]
        b.add_definition(fscope, fname, "#G", b.struct(sc, flds), mechanisms=("G03_equivalent_json",), groups=("G",))
        os = b.new_scope(fscope, fname)
        oflds = [mkfield(os, f"k{j}", recipe["v"] + j * 37) for j in range(extra)]
        parts = [b.ident(fscope, "#G"), b.struct(os, oflds)]
        if member_index == 1:
            parts = parts[::-1]
        u = b.add_field(fscope, fname, "u", b.conjunction(fscope, parts), mechanisms=("G03_equivalent_json",), groups=("G",))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.set_relation(relation_spec(recipe, member_index))
    b.add_intended("G03_equivalent_json")
    return b.build()


def build_g04(recipe: dict[str, Any], member_index: int) -> SemanticCase:
    b = _new_builder(recipe, member_index)
    fname, fscope = b._g_fname, b._g_fscope  # type: ignore[attr-defined]
    tmpl = int(recipe["template"])
    opts = int(recipe.get("opts", 0))
    arms = int(recipe.get("arms", 1))
    tag = str(recipe.get("tag", "e"))
    tmpl_int_node = None
    us = b.new_scope(fscope, fname)
    if tmpl == 0:
        a = b.add_field(us, fname, "a", b.builtin_type(us, "int"), optional=True, mechanisms=("G04_accept_to_reject",), groups=("G",))
        b_expr = b.binary(us, "+", b.ident(us, "a"), b.lit(us, 1))
        bf = b.add_field(us, fname, "b", b_expr, optional=True, mechanisms=("G04_accept_to_reject",), groups=("G",), derived=True)
        udecls = [a, bf]
    elif tmpl == 1:
        arm_nodes = [b.default_arm(us, b.lit(us, recipe["v"]))]
        for j in range(arms - 1):
            arm_nodes.append(b.lit(us, recipe["w"] + j))
        tmpl_int_node = arm_nodes[-1]
        a = b.add_field(us, fname, "a", b.disjunction(us, arm_nodes), optional=True, mechanisms=("G04_accept_to_reject",), groups=("G",))
        udecls = [a]
    elif tmpl == 2:
        ns = b.new_scope(us, fname)
        nx = b.add_field(ns, fname, "x", b.disjunction(ns, [b.default_arm(ns, b.lit(ns, recipe["v"])), b.builtin_type(ns, "int")]), mechanisms=("G04_accept_to_reject",), groups=("G",))
        a = b.add_field(us, fname, "a", b.struct(ns, [nx]), optional=True, mechanisms=("G04_accept_to_reject",), groups=("G",))
        udecls = [a]
    else:
        tmpl_int_node = b.builtin_type(us, "int")
        a = b.add_field(us, fname, "a", b.disjunction(us, [b.default_arm(us, b.lit(us, recipe["v"])), tmpl_int_node]), optional=True, mechanisms=("G04_accept_to_reject",), groups=("G",))
        c = b.add_field(us, fname, "c", b.disjunction(us, [b.default_arm(us, b.lit(us, recipe["w"])), b.builtin_type(us, "int")]), optional=True, mechanisms=("G04_accept_to_reject",), groups=("G",))
        udecls = [a, c]
    u = b.add_field(fscope, fname, "u", b.struct(us, udecls), mechanisms=("G04_accept_to_reject",), groups=("G",))
    if member_index == 1:
        os = b.new_scope(fscope, fname)
        if tmpl == 0:
            oa = b.add_field(os, fname, "a", b.lit(os, recipe["q0"]), mechanisms=("G04_external_activation",), groups=("G",))
            ob = b.add_field(os, fname, "b", b.lit(os, recipe["q0"] + 2), mechanisms=("G04_external_activation",), groups=("G",))
            vconj = b.conjunction(fscope, [b.ident(fscope, "u"), b.struct(os, [oa, ob], mechanisms=("G04_external_activation",), groups=("G",))])
            v = b.add_field(fscope, fname, "v", vconj, mechanisms=("G04_accept_to_reject",), groups=("G",))
            b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE, NegativeWitness("VALUE_CONFLICT", vconj, (vconj, oa, ob), "semantic"))
            b.observe(v, ObservationKind.CONSTRAINT_CONFLICT, ("v",), "semantic")
        elif tmpl == 2:
            ns2 = b.new_scope(os, fname)
            nx2 = b.add_field(ns2, fname, "x", b.lit(ns2, "conflict"), mechanisms=("G04_external_activation",), groups=("G",))
            oa = b.add_field(os, fname, "a", b.struct(ns2, [nx2]), mechanisms=("G04_external_activation",), groups=("G",))
            vconj = b.conjunction(fscope, [b.ident(fscope, "u"), b.struct(os, [oa], mechanisms=("G04_external_activation",), groups=("G",))])
            v = b.add_field(fscope, fname, "v", vconj, mechanisms=("G04_accept_to_reject",), groups=("G",))
            b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE, NegativeWitness("VALUE_CONFLICT", vconj, (vconj, oa, nx2), "semantic"))
            b.observe(v, ObservationKind.CONSTRAINT_CONFLICT, ("v",), "semantic")
        else:
            str_node = b.builtin_type(os, "string")
            oa = b.add_field(os, fname, "a", b.conjunction(os, [str_node, b.lit(os, "conflict")]), mechanisms=("G04_external_activation",), groups=("G",))
            vconj = b.conjunction(fscope, [b.ident(fscope, "u"), b.struct(os, [oa], mechanisms=("G04_external_activation",), groups=("G",))])
            v = b.add_field(fscope, fname, "v", vconj, mechanisms=("G04_accept_to_reject",), groups=("G",))
            witness_nodes = tuple(n for n in (vconj, oa, tmpl_int_node, str_node) if n is not None)
            b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE, NegativeWitness("VALUE_CONFLICT" if tmpl == 1 else "TYPE_CONFLICT", vconj, witness_nodes, "semantic"))
            b.observe(v, ObservationKind.CONSTRAINT_CONFLICT, ("v",), "semantic")
    else:
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    b.set_relation(relation_spec(recipe, member_index))
    b.add_intended("G04_expected_accept_reject")
    return b.build()


def _item_with_extra(b: CaseBuilder, fscope: int, fname: str, recipe: dict[str, Any], idx: int) -> None:
    s = b.new_scope(fscope, fname)
    qty = b.add_field(s, fname, "qty", b.builtin_type(s, "int"), mechanisms=("G05_derived_recompute",), groups=("G",))
    # Split price into signed contributions that sum to the specified factor.
    contributions = []
    remainder = recipe["k"]
    for i, op in enumerate(recipe["ops"][:recipe["chain"]]):
        sign = "-" if op == "-" else "+"
        part = recipe["w"] + i
        remainder -= part if sign == "+" else -part
        contributions.append((sign, part))
    expr = b.lit(s, remainder)
    for sign, part in contributions:
        expr = b.binary(s, sign, expr, b.lit(s, part))
    price = b.add_field(s, fname, "price", expr)
    cost = b.add_field(s, fname, "cost", b.binary(s, "*", b.ident(s, "qty"), b.ident(s, "price")))
    fields = [qty, price, cost]
    b.add_definition(fscope, fname, "#Item", b.struct(s, fields, mechanisms=("G05_derived_recompute",), groups=("G",)), mechanisms=("G05_derived_recompute",), groups=("G",))


def build_g05(recipe: dict[str, Any], member_index: int) -> SemanticCase:
    b = _new_builder(recipe, member_index)
    fname, fscope = b._g_fname, b._g_fscope  # type: ignore[attr-defined]
    _item_with_extra(b, fscope, fname, recipe, member_index)
    os = b.new_scope(fscope, fname)
    tmpl = int(recipe["template"])
    if tmpl == 0:
        qty_val = recipe["v"]
        ov = b.add_field(os, fname, "qty", b.lit(os, qty_val), mechanisms=("G05_override",), groups=("G",))
        ov_fields = [ov]
        if member_index == 1:
            bad = b.add_field(os, fname, "cost", b.lit(os, qty_val * recipe["k"] + 1), mechanisms=("G05_stale_derived",), groups=("G",))
            ov_fields.append(bad)
        conj = b.conjunction(fscope, [b.ident(fscope, "#Item"), b.struct(os, ov_fields, mechanisms=("G05_override_struct",), groups=("G",))])
        a = b.add_field(fscope, fname, "a", conj, mechanisms=("G05_derived_recompute",), groups=("G",))
        if member_index == 1:
            b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE, NegativeWitness("VALUE_CONFLICT", conj, (conj, bad), "semantic"))
            b.observe(a, ObservationKind.CONSTRAINT_CONFLICT, ("a",), "semantic")
        else:
            b.observe(a, ObservationKind.DERIVED_FIELD, ("a", "cost"))
    else:
        q = recipe["q0"] if member_index == 0 else recipe["q1"]
        ov = b.add_field(os, fname, "qty", b.lit(os, q), mechanisms=("G05_override",), groups=("G",))
        conj = b.conjunction(fscope, [b.ident(fscope, "#Item"), b.struct(os, [ov], mechanisms=("G05_override_struct",), groups=("G",))])
        a = b.add_field(fscope, fname, "a", conj, mechanisms=("G05_derived_recompute",), groups=("G",))
        b.observe(a, ObservationKind.DERIVED_FIELD, ("a", "cost"))
    b.set_relation(relation_spec(recipe, member_index))
    b.observe(a, ObservationKind.OUTPUT_FIELD, ("a", "qty"))
    b.add_intended("G05_expected_field_change")
    return b.build()


def _g06_comp_list(b: CaseBuilder, parent_scope: int, source_scope: int, source_expr: int, fname: str, base_val: int, out_val: int) -> tuple[int, int]:
    cs = b.new_scope(parent_scope, fname)
    fn = b.add_for_clause(cs, source_scope, source_expr, ["x"], file_id=fname, mechanisms=("G06_list_position",), groups=("G",))
    cond = b.binary(cs, "==", b.ident(cs, "x"), b.lit(cs, base_val))
    iff = b.add_if_clause(cs, cond)
    comp = b.add_comprehension(parent_scope, [fn, iff], b.lit(cs, out_val), mechanisms=("G06_list_position",), groups=("G",))
    return comp, cs


def build_g06(recipe: dict[str, Any], member_index: int) -> SemanticCase:
    b = _new_builder(recipe, member_index)
    fname, fscope = b._g_fname, b._g_fscope  # type: ignore[attr-defined]
    tmpl = int(recipe["template"])
    base_val = int(recipe["v"])
    out_val = int(recipe["w"])
    width = recipe.get("width", 1)
    if out_val == base_val:
        out_val += width
    s = fscope if tmpl == 0 else b.new_scope(fscope, fname)
    prefix = [base_val + i for i in range(width)]
    support = prefix if member_index else [*prefix, out_val]
    basis = b.list_expr(s, [b.lit(s, v) for v in support])
    if tmpl == 0:
        owner = b.reserve()
        b.declare_binding(s, "xs", BindingKind.FIELD, owner, fname)
    else:
        owner = b.add_field(s, fname, "xs", basis, optional=True)
    comp, _ = _g06_comp_list(b, s, s, b.ident(s, "xs"), fname, base_val, out_val)
    values = b.list_expr(s, [b.lit(s, v) for v in prefix] + [comp])
    if tmpl == 0:
        xs = b.finish_field(owner, s, "xs", b.conjunction(s, [values, basis]))
        b.observe(xs, ObservationKind.LIST_POSITION, ("xs",))
    else:
        normal = b.add_field(s, fname, "xs", values, declare_binding=False)
        u = b.add_field(fscope, fname, "u", b.struct(s, [owner, normal]))
        b.observe(u, ObservationKind.LIST_POSITION, ("u", "xs"))
    if member_index:
        b.set_intent(GenerationIntent.SEMANTIC_NEGATIVE,
                     NegativeWitness("UNSUPPORTED_OUTPUT_POSITION", basis, (basis, comp, values), "semantic"))
    b.set_relation(relation_spec(recipe, member_index))
    b.add_intended("G06_list_position")
    return b.build()


def build_g07(recipe: dict[str, Any], member_index: int) -> SemanticCase:
    b = _new_builder(recipe, member_index)
    fname, fscope = b._g_fname, b._g_fscope  # type: ignore[attr-defined]
    tmpl = int(recipe["template"])
    us = b.new_scope(fscope, fname)
    tiers = recipe.get("member_target_tiers", [recipe["tier"], ""])
    depth = recipe["nf"] + 1
    # Vary the value being referenced, not unrelated siblings.
    def nested_value(scope, levels):
        if not levels:
            return b.lit(scope, recipe["v"])
        inner = b.new_scope(scope, fname)
        value = nested_value(inner, levels - 1)
        return b.struct(inner, [b.add_field(inner, fname, f"part{levels}", value)])

    fields = []
    arithmetic = tmpl == 0 and tiers[0] == "three_plus"
    value = nested_value(us, depth if tmpl == 0 and not arithmetic else 0)
    if tmpl == 2:
        for i in range(depth):
            name = f"ref{i}"
            fields.append(b.add_let(us, fname, name, value))
            value = b.ident(us, name)
    letx = b.add_let(us, fname, "x", value)
    fields.append(letx)
    if member_index == 0 or tmpl == 2:
        name = "x"
        scope = b.new_scope(us, fname) if member_index else us
        expr = b.ident(scope, name)
        if arithmetic:
            for i in range(depth):
                expr = b.binary(scope, "+", expr, b.lit(scope, i + 1))
        elif tiers[0] == "three_plus":
            expr = b.binary(scope, "+", expr, b.lit(scope, recipe["k"]))
        af = b.add_field(scope, fname, "a", expr)
        if member_index:
            fields.append(b.conditional(us, b.lit(us, False, "bool"), [af]))
            fields.append(b.add_field(us, fname, "b", b.lit(us, 2)))
        else:
            fields.append(af)
    elif tmpl == 0:
        expr = nested_value(us, 0 if arithmetic else depth)
        if arithmetic:
            for i in range(depth):
                expr = b.binary(us, "+", expr, b.lit(us, i + 1))
        fields.append(b.add_field(us, fname, "a", expr))
    else:
        inner = b.new_scope(us, fname)
        xf = b.add_field(inner, fname, "x", nested_value(inner, depth))
        fields.append(b.add_field(us, fname, "a", b.struct(inner, [xf])))
        fields.append(b.add_field(us, fname, "b", b.selector(us, b.ident(us, "a"), "x")))
    u = b.add_field(fscope, fname, "u", b.struct(us, fields))
    if member_index == 0:
        b.observe(u, ObservationKind.DERIVED_FIELD, ("u", "a"))
    elif tmpl == 2:
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",))
    else:
        b.set_intent(GenerationIntent.STATIC_NEGATIVE, NegativeWitness("UNREFERENCED_DECLARATION", letx, (letx, u), "static"))
        b.observe(u, ObservationKind.STATIC_DECLARATION, ("u",), "static")
    b.set_relation(relation_spec(recipe, member_index))
    b.add_intended("G07_static_reference")
    return b.build()


BUILDERS = {
    "G01": build_g01,
    "G02": build_g02,
    "G03": build_g03,
    "G04": build_g04,
    "G05": build_g05,
    "G06": build_g06,
    "G07": build_g07,
}


def build_pair(recipe: dict[str, Any]) -> tuple[list[SemanticCase], dict[str, Any]]:
    family = recipe["family"]
    fn = BUILDERS[family]
    c0 = fn(recipe, 0)
    c1 = fn(recipe, 1)
    meta = {
        "family": family,
        "pair_slot": int(recipe["pair_slot"]),
        "pair_id": str(recipe["pair_id"]),
        "relation_kind": relation_spec(recipe, 0).kind.value,
    }
    return [c0, c1], meta


def generate_pair(family: str, pair_slot: int, attempt: int, rng: Any, tier: str):
    from .serialize import case_base_dict

    recipe = propose_pair_recipe(family, pair_slot, attempt, rng, tier)
    cases, meta = build_pair(recipe)
    return [case_base_dict(c) for c in cases], meta
