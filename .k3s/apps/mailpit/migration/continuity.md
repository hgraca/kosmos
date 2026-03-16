# Mailpit Continuity Plan (Task 8 - k3s-migration-2)

## Runtime substitution

- Compose `mailpit` service is retired.
- Runtime authority moves to `.k3s/apps/mailpit/k8s/`.

## Routing

- IngressRoute for `mailpit.kosmos.local` already defined in `.k3s/apps/traefik/k8s/ingressroutes.yaml`.
- TraefikService `mailpit-backend` routes to `mailpit.mailpit:8025`.

## SMTP

- All k3s services that send email use `mailpit.mailpit.svc.cluster.local:1025`.
- Forgejo, Nextcloud, Authentik secrets updated in bootstrap.sh.

## Credentials

- MP_UI_AUTH and MP_SMTP_AUTH sourced from k8s Secret `mailpit-env`.
