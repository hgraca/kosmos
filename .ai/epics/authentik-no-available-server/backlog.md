## Task 1 - Wire Authentik runtime backends for readiness

- **Priority**: HIGH
- **Dependencies**: None
- **Owner**: @developer
- **Description**: Configure Authentik app-local manifests so Authentik has real PostgreSQL and Redis backends, reaches them under deny-by-default networking, and becomes Ready behind Traefik.

### Acceptance criteria

- `src/apps/authentik/k8s/` includes an app-local PostgreSQL workload + Service for Authentik (no host/public exposure, no `latest` tags).
- `src/apps/authentik/k8s/authentik.yaml` declares explicit backend env wiring required by Authentik runtime, including:
  - `AUTHENTIK_POSTGRESQL__HOST`
  - `AUTHENTIK_REDIS__HOST`
- Backend host wiring does not use loopback values (`localhost`, `127.0.0.1`, `::1`) and points to in-cluster services.
- `src/apps/authentik/k8s/network-policy.yaml` keeps deny-by-default and explicitly allows only required traffic for Authentik runtime dependencies (Traefik ingress + backend connectivity).
- Existing and new Authentik integration tests pass, including:
  - `tests/Integration/src/apps/authentik/runtime-backend-env-wiring-test.sh`
  - `tests/Integration/src/apps/authentik/traefik-ingress-class-wiring-test.sh`
  - `tests/Integration/src/apps/authentik/admin-ingress-configuration-test.sh`
  - `tests/Integration/src/apps/authentik/scaffold-configuration-test.sh`
