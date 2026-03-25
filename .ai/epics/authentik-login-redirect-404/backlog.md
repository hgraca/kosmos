## Task 1 - Fix Authentik login redirect target rendering 404

- **Priority**: HIGH
- **Dependencies**: None
- **Owner**: @developer
- **Description**: Fix Authentik ingress/runtime routing so the default authentication flow URL resolves to the Authentik login UI instead of returning 404.

### Acceptance criteria

- Accessing `https://authentik.kosmos.local` as an unauthenticated user lands on a working Authentik login page (or Authentik-generated authentication flow page), not a 404.
- Direct access to `https://authentik.kosmos.local/flows/-/default/authentication/?next=/` does not return 404.
- Any required manifest or app configuration changes are implemented in app-local Authentik files under `src/apps/authentik/`.
- A regression integration test is added under `tests/Integration/src/apps/authentik/` that fails on the previous 404 behavior and passes after the fix.
- Existing Authentik integration tests remain passing.
