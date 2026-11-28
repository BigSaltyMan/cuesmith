const WATCHDOG_TIMEOUT_MS = 8000;
const DEBOUNCE_MS = 180;

// ============================================================================
// Curated Presets
// ============================================================================

const VET_PRESETS = {
  k8s: {
    defName: "#Deployment",
    dataFormat: "json",
    schema: `import (
\t"list"
\t"strings"
)

#ContainerPort: {
\tname?:         string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"
\tcontainerPort: int & >=1 & <=65535
\tprotocol:      "TCP" | "UDP" | *"TCP"
}

#Container: {
\tname:  string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"
\timage: string & strings.MinRunes(1) & strings.MaxRunes(256)
\tports?: [...#ContainerPort] & list.MinItems(1)
}

#Deployment: {
\tapiVersion: "apps/v1"
\tkind:       "Deployment"
\tmetadata: {
\t\tname:      string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"
\t\tnamespace: string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" | *"default"
\t\tlabels: [string]: string
\t}
\tspec: {
\t\treplicas: int & >=1 & <=100 | *2
\t\tcontainers: [...#Container] & list.MinItems(1)
\t}
}
`,
    validData: `{
  "apiVersion": "apps/v1",
  "kind": "Deployment",
  "metadata": {
    "name": "checkout-api",
    "namespace": "production",
    "labels": {
      "app": "checkout-api",
      "tier": "backend"
    }
  },
  "spec": {
    "replicas": 4,
    "containers": [
      {
        "name": "checkout-api",
        "image": "ghcr.io/example/checkout-api:1.4.0",
        "ports": [
          { "name": "http", "containerPort": 8080 }
        ]
      }
    ]
  }
}`,
    invalidData: `{
  "apiVersion": "apps/v1",
  "kind": "Deployment",
  "metadata": {
    "name": "INVALID_NAME",
    "labels": { "app": "checkout-api" }
  },
  "spec": {
    "replicas": 500,
    "containers": [
      {
        "name": "checkout-api",
        "image": "ghcr.io/example/checkout-api:1.4.0",
        "ports": [
          { "name": "http", "containerPort": 70000 }
        ]
      }
    ]
  }
}`,
  },

  microservice: {
    defName: "",
    dataFormat: "yaml",
    schema: `import (
\t"net"
\t"strings"
\t"time"
)

#ServiceConfig: {
\tname:     string & strings.MinRunes(3) & strings.MaxRunes(64) & =~"^[a-z][a-z0-9-]*$"
\thost:     net.IPv4 | *"127.0.0.1"
\tport:     int & >=1 & <=65535 | *8080
\treplicas: int & >=1 & <=50 | *2
\tenv:      "dev" | "staging" | "prod" | *"dev"
\ttimeout:  time.Duration | *"30s"
\ttls?: {
\t\tenabled:   bool
\t\tcertPath?: string & strings.MinRunes(1)
\t}
}

service: #ServiceConfig
`,
    validData: `service:
  name: billing-api
  host: 10.0.1.25
  port: 8443
  replicas: 3
  env: prod
  timeout: 15s
  tls:
    enabled: true
    certPath: /etc/certs/billing-api.crt
`,
    invalidData: `service:
  name: x
  host: not-an-ipv4
  port: 0
  env: canary
  extraField: true
`,
  },

  api: {
    defName: "#CreateOrder",
    dataFormat: "json",
    schema: `import (
\t"list"
\t"strings"
)

#LineItem: {
\tsku:      string & =~"^[A-Z]{2,4}-[0-9]{4}$"
\tquantity: int & >=1 & <=99
\tunitCents: int & >=100
}

#CreateOrder: {
\trequestId: string & strings.MinRunes(8)
\tcurrency:  "USD" | "EUR" | "GBP" | *"USD"
\titems:     [...#LineItem] & list.MinItems(1) & list.MaxItems(20)
\ttags?:     [...string] & list.UniqueItems()
}
`,
    validData: `{
  "requestId": "req-2026-9941",
  "currency": "USD",
  "items": [
    { "sku": "BOOK-1042", "quantity": 2, "unitCents": 2500 }
  ],
  "tags": ["express", "gift"]
}`,
    invalidData: `{
  "requestId": "short",
  "currency": "BTC",
  "items": [
    { "sku": "bad-sku", "quantity": 0, "unitCents": 50 }
  ],
  "tags": ["dup", "dup"]
}`,
  },
};

const LATTICE_PRESETS = {
  overlay: {
    left: `import "strings"

// Base service template (A)
service: {
\tname:     string & strings.MinRunes(3)
\tenv:      "dev" | "staging" | *"prod"
\tport:     int & >=1 & <=65535
\treplicas: int & >=1 & <=50
\tdebug:    _
}
region: "us-east-1"
`,
    right: `// Production overlay (B)
service: {
\tname:     "payments-api"
\tenv:      "prod"
\tport:     8443
\treplicas: int & >=4 & <=20
\tdebug:    false
}
owner: "platform-team"
`,
  },

  conflict: {
    left: `// Base policy (A)
server: {
\thost:     string
\tport:     80
\treplicas: int & >=3
\tmode:     "http" | "https"
}
audit: _
`,
    right: `// Conflicting overlay (B)
server: {
\thost:     "edge.internal"
\tport:     443
\treplicas: 1
}
audit: true
`,
  },

  crossfile: {
    left: `// Base file (A) defines package-level basePort & constraints
basePort: 8000
server: {
\thost: string
\tport: int & >=1 & <=65535
}
`,
    right: `// Overlay file (B) references basePort from A:
// B fails alone with UndefinedRef, yet A & B converges cleanly!
server: {
\thost: "gateway.internal"
\tport: basePort + 80
}
`,
  },
};

