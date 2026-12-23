# Garage Web UI

Admin console for the Garage S3-compatible object storage backend.

Image: `khairul169/garage-webui:1.1.0` (MIT)

## Access

`https://garage.talos-cloud.local` is an OIDC client of the `talos-cloud` realm, gated by
`oauth2-proxy` in **proxy mode**: an anonymous visitor is redirected to Keycloak,
and only members of `talos-cloud-admins` reach the console.

The console's own basic auth (`AUTH_USER_PASS`) is deliberately **not** configured.
It would ask for a second password behind the proxy, and Keycloak is the single
identity source for every application on the platform.

## Permissions

The console uses the Garage admin token (`garage-credentials`) and therefore sees
every bucket in the cluster. It is a platform-operator tool, not a per-user
console — per-user S3 keys are scoped at the Garage API level instead.
