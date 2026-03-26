## ~~Task 1 - Fix Authentik login credentials mismatch in `make creds`~~

- **Priority**: HIGH
- **Dependencies**: None
- **Owner**: @developer
- **Description**: Ensure Authentik credentials shown by `make creds` correspond to a login path that actually works for operators.

### Acceptance criteria

- Root cause for login failure is identified with concrete evidence.
- If credential source/semantics are incorrect, `make creds` output is corrected to report valid operational login credentials.
- If bootstrap-only semantics are the issue, output and/or docs clearly indicate bootstrap behavior and how to recover/reset login access.
- Add or update integration coverage to prevent regression.
- `make creds` remains secret-first with env-fallback.

## Task 2 - Restore deterministic Authentik admin login recovery

- **Priority**: HIGH
- **Dependencies**: Task 1
- **Owner**: @developer
- **Description**: Provide and validate a deterministic recovery path so operators can always set/reset Authentik admin login credentials to known values and then successfully authenticate.

### Acceptance criteria

- Root cause for persistent login failure after setting credentials is identified with runtime evidence.
- A deterministic recovery mechanism is implemented for Authentik admin login credentials (for example via app-local script and/or Make target) and documented.
- Running the recovery mechanism updates Authentik runtime credentials to the expected values.
- Login with recovered credentials succeeds at `https://authentik.kosmos.local`.
- Integration coverage is added/updated to prevent regression in credential recovery workflow and reporting consistency.