const SAMPLE_JSON_SCHEMA = `{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "title": "ServiceManifest",
  "type": "object",
  "additionalProperties": false,
  "required": ["name", "env", "endpoint", "tags"],
  "properties": {
    "name": {
      "type": "string",
      "minLength": 3,
      "maxLength": 64,
      "pattern": "^[a-z][a-z0-9-]*$"
    },
    "env": {
      "type": "string",
      "enum": ["dev", "staging", "prod"]
    },
    "replicas": {
      "type": "integer",
      "minimum": 1,
      "maximum": 64
    },
    "endpoint": {
      "$ref": "#/$defs/Endpoint"
    },
    "tags": {
      "type": "array",
      "minItems": 1,
      "maxItems": 8,
      "uniqueItems": true,
      "items": {
        "type": "string",
        "minLength": 1,
        "maxLength": 32,
        "pattern": "^[a-z0-9_-]+$"
      }
    }
  },
  "$defs": {
    "Endpoint": {
      "type": "object",
      "additionalProperties": false,
      "required": ["host", "port"],
      "properties": {
        "host": { "type": "string", "minLength": 1, "maxLength": 253 },
        "port": { "type": "integer", "minimum": 1, "maximum": 65535 },
        "tls": { "type": "boolean" }
      }
    }
  }
}`;

const SAMPLE_SCHEMA_DATA = `{
  "name": "orders-api",
  "env": "prod",
  "replicas": 4,
  "endpoint": {
    "host": "orders.internal",
    "port": 8443,
    "tls": true
  },
  "tags": ["payments", "tier-1"]
}`;

// ============================================================================
// Worker Lifecycle, Monotonic Request Tracking & Watchdog
// ============================================================================

const MAX_AUTO_WORKER_RETRIES = 2;
const WORKER_RETRY_BASE_MS = 500;

class PlaygroundWorkerClient {
  constructor(onStatusChange) {
    this.onStatusChange = onStatusChange;
    this.worker = null;
    this.ready = false;
    this.failed = false;
    this.lastError = "";
    this.consecutiveErrors = 0;
    this.retryTimer = null;
    this.nextId = 1;
    this.pending = new Map();
    this.panelLatestId = new Map();
    this.spawn();
  }

  spawn() {
    this.terminate("Worker restarted.");
    this.ready = false;
    this.failed = false;
    this.lastError = "";
    this.onStatusChange("idle", "Worker: Booting…");

    let w;
    try {
      w = new Worker("./worker.js", { type: "module" });
    } catch (err) {
      const message =
        err && err.message
          ? `Failed to start Web Worker: ${err.message}`
          : "Failed to start Web Worker (serve via HTTP with mooncue-playground.js built).";
      this.handleFatalWorkerError(message);
      return;
    }
    this.worker = w;

    w.addEventListener("message", (event) => {
      if (this.worker !== w) {
        return;
      }
      const msg = event.data;
      if (!msg || typeof msg !== "object") {
        return;
      }
      if (msg.type === "ready") {
        this.ready = true;
        this.failed = false;
        this.lastError = "";
        if (this.pending.size === 0) {
          this.onStatusChange("ok", "Worker: Ready");
        }
        return;
      }
      const entry = this.pending.get(msg.id);
      if (!entry) {
        return;
      }
      clearTimeout(entry.timer);
      this.pending.delete(msg.id);
      this.consecutiveErrors = 0;
      if (this.pending.size === 0) {
        this.onStatusChange("ok", "Worker: Ready");
      }
      const stale = this.panelLatestId.get(entry.panel) !== msg.id;
      entry.resolve({
        stale,
        cancelled: false,
        timedOut: false,
        interrupted: false,
        message: "",
        result: msg.result,
        durationMs: msg.durationMs,
      });
    });

    w.addEventListener("error", (event) => {
      if (this.worker !== w) {
        return;
      }
      if (event && typeof event.preventDefault === "function") {
        event.preventDefault();
      }
      const wasReady = this.ready;
      this.consecutiveErrors += 1;
      const detail = event && event.message ? event.message : "";
      const message = detail
        ? `Web Worker error: ${detail}`
        : "Failed to load MoonCUE Web Worker (verify bundle was built via scripts/build_playground.py and served over HTTP).";
      this.terminate(message, { isError: true });

      // Never auto-respawn if the worker failed before reaching ready (e.g.
      // missing mooncue-playground.js, file:// origin, or module load failure),
      // or once consecutive crashes exceed the bounded retry cap.
      if (!wasReady || this.consecutiveErrors > MAX_AUTO_WORKER_RETRIES) {
        this.handleFatalWorkerError(message);
        return;
      }

      const delayMs = WORKER_RETRY_BASE_MS * this.consecutiveErrors;
      this.onStatusChange(
        "err",
        `Worker: Error (retrying in ${delayMs}ms…)`,
      );
      this.retryTimer = setTimeout(() => {
        this.retryTimer = null;
        if (!this.worker && !this.failed) {
          this.spawn();
        }
      }, delayMs);
    });
  }

  handleFatalWorkerError(message) {
    this.worker = null;
    this.ready = false;
    this.failed = true;
    this.lastError = message;
    this.onStatusChange(
      "err",
      "Worker: Load Failed (click Cancel / Restart Worker)",
    );
  }

  terminate(
    reason,
    { isError = false, timedOut = false, timedOutId = null } = {},
  ) {
    if (this.retryTimer !== null) {
      clearTimeout(this.retryTimer);
      this.retryTimer = null;
    }
    if (this.worker) {
      this.worker.terminate();
      this.worker = null;
    }
    this.ready = false;
    for (const [entryId, entry] of this.pending) {
      clearTimeout(entry.timer);
      const stale = this.panelLatestId.get(entry.panel) !== entryId;
      const entryTimedOut =
        timedOut && (timedOutId === null || entryId === timedOutId);
      const entryInterrupted =
        timedOut && timedOutId !== null && entryId !== timedOutId;
      const entryCancelled = !isError && !entryTimedOut && !entryInterrupted;
      const entryMessage = entryInterrupted
        ? "Request interrupted by worker restart"
        : reason;
      entry.resolve({
        stale,
        cancelled: entryCancelled,
        timedOut: entryTimedOut,
        interrupted: entryInterrupted,
        message: entryMessage,
        result: {
          ok: false,
          errors: [
            {
              path: [],
              kind: entryTimedOut ? "ResourceLimit" : "InvalidOp",
              message: entryMessage,
              line: null,
              column: null,
            },
          ],
        },
        durationMs: 0,
      });
    }
    this.pending.clear();
  }

