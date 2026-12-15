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
  if (!el) {
    return;
  }
  const raw = String(text ?? "");
  if (el.dataset) {
    el.dataset.i18nRaw = raw;
  }
  el.className = `status-pill status-${kind}`;
  el.textContent = translateStatusText(raw, studioLang);
}

let studioLang = "en";

const I18N_ZH = {
  "tab.ide": "多文件 IDE",
  "tab.compat": "Schema 对比",
  "tab.vet": "实时校验",
  "tab.lattice": "值格检视",
  "tab.schema": "Schema 与压测",
  "btn.restartWorker": "重启 Worker",
  "title.restartWorker": "取消进行中的求值并重启 CueSmith Web Worker",
  "ide.workspace": "工作区",
  "ide.preset.multi": "多包 cue.mod 工程",
  "ide.preset.trim": "冗余字段裁剪与自证",
  "ide.preset.diag": "诊断与跨文件跳转",
  "btn.reset": "重置",
  "ide.addFile": "新建文件",
  "ide.lsp.hover": "悬停",
  "ide.lsp.def": "定义",
  "ide.lsp.refs": "引用",
  "ide.lsp.complete": "补全",
  "ide.lsp.format": "格式化",
  "ide.lsp.tokens": "令牌",
  "ide.renamePlaceholder": "输入新符号名",
  "ide.lsp.rename": "重命名",
  "title.rename": "跨工作区重命名光标处符号 (F2)",
  "ide.trim": "裁剪工作区",
  "ide.applyTrim": "应用裁剪结果",
  "ide.highlightToggle": "语义高亮",
  "title.highlightToggle": "开关实时 LSP 3.17 语义语法高亮",
  "ide.diagnostics": "诊断",
  "col.file": "文件",
  "col.location": "位置",
  "col.severity": "级别",
  "col.message": "信息",
  "col.path": "路径",
  "col.kind": "类型",
  "col.transition": "变更",
  "ide.symbols": "文档与工作区符号",
  "ide.wsQueryPlaceholder": "搜索工作区符号…",
  "btn.search": "搜索",
  "title.wsSearch": "搜索工作区符号 (Ctrl+Shift+O)",
  "ide.inspector": "检视与补全",
  "ide.trimProof": "Trim 等价自证",
  "ide.depGraph": "包依赖图",
  "ide.includeStdlib": "包含标准库",
  "title.includeStdlib": "在依赖图中显示 CUE 标准库依赖",
  "ide.graph": "生成依赖图",
  "btn.copy": "复制",
  "lbl.preset": "预设",
  "compat.preset.openapi": "OpenAPI 3.0 破坏性变更",
  "compat.preset.cue": "CUE Schema 演进对比",
  "compat.preset.js": "JSON Schema 2020-12 兼容性",
  "compat.oldFmt": "旧格式",
  "compat.newFmt": "新格式",
  "fmt.auto": "自动识别",
  "lbl.defFlag": "-d 定义名",
  "lbl.defShort": "-d 定义",
  "ph.defOptional": "#Def（可选）",
  "compat.run": "对比 Schema",
  "compat.oldTitle": "基线 Schema (Old)",
  "compat.newTitle": "候选 Schema (New)",
  "compat.changes": "兼容性变更明细",
  "compat.reportTitle": "审计报告与 SARIF 2.1.0",
  "compat.viewText": "可读报告",
  "compat.viewMd": "Markdown PR",
  "vet.template": "模板",
  "vet.preset.k8s": "Kubernetes 部署配置",
  "vet.preset.micro": "微服务配置",
  "vet.preset.api": "API 参数校验",
  "vet.injectBad": "注入非法数据",
  "vet.resetPreset": "重置模板",
  "vet.inputFmt": "输入",
  "vet.exportFmt": "导出",
  "vet.indent": "缩进",
  "vet.schemaTitle": "CUE Schema",
  "btn.formatCue": "格式化 CUE",
  "vet.run": "执行校验",
  "vet.resultTitle": "校验结果与诊断",
  "vet.expr": "-e 表达式",
  "vet.exprPh": "可选求值表达式（如 spec.replicas）",
  "lattice.scenario": "场景",
  "lattice.preset.overlay": "Base + Prod 配置叠加",
  "lattice.preset.conflict": "冲突演示",
  "lattice.preset.cross": "跨文件引用",
  "lattice.preset.decimal": "高精度十进制冲突",
  "lattice.run": "检视 A & B",
  "lattice.leftTitle": "配置 A（左侧）",
  "lattice.rightTitle": "配置 B（右侧）",
  "lattice.convTitle": "逐字段值格收敛",
  "lattice.colA": "配置 A",
  "lattice.colB": "配置 B",
  "lattice.colUnified": "统一结果 (A & B)",
  "lattice.outTitle": "统一输出 (A & B)",
  "schema.import": "导入 JSON Schema 为 CUE",
  "schema.export": "导出 CUE 为 JSON Schema",
  "schema.loadVet": "载入到实时校验",
  "schema.jsonTitle": "JSON Schema (Draft-07 / 2020-12)",
  "schema.sample": "载入示例",
  "schema.sampleDep": "依赖与条件关键字",
  "schema.cueTitle": "CUE 定义",
  "stress.title": "有界资源护栏压测实验",
  "stress.subtitle": "在 Web Worker 与 EvalLimits::default() 护栏下运行对抗性输入",
  "title.heartbeat": "主 UI 线程动画帧计数器",
  "stress.disj": "析取爆炸 (2^12 分支)",
  "stress.cycle": "循环引用 (a <-> b)",
  "stress.depth": "深度嵌套 (256 层)",
  "stress.redos": "正则 ReDoS ((a+)+b * 80)",
  "stress.preset": "压测场景",
  "stress.guardrail": "护栏结果",
  "stress.errKind": "错误类别",
  "stress.elapsed": "耗时",
  "stress.diag": "诊断信息",
  "stress.diagDefault": "点击上方任意压测预设，验证 fail-closed 资源护栏。",
  "stress.recovery": "恢复检查",
  "stress.inputTitle": "对抗性 CUE 输入",
};

const EXACT_STATUS_ZH = {
  "Worker: Booting…": "Worker：启动中…",
  "Worker: Ready": "Worker：就绪",
  "Ready": "就绪",
  "Idle": "空闲",
  "Restarted": "已重启",
  "Interrupted": "已中断",
  "Cancelled": "已取消",
  "LSP Error": "LSP 错误",
  "LSP Ready (0 err)": "LSP 就绪 (0 错)",
  "Syncing LSP…": "正在同步 LSP…",
  "LSP Reset Failed": "LSP 重置失败",
  "Analyzing…": "分析中…",
  "Modified (re-trim)": "已修改（需重新裁剪）",
  "Modified (click Graph)": "已修改（点击生成依赖图）",
  "Not trimmed": "未裁剪",
  "Format Stale (discarded)": "格式化响应已过期（已丢弃）",
  "Rename Stale (discarded)": "重命名响应已过期（已丢弃）",
  "Rename Target Unprepared": "未准备重命名目标",
  "Rename Refused": "重命名被拒绝",
  "Cannot Rename": "不可重命名",
  "Rename Rejected": "重命名失败",
  "Rename Aborted": "重命名已中止",
  "Tokens Stale (discarded)": "令牌响应已过期（已丢弃）",
  "Trimming & Proving…": "正在裁剪并自证…",
  "Trim Interrupted": "裁剪被中断",
  "Stale (discarded)": "响应已过期（已丢弃）",
  "Trim Failed": "裁剪失败",
  "Changed (Proof Unverified)": "已改动（未通过自证）",
  "Already Minimal (0 redundant)": "已精简（0 个冗余字段）",
  "Graphing…": "正在生成依赖图…",
  "Graph Timed Out": "依赖图超时",
  "Graph Interrupted": "依赖图已中断",
  "Graph Failed": "依赖图生成失败",
  "Comparing…": "正在对比…",
  "Timed Out": "已超时",
  "Diff Failed": "对比失败",
  "COMPATIBLE": "兼容",
  "Validating…": "校验中…",
  "Expr Error": "表达式错误",
  "PASS (-e)": "通过 (-e)",
  "PASS": "通过",
  "Export Error": "导出错误",
  "Format Timed Out": "格式化超时",
  "Format Error": "格式化错误",
  "Inspecting…": "分析中…",
  "Limit / Error": "受限 / 错误",
  "A: Interrupted": "A：已中断",
  "B: Interrupted": "B：已中断",
  "Importing…": "导入中…",
  "Import Timed Out": "导入超时",
  "Import Failed": "导入失败",
  "Imported → CUE": "已导入 → CUE",
  "Exporting…": "导出中…",
  "Export Timed Out": "导出超时",
  "Export Failed": "导出失败",
  "Exported → Schema": "已导出 → Schema",
  "Guardrail Triggered": "护栏已触发",
  "Unexpected": "未触发预期护栏",
};

