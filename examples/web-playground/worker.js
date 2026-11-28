import {
  eval_cue,
  vet_data,
  export_cue,
  format_cue,
  inspect_lattice,
  import_json_schema_api,
  export_json_schema_api,
  stress_preset,
} from "./mooncue-playground.js";

function parseEnvelope(raw) {
  try {
    return JSON.parse(raw);
  } catch (err) {
    return {
      ok: false,
      errors: [
        {
          path: [],
          kind: "InvalidOp",
          message: `Failed to parse MoonCUE response JSON: ${err && err.message ? err.message : String(err)}`,
          line: null,
          column: null,
        },
      ],
    };
  }
}

function dispatch(action, payload) {
  const p = payload && typeof payload === "object" ? payload : {};
  switch (action) {
    case "eval_cue":
      return parseEnvelope(
        eval_cue(
          String(p.source ?? ""),
          String(p.expr ?? ""),
          Boolean(p.concrete),
        ),
      );
    case "vet_data":
      return parseEnvelope(
        vet_data(
          String(p.schema ?? ""),
          String(p.data ?? ""),
          String(p.dataFormat ?? "json"),
          String(p.defName ?? ""),
        ),
      );
    case "export_cue": {
      const rawIndent = Number(p.indent);
      const indent = Number.isFinite(rawIndent) ? Math.trunc(rawIndent) : 2;
      return parseEnvelope(
        export_cue(
          String(p.source ?? ""),
          String(p.outFormat ?? "json"),
          indent,
        ),
      );
    }
    case "format_cue":
      return parseEnvelope(format_cue(String(p.source ?? "")));
    case "inspect_lattice":
      return parseEnvelope(
        inspect_lattice(String(p.left ?? ""), String(p.right ?? "")),
      );
    case "import_json_schema":
      return parseEnvelope(
        import_json_schema_api(
          String(p.schemaJson ?? ""),
          String(p.defName ?? "#Schema"),
        ),
      );
    case "export_json_schema":
      return parseEnvelope(
        export_json_schema_api(
          String(p.cueSource ?? ""),
          String(p.defName ?? ""),
        ),
      );
    case "stress_preset":
      return parseEnvelope(stress_preset(String(p.preset ?? "")));
    default:
      return {
        ok: false,
        errors: [
          {
            path: [],
            kind: "InvalidArg",
            message: `Unknown worker action: ${String(action)}`,
            line: null,
            column: null,
          },
        ],
      };
  }
}

self.addEventListener("message", (event) => {
  const msg = event.data;
  if (!msg || typeof msg !== "object") {
    return;
  }
  const { id, action, payload } = msg;
  const started = performance.now();
  let result;
  try {
    result = dispatch(action, payload);
  } catch (err) {
    result = {
      ok: false,
      errors: [
        {
          path: [],
          kind: "InvalidOp",
          message: err && err.message ? err.message : String(err),
          line: null,
          column: null,
        },
      ],
    };
  }
  const durationMs = Math.max(0, performance.now() - started);
  self.postMessage({ id, action, result, durationMs });
});

self.postMessage({ type: "ready" });
