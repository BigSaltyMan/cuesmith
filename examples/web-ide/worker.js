import {
  eval_cue,
  vet_data,
  export_cue,
  format_cue,
  inspect_lattice,
  import_json_schema_api,
  export_json_schema_api,
  stress_preset,
  lsp_reset,
  lsp_handle_message,
  trim_workspace,
  diff_schemas_api,
  dep_graph_workspace,
} from "./cuesmith-studio.js";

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
          message: `Failed to parse CueSmith response JSON: ${err && err.message ? err.message : String(err)}`,
          line: null,
          column: null,
        },
      ],
    };
  }
}

function serializeFilesPayload(p) {
  if (typeof p.filesJson === "string") {
    return p.filesJson;
  }
  if (Array.isArray(p.files) || (p.files && typeof p.files === "object")) {
    return JSON.stringify(p.files);
  }
  return "[]";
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
    case "lsp_reset":
      return parseEnvelope(
        lsp_reset(
          serializeFilesPayload(p),
          String(p.rootUri ?? "file:///workspace"),
        ),
      );
    case "lsp_handle_message": {
      const jsonMsg =
        typeof p.jsonMsg === "string"
          ? p.jsonMsg
          : JSON.stringify(p.message ?? {});
      return parseEnvelope(lsp_handle_message(jsonMsg));
    }
    case "trim_workspace":
      return parseEnvelope(
        trim_workspace(
          serializeFilesPayload(p),
          String(p.targetPath ?? ""),
        ),
      );
    case "diff_schemas":
      return parseEnvelope(
        diff_schemas_api(
          String(p.oldSource ?? ""),
          String(p.newSource ?? ""),
          String(p.oldFormat ?? "auto"),
          String(p.newFormat ?? "auto"),
          String(p.defName ?? ""),
        ),
      );
    case "dep_graph_workspace":
      return parseEnvelope(
        dep_graph_workspace(
          serializeFilesPayload(p),
          String(p.targetPath ?? ""),
          Boolean(p.includeStdlib),
          String(p.format ?? "json"),
        ),
      );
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
