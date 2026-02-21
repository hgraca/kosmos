# RULES

This file overrides all other documentation. If conflict exists: `RULES.md` wins.

--------------------------------------------------
1. ENVIRONMENT MODEL
--------------------------------------------------

- Single docker-compose configuration.
- Production-grade only. No dev-mode stacks.
- No profiles.
- Local-only TLS exceptions allowed.

--------------------------------------------------
2. CHANGE CONTROL
--------------------------------------------------

MUST:
- Modify smallest possible surface.
- Preserve service names.
- Preserve networks.
- Preserve volumes.
- Preserve compose structure.

MUST NOT:
- Refactor unrelated systems.
- Reformat entire files.
- Rename services without instruction.
- Add speculative improvements.

--------------------------------------------------
3. VALIDATION LOOP
--------------------------------------------------

After every modification:

1. Run `make test`.
2. Evaluate health.
3. If failure:
   - Diagnose one failing component.
   - Apply minimal fix.
   - Repeat.

Maximum iterations: 100. If reached, abort, output a structured failure report, and stop editing.

--------------------------------------------------
4. HEALTH CRITERIA
--------------------------------------------------

Healthy system requires:
- All containers running
- Healthchecks passing
- No restart loops
- Reverse proxy responding
- TLS active
- No critical log errors
- DB reachable
- Cache reachable
- Identity provider reachable

--------------------------------------------------
5. SECURITY RULES
--------------------------------------------------

Mandatory:
- No hardcoded secrets
- No default credentials
- TLS required
- Restart policies defined
- Resource limits defined
- Healthchecks required
- No direct public ports (all ingress via reverse proxy)

Forbidden:
- Exposed PostgreSQL ports
- Exposed Redis ports
- Privileged containers
- Host networking
- `latest` image tags

--------------------------------------------------
6. FOSS ENFORCEMENT
--------------------------------------------------

All services must:
- Be open source
- Provide documented API
- Be self-hostable
- Not depend on SaaS

If license unclear, do not introduce.

--------------------------------------------------
7. DETERMINISM
--------------------------------------------------

Services must:
- Use fixed image tags
- Define explicit networks
- Define explicit volumes
- Define explicit restart policy
- Define healthchecks

Compose must be idempotent.

--------------------------------------------------
8. STOP CONDITION
--------------------------------------------------

Stop when:
- System stable
- Logs clean
- Healthchecks passing
- Endpoints reachable
