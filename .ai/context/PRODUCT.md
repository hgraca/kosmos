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

When we run `make kup`, at the end, it must open all admin services and the public marketing entrypoint (`https://kosmos.local`)

### Product services

These are all the services that are not admin services.

#### Acceptance criteria for product service UI in the stack
* When an unauthenticated user reaches a product service UI, it should be redirected to the authentik login page
* When a user authenticated in authentik reaches a product service UI, it should be logged in automatically
* When a user authenticated in authentik clicks a product service button, it should be directed to a product service UI and be logged in automatically
* When a user authenticated and inside a product service UI clicks to logout, it should ge logged out and redirected to the authentik login page

### Admin services
These are the admin services:
* authentik
* mailpit
* traefik

These services are exposed without any authentication.
