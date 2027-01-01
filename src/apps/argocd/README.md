# argocd

Argo CD is the platform's GitOps controller and a first-class app module in
every environment: `local` (`gitops/local`), `demo`, `staging` and `prod`. It
serves at `argocd.<domain>` and only members of the `talos-cloud-admins` group
can use it.

Image: upstream `argo-cd` Helm chart `10.20.12` (`quay.io/argoproj/argocd`
`v3.6.6`), installed from `k8s/helmchart.yaml`.

## How it is deployed

- `k8s/helmchart.yaml` — the `HelmChart` CR in `kube-system` that installs the
  `argo-cd` release into the `argocd` namespace. The values pin
  `fullnameOverride: argo-cd` so the chart names are `argo-cd-server`, which
  the theme proxy and both bootstraps wait on. The bootstrap (`make bootstrap`
  locally, the OpenTofu `argocd` root remotely) applies it once; the GitOps
  overlay at `gitops/<env>/manifests/argocd/argocd/` replaces its
  `valuesContent` with the environment's values and from then on reconciles
  the same CR.
- `scripts/apply-bootstrap-fence.sh` — both bootstraps run it before writing
  the `sops-age` Secret: it renders the base manifests with the cluster's
  address ranges (local defaults; `up-<env>` passes the infra node address
  from `cloud-init.yaml.tftpl` and the `traefik` namespace) and applies the
  DNS filter, egress proxy and NetworkPolicies, so the key-bearing
  repo-server never starts under the chart's ingress-only bootstrap policy.
  The bootstrap chart values carry the same `dnsConfig` and proxy environment
  as the overlays; the overlay replaces them with the environment's values on
  its first sync. On a cluster whose live HelmChart values predate the fence
  it reapplies the bootstrap chart values and waits for the fenced pod
  templates to roll out before applying the policies, so an upgrade cannot
  strand an existing repo-server; the remote root runs it as its own OpenTofu
  resource, on every apply, before the repository Secret and root Applications
  are created.
- `k8s/ingress.yaml` — `argocd.<domain>` through Traefik. The route lands on
  the theme proxy; `k8s/security-headers.yaml` is the per-host Traefik
  middleware (the platform's HSTS/nosniff/referrer policy).
- `k8s/backup-sync-window.yaml` — grants the `backup` ServiceAccount in
  `talos-cloud` `get` and `patch` on the `default` AppProject: a backup or
  restore adds a deny sync window there to pause auto-sync (self-heal
  included) while it has writers stopped, and removes it when it lets the
  platform lock go. A `ValidatingAdmissionPolicy` and its binding confine that
  account's update to `spec.syncWindows`: RBAC cannot restrict a patch to one
  field, so every other spec field must come back unchanged, other sync
  windows are preserved, and any `platform-lock:` window it leaves has the
  helper's one deny shape.
- `k8s/network-policy.yaml` — the namespace is default-deny: Traefik reaches only
  the theme proxy, the theme proxy only the server, and the chart's own
  NetworkPolicies are disabled (`global.networkPolicy.create: false`) so every
  edge lives in this one file. The repo-server reaches only the DNS filter,
  Redis and the egress proxy — no Kubernetes API and no direct public internet.
- `k8s/egress-proxy.yaml` — a Squid forward proxy that is the repo-server's and
  the applicationset-controller's only public egress: `CONNECT` on 443 to
  GitHub (`.github.com`, `.githubusercontent.com`) and the Helm chart host
  (`traefik.github.io`) only, every other destination denied. It writes no PID
  file (`pid_filename none`): `/tmp` is shared across container restarts and a
  crashed instance would otherwise block every restart. Its 256Mi limit leaves
  room for the cold-start peak observed on a fresh prod node.
- `k8s/dns-filter.yaml` — a CoreDNS stub resolver on a reserved Service IP
  (`10.43.254.53`) that the repo-server and applicationset-controller use as
  their nameserver: it forwards `cluster.local` to the cluster resolver and
  answers every other name NXDOMAIN, so neither can exfiltrate through DNS.
- `k8s/theme-proxy.yaml` — a small nginx proxy in front of `argo-cd-server`. It
  serves the theme files from the `argocd-theme` ConfigMap and injects the
  pre-paint script into the SPA's `index.html` before `</head>`. Everything
  else (the REST API, gRPC-Web, websockets and response streams) passes
  through untouched; native HTTP/2 gRPC from the CLI is not proxied (use
  `--grpc-web` or a port-forward).
- `theme/` — `talos-cloud.css` maps argo-ui's classes onto the design-system
  tokens, `talos-cloud-theme.js` sets the variant and mode on the root element
  before first paint, and `scripts/render-theme.sh` regenerates the committed
  `tokens.css` in every overlay from `src/design-system`.

## Sign-in and RBAC

Argo CD signs in through Keycloak: the realm declares the confidential
`argocd` client (`https://argocd.<domain>/auth/callback`, `groups` scope) and
the overlay points `configs.cm.oidc.config` at the environment's issuer, with
the client secret kept in the SOPS-encrypted `argocd-oidc` Secret (`$argocd-oidc:clientSecret`,
labelled `app.kubernetes.io/part-of: argocd`). RBAC is deny-by-default:
`policy.default: ""` and `g, talos-cloud-admins, role:admin` — only the platform
admin group gets any access. The local `admin` account Argo CD generates stays
as break-glass; its password lives in the `argocd-secret` Secret.

The chart's dex server is disabled (`dex.enabled: false` in the bootstrap
values and every overlay): sign-in is direct OIDC, nothing uses dex, and its
API informers have no egress path — only the DNS rule still selects it.

Because the realm import runs only for a realm that does not exist yet, the
keycloak overlay also carries a `PostSync` Job that runs
`src/apps/keycloak/scripts/provision-client.sh argocd`, so the client is
provisioned into an existing realm too.

## Theme

The `argocd-theme` ConfigMap carries `tokens.css`, `talos-cloud.css` and
`talos-cloud-theme.js`; the server mounts it at `/shared/app/theme` and
`argocd-cm` sets `ui.cssurl: "./theme/talos-cloud.css"`. The script reads
`?talos-cloud-theme=<variant>[:<mode>]` first, then the `talos-cloud-theme`
cookie the site mirrors onto the parent domain, and otherwise defaults to Slate
with the operating system choosing light or dark. A query choice is mirrored
back into the cookie so it survives following a link.

## Local specifics

The local overlay mounts the mkcert CA into the server and sets `SSL_CERT_FILE`
so OIDC discovery trusts `https://auth.talos-cloud.local`; the remote overlays
use the public chain. KSOPS is mounted into the repo-server in every
environment with the `sops-age` Secret the bootstrap writes from the
environment's age key.
