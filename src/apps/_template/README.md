# App Module Template

Copy this folder to `src/apps/<app>/` when starting an app, and replace
`README.md` with what it actually deploys and which variables it needs.

What to keep:

- `k8s/` — required: `make apply` refuses an app without it. `helmchart*.yaml`
  names are applied as-is as `HelmChart` custom resources; everything else goes
  through `envsubst`.
- `scripts/` — the hooks `make apply` looks for: `set-secrets.sh`,
  `set-config.sh`, `bootstrap.sh`, `seed.sh`. Each is optional.
- `config/` — templates a hook renders into a ConfigMap, when the app has any.

The empty `tofu/` and `migration/` folders are compose-era placeholders that no
target reads; leave them out of a new app unless something starts using them.

Add an `ENVIRONMENTS` file to confine the app to some environments, or a
`DISABLED` marker to park it out of the default apply — see
[`../README.md`](../README.md).
