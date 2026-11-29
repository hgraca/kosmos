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
- `DISABLED` — parks the app out of the default apply. `make apply APP=<app>`
  still applies it.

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