  restart(
    reason = "Evaluation cancelled; worker restarted.",
    { timedOut = false, timedOutId = null } = {},
  ) {
    this.consecutiveErrors = 0;
    this.failed = false;
    this.lastError = "";
    this.terminate(reason, { timedOut, timedOutId });
    this.spawn();
  }

  call(panel, action, payload, timeoutMs = WATCHDOG_TIMEOUT_MS) {
    if (this.failed) {
      const id = this.nextId++;
      this.panelLatestId.set(panel, id);
      const message =
        this.lastError ||
        "MoonCUE Web Worker failed to load. Click Cancel / Restart Worker to retry.";
      return Promise.resolve({
        stale: false,
        cancelled: false,
        timedOut: false,
        interrupted: false,
        message,
        result: {
          ok: false,
          errors: [
            {
              path: [],
              kind: "InvalidOp",
              message,
              line: null,
              column: null,
            },
          ],
        },
        durationMs: 0,
      });
    }
    if (!this.worker) {
      this.spawn();
      if (this.failed || !this.worker) {
        return this.call(panel, action, payload, timeoutMs);
      }
    }
    const id = this.nextId++;
    this.panelLatestId.set(panel, id);
    this.onStatusChange("running", "Worker: Running…");

    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        if (!this.pending.has(id)) {
          return;
        }
        this.restart(
          `Request timed out after ${timeoutMs}ms; worker was terminated and respawned.`,
          { timedOut: true, timedOutId: id },
        );
      }, timeoutMs);

      this.pending.set(id, { panel, resolve, timer });
      this.worker.postMessage({ id, action, payload });
    });
  }
}

// ============================================================================
// DOM Helpers
// ============================================================================

const $ = (id) => document.getElementById(id);

function setPill(el, kind, text) {
  el.className = `status-pill status-${kind}`;
  el.textContent = text;
}

function formatPath(path) {
  if (!Array.isArray(path) || path.length === 0) {
    return "<root>";
  }
  return path.join(".");
}

function formatMs(ms) {
  if (!Number.isFinite(ms)) {
    return "";
  }
  return ms < 1 ? `${ms.toFixed(2)} ms` : `${ms.toFixed(1)} ms`;
}

function renderErrorsTable(wrapEl, tbodyEl, errors, includeLoc = true) {
  tbodyEl.textContent = "";
  if (!Array.isArray(errors) || errors.length === 0) {
    wrapEl.classList.add("hidden");
    return;
  }
  wrapEl.classList.remove("hidden");
  for (const err of errors) {
    const tr = document.createElement("tr");

    const tdPath = document.createElement("td");
    const dot = document.createElement("div");
    dot.className = "cell-code";
    dot.textContent = formatPath(err.path);
    const raw = document.createElement("div");
    raw.className = "path-raw";
    raw.textContent = JSON.stringify(Array.isArray(err.path) ? err.path : []);
    tdPath.append(dot, raw);

    const tdKind = document.createElement("td");
    const badge = document.createElement("span");
    badge.className = "kind-badge";
    badge.textContent = String(err.kind || "Error");
    tdKind.appendChild(badge);

    tr.append(tdPath, tdKind);

    if (includeLoc) {
      const tdLoc = document.createElement("td");
      tdLoc.className = "cell-code";
      tdLoc.textContent =
        err.line != null && err.column != null ? `${err.line}:${err.column}` : "—";
      tr.appendChild(tdLoc);
    }

    const tdMsg = document.createElement("td");
    tdMsg.textContent = String(err.message || "");
    tr.appendChild(tdMsg);

    tbodyEl.appendChild(tr);
  }
}

function debounce(fn, delayMs) {
  let timer = null;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => fn(...args), delayMs);
  };
}

function makeStateBadge(state) {
  const pill = document.createElement("span");
  pill.className = `state-pill state-${state || "absent"}`;
  pill.textContent = state || "absent";
  return pill;
}

function copyText(text, btnEl) {
  if (!navigator.clipboard || !text) {
    return;
  }
  navigator.clipboard.writeText(text).then(() => {
    const orig = btnEl.textContent;
    btnEl.textContent = "Copied!";
    setTimeout(() => {
      btnEl.textContent = orig;
    }, 1000);
  }).catch(() => {});
}

// ============================================================================
// Application Controller
// ============================================================================

const workerStatusEl = $("worker-status");
const client = new PlaygroundWorkerClient((kind, label) => {
  setPill(workerStatusEl, kind, label);
});

// Monotonic per-editor revision counters incremented on every user input and
// every programmatic write/preset load so stale worker responses never
// overwrite newer editor contents.
const revs = {
  vetSchema: 0,
  vetData: 0,
  latticeLeft: 0,
  latticeRight: 0,
  jsonSchema: 0,
  cueSchema: 0,
  schemaDefName: 0,
};

function setEditorValue(revKey, el, value) {
  revs[revKey] += 1;
  el.value = value;
}

function timeoutErrors(resp) {
  if (
    resp &&
    resp.result &&
    Array.isArray(resp.result.errors) &&
    resp.result.errors.length > 0
  ) {
    return resp.result.errors;
  }
  return [
    {
      path: [],
      kind: "ResourceLimit",
      message: (resp && resp.message) || "Request timed out.",
      line: null,
      column: null,
    },
  ];
}

// ---- Navigation Tabs ----
const tabButtons = Array.from(document.querySelectorAll(".tab-btn"));
const panels = {
  vet: $("panel-vet"),
  lattice: $("panel-lattice"),
  schema: $("panel-schema"),
};

function switchView(viewName) {
  for (const btn of tabButtons) {
    const active = btn.dataset.view === viewName;
    btn.classList.toggle("active", active);
    btn.setAttribute("aria-selected", active ? "true" : "false");
  }
  for (const [name, el] of Object.entries(panels)) {
    el.classList.toggle("active", name === viewName);
  }
  if (viewName === "lattice" && !$("lattice-rows-body").childElementCount) {
    runLattice();
  }
}

