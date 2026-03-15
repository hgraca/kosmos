# AGENT GUIDE

This file is for coding agents operating in this repository.
Follow it together with `.ai/context/*` (loaded first).

## Quick Start

1. Load every file in `.ai/context` before touching code.
2. Never read or edit `no-vcs` paths unless explicitly asked.
3. Use `make build` to bootstrap and `make test` as the final gate, except in `k3s-migration` where tool-scoped e2e checks gate each migrated tool and full e2e is the final epic gate.
4. For faster debugging, run one `make .test-*` target or one Playwright spec.
5. Keep changes minimal, deterministic, and security-first.
6. Preserve active runtime structure: compose for non-migrated services and `.k3s` modular boundaries for migrated services.

## 1) Mandatory Bootstrap

Before any modification:

1. NEVER read or modify any file with `no-vcs` in the name unless explicitly asked.
2. NEVER read or modify any folder with `no-vcs` in the name unless explicitly asked.
3. Read all files in `.ai/context` to gather current project constraints.
4. If any rule conflicts with the task, STOP and report the conflict.
5. Do not continue until context has been loaded.

## 2) Rule Priority

When instructions conflict, use this order:

1. Safety/security constraints
2. Correctness and validation requirements
3. Determinism/reproducibility constraints
4. Workflow constraints
5. Style guidance

## 3) External Agent Rules (Cursor/Copilot)

- `.cursor/rules/`: not present at the time of writing.
- `.cursorrules`: not present at the time of writing.
- `.github/copilot-instructions.md`: not present at the time of writing.

If these files are later added, treat them as additional mandatory inputs.

## 4) Repository Facts That Matter

- Stack is in migration from compose to k3s/OpenTofu; compose remains valid for non-migrated services and k3s/OpenTofu assets must live under `.k3s`.
- Lifecycle authority is the root `Makefile`.
- Core lifecycle commands: `make up`, `make down`, `make purge`, `make test`.
- `make test` is the primary quality gate and runs policy/security/integration/e2e checks.
- Security/network model is strict: reverse proxy boundary, segmented networks, no public DB/cache ports.

## 5) Build, Lint, and Test Commands

Run from repo root unless stated otherwise.

### Primary commands

- Full build/bootstrap: `make build`
- Start stack and open entrypoints: `make up`
- Stop stack: `make down`
- Purge stack and data volumes: `make purge`
- Full validation suite: `make test`

### Compose/policy/security checks (fast subset)

- Compose/security static checks: `make .test-compose`
- OPA policy checks: `make .test-policy`
- Secret scan (gitleaks): `make .test-secrets`

### Service/integration checks

- URL exposure/routing checks: `make .test-urls`
- Nextcloud checks: `make .test-nextcloud`
- WordPress checks: `make .test-wordpress`
- WordPress migration rollback checks: `make .test-wordpress-migration-rollback`
- SSO bootstrap checks: `make .test-sso`
- k3s/Coolify checks: `make .test-k8s`
- Backup contract checks: `make .test-backup-contract`

### E2E checks

- Full Playwright suite in Docker: `make .test-e2e`

### Single-test guidance (important)

Use these for focused debugging when full `make test` is too slow.

- Run one check group: use one `.test-*` target (example: `make .test-wordpress`).
- Run one Playwright spec (inside Docker):
  `docker run --rm -v "$(pwd):/repo" -w /repo --env-file .env --env-file "${STORAGE_PATH}/openbao/compose.runtime.env" --network host --add-host kosmos.local:127.0.0.2 --add-host nextcloud.kosmos.local:127.0.0.2 --add-host www.kosmos.local:127.0.0.2 --add-host authentik.kosmos.local:127.0.0.2 --add-host openbao.kosmos.local:127.0.0.2 --add-host forgejo.kosmos.local:127.0.0.2 --add-host minio.kosmos.local:127.0.0.2 -e CI=1 mcr.microsoft.com/playwright:v1.50.1-jammy sh -lc "cd /repo/tests/e2e && npm ci --no-audit --no-fund && npx playwright test --config=playwright.config.js specs/smoke.spec.js"`
- Run one Playwright test by name:
  same command as above, replacing the tail with:
  `npx playwright test --config=playwright.config.js -g "Nextcloud login entrypoint redirects to Authentik"`

Notes:
- There is no dedicated global `lint` target today; policy/compose/security checks are the lint-equivalent gates.
- If you use a focused test command, finish by running `make test` before closing the task.
- For `k3s-migration`, use tool-scoped e2e checks after each migrated tool and run full e2e suite at the end of the epic.

## 6) Code Style and Conventions

Follow existing style in each file; keep diffs minimal and local.

### General

- Prefer small, targeted changes over broad refactors.
- Preserve service names, network names, and volume names; keep compose structure for non-migrated services.
- Do not introduce speculative improvements unrelated to the task.
- Avoid hardcoded secrets/credentials/tokens.
- Keep deterministic behavior: fixed versions/tags, explicit config.

### YAML / Compose (`.infra/docker-compose.yml`)

- Use 2-space indentation.
- Keep environment variables explicit and parameterized via `${VAR}` patterns.
- Do not use `latest` image tags.
- Only reverse proxy (`traefik`) may publish host ports.
- Keep explicit `restart`, `healthcheck`, and resource limits for services.
- Keep network segmentation explicit (`proxy_net`, `app_net`, `data_net`).

### Bash (`.infra/*.sh`)

- Use shebang: `#!/usr/bin/env bash`.
- Start scripts with `set -euo pipefail`.
- Quote variable expansions unless unquoted expansion is intentional.
- Prefer clear, imperative function names (`capture_wordpress_state`).
- Emit actionable errors: `echo "ERROR: ..."` then `exit 1`.
- Use deterministic checks with explicit HTTP/status/contract assertions.

### JavaScript tests (`tests/e2e/**/*.js`)

- Use CommonJS imports (`require`) as current convention.
- Import order: external packages first (usually one line), then local helpers.
- Use 2-space indentation and semicolons.
- Name tests with behavior-focused sentences (what contract is validated).
- Keep assertions explicit and resilient (`expect(response).not.toBeNull()`, status bounds, URL checks).
- Prefer small helper functions for retry/utility logic.

### Python utilities (`tests/*.py`, `.infra/**/*.py`)

- Follow PEP 8 style (4 spaces, snake_case for functions/variables).
- Keep imports grouped: stdlib first, third-party second.
- Use explicit validation functions and fail fast on contract violations.
- Raise/handle errors with deterministic user-facing messages.
- Avoid introducing new dependencies unless clearly justified.

### Naming

- Functions: verb-based and descriptive (`validate_networks`, `init_openbao_db`).
- Variables: descriptive snake_case in Bash/Python, camelCase in JS.
- Test names: include expected behavior and boundary/route when useful.

### Error handling

- Fail closed for security-sensitive flows.
- Check command/API results explicitly before continuing.
- Keep error messages stable and grep-friendly.
- Prefer deterministic fallback behavior for user-facing auth flows.

## 7) Validation and Completion Expectations

- After modifications, run `make test`.
- For `k3s-migration`, run relevant tool-scoped e2e checks after each migrated tool and treat full e2e suite pass as the final epic gate.
- If tests fail, fix one failing component at a time and rerun.
- Do not stop at partial validation unless blocked; report exact blocker.
- Do not use destructive git operations unless explicitly requested.

## 8) Editing Safety Rules

- Never touch `no-vcs` paths unless explicitly asked.
- Do not reformat entire files.
- Do not rename/move files unless required by the task.
- Keep changes auditable and deterministic.
