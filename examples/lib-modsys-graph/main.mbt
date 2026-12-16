///|
fn main {
  let files : Array[(String, String)] = [
    (
      "cue.mod/module.cue", "module: \"example.com/platform@v0\"\nlanguage: {\n\tversion: \"v0.9.0\"\n}\n",
    ),
    (
      "common/types.cue", "package common\n\nimport \"net\"\n\n#Endpoint: {\n\thost: net.IPv4 | *\"127.0.0.1\"\n\tport: int & >=1 & <=65535 | *8080\n}\n",
    ),
    (
      "app/service.cue", "package app\n\nimport (\n\t\"strings\"\n\t\"example.com/platform/common\"\n)\n\n#Service: {\n\tname:     string & strings.MinRunes(3)\n\tendpoint: common.#Endpoint\n\treplicas: int & >=1 & <=20 | *2\n}\n\nservice: #Service & {\n\tname: \"orders-api\"\n\tendpoint: {\n\t\thost: \"127.0.0.1\"\n\t\tport: 8443\n\t}\n\treplicas: 2\n}\n",
    ),
  ]

  println("=== 1. eval_memory_module ===")
  match @cuesmith.eval_memory_module(files, target_dir="app") {
    Ok(val) => println(@cuesmith.format_value(val))
    Err(errs) =>
      for err in errs {
        println("ERROR: \{err.format()}")
      }
  }

  println("\n=== 2. dep_graph_memory (mermaid + json) ===")
  match
    @cuesmith.dep_graph_memory(files, target_dir="app", include_stdlib=true) {
    Ok(graph) => {
      println(@cuesmith.format_dep_graph_mermaid(graph))
      println("---JSON---")
      println(@cuesmith.format_dep_graph_json(graph, indent=2))
    }
    Err(errs) =>
      for err in errs {
        println("ERROR: \{err.format()}")
      }
  }

  println("\n=== 3. trim (equivalence self-proof) ===")
  let trim_src =
    #|#Server: {
    #|	host: string | *"127.0.0.1"
    #|	port: int | *8080
    #|}
    #|srv: #Server & {
    #|	host: "127.0.0.1"
    #|	port: 9090
    #|}
  match @cuesmith.trim(trim_src, path="service.cue") {
    Ok(res) => {
      println("changed=\{res.changed} proof_verified=\{res.proof_verified}")
      println(res.trimmed)
    }
    Err(errs) =>
      for err in errs {
        println("ERROR: \{err.format()}")
      }
  }

  // Reference @modsys and @trim types directly to verify subpackage consumption
  let _lim : @modsys.ModLimits = @modsys.ModLimits::default()
  let _opts : @trim.TrimOptions = @trim.TrimOptions::default()
  ignore(_lim)
  ignore(_opts)
}
