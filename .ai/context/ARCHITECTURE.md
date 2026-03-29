# ARCHITECTURE

Architecture: Explicit Architecture (DDD + Hexagonal + CQRS), modular monolith

## PRIORITY ORDER

1. Stability
2. Security
3. Determinism
4. Extensibility
5. Feature growth

## SECURITY RULES

Mandatory:
* No hardcoded secrets
* No default credentials
* TLS required for external-facing connections (see INTERNAL COMMUNICATION)
* Restart policies defined
* Resource limits defined
* Healthchecks required
* No direct public ports (all ingress via reverse proxy)

Forbidden:
* Exposed PostgreSQL ports
* Exposed Redis ports
* Privileged containers
* Host networking
* `latest` image tags

## INTERNAL COMMUNICATION

Mandatory:
* Internal cluster communication between services uses plain HTTP over k8s service DNS names (`<service>` for same-namespace, `<service>.<namespace>.svc.cluster.local` for cross-namespace)
* Only Traefik ↔ external clients uses HTTPS/TLS
* Pods must NOT route internal service-to-service traffic through Traefik's HTTPS endpoint

Exception:
* OIDC token exchange and userinfo calls from WordPress to Authentik route through Traefik HTTPS because the JWT `iss` claim must match the public OIDC_ISSUER URL (`https://authentik.kosmos.local/`). Without URL consistency, `id_token_hint` validation fails during RP-initiated logout.

## ZERO TRUST NETWORK MODEL

Assumption: any container may be compromised.
Default posture: deny by default. Allow explicitly.

### REQUIRED NETWORKS

* `proxy_net`
* `app_net`
* `data_net`

Rules:
* Reverse proxy connects to `proxy_net` + `app_net`.
* Applications connect to `app_net`.
* Databases connect only to `data_net`.
* Redis connects only to `data_net`.
* No service connects to all networks.

### EXPOSURE RULES

Only reverse proxy may publish ports.
No other service may expose ports.

### DATABASE ISOLATION

* No host port exposure.
* Reachable only from allowed services.
* Strong credentials required.

### CACHE ISOLATION

* No host exposure.
* AUTH enabled.
* Limited network access.

### HARDENING REQUIREMENTS

Each service should define:
* restart policy
* healthcheck
* resource limits
* non-root user
* dropped capabilities
* read-only filesystem when possible

### VALIDATION

After network changes, run `make test` and verify:
* no unexpected open ports
* routing works
* authentication flow intact