function translateStatusText(raw, lang) {
  const s = String(raw ?? "");
  if (lang !== "zh") {
    return s;
  }
  if (Object.prototype.hasOwnProperty.call(EXACT_STATUS_ZH, s)) {
    return EXACT_STATUS_ZH[s];
  }
  let m;
  if ((m = /^(\d+) Diagnostics?$/.exec(s))) {
    return `${m[1]} 条诊断`;
  }
  if ((m = /^Applied \((\d+) files?\)$/.exec(s))) {
    return `已应用 (${m[1]} 个文件)`;
  }
  if ((m = /^BREAKING \((\d+)\)$/.exec(s))) {
    return `破坏性变更 (${m[1]})`;
  }
  if ((m = /^FAIL \((\d+) err\)$/.exec(s))) {
    return `失败 (${m[1]} 错)`;
  }
  if ((m = /^Running (.+)…$/.exec(s))) {
    return `运行中 ${m[1]}…`;
  }
  if ((m = /^(.+) Timed Out$/.exec(s))) {
    return `${m[1]} 超时`;
  }
  return s;
}

const DEFAULT_INSPECTOR_HINT_EN =
  "Place cursor on a symbol and click Hover, Definition, References, Rename (F2), Tokens, or Complete.";
const DEFAULT_INSPECTOR_HINT_ZH =
  "将光标移至符号上，点击“悬停 / 定义 / 引用 / 重命名 (F2) / 令牌 / 补全”。";
const DEFAULT_STRESS_DIAG_EN =
  "Select any stress preset above to verify fail-closed guardrails.";
const DEFAULT_STRESS_DIAG_ZH =
  "点击上方任意压测预设，验证 fail-closed 资源护栏。";

function applyStudioLanguage(lang, { persist = true } = {}) {
  studioLang = lang === "zh" ? "zh" : "en";
  const langEnBtn = $("btn-lang-en");
  const langZhBtn = $("btn-lang-zh");
  if (langEnBtn) {
    const isEn = studioLang === "en";
    langEnBtn.classList.toggle("is-active", isEn);
    langEnBtn.setAttribute("aria-pressed", isEn ? "true" : "false");
  }
  if (langZhBtn) {
    const isZh = studioLang === "zh";
    langZhBtn.classList.toggle("is-active", isZh);
    langZhBtn.setAttribute("aria-pressed", isZh ? "true" : "false");
  }
  if (typeof document.documentElement === "object" && document.documentElement) {
    document.documentElement.lang = studioLang === "zh" ? "zh-CN" : "en";
  }
  if (typeof document.title === "string") {
    document.title = studioLang === "zh" ? "CueSmith 工作室" : "CueSmith Studio";
  }

  for (const el of document.querySelectorAll("[data-i18n]")) {
    const key = el.getAttribute("data-i18n");
    if (!key) continue;
    if (el.dataset && el.dataset.i18nEn === undefined) {
      el.dataset.i18nEn = el.textContent;
    }
    const nextText =
      studioLang === "zh"
        ? I18N_ZH[key] || (el.dataset ? el.dataset.i18nEn : el.textContent)
        : el.dataset && el.dataset.i18nEn !== undefined
          ? el.dataset.i18nEn
          : el.textContent;
    if (nextText !== undefined && el.textContent !== nextText) {
      el.textContent = nextText;
    }
  }
  for (const el of document.querySelectorAll("[data-i18n-placeholder]")) {
    const key = el.getAttribute("data-i18n-placeholder");
    if (!key) continue;
    if (el.dataset && el.dataset.i18nPhEn === undefined) {
      el.dataset.i18nPhEn = el.getAttribute("placeholder") || "";
    }
    const nextPh =
      studioLang === "zh"
        ? I18N_ZH[key] || (el.dataset ? el.dataset.i18nPhEn : "")
        : el.dataset && el.dataset.i18nPhEn !== undefined
          ? el.dataset.i18nPhEn
          : el.getAttribute("placeholder") || "";
    el.setAttribute("placeholder", nextPh);
  }
  for (const el of document.querySelectorAll("[data-i18n-title]")) {
    const key = el.getAttribute("data-i18n-title");
    if (!key) continue;
    if (el.dataset && el.dataset.i18nTitleEn === undefined) {
      el.dataset.i18nTitleEn = el.getAttribute("title") || "";
    }
    const nextTitle =
      studioLang === "zh"
        ? I18N_ZH[key] || (el.dataset ? el.dataset.i18nTitleEn : "")
        : el.dataset && el.dataset.i18nTitleEn !== undefined
          ? el.dataset.i18nTitleEn
          : el.getAttribute("title") || "";
    el.setAttribute("title", nextTitle);
  }
  for (const pill of document.querySelectorAll(".status-pill")) {
    const raw =
      pill.dataset && pill.dataset.i18nRaw !== undefined
        ? pill.dataset.i18nRaw
        : pill.textContent;
    if (pill.dataset && pill.dataset.i18nRaw === undefined) {
      pill.dataset.i18nRaw = String(raw ?? "").trim();
    }
    pill.textContent = translateStatusText(
      pill.dataset ? pill.dataset.i18nRaw : raw,
      studioLang,
    );
  }
  if (
    typeof ideInspectorOutputEl !== "undefined" &&
    ideInspectorOutputEl &&
    (ideInspectorOutputEl.textContent === DEFAULT_INSPECTOR_HINT_EN ||
      ideInspectorOutputEl.textContent === DEFAULT_INSPECTOR_HINT_ZH)
  ) {
    ideInspectorOutputEl.textContent =
      studioLang === "zh" ? DEFAULT_INSPECTOR_HINT_ZH : DEFAULT_INSPECTOR_HINT_EN;
  }
  if (
    typeof stressMessageEl !== "undefined" &&
    stressMessageEl &&
    (stressMessageEl.textContent === DEFAULT_STRESS_DIAG_EN ||
      stressMessageEl.textContent === DEFAULT_STRESS_DIAG_ZH)
  ) {
    stressMessageEl.textContent =
      studioLang === "zh" ? DEFAULT_STRESS_DIAG_ZH : DEFAULT_STRESS_DIAG_EN;
  }
  if (typeof vetDataHeadingEl !== "undefined" && vetDataHeadingEl && typeof vetDataFmtEl !== "undefined" && vetDataFmtEl) {
    const fmt = String(vetDataFmtEl.value || "json").toUpperCase();
    vetDataHeadingEl.textContent =
      studioLang === "zh" ? `数据输入 (${fmt})` : `Data Input (${fmt})`;
  }
  if (persist) {
    try {
      if (typeof localStorage !== "undefined" && localStorage) {
        localStorage.setItem("cuesmith_studio_lang", studioLang);
      }
    } catch (_e) {
      // Ignore storage errors in sandboxed/mock environments.
    }
  }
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
  ideState.syncedDocVersions.clear();
  ideState.inFlightDocSyncs.clear();
  ideState.pendingPostSyncRefresh.clear();
  ideState.lastRefreshedKey = "";
  clearIdeSemanticHighlight();
  clearPendingRename({ clearInput: true });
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
const ideHighlightToggleEl = $("ide-highlight-toggle");
const ideCursorPosEl = $("ide-cursor-pos");
const ideEditorStageEl = $("ide-editor-stage");
const ideHighlightBackdropEl = $("ide-highlight-backdrop");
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
const MAX_HIGHLIGHT_CHARS = 100000;
const MAX_SEMANTIC_TOKEN_INTS = 25000;
const MAX_HIGHLIGHT_DOM_NODES = 12000;
const ALLOWED_SEMANTIC_TOKEN_TYPES = new Set([
  "namespace",
  "type",
  "struct",
  "property",
  "variable",
  "function",
  "keyword",
  "string",
  "number",
  "operator",
  "comment",
  "decorator",
]);
const ALLOWED_SEMANTIC_TOKEN_MODIFIERS = new Set([
  "declaration",
  "definition",
  "readonly",
  "defaultLibrary",
]);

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
  syncedDocVersions: new Map(),
  inFlightDocSyncs: new Map(),
  pendingPostSyncRefresh: new Map(),
  lastRefreshedKey: "",
  highlightEpoch: 0,
  manualTokensSeq: 0,
  pendingRename: null,
  activeRenameAttempt: null,
  staleRenameInputLock: null,
  renamePrepareEpoch: 0,
  renameInFlight: false,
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
  const movedFromPending =
    ideState.pendingRename &&
    (ideState.pendingRename.activePath !== ideState.activePath ||
      ideState.pendingRename.workspaceRev !== ideState.workspaceRev ||
      ideState.pendingRename.position.line !== pos.line ||
      ideState.pendingRename.position.character !== pos.character);
  const movedFromAttempt =
    ideState.activeRenameAttempt &&
    (ideState.activeRenameAttempt.path !== ideState.activePath ||
      ideState.activeRenameAttempt.workspaceRev !== ideState.workspaceRev ||
      ideState.activeRenameAttempt.position.line !== pos.line ||
      ideState.activeRenameAttempt.position.character !== pos.character);
  if (movedFromPending || movedFromAttempt) {
    clearPendingRename();
  }
}

