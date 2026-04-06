# Product decision records

## 2026-03-21

- Persistent storage configuration must be owned by app-local Kubernetes manifests (`src/apps/<app>/k8s/storage.yaml`) instead of platform-level shell orchestration.

## 2026-03-25

- Any app added to the stack that introduces credentials must be represented in consolidated `make creds` output, implemented via `src/scripts/show-credentials.sh` with secret-first and env-fallback behavior, and covered by `tests/Integration/platform/consolidated-credentials-target-test.sh`.

## 2026-03-28

- Before declaring any implementation task finished, `make apply` must be run and must complete without errors. Manifest-level test passes alone are insufficient — the runtime deployment must succeed.

## 2026-03-29

- Internal cluster communication between services must use plain HTTP over k8s service DNS names. Only Traefik-to-external-clients uses HTTPS/TLS. Exception: OIDC flows that require JWT issuer URL consistency may route through Traefik HTTPS.

- The `kosmos-admins` Authentik group uses `is_superuser: true` (Django superuser flag) intentionally. This is NOT to be replaced with Authentik RBAC roles. Rationale: `is_superuser` bypasses all permission checks and automatically covers new features added in future Authentik versions, while RBAC roles require explicit per-model permission enumeration that would silently lose coverage when Authentik adds new object types. RBAC roles are for delegated admin scenarios (e.g., helpdesk), not platform root administrators.

- All lifecycle scripts executed by `make apply` must follow the log-redirect pattern: redirect stdout+stderr to `storage/logs/apply-<name>.log`, print nothing on success, and on failure print a single line pointing to the log file. See `PROJ_SPEC.md § Apply log-redirect pattern` for the exact template.

- The Authentik `kosmos-users` group is the source of truth for regular (non-admin) platform users. Members must NOT have access to any admin backoffice — not Authentik, not WordPress wp-admin, and not any future admin panel. The WordPress mu-plugin maps non-`kosmos-admins` users to the `subscriber` role, which has no wp-admin access.

## 2026-04-06

- The `openbao-env` Kubernetes secret (`envFrom: openbao-env`) is vestigial for MariaDB, Valkey, and OpenBao pods — none of them consume any runtime env var from it. During Helm migration, `envFrom: openbao-env` must be removed from these apps' manifests. The secret and `set-env-secret.sh` script remain unchanged (still used by WordPress and OpenBao's bootstrap `kubectl cp` flow).
