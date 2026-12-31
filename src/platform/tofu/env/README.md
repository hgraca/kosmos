# Remote environments (Hetzner + k3s + Argo CD)

One OpenTofu root for every remote environment — `demo`, `staging` and `prod`.
It provisions a Hetzner Cloud server with k3s, bootstraps Argo CD, and hands the
rest to the GitOps path in [`gitops/<env>/`](../../../../gitops/README.md). The
root is shared; each environment's shape is one row of the `profiles` table in
`infra/main.tf` and its state is its own OpenTofu workspace
(`terraform.tfstate.d/<env>/`, gitignored).

| environment | domain                | server | records in `talos-cloud.eu` | backups | protection | mail ports     | data volume |
| ----------- | --------------------- | ------ | --------------------------- | ------- | ---------- | -------------- | ----------- |
| `demo`      | `demo.talos-cloud.eu` | cpx32  | `demo`, `*.demo`            | no      | off        | closed         | none        |
| `staging`   | `stg.talos-cloud.eu`  | cpx32  | `stg`, `*.stg`              | yes     | on         | 25/465/993/995 | 50 GB       |
| `prod`      | `talos-cloud.eu`      | cpx42  | `@`, `*`                    | yes     | on         | 25/465/993/995 | 50 GB       |

The domains come from `src/scripts/env-domain.sh`. `staging` and `prod` keep
`/var/lib/talos-cloud/storage` on an `hcloud_volume`, so the server can be
rebuilt without losing data; the demo is ephemeral and keeps nothing.

## Layout

- `infra/` — cloud infrastructure: SSH key, primary IPv4, firewall, server
  (cloud-init installs k3s with the bundled Traefik disabled and mounts the
  volume), Hetzner Cloud DNS records, the storage volume, and the kubeconfig
  fetch. A profile's `delete_protection` holds unless `TF_VAR_delete_protection=false`
  is passed (the purge does that before destroying).
