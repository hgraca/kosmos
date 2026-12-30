# Whiteboard

The real-time collaboration server behind the Nextcloud Whiteboard app. The app
is pinned in the Nextcloud image; this module runs the Node.js websocket server
its browsers connect to.

    https://whiteboard.talos-cloud.local

## Why it exists

Whiteboard is a client-first app: the board lives in Nextcloud Files, but the
browsers must reach a websocket server for every change, even with one editor.
The server decides which browser saves each board back to Nextcloud and relays
collaboration messages between the participants. Without it, changes stay in
the browser and are never saved.

## How it is deployed

Raw manifests, because the vendor publishes an image and no chart:

| File                      | What it carries                                                  |
| ------------------------- | ---------------------------------------------------------------- |
| `k8s/workload.yaml`       | the Deployment and the Service, the JWT and the Nextcloud wiring |
| `k8s/ingress.yaml`        | `whiteboard.talos-cloud.local`, Traefik, TLS                     |
| `k8s/network-policy.yaml` | deny-all, Traefik and node probes in, Nextcloud and DNS out      |

`ghcr.io/nextcloud-releases/whiteboard:v2.1.3` is pinned by tag and digest. It
is the vendor's image as shipped: the image bundles Chromium and ffmpeg, so
board recordings work without extra binaries, and it runs as `nobody` with a
read-only root filesystem. `/tmp` is an emptyDir for Chromium's runtime and the
recording scratch space.

## The JWT

Nextcloud and the server share a secret: the app signs a JWT with it and the
server refuses a connection it cannot verify. `scripts/set-secrets.sh` generates
it once and keeps it in `whiteboard-credentials`; `scripts/seed.sh` of
`apps/nextcloud` reads the same Secret and writes it to the app's
`jwt_secret_key` marked sensitive. The whiteboard overlay is local-only: a
rotation touches both sides, so set the new JWT in `.env` and run
`src/scripts/local-secrets.sh` so `whiteboard-credentials` carries it, roll the
pod, then re-run the Nextcloud seed Job so the drive writes the same
`jwt_secret_key`.

The server reaches Nextcloud through the public host
(`NEXTCLOUD_URL=https://cloud.talos-cloud.local`), which is also the origin it
allows. It trusts the platform's mkcert CA through `NODE_EXTRA_CA_CERTS` and the
`mkcert-ca` ConfigMap, mounted read-only.

## Configuration

`scripts/seed.sh` of `apps/nextcloud` sets:

- `whiteboard` `collabBackendUrl` — `https://whiteboard.talos-cloud.local`, the URL
  the browser opens the websocket to;
- `whiteboard` `jwt_secret_key` — the shared secret, sensitive.

The server's `MAX_UPLOAD_FILE_SIZE` is 10 MB, matching the app's default
`max_file_size`; a larger attachment would be refused by the server after the
app accepted it.

## Verifying it

```sh
curl -s https://whiteboard.talos-cloud.local/status     # {"status":"running",...}
make creds                                         # the URL beside the rest
```

The pod's readiness probe reads `/status`; a rollout that does not answer it is
not ready.

## Credentials

`whiteboard-credentials` holds the shared JWT. It is generated on the first
apply and kept; set `WHITEBOARD_JWT_SECRET` in `.env` to supply a value instead.
