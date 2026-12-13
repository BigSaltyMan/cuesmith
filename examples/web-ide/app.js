const WATCHDOG_TIMEOUT_MS = 8000;
const DEBOUNCE_MS = 180;

// ============================================================================
// Curated Presets
// ============================================================================

const IDE_PRESETS = {
  multi_pkg: {
    defaultPath: "/workspace/app/main.cue",
    files: [
      {
        path: "/workspace/cue.mod/module.cue",
        content: `module: "example.com/studio@v0"
language: {
\tversion: "v0.9.0"
}
`,
      },
      {
        path: "/workspace/schema/service.cue",
        content: `package schema

// #Port constrains a valid TCP service port.
#Port: int & >=1 & <=65535

// #Service defines the base schema for platform microservices.
#Service: {
\tname:     string
\tport:     #Port
\treplicas: int & >=1 & <=50
\tproto:    "http" | "https" | *"https"
\ttls?: {
\t\tenabled: bool
\t\tcert?:   string
\t}
}
`,
      },
      {
        path: "/workspace/defaults/prod.cue",
        content: `package defaults

import "example.com/studio/schema"

// #ProdService specializes schema.#Service with production defaults.
#ProdService: schema.#Service & {
\tport:     *8443 | schema.#Port
\treplicas: *3 | int & >=2
\tproto:    "https"
}
`,
      },
      {
        path: "/workspace/app/main.cue",
        content: `package app

import (
\t"example.com/studio/schema"
\t"example.com/studio/defaults"
)

// prod defines the concrete production gateway configuration.
prod: defaults.#ProdService & schema.#Service & {
\tname:     "checkout-api"
\tport:     8443
\treplicas: 4
\ttls: {
\t\tenabled: true
\t\tcert:    "/etc/certs/checkout.pem"
\t}
}
`,
      },
    ],
  },

  trim_redundant: {
    defaultPath: "/workspace/app/main.cue",
    files: [
      {
        path: "/workspace/cue.mod/module.cue",
        content: `module: "example.com/studio@v0"
language: {
\tversion: "v0.9.0"
}
`,
      },
      {
        path: "/workspace/schema/service.cue",
        content: `package schema

// #Port constrains a valid TCP service port.
#Port: int & >=1 & <=65535

// #Service defines the base schema with default port and protocol.
#Service: {
\tname:     string
\tport:     *8080 | #Port
\treplicas: *2 | int & >=1
\tproto:    "https"
}
`,
      },
      {
        path: "/workspace/defaults/prod.cue",
        content: `package defaults

import "example.com/studio/schema"

// #ProdService specializes schema.#Service with production defaults.
#ProdService: schema.#Service & {
\tport:     *8080 | schema.#Port
\treplicas: *3 | int & >=2
}
`,
      },
      {
        path: "/workspace/app/main.cue",
        content: `package app

import "example.com/studio/defaults"

// Redundant explicit fields (port, replicas, proto) can be trimmed with equivalence proof.
prod: defaults.#ProdService & {
\tname:     "payments-api"
\tport:     8080
\treplicas: 3
\tproto:    "https"
}
`,
      },
    ],
  },

  broken_diag: {
    defaultPath: "/workspace/app/main.cue",
    files: [
      {
        path: "/workspace/cue.mod/module.cue",
        content: `module: "example.com/studio@v0"
language: {
\tversion: "v0.9.0"
}
`,
      },
      {
        path: "/workspace/schema/service.cue",
        content: `package schema

// #Port constrains a valid TCP service port.
#Port: int & >=1 & <=65535

// #Service defines the platform service contract.
#Service: {
\tname:     string
\tport:     #Port
\treplicas: int & >=1 & <=50
\tproto:    "http" | "https" | *"https"
}
`,
      },
      {
        path: "/workspace/app/main.cue",
        content: `package app

import "example.com/studio/schema"

// Put cursor on #Service for Hover / Definition, or fix port & replicas below:
broken: schema.#Service & {
\tname:     "broken-svc"
\tport:     70000
\treplicas: 0
}
`,
      },
    ],
  },
};

const COMPAT_PRESETS = {
  openapi_breaking: {
    oldFormat: "openapi",
    newFormat: "openapi",
    defName: "",
    oldSource: `openapi: "3.0.3"
info:
  title: Order Service API
  version: "1.0.0"
paths: {}
components:
  schemas:
    Money:
      type: object
      additionalProperties: false
      required:
        - amount
        - currency
      properties:
        amount:
          type: number
          minimum: 0
          exclusiveMinimum: true
        currency:
          type: string
          enum:
            - USD
            - EUR
    Order:
      type: object
      additionalProperties: false
      required:
        - id
        - status
        - total
      properties:
        id:
          type: string
          pattern: "^ord-[a-z0-9]{6,24}$"
        status:
          type: string
          enum:
            - PENDING
            - CONFIRMED
            - SHIPPED
        total:
          $ref: "#/components/schemas/Money"
        quantity:
          type: integer
          minimum: 1
          maximum: 100
        legacyId:
          type: string
`,
    newSource: `openapi: "3.0.3"
info:
  title: Order Service API
  version: "2.0.0"
paths: {}
components:
  schemas:
    Money:
      type: object
      additionalProperties: false
      required:
        - amount
        - currency
      properties:
        amount:
          type: number
          minimum: 0
          exclusiveMinimum: true
        currency:
          type: string
          enum:
            - USD
            - EUR
            - GBP
    Order:
      type: object
      additionalProperties: false
      required:
        - id
        - status
        - currency
        - total
      properties:
        id:
          type: string
          pattern: "^ord-[a-z0-9]{6,24}$"
        status:
          type: string
          enum:
            - CONFIRMED
            - SHIPPED
        currency:
          type: string
          enum:
            - USD
            - EUR
            - GBP
        total:
          $ref: "#/components/schemas/Money"
        quantity:
          type: integer
          minimum: 2
          maximum: 100
        notes:
          type: string
          maxLength: 500
`,
  },

  cue_evolution: {
    oldFormat: "cue",
    newFormat: "cue",
    defName: "#Deployment",
    oldSource: `#Deployment: close({
\tname: string & =~"^[a-z][a-z0-9-]{1,62}$"
\treplicas: int & >=1 & <=50
\tregion: "us-east-1" | "eu-west-1"
\ttimeout: *30 | int & >=1 & <=300
})
`,
    newSource: `#Deployment: close({
\tname: string & =~"^[a-z][a-z0-9-]{1,62}$"
\treplicas: int & >=2 & <=50
\tregion: "us-east-1" | "eu-west-1" | "ap-southeast-1"
\ttimeout: *60 | int & >=1 & <=300
\towner: string
\tdryRun?: bool
})
`,
  },

  jsonschema_compat: {
    oldFormat: "json-schema",
    newFormat: "json-schema",
    defName: "",
    oldSource: `{
  "title": "ServiceConfig",
  "type": "object",
  "additionalProperties": false,
  "required": ["name", "env"],
  "properties": {
    "name": {
      "type": "string",
      "minLength": 3,
      "maxLength": 32
    },
    "env": {
      "type": "string",
      "enum": ["dev", "prod"]
    },
    "replicas": {
      "type": "integer",
      "minimum": 2,
      "maximum": 20
    }
  }
}`,
    newSource: `{
  "title": "ServiceConfig",
  "type": "object",
  "additionalProperties": false,
  "required": ["name", "env"],
  "properties": {
    "name": {
      "type": "string",
      "minLength": 3,
      "maxLength": 64
    },
    "env": {
      "type": "string",
      "enum": ["dev", "staging", "prod"]
    },
    "replicas": {
      "type": "integer",
      "minimum": 1,
      "maximum": 50
    },
    "region": {
      "type": "string"
    }
  }
}`,
  },
};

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

  decimal: {
    left: `// Arbitrary-precision base-10 Decimal (never collapses via IEEE-754 Double)
import "math"

rate:     1.00000000000000001
bigFloat: 9007199254740993.0
sumEq:    (0.1 + 0.2) == 0.3
price:    math.MultipleOf(0.01) & 10000000000000000.01
`,
    right: `// Different at 17th fractional digit / > 2^53: detects exact ValueConflict
rate:     1.00000000000000002
bigFloat: 9007199254740992.0
sumEq:    true
price:    10000000000000000.01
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

const SAMPLE_PAYMENT_SCHEMA = `{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "title": "PaymentDependentConditional",
  "type": "object",
  "properties": {
    "country": { "type": "string" },
    "postal_code": { "type": "string" },
    "credit_card": { "type": ["string", "null"] },
    "billing_address": { "type": "string" }
  },
  "required": ["country", "postal_code"],
  "dependentRequired": {
    "credit_card": ["billing_address"]
  },
  "if": { "properties": { "country": { "const": "US" } } },
  "then": { "properties": { "postal_code": { "pattern": "^[0-9]{5}$" } } },
  "else": { "properties": { "postal_code": { "pattern": "^[A-Z][0-9][A-Z]$" } } }
}`;

const SAMPLE_PAYMENT_DATA = `{
  "country": "US",
  "postal_code": "94043",
  "credit_card": null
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
          : "Failed to start Web Worker (serve via HTTP with cuesmith-studio.js built).";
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
        : "Failed to load CueSmith Web Worker (verify bundle was built via scripts/build_studio.py and served over HTTP).";
      this.terminate(message, { isError: true });

      // Never auto-respawn if the worker failed before reaching ready (e.g.
      // missing cuesmith-studio.js, file:// origin, or module load failure),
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
        "CueSmith Web Worker failed to load. Click Cancel / Restart Worker to retry.";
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
  const wrapped = (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => {
      timer = null;
      fn(...args);
    }, delayMs);
  };
  wrapped.cancel = () => {
    if (timer !== null) {
      clearTimeout(timer);
      timer = null;
    }
  };
  return wrapped;
}

function makeStateBadge(state) {
  const pill = document.createElement("span");
  pill.className = `state-pill state-${state || "absent"}`;
  pill.textContent = state || "absent";
  return pill;
}

const copySeqMap = new WeakMap();
const copyOrigLabelMap = new WeakMap();

function copyText(text, btnEl, isStillValid) {
  if (!navigator.clipboard || !text || !btnEl) {
    return;
  }
  if (!copyOrigLabelMap.has(btnEl)) {
    copyOrigLabelMap.set(btnEl, btnEl.textContent);
  }
  const orig = copyOrigLabelMap.get(btnEl);
  const nextSeq = (copySeqMap.get(btnEl) || 0) + 1;
  copySeqMap.set(btnEl, nextSeq);
  navigator.clipboard.writeText(text).then(() => {
    if (copySeqMap.get(btnEl) !== nextSeq) {
      return;
    }
    if (typeof isStillValid === "function" && !isStillValid()) {
      return;
    }
    btnEl.textContent = "Copied!";
    setTimeout(() => {
      if (copySeqMap.get(btnEl) !== nextSeq) {
        return;
      }
      if (typeof isStillValid === "function" && !isStillValid()) {
        btnEl.textContent = orig;
        return;
      }
      btnEl.textContent = orig;
    }, 1000);
  }).catch(() => {});
}

function getEditorCursorPos(el) {
  const text = String(el && el.value ? el.value : "");
  const rawOffset =
    el && typeof el.selectionStart === "number" ? el.selectionStart : 0;
  const offset = Math.max(0, Math.min(rawOffset, text.length));
  const before = text.slice(0, offset);
  const lines = before.split("\n");
  return {
    line: lines.length - 1,
    character: lines[lines.length - 1].length,
    offset,
  };
}

