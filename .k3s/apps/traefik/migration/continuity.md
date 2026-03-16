# Traefik Continuity Plan (Task 1 - k3s-migration-2)

## Runtime substitution

- Compose `traefik` service is retired.
- Runtime authority moves to `.k3s/apps/traefik/k8s/`.

## Port binding

- k3d cluster is created with `--port 127.0.0.2:80:30080@server:0` and `--port 127.0.0.2:443:30443@server:0`.
- Traefik NodePort service exposes ports 30080 (HTTP) and 30443 (HTTPS).
- Host ports `127.0.0.2:80` and `127.0.0.2:443` are bound by k3d port mapping.

## TLS certificates

- mkcert wildcard cert at `.infra/traefik/certs/` is mounted at `/certs` on k3d nodes.
- Traefik reads certs from `/certs/wildcard.local.pem` and `/certs/wildcard.local.key.pem`.

## Routing

- All routing rules are expressed as IngressRoute CRDs in namespace `traefik`.
- TraefikService resources reference k8s services by namespace/name.
- Middlewares (secure-headers, ip-reputation-filter, crowdsec-bouncer, authentik-forward-auth) are defined as Middleware CRDs.

## CrowdSec bouncer

- CrowdSec bouncer plugin is configured in Traefik static config.
- Bouncer connects to k3s CrowdSec at `k3d-kosmos-local-server-0:32000`.
- Bouncer API key is injected at bootstrap time from `CROWDSEC_BOUNCER_API_KEY` env var.

## Backup and restore

- Backup: `make backup-traefik` (backs up `.infra/traefik/` config files).
- Restore: `make restore-traefik`.
- TLS certs are part of the traefik backup.
