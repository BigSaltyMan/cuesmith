///|
fn main {
  let openapi_v1 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Orders API
    #|  version: "1.0.0"
    #|components:
    #|  schemas:
    #|    Order:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id, status]
    #|      properties:
    #|        id:
    #|          type: string
    #|        status:
    #|          type: string
    #|          enum: [pending, paid, shipped]
    #|        notes:
    #|          type: string

  let openapi_v2 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Orders API
    #|  version: "2.0.0"
    #|components:
    #|  schemas:
    #|    Order:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id, status, currency]
    #|      properties:
    #|        id:
    #|          type: string
    #|        status:
    #|          type: string
    #|          enum: [pending, paid]
    #|        currency:
    #|          type: string
    #|        notes:
    #|          type: string
    #|        traceId:
    #|          type: string

  let opts : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    def_name: Some("Order"),
    old_label: "openapi-v1.yaml",
    new_label: "openapi-v2.yaml",
  }

  println("=== 1. diff_schema (OpenAPI v1 -> v2) ===")
  match @cuesmith.diff_schema(openapi_v1, openapi_v2, options=opts) {
    Ok(report) => {
      println(
        "compatible=\{report.compatible} breaking=\{report.breaking_count} compatible_changes=\{report.compatible_count}",
      )
      println("---TEXT---")
      println(@cuesmith.format_compat_text(report))
      println("---MARKDOWN---")
      println(@cuesmith.format_compat_markdown(report))
      println("---SARIF---")
      println(@cuesmith.format_compat_sarif(report, indent=2))
    }
    Err(errs) =>
      for err in errs {
        println("ERROR: \{err.format()}")
      }
  }

  println("\n=== 2. diff_schema (compatible CUE evolution) ===")
  let cue_v1 =
    #|#Service: close({
    #|	name: string
    #|	port: int & >=1 & <=65535
    #|})
  let cue_v2 =
    #|#Service: close({
    #|	name:    string
    #|	port:    int & >=1 & <=65535
    #|	region?: string
    #|})
  match @cuesmith.diff_schema(cue_v1, cue_v2) {
    Ok(report) => println(@cuesmith.format_compat_json(report, indent=2))
    Err(errs) =>
      for err in errs {
        println("ERROR: \{err.format()}")
      }
  }
}