for (const btn of tabButtons) {
  btn.addEventListener("click", () => switchView(btn.dataset.view));
}

$("btn-restart-worker").addEventListener("click", () => {
  client.restart("Worker cancelled and restarted by user.");
  setPill($("vet-status-pill"), "warn", "Restarted");
  setPill($("lattice-summary-pill"), "warn", "Restarted");
  setPill($("schema-status-pill"), "warn", "Restarted");
  setPill($("stress-status-pill"), "idle", "Idle");
});

// ---- View 1: Live vet & Export Workbench ----
const vetPresetEl = $("vet-preset");
const vetDataFmtEl = $("vet-data-format");
const vetDefNameEl = $("vet-def-name");
const vetExportFmtEl = $("vet-export-format");
const vetIndentEl = $("vet-indent");
const vetSchemaEl = $("vet-schema-editor");
const vetDataEl = $("vet-data-editor");
const vetDataHeadingEl = $("vet-data-heading");
const vetExprEl = $("vet-expr-input");
const vetStatusEl = $("vet-status-pill");
const vetTimingEl = $("vet-timing");
const vetErrorsWrapEl = $("vet-errors-wrap");
const vetErrorsBodyEl = $("vet-errors-body");
const vetOutputPreEl = $("vet-output-pre");
const vetCopyBtnEl = $("btn-vet-copy");

function setVetOutput(text) {
  const value = String(text || "");
  vetOutputPreEl.textContent = value;
  vetCopyBtnEl.disabled = !value;
}

function handleVetInterrupted(resp) {
  setPill(vetStatusEl, "warn", "Interrupted");
  vetTimingEl.textContent = "";
  setVetOutput("");
  renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, [
    {
      path: [],
      kind: "Interrupted",
      message:
        (resp && resp.message) ||
        "Request interrupted by worker restart; re-run to refresh output.",
      line: null,
      column: null,
    },
  ]);
}

function updateDataHeading() {
  vetDataHeadingEl.textContent = `Data Input (${vetDataFmtEl.value.toUpperCase()})`;
}

function loadVetPreset(key) {
  const p = VET_PRESETS[key] || VET_PRESETS.k8s;
  setEditorValue("vetSchema", vetSchemaEl, p.schema);
  setEditorValue("vetData", vetDataEl, p.validData);
  vetDataFmtEl.value = p.dataFormat;
  vetDefNameEl.value = p.defName;
  vetExprEl.value = "";
  updateDataHeading();
  runVet();
}

async function runVet() {
  setPill(vetStatusEl, "running", "Validating…");
  const vetResp = await client.call("vet", "vet_data", {
    schema: vetSchemaEl.value,
    data: vetDataEl.value,
    dataFormat: vetDataFmtEl.value,
    defName: vetDefNameEl.value,
  });
  if (vetResp.stale) {
    return;
  }
  if (vetResp.timedOut) {
    setPill(vetStatusEl, "err", "Timed Out");
    vetTimingEl.textContent = "";
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, timeoutErrors(vetResp));
    setVetOutput("");
    return;
  }
  if (vetResp.interrupted) {
    handleVetInterrupted(vetResp);
    return;
  }
  if (vetResp.cancelled) {
    setPill(vetStatusEl, "warn", "Cancelled");
    vetTimingEl.textContent = "";
    setVetOutput("");
    return;
  }

  let totalMs = vetResp.durationMs;
  const res = vetResp.result;
  if (!res || !res.ok) {
    setPill(vetStatusEl, "err", `FAIL (${(res && res.errors ? res.errors.length : 1)} err)`);
    vetTimingEl.textContent = formatMs(totalMs);
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, res ? res.errors : []);
    setVetOutput("");
    return;
  }

  const exprText = vetExprEl.value.trim();
  const outFmt = vetExportFmtEl.value;
  const indent = Number(vetIndentEl.value);

  if (exprText) {
    const evalResp = await client.call("vet", "eval_cue", {
      source: res.cue,
      expr: exprText,
      concrete: true,
    });
    if (evalResp.stale) {
      return;
    }
    if (evalResp.timedOut) {
      setPill(vetStatusEl, "err", "Timed Out");
      vetTimingEl.textContent = "";
      renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, timeoutErrors(evalResp));
      setVetOutput("");
      return;
    }
    if (evalResp.interrupted) {
      handleVetInterrupted(evalResp);
      return;
    }
    if (evalResp.cancelled) {
      setPill(vetStatusEl, "warn", "Cancelled");
      vetTimingEl.textContent = "";
      setVetOutput("");
      return;
    }
    totalMs += evalResp.durationMs;
    const evalRes = evalResp.result;
    if (!evalRes || !evalRes.ok) {
      setPill(vetStatusEl, "err", "Expr Error");
      vetTimingEl.textContent = formatMs(totalMs);
      renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, evalRes ? evalRes.errors : []);
      setVetOutput("");
      return;
    }
    setPill(vetStatusEl, "ok", "PASS (-e)");
    vetTimingEl.textContent = formatMs(totalMs);
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, []);
    setVetOutput(evalRes.output);
    return;
  }

  if (outFmt === "cue") {
    setPill(vetStatusEl, "ok", "PASS");
    vetTimingEl.textContent = formatMs(totalMs);
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, []);
    setVetOutput(res.cue);
    return;
  }

  if (outFmt === "json" && indent === 2) {
    setPill(vetStatusEl, "ok", "PASS");
    vetTimingEl.textContent = formatMs(totalMs);
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, []);
    setVetOutput(res.json);
    return;
  }

  const expResp = await client.call("vet", "export_cue", {
    source: res.cue,
    outFormat: outFmt,
    indent,
  });
  if (expResp.stale) {
    return;
  }
  if (expResp.timedOut) {
    setPill(vetStatusEl, "err", "Timed Out");
    vetTimingEl.textContent = "";
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, timeoutErrors(expResp));
    setVetOutput("");
    return;
  }
  if (expResp.interrupted) {
    handleVetInterrupted(expResp);
    return;
  }
  if (expResp.cancelled) {
    setPill(vetStatusEl, "warn", "Cancelled");
    vetTimingEl.textContent = "";
    setVetOutput("");
    return;
  }
  totalMs += expResp.durationMs;
  const expRes = expResp.result;
  if (!expRes || !expRes.ok) {
    setPill(vetStatusEl, "err", "Export Error");
    vetTimingEl.textContent = formatMs(totalMs);
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, expRes ? expRes.errors : []);
    setVetOutput("");
    return;
  }

  setPill(vetStatusEl, "ok", "PASS");
  vetTimingEl.textContent = formatMs(totalMs);
  renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, []);
  setVetOutput(expRes.output);
}

