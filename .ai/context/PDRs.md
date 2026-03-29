# Product decision records

## 2026-03-21

- Persistent storage configuration must be owned by app-local Kubernetes manifests (`src/apps/<app>/k8s/storage.yaml`) instead of platform-level shell orchestration.

## 2026-03-25

- Any app added to the stack that introduces credentials must be represented in consolidated `make creds` output, implemented via `src/scripts/show-credentials.sh` with secret-first and env-fallback behavior, and covered by `tests/Integration/platform/consolidated-credentials-target-test.sh`.

## 2026-03-28

- Before declaring any implementation task finished, `make apply` must be run and must complete without errors. Manifest-level test passes alone are insufficient — the runtime deployment must succeed.

## 2026-03-29

- Internal cluster communication between services must use plain HTTP over k8s service DNS names. Only Traefik-to-external-clients uses HTTPS/TLS. Exception: OIDC flows that require JWT issuer URL consistency may route through Traefik HTTPS.
