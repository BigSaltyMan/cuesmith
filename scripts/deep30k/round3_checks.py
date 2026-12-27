"""Round 3 fault injection. No tool invocation or real campaign reservations."""
from dataclasses import replace
from random import Random

from . import audit, authorization, canonical, fingerprints, generators
from .builder import CaseBuilder, GenerationError
from .generation_validation import validate_semantic_case, validate_negative_witness
from .program_validation import validate_declaration_ownership, validate_rendered_program
from .render import render_case_with_witness
from .semantic_ir import NodeKind as K, ObservationKind, RelationOutcome
from .semantic_slice import extract_semantic_slice
from .type_analysis import build_type_environment, TypeKind


def _case(family, slot=1, tier="deep", mutation=None):
    recipe = generators.propose_recipe(family[0], family, Random(4), tier, slot, 0)
    recipe.pop("mutation", None)
    if mutation:
        recipe["mutation"] = mutation
    return generators.rebuild_case_from_recipe(recipe)


def exercise(check):
    b = CaseBuilder("A", "A01", recipe={}, target_tier="basic")
    b.add_file("main.cue")
    b.reserve()
    try:
        b.build()
    except GenerationError:
        check("W11 undefined reservation", True)
    else:
        check("W11 undefined reservation", False)

    obj = _case("E04")
    program = render_case_with_witness(obj)
    root = obj.nodes[obj.files[0].root_node]
    definition = next(i for i in root.children if obj.nodes[i].attributes.get("name") == "#Node")
    check("W11 recursive definition emitted", definition in program.node_spans and "#Node:" in program.files["main.cue"])
    for label, children in (("missing", tuple(i for i in root.children if i != definition)),
                            ("duplicate", root.children + (definition,))):
        bad = replace(obj, nodes={**obj.nodes, root.node_id: replace(root, children=children)})
        check("W11 " + label, bool(validate_declaration_ownership(bad)))
    omitted = replace(program, emitted_declarations=program.emitted_declarations - {definition})
    check("W11 renderer omission", bool(validate_rendered_program(obj, omitted)))
    bid = next(i for i,x in obj.bindings.items() if x.declaration_node == definition)
    bad = replace(obj, bindings={**obj.bindings, bid: replace(obj.bindings[bid], file_id="wrong.cue")})
    check("W11 wrong file", bool(validate_declaration_ownership(bad)))

    for family, expected in (("B04", TypeKind.INT), ("D04", TypeKind.STRUCT)):
        obj = _case(family)
        loop = next(n for n in obj.nodes.values() if n.kind == K.FOR_CLAUSE)
        src = obj.nodes[loop.children[0]]
        env = build_type_environment(obj)
        check("W12 direct " + family, env.iteration_source_fact(loop.node_id).element.kind == expected)
        wrapper = replace(src, node_id=max(obj.nodes)+1, kind=K.LIST, children=(src.node_id,),
                          attributes={}, referenced_binding=None)
        wrapped = replace(obj, nodes={**obj.nodes, wrapper.node_id: wrapper,
                                      loop.node_id: replace(loop, children=(wrapper.node_id,))})
        env = build_type_environment(wrapped)
        check("W12 wrapped " + family, env.iteration_source_fact(loop.node_id).element.kind == TypeKind.LIST)
        facts = validate_semantic_case(wrapped)
        check("W14 wrapper not direct " + family, "4B_list_self_ref" not in facts["mechanism_witnesses"])
        if family == "B04":
            check("W12 list comparison", any("INVALID_BINARY" in e for e in facts["errors"]))

    def projected(extra, whole=False):
        b = CaseBuilder("G", "G07", recipe={}, target_tier="two")
        f, root, _ = b.add_file("main.cue")
        s = b.new_scope(root, f)
        siblings = [b.add_field(s, f, f"s{i}", b.lit(s, i)) for i in range(extra)]
        x = b.add_let(s, f, "x", b.lit(s, 8))
        a = b.add_field(s, f, "a", b.ident(s, "x"))
        u = b.add_field(root, f, "u", b.struct(s, siblings + [x,a]))
        b.observe(u, ObservationKind.OUTPUT_FIELD, ("u",) if whole else ("u","a"))
        return b.build()

    for fp in (canonical.semantic_core_fingerprint, canonical.dependency_shape_fingerprint):
        check("W13 sibling removal " + fp.__name__, fp(projected(4)) == fp(projected(0)))
        check("W13 whole output " + fp.__name__, fp(projected(4, True)) != fp(projected(0, True)))
    for slot in (1,301,551,801,1051,1301):
        obj = _case("D04", slot)
        clean = replace(obj, intended_mechanisms=(), nodes={
            i:replace(n, attributes={k:v for k,v in n.attributes.items() if k not in ("semantic_groups","mechanisms","derived")})
            for i,n in obj.nodes.items()})
        facts = validate_semantic_case(clean)
        check(f"W14 independent D04 {slot}", facts["valid"] and facts["combination"]["connected"])
    fake = projected(0)
    fake.nodes = {i:replace(n, attributes={**n.attributes, "semantic_groups":["4A","4B","4C"],
                  "mechanisms":["4A_default_recompute","4B_list_self_ref"]}) for i,n in fake.nodes.items()}
    check("W14 forged labels", "4A_default_recompute" not in validate_semantic_case(fake)["mechanism_witnesses"])
    for family, kind in (("B04","MISSING_POSITION"), ("B05","ELEMENT_CONSTRAINT_CONFLICT"),
                         ("D04","STALE_DERIVED_VALUE")):
        obj = _case(family, mutation=kind)
        check("W15 reversible " + kind, not validate_negative_witness(obj, extract_semantic_slice(obj)))
        check("W15 disconnected " + kind, bool(validate_negative_witness(obj, set())))

    reject = {"status":"semantic_reject", "stderr":"u.xy: conflicting values"}
    ok = {"status":"success", "value":1}
    def fails(spec, old, new):
        return audit.evaluate_relation(spec, old, new)[0] == RelationOutcome.VIOLATED
    check("W17 double rejection", fails({"relation_kind":"EQUIVALENT_JSON"}, reject, reject))
    check("W17 JSON change", fails({"relation_kind":"EXPECTED_DIAGNOSTIC_CHANGE"}, ok, dict(ok,value=2)))
    for path, stderr in (("x","xyz: conflicting values"), ("u.x",reject["stderr"]),
                         ("x","x: incomplete value\ny: conflicting values")):
        check("W17 exact diagnostic " + path, fails({"relation_kind":"ACCEPT_TO_REJECT",
              "expected_declaration":path,"expected_error_kind":"ValueConflict"}, ok, dict(reject,stderr=stderr)))
    spec = {"relation_kind":"EXPECTED_FIELD_CHANGE","observation_paths":[["q"],["v"]],
            "transformation":{"kind":"multiply","factor":3,"before_qty":1,"after_qty":2,
                              "expected_before_cost":3,"expected_after_cost":6}}
    for val in (True, "1", None, {}, [], 1.0):
        check("W17 non-exact " + repr(val), fails(spec,dict(ok,value={"q":val,"v":3}),dict(ok,value={"q":2,"v":6})))
    for expr in ('"x"', "obj.x", "let x = 1 a: x"):
        src = "u: { let x = 1 if false { a: " + expr + " } b: 2 }"
        check("W17 static " + expr, not audit._static_reference({"files":{"main.cue":src}}, "x", True))
    obj = {"files":{"main.cue":"x: 1\\n"},"inputs":["main.cue"],"mode":"single"}
    obj["execution_fingerprint"] = fingerprints.execution_fingerprint(obj)
    obj["normalized_fingerprint"] = fingerprints.normalized_source_fingerprint(obj)
    for key in ("execution_fingerprint","normalized_fingerprint"):
        try:
            authorization._case_fp_sets({"cases":[{**obj,key:"0"*64}]})
        except authorization.AuthorizationError:
            check("W18 forged " + key, True)
        else:
            check("W18 forged " + key, False)