function lineCharToOffset(text, line, character) {
  const lines = String(text || "").split("\n");
  const clampedLine = Math.max(0, Math.min(Number(line) || 0, lines.length - 1));
  let offset = 0;
  for (let i = 0; i < clampedLine; i++) {
    offset += lines[i].length + 1;
  }
  const lineLen = lines[clampedLine] ? lines[clampedLine].length : 0;
  return offset + Math.max(0, Math.min(Number(character) || 0, lineLen));
}

function setEditorCursorPosition(el, line, character) {
  if (!el) {
    return;
  }
  const offset = lineCharToOffset(el.value, line, character);
  if (typeof el.focus === "function") {
    el.focus();
  }
  if (typeof el.setSelectionRange === "function") {
    el.setSelectionRange(offset, offset);
  }
}

function insertTextAtCursor(el, insertStr) {
  const text = String(el && el.value ? el.value : "");
  const hasSelection =
    el &&
    typeof el.selectionStart === "number" &&
    typeof el.selectionEnd === "number";
  const start = hasSelection
    ? Math.max(0, Math.min(el.selectionStart, text.length))
    : text.length;
  const end = hasSelection
    ? Math.max(start, Math.min(el.selectionEnd, text.length))
    : start;
  const nextVal = text.slice(0, start) + insertStr + text.slice(end);
  el.value = nextVal;
  const nextPos = start + insertStr.length;
  if (typeof el.focus === "function") {
    el.focus();
  }
  if (typeof el.setSelectionRange === "function") {
    el.setSelectionRange(nextPos, nextPos);
  }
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
  ide: $("panel-ide"),
  compat: $("panel-compat"),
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
  if (viewName === "ide" && !ideState.lspBootstrapped) {
    bootstrapIdeLsp();
  }
  if (viewName === "compat" && !compatState.hasRun) {
    runCompat();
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
  ideState.lspWorkerRef = null;
  setPill($("ide-status-pill"), "warn", "Restarted");
  setPill($("compat-status-pill"), "warn", "Restarted");
  setPill($("vet-status-pill"), "warn", "Restarted");
  setPill($("lattice-summary-pill"), "warn", "Restarted");
  setPill($("schema-status-pill"), "warn", "Restarted");
  setPill($("stress-status-pill"), "idle", "Idle");
});

// ---- View 1: Multi-File cue.mod IDE + LSP 3.17 + Trim Proof ----
const idePresetEl = $("ide-preset");
const ideFileTabsEl = $("ide-file-tabs");
const ideActivePathEl = $("ide-active-path");
const ideCursorPosEl = $("ide-cursor-pos");
const ideEditorEl = $("ide-editor");
const ideStatusEl = $("ide-status-pill");
const ideTimingEl = $("ide-timing");
const ideDiagnosticsBodyEl = $("ide-diagnostics-body");
const ideSymbolsListEl = $("ide-symbols-list");
const ideWsQueryEl = $("ide-ws-symbol-query");
const ideWsSearchBtnEl = $("btn-ide-ws-symbols");
const ideWsSymbolsListEl = $("ide-ws-symbols-list");
const ideRenameInputEl = $("ide-rename-input");
const ideInspectorOutputEl = $("ide-inspector-output");
const ideCompletionsListEl = $("ide-completions-list");
const ideProofBadgeEl = $("ide-proof-badge");
const ideTrimDiffPreEl = $("ide-trim-diff-pre");
const ideApplyTrimBtnEl = $("btn-ide-apply-trim");
const ideGraphStdlibEl = $("ide-graph-stdlib");
const ideGraphBtnEl = $("btn-ide-graph");
const ideGraphSvgBtnEl = $("btn-ide-graph-svg");
const ideGraphMermaidBtnEl = $("btn-ide-graph-mermaid");
const ideGraphDotBtnEl = $("btn-ide-graph-dot");
const ideGraphJsonBtnEl = $("btn-ide-graph-json");
const ideGraphCopyBtnEl = $("btn-ide-graph-copy");
const ideGraphStatusEl = $("ide-graph-status");
const ideGraphSvgWrapEl = $("ide-graph-svg-wrap");
const ideGraphOutputPreEl = $("ide-graph-output-pre");

const IDE_ROOT_URI = "file:///workspace";
const MAX_IDE_FILES = 64;
const MAX_GRAPH_SVG_NODES = 48;
const MAX_GRAPH_SVG_EDGES = 96;

const ideState = {
  files: [],
  activePath: "/workspace/app/main.cue",
  defaultPath: "/workspace/app/main.cue",
  workspaceRev: 0,
  rpcId: 1,
  extraCounter: 1,
  diagnosticsByUri: new Map(),
  lastTrim: null,
  lspWorkerRef: null,
  lspBootstrapped: false,
  bootstrappingPromise: null,
  syncedRev: -1,
  semanticLegend: {
    tokenTypes: [],
    tokenModifiers: [],
  },
};

const ideGraphState = {
  format: "svg",
  seq: 0,
  copySeq: 0,
  cache: Object.create(null),
  lastCopyText: "",
};

function pathToUri(path) {
  const norm = String(path || "").replace(/\\/g, "/");
  if (norm.startsWith("file://")) {
    return norm;
  }
  return norm.startsWith("/") ? `file://${norm}` : `file:///${norm}`;
}

function uriToWorkspacePath(uri) {
  const s = String(uri || "");
  if (s.startsWith("file:///")) {
    return s.slice("file://".length);
  }
  if (s.startsWith("file://")) {
    return s.slice("file://".length);
  }
  return s;
}

function findIdeFile(path) {
  const target = String(path || "").replace(/^\/+/, "");
  return ideState.files.find(
    (f) => f.path === path || f.path.replace(/^\/+/, "") === target,
  );
}

function updateIdeCursorReadout() {
  const pos = getEditorCursorPos(ideEditorEl);
  ideCursorPosEl.textContent = `Ln ${pos.line + 1}, Col ${pos.character + 1}`;
}

function parseJsonRpcMessages(messages) {
  const out = [];
  if (!Array.isArray(messages)) {
    return out;
  }
  for (const item of messages) {
    if (item && typeof item === "object") {
      out.push(item);
    } else if (typeof item === "string") {
      try {
        out.push(JSON.parse(item));
      } catch (_) {}
    }
  }
  return out;
}

function applyDiagnosticsFromMessages(messages) {
  let sawDiagnostics = false;
  for (const msg of messages) {
    if (
      msg &&
      msg.method === "textDocument/publishDiagnostics" &&
      msg.params &&
      typeof msg.params.uri === "string"
    ) {
      sawDiagnostics = true;
      const diags = Array.isArray(msg.params.diagnostics)
        ? msg.params.diagnostics
        : [];
      ideState.diagnosticsByUri.set(msg.params.uri, diags);
    }
  }
  if (sawDiagnostics) {
    renderIdeDiagnostics();
    renderIdeFileTabs();
  }
}

