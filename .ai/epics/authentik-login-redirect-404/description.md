## Stakeholder request

`authentik.kosmos.local` redirects to:

`https://authentik.kosmos.local/flows/-/default/authentication/?next=/`

and renders `404`.

Expected behavior: unauthenticated access should land on a working Authentik login page.

## Business impact

- Users cannot authenticate through the main Authentik entrypoint.
- Product-service SSO entry flow is blocked.
