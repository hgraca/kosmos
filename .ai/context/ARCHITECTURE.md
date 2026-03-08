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

## PROJECT STRUCTURE

```text
.
├── Makefile                          # lifecycle/bootstrap authority: up/down/purge/test
├── .env.dist                         # required env template
├── .env                              # local env values (no committed secrets)
├── README.md                         # manual setup and operations runbook
├── AGENTS.md                         # agent bootstrap/guardrails
├── .ai/
│   └── context/
│       ├── ARCHITECTURE.md           # architecture constraints
│       ├── PRODUCT.md                # product constraints
│       ├── WORKFLOW.md               # execution/validation workflow
│       ├── REPORTING.md              # context optimization/reporting rules
│       ├── MEMORY.md                 # durable learned constraints
│       ├── ADRs.md                   # architecture decision records
│       ├── PDRs.md                   # product decision records
│       └── LOCAL.md                  # local-only notes
├── tests/
│   ├── policy.rego                   # policy-as-code rules
│   ├── policy-validator.py           # policy validation runner
│   └── e2e/                          # user-facing E2E scenarios
└── .infra/
    ├── docker-compose.yml            # single production compose stack
    ├── test-*.sh                     # integration checks executed by make test
    ├── e2e/*.spec.ts                 # Playwright E2E checks in infra scope
    ├── traefik/
    │   ├── tls.yml
    │   ├── headers.yml
    │   ├── blocklist.yml
    │   └── crowdsec.yml
    ├── nginx/nginx.conf              # Nextcloud web front-end config
    ├── php-fpm/www.conf              # Nextcloud PHP-FPM runtime config
    ├── nextcloud/                    # bootstrap/config/init scripts
    ├── wordpress/                    # bootstrap/theme/content/vendor policy
    ├── authentik/                    # SSO bootstrap/blueprints
    ├── forgejo/                      # Forgejo DB/OIDC bootstrap
    ├── openbao/                      # OpenBao runtime/bootstrap/secrets sync
    ├── minio/                        # MinIO SSO launcher integration
    ├── coolify/                      # Coolify DB/bootstrap/patching
    ├── k8s/                          # local k3s bootstrap/manifests
    ├── crowdsec/                     # bouncer key + acquisition config
    ├── vector/vector.toml            # log collection pipeline
    └── blocklist/blocklist.py        # reputation blocklist helper
```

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
