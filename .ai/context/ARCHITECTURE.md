# ARCHITECTURE

GOAL:
Build a modular, FOSS, self-hosted Google Workspace replacement.

## ARCHITECTURAL PRINCIPLES

1. Production by default.
2. Single compose configuration.
3. Reverse proxy boundary enforced.
4. Network isolation enforced.
5. Named volumes only.
6. API-first services only.
7. FOSS only.
8. Stability over expansion.

## PRIORITY ORDER

1. Stability
2. Security
3. Determinism
4. Extensibility
5. Feature growth

## ENVIRONMENT MODEL

* Single docker-compose configuration.
* Production-grade only. No dev-mode stacks.
* No profiles.
* Local-only TLS exceptions allowed.

## SECURITY RULES

Mandatory:
* No hardcoded secrets
* No default credentials
* TLS required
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
