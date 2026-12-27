"""Lightweight independent abstract type propagation for Deep30K Round 3.

This is deliberately not a CUE evaluator. It infers container/element types
from published source declarations and detects invalid positive-generation key
operands (notably list/list iteration-type mismatches).
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Any

from .program_validation import collect_render_reachability
from .semantic_ir import BindingKind, NodeKind, SemanticCase


class TypeKind(str, Enum):
    UNKNOWN = "UNKNOWN"
    TOP = "TOP"
    NULL = "NULL"
    BOOL = "BOOL"
    INT = "INT"
    NUMBER = "NUMBER"
    STRING = "STRING"
    BYTES = "BYTES"
    STRUCT = "STRUCT"
    LIST = "LIST"
    UNION = "UNION"
    INVALID = "INVALID"


@dataclass(frozen=True)
class TypeFact:
    kind: TypeKind
    element: "TypeFact | None" = None
    fields: tuple[tuple[str, "TypeFact"], ...] = ()
    alternatives: tuple["TypeFact", ...] = ()
    provenance: tuple[int, ...] = ()


UNKNOWN = TypeFact(TypeKind.UNKNOWN)
TOP = TypeFact(TypeKind.TOP)
INVALID = TypeFact(TypeKind.INVALID)
INT = TypeFact(TypeKind.INT)
NUMBER = TypeFact(TypeKind.NUMBER)
STRING = TypeFact(TypeKind.STRING)
BYTES = TypeFact(TypeKind.BYTES)
BOOL = TypeFact(TypeKind.BOOL)
NULL = TypeFact(TypeKind.NULL)


def list_type(element: TypeFact, prov: tuple[int, ...] = ()) -> TypeFact:
    return TypeFact(TypeKind.LIST, element=element, provenance=prov)


def struct_type(fields: dict[str, TypeFact] | list[tuple[str, TypeFact]], prov: tuple[int, ...] = ()) -> TypeFact:
    if isinstance(fields, dict):
        items = tuple(sorted(fields.items()))
    else:
        items = tuple(sorted(fields))
    return TypeFact(TypeKind.STRUCT, fields=items, provenance=prov)


def union_type(alts: list[TypeFact], prov: tuple[int, ...] = ()) -> TypeFact:
    flat: list[TypeFact] = []
    for a in alts:
        if a.kind is TypeKind.UNION:
            flat.extend(a.alternatives)
        elif a.kind is not TypeKind.UNKNOWN:
            flat.append(a)
    if not flat:
        return UNKNOWN
    if all(a == flat[0] for a in flat):
        return flat[0]
    # Drop UNKNOWN in union only when a concrete alternative exists.
    concrete = [a for a in flat if a.kind is not TypeKind.UNKNOWN]
    if not concrete:
        return UNKNOWN
    uniq: list[TypeFact] = []
    for a in concrete:
        if a not in uniq:
            uniq.append(a)
    if len(uniq) == 1:
        return uniq[0]
    return TypeFact(TypeKind.UNION, alternatives=tuple(uniq), provenance=prov)


def join_types(a: TypeFact, b: TypeFact, prov: tuple[int, ...] = ()) -> TypeFact:
    if a.kind is TypeKind.UNKNOWN:
        return b
    if b.kind is TypeKind.UNKNOWN:
        return a
    if a.kind is TypeKind.INVALID or b.kind is TypeKind.INVALID:
        return INVALID
    if a == b:
        return a
    if a.kind is TypeKind.LIST and b.kind is TypeKind.LIST:
        return list_type(join_types(a.element or UNKNOWN, b.element or UNKNOWN), prov or a.provenance + b.provenance)
    if a.kind is TypeKind.STRUCT and b.kind is TypeKind.STRUCT:
        f = dict(a.fields)
        for k, v in b.fields:
            f[k] = join_types(f[k], v) if k in f else v
        return struct_type(f, prov or a.provenance + b.provenance)
    # numeric widening
    if {a.kind, b.kind} == {TypeKind.INT, TypeKind.NUMBER}:
        return NUMBER
    return union_type([a, b], prov)


def _field_lookup(t: TypeFact, name: str) -> TypeFact:
    if t.kind is TypeKind.STRUCT:
        for k, v in t.fields:
            if k == name:
                return v
        return UNKNOWN
    if t.kind is TypeKind.UNION:
        vals = [_field_lookup(a, name) for a in t.alternatives]
        concrete = [v for v in vals if v.kind is not TypeKind.UNKNOWN]
        if not concrete:
            return UNKNOWN
        out = concrete[0]
        for v in concrete[1:]:
            out = join_types(out, v)
        return out
    return UNKNOWN


def _literal_type(a: dict[str, Any]) -> TypeFact:
    lk = str(a.get("literal_kind", "int"))
    return {
        "int": INT,
        "number": NUMBER,
        "string": STRING,
        "bytes": BYTES,
        "bool": BOOL,
        "null": NULL,
    }.get(lk, UNKNOWN)


class TypeEnvironment:
    def __init__(self, case: SemanticCase, reachable: set[int] | None = None):
        self.case = case
        self.reachable = reachable if reachable is not None else collect_render_reachability(case).reachable
        self.facts: dict[int, TypeFact] = {}
        self.binding_decl: dict[int, int] = {
            b.binding_id: b.declaration_node
            for b in case.bindings.values()
            if b.declaration_node in self.reachable
        }
        self.decl_bindings: dict[int, list[int]] = {}
        for bid, nid in self.binding_decl.items():
            self.decl_bindings.setdefault(nid, []).append(bid)

    def infer_node(self, node_id: int, stack: set[int] | None = None) -> TypeFact:
        if node_id not in self.case.nodes:
            return UNKNOWN
        if stack is None:
            stack = set()
        if node_id in stack:
            return self.facts.get(node_id, UNKNOWN)
        stack = stack | {node_id}
        n = self.case.nodes[node_id]
        k = n.kind
        a = n.attributes
        decl_src = None
        if n.declared_binding is not None:
            decl_src = n.declared_binding
        elif node_id in self.decl_bindings and self.decl_bindings[node_id]:
            decl_src = self.decl_bindings[node_id][-1]
        if k is NodeKind.LITERAL:
            return _literal_type(a)
        if k is NodeKind.IDENT:
            if a.get("builtin"):
                nm = str(a.get("name", ""))
                return {
                    "int": INT, "string": STRING, "bool": BOOL, "bytes": BYTES,
                    "number": NUMBER, "null": NULL,
                }.get(nm, UNKNOWN)
            bid = n.referenced_binding
            if bid is None:
                return UNKNOWN
            if bid in self.facts:
                return self.facts[bid]
            decl = self.binding_decl.get(bid)
            if decl is None or decl not in self.case.nodes:
                return UNKNOWN
            b = self.case.bindings.get(bid)
            decl_node = self.case.nodes[decl]
            # Iteration bindings are typed solely from the for-clause source;
            # never fall through to the for-clause's source expression itself.
            if decl_node.kind is NodeKind.FOR_CLAUSE or (
                b is not None and b.kind in (BindingKind.ITERATION_VALUE, BindingKind.ITERATION_KEY)
            ):
                return UNKNOWN
            return self._infer_decl_value(decl, stack)
        if k in (
            NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD,
            NodeKind.LET_DECL, NodeKind.FIELD_ALIAS, NodeKind.LET_CLAUSE,
            NodeKind.PATTERN_FIELD, NodeKind.EXPR_ALIAS,
        ):
            return self._infer_decl_value(node_id, stack)
        if k is NodeKind.STRUCT:
            f: dict[str, TypeFact] = {}
            for c in n.children:
                cn = self.case.nodes.get(c)
                if cn is None:
                    continue
                if cn.kind in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD, NodeKind.FIELD_ALIAS, NodeKind.PATTERN_FIELD):
                    nm = str(cn.attributes.get("name", cn.attributes.get("alias_name", "")))
                    ft = self.infer_node(c, stack)
                    if nm:
                        f[nm] = join_types(f[nm], ft) if nm in f else ft
                elif cn.kind is NodeKind.EMBED and cn.children:
                    et = self.infer_node(cn.children[0], stack)
                    if et.kind is TypeKind.STRUCT:
                        for nm, ft in et.fields:
                            f[nm] = join_types(f[nm], ft) if nm in f else ft
            return struct_type(f, (node_id,))
        if k is NodeKind.LIST:
            elems = []
            for c in n.children:
                cn = self.case.nodes.get(c)
                if cn is None or cn.kind is NodeKind.LIST_TAIL:
                    continue
                elems.append(self.infer_node(c, stack))
            if not elems:
                return list_type(UNKNOWN, (node_id,))
            el = elems[0]
            for e in elems[1:]:
                el = join_types(el, e)
            return list_type(el, (node_id,))
        if k is NodeKind.LIST_TAIL:
            if n.children:
                return self.infer_node(n.children[0], stack)
            return UNKNOWN
        if k is NodeKind.SELECTOR:
            bt = self.infer_node(n.children[0], stack) if n.children else UNKNOWN
            return _field_lookup(bt, str(a.get("field", "")))
        if k is NodeKind.INDEX:
            bt = self.infer_node(n.children[0], stack) if n.children else UNKNOWN
            if bt.kind is TypeKind.LIST:
                return bt.element or UNKNOWN
            if bt.kind is TypeKind.UNION:
                vals = []
                for alt in bt.alternatives:
                    if alt.kind is TypeKind.LIST:
                        vals.append(alt.element or UNKNOWN)
                    elif alt.kind is TypeKind.STRUCT:
                        vals.append(alt)
                if vals:
                    out = vals[0]
                    for v in vals[1:]:
                        out = join_types(out, v)
                    return out
            return UNKNOWN
        if k is NodeKind.SLICE:
            return self.infer_node(n.children[0], stack) if n.children else UNKNOWN
        if k in (NodeKind.DEFAULT_ARM,):
            return self.infer_node(n.children[0], stack) if n.children else UNKNOWN
        if k is NodeKind.DISJUNCTION:
            return union_type([self.infer_node(c, stack) for c in n.children], (node_id,))
        if k is NodeKind.CONJUNCTION:
            out = UNKNOWN
            for c in n.children:
                out = join_types(out, self.infer_node(c, stack), (node_id,))
            return out
        if k is NodeKind.COMPREHENSION:
            if not n.children:
                return UNKNOWN
            body = n.children[-1]
            bt = self.infer_node(body, stack)
            # A list comprehension node contributes element values to its
            # enclosing LIST bracket node (the bracket owns the list type);
            # a struct comprehension produces the body struct itself.
            return bt
        if k is NodeKind.BINARY:
            op = str(a.get("op", "+"))
            lt = self.infer_node(n.children[0], stack)
            rt = self.infer_node(n.children[1], stack)
            if op in ("+", "-", "*", "/", "%", "&&", "||", "<", ">", "<=", ">=", "==", "!="):
                if lt.kind in (TypeKind.LIST, TypeKind.STRUCT) or rt.kind in (TypeKind.LIST, TypeKind.STRUCT):
                    return INVALID
            if op in ("==", "!=", "<", ">", "<=", ">=", "&&", "||"):
                return BOOL
            if op == "+" and (lt.kind is TypeKind.STRING or rt.kind is TypeKind.STRING):
                return STRING if lt.kind in (TypeKind.STRING, TypeKind.UNKNOWN) and rt.kind in (TypeKind.STRING, TypeKind.UNKNOWN) else UNKNOWN
            if lt.kind is TypeKind.INT and rt.kind is TypeKind.INT:
                return INT
            if lt.kind in (TypeKind.INT, TypeKind.NUMBER) and rt.kind in (TypeKind.INT, TypeKind.NUMBER):
                return NUMBER
            return UNKNOWN
        if k is NodeKind.UNARY:
            op = str(a.get("op", "!"))
            if op in ("!", "=~", "!~"):
                return BOOL
            return INT
        if k is NodeKind.CALL:
            fn = str(a.get("fn", ""))
            if fn == "len":
                return INT
            return UNKNOWN
        if k is NodeKind.STRING_INTERPOLATION:
            return STRING
        if k is NodeKind.BYTES_INTERPOLATION:
            return BYTES
        if k is NodeKind.CONDITIONAL:
            return UNKNOWN
        if k is NodeKind.EMBED:
            return self.infer_node(n.children[0], stack) if n.children else UNKNOWN
        return UNKNOWN

    def _infer_decl_value(self, node_id: int, stack: set[int]) -> TypeFact:
        n = self.case.nodes[node_id]
        if not n.children:
            return UNKNOWN
        val = self.infer_node(n.children[0], stack | {node_id})
        # A field alias / assignment alias contributes its value type.
        return val

    def propagate(self, max_rounds: int = 32) -> None:
        # Fixed point over declaration facts and iteration-binding facts.
        # Recompute rather than join monotonically so that an early UNKNOWN or
        # cyclic provisional INVALID can be corrected once a source is known.
        self.facts = {}
        for _ in range(max_rounds):
            new_facts: dict[int, TypeFact] = {}
            for bid, nid in sorted(self.binding_decl.items()):
                if nid not in self.case.nodes:
                    continue
                n = self.case.nodes[nid]
                b = self.case.bindings.get(bid)
                if n.kind is NodeKind.FOR_CLAUSE or (
                    b is not None and b.kind in (BindingKind.ITERATION_VALUE, BindingKind.ITERATION_KEY)
                ):
                    continue
                if n.kind not in (
                    NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD,
                    NodeKind.LET_DECL, NodeKind.LET_CLAUSE, NodeKind.FIELD_ALIAS,
                    NodeKind.PATTERN_FIELD, NodeKind.EXPR_ALIAS,
                ):
                    continue
                if not n.children:
                    new_facts[bid] = UNKNOWN
                    continue
                new_facts[bid] = self.infer_node(n.children[0])
            for nid in sorted(self.reachable):
                n = self.case.nodes.get(nid)
                if n is None or n.kind is not NodeKind.FOR_CLAUSE:
                    continue
                kinds = [b for b in self.case.bindings.values() if b.declaration_node == nid]
                if not n.children:
                    for b in kinds:
                        new_facts[b.binding_id] = UNKNOWN
                    continue
                src_t = self.infer_node(n.children[0])
                names = list(n.attributes.get("names", []))
                if src_t.kind is TypeKind.LIST:
                    value_t, key_t = src_t.element or UNKNOWN, INT
                elif src_t.kind is TypeKind.STRUCT:
                    value_t, key_t = src_t, STRING
                else:
                    value_t, key_t = UNKNOWN, UNKNOWN
                for j, b in enumerate(sorted(kinds, key=lambda x: x.binding_id)):
                    t = key_t if (len(names) == 2 and j == 0) or b.kind is BindingKind.ITERATION_KEY else value_t
                    new_facts[b.binding_id] = t
            if new_facts == self.facts:
                break
            self.facts = new_facts

    def type_of_node(self, node_id: int) -> TypeFact:
        return self.infer_node(node_id)

    def iteration_source_fact(self, for_node: int) -> TypeFact:
        n = self.case.nodes[for_node]
        return self.infer_node(n.children[0]) if n.children else UNKNOWN


def build_type_environment(case: SemanticCase, reachable: set[int] | None = None) -> TypeEnvironment:
    env = TypeEnvironment(case, reachable)
    env.propagate()
    return env


def resolve_iteration_source_identity(case: SemanticCase, source_node: int, env: TypeEnvironment) -> dict[str, Any]:
    n = case.nodes[source_node]
    if n.kind is NodeKind.IDENT:
        return {"kind": "DIRECT_BINDING", "binding_id": n.referenced_binding, "source_kind": "IDENT"}
    if n.kind is NodeKind.EXPR_ALIAS and n.children:
        inner = resolve_iteration_source_identity(case, n.children[0], env)
        if inner.get("kind") == "DIRECT_BINDING":
            return inner
    if n.kind is NodeKind.LIST:
        return {"kind": "WRAPPED_LIST", "binding_id": None, "source_kind": "LIST"}
    if n.kind is NodeKind.SELECTOR:
        return {"kind": "PROJECTED_SOURCE", "binding_id": None, "source_kind": "SELECTOR"}
    if n.kind is NodeKind.SLICE:
        return {"kind": "SLICED_SOURCE", "binding_id": None, "source_kind": "SLICE"}
    return {"kind": "OTHER_SOURCE", "binding_id": None, "source_kind": n.kind.value}


def validate_expression_types(case: SemanticCase, env: TypeEnvironment) -> list[str]:
    errors: list[str] = []
    for nid in sorted(env.reachable):
        n = case.nodes.get(nid)
        if n is None:
            continue
        k = n.kind
        if k is NodeKind.FOR_CLAUSE:
            src_t = env.iteration_source_fact(nid)
            if src_t.kind in (TypeKind.INT, TypeKind.NUMBER, TypeKind.STRING, TypeKind.BYTES, TypeKind.BOOL, TypeKind.NULL, TypeKind.INVALID):
                errors.append(f"INVALID_FOR_SOURCE:{nid}:{src_t.kind.value}")
        elif k is NodeKind.BINARY:
            op = str(n.attributes.get("op", "+"))
            if op in ("+", "-", "*", "/", "%", "<", ">", "<=", ">=", "==", "!="):
                for ci in n.children[:2]:
                    t = env.type_of_node(ci)
                    if t.kind in (TypeKind.LIST, TypeKind.STRUCT, TypeKind.INVALID):
                        errors.append(f"INVALID_BINARY_OPERAND_TYPE:{nid}:{op}:{t.kind.value}")
        elif k is NodeKind.SELECTOR:
            if n.children:
                t = env.type_of_node(n.children[0])
                if t.kind is TypeKind.LIST:
                    errors.append(f"INVALID_SELECTOR_TARGET_TYPE:{nid}:LIST")
                elif t.kind is TypeKind.INVALID:
                    errors.append(f"INVALID_SELECTOR_TARGET_TYPE:{nid}:INVALID")
        elif k is NodeKind.INDEX:
            if n.children:
                t = env.type_of_node(n.children[0])
                if t.kind in (TypeKind.INT, TypeKind.STRING, TypeKind.BOOL, TypeKind.NUMBER, TypeKind.INVALID):
                    errors.append(f"INVALID_INDEX_TARGET_TYPE:{nid}:{t.kind.value}")
        elif k is NodeKind.CONJUNCTION:
            # Conjoining a definitely-list expression with a definite struct is
            # an invalid positive element-shape mismatch.
            ts = [env.type_of_node(c) for c in n.children]
            if any(t.kind is TypeKind.LIST for t in ts) and any(t.kind is TypeKind.STRUCT for t in ts):
                errors.append(f"INVALID_CONJUNCTION_OPERAND_TYPE:{nid}:LIST_AND_STRUCT")
    return errors


def for_clause_direct_self(case: SemanticCase, for_node: int, env: TypeEnvironment, owner_binding: int | None) -> bool:
    n = case.nodes[for_node]
    if not n.children:
        return False
    ident = resolve_iteration_source_identity(case, n.children[0], env)
    return ident.get("kind") == "DIRECT_BINDING" and ident.get("binding_id") == owner_binding
