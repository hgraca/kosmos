## Task 1 - Fix Authentik login credentials mismatch in `make creds`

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
