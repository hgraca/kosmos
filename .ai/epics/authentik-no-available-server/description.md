## Stakeholder report

After previous ingress/env fixes, `https://authentik.kosmos.local` now responds with Traefik `503` body:

- `no available server`

## Observed behavior

Tester diagnostics found:

- Authentik ingress route exists, but Service endpoints are not ready.
- Authentik pod remains `0/1 Ready`.
- Pod logs show repeated PostgreSQL connection attempts to `127.0.0.1:5432` with `connection refused`.

## Goal

Make Authentik backend healthy so Service endpoints become ready and Traefik can route requests without `no available server`.