function syncIdeBackdropMetrics() {
  if (!ideEditorEl || !ideHighlightBackdropEl) {
    return;
  }
  if (
    ideHighlightBackdropEl.style &&
    typeof ideEditorEl.clientWidth === "number" &&
    ideEditorEl.clientWidth > 0
  ) {
    ideHighlightBackdropEl.style.width = `${ideEditorEl.clientWidth}px`;
  }
  if (
    ideHighlightBackdropEl.style &&
    typeof ideEditorEl.clientHeight === "number" &&
    ideEditorEl.clientHeight > 0
  ) {
    ideHighlightBackdropEl.style.height = `${ideEditorEl.clientHeight}px`;
  }
  ideHighlightBackdropEl.scrollTop = Number(ideEditorEl.scrollTop) || 0;
  ideHighlightBackdropEl.scrollLeft = Number(ideEditorEl.scrollLeft) || 0;
}

function clearIdeSemanticHighlight({ bumpEpoch = true } = {}) {
  if (bumpEpoch) {
    ideState.highlightEpoch += 1;
  }
  if (ideEditorStageEl && ideEditorStageEl.classList) {
    ideEditorStageEl.classList.remove("has-semantic-tokens");
  }
  if (ideHighlightBackdropEl) {
    ideHighlightBackdropEl.textContent = "";
  }
}

function clearPendingRename({
  bumpEpoch = true,
  captureStaleInput = Boolean(ideState.pendingRename || ideState.activeRenameAttempt),
  clearInput = false,
} = {}) {
  if (bumpEpoch) {
    ideState.renamePrepareEpoch += 1;
  }
  if (clearInput) {
    if (ideRenameInputEl) {
      ideRenameInputEl.value = "";
    }
    ideState.staleRenameInputLock = null;
  } else if (captureStaleInput && ideRenameInputEl) {
    const val = ideRenameInputEl.value.trim();
    if (val) {
      ideState.staleRenameInputLock = val;
    }
  }
  ideState.pendingRename = null;
  ideState.activeRenameAttempt = null;
}

function captureIdeCursorContext() {
  const path = ideState.activePath;
  const file = findIdeFile(path);
  return {
    path,
    uri: pathToUri(path),
    workspaceRev: ideState.workspaceRev,
    documentVersion: file ? file.version : -1,
    position: getEditorCursorPos(ideEditorEl),
    workerRef: client.worker,
  };
}

function isIdeCursorContextLive(ctx, { checkCursor = true } = {}) {
  if (!ctx) return false;
  const file = findIdeFile(ctx.path);
  if (!file) return false;
  if (
    ideState.activePath !== ctx.path ||
    ideState.workspaceRev !== ctx.workspaceRev ||
    file.version !== ctx.documentVersion ||
    client.worker !== ctx.workerRef
  ) {
    return false;
  }
  if (checkCursor) {
    const curPos = getEditorCursorPos(ideEditorEl);
    if (curPos.line !== ctx.position.line || curPos.character !== ctx.position.character) {
      return false;
    }
  }
  return true;
}

function flushPostSyncRefresh(docPath) {
  const pending = ideState.pendingPostSyncRefresh.get(docPath);
  if (!pending) return;
  const live = findIdeFile(docPath);
  if (
    !live ||
    ideState.activePath !== docPath ||
    live.version !== pending.ver ||
    ideState.lspWorkerRef !== pending.worker ||
    client.worker !== pending.worker ||
    ideState.syncedDocVersions.get(docPath) !== pending.ver
  ) {
    ideState.pendingPostSyncRefresh.delete(docPath);
    return;
  }
  const key = `${docPath}@${pending.ver}@${ideState.workspaceRev}`;
  if (ideState.lastRefreshedKey === key) {
    ideState.pendingPostSyncRefresh.delete(docPath);
    return;
  }
  ideState.pendingPostSyncRefresh.delete(docPath);
  void refreshActiveSymbols().then((ok) => {
    const cur = findIdeFile(docPath);
    if (
      ok &&
      cur &&
      cur.version === pending.ver &&
      ideState.activePath === docPath &&
      ideState.lspWorkerRef === pending.worker &&
      client.worker === pending.worker &&
      ideState.syncedDocVersions.get(docPath) === pending.ver
    ) {
      void requestActiveSemanticTokensQuiet();
    }
  });
}

function isInsideSurrogatePair(str, idx) {
  if (idx <= 0 || idx >= str.length) {
    return false;
  }
  const hi = str.charCodeAt(idx - 1);
  const lo = str.charCodeAt(idx);
  return hi >= 0xd800 && hi <= 0xdbff && lo >= 0xdc00 && lo <= 0xdfff;
}

function decodeSemanticTokensStrict(data, legend) {
  if (
    !Array.isArray(data) ||
    data.length % 5 !== 0 ||
    data.length > MAX_SEMANTIC_TOKEN_INTS
  ) {
    return { ok: false, tokens: [] };
  }
  const tokenTypes = Array.isArray(legend && legend.tokenTypes)
    ? legend.tokenTypes
    : [];
  const tokenModifiers = Array.isArray(legend && legend.tokenModifiers)
    ? legend.tokenModifiers
    : [];
  const maxModMask =
    tokenModifiers.length >= 31 ? 0x7fffffff : (1 << tokenModifiers.length) - 1;
  const tokens = [];
  let line = 0;
  let startChar = 0;
  for (let i = 0; i < data.length; i += 5) {
    const deltaLine = data[i];
    const deltaStart = data[i + 1];
    const length = data[i + 2];
    const typeIdx = data[i + 3];
    const modMask = data[i + 4];
    if (
      !Number.isSafeInteger(deltaLine) ||
      !Number.isSafeInteger(deltaStart) ||
      !Number.isSafeInteger(length) ||
      !Number.isSafeInteger(typeIdx) ||
      !Number.isSafeInteger(modMask) ||
      deltaLine < 0 ||
      deltaStart < 0 ||
      length <= 0 ||
      typeIdx < 0 ||
      typeIdx >= tokenTypes.length ||
      modMask < 0 ||
      modMask > maxModMask
    ) {
      return { ok: false, tokens: [] };
    }
    line += deltaLine;
    startChar = deltaLine === 0 ? startChar + deltaStart : deltaStart;
    const mods = [];
    for (let bit = 0; bit < tokenModifiers.length; bit += 1) {
      if ((modMask & (1 << bit)) !== 0) {
        mods.push(String(tokenModifiers[bit]));
      }
    }
    tokens.push({
      line,
      startChar,
      length,
      type: String(tokenTypes[typeIdx] || ""),
      modifiers: mods,
    });
  }
  return { ok: true, tokens };
}

