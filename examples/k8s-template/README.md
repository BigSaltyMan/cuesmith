# Kubernetes Deployment Template Example (`k8s-template`)

This example demonstrates multi-file CUE schema unification, closed definitions (`#Deployment`, `#Container`, `#Resources`), default values, numeric bounds, regex constraints, and stdlib validators (`strings.MinRunes`/`MaxRunes`, `list.MinItems`) to render environment-specific Kubernetes `apps/v1` `Deployment` manifests.

## Files

- [`base.cue`](./base.cue) — Closed Kubernetes schema definitions (`#Deployment`, `#Container`, `#ContainerPort`, `#EnvVar`, `#Resources`, `#ResourceQuantity`) plus shared application metadata and container port defaults.
- [`staging.cue`](./staging.cue) — Staging overlay (`namespace: "staging"`, `replicas: 2`, release candidate image, debug log level, smaller resource requests/limits).
- [`prod.cue`](./prod.cue) — Production overlay (`namespace: "production"`, `replicas: 6`, release image, info log level, higher resource requests/limits).

## Running with the `cuesmith` CLI

First build the native CLI from the repository root (if not already built):

```sh
python3 scripts/build_cli.py
```

### Export Staging Manifest (YAML)

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith export --out yaml \
  examples/k8s-template/base.cue \
  examples/k8s-template/staging.cue
```

### Export Production Manifest (YAML or JSON)

```sh
# Deterministic YAML 1.2 Core Schema
./_build/native/release/build/cmd/cuesmith/cuesmith export --out yaml \
  examples/k8s-template/base.cue \
  examples/k8s-template/prod.cue

# Indented RFC 8259 JSON
./_build/native/release/build/cmd/cuesmith/cuesmith export --out json \
  examples/k8s-template/base.cue \
  examples/k8s-template/prod.cue
```

### Validate Overlays (`vet`)

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith vet \
  examples/k8s-template/base.cue \
  examples/k8s-template/staging.cue

./_build/native/release/build/cmd/cuesmith/cuesmith vet \
  examples/k8s-template/base.cue \
  examples/k8s-template/prod.cue
```

Both commands exit `0` when all constraints hold. Introducing a typoed field (rejected by closed `#Deployment`), setting `replicas: 0` (violating `>=1 & <=100`), or using an invalid Kubernetes resource quantity will fail validation with the exact dot-path diagnostic.
