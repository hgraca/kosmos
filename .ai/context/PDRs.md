# Product decision records

## 2026-03-21

- Persistent storage configuration must be owned by app-local Kubernetes manifests (`src/apps/<app>/k8s/storage.yaml`) instead of platform-level shell orchestration.

## 2026-03-25

- Any app added to the stack that introduces credentials must be represented in consolidated `make creds` output, implemented via `src/scripts/show-credentials.sh` with secret-first and env-fallback behavior, and covered by `tests/Integration/platform/consolidated-credentials-target-test.sh`.
