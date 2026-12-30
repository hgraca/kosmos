# Local GitOps

Argo CD reconciles the local k3d cluster from this directory. The bootstrap
(`make bootstrap`, which `make apply` and a fresh `make up` run) installs Argo CD
once from `src/apps/argocd/k8s/helmchart.yaml`, writes the repository secret and
the SOPS age key, and creates the `talos-cloud-local-root` Application and the
`local-manifests` ApplicationSet. From then on Argo CD is the only deployer of
the apps in this tree.

## Layout

- `apps/` — the app-of-apps children; `traefik.yaml` reconciles the Traefik Helm
  chart (chart 42.4.0, the same pinned image and plugins as before).
- `manifests/<namespace>/<app>/` — one Kustomize overlay per application. The
  overlay builds from the local manifests under `src/apps/<app>/k8s` and
  carries only what local needs: the resolved values of the envsubst
  placeholders (the `talos-cloud.local` domain, the fixed
  `/var/lib/talos-cloud/storage` data paths, the cluster CIDRs), the
  SOPS-encrypted secrets, the generated ConfigMaps, and the in-cluster Jobs and
  CronJobs that replace the old per-app bootstrap and seed hooks (the consumer
  database reconciliation, the Forgejo OIDC registration, the Nextcloud
  bootstrap and seed, the Garage layout seed, the argocd client provisioning,
  the seeder, the CoreDNS hosts refresh in
  `manifests/kube-system/coredns/`, the sites secrets roll Job and the
  maps-routing graph roll CronJob). The Talk overlay carries its own pod-template
  hashes so a changed Secret rolls the backend and TURN pods.

Unlike the demo tree, local has no `apps/argocd.yaml`: Argo CD is an app module
like every other app, so it lives in `manifests/argocd/argocd/`.

## Secrets

Every secret is a SOPS file under `manifests/`, encrypted to the local age key
named by `TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE` in `.env` (its public recipient
sits under the `^gitops/local/` creation rule in `.sops.yaml`; the private key
never enters git). Render or refresh them with:

    src/scripts/local-secrets.sh

The script needs `sops`, `yq`, `jq`, `node` and `openssl` on PATH, plus the age
private key named by `TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE`. It reads `.env` for
the declared credentials and keeps any generated value (the Talk/Whiteboard/Euro-Office JWTs, the sites hash keys, the stub
social secret) by decrypting the existing file first, so re-running does not
rotate a live credential. A new operator adopts the tree with their own key:
put the key's public recipient under the `^gitops/local/` rule in `.sops.yaml`,
point `TALOS_CLOUD_LOCAL_SOPS_AGE_KEY_FILE` at the private key, then re-run
`src/scripts/local-secrets.sh`, `TALOS_CLOUD_ENV=local
src/scripts/demo-keycloak-realm.sh gitops/local/manifests/talos-cloud/keycloak`
and `TALOS_CLOUD_ENV=local src/scripts/demo-forgejo-config.sh
gitops/local/manifests/talos-cloud/forgejo` (the two rendered ConfigMaps) and
`src/apps/argocd/scripts/render-theme.sh`. The bootstrap verifies the key
decrypts the committed tree before using it. `src/scripts/demo-keycloak-realm.sh` and
`src/scripts/demo-forgejo-config.sh` render the realm and app.ini ConfigMaps for
`TALOS_CLOUD_ENV=local` too.

The Argo CD theme token sheet (`manifests/argocd/argocd/theme/tokens.css`) is
generated from `src/design-system`; regenerate it with
`src/apps/argocd/scripts/render-theme.sh`.

## Bootstrap inputs

The bootstrap creates what cannot live in git: the mkcert certificates secret
and CA ConfigMap, the namespace baseline, the `argocd` namespace, the `sops-age`
secret from the operator's key, and Argo CD's repository secret from
`ARGOCD_REPO_TOKEN`. `make up` builds and imports the local images before the
bootstrap so the synced pods never hit `ImagePullBackOff`. The routing graphs
(`src/apps/maps-routing/scripts/build-data.sh`) are built on the host in the
same step.

The tracked revision is `main` by default; override it with
`TALOS_CLOUD_LOCAL_REVISION=<branch>` (useful for a branch preview).
