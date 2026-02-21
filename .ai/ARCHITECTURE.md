# ARCHITECTURE

GOAL:
Build a modular, FOSS, self-hosted Google Workspace replacement.

--------------------------------------------------
CORE STACK
--------------------------------------------------

- Nextcloud
- Traefik
- PostgreSQL
- Redis
- Authentik

Planned:
- FOSS Git hosting (API required)
- OpenStack integration

--------------------------------------------------
ARCHITECTURAL PRINCIPLES
--------------------------------------------------

1. Production by default.
2. Single compose configuration.
3. Reverse proxy boundary enforced.
4. Network isolation enforced.
5. Named volumes only.
6. API-first services only.
7. FOSS only.
8. Stability over expansion.

--------------------------------------------------
PRIORITY ORDER
--------------------------------------------------

1. Stability
2. Security
3. Determinism
4. Extensibility
5. Feature growth
