# GitOps trees

One directory per environment, reconciled by the Argo CD instance that
`src/platform/tofu/env/argocd` bootstraps on the environment's server:

- `gitops/demo/` — the template every remote environment is rendered from, and
  the demo's live tree (a SOPS-encrypted secrets set included).
- `gitops/staging/`, `gitops/prod/` — rendered from `gitops/demo` by
  `src/scripts/gitops-env-render.sh <env>`, with the environment's domain in
  place of `demo.talos-cloud.eu`. The SOPS-encrypted secrets are **not**
  rendered: each environment's secrets are encrypted to its own age key and
  created by its operator (`SECRETS.md` in each tree lists them).

Edit `gitops/demo/` (the template) and re-render; never edit the rendered trees
by hand:

    src/scripts/gitops-env-render.sh staging
    src/scripts/gitops-env-render.sh prod

`gitops-environments-test.sh` runs the renderer with `--check` so a tree that
drifted from the template fails the suite.

The operator-created `*.sops.yaml` files in a rendered tree must be **committed
and pushed** to the revision Argo CD tracks: the cluster renders from the remote
repository, so a secret that only exists locally leaves its Application failing
to render. The renderer keeps them (and `--check` ignores them), so they survive
a re-render.

See `gitops/demo/README.md` for what the overlays deploy and how the Argo CD
ApplicationSet turns each `manifests/<namespace>/<app>/` into an Application.
The staging and prod trees currently render the same demo overlays (Garage in
cluster); the Hetzner Object Storage gateway and Inbuxa overlays are follow-up
work.
