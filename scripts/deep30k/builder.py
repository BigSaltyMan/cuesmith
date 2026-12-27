"""Graph-first case builder for Deep30K Round 2.

Families select a recipe, then build a typed semantic IR (nodes + lexical
bindings + explicit observations). CUE text is rendered only after validation.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Any

from .bindings import GenBinding, GenScope, visible_binding_map
from .render import render_case
from .semantic_ir import (
    BindingKind,
    GenerationIntent,
    NegativeWitness,
    NodeKind,
    ObservationKind,
    ObservationRoot,
    RelationSpec,
    SemanticCase,
    SemanticNode,
)

PREDECLARED = {"int", "string", "bool", "float", "bytes", "number", "null"}


class GenerationError(RuntimeError):
    pass


class DeclarationState(str, Enum):
    RESERVED = "RESERVED"
    BOUND = "BOUND"
    DEFINED = "DEFINED"
    PUBLISHED = "PUBLISHED"


@dataclass
class DeclarationHandle:
    node_id: int
    owner_scope_id: int
    owner_container_id: int
    file_id: str
    declaration_kind: NodeKind
    state: DeclarationState
    binding_id: int | None = None
    name: str = ""


class CaseBuilder:
    def __init__(self, group: str, family: str, *, recipe: dict[str, Any], target_tier: str):
        self.group = group
        self.family = family
        self.recipe = recipe
        self.target_tier = target_tier
        self.nodes: dict[int, SemanticNode] = {}
        self.scopes: dict[int, GenScope] = {}
        self.bindings: dict[int, GenBinding] = {}
        self.files: list[Any] = []
        self.observation_roots: list[ObservationRoot] = []
        self.intended_mechanisms: list[str] = []
        self.intent: GenerationIntent = GenerationIntent.SEMANTIC_POSITIVE
        self.negative_witness: NegativeWitness | None = None
        self.relation: RelationSpec | None = None
        self._next_node = 1
        self._next_scope = 1
        self._next_binding = 1
        self.package_name: str | None = None
        self.package_scope = self.new_scope(None, "__package__")
        self.file_scopes: dict[str, int] = {}
        self.file_roots: dict[str, int] = {}
        self.pending_declarations: dict[int, DeclarationHandle] = {}

    def reserve_declaration(
        self,
        *,
        owner_scope: int,
        owner_container_id: int,
        file_id: str,
        name: str,
        kind: NodeKind,
        lexical_binding: bool = True,
        binding_scope_id: int | None = None,
        binding_kind: BindingKind | None = None,
        private: bool = False,
        value_type: str = "any",
    ) -> DeclarationHandle:
        nid = self.reserve()
        handle = DeclarationHandle(
            node_id=nid,
            owner_scope_id=owner_scope,
            owner_container_id=owner_container_id,
            file_id=file_id,
            declaration_kind=kind,
            state=DeclarationState.RESERVED,
            name=name,
        )
        if lexical_binding and name:
            if binding_kind is None:
                binding_kind = (
                    BindingKind.DEFINITION
                    if kind is NodeKind.DEFINITION
                    else (
                        BindingKind.HIDDEN_FIELD
                        if kind is NodeKind.HIDDEN_FIELD
                        else (
                            BindingKind.DECL_LET
                            if kind is NodeKind.LET_DECL
                            else BindingKind.FIELD
                        )
                    )
                )
            handle.binding_id = self.declare_binding(
                binding_scope_id if binding_scope_id is not None else owner_scope,
                name,
                binding_kind,
                nid,
                file_id,
                private=private,
                value_type=value_type,
            )
            handle.state = DeclarationState.BOUND
        self.pending_declarations[nid] = handle
        return handle

    def define_declaration(
        self,
        handle: DeclarationHandle,
        value: int,
        *,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
        **attrs: Any,
    ) -> int:
        if handle.state not in (DeclarationState.RESERVED, DeclarationState.BOUND):
            raise GenerationError(
                f"declaration in invalid state for define: {handle.node_id}:{handle.state.value}"
            )
        if handle.node_id in self.nodes:
            raise GenerationError(f"declaration already defined: {handle.node_id}")
        base_attrs: dict[str, Any] = {
            "name": handle.name,
            "definition": handle.declaration_kind is NodeKind.DEFINITION,
            "hidden": handle.declaration_kind is NodeKind.HIDDEN_FIELD,
            "optional": False,
            "required": False,
            "alias_name": None,
            "dynamic_expr": None,
            "mechanisms": tuple(mechanisms),
            "semantic_groups": tuple(groups),
            **attrs,
        }
        self.put(
            handle.node_id,
            handle.declaration_kind,
            handle.owner_scope_id,
            (value,),
            **base_attrs,
        )
        handle.state = DeclarationState.DEFINED
        self.publish_declaration(handle)
        return handle.node_id

    def publish_declaration(self, handle: DeclarationHandle, container_id: int | None = None) -> None:
        if handle.state is not DeclarationState.DEFINED:
            raise GenerationError(
                f"declaration must be DEFINED before publish: {handle.node_id}:{handle.state.value}"
            )
        owner_id = handle.owner_container_id if container_id is None else container_id
        owner = self.nodes.get(owner_id)
        if owner is None:
            raise GenerationError(f"declaration owner container missing: {owner_id}")
        if owner_id != handle.owner_container_id:
            raise GenerationError(
                f"declaration published to wrong container: {handle.node_id}:{owner_id}!={handle.owner_container_id}"
            )
        if handle.node_id in owner.children:
            raise GenerationError(f"declaration published twice: {handle.node_id}")
        self.add_child(owner_id, handle.node_id)
        handle.state = DeclarationState.PUBLISHED

    # ---------------- low level ----------------
    def new_scope(self, parent: int | None, file_id: str) -> int:
        sid = self._next_scope
        self._next_scope += 1
        self.scopes[sid] = GenScope(sid, parent, file_id)
        return sid

    def reserve(self) -> int:
        nid = self._next_node
        self._next_node += 1
        return nid

    def put(
        self,
        nid: int,
        kind: NodeKind,
        scope_id: int,
        children: tuple[int, ...] = (),
        declared_binding: int | None = None,
        referenced_binding: int | None = None,
        **attrs: Any,
    ) -> int:
        if nid in self.nodes:
            raise GenerationError(f"node id already used: {nid}")
        self.nodes[nid] = SemanticNode(
            node_id=nid,
            kind=kind,
            scope_id=scope_id,
            children=tuple(children),
            declared_binding=declared_binding,
            referenced_binding=referenced_binding,
            attributes=dict(attrs),
        )
        return nid

    def add(
        self,
        kind: NodeKind,
        scope_id: int,
        children: tuple[int, ...] = (),
        declared_binding: int | None = None,
        referenced_binding: int | None = None,
        **attrs: Any,
    ) -> int:
        return self.put(self.reserve(), kind, scope_id, children, declared_binding, referenced_binding, **attrs)

    def add_child(self, parent_id: int, child_id: int) -> None:
        n = self.nodes[parent_id]
        self.nodes[parent_id] = SemanticNode(
            node_id=n.node_id,
            kind=n.kind,
            scope_id=n.scope_id,
            children=n.children + (child_id,),
            declared_binding=n.declared_binding,
            referenced_binding=n.referenced_binding,
            attributes=n.attributes,
        )

    def tag(self, node_id: int, mechanism: str | None = None, group: str | None = None) -> None:
        n = self.nodes[node_id]
        if mechanism:
            mechs = list(n.attributes.get("mechanisms") or [])
            if mechanism not in mechs:
                mechs.append(mechanism)
            n.attributes["mechanisms"] = tuple(mechs)
        if group:
            groups = list(n.attributes.get("semantic_groups") or [])
            if group not in groups:
                groups.append(group)
            n.attributes["semantic_groups"] = tuple(groups)

    def declare_binding(
        self,
        scope_id: int,
        name: str,
        kind: BindingKind,
        declaration_node: int,
        file_id: str,
        *,
        value_type: str = "any",
        private: bool = False,
        allow_shadow: bool = True,
    ) -> int:
        sc = self.scopes[scope_id]
        if name in sc.bindings and not allow_shadow:
            raise GenerationError(f"duplicate binding in same scope: {name}")
        bid = self._next_binding
        self._next_binding += 1
        b = GenBinding(bid, name, kind, scope_id, file_id, declaration_node, value_type, private)
        self.bindings[bid] = b
        sc.add(bid, name)
        return bid

    # ---------------- files ----------------
    def add_file(
        self,
        name: str,
        *,
        package: str | None = None,
        is_module_metadata: bool = False,
    ):
        if name in self.file_roots:
            raise GenerationError(f"duplicate file: {name}")
        fscope = self.new_scope(self.package_scope, name)
        root = self.add(NodeKind.FILE, fscope, name=name)
        if package is not None:
            pnode = self.add(NodeKind.PACKAGE, fscope, name=package)
            self.add_child(root, pnode)
            self.package_name = package
        self.file_scopes[name] = fscope
        self.file_roots[name] = root
        self.files.append((name, root, package, is_module_metadata))
        return name, fscope, root

    def add_import(
        self,
        file_name: str,
        path: str,
        *,
        alias: str | None = None,
        binding_name: str | None = None,
    ) -> int:
        fscope = self.file_scopes[file_name]
        root = self.file_roots[file_name]
        nid = self.add(NodeKind.IMPORT, fscope, path=path, alias=alias)
        self.add_child(root, nid)
        name = binding_name or alias or path.rsplit("/", 1)[-1]
        self.declare_binding(fscope, name, BindingKind.IMPORT, nid, file_name, value_type="package")
        return nid

    # ---------------- expressions ----------------
    def lit(self, scope_id: int, value: Any, literal_kind: str | None = None) -> int:
        if literal_kind is None:
            if isinstance(value, bool):
                literal_kind = "bool"
            elif isinstance(value, int):
                literal_kind = "int"
            elif value is None:
                literal_kind = "null"
            else:
                literal_kind = "string"
        return self.add(NodeKind.LITERAL, scope_id, literal_kind=literal_kind, value=value)

    def ident(
        self,
        scope_id: int,
        name: str,
        *,
        binding_id: int | None = None,
        context: str = "expression",
        allow_undefined: bool = False,
    ) -> int:
        if binding_id is None:
            vm = visible_binding_map(self.scopes, self.bindings, scope_id)
            binding_id = vm.get(name)
        if binding_id is None:
            if name in PREDECLARED:
                return self.add(NodeKind.IDENT, scope_id, name=name, builtin=True, context=context)
            if allow_undefined:
                return self.add(
                    NodeKind.IDENT,
                    scope_id,
                    name=name,
                    context=context,
                    undefined_intentional=True,
                )
            raise GenerationError(f"undefined identifier '{name}' in scope {scope_id}")
        return self.add(
            NodeKind.IDENT,
            scope_id,
            name=name,
            referenced_binding=binding_id,
            context=context,
        )

    def builtin_type(self, scope_id: int, name: str) -> int:
        # A local lexical binding may shadow a predeclared type.
        vm = visible_binding_map(self.scopes, self.bindings, scope_id)
        if name in vm:
            return self.add(
                NodeKind.IDENT,
                scope_id,
                name=name,
                referenced_binding=vm[name],
                context="type",
            )
        if name not in PREDECLARED:
            raise GenerationError(f"not a predeclared type: {name}")
        return self.add(NodeKind.IDENT, scope_id, name=name, builtin=True, context="type")

    def binary(self, scope_id: int, op: str, lhs: int, rhs: int) -> int:
        return self.add(NodeKind.BINARY, scope_id, (lhs, rhs), op=op)

    def unary(self, scope_id: int, op: str, child: int, *, prefix_bound: bool = False) -> int:
        return self.add(NodeKind.UNARY, scope_id, (child,), op=op, prefix_bound=prefix_bound)

    def call(self, scope_id: int, fn: str, args: list[int]) -> int:
        return self.add(NodeKind.CALL, scope_id, tuple(args), fn=fn)

    def selector(self, scope_id: int, base: int, field: str) -> int:
        return self.add(NodeKind.SELECTOR, scope_id, (base,), field=field)

    def index(self, scope_id: int, base: int, idx: int) -> int:
        return self.add(NodeKind.INDEX, scope_id, (base, idx))

    def slice(self, scope_id: int, base: int, low: int, high: int) -> int:
        return self.add(NodeKind.SLICE, scope_id, (base, low, high))

    def conjunction(self, scope_id: int, parts: list[int]) -> int:
        return self.add(NodeKind.CONJUNCTION, scope_id, tuple(parts))

    def disjunction(self, scope_id: int, arms: list[int]) -> int:
        return self.add(NodeKind.DISJUNCTION, scope_id, tuple(arms))

    def default_arm(self, scope_id: int, expr: int) -> int:
        return self.add(NodeKind.DEFAULT_ARM, scope_id, (expr,))

    def list_expr(
        self,
        scope_id: int,
        elems: list[int],
        *,
        tail: int | None = None,
        open_tail_type: int | None = None,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
    ) -> int:
        children = list(elems)
        if tail is not None:
            children.append(tail)
        elif open_tail_type is not None:
            children.append(self.add(NodeKind.LIST_TAIL, scope_id, (open_tail_type,)))
        return self.add(
            NodeKind.LIST,
            scope_id,
            tuple(children),
            mechanisms=tuple(mechanisms),
            semantic_groups=tuple(groups),
        )

    def list_tail(self, scope_id: int, child: int | None = None, *, open_struct: bool = False) -> int:
        if child is None:
            return self.add(NodeKind.LIST_TAIL, scope_id, open_struct=open_struct)
        return self.add(NodeKind.LIST_TAIL, scope_id, (child,))

    def string_interp(self, scope_id: int, text_parts: list[str], exprs: list[int], *, bytes_mode: bool = False) -> int:
        if len(text_parts) != len(exprs) + 1:
            raise GenerationError("interpolation text_parts length mismatch")
        kind = NodeKind.BYTES_INTERPOLATION if bytes_mode else NodeKind.STRING_INTERPOLATION
        return self.add(kind, scope_id, tuple(exprs), text_parts=tuple(text_parts))

    def expr_alias(self, scope_id: int, alias_name: str, child: int, *, file_id: str) -> int:
        nid = self.add(NodeKind.EXPR_ALIAS, scope_id, (child,), alias_name=alias_name)
        self.declare_binding(scope_id, alias_name, BindingKind.FIELD_ALIAS, nid, file_id)
        return nid

    def embed(self, scope_id: int, child: int | None = None) -> int:
        if child is None:
            return self.add(NodeKind.EMBED, scope_id)
        return self.add(NodeKind.EMBED, scope_id, (child,))

    def conditional(self, scope_id: int, cond: int, decls: list[int]) -> int:
        return self.add(NodeKind.CONDITIONAL, scope_id, tuple([cond] + decls))

    # ---------------- declarations ----------------
    def _maybe_attach_top_level(self, nid: int, scope_id: int, file_id: str) -> None:
        if self.file_scopes.get(file_id) == scope_id and file_id in self.file_roots:
            root = self.file_roots[file_id]
            if nid not in self.nodes[root].children:
                self.add_child(root, nid)

    def struct(self, scope_id: int, decls: list[int], **attrs: Any) -> int:
        return self.add(NodeKind.STRUCT, scope_id, tuple(decls), **attrs)

    def finish_field(
        self,
        nid: int,
        scope_id: int,
        name: str,
        value: int,
        *,
        definition: bool = False,
        hidden: bool = False,
        optional: bool = False,
        required: bool = False,
        alias_name: str | None = None,
        dynamic_expr: int | None = None,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
        **extra: Any,
    ) -> int:
        attrs: dict[str, Any] = {
            "name": name,
            "definition": definition,
            "hidden": hidden,
            "optional": optional,
            "required": required,
            "alias_name": alias_name,
            "dynamic_expr": dynamic_expr,
            "mechanisms": tuple(mechanisms),
            "semantic_groups": tuple(groups),
            **extra,
        }
        kind = NodeKind.DEFINITION if definition else (NodeKind.HIDDEN_FIELD if hidden else NodeKind.FIELD)
        self.put(nid, kind, scope_id, (value,), **attrs)
        sc = self.scopes.get(scope_id)
        if sc is not None:
            self._maybe_attach_top_level(nid, scope_id, sc.file_id)
        return nid

    def add_field(
        self,
        scope_id: int,
        file_id: str,
        name: str,
        value: int,
        *,
        definition: bool = False,
        hidden: bool = False,
        optional: bool = False,
        required: bool = False,
        alias_name: str | None = None,
        dynamic_expr: int | None = None,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
        declare_binding: bool = True,
        binding_scope_id: int | None = None,
        value_type: str = "any",
        **extra: Any,
    ) -> int:
        nid = self.reserve()
        self.finish_field(
            nid,
            scope_id,
            name,
            value,
            definition=definition,
            hidden=hidden,
            optional=optional,
            required=required,
            alias_name=alias_name,
            dynamic_expr=dynamic_expr,
            mechanisms=mechanisms,
            groups=groups,
            **extra,
        )
        if declare_binding and dynamic_expr is None and name:
            kind = (
                BindingKind.DEFINITION
                if definition
                else (BindingKind.HIDDEN_FIELD if hidden else BindingKind.FIELD)
            )
            bscope = binding_scope_id if binding_scope_id is not None else scope_id
            self.declare_binding(bscope, name, kind, nid, file_id, value_type=value_type)
            if alias_name:
                self.declare_binding(bscope, alias_name, BindingKind.FIELD_ALIAS, nid, file_id)
        self._maybe_attach_top_level(nid, scope_id, file_id)
        return nid

    def add_definition(
        self,
        scope_id: int,
        file_id: str,
        name: str,
        value: int,
        *,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
        binding_scope_id: int | None = None,
        **extra: Any,
    ) -> int:
        full = name if name.startswith("#") else "#" + name
        return self.add_field(
            scope_id,
            file_id,
            full,
            value,
            definition=True,
            mechanisms=mechanisms,
            groups=groups,
            binding_scope_id=binding_scope_id,
            **extra,
        )

    def add_hidden(
        self,
        scope_id: int,
        file_id: str,
        name: str,
        value: int,
        *,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
    ) -> int:
        full = name if name.startswith("_") else "_" + name
        return self.add_field(
            scope_id, file_id, full, value, hidden=True, mechanisms=mechanisms, groups=groups
        )

    def add_let(
        self,
        scope_id: int,
        file_id: str,
        name: str,
        value: int,
        *,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
        private: bool = False,
        kind: BindingKind = BindingKind.DECL_LET,
        declared_binding: bool = True,
    ) -> int:
        nid = self.add(
            NodeKind.LET_DECL,
            scope_id,
            (value,),
            name=name,
            mechanisms=tuple(mechanisms),
            semantic_groups=tuple(groups),
        )
        if declared_binding:
            self.declare_binding(
                scope_id, name, kind, nid, file_id, private=private, value_type="let"
            )
        self._maybe_attach_top_level(nid, scope_id, file_id)
        return nid

    def add_pattern_field(
        self,
        scope_id: int,
        file_id: str,
        alias_name: str,
        value_struct_id: int,
        *,
        pattern_type: str = "string",
        value_scope_id: int | None = None,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
    ) -> int:
        nid = self.reserve()
        self.put(
            nid,
            NodeKind.PATTERN_FIELD,
            scope_id,
            (value_struct_id,),
            alias_name=alias_name,
            pattern_type=pattern_type,
            mechanisms=tuple(mechanisms),
            semantic_groups=tuple(groups),
        )
        target_scope = value_scope_id if value_scope_id is not None else scope_id
        self.declare_binding(target_scope, alias_name, BindingKind.PATTERN_ALIAS, nid, file_id, value_type=pattern_type)
        return nid

    # ---------------- comprehensions ----------------
    def add_for_clause(
        self,
        eval_scope: int,
        source_scope: int,
        source_expr: int,
        names: list[str],
        *,
        file_id: str,
        kinds: list[BindingKind] | None = None,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
    ) -> int:
        nid = self.reserve()
        self.put(
            nid,
            NodeKind.FOR_CLAUSE,
            source_scope,
            (source_expr,),
            names=tuple(names),
            mechanisms=tuple(mechanisms),
            semantic_groups=tuple(groups),
        )
        if kinds is None:
            kinds = [BindingKind.ITERATION_VALUE] * len(names)
        if len(names) == 2 and kinds == [BindingKind.ITERATION_VALUE, BindingKind.ITERATION_VALUE]:
            kinds = [BindingKind.ITERATION_KEY, BindingKind.ITERATION_VALUE]
        for name, kind in zip(names, kinds):
            self.declare_binding(eval_scope, name, kind, nid, file_id, value_type="iter")
        return nid

    def add_if_clause(self, eval_scope: int, cond_expr: int, **attrs: Any) -> int:
        return self.add(NodeKind.IF_CLAUSE, eval_scope, (cond_expr,), **attrs)

    def add_clause_let(
        self,
        eval_scope: int,
        file_id: str,
        name: str,
        expr: int,
        *,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
    ) -> int:
        nid = self.reserve()
        self.put(
            nid,
            NodeKind.LET_CLAUSE,
            eval_scope,
            (expr,),
            name=name,
            mechanisms=tuple(mechanisms),
            semantic_groups=tuple(groups),
        )
        self.declare_binding(eval_scope, name, BindingKind.CLAUSE_LET, nid, file_id, value_type="let")
        return nid

    def add_comprehension(
        self,
        scope_id: int,
        clauses: list[int],
        body: int,
        *,
        list_comp: bool = True,
        mechanisms: tuple[str, ...] = (),
        groups: tuple[str, ...] = (),
    ) -> int:
        return self.add(
            NodeKind.COMPREHENSION,
            scope_id,
            tuple(clauses + [body]),
            list_comp=list_comp,
            mechanisms=tuple(mechanisms),
            semantic_groups=tuple(groups),
        )

    # ---------------- metadata / finalize ----------------
    def observe(
        self,
        node_id: int,
        kind: ObservationKind,
        output_path: tuple[str, ...],
        expected_phase: str = "final",
    ) -> None:
        self.observation_roots.append(ObservationRoot(node_id, kind, output_path, expected_phase))

    def set_intent(self, intent: GenerationIntent, witness: NegativeWitness | None = None) -> None:
        self.intent = intent
        self.negative_witness = witness

    def set_relation(self, relation: RelationSpec) -> None:
        self.relation = relation

    def add_intended(self, *mechanisms: str) -> None:
        for m in mechanisms:
            if m not in self.intended_mechanisms:
                self.intended_mechanisms.append(m)

    def build(self) -> SemanticCase:
        from .semantic_ir import FileIR

        missing = set(range(1, self._next_node)) - self.nodes.keys()
        if missing:
            raise GenerationError(f"UNDEFINED_RESERVATION:{sorted(missing)}")
        for handle in self.pending_declarations.values():
            if handle.state is not DeclarationState.PUBLISHED:
                raise GenerationError(
                    f"UNPUBLISHED_DECLARATION:{handle.node_id}:{handle.name}:{handle.state.value}"
                )
        # Family labels are only attached to real nodes for explanation. They
        # are never consulted by published-program validation or complexity.
        for mech in self.intended_mechanisms:
            if not any(mech in (n.attributes.get("mechanisms") or ()) for n in self.nodes.values()):
                if self.observation_roots:
                    self.tag(self.observation_roots[0].node_id, mech)
                elif self.nodes:
                    self.tag(next(iter(self.nodes)), mech)
        files = tuple(
            FileIR(name=name, root_node=root, package=pkg, is_module_metadata=meta)
            for name, root, pkg, meta in self.files
        )
        case = SemanticCase(
            group=self.group,
            family=self.family,
            files=files,
            nodes=self.nodes,
            scopes=self.scopes,
            bindings=self.bindings,
            observation_roots=tuple(self.observation_roots),
            intended_mechanisms=tuple(self.intended_mechanisms),
            intent=self.intent,
            negative_witness=self.negative_witness,
            relation=self.relation,
            recipe=self.recipe,
            target_tier=self.target_tier,
            package_name=self.package_name,
        )
        from .program_validation import validate_declaration_ownership

        ownership_errors = validate_declaration_ownership(case)
        if ownership_errors:
            raise GenerationError("DECLARATION_OWNERSHIP:" + ";".join(ownership_errors[:8]))
        return case


def render_semantic_case(case: SemanticCase) -> dict[str, str]:
    return render_case(case)
