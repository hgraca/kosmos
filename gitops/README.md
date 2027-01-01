# GitOps trees

One directory per environment, reconciled by the Argo CD instance that the
environment's bootstrap installs (`src/platform/tofu/env/argocd` on a remote
server; `src/scripts/local-bootstrap.sh` locally):

- `gitops/local/` — the developer cluster's committed tree; its secrets are
  encrypted to the local age key (see `gitops/local/README.md`).
- `gitops/demo/` — the template every remote environment is rendered from, and
  the demo's live tree (a SOPS-encrypted secrets set included).
- `gitops/remote-template/` — overlays only staging and prod run (the Inbuxa
  mail server and the Inbuxa Admin console with its admin gate; the Hetzner
  Object Storage gateway will live here too). The
  demo never gets these, and `gitops-env-render.sh` renders them alongside the
  demo template into staging and prod. Their `NOTES.md` names the secrets and
  keys each needs.
- `gitops/staging/`, `gitops/prod/` — rendered from both templates by
  `src/scripts/gitops-env-render.sh <env>`, with the environment's domain in
  place of `demo.talos-cloud.eu`. The SOPS-encrypted secrets are **not**
  rendered: each environment's secrets encrypt to the recipient on its
  `^gitops/<env>/` rule in `.sops.yaml` and are created by its operator
  (`SECRETS.md` in each tree lists them).

Edit `gitops/demo/` (the common template) or `gitops/remote-template/` (the
remote-only overlays) and re-render; never edit the rendered trees by hand:

    src/scripts/gitops-env-render.sh staging
    src/scripts/gitops-env-render.sh prod

Two per-environment values are carried forward instead of rendered from the
templates: the Inbuxa Admin console's `INBUXA_ADMIN_AUTH_MODE` and Forgejo's
`config-hash.yaml` (derived from the environment's own encrypted `app.ini`).
Each rendered tree is the source of truth for its own value, and `--check`
accepts it.

`gitops-environments-test.sh` runs the renderer with `--check` so a tree that
drifted from the templates fails the suite.

The operator-created `*.sops.yaml` files in a rendered tree must be **committed
and pushed** to the revision Argo CD tracks: the cluster renders from the remote
repository, so a secret that only exists locally leaves its Application failing
to render. The renderer keeps them (and `--check` ignores them), so they survive
a re-render.

See `gitops/demo/README.md` for what the common overlays deploy and how the
Argo CD ApplicationSet turns each `manifests/<namespace>/<app>/` into an
Application. Staging and prod also render the Inbuxa mail server from
`gitops/remote-template/`; Garage still renders in cluster there while the
Hetzner Object Storage gateway is follow-up work.
