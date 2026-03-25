## Task 1 - Add Authentik bootstrap admin credentials to consolidated `make creds`

- **Priority**: HIGH
- **Dependencies**: None
- **Owner**: @developer
- **Description**: Extend consolidated credentials reporting so `make creds` includes Authentik bootstrap admin login credentials (username/email + password) using secret-first with env-fallback behavior.

### Acceptance criteria

- `make creds` output includes a new Authentik row for bootstrap admin login credentials with username/email and password values.
- `src/scripts/show-credentials.sh` resolves Authentik bootstrap admin credentials using secret-first + env-fallback.
- Fallback environment keys are present in `.env.dist` and `.env`:
  - `AUTHENTIK_BOOTSTRAP_EMAIL`
  - `AUTHENTIK_BOOTSTRAP_PASSWORD`
- `src/apps/authentik/scripts/set-secrets.sh` stores Authentik bootstrap admin credentials in a Kubernetes secret so consolidated credentials can read them secret-first.
- `tests/Integration/platform/consolidated-credentials-target-test.sh` is extended to validate this new Authentik bootstrap admin credential row and fallback behavior.
- Existing consolidated credentials test remains passing.
