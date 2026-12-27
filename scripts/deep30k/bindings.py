"""Lexical binding model and validation for Deep30K semantic IR."""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from .semantic_ir import BindingKind, NodeKind


@dataclass(frozen=True)
class GenBinding:
    binding_id: int
    name: str
    kind: BindingKind
    owner_scope: int
    file_id: str
    declaration_node: int
    value_type: str = "any"
    private: bool = False


@dataclass
class GenScope:
    scope_id: int
    parent_scope: int | None
    file_id: str
    bindings: dict[str, list[int]] = field(default_factory=dict)

    def add(self, binding_id: int, name: str) -> None:
        self.bindings.setdefault(name, []).append(binding_id)


def scope_chain(scopes: dict[int, GenScope], scope_id: int) -> list[int]:
    out: list[int] = []
    seen: set[int] = set()
    cur: int | None = scope_id
    while cur is not None and cur not in seen:
        seen.add(cur)
        out.append(cur)
        sc = scopes.get(cur)
        cur = sc.parent_scope if sc is not None else None
    return out


def visible_binding_map(
    scopes: dict[int, GenScope], bindings: dict[int, GenBinding], scope_id: int
) -> dict[str, int]:
    result: dict[str, int] = {}
    for sid in scope_chain(scopes, scope_id):
        sc = scopes[sid]
        for name, ids in sc.bindings.items():
            if name not in result and ids:
                result[name] = ids[-1]
    return result


def resolve_binding_id(
    scopes: dict[int, GenScope], bindings: dict[int, GenBinding], scope_id: int, name: str
) -> int | None:
    for sid in scope_chain(scopes, scope_id):
        sc = scopes[sid]
        ids = sc.bindings.get(name)
        if ids:
            return ids[-1]
    return None


def visible_bindings(
    scopes: dict[int, GenScope],
    bindings: dict[int, GenBinding],
    scope_id: int,
    kinds: set[BindingKind] | None = None,
) -> list[GenBinding]:
    out: list[GenBinding] = []
    for name, bid in visible_binding_map(scopes, bindings, scope_id).items():
        b = bindings[bid]
        if kinds is None or b.kind in kinds:
            out.append(b)
    return sorted(out, key=lambda b: (b.name, b.binding_id))


def lookup_binding_by_name(
    scopes: dict[int, GenScope], bindings: dict[int, GenBinding], scope_id: int, name: str
) -> GenBinding | None:
    bid = resolve_binding_id(scopes, bindings, scope_id, name)
    return bindings.get(bid) if bid is not None else None


def validate_binding_identity(case: Any) -> list[str]:
    """Resolve every identifier independently and compare with recorded identity."""
    errors: list[str] = []
    witness = case.negative_witness
    for nid, node in sorted(case.nodes.items()):
        if node.kind is not NodeKind.IDENT:
            continue
        if node.attributes.get("builtin"):
            if node.referenced_binding is not None:
                errors.append(f"IDENT_BUILTIN_HAS_BINDING:{nid}")
            continue
        name = str(node.attributes.get("name", ""))
        actual = resolve_binding_id(case.scopes, case.bindings, node.scope_id, name)
        expected = node.referenced_binding
        intentional_undefined = (
            witness is not None
            and witness.kind == "UNDEFINED_REFERENCE"
            and witness.target_node == nid
            and actual is None
            and expected is None
            and case.intent.value == "STATIC_NEGATIVE"
        )
        if actual is None and expected is None and not intentional_undefined:
            errors.append(f"UNDEFINED_REFERENCE:{nid}:{name}")
        elif actual != expected:
            if not intentional_undefined:
                errors.append(
                    f"BINDING_IDENTITY_MISMATCH:{nid}:{name}:actual={actual}:expected={expected}"
                )
    for bid, b in sorted(case.bindings.items()):
        if b.declaration_node not in case.nodes:
            errors.append(f"BINDING_DECLARATION_MISSING:{bid}")
        if b.owner_scope not in case.scopes:
            errors.append(f"BINDING_SCOPE_MISSING:{bid}")
    return errors


def binding_usage(case: Any) -> dict[int, dict[str, Any]]:
    """Static usage summary keyed by binding id; never counts label text."""
    usage: dict[int, dict[str, Any]] = {}
    for bid, b in case.bindings.items():
        sc = case.scopes.get(b.owner_scope)
        outer = None
        if sc is not None and sc.parent_scope is not None:
            outer = resolve_binding_id(case.scopes, case.bindings, sc.parent_scope, b.name)
        usage[bid] = {
            "name": b.name,
            "kind": b.kind.value,
            "owner_scope": b.owner_scope,
            "declaration_node": b.declaration_node,
            "file_id": b.file_id,
            "private": b.private,
            "shadowed_binding": outer,
            "static_references": [],
            "reference_contexts": [],
        }
    for nid, node in sorted(case.nodes.items()):
        if node.kind is NodeKind.IDENT and node.referenced_binding is not None:
            entry = usage.get(node.referenced_binding)
            if entry is not None:
                entry["static_references"].append(nid)
                ctx = str(node.attributes.get("context", "expression"))
                if ctx not in entry["reference_contexts"]:
                    entry["reference_contexts"].append(ctx)
    return usage
