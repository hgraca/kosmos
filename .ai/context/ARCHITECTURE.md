# ARCHITECTURE

Architecture: Explicit Architecture (DDD + Hexagonal + CQRS), modular monolith

## PRIORITY ORDER

1. Stability
2. Security
3. Determinism
4. Extensibility
5. Feature growth

## SECURITY RULES

Mandatory:
* No hardcoded secrets
* No default credentials
* TLS required for external-facing connections (see INTERNAL COMMUNICATION)
* Restart policies defined
* Resource limits defined
* Healthchecks required
* No direct public ports (all ingress via reverse proxy)

Forbidden:
* Exposed PostgreSQL ports
* Exposed Redis ports
* Privileged containers
* Host networking
* `latest` image tags

## INTERNAL COMMUNICATION

Mandatory:
* Internal cluster communication between services uses plain HTTP over k8s service DNS names (`<service>` for same-namespace, `<service>.<namespace>.svc.cluster.local` for cross-namespace)
* Only Traefik ↔ external clients uses HTTPS/TLS
* Pods must NOT route internal service-to-service traffic through Traefik's HTTPS endpoint

Exception:
* OIDC token exchange and userinfo calls from WordPress to Authentik route through Traefik HTTPS because the JWT `iss` claim must match the public OIDC_ISSUER URL (`https://authentik.kosmos.local/`). Without URL consistency, `id_token_hint` validation fails during RP-initiated logout.

## ZERO TRUST NETWORK MODEL

Assumption: any container may be compromised.
Default posture: deny by default. Allow explicitly.

### REQUIRED NETWORKS

* `proxy_net`
* `app_net`
* `data_net`

Rules:
* Reverse proxy connects to `proxy_net` + `app_net`.
* Applications connect to `app_net`.
* Databases connect only to `data_net`.
* Redis connects only to `data_net`.
* No service connects to all networks.

### EXPOSURE RULES

Only reverse proxy may publish ports.
No other service may expose ports.

### DATABASE ISOLATION

* No host port exposure.
* Reachable only from allowed services.
* Strong credentials required.

### CACHE ISOLATION

* No host exposure.
* AUTH enabled.
* Limited network access.

### HARDENING REQUIREMENTS

Each service should define:
* restart policy
* healthcheck
* resource limits
* non-root user
* dropped capabilities
* read-only filesystem when possible

### VALIDATION

After network changes, run `make test` and verify:
* no unexpected open ports
* routing works
* authentication flow intact

## HELM CHARTS

### HelmChart CRD Pattern

Apps managed by Helm use k3s HelmChart CRDs (`apiVersion: helm.cattle.io/v1`, `kind: HelmChart`) applied via `kubectl apply -f`.

k3s-bundled components (Traefik, CoreDNS) use `HelmChartConfig` CRDs to customize the bundled HelmChart.

Mandatory:
* Chart versions MUST be pinned in `spec.chart` URL
* Direct `.tgz` HTTP(S) URLs only — no `oci://` protocol (k3s HelmController does not support OCI)
* No `latest` tags in chart URLs
* HelmChart CRDs MUST use `metadata.namespace: kube-system` (k3s HelmController only watches kube-system)
* HelmChart CRDs MUST use `spec.targetNamespace: kosmos` to deploy resources to the application namespace

### File Naming Convention

* `helmchart.yaml` — HelmChart CRD (one per app)
* `helmchartconfig*.yaml` — HelmChartConfig CRD (for k3s-bundled components)
* All other `*.yaml` / `*.yml` — raw manifests processed through envsubst

### Apply Pipeline Order

Within each app, the Makefile `.apply` target applies in this order:
1. Secrets (`set-secrets.sh`)
2. Configs (`set-config.sh`)
3. HelmChart / HelmChartConfig CRDs (applied directly, no envsubst)
4. Raw manifests (applied through envsubst)
5. Bootstrap (`bootstrap.sh`)
6. Seed (`seed.sh`)

### What Stays Outside Helm Charts

These resources remain as separate raw manifests in `src/apps/<app>/k8s/`:
* NetworkPolicy resources
* PersistentVolume / PersistentVolumeClaim (`storage.yaml`)
* Ingress resources (if app-managed rather than chart-managed)
* Seed scripts (remain host-based via Makefile)

### PVC Migration Pattern

When migrating a stateful app to Helm, use `existingClaim` in chart values to reference the pre-existing PVC. This preserves existing data without migration.

### Chart Preference Order

When selecting a Helm chart: official > Bitnami > community > custom (prefer official charts from the upstream project).

### Rollback Strategy

If a Helm-migrated workload fails after deployment:

1. Delete the HelmChart CRD: `kubectl delete helmchart <name> -n kube-system`
2. Restore the old raw manifest from git: `git checkout -- src/apps/<app>/k8s/<app>.yaml`
3. Re-run `make apply APP=<app>` to redeploy from the raw manifest

For data stores (MariaDB, Valkey, Authentik PostgreSQL), verify the new Helm-deployed workload passes health checks BEFORE deleting the old raw manifest in Task 3 of each story. The HelmChart CRD is applied in Task 2 and the old manifest deleted in Task 3 — this ordering provides a natural checkpoint for validation.

This rollback pattern is the reference for all Helm migration stories. Individual stories do not need to document their own rollback strategy.

### Exceptions

* **WordPress** — kept as raw manifests. The Bitnami WordPress Helm chart uses a fundamentally incompatible base image (`bitnami/wordpress` vs official `wordpress`), different UIDs, different env var conventions, and different filesystem paths. Migration would require a complete rewrite with no operational benefit.
* **Garage, Garage WebUI** — kept as raw manifests. No published Helm chart exists.