function renderIdeFileTabs() {
  ideFileTabsEl.textContent = "";
  for (const file of ideState.files) {
    const btn = document.createElement("button");
    btn.type = "button";
    const isActive = file.path === ideState.activePath;
    const diags = ideState.diagnosticsByUri.get(pathToUri(file.path)) || [];
    const hasErr = diags.some((d) => Number(d.severity || 1) === 1);
    btn.className = "ide-file-tab";
    if (isActive) {
      btn.classList.add("active");
    }
    if (hasErr) {
      btn.classList.add("has-error");
    }
    btn.setAttribute("role", "tab");
    btn.setAttribute("aria-selected", isActive ? "true" : "false");
    const shortName = file.path.replace(/^\/workspace\//, "");
    btn.textContent = hasErr ? `${shortName} (${diags.length})` : shortName;
    btn.addEventListener("click", () => selectIdeFile(file.path));
    ideFileTabsEl.appendChild(btn);
  }
}

function renderIdeDiagnostics() {
  ideDiagnosticsBodyEl.textContent = "";
  const allRows = [];
  for (const [uri, diags] of ideState.diagnosticsByUri.entries()) {
    for (const d of diags) {
      allRows.push({ uri, diag: d });
    }
  }
  allRows.sort((a, b) => {
    if (a.uri !== b.uri) return a.uri.localeCompare(b.uri);
    const al = a.diag.range && a.diag.range.start ? a.diag.range.start.line : 0;
    const bl = b.diag.range && b.diag.range.start ? b.diag.range.start.line : 0;
    return al - bl;
  });

  if (allRows.length === 0) {
    const tr = document.createElement("tr");
    const td = document.createElement("td");
    td.setAttribute("colspan", "4");
    td.className = "ide-empty-note";
    td.textContent = "0 diagnostics across workspace.";
    tr.appendChild(td);
    ideDiagnosticsBodyEl.appendChild(tr);
    return;
  }

  for (const { uri, diag } of allRows) {
    const tr = document.createElement("tr");
    tr.className = "ide-diag-row";
    const path = uriToWorkspacePath(uri);
    const start =
      diag.range && diag.range.start ? diag.range.start : { line: 0, character: 0 };

    const tdFile = document.createElement("td");
    tdFile.className = "cell-code";
    tdFile.textContent = path.replace(/^\/workspace\//, "");

    const tdLoc = document.createElement("td");
    tdLoc.className = "cell-code";
    tdLoc.textContent = `${Number(start.line) + 1}:${Number(start.character) + 1}`;

    const sevNum = Number(diag.severity || 1);
    const sevLabel =
      sevNum === 1 ? "Error" : sevNum === 2 ? "Warn" : "Info";
    const tdSev = document.createElement("td");
    const badge = document.createElement("span");
    badge.className = `kind-badge sev-${sevNum === 1 ? "error" : sevNum === 2 ? "warn" : "info"}`;
    badge.textContent = sevLabel;
    tdSev.appendChild(badge);

    const tdMsg = document.createElement("td");
    tdMsg.textContent = String(diag.message || "");

    tr.append(tdFile, tdLoc, tdSev, tdMsg);
    tr.addEventListener("click", () => {
      jumpToWorkspaceLocation(uri, start.line, start.character);
    });
    ideDiagnosticsBodyEl.appendChild(tr);
  }
}

const SYMBOL_KIND_NAMES = {
  1: "File",
  2: "Module",
  3: "Namespace",
  4: "Package",
  5: "Class",
  6: "Method",
  7: "Property",
  8: "Field",
  12: "Function",
  13: "Variable",
  14: "Constant",
  23: "Struct",
};

function renderIdeSymbols(symbols) {
  ideSymbolsListEl.textContent = "";
  const flat = [];
  function walk(items, depth) {
    if (!Array.isArray(items)) return;
    for (const sym of items) {
      if (!sym || typeof sym !== "object") continue;
      flat.push({ sym, depth });
      if (Array.isArray(sym.children) && sym.children.length > 0) {
        walk(sym.children, depth + 1);
      }
    }
  }
  walk(symbols, 0);

  if (flat.length === 0) {
    const empty = document.createElement("div");
    empty.className = "ide-empty-note";
    empty.textContent = "No symbols in active document.";
    ideSymbolsListEl.appendChild(empty);
    return;
  }

  for (const { sym, depth } of flat) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "ide-list-item";
    const indent = "  ".repeat(depth);
    const left = document.createElement("span");
    left.textContent = `${indent}${sym.name || "<anon>"}`;
    const right = document.createElement("span");
    right.className = "ide-list-meta";
    const range = sym.selectionRange || sym.range || {};
    const start = range.start || { line: 0, character: 0 };
    const kindName = SYMBOL_KIND_NAMES[Number(sym.kind)] || "Symbol";
    right.textContent = `${kindName} · L${Number(start.line) + 1}`;
    btn.append(left, right);
    btn.addEventListener("click", () => {
      setEditorCursorPosition(ideEditorEl, start.line, start.character);
      updateIdeCursorReadout();
    });
    ideSymbolsListEl.appendChild(btn);
  }
}

function renderIdeCompletions(items) {
  ideCompletionsListEl.textContent = "";
  if (!Array.isArray(items) || items.length === 0) {
    return;
  }
  for (const item of items) {
    if (!item || typeof item !== "object") continue;
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "ide-completion-btn";
    btn.textContent = String(item.label || item.insertText || "");
    if (item.detail) {
      btn.setAttribute("title", String(item.detail));
    }
    btn.addEventListener("click", () => {
      const text = String(item.insertText || item.label || "");
      if (!text) return;
      insertTextAtCursor(ideEditorEl, text);
      onIdeEditorInput();
    });
    ideCompletionsListEl.appendChild(btn);
  }
}

function jumpToWorkspaceLocation(uri, line, character) {
  const path = uriToWorkspacePath(uri);
  const file = findIdeFile(path);
  if (!file) {
    return false;
  }
  if (ideState.activePath !== file.path) {
    ideState.activePath = file.path;
    ideActivePathEl.textContent = file.path;
    ideEditorEl.value = file.content;
    renderIdeFileTabs();
    refreshActiveSymbols();
  }
  setEditorCursorPosition(ideEditorEl, line, character);
  updateIdeCursorReadout();
  return true;
}

function selectIdeFile(path) {
  flushActiveEditorToIdeState();
  const next = findIdeFile(path);
  if (!next) {
    return;
  }
  ideState.activePath = next.path;
  ideActivePathEl.textContent = next.path;
  ideEditorEl.value = next.content;
  renderIdeFileTabs();
  updateIdeCursorReadout();
  refreshActiveSymbols();
}

function invalidateIdeTrim() {
  ideState.lastTrim = null;
  ideApplyTrimBtnEl.disabled = true;
}

function resolveIdeTargetPath() {
  const isCueSource = (p) =>
    typeof p === "string" &&
    p.endsWith(".cue") &&
    !p.includes("/cue.mod/") &&
    !p.startsWith("cue.mod/");
  const fallbackCueFile = ideState.files.find((f) => f && isCueSource(f.path));
  if (isCueSource(ideState.activePath)) {
    return ideState.activePath;
  }
  if (isCueSource(ideState.defaultPath) && findIdeFile(ideState.defaultPath)) {
    return ideState.defaultPath;
  }
  if (fallbackCueFile) {
    return fallbackCueFile.path;
  }
  return ideState.activePath || "/workspace";
}

function invalidateIdeGraph() {
  ideGraphState.seq += 1;
  ideGraphState.copySeq += 1;
  ideGraphState.cache = Object.create(null);
  ideGraphState.lastCopyText = "";
  ideGraphCopyBtnEl.disabled = true;
  if (copyOrigLabelMap.has(ideGraphCopyBtnEl)) {
    ideGraphCopyBtnEl.textContent = copyOrigLabelMap.get(ideGraphCopyBtnEl);
  }
}

function handleIdeWorkerFailure(resp, label) {
  if (resp.timedOut) {
    setPill(ideStatusEl, "err", `${label} Timed Out`);
    ideTimingEl.textContent = "";
    ideInspectorOutputEl.textContent =
      resp.message || "LSP request timed out; worker respawned.";
    return true;
  }
  if (resp.interrupted) {
    setPill(ideStatusEl, "warn", "Interrupted");
    ideTimingEl.textContent = "";
    ideInspectorOutputEl.textContent =
      resp.message || "Request interrupted by worker restart.";
    return true;
  }
  if (resp.cancelled) {
    setPill(ideStatusEl, "warn", "Cancelled");
    ideTimingEl.textContent = "";
    return true;
  }
  return false;
}

async function sendLspRpc(panelKey, payloadObj) {
  const resp = await client.call(panelKey, "lsp_handle_message", {
    jsonMsg: JSON.stringify(payloadObj),
  });
  if (resp.stale) {
    return { ok: false, stale: true, messages: [], resp };
  }
  if (handleIdeWorkerFailure(resp, "LSP")) {
    return { ok: false, stale: false, handled: true, messages: [], resp };
  }
  const res = resp.result;
  if (!res || !res.ok) {
    const errMsg =
      res && Array.isArray(res.errors) && res.errors[0]
        ? res.errors[0].message
        : "LSP request failed.";
    setPill(ideStatusEl, "err", "LSP Error");
    ideInspectorOutputEl.textContent = errMsg;
    return { ok: false, stale: false, messages: [], resp };
  }
  const messages = parseJsonRpcMessages(res.messages);
  applyDiagnosticsFromMessages(messages);
  return { ok: true, stale: false, messages, resp };
}

function updateIdeDiagnosticSummaryPill(durationMs) {
  let errCount = 0;
  for (const diags of ideState.diagnosticsByUri.values()) {
    for (const d of diags) {
      if (Number(d.severity || 1) === 1) {
        errCount += 1;
      }
    }
  }
  if (errCount > 0) {
    setPill(ideStatusEl, "err", `${errCount} Diagnostic${errCount === 1 ? "" : "s"}`);
  } else {
    setPill(ideStatusEl, "ok", "LSP Ready (0 err)");
  }
  if (Number.isFinite(durationMs)) {
    ideTimingEl.textContent = formatMs(durationMs);
  }
}

async function bootstrapIdeLsp({ forceReset = false } = {}) {
  if (ideState.bootstrappingPromise) {
    const prev = await ideState.bootstrappingPromise;
    if (!forceReset) {
      return prev;
    }
  }
  const startRev = ideState.workspaceRev;
  ideState.lspBootstrapped = true;
  setPill(ideStatusEl, "running", "Syncing LSP…");

  const run = (async () => {
    const resetResp = await client.call("ide", "lsp_reset", {
      files: ideState.files.map((f) => ({ path: f.path, content: f.content })),
      rootUri: IDE_ROOT_URI,
    });
    if (resetResp.stale || ideState.workspaceRev !== startRev) {
      return false;
    }
    if (handleIdeWorkerFailure(resetResp, "LSP Reset")) {
      return false;
    }
    if (!resetResp.result || !resetResp.result.ok) {
      setPill(ideStatusEl, "err", "LSP Reset Failed");
      return false;
    }

    ideState.lspWorkerRef = client.worker;
    ideState.diagnosticsByUri.clear();

    const initId = ideState.rpcId++;
    const initCall = await sendLspRpc("ide", {
      jsonrpc: "2.0",
      id: initId,
      method: "initialize",
      params: {
        rootUri: IDE_ROOT_URI,
        capabilities: {
          textDocument: {
            rename: { prepareSupport: true },
          },
          workspace: {
            workspaceEdit: { documentChanges: true },
          },
        },
      },
    });
    if (!initCall.ok || ideState.workspaceRev !== startRev) {
      return false;
    }
    const initReply = initCall.messages.find((m) => m.id === initId);
    const semProvider =
      initReply &&
      initReply.result &&
      initReply.result.capabilities &&
      initReply.result.capabilities.semanticTokensProvider;
    if (semProvider && semProvider.legend) {
      ideState.semanticLegend = {
        tokenTypes: Array.isArray(semProvider.legend.tokenTypes)
          ? semProvider.legend.tokenTypes
          : [],
        tokenModifiers: Array.isArray(semProvider.legend.tokenModifiers)
          ? semProvider.legend.tokenModifiers
          : [],
      };
    }

    const initedCall = await sendLspRpc("ide", {
      jsonrpc: "2.0",
      method: "initialized",
      params: {},
    });
    if (!initedCall.ok || ideState.workspaceRev !== startRev) {
      return false;
    }

    let totalMs = resetResp.durationMs || 0;
    for (const file of ideState.files) {
      if (!file.path.endsWith(".cue") || file.path.endsWith("/module.cue")) {
        continue;
      }
      const openCall = await sendLspRpc("ide", {
        jsonrpc: "2.0",
        method: "textDocument/didOpen",
        params: {
          textDocument: {
            uri: pathToUri(file.path),
            languageId: "cue",
            version: file.version,
            text: file.content,
          },
        },
      });
      if (!openCall.ok || ideState.workspaceRev !== startRev) {
        return false;
      }
      totalMs += openCall.resp.durationMs || 0;
    }

    ideState.syncedRev = startRev;
    renderIdeDiagnostics();
    renderIdeFileTabs();
    updateIdeDiagnosticSummaryPill(totalMs);
    await refreshActiveSymbols();
    return true;
  })();

  ideState.bootstrappingPromise = run;
  try {
    return await run;
  } finally {
    if (ideState.bootstrappingPromise === run) {
      ideState.bootstrappingPromise = null;
    }
  }
}

async function ensureIdeLspSynced() {
  if (!ideState.lspBootstrapped || ideState.lspWorkerRef !== client.worker) {
    return bootstrapIdeLsp();
  }
  return true;
}

function flushActiveEditorToIdeState() {
  const cur = findIdeFile(ideState.activePath);
  if (cur && cur.content !== ideEditorEl.value) {
    cur.content = ideEditorEl.value;
    cur.version += 1;
    ideState.workspaceRev += 1;
    ideState.syncedRev = -1;
  }
}

async function ensureAdvancedWorkspaceSynced() {
  flushActiveEditorToIdeState();
  debouncedSyncActiveDocChange.cancel();
  if (ideState.bootstrappingPromise) {
    await ideState.bootstrappingPromise;
  }
  flushActiveEditorToIdeState();
  debouncedSyncActiveDocChange.cancel();

  const needsFullSync =
    !ideState.lspBootstrapped ||
    ideState.lspWorkerRef !== client.worker ||
    ideState.syncedRev !== ideState.workspaceRev;
  if (needsFullSync) {
    const ok = await bootstrapIdeLsp({ forceReset: true });
    if (!ok) {
      return null;
    }
  }
  if (ideState.syncedRev !== ideState.workspaceRev) {
    return null;
  }
  return {
    workspaceRev: ideState.workspaceRev,
    workerRef: client.worker,
    activePath: ideState.activePath,
    versions: new Map(ideState.files.map((f) => [pathToUri(f.path), f.version])),
    contents: new Map(ideState.files.map((f) => [f.path, f.content])),
  };
}

async function refreshActiveSymbols() {
  const file = findIdeFile(ideState.activePath);
  if (!file || !file.path.endsWith(".cue")) {
    renderIdeSymbols([]);
    return;
  }
  if (!(await ensureIdeLspSynced())) {
    return;
  }
  const reqPath = file.path;
  const reqRev = ideState.workspaceRev;
  const rpcId = ideState.rpcId++;
  const call = await sendLspRpc("ide-symbols", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/documentSymbol",
    params: {
      textDocument: { uri: pathToUri(file.path) },
    },
  });
  if (!call.ok || ideState.activePath !== reqPath || ideState.workspaceRev !== reqRev) {
    return;
  }
  const reply = call.messages.find((m) => m.id === rpcId);
  const symbols = reply && Array.isArray(reply.result) ? reply.result : [];
  renderIdeSymbols(symbols);
}

