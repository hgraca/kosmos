# GitOps overlays

Argo CD reconciles the environment's cluster from this directory. OpenTofu
(`src/platform/tofu/env/argocd/`) installs Argo CD once and applies the
`talos-cloud-<env>-root` Application; everything below it lives here.
`gitops/staging` and `gitops/prod` are rendered from `gitops/demo` and
`gitops/remote-template` by `src/scripts/gitops-env-render.sh`.

## Layout

- `apps/` — the app-of-apps children; each file is an Argo CD `Application`.
  - `traefik.yaml` — ingress controller, with a Let's Encrypt certificate
    resolver using the Hetzner Cloud DNS-01 challenge (`provider: hetzner`).
    The websecure entrypoint carries no default resolver: the certificates are
    requested once by the bootstrap routers below, and every other host matches
    them in Traefik's certificate store. Its `/data` directory is the pinned
    `traefik-data` claim (hostPath under the environment's storage root).
- `manifests/<namespace>/<app-name>/` — one Kustomize overlay per application.
  The overlay builds from the local manifests under `src/apps/<app>/k8s` and
  carries only what the environment changes: the data path under
  `/var/lib/talos-cloud/storage`, the environment's hostnames, and
  SOPS-encrypted secrets.
  The `<env>-manifests` ApplicationSet that turns
  every such directory into an Application is created by the `argocd` OpenTofu
  root — OpenTofu owns it so it can follow the same revision as the root
  application (`TALOS_CLOUD_ENV_REVISION`).
  - `manifests/argocd/argocd/` — Argo CD itself, from the app module
    (`src/apps/argocd`): the OpenTofu root installs the module's `HelmChart` CR
    once as the bootstrap, and this overlay replaces its values with the
    environment's domain, OIDC issuer, theme and admin-only RBAC, so from then
    on Argo CD reconciles itself. The host is
    `argocd.<env-domain>`; the theme is the design system's, served through the
    `argocd-theme` ConfigMap and the theme proxy in front of the server.
  - `manifests/talos-cloud/postgresql/` — the shared database: hostPath data dir,
    the SOPS credential, and the script that creates one role and database per
    consumer from the `postgresql-consumers` secret — run by the Postgres
    entrypoint on first initialisation and again by a `PostSync` Job after
    every sync, so a consumer added later reaches an existing data directory.
  - `manifests/talos-cloud/keycloak/` — identity at `auth.demo.talos-cloud.eu`: issuer
    env and Ingress host patches, SOPS credentials, the realm ConfigMap
    (rendered from `src/apps/keycloak/config/realm.json` by
    `src/scripts/demo-keycloak-realm.sh`), the theme ConfigMap built from
    `src/apps/keycloak/theme` plus the generated `theme/tokens.css`, and two
    `PostSync` Jobs: the bootstrap Job that converges an existing realm (theme
    pointer, realm attributes, signup attribute policy, direct-grant OTP) via
    `src/apps/keycloak/scripts/bootstrap.sh`, and the argocd client
    provisioning. The portal's account-console redirect
    (`ingressroute-account.yaml`) is not part of this tree yet.
  - `manifests/talos-cloud/forgejo/` — the forge at `git.demo.talos-cloud.eu`: host and
    annotation patches, the mkcert CA mount dropped (the environment uses public
    TLS), the data path, SOPS-encrypted `app.ini` (rendered by
    `src/scripts/demo-forgejo-config.sh`) and credentials, the theme ConfigMap
    from `src/apps/forgejo/theme` plus the generated `theme/tokens.css` and the
    brand assets from `src/design-system/assets/brand`, a
    NetworkPolicy admitting the Traefik namespace on 3000 and its OIDC
    calls out, the `login-redirect.yaml` Traefik Middleware (the base template
    restated for the environment host and the `TalosCloud` source, so `/user/login`
    goes to Keycloak and an active realm session signs in without a prompt),
    and a `PostSync` Job that registers the Keycloak OAuth2 source
    (`forgejo admin auth add-oauth`, the GitOps counterpart of
    `register-oidc.sh`).
  - `manifests/talos-cloud/s3-gateway/` — the member storage front door at
    `s3.demo.talos-cloud.eu`: the gateway Deployment with its `TALOS_CLOUD_ENV`
    patch (the renderer switches it to each environment, selecting Garage for
    demo and Hetzner for staging/prod), the Ingress patch, the Traefik
    NetworkPolicy rule, the state path and the quota ConfigMap. The Hetzner
    credential secret and the gateway's HTTPS egress allowance are remote-only
    (`gitops/remote-template/manifests/talos-cloud/s3-gateway-hetzner/`); the
    demo tree never mounts that key.
  - `manifests/talos-cloud/garage/` — the demo's backend behind the gateway
    (Garage is gated to local and demo by `ENVIRONMENTS`, so the renderer omits
    this overlay from staging/prod). The garage.toml ConfigMap keeps the
    path-style region; its secrets stay template placeholders filled by the
    initContainer from the SOPS-encrypted `garage-credentials` secret; the two
    data paths, the seed NetworkPolicy rule, a `garage-bootstrap` headless
    Service with `publishNotReadyAddresses`, and a seed Job (a plain resource,
    not a hook: the StatefulSet is not Ready until the layout exists) that
    assigns the node to `dc1` with 1 GiB and applies the layout over the admin
    API — the GitOps counterpart of `seed.sh`.
  - `manifests/talos-cloud/sites/` — the portal on every user, organisation and
    platform host: the base Deployments with the environment's values (domain,
    issuer, admin, contacts), the data paths under `/var/lib/talos-cloud/storage`,
    the mkcert CA mounts dropped, the policies pointed at the Traefik
    namespace and the k3s CIDRs, and the SOPS secrets `sites-core-db`,
    `sites-import`, `sites-usage` and `sites-social`. `sites-mail` is not in Argo's tree because
    the seeder owns the dynamic sender credential; a `PostSync` Job rolls the
    portal when `sites-core-db` changes. The per-user `sites-users` Ingress and
    the sync, session and storage tokens are written by the seeder.
  - `manifests/talos-cloud/seeder/` — the in-cluster reconcile loop: the base
    CronJob with its SOPS-encrypted `seeder-env` and the mkcert CA mount
    dropped, plus the base RBAC. Every minute it converges each declared
    account into a forge account, a site, an ingress rule and a bucket.
  - `manifests/talos-cloud/nextcloud/` — the drive at `cloud.demo.talos-cloud.eu`:
    the HelmChart's values block rewritten for the environment domain with the
    absent Valkey environment dropped (a Kustomize patch cannot edit inside the
    scalar, so the overlay carries the block), SOPS-encrypted credentials, the
    data path, the Ingress host and annotations, the policies pointed at the
    Traefik namespace and k3s CIDRs, and a plain bootstrap Job on the
    seeder image that runs `bootstrap.sh` and `seed.sh` in-cluster with its own
    ServiceAccount — the GitOps counterpart of the local bootstrap and seed
    steps, skipping the servers the environment does not run.
  - `manifests/talos-cloud/inbuxa/` and
    `manifests/kube-system/inbuxa-mail-proxy/` — remote-only (rendered from
    `gitops/remote-template/`, not part of the demo): the mail server for
    staging and prod, with its hostNetwork PROXY protocol edge proxy,
    PostgreSQL data store, Hetzner S3 bucket, DNS/ACME configuration and seeded
    accounts. See `NOTES.md` in the rendered tree and
    `src/apps/inbuxa/README.md`.
  - `manifests/talos-cloud/traefik/` — the certificates every environment host
    shares and the volume their ACME state lives on: a wildcard router asking
    Let's Encrypt for `*.demo.talos-cloud.eu` over DNS-01 and an apex router for
    `demo.talos-cloud.eu` over TLS-ALPN-01. One SAN certificate for both fails on
    Hetzner DNS because the two identifiers answer the same `_acme-challenge`
    TXT name and the values collide. Both sit behind a selector-less
    placeholder Service, and the hostPath PV/PVC behind Traefik's `/data`
    (`/var/lib/talos-cloud/storage/traefik`, owned by uid 65532 by cloud-init)
    keeps ACME state across runs. Every host the environment routes matches one
    of the two certificates.

