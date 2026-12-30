# App Module Template

Copy this folder to `src/apps/<app>/` when starting an app, and replace
`README.md` with what it actually deploys and which variables it needs.

What to keep:

- `k8s/` — required. `helmchart*.yaml` names are applied as-is as `HelmChart`
  custom resources (no envsubst placeholders); everything else is an envsubst
  template whose placeholders each GitOps overlay resolves with a Kustomize
  patch.
- `scripts/` — the app's tooling: `build-image.sh` for a locally built image,
  and the hooks (`set-secrets.sh`, `set-config.sh`, `bootstrap.sh`, `seed.sh`)
  the GitOps overlay reproduces as SOPS secrets and in-cluster Jobs. Each is
  optional; `src/scripts/local-secrets.sh` renders the local tree's secrets.
- `config/` — templates a hook renders into a ConfigMap, when the app has any.

The empty `tofu/` and `migration/` folders are compose-era placeholders that no
target reads; leave them out of a new app unless something starts using them.

Add an `ENVIRONMENTS` file to confine the app to some environments, or a
`DISABLED` marker to park it out of every GitOps tree — see
[`../README.md`](../README.md).
