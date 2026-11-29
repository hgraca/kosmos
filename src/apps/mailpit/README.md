# Mailpit

Catch-all SMTP server and web UI for development mail. **It runs only on a
developer's own cluster** — `ENVIRONMENTS` lists `local` alone, and `make apply`
skips any app whose file does not name the current `KOSMOS_ENV`. The inbox has no
authentication, which is exactly why it may not reach a shared instance: staging
is the first environment where a credential is real.

Image: `axllent/mailpit:v1.33.1` (MIT)

## What it is for

Every outgoing message the platform would send — Nextcloud share notices, Forgejo
notifications, password resets — lands here instead of a real inbox. Nothing is
delivered to the outside world.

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