## How the pipeline fits together

1. `make up-demo` runs OpenTofu: the `infra` root provisions the Hetzner server,
   firewall, primary IP, Cloud DNS records and a k3s cluster whose cloud-init
   disables the bundled Traefik and creates `/var/lib/talos-cloud/storage`.
2. When a saved ACME state sits beside the kubeconfig (written by a
   previous `make purge-demo`), `up-demo` copies it over SSH to
   `/var/lib/talos-cloud/storage/traefik/acme.json` before Argo CD starts
   Traefik, so the certificates are reused instead of re-issued.
3. `make up-demo` then runs `src/scripts/env-images.sh` (make target
   `images-<env>`): it builds the Sites,
   seeder and Nextcloud images locally and streams each one over SSH into the
   server's containerd (`k3s ctr images import`) — the box has no registry, and
   the pods' `:local` tags are pulled from the node.
4. The `argocd` root applies the shared workload namespace baseline
   (`src/platform/k8s/namespace.yaml`), installs Argo CD, the Traefik namespace
   and the Hetzner DNS token secret, the repository read secret, the
   `talos-cloud-<env>-root` Application and the `<env>-manifests`
   ApplicationSet; `up-demo` then applies the argocd egress fence
   (`apply-bootstrap-fence.sh` with the node address and Traefik namespace)
   and writes the `sops-age` secret from the operator's
   `TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE`.
5. Argo CD syncs `apps/` (Traefik) and the generated Applications, which
   includes its own overlay (`manifests/argocd/argocd/`) and the
   `ApplicationSet` creates one Application per overlay directory. The
   bootstrap routers request the wildcard for `*.demo.talos-cloud.eu` through DNS-01
   (Hetzner token from the `traefik-hetzner-dns` secret) and the apex
   `demo.talos-cloud.eu` through TLS-ALPN-01; the other hosts match them.