const debouncedRunVet = debounce(runVet, DEBOUNCE_MS);

vetPresetEl.addEventListener("change", () => loadVetPreset(vetPresetEl.value));
$("btn-vet-reset").addEventListener("click", () => loadVetPreset(vetPresetEl.value));
$("btn-vet-break").addEventListener("click", () => {
  const p = VET_PRESETS[vetPresetEl.value] || VET_PRESETS.k8s;
  setEditorValue("vetData", vetDataEl, p.invalidData);
  runVet();
});
$("btn-vet-run").addEventListener("click", () => runVet());
$("btn-vet-format").addEventListener("click", async () => {
  const startRev = revs.vetSchema;
  const resp = await client.call("vet-fmt", "format_cue", {
    source: vetSchemaEl.value,
  });
  if (resp.stale) {
    return;
  }
  if (resp.timedOut) {
    setPill(vetStatusEl, "err", "Format Timed Out");
    vetTimingEl.textContent = "";
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, timeoutErrors(resp));
    return;
  }
  if (resp.interrupted) {
    handleVetInterrupted(resp);
    return;
  }
  if (resp.cancelled || revs.vetSchema !== startRev) {
    return;
  }
  if (resp.result && resp.result.ok) {
    setEditorValue("vetSchema", vetSchemaEl, resp.result.output);
    runVet();
  } else if (resp.result) {
    setPill(vetStatusEl, "err", "Format Error");
    renderErrorsTable(vetErrorsWrapEl, vetErrorsBodyEl, resp.result.errors);
  }
});
vetCopyBtnEl.addEventListener("click", () => {
  if (vetCopyBtnEl.disabled || !vetOutputPreEl.textContent) {
    return;
  }
  copyText(vetOutputPreEl.textContent, vetCopyBtnEl);
});

vetSchemaEl.addEventListener("input", () => {
  revs.vetSchema += 1;
  debouncedRunVet();
});
vetDataEl.addEventListener("input", () => {
  revs.vetData += 1;
  debouncedRunVet();
});
vetDefNameEl.addEventListener("input", debouncedRunVet);
vetExprEl.addEventListener("input", debouncedRunVet);
vetDataFmtEl.addEventListener("change", () => {
  updateDataHeading();
  runVet();
});
vetExportFmtEl.addEventListener("change", () => runVet());
vetIndentEl.addEventListener("change", () => runVet());

// ---- View 2: Lattice Convergence Inspector ----
const latticePresetEl = $("lattice-preset");
const latticeLeftEl = $("lattice-left-editor");
const latticeRightEl = $("lattice-right-editor");
const latticeLeftBadgeEl = $("lattice-left-badge");
const latticeRightBadgeEl = $("lattice-right-badge");
const latticeSummaryPillEl = $("lattice-summary-pill");
const latticeTimingEl = $("lattice-timing");
const latticeSideNotesEl = $("lattice-side-notes");
const latticeRowsBodyEl = $("lattice-rows-body");
const latticeUnifiedPreEl = $("lattice-unified-pre");
const latticeErrorsWrapEl = $("lattice-errors-wrap");
const latticeErrorsBodyEl = $("lattice-errors-body");
const latticeCopyBtnEl = $("btn-lattice-copy");

function setLatticeUnifiedOutput(text) {
  const value = String(text || "");
  latticeUnifiedPreEl.textContent = value;
  latticeCopyBtnEl.disabled = !value;
}

function handleLatticeInterrupted(resp) {
  setPill(latticeSummaryPillEl, "warn", "Interrupted");
  setPill(latticeLeftBadgeEl, "warn", "A: Interrupted");
  setPill(latticeRightBadgeEl, "warn", "B: Interrupted");
  latticeTimingEl.textContent = "";
  latticeSideNotesEl.textContent = "";
  latticeSideNotesEl.classList.add("hidden");
  latticeRowsBodyEl.textContent = "";
  setLatticeUnifiedOutput("");
  renderErrorsTable(
    latticeErrorsWrapEl,
    latticeErrorsBodyEl,
    [
      {
        path: [],
        kind: "Interrupted",
        message:
          (resp && resp.message) ||
          "Request interrupted by worker restart; re-run to refresh output.",
        line: null,
        column: null,
      },
    ],
    false,
  );
}

function loadLatticePreset(key) {
  const p = LATTICE_PRESETS[key] || LATTICE_PRESETS.overlay;
  setEditorValue("latticeLeft", latticeLeftEl, p.left);
  setEditorValue("latticeRight", latticeRightEl, p.right);
  runLattice();
}

function makeLatticeCell(valueText, state, errors) {
  const td = document.createElement("td");
  const wrap = document.createElement("div");
  wrap.className = "cell-stack";

  const pillRow = document.createElement("div");
  pillRow.appendChild(makeStateBadge(state));
  wrap.appendChild(pillRow);

  const code = document.createElement("div");
  code.className = "cell-code";
  code.textContent = state === "absent" ? "—" : valueText;
  wrap.appendChild(code);

  if (Array.isArray(errors) && errors.length > 0) {
    for (const err of errors) {
      const note = document.createElement("div");
      note.className = "path-raw";
      note.style.color = "#ff7b72";
      note.textContent = `${err.kind}: ${err.message}`;
      wrap.appendChild(note);
    }
  }

  td.appendChild(wrap);
  return td;
}

