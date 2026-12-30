# smtp4dev

Catch-all SMTP server, IMAP server and web UI for development mail. **It runs
only on a developer's own cluster** — `ENVIRONMENTS` lists `local` alone, so
only `gitops/local` carries its overlay and the renderer omits it from the
remote environments.
The inbox has no authentication, which is exactly why it may not reach a shared
instance: staging is the first environment where a credential is real.

Image: `rnwood/smtp4dev:3.16.1` (MIT), rebuilt as
`docker.io/library/talos-cloud-smtp4dev:3.16.1` by `scripts/build-image.sh` to carry
the platform's theme.

## What it is for

Every outgoing message the platform would send — Forgejo notifications, Keycloak
password resets, Nextcloud share notices — lands here instead of a real inbox.
Nothing is delivered to the outside world. The IMAP server on port `1143` also
lets the Nextcloud Mail app in the drive read that inbox, which Mailpit could
not offer.

## Who sends to it

| App       | Transport                                     | Rendered in                                          |
| --------- | --------------------------------------------- | ---------------------------------------------------- |
| Keycloak  | realm `smtpServer` → `smtp4dev:1025`, no TLS  | `scripts/realm-attributes.sh`                        |
| Forgejo   | `[mailer]` → `smtp4dev:1025`, no TLS or auth  | `config/mailer.ini`                                  |
| Nextcloud | `smtp-host` → `smtp4dev:1025`, no TLS         | chart `mail.smtp` + the Secret                       |
| Sites     | `MAIL_HOST` → `smtp4dev:1025`, no TLS         | `sites-mail` Secret + `sites.yaml`                   |
| Mail app  | IMAP `smtp4dev:1143` and SMTP `smtp4dev:1025` | provisioned account from `nextcloud/scripts/seed.sh` |

The senders render the transport only where this app is deployed — its
`ENVIRONMENTS` half, which the GitOps overlay renderer and the shared
`app_applies` helper both read (the helper also honours `DISABLED`).
In `local` every host is `smtp4dev`; staging and prod submit through Inbuxa's
mail host instead, and the demo has no transport. The relay options stay off
for the same reason — they would turn the dev inbox into a path that really
delivers. `tests/Integration/platform/mail-routing-test.sh` holds the
contract: every configured mail host is `smtp4dev` (local) or Inbuxa's mail
host (staging/prod), and every app that configures a transport is admitted by
the matching mail server's policy.

## Branding

The UI is the platform's own. smtp4dev exposes no theme hook, but its UI is
static files in the image, so a derived image adds three files to it and links
them from `index.html` (a compiled Go binary such as Mailpit's offered nowhere
to put them):

| File                     | What it is                                                                        |
| ------------------------ | --------------------------------------------------------------------------------- |
| `talos-cloud-tokens.css` | generated from `src/design-system` — every variant, both modes                    |
| `talos-cloud-theme.css`  | Element Plus's `--el-…` variables repointed at the tokens                         |
| `talos-cloud-theme.js`   | the shared reader from `src/design-system/js/` → `data-talos-cloud` / `data-mode` |

smtp4dev's own light/dark switch is not consulted: one product means one place
where the look is chosen. `scripts/build-image.sh` regenerates the token sheet,
builds the image, imports it into k3d and restarts the deployment when one
exists, so a rebuild under the same tag reaches the pod.

## Endpoints

| Port   | Purpose                                            |
| ------ | -------------------------------------------------- |
| `1025` | SMTP, in-cluster only (`smtp4dev:1025`)            |
| `1143` | IMAP, admitted to Nextcloud only (`smtp4dev:1143`) |
| `8080` | web UI at `https://smtp4dev.talos-cloud.local`     |

Apps that send mail point at `smtp4dev:1025` with no TLS and no authentication.
The network policy admits SMTP from any pod in the namespace, IMAP only from the
nextcloud pods, and the UI only through Traefik. POP3 is disabled — nothing on
the platform consumes it.

## Environment gating

```sh
gitops/demo, gitops/staging, gitops/prod   # smtp4dev is absent (not rendered)
gitops/local                               # smtp4dev overlay is present
```

The same mechanism covers any future app that must not reach production: add an
`ENVIRONMENTS` file listing the environments it belongs to.

## Storage

In memory (500 messages per mailbox). Restarting the pod clears the inbox, which
is the intended behaviour for a test mailbox; `ServerOptions__Database` is empty
so no SQLite file is written and the container runs with a read-only root.
