# Demo GitOps

Argo CD reconciles the ephemeral demo cluster from this directory. OpenTofu
(`src/platform/tofu/demo/argocd/`) installs Argo CD once and applies the
`kosmos-demo-root` Application; everything below it lives here.

## Layout

- `apps/` — the app-of-apps children; each file is an Argo CD `Application`.
  - `argocd.yaml` — self-management: Argo CD reconciles its own Helm release
    and publishes itself at `argocd.talos-cloud.eu`. The host is static here,
    so the Makefile refuses a demo `KOSMOS_PUBLIC_DOMAIN` other than
    `talos-cloud.eu`. It also mounts KSOPS and the `sops-age` secret into the
    repo-server.
  - `traefik.yaml` — ingress controller, with a Let's Encrypt certificate
    resolver using the Hetzner Cloud DNS-01 challenge (`provider: hetzner`).
- `manifests/<namespace>/<app-name>/` — one Kustomize overlay per application.
  The overlay builds from the local manifests under `src/apps/<app>/k8s` and
  carries only what the demo changes: the data path under
  `/var/lib/kosmos/storage`, the demo hostnames, and SOPS-encrypted secrets.
  The `demo-manifests` ApplicationSet that turns every such directory into an
  Application is created by the `argocd` OpenTofu root — OpenTofu owns it so
  it can follow the same revision as the root application
  (`KOSMOS_DEMO_REVISION`).

## How the pipeline fits together

1. `make demo-up` runs OpenTofu: the `infra` root provisions the Hetzner server,
   firewall, primary IP, Cloud DNS records and a k3s cluster whose cloud-init
   disables the bundled Traefik and creates `/var/lib/kosmos/storage`; the
   `argocd` root applies the shared workload namespace baseline
   (`src/platform/k8s/namespace.yaml`), installs Argo CD, the Traefik namespace
   and the Hetzner DNS token secret, the repository read secret, the
   `kosmos-demo-root` Application and the `demo-manifests` ApplicationSet;
   `demo-up` then writes the `sops-age` secret from the operator's age key file.
2. Argo CD syncs `apps/`: it reconciles itself and Traefik, and the
   `ApplicationSet` creates one Application per overlay directory. Traefik is
   configured for a Let's Encrypt certificate per ingress host through DNS-01,
   using the Hetzner token from the `traefik-hetzner-dns` secret.
3. `make demo-down` destroys the `argocd` root and then the `infra` root, which
   deletes the server and the DNS records.

## Secrets

App secrets are SOPS-encrypted Kubernetes Secrets committed as
`*.sops.yaml` in the overlay (`src/scripts/demo-sops.sh` writes one). The
`.sops.yaml` at the repo root encrypts only `data`/`stringData`, so the
manifest structure stays readable. Argo CD's repo-server runs KSOPS with the
age private key from the `sops-age` Secret, which `make demo-up` writes from
`KOSMOS_DEMO_SOPS_AGE_KEY_FILE` on the operator host — the key is never in
git and never in OpenTofu state.

The committed secrets are encrypted to the demo instance's age recipient in
`.sops.yaml`. An operator holding that private key file can use them as they
are; anyone starting from their own key pair regenerates them with
`src/scripts/demo-sops.sh` after putting their public key into `.sops.yaml`
— the box is ephemeral, so fresh random values are fine.

The provisioning `HCLOUD_TOKEN` is never given to the cluster.

The Let's Encrypt account email is the literal `admin@talos-cloud.eu` in
`apps/traefik.yaml`.

## Adding the Kosmos apps

Each app gets a directory `manifests/<namespace>/<app-name>/` with a
`kustomization.yaml` that lists the files of `src/apps/<name>/k8s` as
resources, patches the demo differences, and generates its SOPS-encrypted
secrets through a `ksops` generator. The overlay's base lives outside its
directory, so Argo CD builds with `--load-restrictor LoadRestrictionsNone`.
Secrets are written with `src/scripts/demo-sops.sh <overlay> <secret-name>`,
which reads `KEY=VALUE` lines from stdin so the plaintext never appears in the
argument list. The `make apply` `envsubst` pipeline still serves the local
cluster; the demo overlay is the only consumer of the GitOps path.
