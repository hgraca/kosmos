# Traefik App Module

Traefik is the platform's only ingress controller. k3s bundles Traefik 2.x, so the cluster is
created with `--k3s-arg "--disable=traefik@server:0"` and this module owns the install.

## Files

- `k8s/helmchart.yaml` — the `HelmChart` CR that installs the upstream Traefik chart into
  `kube-system`. Applied as-is (no envsubst — it contains no `${VAR}` references). The filename
  matches the `helmchart*` glob the Makefile applies directly.
- `k8s/middleware.yaml` — the `traefik-dashboard-auth` basic-auth middleware, in `kube-system`
  because Traefik resolves a middleware only inside its route's namespace; and
  `security-headers`, in `talos-cloud` for the same reason, attached per host.
- `k8s/security-middlewares.yaml` — the three edge IP filters: `security-blocklist`
  (`denyip`), `security-reputation` (`threatdb`) and `security-crowdsec` (the CrowdSec
  bouncer), all in `kube-system` and attached at the `websecure` entrypoint in `helmchart.yaml`.
- The chart also enables JSON access logs (headers dropped except `User-Agent` and
  `Accept`) and exports them over OpenTelemetry to the portal's internal
  `sites-usage-ingest` Service (`:8092/v1/logs`), while `dualOutput: true` keeps the
  stdio JSON log CrowdSec parses. It declares the pinned plugins and mounts
  `crowdsec-bouncer-key` read-only at `/etc/traefik/crowdsec`. `scripts/set-secrets.sh`
  writes that key for both namespaces; in GitOps it is the SOPS-encrypted
  `crowdsec-bouncer-key` secret in `gitops/local/manifests/kube-system/traefik/`
  (and in `crowdsec-keys` for the remote environments).
- `k8s/network-policy.yaml` — the fence around the pod: public entrypoints open, the API on 8080
  reachable only by the two proxies and the kubelet's probes. Applied through `envsubst`, because
  the cluster ranges are Make variables.
- `certs/` — local mkcert-generated certificate for the dashboard TLS secret.
- `tofu/` — app-scoped OpenTofu assets (none required for Traefik).

## Version

The chart version and the image tag are pinned separately: the chart's `appVersion` lags the
release, so `image.tag` names the Traefik build actually run. Both are asserted by
`tests/Integration/src/apps/traefik/helmchart-test.sh`.

## Dashboard

`https://traefik.talos-cloud.local/dashboard/` on the `websecure` entrypoint, behind bcrypt basic auth
(`traefik-dashboard-basic-auth`, written by `scripts/set-secrets.sh`) and served with the
`traefik-dashboard-tls` certificate.

## Cluster wiring

`make up` brings the cluster up through the GitOps bootstrap, which installs this chart, so a fresh
cluster has an ingress without a separate apply step. Do not re-create a cluster without the
`--k3s-arg` flag: k3s would install its own 2.x chart alongside this one.

## The API port is fenced, not removed

The dashboard and the API are served on the internal `traefik` entrypoint (8080) with
`--api.insecure=true` — there is no second authentication in front of the API, which is what makes
`traefik-api` reachable by the proxy that fronts it. That port used to be reachable from **every
pod in the cluster**, because no NetworkPolicy selected this pod.

`k8s/network-policy.yaml` now fences it:

| Port       | Open to                                                                         | Why                                                                                                     |
| ---------- | ------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| 8000, 8443 | everyone                                                                        | the public entrypoints; their source is a client address or the node's, so a selector cannot express it |
| 8080       | `talos-cloud` namespace, pods labelled `oauth2-proxy` or `oauth2-proxy-traefik` | the two proxies are the only things that front the API                                                  |
| 8080       | `TALOS_CLOUD_NODE_CIDR` and `TALOS_CLOUD_EDGE_CIDR`                             | the chart probes 8080 itself, and a probe is node→pod traffic                                           |

The ranges are Make variables (`TALOS_CLOUD_CLUSTER_CIDR`, `TALOS_CLOUD_SERVICE_CIDR`, `TALOS_CLOUD_API_CIDR`,
`TALOS_CLOUD_NODE_CIDR`, `TALOS_CLOUD_EDGE_CIDR`) passed to `envsubst`, because a k3s or k3d change moves them and a literal in a
manifest is a copy that drifts. Egress is deliberately unpoliced: Traefik proxies into `talos-cloud`,
`kube-system` and the API server, and an egress list here would be a second place to forget a route.

The metrics port is **not** opened. Nothing scrapes it — SigNoz is deferred — and an unused door is
still a door; the SigNoz change brings its own rule. Note that `helmchart.yaml`'s
`prometheus.io/port` says `8082` while the container exposes metrics on `9100`; the annotation is
wrong today and nothing notices because nothing scrapes it.

## IP filters ride the entrypoint; headers stay per host

Three middlewares in `k8s/security-middlewares.yaml` are attached at the `websecure` entrypoint in
`helmchart.yaml` — `security-blocklist` (curated ranges, `denyip` plugin), `security-reputation`
(FireHOL level1 every six hours, `threatdb` plugin, fail-open) and `security-crowdsec` (CrowdSec
bouncer in `stream` mode, every cluster range trusted). They run before any router, so every host
is covered and a route added later is covered the day it is added. None writes a response header,
so the reason the headers stay off the entrypoint does not apply to them.

The middlewares judge the client address Traefik sees. The chart sets
`service.spec.externalTrafficPolicy: Local` so a load balancer hands over the real client address;
if a proxy sits in front of Traefik, Traefik's `forwardedHeaders.trustedIPs` must name it and so
must the plugins — `forwardedHeadersTrustedIPs` on the CrowdSec bouncer and `trustedProxyDepth` on
threatdb. In local k3d the peer is the edge proxy's address, which `clientTrustedIPs` and the
reputation `allowList` trust; a ban there is proved by the runtime test's wiring checks, not by a
browser request.

## Security headers are attached per host, not per entrypoint

`k8s/middleware.yaml` defines a `security-headers` Middleware in `talos-cloud`, attached to
`git.talos-cloud.local` by one annotation on the forge's Ingress. `sites` sets the same headers itself,
in `server.js`, because it serves every byte of the portal and every user site.

They are **not** attached to the `websecure` entrypoint, and that is a measurement rather than a
preference. The identity provider already answers with:

```
strict-transport-security: max-age=31536000; includeSubDomains
referrer-policy: no-referrer
content-security-policy: frame-src 'self'; frame-ancestors 'self'; object-src 'none'
x-content-type-options: nosniff
```

An entrypoint middleware replaces those values for every host it serves, so it would have shortened
HSTS from a year to a day, loosened the referrer policy, and dropped `object-src 'none'` and
`frame-src 'self'` — weakening the identity provider in order to add headers to the forge and the
portal. `auth.talos-cloud.local` is therefore left alone, deliberately, and it already satisfies the
policy on its own.

The platform middleware sets no `X-Frame-Options` — it neither adds nor overrides one: single
logout frames a sibling subdomain, and XFO compares origins, so `DENY` and `SAMEORIGIN` both refuse
it. `frame-ancestors` is the only expression that allows one, which is why the portal's framing
policy is a CSP rather than an XFO header.

That is not the same as "no X-Frame-Options anywhere": Forgejo sends its own `SAMEORIGIN` and the
middleware leaves it alone, which is why `git.talos-cloud.local` answers with both models' shapes. Adding
`frame-ancestors` there would loosen Forgejo's policy to every Talos Cloud host, so it is deliberately
left out of the forge's route.