function createBackdropNodeText(str) {
  if (typeof document.createTextNode === "function") {
    return document.createTextNode(str);
  }
  const span = document.createElement("span");
  span.textContent = str;
  return span;
}

function renderSemanticHighlightBackdrop(text, tokens) {
  if (
    !ideHighlightBackdropEl ||
    !ideEditorStageEl ||
    typeof text !== "string" ||
    text.length > MAX_HIGHLIGHT_CHARS ||
    !Array.isArray(tokens) ||
    tokens.length === 0
  ) {
    clearIdeSemanticHighlight({ bumpEpoch: false });
    return false;
  }

  const lines = [];
  let pos = 0;
  while (pos <= text.length) {
    const lf = text.indexOf("\n", pos);
    if (lf === -1) {
      lines.push({
        text: text.slice(pos),
        sep: "",
      });
      break;
    }
    const hasCr = lf > pos && text.charCodeAt(lf - 1) === 13;
    lines.push({
      text: text.slice(pos, hasCr ? lf - 1 : lf),
      sep: hasCr ? "\r\n" : "\n",
    });
    pos = lf + 1;
    if (pos === text.length) {
      lines.push({ text: "", sep: "" });
      break;
    }
  }

  const byLine = new Map();
  for (const tok of tokens) {
    if (
      !tok ||
      !Number.isSafeInteger(tok.line) ||
      !Number.isSafeInteger(tok.startChar) ||
      !Number.isSafeInteger(tok.length) ||
      tok.line < 0 ||
      tok.line >= lines.length ||
      tok.startChar < 0 ||
      tok.length <= 0
    ) {
      clearIdeSemanticHighlight({ bumpEpoch: false });
      return false;
    }
    let arr = byLine.get(tok.line);
    if (!arr) {
      arr = [];
      byLine.set(tok.line, arr);
    }
    arr.push(tok);
  }

  const nodes = [];
  let reconstructed = "";
  let pendingPlain = "";
  let domNodeCount = 0;
  const flushPlain = () => {
    if (!pendingPlain) {
      return true;
    }
    domNodeCount += 1;
    if (domNodeCount > MAX_HIGHLIGHT_DOM_NODES) {
      return false;
    }
    nodes.push(createBackdropNodeText(pendingPlain));
    pendingPlain = "";
    return true;
  };

  for (let lineIdx = 0; lineIdx < lines.length; lineIdx += 1) {
    const lineObj = lines[lineIdx];
    const lineStr = lineObj.text;
    const lineTokens = byLine.get(lineIdx);
    let cursor = 0;
    if (lineTokens) {
      for (const tok of lineTokens) {
        const start = tok.startChar;
        const end = start + tok.length;
        if (
          start < cursor ||
          end > lineStr.length ||
          isInsideSurrogatePair(lineStr, start) ||
          isInsideSurrogatePair(lineStr, end)
        ) {
          clearIdeSemanticHighlight({ bumpEpoch: false });
          return false;
        }
        if (start > cursor) {
          const gap = lineStr.slice(cursor, start);
          pendingPlain += gap;
          reconstructed += gap;
        }
        const slice = lineStr.slice(start, end);
        const clsList = [];
        if (ALLOWED_SEMANTIC_TOKEN_TYPES.has(tok.type)) {
          clsList.push(`tok-${tok.type}`);
        }
        if (Array.isArray(tok.modifiers)) {
          for (const mod of tok.modifiers) {
            if (ALLOWED_SEMANTIC_TOKEN_MODIFIERS.has(mod)) {
              clsList.push(`tok-mod-${mod}`);
            }
          }
        }
        if (clsList.length > 0) {
          if (!flushPlain()) {
            clearIdeSemanticHighlight({ bumpEpoch: false });
            return false;
          }
          domNodeCount += 1;
          if (domNodeCount > MAX_HIGHLIGHT_DOM_NODES) {
            clearIdeSemanticHighlight({ bumpEpoch: false });
            return false;
          }
          const span = document.createElement("span");
          span.className = clsList.join(" ");
          span.textContent = slice;
          nodes.push(span);
        } else {
          pendingPlain += slice;
        }
        reconstructed += slice;
        cursor = end;
      }
    }
    if (cursor < lineStr.length) {
      const tail = lineStr.slice(cursor);
      pendingPlain += tail;
      reconstructed += tail;
    }
    if (lineObj.sep) {
      pendingPlain += lineObj.sep;
      reconstructed += lineObj.sep;
    }
  }

  if (reconstructed !== text) {
    clearIdeSemanticHighlight({ bumpEpoch: false });
    return false;
  }
  if (text.endsWith("\n")) {
    pendingPlain += "\u200b";
  }
  if (!flushPlain() || nodes.length === 0) {
    clearIdeSemanticHighlight({ bumpEpoch: false });
    return false;
  }

  if (typeof document.createDocumentFragment === "function") {
    const frag = document.createDocumentFragment();
    for (const node of nodes) {
      frag.appendChild(node);
    }
    if (typeof ideHighlightBackdropEl.replaceChildren === "function") {
      ideHighlightBackdropEl.replaceChildren(frag);
    } else {
      ideHighlightBackdropEl.textContent = "";
      ideHighlightBackdropEl.appendChild(frag);
    }
  } else if (typeof ideHighlightBackdropEl.replaceChildren === "function") {
    ideHighlightBackdropEl.replaceChildren(...nodes);
  } else {
    ideHighlightBackdropEl.textContent = "";
    for (const node of nodes) {
      ideHighlightBackdropEl.appendChild(node);
    }
  }
  syncIdeBackdropMetrics();
  ideEditorStageEl.classList.add("has-semantic-tokens");
  return true;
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

function renderIdeCompletions(items, ctx = null) {
  ideCompletionsListEl.textContent = "";
  if (ctx && !isIdeCursorContextLive(ctx, { checkCursor: true })) {
    return;
  }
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
      if (ctx && !isIdeCursorContextLive(ctx, { checkCursor: true })) {
        ideCompletionsListEl.textContent = "";
        setPill(ideStatusEl, "warn", "Stale (discarded)");
        return;
      }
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
  clearPendingRename();
  ideCompletionsListEl.textContent = "";
  if (ideState.activePath !== file.path) {
    flushActiveEditorToIdeState();
    clearIdeSemanticHighlight();
    ideState.activePath = file.path;
    ideActivePathEl.textContent = file.path;
    ideEditorEl.value = file.content;
    renderIdeFileTabs();
    refreshActiveSymbols().then((ok) => {
      if (ok) {
        void requestActiveSemanticTokensQuiet();
      }
    });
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
  clearPendingRename();
  ideCompletionsListEl.textContent = "";
  if (ideState.activePath !== next.path) {
    clearIdeSemanticHighlight();
  }
  ideState.activePath = next.path;
  ideActivePathEl.textContent = next.path;
  ideEditorEl.value = next.content;
  renderIdeFileTabs();
  updateIdeCursorReadout();
  refreshActiveSymbols().then((ok) => {
    if (ok) {
      void requestActiveSemanticTokensQuiet();
    }
  });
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

function handleIdeLspSessionTerminated(messages, { quiet = false } = {}) {
  ideState.syncedDocVersions.clear();
  ideState.inFlightDocSyncs.clear();
  ideState.pendingPostSyncRefresh.clear();
  ideState.syncedRev = -1;
  ideState.lspBootstrapped = false;
  ideState.lspWorkerRef = null;
  ideState.lastRefreshedKey = "";
  clearPendingRename();
  clearIdeSemanticHighlight();
  const showMsg = Array.isArray(messages)
    ? messages.find(
        (m) =>
          m &&
          m.method === "window/showMessage" &&
          m.params &&
          typeof m.params.message === "string",
      )
    : null;
  const termMsg = showMsg
    ? showMsg.params.message
    : "LSP session terminated due to resource or sync limit; workspace will re-initialize on next action.";
  if (!quiet) {
    setPill(ideStatusEl, "err", "LSP Reset Required");
    ideTimingEl.textContent = "";
    ideInspectorOutputEl.textContent = termMsg;
  }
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
  if (res.should_exit) {
    handleIdeLspSessionTerminated(messages, { quiet: false });
    return { ok: false, stale: false, terminated: true, messages, resp };
  }
  applyDiagnosticsFromMessages(messages);
  return { ok: true, stale: false, messages, resp };
}

async function sendLspRpcQuiet(panelKey, payloadObj) {
  const resp = await client.call(panelKey, "lsp_handle_message", {
    jsonMsg: JSON.stringify(payloadObj),
  });
  if (
    resp.stale ||
    resp.timedOut ||
    resp.interrupted ||
    resp.cancelled ||
    !resp.result ||
    !resp.result.ok
  ) {
    return { ok: false, messages: [], resp };
  }
  const messages = parseJsonRpcMessages(resp.result.messages);
  if (resp.result.should_exit) {
    handleIdeLspSessionTerminated(messages, { quiet: true });
    return { ok: false, terminated: true, messages, resp };
  }
  return { ok: true, messages, resp };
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
    const openedVersions = [];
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
      openedVersions.push([file.path, file.version]);
      totalMs += openCall.resp.durationMs || 0;
    }

    ideState.syncedDocVersions = new Map(openedVersions);
    ideState.syncedRev = startRev;
    renderIdeDiagnostics();
    renderIdeFileTabs();
    updateIdeDiagnosticSummaryPill(totalMs);
    await refreshActiveSymbols();
    return true;
  })();

  ideState.bootstrappingPromise = run;
  try {
    const ok = await run;
    if (ok) {
      void requestActiveSemanticTokensQuiet();
    }
    return ok;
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

async function ensureIdeDocumentSynced(targetPath, { quiet = false, trackRefresh = true } = {}) {
  if (!(await ensureIdeLspSynced())) {
    return null;
  }
  const initialFile = findIdeFile(targetPath);
  if (
    !initialFile ||
    !initialFile.path.endsWith(".cue") ||
    initialFile.path.endsWith("/module.cue")
  ) {
    return { ok: true, skipped: true, path: targetPath };
  }
  const docPath = initialFile.path;
  let guard = 0;
  while (true) {
    const file = findIdeFile(docPath);
    if (!file) {
      return null;
    }
    const snapWorker = client.worker;
    if (
      ideState.lspWorkerRef === snapWorker &&
      ideState.syncedDocVersions.get(docPath) === file.version
    ) {
      return {
        ok: true,
        skipped: false,
        path: docPath,
        version: file.version,
        text: file.content,
        workerRef: snapWorker,
        workspaceRev: ideState.workspaceRev,
      };
    }
    guard += 1;
    if (guard > 6) {
      return null;
    }
    const snapVer = file.version;
    const snapText = file.content;
    const existing = ideState.inFlightDocSyncs.get(docPath);
    if (existing && existing.ver === snapVer && existing.worker === snapWorker) {
      const ok = await existing.promise;
      if (!ok || client.worker !== snapWorker || ideState.lspWorkerRef !== snapWorker) {
        return null;
      }
      continue;
    }
    if (docPath === ideState.activePath) {
      debouncedSyncActiveDocChange.cancel();
    }
    const syncPromise = (async () => {
      const call = quiet
        ? await sendLspRpcQuiet("ide-semantic-tokens", {
            jsonrpc: "2.0",
            method: "textDocument/didChange",
            params: {
              textDocument: {
                uri: pathToUri(docPath),
                version: snapVer,
              },
              contentChanges: [{ text: snapText }],
            },
          })
        : await sendLspRpc("ide", {
            jsonrpc: "2.0",
            method: "textDocument/didChange",
            params: {
              textDocument: {
                uri: pathToUri(docPath),
                version: snapVer,
              },
              contentChanges: [{ text: snapText }],
            },
          });
      if (call.ok && ideState.lspWorkerRef === snapWorker && client.worker === snapWorker) {
        ideState.syncedDocVersions.set(docPath, snapVer);
        if (trackRefresh) {
          ideState.pendingPostSyncRefresh.set(docPath, { ver: snapVer, worker: snapWorker });
        }
        return true;
      }
      return false;
    })();
    ideState.inFlightDocSyncs.set(docPath, {
      ver: snapVer,
      worker: snapWorker,
      promise: syncPromise,
    });
    let ok = false;
    try {
      ok = await syncPromise;
    } finally {
      const cur = ideState.inFlightDocSyncs.get(docPath);
      if (cur && cur.promise === syncPromise) {
        ideState.inFlightDocSyncs.delete(docPath);
      }
    }
    if (!ok) {
      return null;
    }
  }
}

async function refreshActiveSymbols() {
  const file = findIdeFile(ideState.activePath);
  if (!file || !file.path.endsWith(".cue")) {
    renderIdeSymbols([]);
    return false;
  }
  const syncSnap = await ensureIdeDocumentSynced(file.path, { trackRefresh: false });
  if (!syncSnap) {
    return false;
  }
  const reqPath = file.path;
  const reqVer = file.version;
  const reqRev = ideState.workspaceRev;
  if (ideState.activePath !== reqPath) {
    return false;
  }
  const rpcId = ideState.rpcId++;
  const call = await sendLspRpc("ide-symbols", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/documentSymbol",
    params: {
      textDocument: { uri: pathToUri(reqPath) },
    },
  });
  if (!call.ok || ideState.activePath !== reqPath || ideState.workspaceRev !== reqRev) {
    return false;
  }
  const reply = call.messages.find((m) => m.id === rpcId);
  const symbols = reply && Array.isArray(reply.result) ? reply.result : [];
  renderIdeSymbols(symbols);
  ideState.pendingPostSyncRefresh.delete(reqPath);
  ideState.lastRefreshedKey = `${reqPath}@${reqVer}@${reqRev}`;
  return true;
}

async function requestActiveSemanticTokensQuiet() {
  if (!ideHighlightToggleEl || !ideHighlightToggleEl.checked) {
    return false;
  }
  if (!ideState.lspBootstrapped || ideState.lspWorkerRef !== client.worker) {
    return false;
  }
  const activeFile = findIdeFile(ideState.activePath);
  if (
    !activeFile ||
    !activeFile.path.endsWith(".cue") ||
    activeFile.path.endsWith("/module.cue") ||
    activeFile.content.length > MAX_HIGHLIGHT_CHARS
  ) {
    clearIdeSemanticHighlight({ bumpEpoch: false });
    return false;
  }

  const epoch = ++ideState.highlightEpoch;
  const snapPath = activeFile.path;
  const snapRev = ideState.workspaceRev;
  const snapVer = activeFile.version;
  const snapText = activeFile.content;
  const snapWorker = client.worker;

  const isStillValid = () => {
    const liveFile = findIdeFile(snapPath);
    return Boolean(
      ideHighlightToggleEl &&
        ideHighlightToggleEl.checked &&
        ideState.highlightEpoch === epoch &&
        ideState.activePath === snapPath &&
        ideState.workspaceRev === snapRev &&
        client.worker === snapWorker &&
        ideState.lspWorkerRef === snapWorker &&
        liveFile &&
        liveFile.version === snapVer &&
        ideEditorEl.value === snapText,
    );
  };

  const syncSnap = await ensureIdeDocumentSynced(snapPath, { quiet: true });
  if (!syncSnap || syncSnap.skipped || !isStillValid()) {
    return false;
  }

  const rpcId = ideState.rpcId++;
  const call = await sendLspRpcQuiet("ide-semantic-tokens", {
    jsonrpc: "2.0",
    id: rpcId,
    method: "textDocument/semanticTokens/full",
    params: {
      textDocument: { uri: pathToUri(snapPath) },
    },
  });
  if (!call.ok || !isStillValid()) {
    return false;
  }
  const reply = call.messages.find((m) => m.id === rpcId);
  if (!reply || reply.error) {
    clearIdeSemanticHighlight({ bumpEpoch: false });
    return false;
  }
  const data =
    reply.result && Array.isArray(reply.result.data) ? reply.result.data : null;
  const parsed = decodeSemanticTokensStrict(data, ideState.semanticLegend);
  if (!parsed.ok) {
    clearIdeSemanticHighlight({ bumpEpoch: false });
    return false;
  }
  return renderSemanticHighlightBackdrop(snapText, parsed.tokens);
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
  const sentPath = file.path;
  const sentVer = file.version;
  const sentWorker = client.worker;
  const existingSync = ideState.inFlightDocSyncs.get(sentPath);
  if (existingSync && existingSync.ver === sentVer && existingSync.worker === sentWorker) {
    const syncOk = await existingSync.promise;
    if (!syncOk || ideState.workspaceRev !== reqRev) {
      return;
    }
    if (await refreshActiveSymbols()) {
      void requestActiveSemanticTokensQuiet();
    }
    return;
  }
  setPill(ideStatusEl, "running", "Analyzing…");
  const syncPromise = (async () => {
    const call = await sendLspRpc("ide", {
      jsonrpc: "2.0",
      method: "textDocument/didChange",
      params: {
        textDocument: {
          uri: pathToUri(sentPath),
          version: sentVer,
        },
        contentChanges: [{ text: file.content }],
      },
    });
    if (call.ok && ideState.lspWorkerRef === sentWorker && client.worker === sentWorker) {
      ideState.syncedDocVersions.set(sentPath, sentVer);
    }
    return call;
  })();
  ideState.inFlightDocSyncs.set(sentPath, {
    ver: sentVer,
    worker: sentWorker,
    promise: syncPromise.then((c) => c.ok),
  });
  let call;
  try {
    call = await syncPromise;
  } finally {
    const cur = ideState.inFlightDocSyncs.get(sentPath);
    if (cur && cur.ver === sentVer && cur.worker === sentWorker) {
      ideState.inFlightDocSyncs.delete(sentPath);
    }
  }
  if (!call.ok || ideState.workspaceRev !== reqRev) {
    return;
  }
  updateIdeDiagnosticSummaryPill(call.resp.durationMs);
  if (await refreshActiveSymbols()) {
    void requestActiveSemanticTokensQuiet();
  }
}

const debouncedSyncActiveDocChange = debounce(syncActiveDocChange, DEBOUNCE_MS);

function onIdeEditorInput() {
  clearIdeSemanticHighlight();
  clearPendingRename();
  ideCompletionsListEl.textContent = "";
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
  ideState.syncedDocVersions.clear();
  ideState.inFlightDocSyncs.clear();
  ideState.pendingPostSyncRefresh.clear();
  ideState.lastRefreshedKey = "";
  clearIdeSemanticHighlight();
  clearPendingRename({ clearInput: true });
  invalidateIdeTrim();
  invalidateIdeGraph();

  const activeFile = findIdeFile(ideState.activePath) || ideState.files[0];
  ideState.activePath = activeFile ? activeFile.path : "/workspace/app/main.cue";
  ideActivePathEl.textContent = ideState.activePath;
  ideEditorEl.value = activeFile ? activeFile.content : "";
  updateIdeCursorReadout();

  ideInspectorOutputEl.textContent =
    studioLang === "zh" ? DEFAULT_INSPECTOR_HINT_ZH : DEFAULT_INSPECTOR_HINT_EN;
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
  clearIdeSemanticHighlight();
  clearPendingRename();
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
  const ctx = captureIdeCursorContext();
  try {
    const syncSnap = await ensureIdeDocumentSynced(ctx.path);
    if (!syncSnap) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const rpcId = ideState.rpcId++;
    ideCompletionsListEl.textContent = "";
    const call = await sendLspRpc("ide-action", {
      jsonrpc: "2.0",
      id: rpcId,
      method: "textDocument/hover",
      params: {
        textDocument: { uri: ctx.uri },
        position: { line: ctx.position.line, character: ctx.position.character },
      },
    });
    if (!call.ok) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const reply = call.messages.find((m) => m.id === rpcId);
    const res = reply ? reply.result : null;
    if (res && res.contents && typeof res.contents.value === "string") {
      ideInspectorOutputEl.textContent = res.contents.value;
    } else {
      ideInspectorOutputEl.textContent = `No hover info at Ln ${ctx.position.line + 1}, Col ${ctx.position.character + 1}.`;
    }
    ideTimingEl.textContent = formatMs(call.resp.durationMs);
  } finally {
    flushPostSyncRefresh(ctx.path);
  }
}

async function runIdeDefinition() {
  const ctx = captureIdeCursorContext();
  let didJump = false;
  try {
    const syncSnap = await ensureIdeDocumentSynced(ctx.path);
    if (!syncSnap) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const rpcId = ideState.rpcId++;
    ideCompletionsListEl.textContent = "";
    const call = await sendLspRpc("ide-action", {
      jsonrpc: "2.0",
      id: rpcId,
      method: "textDocument/definition",
      params: {
        textDocument: { uri: ctx.uri },
        position: { line: ctx.position.line, character: ctx.position.character },
      },
    });
    if (!call.ok) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const reply = call.messages.find((m) => m.id === rpcId);
    const raw = reply ? reply.result : null;
    const locs = Array.isArray(raw) ? raw : raw ? [raw] : [];
    if (locs.length === 0) {
      ideInspectorOutputEl.textContent = `No definition found at Ln ${ctx.position.line + 1}, Col ${ctx.position.character + 1}.`;
      return;
    }
    const lines = locs.map((loc) => {
      const start = loc.range && loc.range.start ? loc.range.start : { line: 0, character: 0 };
      return `${uriToWorkspacePath(loc.uri)}:${Number(start.line) + 1}:${Number(start.character) + 1}`;
    });
    ideInspectorOutputEl.textContent = `Definition:\n${lines.join("\n")}`;
    const first = locs[0];
    const firstStart = first.range && first.range.start ? first.range.start : { line: 0, character: 0 };
    didJump = jumpToWorkspaceLocation(first.uri, firstStart.line, firstStart.character);
    ideTimingEl.textContent = formatMs(call.resp.durationMs);
  } finally {
    if (!didJump || ideState.activePath === ctx.path) {
      flushPostSyncRefresh(ctx.path);
    }
  }
}

async function runIdeReferences() {
  const ctx = captureIdeCursorContext();
  try {
    const syncSnap = await ensureIdeDocumentSynced(ctx.path);
    if (!syncSnap) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const rpcId = ideState.rpcId++;
    ideCompletionsListEl.textContent = "";
    const call = await sendLspRpc("ide-action", {
      jsonrpc: "2.0",
      id: rpcId,
      method: "textDocument/references",
      params: {
        textDocument: { uri: ctx.uri },
        position: { line: ctx.position.line, character: ctx.position.character },
        context: { includeDeclaration: true },
      },
    });
    if (!call.ok) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const reply = call.messages.find((m) => m.id === rpcId);
    const locs = reply && Array.isArray(reply.result) ? reply.result : [];
    if (locs.length === 0) {
      ideInspectorOutputEl.textContent = `No references found at Ln ${ctx.position.line + 1}, Col ${ctx.position.character + 1}.`;
      return;
    }
    const formatted = locs.map((loc, idx) => {
      const start = loc.range && loc.range.start ? loc.range.start : { line: 0, character: 0 };
      return `${idx + 1}. ${uriToWorkspacePath(loc.uri)}:${Number(start.line) + 1}:${Number(start.character) + 1}`;
    });
    ideInspectorOutputEl.textContent = `References (${locs.length}):\n${formatted.join("\n")}`;
    ideTimingEl.textContent = formatMs(call.resp.durationMs);
  } finally {
    flushPostSyncRefresh(ctx.path);
  }
}

async function runIdeComplete() {
  const ctx = captureIdeCursorContext();
  try {
    const syncSnap = await ensureIdeDocumentSynced(ctx.path);
    if (!syncSnap) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      ideCompletionsListEl.textContent = "";
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const rpcId = ideState.rpcId++;
    const call = await sendLspRpc("ide-action", {
      jsonrpc: "2.0",
      id: rpcId,
      method: "textDocument/completion",
      params: {
        textDocument: { uri: ctx.uri },
        position: { line: ctx.position.line, character: ctx.position.character },
      },
    });
    if (!call.ok) return;
    if (!isIdeCursorContextLive(ctx, { checkCursor: true })) {
      ideCompletionsListEl.textContent = "";
      setPill(ideStatusEl, "warn", "Stale (discarded)");
      return;
    }
    const reply = call.messages.find((m) => m.id === rpcId);
    const res = reply ? reply.result : null;
    const items = Array.isArray(res)
      ? res
      : res && Array.isArray(res.items)
        ? res.items
        : [];
    renderIdeCompletions(items, ctx);
    ideInspectorOutputEl.textContent =
      items.length > 0
        ? `Completions (${items.length}) — click a suggestion below to insert:`
        : `No completions at Ln ${ctx.position.line + 1}, Col ${ctx.position.character + 1}.`;
    ideTimingEl.textContent = formatMs(call.resp.durationMs);
  } finally {
    flushPostSyncRefresh(ctx.path);
  }
}

async function runIdeFormat() {
  const targetPath = ideState.activePath;
  const triggerRev = ideState.workspaceRev;
  const triggerWorker = client.worker;
  let didApplyEdits = false;
  try {
    const syncSnap = await ensureIdeDocumentSynced(targetPath);
    if (!syncSnap || syncSnap.skipped) return;
    if (
      ideState.activePath !== targetPath ||
      ideState.workspaceRev !== triggerRev ||
      client.worker !== triggerWorker
    ) {
      setPill(ideStatusEl, "warn", "Format Stale (discarded)");
      return;
    }
    const startRev = ideState.workspaceRev;
    const startVer = syncSnap.version;
    const startWorker = syncSnap.workerRef;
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
    const liveFile = findIdeFile(targetPath);
    if (
      ideState.workspaceRev !== startRev ||
      ideState.activePath !== targetPath ||
      client.worker !== startWorker ||
      !liveFile ||
      liveFile.version !== startVer
    ) {
      setPill(ideStatusEl, "warn", "Format Stale (discarded)");
      return;
    }
    const reply = call.messages.find((m) => m.id === rpcId);
    const edits = reply && Array.isArray(reply.result) ? reply.result : [];
    if (edits.length > 0 && typeof edits[0].newText === "string") {
      didApplyEdits = true;
      ideState.pendingPostSyncRefresh.delete(targetPath);
      clearIdeSemanticHighlight();
      clearPendingRename();
      liveFile.content = edits[0].newText;
      liveFile.version += 1;
      ideState.workspaceRev += 1;
      invalidateIdeTrim();
      invalidateIdeGraph();
      ideEditorEl.value = edits[0].newText;
      updateIdeCursorReadout();
      await syncActiveDocChange();
    } else {
      ideInspectorOutputEl.textContent = "Document is already formatted (or has syntax errors).";
    }
  } finally {
    if (!didApplyEdits) {
      flushPostSyncRefresh(targetPath);
    }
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
  clearIdeSemanticHighlight();
  clearPendingRename();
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

function sameLspRange(a, b) {
  return Boolean(
    a &&
      b &&
      a.start &&
      b.start &&
      a.end &&
      b.end &&
      Number(a.start.line) === Number(b.start.line) &&
      Number(a.start.character) === Number(b.start.character) &&
      Number(a.end.line) === Number(b.end.line) &&
      Number(a.end.character) === Number(b.end.character),
  );
}

async function runIdeRename({ prepareOnly = false, fromInputEnter = false } = {}) {
  if (ideState.renameInFlight) {
    return;
  }
  ideState.renameInFlight = true;
  try {
    ideCompletionsListEl.textContent = "";
    const bound = fromInputEnter
      ? ideState.pendingRename
      : !prepareOnly
        ? ideState.pendingRename
        : null;
    if (fromInputEnter && !bound) {
      setPill(ideStatusEl, "warn", "Rename Target Unprepared");
      ideInspectorOutputEl.textContent =
        "No active F2 rename target; place cursor on a symbol and press F2 first.";
      return;
    }

    const triggerPath = ideState.activePath;
    const triggerRev = ideState.workspaceRev;
    const triggerFile = findIdeFile(triggerPath);
    const triggerVer = triggerFile ? triggerFile.version : -1;
    const triggerPos = bound ? bound.position : getEditorCursorPos(ideEditorEl);
    const rawBeforeWait = ideRenameInputEl ? ideRenameInputEl.value.trim() : "";
    const isStaleLocked =
      !prepareOnly &&
      !fromInputEnter &&
      !bound &&
      ideState.staleRenameInputLock !== null &&
      rawBeforeWait === ideState.staleRenameInputLock;
    if (isStaleLocked) {
      ideState.staleRenameInputLock = null;
      if (ideRenameInputEl) {
        ideRenameInputEl.value = "";
      }
      clearPendingRename({ bumpEpoch: true });
      setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
      ideInspectorOutputEl.textContent =
        "Previous rename target expired; click Rename or press F2 again to prepare the new symbol.";
      return;
    }

    const attemptEpoch = ++ideState.renamePrepareEpoch;
    ideState.activeRenameAttempt = {
      epoch: attemptEpoch,
      path: triggerPath,
      workspaceRev: triggerRev,
      version: triggerVer,
      position: triggerPos,
    };

    const snap = await ensureAdvancedWorkspaceSynced();
    if (!snap) return;

    if (
      ideState.renamePrepareEpoch !== attemptEpoch ||
      ideState.activePath !== triggerPath ||
      ideState.workspaceRev !== triggerRev
    ) {
      setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
      return;
    }

    if (bound) {
      const liveVer = snap.versions.get(pathToUri(snap.activePath));
      if (
        bound.workerRef !== snap.workerRef ||
        bound.workspaceRev !== snap.workspaceRev ||
        bound.activePath !== snap.activePath ||
        bound.documentVersion !== liveVer
      ) {
        clearPendingRename({ clearInput: true });
        setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
        ideInspectorOutputEl.textContent =
          "Rename target expired after edits or navigation; press F2 again.";
        return;
      }
    }

    const targetPos = triggerPos;
    const prepId = ideState.rpcId++;
    const prepCall = await sendLspRpc("ide-action", {
      jsonrpc: "2.0",
      id: prepId,
      method: "textDocument/prepareRename",
      params: {
        textDocument: { uri: pathToUri(snap.activePath) },
        position: { line: targetPos.line, character: targetPos.character },
      },
    });
    if (!prepCall.ok) return;
    if (
      ideState.renamePrepareEpoch !== attemptEpoch ||
      ideState.workspaceRev !== snap.workspaceRev ||
      client.worker !== snap.workerRef ||
      ideState.activePath !== snap.activePath
    ) {
      setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
      return;
    }
    const prepReply = prepCall.messages.find((m) => m.id === prepId);
    if (prepReply && prepReply.error) {
      clearPendingRename({ bumpEpoch: false });
      setPill(ideStatusEl, "err", "Rename Refused");
      ideInspectorOutputEl.textContent = `prepareRename error (${prepReply.error.code}): ${prepReply.error.message}`;
      return;
    }
    const prepRes = prepReply ? prepReply.result : null;
    if (!prepRes || !prepRes.range) {
      clearPendingRename({ bumpEpoch: false });
      setPill(ideStatusEl, "warn", "Cannot Rename");
      ideInspectorOutputEl.textContent = `Cursor at Ln ${targetPos.line + 1}, Col ${targetPos.character + 1} is not on a safe renameable symbol.`;
      return;
    }

    if (bound) {
      if (
        !sameLspRange(prepRes.range, bound.range) ||
        String(prepRes.placeholder || "") !== bound.placeholder
      ) {
        clearPendingRename({ clearInput: true });
        setPill(ideStatusEl, "warn", "Rename Stale (discarded)");
        ideInspectorOutputEl.textContent =
          "Rename target changed; press F2 again.";
        return;
      }
    }

    const rawInput = ideRenameInputEl ? ideRenameInputEl.value.trim() : "";
    if (prepareOnly || (!fromInputEnter && !rawInput)) {
      const placeholder = String(prepRes.placeholder || "");
      ideState.staleRenameInputLock = null;
      ideState.activeRenameAttempt = null;
      ideState.pendingRename = {
        workerRef: snap.workerRef,
        workspaceRev: snap.workspaceRev,
        activePath: snap.activePath,
        documentVersion: snap.versions.get(pathToUri(snap.activePath)),
        position: targetPos,
        range: prepRes.range,
        placeholder,
      };
      if (ideRenameInputEl) {
        ideRenameInputEl.value = placeholder;
        ideRenameInputEl.focus();
        if (typeof ideRenameInputEl.select === "function") {
          ideRenameInputEl.select();
        }
      }
      ideInspectorOutputEl.textContent = `Target ready to rename: '${placeholder}'. Enter a new symbol name and press Enter (or click Rename).`;
      ideTimingEl.textContent = formatMs(prepCall.resp.durationMs);
      return;
    }

    const newName = rawInput;
    if (!newName) {
      ideInspectorOutputEl.textContent = "Enter a new symbol name before renaming.";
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
        position: { line: targetPos.line, character: targetPos.character },
        newName,
      },
    });
    if (!renameCall.ok) return;
    if (
      ideState.renamePrepareEpoch !== attemptEpoch ||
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

    const applied = applyWorkspaceEditAtomic(
      renameReply ? renameReply.result : null,
      snap,
    );
    if (!applied.ok) {
      if (!applied.stale) {
        setPill(ideStatusEl, "err", "Rename Aborted");
        ideInspectorOutputEl.textContent = `Atomic edit rejected: ${applied.error}`;
      }
      return;
    }
    if (applied.editCount === 0) {
      ideInspectorOutputEl.textContent =
        "Rename is a no-op (newName matches existing name).";
      clearPendingRename({ clearInput: true });
      if (ideEditorEl) {
        ideEditorEl.focus();
      }
      return;
    }
    clearPendingRename({ clearInput: true });
    ideInspectorOutputEl.textContent = `Renamed '${prepRes.placeholder}' -> '${newName}' (${applied.editCount} edits across ${applied.fileCount} file${applied.fileCount === 1 ? "" : "s"}).`;
    ideTimingEl.textContent = formatMs(renameCall.resp.durationMs);
    if (ideEditorEl) {
      ideEditorEl.focus();
    }
    await bootstrapIdeLsp({ forceReset: true });
    runIdeGraph();
  } finally {
    ideState.activeRenameAttempt = null;
    ideState.renameInFlight = false;
  }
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
  const manualSeq = ++ideState.manualTokensSeq;
  const backdropEpoch = ideState.highlightEpoch;
  const snapText = snap.contents.get(snap.activePath) || "";
  const snapVer = snap.versions.get(pathToUri(snap.activePath));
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
  const liveFile = findIdeFile(snap.activePath);
  if (
    ideState.manualTokensSeq !== manualSeq ||
    ideState.workspaceRev !== snap.workspaceRev ||
    client.worker !== snap.workerRef ||
    ideState.activePath !== snap.activePath ||
    !liveFile ||
    liveFile.version !== snapVer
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
  if (
    ideHighlightToggleEl &&
    ideHighlightToggleEl.checked &&
    ideState.highlightEpoch === backdropEpoch &&
    ideEditorEl.value === snapText
  ) {
    const strict = decodeSemanticTokensStrict(data, ideState.semanticLegend);
    if (strict.ok) {
      renderSemanticHighlightBackdrop(snapText, strict.tokens);
    }
  }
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
  clearIdeSemanticHighlight();
  clearPendingRename();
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
    if (e.isComposing || e.keyCode === 229) {
      return;
    }
    if (e.key === "Enter") {
      if (e.repeat) return;
      runIdeWorkspaceSymbols();
    } else if (e.key === "Escape") {
      if (typeof e.preventDefault === "function") e.preventDefault();
      if (ideEditorEl) ideEditorEl.focus();
    }
  });
}
if (ideRenameInputEl) {
  ideRenameInputEl.addEventListener("input", () => {
    ideState.staleRenameInputLock = null;
  });
  ideRenameInputEl.addEventListener("keydown", (e) => {
    if (e.isComposing || e.keyCode === 229) {
      return;
    }
    if (e.key === "Enter") {
      if (e.repeat) return;
      if (typeof e.preventDefault === "function") e.preventDefault();
      runIdeRename({ fromInputEnter: true });
    } else if (e.key === "Escape") {
      if (typeof e.preventDefault === "function") e.preventDefault();
      clearPendingRename({ clearInput: true });
      if (ideEditorEl) ideEditorEl.focus();
    }
  });
}
if (ideHighlightToggleEl) {
  ideHighlightToggleEl.addEventListener("change", () => {
    if (ideHighlightToggleEl.checked) {
      void requestActiveSemanticTokensQuiet();
    } else {
      clearIdeSemanticHighlight();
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
ideEditorEl.addEventListener("scroll", syncIdeBackdropMetrics);
ideEditorEl.addEventListener("keydown", (e) => {
  if (e.isComposing || e.keyCode === 229) {
    return;
  }
  if (e.key === "F2" && !e.ctrlKey && !e.metaKey && !e.altKey) {
    if (e.repeat) return;
    if (typeof e.preventDefault === "function") e.preventDefault();
    runIdeRename({ prepareOnly: true });
    return;
  }
  if (
    (e.ctrlKey || e.metaKey) &&
    e.shiftKey &&
    !e.altKey &&
    String(e.key || "").toLowerCase() === "o"
  ) {
    if (e.repeat) return;
    if (typeof e.preventDefault === "function") e.preventDefault();
    if (ideWsQueryEl) {
      ideWsQueryEl.focus();
      if (typeof ideWsQueryEl.select === "function") {
        ideWsQueryEl.select();
      }
      if (!ideWsQueryEl.value.trim()) {
        runIdeWorkspaceSymbols();
      }
    }
  }
});
if (typeof ResizeObserver === "function" && ideEditorEl) {
  const ro = new ResizeObserver(() => syncIdeBackdropMetrics());
  ro.observe(ideEditorEl);
}
if (typeof window !== "undefined" && typeof window.addEventListener === "function") {
  window.addEventListener("resize", syncIdeBackdropMetrics);
}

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
  vetDataHeadingEl.textContent =
    studioLang === "zh"
      ? `数据输入 (${vetDataFmtEl.value.toUpperCase()})`
      : `Data Input (${vetDataFmtEl.value.toUpperCase()})`;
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
const btnLangEnEl = $("btn-lang-en");
const btnLangZhEl = $("btn-lang-zh");
if (btnLangEnEl) {
  btnLangEnEl.addEventListener("click", () => applyStudioLanguage("en"));
}
if (btnLangZhEl) {
  btnLangZhEl.addEventListener("click", () => applyStudioLanguage("zh"));
}
let initialStudioLang = "en";
try {
  const savedLang =
    typeof localStorage !== "undefined" && localStorage
      ? localStorage.getItem("cuesmith_studio_lang")
      : null;
  if (savedLang === "zh" || savedLang === "en") {
    initialStudioLang = savedLang;
  } else if (
    typeof navigator !== "undefined" &&
    typeof navigator.language === "string" &&
    navigator.language.toLowerCase().startsWith("zh")
  ) {
    initialStudioLang = "zh";
  }
} catch (_e) {
  initialStudioLang = "en";
}
applyStudioLanguage(initialStudioLang, { persist: false });

setEditorValue("jsonSchema", schemaJsonEl, SAMPLE_JSON_SCHEMA);
loadIdePreset("multi_pkg", { runLsp: panels.ide.classList.contains("active") });
loadCompatPreset("openapi_breaking", {
  run: panels.compat.classList.contains("active"),
});
loadVetPreset("k8s");
loadLatticePreset("overlay");
runImportJsonSchema();
