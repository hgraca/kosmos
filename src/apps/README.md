# App Modules

Each application is self-contained in `src/apps/<app>/`, applied by the loop in
`make apply` — not by a controller, an operator or a GitOps setup.

## Layout

An app folder holds a `README.md` and a `k8s/` directory — `make apply` refuses
an app without one — plus any of:

- `k8s/` — the manifests. Files named `helmchart*.yaml` are applied as-is as k3s
  `HelmChart` custom resources; every other `*.yaml`/`*.yml` is piped through
  `envsubst` and applied with `kubectl`.
- `scripts/` — the lifecycle hooks `make apply` looks for: `set-secrets.sh`,
  `set-config.sh` (or `set-configs.sh`, `set-php-config.sh`), `bootstrap.sh`,
  `seed.sh`, `build-image.sh`. An executable hook runs; a missing one is skipped.
- `config/` — templates a hook renders into a ConfigMap. They are never applied
  as-is.
- `theme/` — server-rendered theme files, for the apps that have a look to share.
- `certs/`, `bootstrap/`, `artifacts/` — as the app needs them.

Two optional marker files decide where an app is applied:

- `ENVIRONMENTS` — the environments it belongs to (`local staging`). `make apply`
  skips it anywhere else, which is how a development-only app never ships.
- `DISABLED` — parks the app out of every apply.

Neither can be bypassed: `make apply APP=<app>` refuses an app the environment
does not declare, so the files are the only way to change where it runs. The
single-step targets (`make set-secrets APP=<app>`, `set-configs`, `seed`) are
tools, not deployments, and still act on the app they are given.

`tofu/` and `migration/` are empty placeholders from the compose era; no target
reads them, so a new app does not need them.

## Applying one

```sh
make apply                 # every app, in directory order
make apply APP=<app>       # one app: secrets → configs → HelmCharts → manifests
                           # → bootstrap.sh → seed.sh
make test                  # integration + e2e
make integration FILE=<path>
```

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
stop, not to fall back to the tag. After changing one, `make apply APP=<app>` and
watch the pod become ready — a wrong digest is an `ImagePullBackOff`, visible at
once.
