# Mailpit

Catch-all SMTP server and web UI for development mail. **It runs only on a
developer's own cluster** — `ENVIRONMENTS` lists `local` alone, and `make apply`
skips any app whose file does not name the current `KOSMOS_ENV`. The inbox has no
authentication, which is exactly why it may not reach a shared instance: staging
is the first environment where a credential is real.

Image: `axllent/mailpit:v1.33.1` (MIT)

## What it is for

Every outgoing message the platform would send — Forgejo notifications,
Keycloak password resets — lands here instead of a real inbox. Nothing is
delivered to the outside world.

## Who sends to it

| App      | Transport                                   | Rendered in                   |
| -------- | ------------------------------------------- | ----------------------------- |
| Keycloak | realm `smtpServer` → `mailpit:1025`, no TLS | `scripts/realm-attributes.sh` |
| Forgejo  | `[mailer]` → `mailpit:1025`, no TLS or auth | `config/mailer.ini`           |

Both render the transport only where the loop deploys this app — its
`ENVIRONMENTS`/`DISABLED` rule, not the explicit `APP=` override, so an inbox
forced onto a shared instance runs but receives nothing. Outside `local` there
is no transport at all, so nothing can leave the machine. The relay and
forward options stay off for the same reason — they would turn the dev inbox
into a path that really delivers. `tests/Integration/platform/mail-routing-test.sh`
holds the contract: every configured mail host is `mailpit`, and every app that
configures a transport is admitted by this app's policy.

## Branding

The dev inbox keeps its own look. The pinned image is one Go binary with the UI,
its stylesheet and its icon embedded, and `--help` offers a single branding
flag: `--label`, the instance name the UI displays (`MP_LABEL`, here **Kosmos dev
mail**). There is no theme, stylesheet, logo or asset path to override, and the
compiled stylesheet exposes no server-side variable layer.

Two routes could get around that, and both are rejected: a custom image built
from upstream source — a fork of a developer-only tool, rebuilt at every upgrade
— and a rewriting proxy in front of the UI — an extra component in front of a
local-only inbox, reading upstream's HTML structure, which upstream never
promised to keep. The label is the ceiling, and it is in use.

## Endpoints

| Port   | Purpose                                  |
| ------ | ---------------------------------------- |
| `1025` | SMTP, in-cluster only (`mailpit:1025`)   |
| `8025` | web UI at `https://mailpit.kosmos.local` |

Apps that send mail point at `mailpit:1025` with no TLS and no authentication. The
network policy admits SMTP from any pod in the namespace and the UI only through
Traefik.

## Environment gating

```sh
KOSMOS_ENV=prod make apply      # mailpit is skipped
KOSMOS_ENV=local  make apply    # mailpit is applied
```

The same mechanism covers any future app that must not reach production: add an
`ENVIRONMENTS` file listing the environments it belongs to.

## Storage

In memory (500 messages). Restarting the pod clears the inbox, which is the
intended behaviour for a test mailbox.
