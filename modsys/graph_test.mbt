///|
/// Minimal strict RFC 8259 JSON validator for blackbox test assertions.
fn validate_strict_json(src : String) -> Result[Unit, String] {
  let chars = src.to_array()
  let len = chars.length()
  let mut pos : Int32 = 0

  fn skip_ws() -> Unit {
    while pos < len {
      let c = chars[pos]
      if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
        pos += 1
      } else {
        break
      }
    }
  }

  fn is_hex(c : Char) -> Bool {
    (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
  }

  fn parse_string() -> Result[Unit, String] {
    if pos >= len || chars[pos] != '"' {
      return Err("expected '\"' at offset \{pos}")
    }
    pos += 1
    while pos < len {
      let c = chars[pos]
      if c == '"' {
        pos += 1
        return Ok(())
      }
      if c.to_int() < 0x20 {
        return Err("unescaped control character in JSON string at \{pos}")
      }
      if c == '\\' {
        pos += 1
        if pos >= len {
          return Err("unterminated escape in JSON string")
        }
        let esc = chars[pos]
        pos += 1
        match esc {
          '"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't' => ()
          'u' =>
            for _ in 0..<4 {
              if pos >= len || !is_hex(chars[pos]) {
                return Err("invalid \\uXXXX escape at \{pos}")
              }
              pos += 1
            }
          _ => return Err("invalid JSON escape '\\\{esc}' at \{pos}")
        }
      } else {
        pos += 1
      }
    }
    Err("unterminated JSON string")
  }

  fn parse_number() -> Result[Unit, String] {
    if pos < len && chars[pos] == '-' {
      pos += 1
    }
    if pos >= len {
      return Err("expected digit in JSON number at \{pos}")
    }
    if chars[pos] == '0' {
      pos += 1
    } else if chars[pos] >= '1' && chars[pos] <= '9' {
      while pos < len && chars[pos] >= '0' && chars[pos] <= '9' {
        pos += 1
      }
    } else {
      return Err("invalid JSON number at \{pos}")
    }
    if pos < len && chars[pos] == '.' {
      pos += 1
      if pos >= len || chars[pos] < '0' || chars[pos] > '9' {
        return Err("invalid fraction in JSON number at \{pos}")
      }
      while pos < len && chars[pos] >= '0' && chars[pos] <= '9' {
        pos += 1
      }
    }
    if pos < len && (chars[pos] == 'e' || chars[pos] == 'E') {
      pos += 1
      if pos < len && (chars[pos] == '+' || chars[pos] == '-') {
        pos += 1
      }
      if pos >= len || chars[pos] < '0' || chars[pos] > '9' {
        return Err("invalid exponent in JSON number at \{pos}")
      }
      while pos < len && chars[pos] >= '0' && chars[pos] <= '9' {
        pos += 1
      }
    }
    Ok(())
  }

  fn parse_literal(lit : String) -> Result[Unit, String] {
    for expected in lit {
      if pos >= len || chars[pos] != expected {
        return Err("expected literal `\{lit}` at \{pos}")
      }
      pos += 1
    }
    Ok(())
  }

  fn parse_value() -> Result[Unit, String] {
    skip_ws()
    if pos >= len {
      return Err("unexpected EOF in JSON")
    }
    let c = chars[pos]
    match c {
      '"' => parse_string()
      '{' => {
        pos += 1
        skip_ws()
        if pos < len && chars[pos] == '}' {
          pos += 1
          return Ok(())
        }
        while true {
          skip_ws()
          match parse_string() {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
          skip_ws()
          if pos >= len || chars[pos] != ':' {
            return Err("expected ':' at \{pos}")
          }
          pos += 1
          match parse_value() {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
          skip_ws()
          if pos >= len {
            return Err("unterminated JSON object")
          }
          if chars[pos] == ',' {
            pos += 1
          } else if chars[pos] == '}' {
            pos += 1
            return Ok(())
          } else {
            return Err("expected ',' or '}' at \{pos}")
          }
        }
        Ok(())
      }
      '[' => {
        pos += 1
        skip_ws()
        if pos < len && chars[pos] == ']' {
          pos += 1
          return Ok(())
        }
        while true {
          match parse_value() {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
          skip_ws()
          if pos >= len {
            return Err("unterminated JSON array")
          }
          if chars[pos] == ',' {
            pos += 1
          } else if chars[pos] == ']' {
            pos += 1
            return Ok(())
          } else {
            return Err("expected ',' or ']' at \{pos}")
          }
        }
        Ok(())
      }
      't' => parse_literal("true")
      'f' => parse_literal("false")
      'n' => parse_literal("null")
      '-' | '0' | '1' | '2' | '3' | '4' | '5' | '6' | '7' | '8' | '9' =>
        parse_number()
      _ => Err("unexpected char '\{c}' in JSON at \{pos}")
    }
  }

  match parse_value() {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  skip_ws()
  if pos != len {
    return Err("trailing characters in JSON at \{pos}")
  }
  Ok(())
}

///|
test "build_dep_graph and formatters on multi-package cue.mod graph with stdlib toggle" {
  let mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/acme@v1\"\n"),
    (
      "/mod/app/main.cue",
      (
        #|package app
        #|import (
        #|  "example.com/acme/schema"
        #|  "example.com/acme/defaults"
        #|  "strings"
        #|)
        #|cfg: schema.#Config & defaults.base & { name: strings.ToLower("Web") }
      ),
    ),
    (
      "/mod/app/extra.cue",
      (
        #|package app
        #|import "example.com/acme/schema"
        #|check: schema.#Config
      ),
    ),
    (
      "/mod/defaults/defaults.cue",
      (
        #|package defaults
        #|import (
        #|  "example.com/acme/schema"
        #|  "encoding/json"
        #|)
        #|base: schema.#Config & { port: 8080 }
        #|encoded: json.Marshal(base)
      ),
    ),
    (
      "/mod/schema/schema.cue",
      (
        #|package schema
        #|#Config: { name: string, port: int }
      ),
    ),
  ])
  let resolved = @modsys.resolve_package(mem.to_module_fs(), "/mod/app").unwrap()

  // 1. Default include_stdlib = false
  let g_no_std = @modsys.build_dep_graph(resolved)
  assert_eq(g_no_std.module_name, Some("example.com/acme@v1"))
  assert_eq(g_no_std.root_id, "example.com/acme/app")
  assert_eq(g_no_std.nodes, [
    {
      id: "example.com/acme/app",
      label: "example.com/acme/app",
      pkg_name: "app",
      is_root: true,
      is_stdlib: false,
      file_count: 2,
    },
    {
      id: "example.com/acme/defaults",
      label: "example.com/acme/defaults",
      pkg_name: "defaults",
      is_root: false,
      is_stdlib: false,
      file_count: 1,
    },
    {
      id: "example.com/acme/schema",
      label: "example.com/acme/schema",
      pkg_name: "schema",
      is_root: false,
      is_stdlib: false,
      file_count: 1,
    },
  ])
  // app -> schema deduplicated across main.cue & extra.cue
  assert_eq(g_no_std.edges, [
    {
      from: "example.com/acme/app",
      to: "example.com/acme/defaults",
      is_stdlib: false,
    },
    {
      from: "example.com/acme/app",
      to: "example.com/acme/schema",
      is_stdlib: false,
    },
    {
      from: "example.com/acme/defaults",
      to: "example.com/acme/schema",
      is_stdlib: false,
    },
  ])

  let mermaid_no_std = @modsys.format_graph_mermaid(g_no_std)
  assert_true(mermaid_no_std.has_prefix("graph TD\n"))
  assert_true(mermaid_no_std.contains("n0[\"example.com/acme/app\"]"))
  assert_true(mermaid_no_std.contains("n1[\"example.com/acme/defaults\"]"))
  assert_true(mermaid_no_std.contains("n2[\"example.com/acme/schema\"]"))
  assert_true(mermaid_no_std.contains("n0 --> n1"))
  assert_true(mermaid_no_std.contains("n0 --> n2"))
  assert_true(mermaid_no_std.contains("n1 --> n2"))
  assert_false(mermaid_no_std.contains("-.->"))
  assert_true(mermaid_no_std.contains("classDef root"))
  assert_true(mermaid_no_std.contains("classDef stdlib"))
  assert_true(mermaid_no_std.contains("class n0 root"))

  let dot_no_std = @modsys.format_graph_dot(g_no_std)
  assert_true(dot_no_std.has_prefix("digraph cuesmith_deps {\n"))
  assert_true(dot_no_std.contains("rankdir=LR;"))
  assert_true(
    dot_no_std.contains(
      "n0 [label=\"example.com/acme/app\", style=\"bold,filled\"",
    ),
  )
  assert_true(dot_no_std.contains("n1 [label=\"example.com/acme/defaults\""))
  assert_true(dot_no_std.contains("n2 [label=\"example.com/acme/schema\""))
  assert_true(dot_no_std.contains("n1 -> n2;"))
  assert_false(dot_no_std.contains("[style=dashed]"))

  let json_pretty = @modsys.format_graph_json(g_no_std)
  let json_compact = @modsys.format_graph_json(g_no_std, indent=0)
  assert_eq(validate_strict_json(json_pretty), Ok(()))
  assert_eq(validate_strict_json(json_compact), Ok(()))
  assert_false(json_compact.contains("\n"))
  assert_true(json_pretty.contains("\"module\": \"example.com/acme@v1\""))
  assert_true(json_pretty.contains("\"root\": \"example.com/acme/app\""))
  assert_true(json_compact.contains("\"module\":\"example.com/acme@v1\""))

  // 2. With include_stdlib = true
  let g_std = @modsys.build_dep_graph(resolved, include_stdlib=true)
  assert_eq(g_std.nodes.length(), 5)
  assert_eq(g_std.nodes[1], {
    id: "encoding/json",
    label: "encoding/json",
    pkg_name: "json",
    is_root: false,
    is_stdlib: true,
    file_count: 0,
  })
  assert_eq(g_std.nodes[4], {
    id: "strings",
    label: "strings",
    pkg_name: "strings",
    is_root: false,
    is_stdlib: true,
    file_count: 0,
  })
  assert_eq(g_std.edges.length(), 5)
  assert_true(
    g_std.edges.contains({
      from: "example.com/acme/app",
      to: "strings",
      is_stdlib: true,
    }),
  )
  assert_true(
    g_std.edges.contains({
      from: "example.com/acme/defaults",
      to: "encoding/json",
      is_stdlib: true,
    }),
  )

  let mermaid_std = @modsys.format_graph_mermaid(g_std)
  assert_true(mermaid_std.contains("n0 -.-> n4"))
  assert_true(mermaid_std.contains("n2 -.-> n1"))
  assert_true(mermaid_std.contains("class n1 stdlib"))
  assert_true(mermaid_std.contains("class n4 stdlib"))

  let dot_std = @modsys.format_graph_dot(g_std)
  assert_true(dot_std.contains("[label=\"example.com/acme/app\""))
  assert_true(dot_std.contains("[label=\"strings\""))
  assert_true(dot_std.contains("[label=\"encoding/json\""))
  assert_true(dot_std.contains("n0 -> n4 [style=dashed];"))
  assert_true(dot_std.contains("n2 -> n1 [style=dashed];"))

  let json_std = @modsys.format_graph_json(g_std)
  assert_eq(validate_strict_json(json_std), Ok(()))
  assert_true(json_std.contains("\"is_stdlib\": true"))
}

///|
test "build_dep_graph resolves :pkg qualified imports in resolved and manual graphs" {
  // Real resolved graph with two packages in the same directory + vendored :pkg
  let mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/app\"\n"),
    (
      "/mod/main/main.cue",
      (
        #|package main
        #|import (
        #|  "example.com/app/multi:alpha"
        #|  "example.com/app/multi:beta"
        #|  "vendor.org/lib:vlib"
        #|)
        #|x: alpha.a + beta.b
        #|y: vlib.msg
      ),
    ),
    (
      "/mod/multi/a.cue",
      (
        #|package alpha
        #|import "example.com/app/shared"
        #|a: shared.n
      ),
    ),
    ("/mod/multi/b.cue", "package beta\nb: 2\n"),
    ("/mod/shared/s.cue", "package shared\nn: 1\n"),
    ("/mod/cue.mod/pkg/vendor.org/lib/lib.cue", "package vlib\nmsg: \"ok\"\n"),
  ])
  let resolved = @modsys.resolve_package(mem.to_module_fs(), "/mod/main").unwrap()
  let g = @modsys.build_dep_graph(resolved)
  assert_eq(g.nodes.map(fn(n) { n.id }), [
    "example.com/app/main", "example.com/app/multi:alpha", "example.com/app/multi:beta",
    "example.com/app/shared", "vendor.org/lib:vlib",
  ])
  assert_eq(g.edges, [
    {
      from: "example.com/app/main",
      to: "example.com/app/multi:alpha",
      is_stdlib: false,
    },
    {
      from: "example.com/app/main",
      to: "example.com/app/multi:beta",
      is_stdlib: false,
    },
    {
      from: "example.com/app/main",
      to: "vendor.org/lib:vlib",
      is_stdlib: false,
    },
    {
      from: "example.com/app/multi:alpha",
      to: "example.com/app/shared",
      is_stdlib: false,
    },
  ])

  // Manual ResolvedPackageGraph where dep.import_path uses canonical "path:pkg" form
  let root_ast = @syntax.parse_file(
    (
      #|package app
      #|import (
      #|  "example.com/app/schema"
      #|  "example.com/app/multi:alpha"
      #|)
      #|x: schema.v + alpha.a
    ),
  ).unwrap()
  let schema_ast = @syntax.parse_file("package schema\nv: 1\n").unwrap()
  let alpha_ast = @syntax.parse_file("package alpha\na: 2\n").unwrap()
  let manual_graph : @modsys.ResolvedPackageGraph = {
    manifest: Some({
      root_dir: "/m",
      raw_module: "example.com/app",
      import_prefix: "example.com/app",
      major_version: None,
      language_version: None,
    }),
    root: {
      import_path: Some("example.com/app"),
      dir: "/m",
      pkg_name: "app",
      files: [{ path: "/m/app.cue", source: "", ast: root_ast, }],
    },
    deps: [
      {
        import_path: "example.com/app/schema:schema",
        pkg_name: "schema",
        files: [schema_ast],
      },
      {
        import_path: "example.com/app/multi:alpha",
        pkg_name: "alpha",
        files: [alpha_ast],
      },
    ],
  }
  let g_manual = @modsys.build_dep_graph(manual_graph)
  assert_eq(g_manual.edges, [
    {
      from: "example.com/app",
      to: "example.com/app/multi:alpha",
      is_stdlib: false,
    },
    {
      from: "example.com/app",
      to: "example.com/app/schema:schema",
      is_stdlib: false,
    },
  ])
}

