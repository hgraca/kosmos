# OpenBao SSO Launcher Continuity Plan (Task 6 - k3s-migration-2)

## Runtime substitution

- Compose `openbao-sso-launcher` service is retired.
- Runtime authority moves to `.k3s/apps/openbao-sso-launcher/k8s/`.

## Routing

- IngressRoute for `openbao.kosmos.local/sso-login` and `/sso-callback` already defined in `.k3s/apps/traefik/k8s/ingressroutes.yaml`.
- TraefikService `openbao-sso-launcher-backend` routes to `openbao-sso-launcher.openbao-sso-launcher:8080`.

## Script

- Python script is embedded in a ConfigMap and mounted at `/app/openbao-sso-launcher.py`.
- Source of truth remains `.infra/openbao/openbao-sso-launcher.py`.
