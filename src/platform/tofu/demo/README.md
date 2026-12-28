# Demo server (Hetzner + k3s + Argo CD)

The ephemeral demo stack: OpenTofu provisions one Hetzner CPX32 server with k3s,
bootstraps Argo CD, and hands the rest to the GitOps path in [`gitops/demo/`](../../../../gitops/demo/README.md).
The box is booted and torn down often, so nothing on it is precious: no backups,
no delete protection, local OpenTofu state.

## Layout

- `infra/` — cloud infrastructure: SSH key, primary IPv4, firewall, CPX32 server
  (cloud-init installs k3s with the bundled Traefik disabled), Hetzner Cloud DNS
  records (`demo` and `*.demo` A records in the `talos-cloud.eu` zone, leaving
  `@` and `*` to production), and the kubeconfig fetch.
- `argocd/` — cluster bootstrap: the `argo-cd` Helm release, the `traefik`
  namespace and its Hetzner-DNS-token secret, the repository read secret, and
  the `talos-cloud-demo-root` app-of-apps Application.

Both roots keep their state locally (`.terraform/`, `*.tfstate` are gitignored);
each is applied with `tofu -chdir=…`.

## Prerequisites

- `tofu` (OpenTofu >= 1.6), `ssh`/`scp` and `kubectl` on the operator machine.
- An SSH key pair; its public half is installed on the server and its private
  half fetches `/etc/rancher/k3s/k3s.yaml`.
- A Hetzner Cloud API token that can manage servers **and** Cloud DNS zones
  (the Cloud DNS API, not the deprecated legacy DNS), held on the operator only
  as `HCLOUD_TOKEN`.
- A separate DNS credential for `TALOS_CLOUD_DEMO_DNS_TOKEN`, which Traefik reads for
  the ACME DNS-01 challenge — scope it to the demo DNS zone rather than reusing
  `HCLOUD_TOKEN`.
- A read-only GitHub token so Argo CD can read this repository.
- An age key pair for the SOPS-encrypted app secrets
  (`age-keygen -pq=false -o <file>`): the public key goes into `.sops.yaml` at
  the repo root, the private key file into `TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE`
  (which `demo-up` writes into the `sops-age` Secret — never into git or the
  OpenTofu state). The committed `*.sops.yaml` files are encrypted to the
  recipient in `.sops.yaml`: use the same key file, or regenerate them with
  `src/scripts/demo-sops.sh` after choosing your own key pair — keeping the
  fixed `admin` values of the seeded user logins (`gitops/demo/README.md`).
  `sops` is needed on the operator host for that.
- The `talos-cloud.eu` zone already exists in Hetzner Cloud DNS.

Fill the demo block in `.env` (see `.env.dist`):

```dotenv
HCLOUD_TOKEN=...
TALOS_CLOUD_DEMO_DNS_TOKEN=...
ARGOCD_REPO_TOKEN=...
TALOS_CLOUD_DEMO_OPERATOR_CIDRS=<your-ip>/32
TALOS_CLOUD_DEMO_SSH_PUBLIC_KEY_FILE=/home/<user>/.ssh/id_ed25519.pub
TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE=/home/<user>/.ssh/id_ed25519
TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE=/home/<user>/.config/talos-cloud/demo-age.key
```

Use absolute paths in `.env`: the Makefile includes it as makefile syntax, so
`$HOME` would be read as a make variable. A leading `~/` set through the
environment (or a `~`-free absolute path) is fine; `demo-up` expands it. Leave
values unquoted: make keeps the quotes in the exported value, so a quoted
`TALOS_CLOUD_DEMO_OPERATOR_CIDRS` fails the script's CIDR check.

## Usage

```bash
make demo-up     # provision, import the built images, bootstrap Argo CD, wait to sync
make demo-images # rebuild and re-import the local images only
make demo-down   # destroy the Argo CD bootstrap, then the server and DNS
```

`TALOS_CLOUD_DEMO_REVISION` selects the branch or tag the root application tracks
(default `main`). `make demo-up` seeds the environment as `TALOS_CLOUD_ENV=demo` and
uses `https://auth.${TALOS_CLOUD_PUBLIC_DOMAIN}/realms/talos-cloud` as the issuer.

## What runs today

After `make demo-up`, Argo CD reconciles itself and Traefik from
`gitops/demo/apps/`. Traefik is the ingress controller (k3s's bundled one is
disabled) and bootstrap routers request a wildcard certificate for the domain
through the Hetzner DNS-01 challenge and the apex through TLS-ALPN-01; every
host the demo routes matches one of them. The ACME state is saved from the server
over SSH by `make demo-down` and restored by the next `make demo-up`, so
repeated runs reuse the certificates instead of re-issuing them.

The Talos Cloud application layer (Keycloak, PostgreSQL, Forgejo, Garage, Sites,
Nextcloud) lands as Kustomize overlays under `gitops/demo/manifests/`: the
`demo-manifests` ApplicationSet that the `argocd` root creates
(`src/platform/tofu/demo/argocd/main.tf`) turns each
`manifests/<namespace>/<app-name>/` into an Application, following the same
revision as the root. The overlay builds from `src/apps/<name>/k8s` and adds
the demo's data paths and SOPS-encrypted secrets. PostgreSQL, Keycloak,
Forgejo, Garage, Sites and Nextcloud all run, together with the seeder that
reconciles accounts, sites and buckets; the Nextcloud bootstrap runs as a Job
in its overlay.

## Notes

- The firewall allows SSH (22) and the k3s API (6443) only from
  `TALOS_CLOUD_DEMO_OPERATOR_CIDRS`; 80 and 443 are public.
- `talos-cloud.eu` is the platform's own zone (no unrelated services): the
  stack owns its `demo` and `*.demo` A records, while `@` and `*` belong to
  production. The apply and the pre-destroy plan both refuse when those sets
  hold any other address. The kubeconfig fetch pins the
  server host key in `<kubeconfig>.known_hosts`.
- The demo is treated as production-shaped in naming only: the shared-domain
  ADR (`20261129205200`) is accepted for the demo with synthetic data and is
  revisited before any real tenant.
- The demo serves on `demo.talos-cloud.eu` (`src/scripts/env-domain.sh`): the
  GitOps layer publishes Argo CD on `argocd.demo.talos-cloud.eu`, so the
  Makefile derives the domain from the environment and refuses a `PLATFORM_DOMAIN`
  that disagrees.