///|
test "build_dep_graph handles standalone package without cue.mod" {
  let mem = @modsys.MemoryFs::from_files([
    (
      "/solo/main.cue",
      (
        #|package solo
        #|import "strings"
        #|msg: strings.ToUpper("hi")
      ),
    ),
  ])
  let resolved = @modsys.resolve_package(mem.to_module_fs(), "/solo").unwrap()

  let g_no_std = @modsys.build_dep_graph(resolved)
  assert_eq(g_no_std.module_name, None)
  assert_eq(g_no_std.root_id, "<root>:solo")
  assert_eq(g_no_std.nodes, [
    {
      id: "<root>:solo",
      label: "<root>:solo",
      pkg_name: "solo",
      is_root: true,
      is_stdlib: false,
      file_count: 1,
    },
  ])
  assert_eq(g_no_std.edges, [])

  let json_no_std = @modsys.format_graph_json(g_no_std)
  assert_eq(validate_strict_json(json_no_std), Ok(()))
  assert_true(json_no_std.contains("\"module\": null"))
  assert_true(json_no_std.contains("\"edges\": []"))

  let g_std = @modsys.build_dep_graph(resolved, include_stdlib=true)
  assert_eq(g_std.nodes.length(), 2)
  assert_eq(g_std.edges, [
    { from: "<root>:solo", to: "strings", is_stdlib: true, },
  ])
  let json_std = @modsys.format_graph_json(g_std)
  assert_eq(validate_strict_json(json_std), Ok(()))
}