async function syncActiveDocChange() {
  const file = findIdeFile(ideState.activePath);
  if (!file) {
    return;
  }
  const wasFreshWorker = ideState.lspWorkerRef !== client.worker || !ideState.lspBootstrapped;
  if (!(await ensureIdeLspSynced())) {
    return;
  }
  if (wasFreshWorker) {
    return;
  }
  const reqRev = ideState.workspaceRev;
  setPill(ideStatusEl, "running", "Analyzing…");
  const call = await sendLspRpc("ide", {
    jsonrpc: "2.0",
    method: "textDocument/didChange",
    params: {
      textDocument: {
        uri: pathToUri(file.path),
        version: file.version,
      },
      contentChanges: [{ text: file.content }],
    },
  });
  if (!call.ok || ideState.workspaceRev !== reqRev) {
    return;
  }
  updateIdeDiagnosticSummaryPill(call.resp.durationMs);
  await refreshActiveSymbols();
}

const debouncedSyncActiveDocChange = debounce(syncActiveDocChange, DEBOUNCE_MS);

function onIdeEditorInput() {
  const file = findIdeFile(ideState.activePath);
  if (file) {
    file.content = ideEditorEl.value;
    file.version += 1;
  }
  ideState.workspaceRev += 1;
  ideState.syncedRev = -1;
  invalidateIdeTrim();
  invalidateIdeGraph();
  setPill(ideProofBadgeEl, "idle", "Modified (re-trim)");
  setPill(ideGraphStatusEl, "idle", "Modified (click Graph)");
  updateIdeCursorReadout();
  debouncedSyncActiveDocChange();
}

function loadIdePreset(key, { runLsp = true } = {}) {
  const preset = IDE_PRESETS[key] || IDE_PRESETS.multi_pkg;
  ideState.files = preset.files.map((f) => ({
    path: f.path,
    content: f.content,
    version: 1,
  }));
  ideState.defaultPath = preset.defaultPath || "/workspace/app/main.cue";
  ideState.activePath = ideState.defaultPath;
  ideState.workspaceRev += 1;
  ideState.extraCounter = 1;
  ideState.diagnosticsByUri.clear();
  ideState.lspWorkerRef = null;
  ideState.lspBootstrapped = false;
  ideState.syncedRev = -1;
  invalidateIdeTrim();
  invalidateIdeGraph();

  const activeFile = findIdeFile(ideState.activePath) || ideState.files[0];
  ideState.activePath = activeFile ? activeFile.path : "/workspace/app/main.cue";
  ideActivePathEl.textContent = ideState.activePath;
  ideEditorEl.value = activeFile ? activeFile.content : "";
  updateIdeCursorReadout();

  ideInspectorOutputEl.textContent =
    "Place cursor on a symbol and click Hover, Definition, References, Rename, Tokens, or Complete.";
  ideCompletionsListEl.textContent = "";
  ideWsSymbolsListEl.textContent = "";
  setPill(ideProofBadgeEl, "idle", "Not trimmed");
  ideTrimDiffPreEl.textContent = "";
  setPill(ideGraphStatusEl, "idle", "Idle");
  ideGraphSvgWrapEl.textContent = "";
  ideGraphOutputPreEl.textContent = "";
  renderIdeFileTabs();
  renderIdeDiagnostics();
  renderIdeSymbols([]);

  if (runLsp) {
    bootstrapIdeLsp();
    runIdeGraph();
  }
}

async function addIdeExtraFile() {
  if (ideState.files.length >= MAX_IDE_FILES) {
    setPill(ideStatusEl, "warn", `Max ${MAX_IDE_FILES} files`);
    return;
  }
  let candidate = `/workspace/app/extra_${ideState.extraCounter}.cue`;
  while (findIdeFile(candidate)) {
    ideState.extraCounter += 1;
    candidate = `/workspace/app/extra_${ideState.extraCounter}.cue`;
  }
  ideState.extraCounter += 1;

  flushActiveEditorToIdeState();

  const newFile = {
    path: candidate,
    content: `package app\n\nimport "example.com/studio/schema"\n\nextraService: schema.#Service & {\n\tname:     "extra-svc"\n\tport:     8080\n\treplicas: 2\n}\n`,
    version: 1,
  };
  ideState.files.push(newFile);
  ideState.activePath = newFile.path;
  ideState.workspaceRev += 1;
  ideState.syncedRev = -1;
  invalidateIdeTrim();
  invalidateIdeGraph();
  setPill(ideGraphStatusEl, "idle", "Modified (click Graph)");
  ideActivePathEl.textContent = newFile.path;
  ideEditorEl.value = newFile.content;
  renderIdeFileTabs();
  updateIdeCursorReadout();

  await ensureAdvancedWorkspaceSynced();
}

async function runIdeHover() {
  if (!(await ensureIdeLspSynced())) return;
  const pos = getEditorCursorPos(ideEditorEl);
  const rpcId = ideState.rpcId++;
  ideCompletionsListEl.textContent = "";
  const call = await sendLspRpc("ide-action", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/hover",
    params: {
      textDocument: { uri: pathToUri(ideState.activePath) },
      position: { line: pos.line, character: pos.character },
    },
  });
  if (!call.ok) return;
  const reply = call.messages.find((m) => m.id === rpcId);
  const res = reply ? reply.result : null;
  if (res && res.contents && typeof res.contents.value === "string") {
    ideInspectorOutputEl.textContent = res.contents.value;
  } else {
    ideInspectorOutputEl.textContent = `No hover info at Ln ${pos.line + 1}, Col ${pos.character + 1}.`;
  }
  ideTimingEl.textContent = formatMs(call.resp.durationMs);
}

async function runIdeDefinition() {
  if (!(await ensureIdeLspSynced())) return;
  const pos = getEditorCursorPos(ideEditorEl);
  const rpcId = ideState.rpcId++;
  ideCompletionsListEl.textContent = "";
  const call = await sendLspRpc("ide-action", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/definition",
    params: {
      textDocument: { uri: pathToUri(ideState.activePath) },
      position: { line: pos.line, character: pos.character },
    },
  });
  if (!call.ok) return;
  const reply = call.messages.find((m) => m.id === rpcId);
  const raw = reply ? reply.result : null;
  const locs = Array.isArray(raw) ? raw : raw ? [raw] : [];
  if (locs.length === 0) {
    ideInspectorOutputEl.textContent = `No definition found at Ln ${pos.line + 1}, Col ${pos.character + 1}.`;
    return;
  }
  const lines = locs.map((loc) => {
    const start = loc.range && loc.range.start ? loc.range.start : { line: 0, character: 0 };
    return `${uriToWorkspacePath(loc.uri)}:${Number(start.line) + 1}:${Number(start.character) + 1}`;
  });
  ideInspectorOutputEl.textContent = `Definition:\n${lines.join("\n")}`;
  const first = locs[0];
  const firstStart = first.range && first.range.start ? first.range.start : { line: 0, character: 0 };
  jumpToWorkspaceLocation(first.uri, firstStart.line, firstStart.character);
  ideTimingEl.textContent = formatMs(call.resp.durationMs);
}

async function runIdeReferences() {
  if (!(await ensureIdeLspSynced())) return;
  const pos = getEditorCursorPos(ideEditorEl);
  const rpcId = ideState.rpcId++;
  ideCompletionsListEl.textContent = "";
  const call = await sendLspRpc("ide-action", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/references",
    params: {
      textDocument: { uri: pathToUri(ideState.activePath) },
      position: { line: pos.line, character: pos.character },
      context: { includeDeclaration: true },
    },
  });
  if (!call.ok) return;
  const reply = call.messages.find((m) => m.id === rpcId);
  const locs = reply && Array.isArray(reply.result) ? reply.result : [];
  if (locs.length === 0) {
    ideInspectorOutputEl.textContent = `No references found at Ln ${pos.line + 1}, Col ${pos.character + 1}.`;
    return;
  }
  const formatted = locs.map((loc, idx) => {
    const start = loc.range && loc.range.start ? loc.range.start : { line: 0, character: 0 };
    return `${idx + 1}. ${uriToWorkspacePath(loc.uri)}:${Number(start.line) + 1}:${Number(start.character) + 1}`;
  });
  ideInspectorOutputEl.textContent = `References (${locs.length}):\n${formatted.join("\n")}`;
  ideTimingEl.textContent = formatMs(call.resp.durationMs);
}

async function runIdeComplete() {
  if (!(await ensureIdeLspSynced())) return;
  const pos = getEditorCursorPos(ideEditorEl);
  const rpcId = ideState.rpcId++;
  const call = await sendLspRpc("ide-action", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/completion",
    params: {
      textDocument: { uri: pathToUri(ideState.activePath) },
      position: { line: pos.line, character: pos.character },
    },
  });
  if (!call.ok) return;
  const reply = call.messages.find((m) => m.id === rpcId);
  const res = reply ? reply.result : null;
  const items = Array.isArray(res)
    ? res
    : res && Array.isArray(res.items)
      ? res.items
      : [];
  renderIdeCompletions(items);
  ideInspectorOutputEl.textContent =
    items.length > 0
      ? `Completions (${items.length}) — click a suggestion below to insert:`
      : `No completions at Ln ${pos.line + 1}, Col ${pos.character + 1}.`;
  ideTimingEl.textContent = formatMs(call.resp.durationMs);
}

async function runIdeFormat() {
  if (!(await ensureIdeLspSynced())) return;
  const targetPath = ideState.activePath;
  const startRev = ideState.workspaceRev;
  const rpcId = ideState.rpcId++;
  const call = await sendLspRpc("ide-format", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/formatting",
    params: {
      textDocument: { uri: pathToUri(targetPath) },
      options: { tabSize: 2, insertSpaces: false },
    },
  });
  if (!call.ok) return;
  if (ideState.workspaceRev !== startRev || ideState.activePath !== targetPath) {
    setPill(ideStatusEl, "warn", "Format Stale (discarded)");
    return;
  }
  const reply = call.messages.find((m) => m.id === rpcId);
  const edits = reply && Array.isArray(reply.result) ? reply.result : [];
  if (edits.length > 0 && typeof edits[0].newText === "string") {
    const file = findIdeFile(targetPath);
    if (file) {
      file.content = edits[0].newText;
      file.version += 1;
      ideState.workspaceRev += 1;
      invalidateIdeTrim();
      invalidateIdeGraph();
      ideEditorEl.value = edits[0].newText;
      updateIdeCursorReadout();
      await syncActiveDocChange();
    }
  } else {
    ideInspectorOutputEl.textContent = "Document is already formatted (or has syntax errors).";
  }
}

function computeLineOffsetsUtf16(text) {
  const lines = [];
  let lineStart = 0;
  for (let i = 0; i < text.length; i += 1) {
    if (text.charCodeAt(i) === 10) {
      const lineEnd = i > lineStart && text.charCodeAt(i - 1) === 13 ? i - 1 : i;
      lines.push({ start: lineStart, end: lineEnd });
      lineStart = i + 1;
    }
  }
  lines.push({ start: lineStart, end: text.length });
  return lines;
}

