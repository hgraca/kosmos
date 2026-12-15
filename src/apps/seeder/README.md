# Seeder

Runs the platform seed inside the cluster, once a minute, so an account that
appears in the realm becomes everything it owns: a forge account, `<login>-org`,
`<login>/site` seeded from the template, the `sites-users` ingress rule, the
`sites-sync` entry, the Garage bucket, and the pre-provisioned Nextcloud account
with its drive mounted on that bucket.

It exists because a sign-up happens with nobody at a workstation, and
`make seed` is the only thing that knows how to provision an account. Rather than
write a second provisioner, the same idempotent script runs here.

## Sign-up

A sign-up on the portal is a file it writes onto the volume this CronJob also
mounts (`/data/signup/requests/<address>.json`). Before the seed reconciles the
realm, it processes them: the password is opened with the `signup-key` both pods
carry, the account is created in `kosmos-users`, and the request is marked
`created` or `failed` — which is what the waiting page reports. The realm has
then changed, so the same run provisions everything the account owns.

The portal cannot do this itself: it holds no credential that can administer the
realm, deliberately, because it is the pod that builds and serves tenant code.

## How it runs

| Piece       | File                     | What it does                                                                                    |
| ----------- | ------------------------ | ----------------------------------------------------------------------------------------------- |
| CronJob     | `k8s/cronjob.yaml`       | `*/1 * * * *`, `concurrencyPolicy: Forbid`, stops a run after 10 minutes                        |
| RBAC        | `k8s/rbac.yaml`          | namespace-scoped: pods + `pods/exec`, secrets, configmaps, deployments, statefulsets, ingresses |
| Credentials | `scripts/set-secrets.sh` | the values `make seed` reads from `.env`, as Secret `seeder-env`                                |
| Image       | `Dockerfile`             | the seed, the site template and the platform project, on Alpine with `kubectl`                  |

The seed is safe to re-run: it changes nothing when the realm and the cluster
already agree, and it restarts `sites` only when the accounts it serves have
changed. `make seed` on the workstation and this CronJob are the same script and
may run at the same time — `concurrencyPolicy` only serialises the CronJob.

## Why the cluster is trusted with this

The seed reaches Forgejo, Keycloak, Garage and Nextcloud by `kubectl exec` into their pods,
and writes the `sites-sync` Secret, the `sites-users` Ingress and the `sites`
deployment. That is a namespace-wide privilege. It is deliberately _not_ given to
the `sites` pod, which builds and serves untrusted user sites: the front door and
the provisioner are separate concerns, and only the provisioner holds credentials.

### The secret grant is namespace-wide, on purpose

`k8s/rbac.yaml` grants get/list/create/update/patch on **every** Secret in
`kosmos`, with no `resourceNames`. That is wider than the seed needs for any one
run, and it is recorded here rather than narrowed (2026-11-29):

- `list` cannot be scoped. A rule with `resourceNames` lists nothing it does not
  name, so narrowing any part of this would have to drop `list` — and the seed
  reads the Secret it is about to update before deciding whether to restart a pod,
  which is a read by name, not a list.
- The set is not stable. The seed writes `keycloak-db-credentials`,
  `keycloak-bootstrap-credentials`, `oauth2-proxy-secrets`, `decap-oauth`,
  `sites-sessions`, `sites-sync`, `sites-users`, `postgresql-credentials` and the
  Traefik basic-auth Secret, and reads several more. A `resourceNames` allowlist
  would fail **closed** the next time an app adds one — and it would fail inside a
  CronJob whose output nobody is watching, which is how a seed stops silently.
- The failure a `resourceNames` list prevents is already prevented elsewhere: the
  seed runs as its own ServiceAccount, its Role is namespaced to `kosmos`, and the
  pods it execs into are the ones it provisions.

An honest narrowing would be a separate ServiceAccount per app with a Role bound
to that app's Secrets — worth doing when there is more than one provisioner. Until
then this is the documented boundary, and `k8s/rbac.yaml` carries the same note
beside the rule.

## Not in scope

Email verification and captcha: every account is created with `emailVerified:
true`, and no captcha stands in front of the form. The sign-up route itself _is_
throttled — the portal answers `429` after five requests a minute from one client
(`SIGNUP_LIMIT`, `src/apps/sites/ratelimit.js`), which bounds both the disk and the
realm. Keycloak does have a transport in development — the realm points at
smtp4dev, which is what makes the password-reset link work there — but smtp4dev runs
only on a developer's own machine, so no shared environment can send anything yet.
Before any deployment that is not a development cluster, verification and a captcha
are still owed.

## Troubleshooting

```sh
# The latest runs, and why one stopped
devbot kube run . -- -n kosmos get jobs -l app.kubernetes.io/name=seeder
devbot kube run . -- -n kosmos logs -l app.kubernetes.io/name=seeder --tail=100
```

A failed run leaves its pod behind for two runs: `kubectl logs` names the step
the seed stopped at.