///|
test "format_graph_* escapes special characters and clamps JSON indent" {
  let tricky : @modsys.PackageDepGraph = {
    module_name: Some("ex\"mod\\name\n\t\u{0001}"),
    root_id: "root\"id\\1\nline",
    nodes: [
      {
        id: "root\"id\\1\nline",
        label: "lbl\"q\\bs\n\r\t\u{0007}",
        pkg_name: "root",
        is_root: true,
        is_stdlib: false,
        file_count: 1,
      },
      {
        id: "dep\"2",
        label: "dep\"2",
        pkg_name: "dep",
        is_root: false,
        is_stdlib: false,
        file_count: 2,
      },
    ],
    edges: [{ from: "root\"id\\1\nline", to: "dep\"2", is_stdlib: false, }],
  }

  let mermaid = @modsys.format_graph_mermaid(tricky)
  assert_true(mermaid.contains("n0[\"lbl#quot;q\\\\bs\\n\\r\\t \"]"))
  assert_true(mermaid.contains("n0 --> n1"))

  let dot = @modsys.format_graph_dot(tricky)
  assert_true(dot.contains("n0 [label=\"lbl\\\"q\\\\bs\\n\\r\\t \""))
  assert_true(dot.contains("n1 [label=\"dep\\\"2\""))
  assert_true(dot.contains("n0 -> n1;"))

  let json_neg = @modsys.format_graph_json(tricky, indent=-5)
  let json_zero = @modsys.format_graph_json(tricky, indent=0)
  assert_eq(json_neg, json_zero)
  assert_eq(validate_strict_json(json_zero), Ok(()))
  assert_false(json_zero.contains("\n"))

  let json_big = @modsys.format_graph_json(tricky, indent=99)
  assert_eq(validate_strict_json(json_big), Ok(()))
  // Clamped to 16 spaces at depth 1
  assert_true(json_big.contains("\n                \"module\": "))
  // Verify control character \u{0001} and \u{0007} escaped as \u0001 / \u0007
  assert_true(json_big.contains("\\u0001"))
  assert_true(json_big.contains("\\u0007"))

  // Regression 1: DOT node IDs never collide when node IDs differ only by control chars
  let ctrl_collide : @modsys.PackageDepGraph = {
    module_name: None,
    root_id: "id\u{0001}",
    nodes: [
      {
        id: "id\u{0001}",
        label: "first",
        pkg_name: "p1",
        is_root: true,
        is_stdlib: false,
        file_count: 1,
      },
      {
        id: "id\u{0002}",
        label: "second",
        pkg_name: "p2",
        is_root: false,
        is_stdlib: false,
        file_count: 1,
      },
    ],
    edges: [{ from: "id\u{0001}", to: "id\u{0002}", is_stdlib: false, }],
  }
  let dot_ctrl = @modsys.format_graph_dot(ctrl_collide)
  assert_true(dot_ctrl.contains("n0 [label=\"first\""))
  assert_true(dot_ctrl.contains("n1 [label=\"second\""))
  assert_true(dot_ctrl.contains("n0 -> n1;"))
}

