# PROJECT TECHNICAL SPECIFICATIONS

## ARCHITECTURAL PRINCIPLES

1. Production by default.
2. Migration from compose to k3s/OpenTofu, one service runtime authority at a time.
3. Reverse proxy boundary enforced.
4. Network isolation enforced.
5. Named volumes only.
6. API-first services only.
7. FOSS only.
8. Stability over expansion.

## ENVIRONMENT MODEL

* Transition phase: compose + k3s/OpenTofu coexistence is allowed.
* New k3s/OpenTofu assets must be under `.k3s`.
* For `k3s-migration`, legacy compose runtime compatibility is not a required gate.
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
├── .k3s/                              # k3s/OpenTofu migration assets (modular per app)
├── tests/
│   ├── policy.rego                   # policy-as-code rules
│   ├── policy-validator.py           # policy validation runner
│   └── e2e/                          # user-facing E2E scenarios
└── .infra/
    ├── docker-compose.yml            # compose stack for non-migrated services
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