function validateAndApplyFileTextEdits(origText, edits) {
  if (!Array.isArray(edits)) {
    return { ok: false, error: "Invalid edits list for file." };
  }
  const lineBounds = computeLineOffsetsUtf16(origText);
  const resolved = [];
  for (const edit of edits) {
    if (
      !edit ||
      !edit.range ||
      !edit.range.start ||
      !edit.range.end ||
      typeof edit.newText !== "string"
    ) {
      return { ok: false, error: "Malformed LSP TextEdit payload." };
    }
    const sl = Number(edit.range.start.line);
    const sc = Number(edit.range.start.character);
    const el = Number(edit.range.end.line);
    const ec = Number(edit.range.end.character);
    if (
      !Number.isInteger(sl) ||
      !Number.isInteger(sc) ||
      !Number.isInteger(el) ||
      !Number.isInteger(ec) ||
      sl < 0 ||
      el < 0 ||
      sl >= lineBounds.length ||
      el >= lineBounds.length
    ) {
      return { ok: false, error: "Edit line out of document range." };
    }
    const sLine = lineBounds[sl];
    const eLine = lineBounds[el];
    if (
      sc < 0 ||
      ec < 0 ||
      sc > sLine.end - sLine.start ||
      ec > eLine.end - eLine.start
    ) {
      return { ok: false, error: "Edit character offset out of line bounds." };
    }
    const startOffset = sLine.start + sc;
    const endOffset = eLine.start + ec;
    if (startOffset > endOffset) {
      return { ok: false, error: "Reversed edit range." };
    }
    resolved.push({ startOffset, endOffset, newText: edit.newText });
  }
  resolved.sort((a, b) =>
    a.startOffset !== b.startOffset
      ? a.startOffset - b.startOffset
      : a.endOffset - b.endOffset,
  );
  for (let i = 1; i < resolved.length; i += 1) {
    if (resolved[i].startOffset < resolved[i - 1].endOffset) {
      return { ok: false, error: "Overlapping text edits rejected." };
    }
  }
  let nextText = origText;
  for (let i = resolved.length - 1; i >= 0; i -= 1) {
    const item = resolved[i];
    nextText =
      nextText.slice(0, item.startOffset) +
      item.newText +
      nextText.slice(item.endOffset);
  }
  return { ok: true, text: nextText };
}

function applyWorkspaceEditAtomic(workspaceEdit, snap) {
  if (
    ideState.workspaceRev !== snap.workspaceRev ||
    client.worker !== snap.workerRef ||
    ideState.activePath !== snap.activePath
  ) {
    setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
    return { ok: false, stale: true };
  }
  if (!workspaceEdit || typeof workspaceEdit !== "object") {
    return { ok: false, error: "Empty WorkspaceEdit response." };
  }

  const fileEditEntries = [];
  if (Array.isArray(workspaceEdit.documentChanges)) {
    for (const dc of workspaceEdit.documentChanges) {
      if (
        !dc ||
        !dc.textDocument ||
        typeof dc.textDocument.uri !== "string" ||
        !Array.isArray(dc.edits)
      ) {
        return { ok: false, error: "Malformed documentChanges entry." };
      }
      const uri = dc.textDocument.uri;
      const targetPath = uriToWorkspacePath(uri);
      const file = findIdeFile(targetPath);
      if (!file || !snap.contents.has(file.path)) {
        return { ok: false, error: `Target file not in workspace: ${targetPath}` };
      }
      if (dc.textDocument.version !== null && dc.textDocument.version !== undefined) {
        const expectedVer = snap.versions.get(pathToUri(file.path));
        if (Number(dc.textDocument.version) !== expectedVer) {
          return {
            ok: false,
            error: `Version mismatch for ${file.path} (expected ${expectedVer}, got ${dc.textDocument.version}).`,
          };
        }
      }
      fileEditEntries.push({ file, edits: dc.edits });
    }
  } else if (workspaceEdit.changes && typeof workspaceEdit.changes === "object") {
    for (const [uri, edits] of Object.entries(workspaceEdit.changes)) {
      const targetPath = uriToWorkspacePath(uri);
      const file = findIdeFile(targetPath);
      if (!file || !snap.contents.has(file.path)) {
        return { ok: false, error: `Target file not in workspace: ${targetPath}` };
      }
      fileEditEntries.push({ file, edits });
    }
  } else {
    return { ok: false, error: "WorkspaceEdit contains neither documentChanges nor changes." };
  }

  const staged = new Map();
  let totalEditCount = 0;
  for (const entry of fileEditEntries) {
    const baseText = staged.has(entry.file.path)
      ? staged.get(entry.file.path)
      : snap.contents.get(entry.file.path);
    const applied = validateAndApplyFileTextEdits(baseText, entry.edits);
    if (!applied.ok) {
      return { ok: false, error: `${entry.file.path}: ${applied.error}` };
    }
    staged.set(entry.file.path, applied.text);
    totalEditCount += entry.edits.length;
  }

  if (staged.size === 0 || totalEditCount === 0) {
    return { ok: true, fileCount: 0, editCount: 0 };
  }

  for (const path of staged.keys()) {
    const liveFile = findIdeFile(path);
    if (
      !liveFile ||
      liveFile.content !== snap.contents.get(path) ||
      liveFile.version !== snap.versions.get(pathToUri(path))
    ) {
      setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
      return { ok: false, stale: true };
    }
  }

  for (const [path, updatedText] of staged.entries()) {
    const targetFile = findIdeFile(path);
    if (targetFile) {
      targetFile.content = updatedText;
      targetFile.version += 1;
    }
  }
  ideState.workspaceRev += 1;
  ideState.syncedRev = -1;
  invalidateIdeTrim();
  invalidateIdeGraph();

  const active = findIdeFile(ideState.activePath);
  if (active && staged.has(active.path)) {
    ideEditorEl.value = active.content;
    updateIdeCursorReadout();
  }
  renderIdeFileTabs();
  return { ok: true, fileCount: staged.size, editCount: totalEditCount };
}

function decodeSemanticTokens(data, legend) {
  const tokenTypes = Array.isArray(legend && legend.tokenTypes)
    ? legend.tokenTypes
    : [];
  const tokenModifiers = Array.isArray(legend && legend.tokenModifiers)
    ? legend.tokenModifiers
    : [];
  const out = [];
  let line = 0;
  let startChar = 0;
  for (let i = 0; i + 4 < data.length; i += 5) {
    const deltaLine = Number(data[i]);
    const deltaStart = Number(data[i + 1]);
    const length = Number(data[i + 2]);
    const typeIdx = Number(data[i + 3]);
    const modMask = Number(data[i + 4]);
    line += deltaLine;
    startChar = deltaLine === 0 ? startChar + deltaStart : deltaStart;
    const mods = [];
    for (let bit = 0; bit < tokenModifiers.length; bit += 1) {
      if ((modMask & (1 << bit)) !== 0) {
        mods.push(tokenModifiers[bit]);
      }
    }
    out.push({
      line,
      startChar,
      length,
      type: tokenTypes[typeIdx] || `#${typeIdx}`,
      modifiers: mods,
    });
  }
  return out;
}

function renderIdeWorkspaceSymbols(syms) {
  ideWsSymbolsListEl.textContent = "";
  if (!Array.isArray(syms) || syms.length === 0) {
    const empty = document.createElement("div");
    empty.className = "ide-empty-note";
    empty.textContent = "No matching workspace symbols.";
    ideWsSymbolsListEl.appendChild(empty);
    return;
  }
  for (const sym of syms) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "ide-list-item";
    const left = document.createElement("span");
    left.textContent = sym.containerName
      ? `${sym.containerName}.${sym.name}`
      : String(sym.name || "<anon>");
    const right = document.createElement("span");
    right.className = "ide-list-meta";
    const loc = sym.location || {};
    const start = (loc.range && loc.range.start) || { line: 0, character: 0 };
    const shortFile = uriToWorkspacePath(loc.uri || "").replace(/^\/workspace\//, "");
    const kindName = SYMBOL_KIND_NAMES[Number(sym.kind)] || "Symbol";
    right.textContent = `${kindName} · ${shortFile}:${Number(start.line) + 1}`;
    btn.append(left, right);
    btn.addEventListener("click", () => {
      if (loc.uri) {
        jumpToWorkspaceLocation(loc.uri, start.line, start.character);
      }
    });
    ideWsSymbolsListEl.appendChild(btn);
  }
}

async function runIdeRename() {
  ideCompletionsListEl.textContent = "";
  const snap = await ensureAdvancedWorkspaceSynced();
  if (!snap) return;

  const pos = getEditorCursorPos(ideEditorEl);
  const prepId = ideState.rpcId++;
  const prepCall = await sendLspRpc("ide-action", {
    jsonrpc: "2.0",
    id: prepId,
    method: "textDocument/prepareRename",
    params: {
      textDocument: { uri: pathToUri(snap.activePath) },
      position: { line: pos.line, character: pos.character },
    },
  });
  if (!prepCall.ok) return;
  if (
    ideState.workspaceRev !== snap.workspaceRev ||
    client.worker !== snap.workerRef ||
    ideState.activePath !== snap.activePath
  ) {
    setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
    return;
  }
  const prepReply = prepCall.messages.find((m) => m.id === prepId);
  if (prepReply && prepReply.error) {
    setPill(ideStatusEl, "err", "Rename Refused");
    ideInspectorOutputEl.textContent = `prepareRename error (${prepReply.error.code}): ${prepReply.error.message}`;
    return;
  }
  const prepRes = prepReply ? prepReply.result : null;
  if (!prepRes || !prepRes.range) {
    setPill(ideStatusEl, "warn", "Cannot Rename");
    ideInspectorOutputEl.textContent = `Cursor at Ln ${pos.line + 1}, Col ${pos.character + 1} is not on a safe renameable symbol.`;
    return;
  }

  let newName = ideRenameInputEl ? ideRenameInputEl.value.trim() : "";
  if (!newName) {
    if (ideRenameInputEl) {
      ideRenameInputEl.value = prepRes.placeholder || "";
    }
    ideInspectorOutputEl.textContent = `Target ready to rename: '${prepRes.placeholder}'. Enter a new symbol name in the Rename box and click Rename again.`;
    return;
  }

  const renameId = ideState.rpcId++;
  const renameCall = await sendLspRpc("ide-action", {
    jsonrpc: "2.0",
    id: renameId,
    method: "textDocument/rename",
    params: {
      textDocument: {
        uri: pathToUri(snap.activePath),
        version: snap.versions.get(pathToUri(snap.activePath)),
      },
      position: { line: pos.line, character: pos.character },
      newName,
    },
  });
  if (!renameCall.ok) return;
  if (
    ideState.workspaceRev !== snap.workspaceRev ||
    client.worker !== snap.workerRef ||
    ideState.activePath !== snap.activePath
  ) {
    setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
    return;
  }
  const renameReply = renameCall.messages.find((m) => m.id === renameId);
  if (renameReply && renameReply.error) {
    setPill(ideStatusEl, "err", "Rename Rejected");
    ideInspectorOutputEl.textContent = `Rename error (${renameReply.error.code}): ${renameReply.error.message}`;
    return;
  }

  const applied = applyWorkspaceEditAtomic(renameReply ? renameReply.result : null, snap);
  if (!applied.ok) {
    if (!applied.stale) {
      setPill(ideStatusEl, "err", "Rename Aborted");
      ideInspectorOutputEl.textContent = `Atomic edit rejected: ${applied.error}`;
    }
    return;
  }
  if (applied.editCount === 0) {
    ideInspectorOutputEl.textContent = "Rename is a no-op (newName matches existing name).";
    return;
  }
  ideInspectorOutputEl.textContent = `Renamed '${prepRes.placeholder}' -> '${newName}' (${applied.editCount} edits across ${applied.fileCount} file${applied.fileCount === 1 ? "" : "s"}).`;
  ideTimingEl.textContent = formatMs(renameCall.resp.durationMs);
  await bootstrapIdeLsp({ forceReset: true });
  runIdeGraph();
}