///|
test "build_dep_graph separates local package and stdlib package with same name" {
  let mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"list\"\n"),
    (
      "/mod/main.cue",
      (
        #|package list
        #|import stdlist "list"
        #|res: stdlist.Sort([3, 1, 2], stdlist.Ascending)
      ),
    ),
  ])
  let resolved = @modsys.resolve_package(mem.to_module_fs(), "/mod").unwrap()
  let g = @modsys.build_dep_graph(resolved, include_stdlib=true)
  assert_eq(g.nodes.length(), 2)
  assert_eq(g.edges.length(), 1)
  assert_eq(g.nodes[0].id, "list")
  assert_eq(g.nodes[0].is_root, true)
  assert_eq(g.nodes[0].is_stdlib, false)
  assert_eq(g.nodes[1].id, "stdlib:list")
  assert_eq(g.nodes[1].label, "list")
  assert_eq(g.nodes[1].is_stdlib, true)
  assert_eq(g.edges[0], { from: "list", to: "stdlib:list", is_stdlib: true, })

  let mmd = @modsys.format_graph_mermaid(g)
  assert_true(mmd.contains("n0[\"list\"]"))
  assert_true(mmd.contains("n1[\"list\"]"))
  assert_true(mmd.contains("n0 -.-> n1"))

  let dot = @modsys.format_graph_dot(g)
  assert_true(dot.contains("n0 [label=\"list\""))
  assert_true(dot.contains("n1 [label=\"list\""))
  assert_true(dot.contains("n0 -> n1 [style=dashed];"))

  let js = @modsys.format_graph_json(g)
  assert_eq(validate_strict_json(js), Ok(()))
  assert_true(js.contains("\"id\": \"list\""))
  assert_true(js.contains("\"id\": \"stdlib:list\""))
  assert_true(js.contains("\"to\": \"stdlib:list\""))

  // Double collision: root "list" imports both stdlib "list" AND local dep "stdlib:list"
  let mem2 = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"list\"\n"),
    ("/mod/cue.mod/pkg/stdlib/dep.cue", "package list\nv: 42\n"),
    (
      "/mod/main.cue",
      (
        #|package list
        #|import (
        #|  stdlist "list"
        #|  dep "stdlib:list"
        #|)
        #|res: stdlist.Sort([dep.v, 1], stdlist.Ascending)
      ),
    ),
  ])
  let res2 = @modsys.resolve_package(mem2.to_module_fs(), "/mod").unwrap()
  let g2 = @modsys.build_dep_graph(res2, include_stdlib=true)
  assert_eq(g2.nodes.length(), 3)
  assert_eq(g2.edges.length(), 2)
  assert_eq(g2.nodes.map(fn(n) { n.id }), [
    "list", "stdlib#2:list", "stdlib:list",
  ])
  assert_eq(g2.nodes[0].is_root, true)
  assert_eq(g2.nodes[1].label, "list")
  assert_eq(g2.nodes[1].is_stdlib, true)
  assert_eq(g2.nodes[2].label, "stdlib:list")
  assert_eq(g2.nodes[2].is_stdlib, false)
  assert_eq(g2.edges, [
    { from: "list", to: "stdlib#2:list", is_stdlib: true, },
    { from: "list", to: "stdlib:list", is_stdlib: false, },
  ])

  let mmd2 = @modsys.format_graph_mermaid(g2)
  assert_true(mmd2.contains("n0[\"list\"]"))
  assert_true(mmd2.contains("n1[\"list\"]"))
  assert_true(mmd2.contains("n2[\"stdlib:list\"]"))
  assert_true(mmd2.contains("n0 -.-> n1"))
  assert_true(mmd2.contains("n0 --> n2"))

  let dot2 = @modsys.format_graph_dot(g2)
  assert_true(dot2.contains("n0 [label=\"list\""))
  assert_true(dot2.contains("n1 [label=\"list\""))
  assert_true(dot2.contains("n2 [label=\"stdlib:list\"]"))
  assert_true(dot2.contains("n0 -> n1 [style=dashed];"))
  assert_true(dot2.contains("n0 -> n2;"))

  let js2 = @modsys.format_graph_json(g2)
  assert_eq(validate_strict_json(js2), Ok(()))
  assert_true(js2.contains("\"id\": \"list\""))
  assert_true(js2.contains("\"id\": \"stdlib#2:list\""))
  assert_true(js2.contains("\"id\": \"stdlib:list\""))
  assert_true(js2.contains("\"to\": \"stdlib#2:list\""))
  assert_true(js2.contains("\"to\": \"stdlib:list\""))
}

