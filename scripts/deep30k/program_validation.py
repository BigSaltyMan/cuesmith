"""Independent published-program validation for Deep30K Round 3.

These checks never read generator mechanism/group labels. They operate on the
final IR reachable from published file roots, the renderer's actual emission
witness, rebuilt lexical bindings and explicit negative witnesses.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from .bindings import visible_binding_map, scope_chain
from .semantic_ir import BindingKind, NodeKind, SemanticCase

CLAUSE_KINDS = {NodeKind.FOR_CLAUSE, NodeKind.IF_CLAUSE, NodeKind.LET_CLAUSE}
DECLARATION_KINDS = {
    NodeKind.PACKAGE,
    NodeKind.IMPORT,
    NodeKind.FIELD,
    NodeKind.DEFINITION,
    NodeKind.HIDDEN_FIELD,
    NodeKind.LET_DECL,
    NodeKind.LET_CLAUSE,
    NodeKind.FIELD_ALIAS,
    NodeKind.EXPR_ALIAS,
    NodeKind.PATTERN_FIELD,
    NodeKind.FOR_CLAUSE,
    NodeKind.CONDITIONAL,
    NodeKind.EMBED,
}


@dataclass
class RenderReachability:
    reachable: set[int] = field(default_factory=set)
    declarations: set[int] = field(default_factory=set)
    references: set[int] = field(default_factory=set)
    declaration_owners: dict[int, str] = field(default_factory=dict)
    node_owners: dict[int, str] = field(default_factory=dict)


def rendered_children(case: SemanticCase, node_id: int) -> list[int]:
    n = case.nodes[node_id]
    k = n.kind
    a = n.attributes
    if k in (NodeKind.IDENT, NodeKind.LITERAL, NodeKind.PACKAGE, NodeKind.IMPORT):
        return []
    if k is NodeKind.COMPREHENSION:
        out = []
        body = None
        for c in n.children:
            cn = case.nodes.get(c)
            if cn is not None and cn.kind in CLAUSE_KINDS:
                out.append(c)
            else:
                body = c
                break
        if body is not None:
            out.append(body)
        return out
    if k is NodeKind.CONDITIONAL:
        return list(n.children)
    if k is NodeKind.EMBED:
        return list(n.children[:1])
    out = list(n.children)
    de = a.get("dynamic_expr")
    if de is not None and int(de) in case.nodes:
        out.append(int(de))
    return out


def collect_render_reachability(case: SemanticCase) -> RenderReachability:
    out = RenderReachability()
    order: list[tuple[int, str]] = []
    for f in case.files:
        order.append((f.root_node, f.name))
    seen: set[int] = set()
    pos = 0
    while pos < len(order):
        nid, owner = order[pos]
        pos += 1
        if nid in seen or nid not in case.nodes:
            continue
        seen.add(nid)
        out.reachable.add(nid)
        out.node_owners[nid] = owner
        n = case.nodes[nid]
        if n.kind in DECLARATION_KINDS:
            out.declarations.add(nid)
            out.declaration_owners[nid] = owner
        if n.kind is NodeKind.IDENT:
            out.references.add(nid)
        for c in rendered_children(case, nid):
            order.append((c, owner))
    return out


@dataclass(frozen=True)
class RenderedProgram:
    files: dict[str, str]
    emitted_nodes: frozenset[int]
    emitted_declarations: frozenset[int]
    emitted_references: frozenset[int]
    node_spans: dict[int, list[tuple[int, int]]] = field(default_factory=dict)


def validate_declaration_ownership(case: SemanticCase) -> list[str]:
    errors: list[str] = []
    reach = collect_render_reachability(case)
    owners = {}
    for parent in reach.reachable:
        container = case.nodes[parent]
        for child in rendered_children(case, parent):
            if child not in reach.declarations:
                continue
            if child in owners:
                errors.append(f"DUPLICATE_DECLARATION:{child}")
            owners[child] = parent
            if container.kind == NodeKind.STRUCT and container.scope_id != case.nodes[child].scope_id:
                errors.append(f"WRONG_DECLARATION_SCOPE:{child}")
    for nid, node in case.nodes.items():
        if node.kind in DECLARATION_KINDS and nid not in owners:
            errors.append(f"UNPUBLISHED_DECLARATION:{nid}")
    declared_binding_nodes: dict[int, list[Any]] = {}
    for bid, b in sorted(case.bindings.items()):
        if b.declaration_node not in case.nodes:
            errors.append(f"BINDING_DECLARATION_MISSING:{bid}")
            continue
        if reach.node_owners.get(b.declaration_node) != b.file_id:
            errors.append(f"WRONG_DECLARATION_FILE:{b.declaration_node}")
        declared_binding_nodes.setdefault(b.declaration_node, []).append(b)
        if b.declaration_node not in reach.reachable:
            errors.append(f"UNPUBLISHED_DECLARATION:{b.declaration_node}:{b.name}")
    # Every published declaration node should own a unique binding where it is
    # grammatically a source declaration (package/conditional/embed are not).
    for nid in sorted(reach.declarations):
        n = case.nodes[nid]
        if n.kind in (
            NodeKind.FIELD,
            NodeKind.DEFINITION,
            NodeKind.HIDDEN_FIELD,
            NodeKind.LET_DECL,
            NodeKind.LET_CLAUSE,
            NodeKind.FIELD_ALIAS,
            NodeKind.PATTERN_FIELD,
            NodeKind.FOR_CLAUSE,
        ):
            if nid not in declared_binding_nodes:
                nm = str(n.attributes.get("name", ""))
                if n.kind is NodeKind.PATTERN_FIELD:
                    if not n.attributes.get("alias_name"):
                        errors.append(f"DECLARATION_WITHOUT_BINDING:{nid}:{nm}")
                    continue
                if nm:
                    # Duplicate field declarations in one struct legitimately
                    # reuse an existing field identity (declare_binding=False).
                    visible = visible_binding_map(case.scopes, case.bindings, n.scope_id)
                    if nm not in visible:
                        errors.append(f"DECLARATION_WITHOUT_BINDING:{nid}:{nm}")
    return errors


def validate_rendered_program(case: SemanticCase, rendered: RenderedProgram) -> list[str]:
    errors: list[str] = []
    expected = collect_render_reachability(case)
    if set(rendered.emitted_nodes) != expected.reachable:
        missing = sorted(expected.reachable - set(rendered.emitted_nodes))[:10]
        extra = sorted(set(rendered.emitted_nodes) - expected.reachable)[:10]
        errors.append(f"RENDER_REACHABILITY_MISMATCH:missing={missing}:extra={extra}")
    if set(rendered.emitted_declarations) != expected.declarations:
        missing = sorted(expected.declarations - set(rendered.emitted_declarations))[:10]
        extra = sorted(set(rendered.emitted_declarations) - expected.declarations)[:10]
        errors.append(f"RENDER_DECLARATION_MISMATCH:missing={missing}:extra={extra}")
    if set(rendered.emitted_references) != expected.references:
        missing = sorted(expected.references - set(rendered.emitted_references))[:10]
        extra = sorted(set(rendered.emitted_references) - expected.references)[:10]
        errors.append(f"RENDER_REFERENCE_MISMATCH:missing={missing}:extra={extra}")
    for f in case.files:
        if f.root_node not in rendered.emitted_nodes:
            errors.append(f"RENDER_MISSING_FILE_ROOT:{f.name}")
    return errors


@dataclass(frozen=True)
class LexicalBinding:
    name: str
    declaration_node: int
    kind: str
    scope_id: int


@dataclass
class PublishedLexicalEnvironment:
    refs: dict[int, tuple[LexicalBinding, ...]] = field(default_factory=dict)
    unresolved: dict[int, str] = field(default_factory=dict)
    lexical_shadowed_builtins: set[int] = field(default_factory=set)


PUBLISHED_FIELD_DECL_KINDS = (
    NodeKind.FIELD,
    NodeKind.DEFINITION,
    NodeKind.HIDDEN_FIELD,
    NodeKind.FIELD_ALIAS,
    NodeKind.PATTERN_FIELD,
)


def rebuild_published_lexical_environment(
    case: SemanticCase, reachable: set[int] | None = None
) -> PublishedLexicalEnvironment:
    """Rebuild lexical scopes solely from the rendered declaration tree.

    This deliberately ignores generator-assigned scope ids and bindings. It
    mirrors the published syntax: file/struct scopes predeclare all sibling
    declarations (CUE structs are unordered), while comprehension clauses bind
    sequentially (for/let binders become visible to later clauses and body).
    """
    if reachable is None:
        reachable = collect_render_reachability(case).reachable
    env = PublishedLexicalEnvironment()
    scopes: list[dict[str, list[LexicalBinding]]] = []
    parents: list[int | None] = []

    def new_scope(parent: int | None) -> int:
        sid = len(scopes)
        scopes.append({})
        parents.append(parent)
        return sid

    def add_binding(scope: int, name: str, node_id: int, kind: str) -> None:
        if not name:
            return
        scopes[scope].setdefault(name, []).append(LexicalBinding(name, node_id, kind, scope))

    def lookup(scope: int, name: str) -> tuple[LexicalBinding, ...]:
        cur: int | None = scope
        seen: set[int] = set()
        while cur is not None and cur not in seen:
            seen.add(cur)
            candidates = scopes[cur].get(name)
            if candidates:
                if all(c.kind in ("FIELD", "DEFINITION", "HIDDEN_FIELD", "FIELD_ALIAS", "PATTERN_FIELD") for c in candidates):
                    # Repeated declarations of one field share one field identity;
                    # any published declaration of that name in this scope
                    # denotes the same field.
                    return tuple(candidates)
                return (candidates[-1],)
            cur = parents[cur]
        return ()

    def name_of(n: Any) -> str:
        a = n.attributes
        for key in ("name", "alias_name"):
            v = a.get(key)
            if isinstance(v, str) and v:
                return v
        return ""

    def predeclare_value_aliases(value_id: int | None, scope: int) -> None:
        if value_id is None:
            return
        n = case.nodes.get(value_id)
        if n is None:
            return
        if n.kind is NodeKind.EXPR_ALIAS:
            nm = str(n.attributes.get("alias_name", ""))
            if nm:
                add_binding(scope, nm, value_id, "FIELD_ALIAS")
        elif n.kind in (NodeKind.CONJUNCTION, NodeKind.DISJUNCTION, NodeKind.DEFAULT_ARM):
            for c in n.children:
                predeclare_value_aliases(c, scope)

    def predeclare(decl_ids: list[int], scope: int) -> None:
        for nid in decl_ids:
            n = case.nodes.get(nid)
            if n is None:
                continue
            k = n.kind
            a = n.attributes
            if k in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD):
                if a.get("dynamic_expr") is None:
                    nm = str(a.get("name", ""))
                    if nm:
                        add_binding(scope, nm, nid, k.value)
                    alias = a.get("alias_name")
                    if isinstance(alias, str) and alias:
                        add_binding(scope, alias, nid, "FIELD_ALIAS")
                if n.children:
                    predeclare_value_aliases(n.children[0], scope)
            elif k is NodeKind.FIELD_ALIAS:
                nm = str(a.get("alias_name") or a.get("name") or "")
                if nm:
                    add_binding(scope, nm, nid, "FIELD_ALIAS")
            elif k is NodeKind.PATTERN_FIELD:
                alias = str(a.get("alias_name") or "")
                if alias:
                    add_binding(scope, alias, nid, "PATTERN_FIELD")
            elif k is NodeKind.LET_DECL:
                nm = str(a.get("name", ""))
                if nm:
                    add_binding(scope, nm, nid, "LET_DECL")
                if n.children:
                    predeclare_value_aliases(n.children[0], scope)
            elif k is NodeKind.EXPR_ALIAS:
                nm = str(a.get("alias_name", ""))
                if nm:
                    add_binding(scope, nm, nid, "FIELD_ALIAS")
            elif k is NodeKind.IMPORT:
                alias = a.get("alias")
                path = str(a.get("path", ""))
                nm = str(alias) if alias else path.rsplit("/", 1)[-1]
                if nm:
                    add_binding(scope, nm, nid, "IMPORT")
            elif k is NodeKind.CONDITIONAL:
                predeclare([c for c in rendered_children(case, nid)[1:]], scope)

    visiting: set[int] = set()

    def visit_expr(nid: int, scope: int) -> None:
        if nid not in case.nodes or nid not in reachable or nid in visiting:
            return
        visiting.add(nid)
        n = case.nodes[nid]
        k = n.kind
        a = n.attributes
        if k is NodeKind.IDENT:
            name = str(a.get("name", ""))
            if a.get("builtin"):
                if lookup(scope, name):
                    env.lexical_shadowed_builtins.add(nid)
            else:
                resolved = lookup(scope, name)
                if resolved:
                    env.refs[nid] = resolved
                else:
                    env.unresolved[nid] = name
            visiting.discard(nid)
            return
        if k is NodeKind.STRUCT:
            child_scope = new_scope(scope)
            kids = rendered_children(case, nid)
            predeclare(kids, child_scope)
            for c in kids:
                visit_decl(c, child_scope)
            visiting.discard(nid)
            return
        if k is NodeKind.COMPREHENSION:
            comp_scope = new_scope(scope)
            for c in rendered_children(case, nid):
                cn = case.nodes.get(c)
                if cn is None:
                    continue
                if cn.kind is NodeKind.FOR_CLAUSE:
                    for sub in rendered_children(case, c):
                        visit_expr(sub, comp_scope)
                    names = list(cn.attributes.get("names", []))
                    for j, raw in enumerate(names):
                        nm = str(raw)
                        kind = "ITERATION_KEY" if len(names) == 2 and j == 0 else "ITERATION_VALUE"
                        add_binding(comp_scope, nm, c, kind)
                elif cn.kind is NodeKind.IF_CLAUSE:
                    for sub in rendered_children(case, c):
                        visit_expr(sub, comp_scope)
                elif cn.kind is NodeKind.LET_CLAUSE:
                    for sub in rendered_children(case, c):
                        visit_expr(sub, comp_scope)
                    nm = str(cn.attributes.get("name", ""))
                    if nm:
                        add_binding(comp_scope, nm, c, "LET_CLAUSE")
                else:
                    visit_expr(c, comp_scope)
            visiting.discard(nid)
            return
        if k in (
            NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD,
            NodeKind.LET_DECL, NodeKind.FIELD_ALIAS, NodeKind.PATTERN_FIELD,
            NodeKind.EXPR_ALIAS, NodeKind.CONDITIONAL, NodeKind.EMBED,
        ):
            visiting.discard(nid)
            visit_decl(nid, scope)
            return
        for c in rendered_children(case, nid):
            visit_expr(c, scope)
        visiting.discard(nid)

    def visit_decl(nid: int, scope: int) -> None:
        if nid not in case.nodes or nid not in reachable or nid in visiting:
            return
        visiting.add(nid)
        n = case.nodes[nid]
        k = n.kind
        a = n.attributes
        if k is NodeKind.PACKAGE:
            visiting.discard(nid)
            return
        if k is NodeKind.IMPORT:
            for c in rendered_children(case, nid):
                visit_expr(c, scope)
            visiting.discard(nid)
            return
        if k is NodeKind.CONDITIONAL:
            kids = rendered_children(case, nid)
            if kids:
                visit_expr(kids[0], scope)
                decls = kids[1:]
                predeclare(decls, scope)
                for c in decls:
                    visit_decl(c, scope)
            visiting.discard(nid)
            return
        if k is NodeKind.EMBED:
            for c in rendered_children(case, nid):
                visit_expr(c, scope)
            visiting.discard(nid)
            return
        if k in (
            NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD,
            NodeKind.LET_DECL, NodeKind.FIELD_ALIAS, NodeKind.PATTERN_FIELD,
            NodeKind.EXPR_ALIAS,
        ):
            for c in rendered_children(case, nid):
                visit_expr(c, scope)
            visiting.discard(nid)
            return
        visiting.discard(nid)
        visit_expr(nid, scope)

    package_scope = new_scope(None)
    file_scopes: list[tuple[Any, int]] = []
    top_decls: list[int] = []
    for f in case.files:
        if f.root_node not in case.nodes:
            continue
        file_scope = new_scope(package_scope)
        file_scopes.append((f, file_scope))
        if f.root_node not in reachable:
            continue
        for c in rendered_children(case, f.root_node):
            cn = case.nodes.get(c)
            if cn is not None and cn.kind in (NodeKind.IMPORT, NodeKind.LET_DECL):
                predeclare([c], file_scope)
            else:
                top_decls.append(c)
    # CUE package-level declarations are visible across all files of the package.
    predeclare(top_decls, package_scope)
    for f, file_scope in file_scopes:
        if f.root_node not in reachable:
            continue
        for c in rendered_children(case, f.root_node):
            visit_decl(c, file_scope)
    return env


def validate_published_lexical_identity(case: SemanticCase, reachable: set[int] | None = None) -> list[str]:
    """Resolve identifiers using only declarations published in final source."""
    errors: list[str] = []
    if reachable is None:
        reachable = collect_render_reachability(case).reachable
    env = rebuild_published_lexical_environment(case, reachable)
    witness = case.negative_witness
    for nid in sorted(reachable):
        node = case.nodes[nid]
        if node.kind is not NodeKind.IDENT:
            continue
        if nid in env.lexical_shadowed_builtins:
            errors.append(f"BUILTIN_SHADOWED_BY_PUBLISHED_BINDING:{nid}")
        if node.attributes.get("builtin"):
            if node.referenced_binding is not None:
                errors.append(f"IDENT_BUILTIN_HAS_BINDING:{nid}")
            continue
        name = str(node.attributes.get("name", ""))
        resolved = env.refs.get(nid, ())
        expected = node.referenced_binding
        if not resolved:
            intentional_undefined = (
                witness is not None
                and witness.kind == "UNDEFINED_REFERENCE"
                and witness.target_node == nid
                and expected is None
                and case.intent.value == "STATIC_NEGATIVE"
            )
            if not intentional_undefined:
                errors.append(f"UNRESOLVED_RENDERED_REFERENCE:{nid}:{name}")
            continue
        if expected is None:
            errors.append(f"RENDERED_REFERENCE_WITHOUT_BINDING:{nid}:{name}")
            continue
        b = case.bindings.get(expected)
        if b is None:
            errors.append(f"IDENT_BINDING_MISSING:{nid}:{name}:{expected}")
            continue
        if b.name != name:
            errors.append(f"IDENT_BINDING_NAME_MISMATCH:{nid}:{name}:binding={b.name}")
            continue
        candidates = {r.declaration_node for r in resolved}
        if b.declaration_node not in candidates:
            errors.append(
                f"PUBLISHED_BINDING_IDENTITY_MISMATCH:{nid}:{name}:actual={sorted(candidates)}:expected={b.declaration_node}"
            )
        elif b.declaration_node not in reachable:
            errors.append(f"IDENT_BINDING_DECLARATION_UNPUBLISHED:{nid}:{name}")
    return errors
