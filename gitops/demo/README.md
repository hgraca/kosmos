# Demo GitOps

Argo CD reconciles the ephemeral demo cluster from this directory. OpenTofu
(`src/platform/tofu/demo/argocd/`) installs Argo CD once and applies the
`kosmos-demo-root` Application; everything below it lives here.

## Layout

- `apps/` — the app-of-apps children; each file is an Argo CD `Application`.
  - `argocd.yaml` — self-management: Argo CD reconciles its own Helm release
    and publishes itself at `argocd.talos-cloud.eu`. The host is static here,
    so the Makefile refuses a demo `KOSMOS_PUBLIC_DOMAIN` other than
    `talos-cloud.eu`.
  - `traefik.yaml` — ingress controller, with a Let's Encrypt certificate
    resolver using the Hetzner Cloud DNS-01 challenge (`provider: hetzner`).

## How the pipeline fits together

1. `make demo-up` runs OpenTofu: the `infra` root provisions the Hetzner server,
   firewall, primary IP, Cloud DNS records and a k3s cluster whose cloud-init
   disables the bundled Traefik; the `argocd` root installs Argo CD, the Traefik
   namespace and the Hetzner DNS token secret, the repository read secret, and
   the `kosmos-demo-root` Application.
2. Argo CD syncs `apps/`: it reconciles itself and Traefik. Traefik is
   configured for a Let's Encrypt certificate per ingress host through DNS-01,
   using the Hetzner token from the `traefik-hetzner-dns` secret; the first
   certificate is issued for the Argo CD Ingress host.
3. `make demo-down` destroys the `argocd` root and then the `infra` root, which
   deletes the server and the DNS records.

## Secrets

Cluster secrets committed to Git will be encrypted with SOPS + age when the app
layer lands; the private age key is delivered to the cluster out of band and
never committed. Until then the only secrets are the two OpenTofu seeds during
bootstrap — the dedicated Traefik DNS token and the repository read token. The
provisioning `HCLOUD_TOKEN` is never given to the cluster.

The Let's Encrypt account email is the literal `admin@talos-cloud.eu` in
`apps/traefik.yaml`.

## Adding the Kosmos apps

The core applications (Keycloak, PostgreSQL, Forgejo, Garage, Sites, Nextcloud)
are the next increment. Each gets an `apps/<name>.yaml` here; its manifests come
from `src/apps/<name>/k8s`, rendered for the demo domain through a Kustomize
overlay (the `make apply` `envsubst` pipeline does not run under Argo CD), with
`set-secrets.sh` replaced by SOPS-encrypted secrets and `seed.sh` run as a
one-shot Job.