async function runIdeWorkspaceSymbols() {
  const snap = await ensureAdvancedWorkspaceSynced();
  if (!snap) return;
  const query = ideWsQueryEl ? ideWsQueryEl.value : "";
  const rpcId = ideState.rpcId++;
  const call = await sendLspRpc("ide-ws-symbols", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "workspace/symbol",
    params: { query },
  });
  if (!call.ok) return;
  if (ideState.workspaceRev !== snap.workspaceRev || client.worker !== snap.workerRef) {
    return;
  }
  const reply = call.messages.find((m) => m.id === rpcId);
  if (reply && reply.error) {
    ideInspectorOutputEl.textContent = `workspace/symbol error (${reply.error.code}): ${reply.error.message}`;
    return;
  }
  const syms = reply && Array.isArray(reply.result) ? reply.result : [];
  renderIdeWorkspaceSymbols(syms);
  ideTimingEl.textContent = formatMs(call.resp.durationMs);
}

async function runIdeSemanticTokens() {
  ideCompletionsListEl.textContent = "";
  const snap = await ensureAdvancedWorkspaceSynced();
  if (!snap) return;
  const rpcId = ideState.rpcId++;
  const call = await sendLspRpc("ide-action", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/semanticTokens/full",
    params: {
      textDocument: { uri: pathToUri(snap.activePath) },
    },
  });
  if (!call.ok) return;
  if (
    ideState.workspaceRev !== snap.workspaceRev ||
    client.worker !== snap.workerRef ||
    ideState.activePath !== snap.activePath
  ) {
    setPill(ideStatusEl, "warn", "Tokens Stale (discarded)");
    return;
  }
  const reply = call.messages.find((m) => m.id === rpcId);
  if (reply && reply.error) {
    ideInspectorOutputEl.textContent = `semanticTokens error (${reply.error.code}): ${reply.error.message}`;
    return;
  }
  const data =
    reply && reply.result && Array.isArray(reply.result.data)
      ? reply.result.data
      : [];
  const decoded = decodeSemanticTokens(data, ideState.semanticLegend);
  const preview = decoded.slice(0, 40).map((tok) => {
    const modSuffix = tok.modifiers.length > 0 ? ` [${tok.modifiers.join(",")}]` : "";
    return `L${tok.line + 1}:${tok.startChar + 1} len=${tok.length} ${tok.type}${modSuffix}`;
  });
  const suffix = decoded.length > 40 ? `\n… (+${decoded.length - 40} more)` : "";
  ideInspectorOutputEl.textContent = `Semantic Tokens (${decoded.length}):\n${preview.join("\n")}${suffix}`;
  ideTimingEl.textContent = formatMs(call.resp.durationMs);
}

async function runIdeTrim() {
  const startRev = ideState.workspaceRev;
  setPill(ideProofBadgeEl, "running", "Trimming & Proving…");
  const targetPath = resolveIdeTargetPath();
  const resp = await client.call("ide-trim", "trim_workspace", {
    files: ideState.files.map((f) => ({ path: f.path, content: f.content })),
    targetPath,
  });
  if (resp.stale) {
    return;
  }
  if (handleIdeWorkerFailure(resp, "Trim")) {
    setPill(ideProofBadgeEl, "err", "Trim Interrupted");
    return;
  }
  if (ideState.workspaceRev !== startRev) {
    setPill(ideProofBadgeEl, "warn", "Stale (discarded)");
    invalidateIdeTrim();
    return;
  }
  const res = resp.result;
  if (!res || !res.ok) {
    setPill(ideProofBadgeEl, "err", "Trim Failed");
    invalidateIdeTrim();
    const errs = res && Array.isArray(res.errors) ? res.errors : [];
    ideTrimDiffPreEl.textContent =
      errs.map((e) => `${formatPath(e.path)}: ${e.message}`).join("\n") ||
      "Trim failed.";
    return;
  }

  ideTimingEl.textContent = formatMs(resp.durationMs);
  const trimmedFiles = Array.isArray(res.files) ? res.files : [];
  const diffs = trimmedFiles
    .filter((f) => f && f.changed)
    .map((f) => {
      const removed =
        Array.isArray(f.removed_paths) && f.removed_paths.length > 0
          ? `# Removed: ${f.removed_paths.join(", ")}\n`
          : "";
      return `=== ${f.path} ===\n${removed}${f.diff || f.trimmed || ""}`;
    });

  if (res.changed && res.proof_verified) {
    setPill(
      ideProofBadgeEl,
      "ok",
      `Equivalence Proven (${res.probes_used ?? 0} probes)`,
    );
    ideTrimDiffPreEl.textContent = diffs.join("\n\n");
    ideState.lastTrim = { rev: startRev, files: trimmedFiles };
    ideApplyTrimBtnEl.disabled = false;
  } else if (res.changed) {
    setPill(ideProofBadgeEl, "warn", "Changed (Proof Unverified)");
    ideTrimDiffPreEl.textContent = diffs.join("\n\n");
    invalidateIdeTrim();
  } else {
    setPill(ideProofBadgeEl, "ok", "Already Minimal (0 redundant)");
    ideTrimDiffPreEl.textContent = "No redundant concrete fields found.";
    invalidateIdeTrim();
  }
}

function applyIdeTrimmed() {
  if (!ideState.lastTrim || ideState.lastTrim.rev !== ideState.workspaceRev) {
    invalidateIdeTrim();
    return;
  }
  let appliedCount = 0;
  for (const tf of ideState.lastTrim.files) {
    if (!tf || !tf.changed || typeof tf.trimmed !== "string") {
      continue;
    }
    const existing = findIdeFile(tf.path);
    if (existing) {
      existing.content = tf.trimmed;
      existing.version += 1;
      appliedCount += 1;
    }
  }
  ideState.workspaceRev += 1;
  ideState.syncedRev = -1;
  invalidateIdeTrim();
  invalidateIdeGraph();
  const active = findIdeFile(ideState.activePath);
  if (active) {
    ideEditorEl.value = active.content;
    updateIdeCursorReadout();
  }
  setPill(ideProofBadgeEl, "ok", `Applied (${appliedCount} file${appliedCount === 1 ? "" : "s"})`);
  bootstrapIdeLsp();
  runIdeGraph();
}

function setIdeGraphFormatButtons(fmt) {
  const map = {
    svg: ideGraphSvgBtnEl,
    mermaid: ideGraphMermaidBtnEl,
    dot: ideGraphDotBtnEl,
    json: ideGraphJsonBtnEl,
  };
  for (const [k, btn] of Object.entries(map)) {
    const active = k === fmt;
    btn.classList.toggle("is-active", active);
    btn.setAttribute("aria-pressed", active ? "true" : "false");
  }
}

function shortIdeGraphLabel(rawLabel, isRoot) {
  const text = String(rawLabel || "");
  if (text.length <= 28) {
    return isRoot ? `${text} (root)` : text;
  }
  const idx = text.indexOf("/");
  const compact = idx >= 0 && text.length - idx <= 26 ? `…${text.slice(idx)}` : `${text.slice(0, 25)}…`;
  return isRoot ? `${compact} (root)` : compact;
}

