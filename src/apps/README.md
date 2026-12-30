# App Modules

Each application is self-contained in `src/apps/<app>/`: its base manifests,
its configuration templates and its theme. Every environment reconciles the app
through its GitOps tree (`gitops/<env>/manifests/<namespace>/<app>/`) with Argo
CD — the local cluster included, after a bootstrap that installs Argo CD and
hands it `gitops/local`.

## Layout

An app folder holds a `README.md` and a `k8s/` directory — an app without one is
not an app — plus any of:

- `k8s/` — the base manifests. Files named `helmchart*.yaml` are applied as-is
  as k3s `HelmChart` custom resources (no envsubst placeholders); every other
  `*.yaml`/`*.yml` is an envsubst template whose placeholders each environment's
  overlay resolves with a Kustomize patch.
- `scripts/` — the app's tooling: `build-image.sh` builds and imports the local
  image; the other hooks (`set-secrets.sh`, `set-config.sh`, `bootstrap.sh`,
  `seed.sh`) remain callable by hand (`make set-secrets APP=<app>`,
  `make set-configs APP=<app>`) while the GitOps overlays carry the same steps
  as in-cluster Jobs and SOPS-encrypted secrets. `src/scripts/local-secrets.sh`
  renders the local tree's secrets, and `demo-keycloak-realm.sh` /
  `demo-forgejo-config.sh` the rendered ConfigMaps.
- `config/` — templates a hook renders into a ConfigMap. They are never applied
  as-is.
- `theme/` — server-rendered theme files, for the apps that have a look to share.
- `certs/`, `bootstrap/`, `artifacts/` — as the app needs them.

Two optional marker files decide where an app is applied:

- `ENVIRONMENTS` — the environments it belongs to (`local staging`). Only those
  environments' GitOps trees carry an overlay for it (`app_applies` is the rule
  the renderer and the local overlay tree follow), so a development-only app
  never ships elsewhere.
- `DISABLED` — parks the app out of every tree.

The single-step targets (`make set-secrets APP=<app>`, `set-configs`,
`make seed`) are tools, not deployments, and still act on the app they are
given. To change an app's deployment, change its overlay under `gitops/<env>`.

`tofu/` and `migration/` are empty placeholders from the compose era; no target
reads them, so a new app does not need them.

## Applying one

```sh
make bootstrap             # install Argo CD and hand the local cluster to GitOps
make apply                 # alias for the bootstrap (no per-app loop remains)
make test                  # integration + e2e
make integration FILE=<path>
```

App changes live in `gitops/<env>/manifests/...` — the overlay builds from
`src/apps/<app>/k8s` and carries the environment's values, secrets and Jobs —
and Argo CD syncs them.

The tests mirror this folder under `tests/Integration/src/apps/<app>/`.

## Image references are pinned by digest

Every third-party image a **running** workload uses names both a tag and a digest:
`image: postgres:17.12@sha256:97fb5337…`. A tag can be repointed upstream without
a commit here; a digest cannot, so a repointed `17.12` no longer silently changes
what runs.

One exception, and it is parked: `src/apps/openbao/k8s/helmchart.yaml` still names
the undigested `v2.5.1` tag, because that tag does not resolve in the registry —
which is one of the reasons the app carries a `DISABLED` marker. The exception is
stated beside the tag and asserted by
`tests/Integration/platform/pod-security-test.sh`, so it cannot become silent.

The images built on this machine keep their tag alone: `talos-cloud-sites:local` and
`talos-cloud-seeder:local` (pulled with `imagePullPolicy: Never`) and
`talos-cloud-smtp4dev:<version>` and `talos-cloud-inbuxa-admin:<version>`
(pulled with `IfNotPresent`, like the Nextcloud chart's own image). A digest
would have to be recomputed on every rebuild and would name nothing a registry
can resolve.
`tests/Integration/platform/pod-security-test.sh` excludes those by name and
asserts a digest on everything else, including the Traefik chart's `image.tag`,
which the chart renders as `<repository>:<tag>`.

**Refreshing a digest** — when a tag is deliberately moved:

```bash
docker buildx imagetools inspect <ref> --format '{{.Manifest.Digest}}'
# without buildx:
docker pull <ref> && docker inspect --format '{{index .RepoDigests 0}}' <ref>
```

That returns the multi-arch index digest, which is the one to pin: containerd
resolves the platform from it. A digest that cannot be resolved is a reason to
stop, not to fall back to the tag. After changing one, update the image in the
app's base manifest or GitOps overlay and let Argo CD sync it; watch the pod
become ready — a wrong digest is an `ImagePullBackOff`, visible at once.
