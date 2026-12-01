///|
fn main {
  let schema =
    #|import (
    #|  "net"
    #|  "strings"
    #|  "time"
    #|)
    #|
    #|#ServiceConfig: {
    #|  name:     string & strings.MinRunes(3) & strings.MaxRunes(64) & =~"^[a-z][a-z0-9-]*$"
    #|  host:     net.IPv4 | *"127.0.0.1"
    #|  port:     int & >=1 & <=65535 | *8080
    #|  replicas: int & >=1 & <=50 | *2
    #|  env:      "dev" | "staging" | "prod" | *"dev"
    #|  timeout:  time.Duration | *"30s"
    #|  tls?: {
    #|    enabled:   bool
    #|    certPath?: string & strings.MinRunes(1)
    #|  }
    #|}
    #|
    #|service: #ServiceConfig

  let valid_json =
    #|{
    #|  "service": {
    #|    "name": "billing-api",
    #|    "host": "10.0.1.25",
    #|    "port": 8443,
    #|    "replicas": 3,
    #|    "env": "prod",
    #|    "timeout": "15s",
    #|    "tls": {
    #|      "enabled": true,
    #|      "certPath": "/etc/certs/billing-api.crt"
    #|    }
    #|  }
    #|}

  let invalid_json =
    #|{
    #|  "service": {
    #|    "name": "X",
    #|    "host": "999.0.0.1",
    #|    "port": 70000,
    #|    "env": "qa",
    #|    "unknownFlag": true
    #|  }
    #|}

  println("=== 1. vet_json (valid config) ===")
  match @cuesmith.vet_json(schema, valid_json) {
    Ok(val) => println(@cuesmith.format_value(val))
    Err(errs) =>
      for err in errs {
        println("ERROR: \{err.format()}")
      }
  }

  println("\n=== 2. vet_json (invalid config) ===")
  match @cuesmith.vet_json(schema, invalid_json) {
    Ok(_) => println("unexpected pass")
    Err(errs) => {
      println("Found \{errs.length()} validation error(s):")
      for err in errs {
        println("  - \{err.format()}")
      }
    }
  }

  println("\n=== 3. export_json (base + overlay unification) ===")
  let overlay =
    #|service: {
    #|  name: "billing-api"
    #|  replicas: 4
    #|  env: "prod"
    #|}
  match @cuesmith.export_json([schema, overlay], indent=2) {
    Ok(json_out) => println(json_out)
    Err(errs) =>
      for err in errs {
        println("ERROR: \{err.format()}")
      }
  }
}