6. `make purge-demo` copies the ACME state back over SSH, then destroys the
   `argocd` root and the `infra` root, deleting the server and the DNS records.

## Secrets

App secrets are SOPS-encrypted Kubernetes Secrets committed as
`*.sops.yaml` in the overlay (`src/scripts/demo-sops.sh` writes one). The
`.sops.yaml` at the repo root encrypts only `data`/`stringData`, so the
manifest structure stays readable. Argo CD's repo-server runs KSOPS with the
age private key from the `sops-age` Secret, which `make up-demo` writes from
`TALOS_CLOUD_DEMO_SOPS_AGE_KEY_FILE` on the operator host — the key is never in
git and never in OpenTofu state.

The committed secrets are encrypted to the environment's age recipient in
`.sops.yaml`. An operator holding that private key file can use them as they
are; anyone starting from their own key pair regenerates them with
`src/scripts/demo-sops.sh` after putting their public key into `.sops.yaml`.
The service credentials (the databases, Garage, the sites tokens) may then
take fresh random values. An OIDC client secret lives in two places — its
`<app>-oidc-client` Secret and the realm ConfigMap — so set it in `.env` and
re-run `src/scripts/demo-keycloak-realm.sh gitops/<env>/manifests/talos-cloud/keycloak`
(and update `seeder-env` for `OAUTH2_PROXY_CLIENT_SECRET`).

<!-- demo-only -->

In the demo, the seeded user logins must not take fresh values: the demo gives
every declared account its username as password — the realm users, the
Keycloak console `admin` (`keycloak-bootstrap-credentials.password` and
`seeder-env.KEYCLOAK_ADMIN_PASSWORD` must both be `admin`) and the Nextcloud
`admin` (`nextcloud-credentials`). The demo box is ephemeral and its data
synthetic, so a guessable platform-admin password is accepted there.
<!-- /demo-only -->

The provisioning `HCLOUD_TOKEN` is never given to the cluster.

The Let's Encrypt account email is the literal `admin@talos-cloud.eu` in
`apps/traefik.yaml`.

## Adding the Talos Cloud apps

Each app gets a directory `manifests/<namespace>/<app-name>/` with a
`kustomization.yaml` that lists the files of `src/apps/<name>/k8s` as
resources, patches the environment differences, and generates its SOPS-encrypted
secrets through a `ksops` generator. The overlay's base lives outside its
directory, so Argo CD builds with `--load-restrictor LoadRestrictionsNone`.
Secrets are written with `src/scripts/demo-sops.sh <overlay> <secret-name>`,
which reads `KEY=VALUE` lines from stdin so the plaintext never appears in the
argument list. The Keycloak realm is the one rendered artifact:
`src/scripts/demo-keycloak-realm.sh <overlay>` runs the existing
`render-realm.sh` with the environment's values, rewrites the template's
`talos-cloud.local` hosts to `TALOS_CLOUD_PUBLIC_DOMAIN`, and encrypts the ConfigMap;
`src/scripts/demo-forgejo-config.sh` does the same for Forgejo's `app.ini`
through `render-config.sh`; re-run it with `TALOS_CLOUD_ENV=<env>` against the
environment's overlay after changing `app.ini.template`, so the SOPS ConfigMap
and the config hash follow the template rendered for that environment. The
renderer carries each environment's config hash forward, so a re-render keeps
it.
`theme/tokens.css` is generated by `node src/design-system/build.mjs` and
committed so the kustomization needs no build step. Every environment is
GitOps-managed: local reconciles `gitops/local`, and `gitops/demo` renders into
staging and prod.

In-cluster calls to the public `*.demo.talos-cloud.eu` hostnames resolve to the
node's address, where k3s's serviceLB pod (`kube-system`, labelled
`svccontroller.k3s.cattle.io/svcname: traefik`) takes the packet first and
forwards it to Traefik. An egress policy that admits the environment's Traefik route
must admit that serviceLB pod on 443 alongside the Traefik pod, or the call
is rejected with no clue beyond a connection failure.

The Keycloak realm is imported once, when the realm does not exist yet
(`--import-realm`): a fresh cluster imports the rendered template with the
environment's values, while an existing realm keeps what it has — its policies
and passwords included. Every overlay runs `src/apps/keycloak/scripts/bootstrap.sh`
as a PostSync Job after the realm import: it sets the theme pointer and realm
attributes, the signup attribute policy, disables the direct-grant OTP step for
`sites-sessions` and the direct grant on every other client, and rolls the
Deployment when the theme ConfigMap content changes, so an existing realm
converges after a realm template change. Declared users, client definitions and
passwords are still the import's, the argocd provisioning Job's and the
seeder's: a realm change to those reaches a running environment only when the
box is re-provisioned (`make purge-demo` then `make up-demo`), or through the
Keycloak admin API.
