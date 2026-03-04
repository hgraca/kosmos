# Product decision records

## PDR-001 - Public marketing entrypoint on `www.kosmos.local`

- Status: Accepted
- Date: 2026-03-03
- Context:
  - Epic 01 requires a marketing website as the first user touchpoint on `www.kosmos.local`.
  - Current product default is SSO redirect for product service UIs.
- Decision:
  - `www.kosmos.local` is a public, unauthenticated marketing entrypoint.
  - This is an explicit exception to the default product-service SSO redirect behavior.
  - Authenticated product access remains required for product service domains (for example `nextcloud.kosmos.local`).
  - WordPress administrative interfaces must stay authenticated; exact enforcement approach is defined in architecture planning.
- Consequences:
  - Routing/auth policy must support domain-specific access behavior.
  - Acceptance tests must verify public access at `www.kosmos.local` and authenticated access on product service domains.
