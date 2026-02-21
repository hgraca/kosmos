# GENERAL

Project: a FOSS, containerized, self-hosted Google Workspace alternative.
All configuration is production-grade by default.

--------------------------------------------------
EXECUTION MODEL
--------------------------------------------------

Follow `RULES.md` for validation/health checks and change control.

--------------------------------------------------
MAKEFILE AUTHORITY
--------------------------------------------------

Allowed commands:
- `make up`
- `make down`
- `make purge`
- `make test`

Never bypass the Makefile. Extend the Makefile if lifecycle changes are required.

--------------------------------------------------
CHANGE CONSTRAINTS
--------------------------------------------------

In addition to `RULES.md`:
- Preserve reverse proxy integration.
- Do not remove persistent volumes.

--------------------------------------------------
FOSS + API REQUIREMENT
--------------------------------------------------

All services must:
- Be FOSS
- Provide stable API
- Support future unified SPA integration

--------------------------------------------------
SECURITY MODEL
--------------------------------------------------

See `RULES.md`.

--------------------------------------------------
DETERMINISM
--------------------------------------------------

All changes must be idempotent, re-runnable, and stable across restarts.
