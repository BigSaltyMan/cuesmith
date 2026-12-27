"""Deterministic CUE renderer for Deep30K semantic IR.

No generator concatenates CUE declarations directly: source is produced only
from SemanticNode graphs. Semicolons are never emitted as declaration
separators. String and bytes interpolation render by node type.
"""
from __future__ import annotations

import json
import re
from typing import Any

from .semantic_ir import NodeKind, SemanticCase, SemanticNode
from .program_validation import DECLARATION_KINDS, RenderedProgram


def _indent(text: str, levels: int) -> str:
    pad = "  " * levels
    return "\n".join(pad + line if line else line for line in text.split("\n"))


def _escape_string_content(text: str) -> str:
    return (
        text.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


def _escape_bytes_content(text: str) -> str:
    return (
        text.replace("\\", "\\\\")
        .replace("'", "\\'")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )


class Renderer:
    def __init__(self, case: SemanticCase):
        self.case = case
        self.nodes = case.nodes
        self.emitted_nodes: set[int] = set()
        self.emitted_declarations: set[int] = set()
        self.emitted_references: set[int] = set()
        self.node_spans: dict[int, list[tuple[int, int]]] = {}

    @staticmethod
    def _marked(nid: int, value: str) -> str:
        return f"\x00{nid}:\x00{value}\x00/{nid}:\x00"

    def _finish(self, text: str) -> str:
        # Resolve offsets after indentation and line wrapping. Literal NULs
        # are escaped by the renderer and cannot be source delimiters.
        chunks = []
        stack = []
        offset = previous = 0
        for marker in re.finditer(r"\x00(/?)(\d+):\x00", text):
            chunks.append(text[previous:marker.start()])
            offset += marker.start() - previous
            previous = marker.end()
            nid = int(marker[2])
            if not marker[1]:
                stack.append((nid, offset))
                continue
            expected, start = stack.pop()
            if expected != nid:
                raise ValueError("unbalanced source spans")
            self.node_spans.setdefault(nid, []).append((start, offset))
            self.emitted_nodes.add(nid)
            if self.nodes[nid].kind in DECLARATION_KINDS:
                self.emitted_declarations.add(nid)
            if self.nodes[nid].kind == NodeKind.IDENT:
                self.emitted_references.add(nid)
        if stack:
            raise ValueError("unfinished source span")
        chunks.append(text[previous:])
        return "".join(chunks)

    def render_with_witness(self) -> RenderedProgram:
        files: dict[str, str] = {}
        for f in self.case.files:
            root = self.nodes[f.root_node]
            lines: list[str] = []
            for cid in root.children:
                lines.append(self._render_decl(cid, 0))
            files[f.name] = self._finish(self._marked(root.node_id, "\n".join(lines).rstrip() + "\n"))
        return RenderedProgram(
            files=files,
            emitted_nodes=frozenset(self.emitted_nodes),
            emitted_declarations=frozenset(self.emitted_declarations),
            emitted_references=frozenset(self.emitted_references),
            node_spans=self.node_spans,
        )

    def render(self) -> dict[str, str]:
        return self.render_with_witness().files

    def _value(self, node_id: int, indent_level: int) -> str:
        return self._marked(node_id, self._value_text(node_id, indent_level))

    def _value_text(self, node_id: int, indent_level: int) -> str:
        n = self.nodes[node_id]
        k = n.kind
        a = n.attributes
        if k is NodeKind.IDENT:
            return str(a.get("name", ""))
        if k is NodeKind.LITERAL:
            lk = a.get("literal_kind", "int")
            if lk == "string":
                return json.dumps(str(a.get("value", "")), ensure_ascii=False)
            if lk == "bytes":
                return "'" + _escape_bytes_content(str(a.get("value", ""))) + "'"
            if lk == "bool":
                return "true" if a.get("value") else "false"
            if lk == "null":
                return "null"
            return str(a.get("value", 0))
        if k is NodeKind.STRING_INTERPOLATION:
            parts = list(a.get("text_parts", [""]))
            children = list(n.children)
            chunks: list[str] = []
            for i, text in enumerate(parts):
                chunks.append(_escape_string_content(str(text)))
                if i < len(children):
                    chunks.append("\\(" + self._value(children[i], indent_level) + ")")
            return '"' + "".join(chunks) + '"'
        if k is NodeKind.BYTES_INTERPOLATION:
            parts = list(a.get("text_parts", [""]))
            children = list(n.children)
            chunks = []
            for i, text in enumerate(parts):
                chunks.append(_escape_bytes_content(str(text)))
                if i < len(children):
                    chunks.append("\\(" + self._value(children[i], indent_level) + ")")
            return "'" + "".join(chunks) + "'"
        if k is NodeKind.SELECTOR:
            base = self._value(n.children[0], indent_level)
            base_node = self.nodes[n.children[0]]
            if base_node.kind in (
                NodeKind.BINARY,
                NodeKind.CONJUNCTION,
                NodeKind.DISJUNCTION,
                NodeKind.CALL,
            ):
                base = "(" + base + ")"
            return base + "." + str(a.get("field", ""))
        if k is NodeKind.INDEX:
            base = self._value(n.children[0], indent_level)
            base_node = self.nodes[n.children[0]]
            if base_node.kind in (
                NodeKind.BINARY,
                NodeKind.CONJUNCTION,
                NodeKind.DISJUNCTION,
                NodeKind.CALL,
            ):
                base = "(" + base + ")"
            return base + "[" + self._value(n.children[1], indent_level) + "]"
        if k is NodeKind.SLICE:
            base = self._value(n.children[0], indent_level)
            low = self._value(n.children[1], indent_level)
            high = self._value(n.children[2], indent_level)
            return base + "[" + low + ":" + high + "]"
        if k is NodeKind.CONJUNCTION:
            return " & ".join(self._value(c, indent_level) for c in n.children)
        if k is NodeKind.DISJUNCTION:
            return " | ".join(self._value(c, indent_level) for c in n.children)
        if k is NodeKind.DEFAULT_ARM:
            return "*" + self._value(n.children[0], indent_level)
        if k is NodeKind.CALL:
            args = ", ".join(self._value(c, indent_level + 1) for c in n.children)
            return str(a.get("fn", "len")) + "(" + args + ")"
        if k is NodeKind.BINARY:
            op = str(a.get("op", "+"))
            lhs = self._value(n.children[0], indent_level)
            rhs = self._value(n.children[1], indent_level)
            return f"({lhs} {op} {rhs})"
        if k is NodeKind.UNARY:
            op = str(a.get("op", "!"))
            child = self._value(n.children[0], indent_level)
            if a.get("prefix_bound"):
                return f"{op}{child}"
            return f"({op}{child})"
        if k is NodeKind.LIST:
            return self._render_list(n, indent_level)
        if k is NodeKind.LIST_TAIL:
            if a.get("open_struct"):
                return "..."
            child = self._value(n.children[0], indent_level) if n.children else ""
            return "..." + child
        if k is NodeKind.STRUCT:
            return self._render_struct(n, indent_level)
        if k is NodeKind.COMPREHENSION:
            return self._render_comprehension(n, indent_level)
        if k is NodeKind.EXPR_ALIAS:
            alias = str(a.get("alias_name", "A"))
            return alias + "=" + self._value(n.children[0], indent_level)
        if k is NodeKind.DYNAMIC_LABEL:
            return "(" + self._value(n.children[0], indent_level) + ")"
        if k is NodeKind.PATTERN_FIELD:
            alias = str(a.get("alias_name", "K"))
            ptype = str(a.get("pattern_type", "string"))
            return f"[{alias}={ptype}]: " + self._value(n.children[0], indent_level)
        raise ValueError(f"unsupported value node kind {k} ({node_id})")

    def _render_list(self, n: SemanticNode, indent_level: int) -> str:
        rendered = [self._value(c, indent_level + 1) for c in n.children]
        if not rendered:
            return "[]"
        if any("\n" in r for r in rendered):
            pad = "  " * (indent_level + 1)
            close = "  " * indent_level
            return "[\n" + ",\n".join(
                "\n".join(pad + line if line else line for line in r.split("\n"))
                for r in rendered
            ) + ",\n" + close + "]"
        return "[" + ", ".join(rendered) + "]"

    def _render_struct(self, n: SemanticNode, indent_level: int) -> str:
        if not n.children:
            return "{}"
        pad = "  " * (indent_level + 1)
        close = "  " * indent_level
        decls = [self._render_decl(c, indent_level + 1) for c in n.children]
        body = "\n".join(pad + line if line else line for decl in decls for line in decl.split("\n"))
        # The expression above prefixes every line including continuation lines;
        # recursively rendered declarations already contain relative indentation,
        # so strip the duplicated prefix by re-rendering each declaration safely.
        chunks: list[str] = []
        for c in n.children:
            d = self._render_decl(c, indent_level + 1)
            chunks.append("\n".join(pad + line if line else line for line in d.split("\n")))
        return "{\n" + "\n".join(chunks) + "\n" + close + "}"

    def _render_clauses(self, n: SemanticNode, indent_level: int) -> str:
        clauses: list[str] = []
        body_id = None
        for c in n.children:
            cn = self.nodes[c]
            if cn.kind is NodeKind.FOR_CLAUSE:
                names = list(cn.attributes.get("names", []))
                src = self._value(cn.children[0], indent_level)
                clauses.append("for " + ", ".join(str(x) for x in names) + " in " + src)
            elif cn.kind is NodeKind.IF_CLAUSE:
                clauses.append("if " + self._value(cn.children[0], indent_level))
            elif cn.kind is NodeKind.LET_CLAUSE:
                name = str(cn.attributes.get("name", ""))
                clauses.append("let " + name + " = " + self._value(cn.children[0], indent_level))
            else:
                body_id = c
                break
            clauses[-1] = self._marked(c, clauses[-1])
        return " ".join(clauses), body_id

    def _render_comprehension(self, n: SemanticNode, indent_level: int) -> str:
        head, body_id = self._render_clauses(n, indent_level)
        if body_id is None:
            return head + " {}"
        body_node = self.nodes[body_id]
        if body_node.kind is NodeKind.STRUCT:
            body = self._value(body_id, indent_level)
        else:
            body = "{" + self._value(body_id, indent_level) + "}"
        return (head + " " + body).strip()

    def _render_decl(self, node_id: int, indent_level: int) -> str:
        return self._marked(node_id, self._declaration_text(node_id, indent_level))

    def _declaration_text(self, node_id: int, indent_level: int) -> str:
        n = self.nodes[node_id]
        k = n.kind
        a = n.attributes
        if k is NodeKind.PACKAGE:
            return "package " + str(a.get("name", "p"))
        if k is NodeKind.IMPORT:
            alias = a.get("alias")
            path = json.dumps(str(a.get("path", "")), ensure_ascii=False)
            if alias:
                return f"import {alias} {path}"
            return f"import {path}"
        if k is NodeKind.LET_DECL:
            name = str(a.get("name", ""))
            return "let " + name + " = " + self._value(n.children[0], indent_level)
        if k is NodeKind.LET_CLAUSE:
            name = str(a.get("name", ""))
            return "let " + name + " = " + self._value(n.children[0], indent_level)
        if k is NodeKind.COMPREHENSION:
            return self._render_comprehension(n, indent_level)
        if k is NodeKind.CONDITIONAL:
            cond = self._value(n.children[0], indent_level)
            pad = "  " * (indent_level + 1)
            close = "  " * indent_level
            chunks = []
            for c in n.children[1:]:
                d = self._render_decl(c, indent_level + 1)
                chunks.append("\n".join(pad + line if line else line for line in d.split("\n")))
            return "if " + cond + " {\n" + "\n".join(chunks) + "\n" + close + "}"
        if k is NodeKind.EMBED:
            if not n.children:
                return "..."
            return self._value(n.children[0], indent_level)
        if k is NodeKind.LIST_TAIL:
            return self._value(node_id, indent_level)
        if k is NodeKind.PATTERN_FIELD:
            return self._value(node_id, indent_level)
        if k is NodeKind.FIELD_ALIAS:
            alias = str(a.get("alias_name", ""))
            name = str(a.get("name", ""))
            value = self._value(n.children[0], indent_level)
            return f"{alias}={name}: " + value
        if k in (NodeKind.FIELD, NodeKind.DEFINITION, NodeKind.HIDDEN_FIELD):
            if a.get("dynamic_expr") is not None:
                label = "(" + self._value(int(a["dynamic_expr"]), indent_level) + ")"
            elif k is NodeKind.DEFINITION or a.get("definition"):
                label = str(a.get("name", ""))
            elif k is NodeKind.HIDDEN_FIELD or a.get("hidden"):
                label = str(a.get("name", ""))
            else:
                label = str(a.get("name", ""))
                if a.get("alias_name"):
                    label = str(a["alias_name"]) + "=" + label
            suffix = "?" if a.get("optional") else ("!" if a.get("required") else "")
            value = self._value(n.children[0], indent_level)
            return label + suffix + ": " + value
        raise ValueError(f"unsupported declaration node kind {k} ({node_id})")


def render_case(case: SemanticCase) -> dict[str, str]:
    return Renderer(case).render_with_witness().files


def render_case_with_witness(case: SemanticCase) -> RenderedProgram:
    return Renderer(case).render_with_witness()