function renderIdeGraphSvg(graph, nodeFiles) {
  ideGraphSvgWrapEl.textContent = "";
  const nodes = Array.isArray(graph && graph.nodes) ? graph.nodes : [];
  const edges = Array.isArray(graph && graph.edges) ? graph.edges : [];
  if (nodes.length === 0) {
    const p = document.createElement("p");
    p.className = "hint";
    p.textContent = "No package dependency nodes found for the active package.";
    ideGraphSvgWrapEl.appendChild(p);
    return;
  }
  if (nodes.length > MAX_GRAPH_SVG_NODES || edges.length > MAX_GRAPH_SVG_EDGES) {
    const p = document.createElement("p");
    p.className = "hint";
    p.textContent =
      `Graph has ${nodes.length} nodes and ${edges.length} edges (SVG limit: ${MAX_GRAPH_SVG_NODES} nodes, ${MAX_GRAPH_SVG_EDGES} edges). Switch to Mermaid, DOT, or JSON view.`;
    ideGraphSvgWrapEl.appendChild(p);
    return;
  }

  const rootId = typeof graph.root === "string" ? graph.root : "";
  const adj = new Map();
  for (const n of nodes) {
    adj.set(n.id, []);
  }
  for (const e of edges) {
    if (e && adj.has(e.from) && adj.has(e.to)) {
      adj.get(e.from).push(e.to);
    }
  }
  const levelMap = new Map();
  const queue = [];
  if (rootId && adj.has(rootId)) {
    levelMap.set(rootId, 0);
    queue.push(rootId);
  }
  let head = 0;
  while (head < queue.length) {
    const cur = queue[head++];
    const nextLvl = (levelMap.get(cur) || 0) + 1;
    for (const dst of adj.get(cur) || []) {
      if (!levelMap.has(dst)) {
        levelMap.set(dst, nextLvl);
        queue.push(dst);
      }
    }
  }
  let maxLvl = 0;
  for (const lvl of levelMap.values()) {
    if (lvl > maxLvl) {
      maxLvl = lvl;
    }
  }
  for (const n of nodes) {
    if (!levelMap.has(n.id)) {
      levelMap.set(n.id, n.is_stdlib ? maxLvl + 1 : 0);
    }
  }

  const columns = new Map();
  for (const n of nodes) {
    const col = levelMap.get(n.id) || 0;
    if (!columns.has(col)) {
      columns.set(col, []);
    }
    columns.get(col).push(n);
  }
  const colIndices = Array.from(columns.keys()).sort((a, b) => a - b);
  let maxRows = 1;
  for (const arr of columns.values()) {
    if (arr.length > maxRows) {
      maxRows = arr.length;
    }
  }

  const nodeW = 210;
  const nodeH = 40;
  const colGap = 64;
  const rowGap = 20;
  const padX = 20;
  const padY = 20;
  const svgWidth = Math.max(460, padX * 2 + colIndices.length * nodeW + Math.max(0, colIndices.length - 1) * colGap);
  const svgHeight = Math.max(130, padY * 2 + maxRows * nodeH + Math.max(0, maxRows - 1) * rowGap);

  const posMap = new Map();
  colIndices.forEach((colKey, colIdx) => {
    const colNodes = columns.get(colKey);
    const colHeight = colNodes.length * nodeH + Math.max(0, colNodes.length - 1) * rowGap;
    const startY = Math.round((svgHeight - colHeight) / 2);
    const x = padX + colIdx * (nodeW + colGap);
    colNodes.forEach((n, rowIdx) => {
      posMap.set(n.id, {
        node: n,
        x,
        y: startY + rowIdx * (nodeH + rowGap),
      });
    });
  });

  const SVG_NS = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("class", "ide-graph-svg");
  svg.setAttribute("viewBox", `0 0 ${svgWidth} ${svgHeight}`);
  svg.setAttribute("role", "img");
  svg.setAttribute("aria-label", "Package dependency graph");

  const defs = document.createElementNS(SVG_NS, "defs");
  const marker = document.createElementNS(SVG_NS, "marker");
  marker.setAttribute("id", "ide-graph-arrow");
  marker.setAttribute("viewBox", "0 0 10 10");
  marker.setAttribute("refX", "9");
  marker.setAttribute("refY", "5");
  marker.setAttribute("markerWidth", "6");
  marker.setAttribute("markerHeight", "6");
  marker.setAttribute("orient", "auto");
  const arrowPath = document.createElementNS(SVG_NS, "path");
  arrowPath.setAttribute("d", "M 0 1 L 10 5 L 0 9 z");
  arrowPath.setAttribute("fill", "#8b949e");
  marker.appendChild(arrowPath);
  defs.appendChild(marker);
  svg.appendChild(defs);

  const edgeGroup = document.createElementNS(SVG_NS, "g");
  for (const e of edges) {
    const src = posMap.get(e.from);
    const dst = posMap.get(e.to);
    if (!src || !dst) {
      continue;
    }
    const x1 = src.x + nodeW;
    const y1 = src.y + nodeH / 2;
    const x2 = dst.x;
    const y2 = dst.y + nodeH / 2;
    const cx = Math.round((x1 + x2) / 2);
    const pathEl = document.createElementNS(SVG_NS, "path");
    const isStdlibEdge = Boolean(dst.node && dst.node.is_stdlib);
    pathEl.setAttribute(
      "class",
      isStdlibEdge ? "ide-graph-edge ide-graph-edge-stdlib" : "ide-graph-edge",
    );
    pathEl.setAttribute("d", `M ${x1} ${y1} C ${cx} ${y1}, ${cx} ${y2}, ${x2} ${y2}`);
    pathEl.setAttribute("marker-end", "url(#ide-graph-arrow)");
    edgeGroup.appendChild(pathEl);
  }
  svg.appendChild(edgeGroup);

  const nodeGroup = document.createElementNS(SVG_NS, "g");
  for (const n of nodes) {
    const pos = posMap.get(n.id);
    if (!pos) {
      continue;
    }
    const isRoot = Boolean(rootId && n.id === rootId);
    const isStdlib = Boolean(n.is_stdlib);
    const fileTarget =
      !isStdlib && nodeFiles && typeof nodeFiles[n.id] === "string"
        ? nodeFiles[n.id]
        : "";
    const g = document.createElementNS(SVG_NS, "g");
    const cls = [
      "ide-graph-node",
      isRoot ? "ide-graph-node-root" : isStdlib ? "ide-graph-node-stdlib" : "ide-graph-node-local",
      fileTarget ? "ide-graph-node-clickable" : "",
    ]
      .filter(Boolean)
      .join(" ");
    g.setAttribute("class", cls);
    g.setAttribute("data-node-id", n.id);
    if (fileTarget) {
      g.setAttribute("data-file-target", fileTarget);
      g.setAttribute("tabindex", "0");
      g.setAttribute("role", "button");
      g.setAttribute("aria-label", `Open ${fileTarget}`);
      const openFile = () => {
        selectIdeFile(fileTarget);
      };
      g.addEventListener("click", openFile);
      g.addEventListener("keydown", (ev) => {
        if (ev.key === "Enter" || ev.key === " ") {
          ev.preventDefault();
          openFile();
        }
      });
    }

    const rect = document.createElementNS(SVG_NS, "rect");
    rect.setAttribute("x", String(pos.x));
    rect.setAttribute("y", String(pos.y));
    rect.setAttribute("width", String(nodeW));
    rect.setAttribute("height", String(nodeH));
    g.appendChild(rect);

    const textEl = document.createElementNS(SVG_NS, "text");
    textEl.setAttribute("class", "ide-graph-node-label");
    textEl.setAttribute("x", String(pos.x + nodeW / 2));
    textEl.setAttribute("y", String(pos.y + nodeH / 2));
    textEl.textContent = shortIdeGraphLabel(n.label || n.id, isRoot);
    g.appendChild(textEl);

    const titleEl = document.createElementNS(SVG_NS, "title");
    titleEl.textContent = fileTarget ? `${n.id} (${fileTarget})` : n.id;
    g.appendChild(titleEl);

    nodeGroup.appendChild(g);
  }
  svg.appendChild(nodeGroup);
  ideGraphSvgWrapEl.appendChild(svg);
}

function renderIdeGraphResult(res, displayFmt, durationLabel) {
  ideGraphState.copySeq += 1;
  if (copyOrigLabelMap.has(ideGraphCopyBtnEl)) {
    ideGraphCopyBtnEl.textContent = copyOrigLabelMap.get(ideGraphCopyBtnEl);
  }
  let nodeCount = 0;
  let edgeCount = 0;
  if (displayFmt === "svg") {
    ideGraphSvgWrapEl.hidden = false;
    ideGraphOutputPreEl.hidden = true;
    ideGraphOutputPreEl.textContent = "";
    const graph = res.graph || { nodes: [], edges: [] };
    nodeCount = Array.isArray(graph.nodes) ? graph.nodes.length : 0;
    edgeCount = Array.isArray(graph.edges) ? graph.edges.length : 0;
    renderIdeGraphSvg(graph, res.node_files || {});
    ideGraphState.lastCopyText = JSON.stringify(
      { graph: res.graph, node_files: res.node_files || {} },
      null,
      2,
    );
  } else {
    ideGraphSvgWrapEl.hidden = true;
    ideGraphSvgWrapEl.textContent = "";
    ideGraphOutputPreEl.hidden = false;
    if (displayFmt === "json") {
      const pretty = JSON.stringify(
        { graph: res.graph, node_files: res.node_files || {} },
        null,
        2,
      );
      ideGraphOutputPreEl.textContent = pretty;
      ideGraphState.lastCopyText = pretty;
      const graph = res.graph || {};
      nodeCount = Array.isArray(graph.nodes) ? graph.nodes.length : 0;
      edgeCount = Array.isArray(graph.edges) ? graph.edges.length : 0;
    } else {
      const out = typeof res.output === "string" ? res.output : "";
      ideGraphOutputPreEl.textContent = out;
      ideGraphState.lastCopyText = out;
    }
  }
  ideGraphCopyBtnEl.disabled = !ideGraphState.lastCopyText;
  const countSummary =
    displayFmt === "svg" || displayFmt === "json"
      ? `${nodeCount} pkg${nodeCount === 1 ? "" : "s"} / ${edgeCount} edge${edgeCount === 1 ? "" : "s"}`
      : displayFmt.toUpperCase();
  setPill(ideGraphStatusEl, "ok", `${countSummary} (${durationLabel})`);
}

async function runIdeGraph({ format } = {}) {
  const cur = findIdeFile(ideState.activePath);
  if (cur && cur.content !== ideEditorEl.value) {
    cur.content = ideEditorEl.value;
    cur.version += 1;
    ideState.workspaceRev += 1;
    invalidateIdeTrim();
    invalidateIdeGraph();
  }
  if (format) {
    ideGraphState.format = format;
  }
  const displayFmt = ideGraphState.format || "svg";
  setIdeGraphFormatButtons(displayFmt);

  const includeStdlib = Boolean(ideGraphStdlibEl.checked);
  const startRev = ideState.workspaceRev;
  const targetPath = resolveIdeTargetPath();
  const apiFmt = displayFmt === "svg" ? "json" : displayFmt;
  const reqSeq = ++ideGraphState.seq;
  const cacheKey = `${startRev}:${targetPath}:${includeStdlib ? 1 : 0}:${apiFmt}`;
  const cached = ideGraphState.cache[cacheKey];
  if (cached) {
    renderIdeGraphResult(cached, displayFmt, "cached");
    return;
  }

  ideGraphState.copySeq += 1;
  ideGraphCopyBtnEl.disabled = true;
  if (copyOrigLabelMap.has(ideGraphCopyBtnEl)) {
    ideGraphCopyBtnEl.textContent = copyOrigLabelMap.get(ideGraphCopyBtnEl);
  }
  setPill(ideGraphStatusEl, "running", "Graphing…");

  const resp = await client.call("ide-graph", "dep_graph_workspace", {
    files: ideState.files.map((f) => ({ path: f.path, content: f.content })),
    targetPath,
    includeStdlib,
    format: apiFmt,
  });
  if (
    resp.stale ||
    reqSeq !== ideGraphState.seq ||
    startRev !== ideState.workspaceRev
  ) {
    return;
  }
  if (resp.timedOut) {
    setPill(ideGraphStatusEl, "err", "Graph Timed Out");
    ideGraphSvgWrapEl.hidden = true;
    ideGraphOutputPreEl.hidden = false;
    ideGraphOutputPreEl.textContent = resp.message || "Dependency graph timed out.";
    return;
  }
  if (resp.interrupted || resp.cancelled) {
    setPill(ideGraphStatusEl, "warn", "Graph Interrupted");
    return;
  }
  const res = resp.result;
  if (!res || !res.ok) {
    setPill(ideGraphStatusEl, "err", "Graph Failed");
    ideGraphSvgWrapEl.hidden = true;
    ideGraphOutputPreEl.hidden = false;
    const errs = res && Array.isArray(res.errors) ? res.errors : [];
    ideGraphOutputPreEl.textContent =
      errs.map((e) => `${formatPath(e.path)}: ${e.message}`).join("\n") ||
      "Failed to build dependency graph.";
    return;
  }
  ideGraphState.cache[cacheKey] = res;
  renderIdeGraphResult(res, displayFmt, formatMs(resp.durationMs));
}

idePresetEl.addEventListener("change", () => loadIdePreset(idePresetEl.value));
$("btn-ide-reset").addEventListener("click", () => loadIdePreset(idePresetEl.value));
$("btn-ide-add-file").addEventListener("click", () => addIdeExtraFile());
$("btn-ide-hover").addEventListener("click", () => runIdeHover());
$("btn-ide-definition").addEventListener("click", () => runIdeDefinition());
$("btn-ide-references").addEventListener("click", () => runIdeReferences());
$("btn-ide-complete").addEventListener("click", () => runIdeComplete());
$("btn-ide-format").addEventListener("click", () => runIdeFormat());
$("btn-ide-rename").addEventListener("click", () => runIdeRename());
$("btn-ide-tokens").addEventListener("click", () => runIdeSemanticTokens());
if (ideWsSearchBtnEl) {
  ideWsSearchBtnEl.addEventListener("click", () => runIdeWorkspaceSymbols());
}
if (ideWsQueryEl) {
  ideWsQueryEl.addEventListener("keydown", (e) => {
    if (e.key === "Enter") {
      runIdeWorkspaceSymbols();
    }
  });
}
$("btn-ide-trim").addEventListener("click", () => runIdeTrim());
ideApplyTrimBtnEl.addEventListener("click", () => applyIdeTrimmed());
ideGraphBtnEl.addEventListener("click", () => runIdeGraph());
ideGraphStdlibEl.addEventListener("change", () => runIdeGraph());
ideGraphSvgBtnEl.addEventListener("click", () => runIdeGraph({ format: "svg" }));
ideGraphMermaidBtnEl.addEventListener("click", () => runIdeGraph({ format: "mermaid" }));
ideGraphDotBtnEl.addEventListener("click", () => runIdeGraph({ format: "dot" }));
ideGraphJsonBtnEl.addEventListener("click", () => runIdeGraph({ format: "json" }));
ideGraphCopyBtnEl.addEventListener("click", () => {
  const capturedSeq = ideGraphState.seq;
  const capturedCopySeq = ideGraphState.copySeq;
  const capturedRev = ideState.workspaceRev;
  copyText(
    ideGraphState.lastCopyText,
    ideGraphCopyBtnEl,
    () =>
      capturedSeq === ideGraphState.seq &&
      capturedCopySeq === ideGraphState.copySeq &&
      capturedRev === ideState.workspaceRev,
  );
});

