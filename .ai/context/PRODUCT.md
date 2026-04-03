# PRODUCT

Project: a FOSS, containerized, self-hosted Google Workspace alternative.
All configuration is production-grade by default.

We are setting up all containers in k3s.

## FOSS ENFORCEMENT

All services must:
* Be free and open source (FOSS)
* Provide a stable and documented API
* Be self-hostable
* Not depend on SaaS
* All services must allow for OIDC SSO, except for low level services like database, cache and admin services.

If license unclear, do not introduce.

## Services

There are services with a UI exposed to the users as part of the product (product services),
and there are services exposed but only as part of the administration stack (admin services).

When we run `make up`, at the end, it must open all admin services and the public marketing entrypoint (`https://kosmos.local`)

### Product services

These are all the services that are not admin services.

#### Acceptance criteria for product service UI in the stack
* When an unauthenticated user reaches a product service UI, it should be redirected to the authentik login page
* When a user authenticated in authentik reaches a product service UI, it should be logged in automatically
* When a user authenticated in authentik clicks a product service button, it should be directed to a product service UI and be logged in automatically
* When a user authenticated and inside a product service UI clicks to logout, it should be logged out and redirected to the WordPress front page

### Admin services
These are the admin services:
* authentik
* garage-webui
* grafana
* mailpit
* traefik

These services are exposed without any authentication.

## Platform Admin

- A single admin identity spans all Kosmos applications.
- The Authentik `kosmos-admins` group is the source of truth for platform-wide admin access.
- Any app added to Kosmos must map `kosmos-admins` group membership to the app's highest admin role via OIDC group claims.
- The `groups` OIDC scope must be requested by all product services to receive group membership claims.
- The admin email must be consistent across all apps for automatic OIDC account linking.

## Platform User

- The Authentik `kosmos-users` group is the source of truth for regular (non-admin) user access.
- Members of `kosmos-users` must NOT have access to any admin backoffice — not in Authentik, not in WordPress, and not in any current or future product or admin service.
- Any app added to Kosmos must map `kosmos-users` group membership to the app's lowest-privilege end-user role (e.g., WordPress `subscriber`).
- Users not in `kosmos-admins` default to the `kosmos-users` privilege level for all product services.
- Regular user credentials are provided through the `.env` file, following the same env variable conventions as other credentials.