async function runLattice() {
  setPill(latticeSummaryPillEl, "running", "Inspecting…");
  const resp = await client.call("lattice", "inspect_lattice", {
    left: latticeLeftEl.value,
    right: latticeRightEl.value,
  });
  if (resp.stale) {
    return;
  }
  if (resp.timedOut) {
    setPill(latticeSummaryPillEl, "err", "Timed Out");
    latticeTimingEl.textContent = "";
    latticeSideNotesEl.textContent = "";
    latticeSideNotesEl.classList.add("hidden");
    latticeRowsBodyEl.textContent = "";
    renderErrorsTable(
      latticeErrorsWrapEl,
      latticeErrorsBodyEl,
      timeoutErrors(resp),
      false,
    );
    setLatticeUnifiedOutput("");
    return;
  }
  if (resp.interrupted) {
    handleLatticeInterrupted(resp);
    return;
  }
  if (resp.cancelled) {
    setPill(latticeSummaryPillEl, "warn", "Cancelled");
    latticeTimingEl.textContent = "";
    latticeSideNotesEl.textContent = "";
    latticeSideNotesEl.classList.add("hidden");
    latticeRowsBodyEl.textContent = "";
    setLatticeUnifiedOutput("");
    return;
  }
  latticeTimingEl.textContent = formatMs(resp.durationMs);
  const res = resp.result;
  if (!res) {
    return;
  }

  const leftErrs = Array.isArray(res.left_errors) ? res.left_errors : [];
  const rightErrs = Array.isArray(res.right_errors) ? res.right_errors : [];
  const unifiedErrs = Array.isArray(res.unified_errors)
    ? res.unified_errors
    : Array.isArray(res.errors)
      ? res.errors
      : [];

  setPill(
    latticeLeftBadgeEl,
    leftErrs.length === 0 ? "ok" : "warn",
    leftErrs.length === 0 ? "A: OK" : `A alone: ${leftErrs.length} err`,
  );
  setPill(
    latticeRightBadgeEl,
    rightErrs.length === 0 ? "ok" : "warn",
    rightErrs.length === 0 ? "B: OK" : `B alone: ${rightErrs.length} err`,
  );

  const notes = [];
  if (res.unified_ok && (leftErrs.length > 0 || rightErrs.length > 0)) {
    notes.push(
      `Cross-file resolution succeeded: A & B unified cleanly even though ${leftErrs.length > 0 ? "Config A" : ""}${leftErrs.length > 0 && rightErrs.length > 0 ? " and " : ""}${rightErrs.length > 0 ? "Config B" : ""} had standalone error(s).`,
    );
  }
  if (notes.length > 0) {
    latticeSideNotesEl.textContent = notes.join(" ");
    latticeSideNotesEl.classList.remove("hidden");
  } else {
    latticeSideNotesEl.classList.add("hidden");
  }

  const rows = Array.isArray(res.rows) ? res.rows : [];
  let concreteCount = 0;
  let conflictCount = 0;
  latticeRowsBodyEl.textContent = "";

  for (const row of rows) {
    if (row.converged) {
      concreteCount += 1;
    }
    if (row.unified_state === "conflict") {
      conflictCount += 1;
    }
    const tr = document.createElement("tr");
    if (row.unified_state === "conflict") {
      tr.className = "row-conflict";
    } else if (row.converged) {
      tr.className = "row-converged";
    }

    const tdPath = document.createElement("td");
    const dot = document.createElement("div");
    dot.className = "cell-code";
    dot.textContent = formatPath(row.path);
    const raw = document.createElement("div");
    raw.className = "path-raw";
    raw.textContent = JSON.stringify(Array.isArray(row.path) ? row.path : []);
    tdPath.append(dot, raw);

    tr.append(
      tdPath,
      makeLatticeCell(row.left, row.left_state, null),
      makeLatticeCell(row.right, row.right_state, null),
      makeLatticeCell(row.unified, row.unified_state, row.errors),
    );
    latticeRowsBodyEl.appendChild(tr);
  }

  if (!res.ok) {
    setPill(latticeSummaryPillEl, "err", "Limit / Error");
  } else if (!res.unified_ok) {
    setPill(
      latticeSummaryPillEl,
      "err",
      `CONFLICT (${conflictCount || unifiedErrs.length})`,
    );
  } else {
    setPill(
      latticeSummaryPillEl,
      "ok",
      `${concreteCount}/${rows.length} concrete`,
    );
  }

  renderErrorsTable(latticeErrorsWrapEl, latticeErrorsBodyEl, unifiedErrs, false);
  setLatticeUnifiedOutput(res.unified_output || "");
}

const debouncedRunLattice = debounce(runLattice, DEBOUNCE_MS);

latticePresetEl.addEventListener("change", () =>
  loadLatticePreset(latticePresetEl.value),
);
$("btn-lattice-run").addEventListener("click", () => runLattice());
latticeLeftEl.addEventListener("input", () => {
  revs.latticeLeft += 1;
  debouncedRunLattice();
});
latticeRightEl.addEventListener("input", () => {
  revs.latticeRight += 1;
  debouncedRunLattice();
});

async function formatLatticeSide(sideEl, panelKey, revKey) {
  const startRev = revs[revKey];
  const resp = await client.call(panelKey, "format_cue", {
    source: sideEl.value,
  });
  if (resp.stale) {
    return;
  }
  if (resp.timedOut) {
    setPill(latticeSummaryPillEl, "err", "Format Timed Out");
    latticeTimingEl.textContent = "";
    renderErrorsTable(
      latticeErrorsWrapEl,
      latticeErrorsBodyEl,
      timeoutErrors(resp),
      false,
    );
    return;
  }
  if (resp.interrupted) {
    handleLatticeInterrupted(resp);
    return;
  }
  if (resp.cancelled || revs[revKey] !== startRev) {
    return;
  }
  if (resp.result && resp.result.ok) {
    setEditorValue(revKey, sideEl, resp.result.output);
    runLattice();
  } else if (resp.result) {
    setPill(latticeSummaryPillEl, "err", "Format Error");
    renderErrorsTable(
      latticeErrorsWrapEl,
      latticeErrorsBodyEl,
      resp.result.errors,
      false,
    );
  }
}