- `argocd/` — cluster bootstrap: the `src/apps/argocd` HelmChart CR (applied
  once, k3s's HelmController installs the release), the `traefik` namespace and
  its Hetzner-DNS-token secret, the repository read secret, the namespace
  baseline, and the `talos-cloud-<env>-root` app-of-apps Application with the
  `<env>-manifests` ApplicationSet over `gitops/<env>/manifests/*/*`. The
  overlay `gitops/<env>/manifests/argocd/argocd/` reconciles the same HelmChart
  CR afterwards, with the environment's values.

State is local and per environment: run a root through
`src/scripts/env-common.sh`'s `env_tofu_init`, which selects the environment's
workspace.

## Prerequisites

- `tofu` (OpenTofu >= 1.10 for the `argocd` root's `removed` lifecycle; `infra` needs >= 1.7, `s3` >= 1.6), `ssh`/`scp` and `kubectl` on the operator machine.
- An SSH key pair per environment; its public half is installed on the server
  and its private half fetches `/etc/rancher/k3s/k3s.yaml`.
- A Hetzner Cloud API token that can manage servers **and** Cloud DNS zones
  (the Cloud DNS API, not the deprecated legacy DNS), held on the operator only
  as `HCLOUD_TOKEN`.
- A dedicated DNS credential per environment — `TALOS_CLOUD_<ENV>_DNS_TOKEN` —
  which Traefik reads for the ACME DNS-01 challenge; scope it to the DNS zone
  rather than reusing `HCLOUD_TOKEN`.
- A read-only GitHub token so Argo CD can read this repository
  (`ARGOCD_REPO_TOKEN`).
- An age key pair per environment for the SOPS-encrypted app secrets
  (`age-keygen -o <file>`): the public key goes into `.sops.yaml` at
  the repo root, the private key file into `TALOS_CLOUD_<ENV>_SOPS_AGE_KEY_FILE`.
  Keep the key files in the checkout's gitignored `.age/` folder — `up-<env>`
  writes the key into the `sops-age` Secret, never into git or the OpenTofu
  state. Regenerate the environment's `*.sops.yaml` files with
  `src/scripts/demo-sops.sh` after choosing its key pair. `sops` is needed on the
  operator host for that.
- The `talos-cloud.eu` zone already exists in Hetzner Cloud DNS.

Fill the environment's block in `.env` (see `.env.dist`); the demo's:

```dotenv
HCLOUD_TOKEN=...
ARGOCD_REPO_TOKEN=...
TALOS_CLOUD_DEMO_DNS_TOKEN=...
TALOS_CLOUD_DEMO_OPERATOR_CIDRS=<your-ip>/32
TALOS_CLOUD_DEMO_SSH_PUBLIC_KEY_FILE=/home/<user>/.ssh/id_ed25519.pub
TALOS_CLOUD_DEMO_SSH_PRIVATE_KEY_FILE=/home/<user>/.ssh/id_ed25519
TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE=/path/to/checkout/.age/demo-age.key
```

Use absolute paths in `.env`: the Makefile includes it as makefile syntax, so
`$HOME` would be read as a make variable. A leading `~/` set through the
environment (or a `~`-free absolute path) is fine; the scripts expand it. Leave
values unquoted: make keeps the quotes in the exported value, so a quoted
`TALOS_CLOUD_<ENV>_OPERATOR_CIDRS` fails the script's CIDR check.

## Usage

```bash
make up-<env>      # provision or start, import the images, bootstrap Argo CD, wait to sync
make images-<env>  # rebuild and re-import the local images only
make down-<env>    # stop the server; address, DNS and data are kept
make rebuild-<env> # replace the server keeping its volume and DNS, then up
make purge-<env>   # destroy the Argo CD bootstrap, server, volume and DNS records
make reset-<env>   # purge + up
```

`purge-prod` and `rebuild-prod` refuse to run without `CONFIRM=prod`:
`make purge-prod CONFIRM=prod`. `TALOS_CLOUD_ENV_REVISION` selects the branch or
tag the root application tracks (default `main`).

## What runs today

After `make up-<env>`, Argo CD reconciles Traefik from `gitops/<env>/apps/` and
itself from `gitops/<env>/manifests/argocd/argocd/`. Traefik is the ingress controller (k3s's bundled one is
disabled) and bootstrap routers request a wildcard certificate for the
environment's domain through the Hetzner DNS-01 challenge and the apex through
TLS-ALPN-01; every host the environment routes matches one of them. For demo,
whose root disk the purge destroys, the ACME state is saved over SSH by
`make purge-demo` and restored by the next `make up-demo`, so repeated runs reuse
the certificates instead of re-issuing them. Environments with a data volume
keep `acme.json` on it across a rebuild.

The Talos Cloud application layer (Keycloak, PostgreSQL, Forgejo, Garage, Sites,
Nextcloud) lands as Kustomize overlays under `gitops/<env>/manifests/`: the
`<env>-manifests` ApplicationSet that the `argocd` root creates
(`src/platform/tofu/env/argocd/main.tf`) turns each
`manifests/<namespace>/<app-name>/` into an Application, following the same
revision as the root. The overlay builds from `src/apps/<name>/k8s` and adds the
environment's data paths and SOPS-encrypted secrets. PostgreSQL, Keycloak,
Forgejo, Garage, Sites and Nextcloud all run, together with the seeder that
reconciles accounts, sites and buckets; the Nextcloud bootstrap runs as a Job
in its overlay.

## Upgrading from the former `src/platform/tofu/demo` root

The demo root moved here and its state moved from `terraform.tfstate` (one file
in `src/platform/tofu/demo/{infra,argocd}`) to the `demo` OpenTofu workspace
(`terraform.tfstate.d/demo/terraform.tfstate`). With a running demo, either:

- move the two state files: `mkdir -p src/platform/tofu/env/{infra,argocd}/terraform.tfstate.d/demo`
  and `mv src/platform/tofu/demo/{infra,argocd}/terraform.tfstate` into the
  `demo/` directory of the matching new root (copy the old `.terraform.lock.hcl`
  is unnecessary — the new root has its own), then **forget the old DNS
  resources before the first apply** — the old state carries
  `hcloud_zone_rrset.apex` and `hcloud_zone_rrset.wildcard` (`@` and `*`), which
  this root no longer manages (it owns `hcloud_zone_rrset.records["demo"]` and
  `["*.demo"]`). Applying with them still in state would plan their destruction
  and delete the `@`/`*` records:

  ```bash
  tofu -chdir=src/platform/tofu/env/infra workspace select demo
  tofu -chdir=src/platform/tofu/env/infra state rm \
    hcloud_zone_rrset.apex hcloud_zone_rrset.wildcard
  ```

  The records stay in the zone, pointed at the old demo server; `up-demo` then
  owns only `demo` and `*.demo`. When production comes up it owns `@`/`*`, and
  because its precondition refuses to overwrite foreign A records, point those
  records at the production address (or remove them when the demo is
  decommissioned) before `up-prod`; or

- destroy the old stack with the old tree first and start clean with `make up-demo`.

Until that move is done the scripts refuse to run against a root that still
has a `terraform.tfstate`: they select the environment's workspace and would
otherwise act on an empty one (a duplicate server, or a purge that reports
success without touching the real stack).

The retired `TALOS_CLOUD_PUBLIC_DOMAIN` key may be removed from `.env`: the
domain is derived from `TALOS_CLOUD_ENV` and the key is ignored.

## Provider behaviour the lifecycle relies on

The pinned `hcloud` provider treats `hcloud_ssh_key.public_key` as
requires-replace and `hcloud_server.ssh_keys` as force-new, so an apply that
changes those inputs replaces the server. That is why `purge-<env>` and
`rebuild-<env>` lift delete protection with an apply scoped by
`-target=hcloud_server.this -target=hcloud_volume.storage`, passing none of the
provisioning inputs: nothing else is planned against the placeholder values.

## Notes

- The firewall allows SSH (22) and the k3s API (6443) only from the
  environment's `TALOS_CLOUD_<ENV>_OPERATOR_CIDRS`; 80 and 443 are public;
  staging and prod also open 25/465/993/995 for the mail server.
- Staging and prod own a `mail` A record, the primary IP's PTR
  (`hcloud_rdns`), both pointing at `mail.<environment domain>`, and the TXT
  rrset at each mail domain's apex — the SPF record, plus Google Postmaster's
  domain verification on production (`txt_rrsets` in the profiles table) — so
  that set has one owner and is reviewable here; the precondition refuses to
  replace an existing TXT set holding a record the table does not list. A set
  Inbuxa already published when the environment was seeded is adopted through
  an `import` block rather than created again. The
  other mail records inside the domain (MX, DKIM, DMARC and the
  SRV/autoconfig names) are published by Inbuxa itself through the
  environment's Hetzner DNS credential (the same `TALOS_CLOUD_<ENV>_DNS_TOKEN`
  Traefik's ACME challenge uses). Inbuxa's ACME certificate for `mail.<domain>`
  is issued over DNS-01 through the same connection.
- **Hetzner blocks outbound port 25 by default.** Before the environment's
  first outgoing delivery, ask Hetzner (Cloud Console support request) to
  unblock port 25 for the environment's server; until then the MTA cannot
  reach other mail servers, though inbound mail and in-cluster submission
  still work. Ports 25/465/993/995 are opened by the firewall profile
  above; a change to it reaches a running server when `tofu apply` runs in that
  environment's workspace.
- `talos-cloud.eu` is the platform's own zone (no unrelated services): each
  environment owns its records (`demo`/`*.demo`, `stg`/`*.stg`, `@`/`*`) and the
  apply and the pre-destroy plan both refuse when those sets hold any other
  address. The kubeconfig fetch pins the server host key in
  `<kubeconfig>.known_hosts`.
- The demo is treated as production-shaped in naming only: the shared-domain
  ADR (`20261129205200`) is accepted for the demo with synthetic data and is
  revisited before any real tenant.
- The Makefile derives the domain from the environment
  (`src/scripts/env-domain.sh`) and refuses a `PLATFORM_DOMAIN` that disagrees.