///|
test "format_graph_*_bounded enforces max_output_bytes across Mermaid, DOT, and JSON" {
  let mem = @modsys.MemoryFs::from_files([
    ("/mod/cue.mod/module.cue", "module: \"example.com/small\"\n"),
    ("/mod/main.cue", "package main\na: 1\n"),
  ])
  let resolved = @modsys.resolve_package(mem.to_module_fs(), "/mod").unwrap()
  let g = @modsys.build_dep_graph(resolved)

  match @modsys.format_graph_mermaid_bounded(g, 16) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for Mermaid")
  }
  match @modsys.format_graph_dot_bounded(g, 16) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for DOT")
  }
  match @modsys.format_graph_json_bounded(g, 16, indent=100_000) {
    Err(@eval.OutputBytesExceeded(_, 16)) => ()
    _ => fail("expected OutputBytesExceeded for JSON")
  }
  match @modsys.format_graph_json_bounded(g, 0, indent=0) {
    Err(@eval.OutputBytesExceeded(_, 0)) => ()
    _ => fail("expected OutputBytesExceeded for 0 bytes")
  }
  match @modsys.format_graph_json_bounded(g, -1, indent=0) {
    Err(@eval.OutputBytesExceeded(_, -1)) => ()
    _ => fail("expected OutputBytesExceeded for -1 bytes")
  }
  let compact = @modsys.format_graph_json(g, indent=0)
  assert_eq(
    @modsys.format_graph_json_bounded(g, compact.length().to_int(), indent=0),
    Ok(compact),
  )
}