ideEditorEl.addEventListener("input", onIdeEditorInput);
ideEditorEl.addEventListener("click", updateIdeCursorReadout);
ideEditorEl.addEventListener("keyup", updateIdeCursorReadout);

// ---- View 2: Cross-Format Schema Diff & SARIF 2.1.0 Audit ----
const compatPresetEl = $("compat-preset");
const compatOldFmtEl = $("compat-old-format");
const compatNewFmtEl = $("compat-new-format");
const compatDefNameEl = $("compat-def-name");
const compatOldEl = $("compat-old-editor");
const compatNewEl = $("compat-new-editor");
const compatStatusEl = $("compat-status-pill");
const compatSummaryCountsEl = $("compat-summary-counts");
const compatTimingEl = $("compat-timing");
const compatErrorsWrapEl = $("compat-errors-wrap");
const compatErrorsBodyEl = $("compat-errors-body");
const compatChangesBodyEl = $("compat-changes-body");
const compatViewTextBtnEl = $("btn-compat-view-text");
const compatViewMarkdownBtnEl = $("btn-compat-view-markdown");
const compatViewSarifBtnEl = $("btn-compat-view-sarif");
const compatCopyBtnEl = $("btn-compat-copy");
const compatOutputPreEl = $("compat-output-pre");

const compatState = {
  seq: 0,
  deliveredSeq: 0,
  viewMode: "text",
  lastResult: null,
  hasRun: false,
};

function invalidateCompatOutput() {
  compatState.lastResult = null;
  compatCopyBtnEl.disabled = true;
}

function renderCompatOutputPane() {
  if (!compatState.lastResult || compatState.deliveredSeq !== compatState.seq) {
    if (!compatState.lastResult) {
      compatOutputPreEl.textContent = "";
    }
    compatCopyBtnEl.disabled = true;
    return;
  }
  let text = compatState.lastResult.text;
  if (compatState.viewMode === "markdown") {
    text = compatState.lastResult.markdown;
  } else if (compatState.viewMode === "sarif") {
    text = compatState.lastResult.sarif;
  }
  compatOutputPreEl.textContent = String(text || "");
  compatCopyBtnEl.disabled = !compatOutputPreEl.textContent;
}

function setCompatViewMode(mode) {
  compatState.viewMode =
    mode === "sarif" || mode === "markdown" ? mode : "text";
  compatViewTextBtnEl.className =
    compatState.viewMode === "text"
      ? "btn btn-sm btn-primary"
      : "btn btn-sm btn-secondary";
  compatViewMarkdownBtnEl.className =
    compatState.viewMode === "markdown"
      ? "btn btn-sm btn-primary"
      : "btn btn-sm btn-secondary";
  compatViewSarifBtnEl.className =
    compatState.viewMode === "sarif"
      ? "btn btn-sm btn-primary"
      : "btn btn-sm btn-secondary";
  renderCompatOutputPane();
}

function clearCompatResults() {
  compatChangesBodyEl.textContent = "";
  compatSummaryCountsEl.textContent = "";
  compatState.lastResult = null;
  renderCompatOutputPane();
}

function renderCompatChangesTable(changes) {
  compatChangesBodyEl.textContent = "";
  if (!Array.isArray(changes) || changes.length === 0) {
    const tr = document.createElement("tr");
    const td = document.createElement("td");
    td.setAttribute("colspan", "5");
    td.className = "ide-empty-note";
    td.textContent = "No schema differences detected.";
    tr.appendChild(td);
    compatChangesBodyEl.appendChild(tr);
    return;
  }

  for (const ch of changes) {
    const tr = document.createElement("tr");
    const sev = String(ch.severity || "info").toLowerCase();
    if (sev === "breaking") {
      tr.className = "row-conflict";
    } else if (sev === "compatible") {
      tr.className = "row-compatible";
    }

    const tdSev = document.createElement("td");
    const badge = document.createElement("span");
    badge.className = `kind-badge sev-${sev}`;
    badge.textContent = sev;
    tdSev.appendChild(badge);

    const tdKind = document.createElement("td");
    tdKind.className = "cell-code";
    tdKind.textContent = String(ch.kind || "");

    const tdPath = document.createElement("td");
    tdPath.className = "cell-code";
    tdPath.textContent = Array.isArray(ch.path)
      ? formatPath(ch.path)
      : String(ch.path || "<root>");

    const tdRepr = document.createElement("td");
    tdRepr.className = "cell-code";
    const oldRepr = ch.old_repr != null ? String(ch.old_repr) : "—";
    const newRepr = ch.new_repr != null ? String(ch.new_repr) : "—";
    tdRepr.textContent = `${oldRepr} → ${newRepr}`;

    const tdMsg = document.createElement("td");
    tdMsg.textContent = String(ch.message || "");

    tr.append(tdSev, tdKind, tdPath, tdRepr, tdMsg);
    compatChangesBodyEl.appendChild(tr);
  }
}

function loadCompatPreset(key, { run = true } = {}) {
  const p = COMPAT_PRESETS[key] || COMPAT_PRESETS.openapi_breaking;
  compatState.seq += 1;
  invalidateCompatOutput();
  compatOldEl.value = p.oldSource;
  compatNewEl.value = p.newSource;
  compatOldFmtEl.value = p.oldFormat;
  compatNewFmtEl.value = p.newFormat;
  compatDefNameEl.value = p.defName;
  if (run) {
    runCompat();
  }
}

async function runCompat() {
  compatState.hasRun = true;
  const reqSeq = ++compatState.seq;
  invalidateCompatOutput();
  setPill(compatStatusEl, "running", "Comparing…");

  const resp = await client.call("compat", "diff_schemas", {
    oldSource: compatOldEl.value,
    newSource: compatNewEl.value,
    oldFormat: compatOldFmtEl.value,
    newFormat: compatNewFmtEl.value,
    defName: compatDefNameEl.value,
  });

  if (resp.stale) {
    return;
  }
  if (reqSeq !== compatState.seq) {
    setPill(compatStatusEl, "warn", "Stale (discarded)");
    return;
  }
  if (resp.timedOut) {
    setPill(compatStatusEl, "err", "Timed Out");
    compatTimingEl.textContent = "";
    clearCompatResults();
    renderErrorsTable(compatErrorsWrapEl, compatErrorsBodyEl, timeoutErrors(resp));
    return;
  }
  if (resp.interrupted) {
    setPill(compatStatusEl, "warn", "Interrupted");
    compatTimingEl.textContent = "";
    clearCompatResults();
    renderErrorsTable(compatErrorsWrapEl, compatErrorsBodyEl, [
      {
        path: [],
        kind: "Interrupted",
        message:
          resp.message ||
          "Request interrupted by worker restart; re-run to refresh output.",
        line: null,
        column: null,
      },
    ]);
    return;
  }
  if (resp.cancelled) {
    setPill(compatStatusEl, "warn", "Cancelled");
    compatTimingEl.textContent = "";
    clearCompatResults();
    return;
  }

  compatTimingEl.textContent = formatMs(resp.durationMs);
  const res = resp.result;
  if (!res || !res.ok) {
    setPill(compatStatusEl, "err", "Diff Failed");
    clearCompatResults();
    renderErrorsTable(compatErrorsWrapEl, compatErrorsBodyEl, res ? res.errors : []);
    return;
  }

  renderErrorsTable(compatErrorsWrapEl, compatErrorsBodyEl, []);
  const breaking = Number(res.breaking_count || 0);
  const compatible = Number(res.compatible_count || 0);
  const info = Number(res.info_count || 0);
  compatSummaryCountsEl.textContent = `Breaking: ${breaking} · Compatible: ${compatible} · Info: ${info}`;

  if (res.compatible) {
    setPill(compatStatusEl, "ok", "COMPATIBLE");
  } else {
    setPill(compatStatusEl, "err", `BREAKING (${breaking})`);
  }

  renderCompatChangesTable(res.changes);
  compatState.deliveredSeq = reqSeq;
  compatState.lastResult = {
    text: String(res.text || ""),
    markdown: String(res.markdown || ""),
    sarif: String(res.sarif || ""),
  };
  renderCompatOutputPane();
}

const debouncedRunCompat = debounce(runCompat, DEBOUNCE_MS);

compatPresetEl.addEventListener("change", () =>
  loadCompatPreset(compatPresetEl.value),
);
$("btn-compat-run").addEventListener("click", () => runCompat());
compatOldEl.addEventListener("input", () => {
  compatState.seq += 1;
  invalidateCompatOutput();
  debouncedRunCompat();
});
compatNewEl.addEventListener("input", () => {
  compatState.seq += 1;
  invalidateCompatOutput();
  debouncedRunCompat();
});
compatDefNameEl.addEventListener("input", () => {
  compatState.seq += 1;
  invalidateCompatOutput();
  debouncedRunCompat();
});
compatOldFmtEl.addEventListener("change", () => {
  compatState.seq += 1;
  invalidateCompatOutput();
  runCompat();
});
compatNewFmtEl.addEventListener("change", () => {
  compatState.seq += 1;
  invalidateCompatOutput();
  runCompat();
});
compatViewTextBtnEl.addEventListener("click", () => setCompatViewMode("text"));
compatViewMarkdownBtnEl.addEventListener("click", () =>
  setCompatViewMode("markdown"),
);
compatViewSarifBtnEl.addEventListener("click", () => setCompatViewMode("sarif"));
compatCopyBtnEl.addEventListener("click", () => {
  if (
    compatCopyBtnEl.disabled ||
    !compatState.lastResult ||
    compatState.deliveredSeq !== compatState.seq ||
    !compatOutputPreEl.textContent
  ) {
    return;
  }
  copyText(compatOutputPreEl.textContent, compatCopyBtnEl);
});

// ---- View 3: Live vet & Export Workbench ----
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

// ---- View 4: Lattice Convergence Inspector ----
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

// ---- View 5: JSON Schema <-> CUE & Guardrail Stress Lab ----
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
const btnSchemaDepEl = document.getElementById("btn-schema-sample-dependent");
if (btnSchemaDepEl) {
  btnSchemaDepEl.addEventListener("click", () => {
    setEditorValue("schemaDefName", schemaDefNameEl, "#Payment");
    setEditorValue("jsonSchema", schemaJsonEl, SAMPLE_PAYMENT_SCHEMA);
    runImportJsonSchema();
  });
}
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
    def === "#ServiceManifest"
      ? SAMPLE_SCHEMA_DATA
      : def === "#Payment"
        ? SAMPLE_PAYMENT_DATA
        : "{\n  \n}",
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
    source: "recovered: true\nanswer: 40 + 2",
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
loadIdePreset("multi_pkg", { runLsp: panels.ide.classList.contains("active") });
loadCompatPreset("openapi_breaking", {
  run: panels.compat.classList.contains("active"),
});
loadVetPreset("k8s");
loadLatticePreset("overlay");
runImportJsonSchema();
