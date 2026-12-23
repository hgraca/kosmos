# Draw.io

The diagrams.net editor behind the Nextcloud Diagramming app — flowcharts,
whiteboards and diagrams, edited in the browser, on our own infrastructure.

    https://drawio.talos-cloud.local

It is a second process, not a Nextcloud app: the drive stores the `.drawio` and
`.dwb` files and decides who may open them; this pod serves the editor the
browser frames. The `drawio` app baked into the Nextcloud image
(`src/apps/nextcloud/Dockerfile`) routes to it through `DrawioUrl`.

## How it is deployed

Raw manifests, because the vendor publishes an image and no chart:

| File                      | What it carries                                 |
| ------------------------- | ----------------------------------------------- |
| `k8s/workload.yaml`       | the Deployment and the Service                  |
| `k8s/ingress.yaml`        | `drawio.talos-cloud.local`, Traefik, TLS             |
| `k8s/network-policy.yaml` | deny-all, the ingress in — and no egress at all |

`docker.io/jgraph/drawio:32.8.8` is pinned by tag and digest. It is the vendor's
image as shipped: nothing is built and no app is installed at run time, the same
rule that keeps `user_oidc` inside the Nextcloud image.

`k8s/network-policy.yaml` admits no egress, so the pod itself reaches nothing.
The editor runs in the user's browser, outside that policy: the drive's seed
pins `DrawioOffline=yes`, which makes the embedded editor load its own bundle
and talk to the drive through the iframe's `postMessage` channel, never to
another host.

## Configuration

| Env var           | Value                         | Why                                            |
| ----------------- | ----------------------------- | ---------------------------------------------- |
| `PUBLIC_DNS`      | `drawio.talos-cloud.local`         | the hostname the container's certificate names |
| `DRAWIO_BASE_URL` | `https://drawio.talos-cloud.local` | where the embedded editor resolves its assets  |

The image's entrypoint generates a self-signed certificate for the Tomcat HTTPS
connector; TLS is terminated at Traefik, so only the HTTP port 8080 is exposed
to the Service and admitted by the network policy.

## Limits

- Real-time collaboration is a diagrams.net-hosted feature; the self-hosted
  editor edits one file at a time.
- The visual chrome of the editor does not follow the Talos Cloud design tokens —
  it is a third-party application embedded on its own hostname, like the office
  editors beside it.
