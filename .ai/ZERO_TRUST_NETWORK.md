# ZERO TRUST NETWORK MODEL

Assumption: any container may be compromised.
Default posture: deny by default. Allow explicitly.

--------------------------------------------------
REQUIRED NETWORKS
--------------------------------------------------

- `proxy_net`
- `app_net`
- `data_net`

Rules:
- Reverse proxy connects to `proxy_net` + `app_net`.
- Applications connect to `app_net`.
- Databases connect only to `data_net`.
- Redis connects only to `data_net`.
- No service connects to all networks.

--------------------------------------------------
EXPOSURE RULES
--------------------------------------------------

Only reverse proxy may publish ports.
No other service may expose ports.

--------------------------------------------------
DATABASE ISOLATION
--------------------------------------------------

- No host port exposure.
- Reachable only from allowed services.
- Strong credentials required.

--------------------------------------------------
CACHE ISOLATION
--------------------------------------------------

- No host exposure.
- AUTH enabled.
- Limited network access.

--------------------------------------------------
HARDENING REQUIREMENTS
--------------------------------------------------

Each service should define:
- restart policy
- healthcheck
- resource limits
- non-root user
- dropped capabilities
- read-only filesystem when possible

--------------------------------------------------
VALIDATION
--------------------------------------------------

After network changes, run `make test` and verify:
- no unexpected open ports
- routing works
- authentication flow intact
