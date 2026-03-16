# MinIO SSO Launcher Continuity Plan (Task 4 - k3s-migration-2)

## Runtime substitution

- Compose `minio-sso-launcher` service is retired.
- Runtime authority moves to `.k3s/apps/minio-sso-launcher/k8s/`.

## Routing

- IngressRoute for `minio.kosmos.local/sso-login` already defined in `.k3s/apps/traefik/k8s/ingressroutes.yaml`.
- TraefikService `minio-sso-launcher-backend` routes to `minio-sso-launcher.minio-sso-launcher:8080`.

## Script

- Python script is embedded in a ConfigMap and mounted at `/app/minio-sso-launcher.py`.
- Source of truth remains `.infra/minio/minio-sso-launcher.py`.