$("btn-lattice-fmt-left").addEventListener("click", () =>
  formatLatticeSide(latticeLeftEl, "lattice-fmt-left", "latticeLeft"),
);
$("btn-lattice-fmt-right").addEventListener("click", () =>
  formatLatticeSide(latticeRightEl, "lattice-fmt-right", "latticeRight"),
);
latticeCopyBtnEl.addEventListener("click", () => {
  if (latticeCopyBtnEl.disabled || !latticeUnifiedPreEl.textContent) {
    return;
  }
  copyText(latticeUnifiedPreEl.textContent, latticeCopyBtnEl);
});

// ---- View 3: JSON Schema <-> CUE & Guardrail Stress Lab ----
const schemaDefNameEl = $("schema-def-name");
const schemaJsonEl = $("schema-json-editor");
const schemaCueEl = $("schema-cue-editor");
const schemaStatusEl = $("schema-status-pill");
const schemaTimingEl = $("schema-timing");
const schemaErrorsWrapEl = $("schema-errors-wrap");
const schemaErrorsBodyEl = $("schema-errors-body");

schemaDefNameEl.addEventListener("input", () => {
  revs.schemaDefName += 1;
});
schemaJsonEl.addEventListener("input", () => {
  revs.jsonSchema += 1;
});
schemaCueEl.addEventListener("input", () => {
  revs.cueSchema += 1;
});

async function runImportJsonSchema() {
  const srcRev = revs.jsonSchema;
  const dstRev = revs.cueSchema;
  const defRev = revs.schemaDefName;
  const rawDefName = schemaDefNameEl.value;
  setPill(schemaStatusEl, "running", "Importing…");
  const resp = await client.call("schema", "import_json_schema", {
    schemaJson: schemaJsonEl.value,
    defName: rawDefName || "#Schema",
  });
  if (resp.stale) {
    return;
  }
  if (resp.timedOut) {
    setPill(schemaStatusEl, "err", "Import Timed Out");
    schemaTimingEl.textContent = "";
    renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, timeoutErrors(resp));
    return;
  }
  if (resp.interrupted) {
    setPill(schemaStatusEl, "warn", "Interrupted");
    schemaTimingEl.textContent = "";
    return;
  }
  if (resp.cancelled) {
    setPill(schemaStatusEl, "warn", "Cancelled");
    schemaTimingEl.textContent = "";
    return;
  }
  if (
    revs.jsonSchema !== srcRev ||
    revs.cueSchema !== dstRev ||
    revs.schemaDefName !== defRev ||
    schemaDefNameEl.value !== rawDefName
  ) {
    setPill(schemaStatusEl, "warn", "Stale (discarded)");
    return;
  }
  schemaTimingEl.textContent = formatMs(resp.durationMs);
  const res = resp.result;
  if (!res || !res.ok) {
    setPill(schemaStatusEl, "err", "Import Failed");
    renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, res ? res.errors : []);
    return;
  }
  setPill(schemaStatusEl, "ok", "Imported → CUE");
  renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, []);
  setEditorValue("cueSchema", schemaCueEl, res.cue);
}

async function runExportJsonSchema() {
  const srcRev = revs.cueSchema;
  const dstRev = revs.jsonSchema;
  const defRev = revs.schemaDefName;
  const rawDefName = schemaDefNameEl.value;
  setPill(schemaStatusEl, "running", "Exporting…");
  const resp = await client.call("schema", "export_json_schema", {
    cueSource: schemaCueEl.value,
    defName: rawDefName,
  });
  if (resp.stale) {
    return;
  }
  if (resp.timedOut) {
    setPill(schemaStatusEl, "err", "Export Timed Out");
    schemaTimingEl.textContent = "";
    renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, timeoutErrors(resp));
    return;
  }
  if (resp.interrupted) {
    setPill(schemaStatusEl, "warn", "Interrupted");
    schemaTimingEl.textContent = "";
    return;
  }
  if (resp.cancelled) {
    setPill(schemaStatusEl, "warn", "Cancelled");
    schemaTimingEl.textContent = "";
    return;
  }
  if (
    revs.cueSchema !== srcRev ||
    revs.jsonSchema !== dstRev ||
    revs.schemaDefName !== defRev ||
    schemaDefNameEl.value !== rawDefName
  ) {
    setPill(schemaStatusEl, "warn", "Stale (discarded)");
    return;
  }
  schemaTimingEl.textContent = formatMs(resp.durationMs);
  const res = resp.result;
  if (!res || !res.ok) {
    setPill(schemaStatusEl, "err", "Export Failed");
    renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, res ? res.errors : []);
    return;
  }
  setPill(schemaStatusEl, "ok", "Exported → Schema");
  renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, []);
  setEditorValue("jsonSchema", schemaJsonEl, res.schema);
}

$("btn-import-schema").addEventListener("click", () => runImportJsonSchema());
$("btn-export-schema").addEventListener("click", () => runExportJsonSchema());
$("btn-schema-sample").addEventListener("click", () => {
  setEditorValue("schemaDefName", schemaDefNameEl, "#ServiceManifest");
  setEditorValue("jsonSchema", schemaJsonEl, SAMPLE_JSON_SCHEMA);
  runImportJsonSchema();
});
$("btn-schema-fmt-cue").addEventListener("click", async () => {
  const startRev = revs.cueSchema;
  const resp = await client.call("schema-fmt", "format_cue", {
    source: schemaCueEl.value,
  });
  if (resp.stale) {
    return;
  }
  if (resp.timedOut) {
    setPill(schemaStatusEl, "err", "Format Timed Out");
    schemaTimingEl.textContent = "";
    renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, timeoutErrors(resp));
    return;
  }
  if (resp.interrupted) {
    setPill(schemaStatusEl, "warn", "Interrupted");
    schemaTimingEl.textContent = "";
    return;
  }
  if (resp.cancelled || revs.cueSchema !== startRev) {
    return;
  }
  if (resp.result && resp.result.ok) {
    setEditorValue("cueSchema", schemaCueEl, resp.result.output);
  } else if (resp.result) {
    setPill(schemaStatusEl, "err", "Format Error");
    renderErrorsTable(schemaErrorsWrapEl, schemaErrorsBodyEl, resp.result.errors);
  }
});

