# Talk (high-performance backend and TURN)

The services behind the Nextcloud Talk app: a high-performance backend (HPB)
for signaling and SFU media relaying, and a TURN/STUN server for calls that
cannot connect directly. The Talk app (`spreed`) is pinned in the Nextcloud
image; this module runs the processes it needs beside it.

    wss://signaling.talos-cloud.local        (HPB signaling)
    signaling.talos-cloud.local:3478/udp     (TURN and STUN)

## Two pods, one hostname

| Deployment  | Image                                  | Role                                                  |
| ----------- | -------------------------------------- | ----------------------------------------------------- |
| `talk`      | `nextcloud-releases/aio-talk` (pinned) | signaling server, NATS and Janus SFU in one container |
| `talk-turn` | `coturn/coturn` (pinned)               | TURN allocation and relaying, plus STUN               |

The AIO Talk container bundles eturnal for TURN, but its start script sets
eturnal's relay address to the pod's own IP (`10.42.x.x`), which a browser on
the host cannot reach through k3d. This module therefore runs coturn itself:
its relay sockets bind the pod IP while `external-ip=<K3D_API_HOST>/<pod-ip>`
tells clients to use the platform alias (127.0.0.2 by default), which k3d
publishes to the node.

The hostname is shared by port: Traefik terminates TLS on `signaling.talos-cloud.local:443`
and routes the websocket to the `talk` Service on 8081; the k3d host mappings
forward `3478/udp` and the bounded relay range `49160-49191/udp` to the
`talk-turn` LoadBalancer Service. TURN is offered over UDP only: with both
transports advertised, Chromium opens a relay allocation for every local
network interface over TCP and exhausts a bounded local range in one call; UDP
is ICE's default transport. The 32 relay ports cover a small call with room for
retries, and abandoned allocations expire after two minutes
(`--max-allocate-lifetime=120`). Widening the range means updating four places
that are asserted together: `--min-port`/`--max-port` in `k8s/workload.yaml`,
the relay ports of the `talk-turn` Service, the relay port list in
`k8s/network-policy.yaml`, and `TALK_TURN_RELAY_FIRST`/`TALK_TURN_RELAY_LAST`
in the `Makefile` (the tests loop the same range).

The vendor image starts Janus with no STUN/TURN configuration, so on its own it
would offer only host candidates on the pod IP — unreachable from a browser. The
module therefore renders `config/janus.jcfg` with the internal secret and mounts
it over `/etc/janus/janus.jcfg`; Janus requests TURN credentials from the
signaling server's own `/turn/credentials` API (`[turn]` in `signaling.conf`,
appended by the `talk-startup` wrapper after the vendor start script wrote its
configs). Janus's media is then relayed through coturn, whose relay candidates
name `K3D_API_HOST` (127.0.0.2 by default) via `--external-ip`. With that
default the relay candidates sit on a loopback alias, so coturn is run with
`--allow-loopback-peers`, and its egress is open on UDP because a TURN server
relays to whatever peer address a participant advertises. When a browser uses
TURN, coturn forwards the media to Janus's host candidates on the backend's RTP
ports; `talk-allow-media-from-turn` admits that traffic from the TURN pod.

## The secrets

`scripts/set-secrets.sh` generates three 32-byte hex secrets once and keeps them
in `talk-credentials`:

| Key                | Consumer                                                                |
| ------------------ | ----------------------------------------------------------------------- |
| `signaling-secret` | the signaling server's backend secret and Talk's signaling config       |
| `turn-secret`      | coturn's `static-auth-secret`, Talk's TURN config and the TURN REST API |
| `internal-secret`  | the signaling internal-client secret and the MCU's TURN REST API key    |

All three are environment variables fixed at container start, and
`talk-janus-config` is a subPath mount that never refreshes in a running pod,
so a rotation must write the new Secret and roll both deployments. The local
overlay keeps both Secrets as SOPS files rendered by
`src/scripts/local-secrets.sh`; `scripts/set-secrets.sh` and
`scripts/set-config.sh` perform the same steps by hand. Re-running the
Nextcloud seed Job makes the drive's Talk entries pick up the new signaling and
TURN secrets.

The backend calls Nextcloud through its public host (`NC_DOMAIN=cloud.talos-cloud.local`),
so it trusts the platform's mkcert CA: the `mkcert-ca` ConfigMap is mounted at
`/usr/local/share/ca-certificates`, which the container's start script adds to
its TLS bundle. `SKIP_CERT_VERIFY` is pinned false.

## How it is deployed

Raw manifests — the vendors publish images and no chart:

| File                      | What it carries                                                                                                                                                                                                      |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `k8s/workload.yaml`       | both Deployments and Services, the startup wrapper, the secret wiring and the TURN config                                                                                                                            |
| `config/janus.jcfg`       | Janus with the TURN REST API; `scripts/set-config.sh` renders it into the `talk-janus-config` Secret                                                                                                                 |
| `k8s/ingress.yaml`        | `signaling.talos-cloud.local`, Traefik, TLS                                                                                                                                                                          |
| `k8s/network-policy.yaml` | deny-all; `talk`: Traefik and node probes in on 8081, `talk-turn` media in, Traefik, DNS and TURN 3478/udp out; `talk-turn`: edge, node, cluster and `talk` in on 3478/udp and the relay range, UDP relay egress out |

Both images are the vendors' as shipped, pinned by tag and digest. The
signaling backend keeps its TLS termination at Traefik and its media relay in
Janus; coturn runs without TLS (`--no-tls`) because browsers reach it on the
plain port the platform publishes.

## Stun and TURN in Nextcloud

`scripts/seed.sh` of `apps/nextcloud` reads `talk-credentials` and converges the
Talk app:

- `talk:signaling:add wss://signaling.talos-cloud.local <signaling-secret>` after
  removing any other stored signaling server;
- `talk:turn:add turn signaling.talos-cloud.local:3478 udp --secret=...` after
  removing any other stored TURN entry;
- `talk:stun:add signaling.talos-cloud.local:3478` after removing any other stored
  STUN server, including the upstream default `stun.nextcloud.com:443`.

## Verifying it

```sh
curl -s https://signaling.talos-cloud.local/api/v1/welcome   # {"nextcloud-spreed-signaling":"Welcome",...}
make creds                                              # the signaling URL beside the rest
```

The signaling pod's readiness probe reads `/api/v1/welcome`; coturn's readiness
probe sends a STUN request to 3478 (`turnutils_stunclient`), the UDP service it
must keep answering.

## Credentials

`talk-credentials` holds the three shared secrets. They are generated once and
kept; set `TALK_SIGNALING_SECRET`, `TALK_TURN_SECRET` or
`TALK_INTERNAL_SECRET` in `.env` to supply a value instead.