$("btn-load-into-vet").addEventListener("click", () => {
  if (!schemaCueEl.value.trim()) {
    return;
  }
  const def = schemaDefNameEl.value.trim() || "#Schema";
  setEditorValue("vetSchema", vetSchemaEl, schemaCueEl.value);
  vetDefNameEl.value = def;
  vetDataFmtEl.value = "json";
  setEditorValue(
    "vetData",
    vetDataEl,
    def === "#ServiceManifest" ? SAMPLE_SCHEMA_DATA : "{\n  \n}",
  );
  vetExprEl.value = "";
  updateDataHeading();
  switchView("vet");
  runVet();
});

// ---- Guardrail Stress Lab ----
const stressStatusEl = $("stress-status-pill");
const stressPresetNameEl = $("stress-preset-name");
const stressGuardrailEl = $("stress-guardrail");
const stressErrorKindEl = $("stress-error-kind");
const stressElapsedEl = $("stress-elapsed");
const stressMessageEl = $("stress-message");
const stressRecoveryEl = $("stress-recovery");
const stressSourcePreEl = $("stress-source-pre");

async function runStressPreset(presetName) {
  setPill(stressStatusEl, "running", `Running ${presetName}…`);
  stressPresetNameEl.textContent = presetName;
  stressGuardrailEl.textContent = "Running…";
  stressErrorKindEl.textContent = "—";
  stressElapsedEl.textContent = "—";
  stressMessageEl.textContent = "Executing inside isolated Web Worker…";
  stressRecoveryEl.textContent = "Pending…";

  const resp = await client.call("stress", "stress_preset", {
    preset: presetName,
  });
  if (resp.stale) {
    return;
  }
  if (resp.timedOut) {
    setPill(stressStatusEl, "err", "Timed Out");
    stressGuardrailEl.textContent = "FAIL — Watchdog Timeout";
    stressErrorKindEl.textContent = "ResourceLimit";
    stressElapsedEl.textContent = "—";
    stressMessageEl.textContent =
      resp.message || "Request timed out; worker was terminated and respawned.";
    stressRecoveryEl.textContent = "Worker respawned after timeout";
    return;
  }
  if (resp.interrupted) {
    setPill(stressStatusEl, "warn", "Interrupted");
    stressGuardrailEl.textContent = "Interrupted by worker restart";
    stressErrorKindEl.textContent = "—";
    stressElapsedEl.textContent = "—";
    stressMessageEl.textContent =
      resp.message || "Request interrupted by worker restart";
    stressRecoveryEl.textContent = "Worker restarted";
    return;
  }
  if (resp.cancelled) {
    setPill(stressStatusEl, "warn", "Cancelled");
    stressGuardrailEl.textContent = "Cancelled";
    stressRecoveryEl.textContent = "—";
    return;
  }

  const res = resp.result || {};
  const firstErr =
    Array.isArray(res.errors) && res.errors.length > 0 ? res.errors[0] : null;

  stressPresetNameEl.textContent = String(res.preset || presetName);
  stressElapsedEl.textContent = formatMs(resp.durationMs);
  stressSourcePreEl.textContent = String(res.source || "");

  if (res.guardrail_triggered) {
    setPill(stressStatusEl, "ok", "Guardrail Triggered");
    stressGuardrailEl.textContent = "PASS — Fail-Closed Guardrail Triggered";
  } else {
    setPill(stressStatusEl, "err", "Unexpected");
    stressGuardrailEl.textContent = "Guardrail did not trigger";
  }

  stressErrorKindEl.textContent = firstErr ? String(firstErr.kind) : "none";
  stressMessageEl.textContent = firstErr
    ? `${formatPath(firstErr.path)}: ${firstErr.message}`
    : "No diagnostic reported.";

  // Immediately verify worker & evaluator recover cleanly on a valid input
  const sanity = await client.call("stress-recovery", "eval_cue", {
    source: 'recovered: true\nanswer: 40 + 2',
    expr: "",
    concrete: true,
  });
  if (sanity.stale) {
    return;
  }
  if (sanity.timedOut) {
    stressRecoveryEl.textContent = "Recovery check timed out";
  } else if (sanity.interrupted) {
    stressRecoveryEl.textContent = "Interrupted by worker restart";
  } else if (sanity.cancelled) {
    stressRecoveryEl.textContent = "Cancelled";
  } else if (sanity.result && sanity.result.ok) {
    stressRecoveryEl.textContent = `OK (${formatMs(sanity.durationMs)}) — Engine healthy & responsive`;
  } else {
    stressRecoveryEl.textContent = "Recovery check failed";
  }
}

for (const btn of document.querySelectorAll("[data-stress]")) {
  btn.addEventListener("click", () => runStressPreset(btn.dataset.stress));
}

// Lightweight main-thread responsiveness heartbeat
const heartbeatEl = $("ui-heartbeat");
let frameCount = 0;
let lastBeatUpdate = 0;
function tickHeartbeat(ts) {
  frameCount += 1;
  if (ts - lastBeatUpdate >= 500) {
    lastBeatUpdate = ts;
    heartbeatEl.textContent = `UI Thread Live (frame #${frameCount})`;
  }
  requestAnimationFrame(tickHeartbeat);
}
requestAnimationFrame(tickHeartbeat);

// ---- Initial Boot ----
setEditorValue("jsonSchema", schemaJsonEl, SAMPLE_JSON_SCHEMA);
loadVetPreset("k8s");
loadLatticePreset("overlay");
runImportJsonSchema();
