# Website

The public site at `kosmos.local` and `www.kosmos.local`.

Astro builds a static site; nginx serves it. Decap CMS lives at `/admin/` and
edits the markdown under `site/src/content/pages` through **Forgejo**, so content
changes are ordinary commits.

## Layout

| Path | Contents |
| --- | --- |
| `site/` | the Astro project — pages, content collection, Decap admin UI |
| `Dockerfile` | node build stage, then nginx serving `dist/` on 8080 |
| `k8s/` | Deployment, Service, Ingress for both hostnames, NetworkPolicy |
| `scripts/build-image.sh` | builds the image and imports it into the k3d node |

## Building and deploying

There is no registry yet, so the image is imported straight into the cluster:

```sh
cd src/apps/website/site && npm install && cd -
src/apps/website/scripts/build-image.sh
make apply APP=website
```

The Deployment pins `kosmos-website:local` with `imagePullPolicy: Never` — an
apply without the import leaves the pod in `ErrImagePull`.

## Content and the CMS

Pages are markdown files with `title` and `description` frontmatter; the index
renders them in filename order. Decap edits the same files, so there is no
separate content database.

Decap's `forgejo` backend needs an OAuth2 application registered on the instance
(Site administration → Applications → OAuth2), with redirect URI
`https://kosmos.local/admin/`. `site/public/admin/config.yml` points at the
`kosmos/website` repository; adjust `repo` to wherever the site is published.

## Notes

- The site is static: nothing is written inside the cluster, so there is no
  volume and no backup.
- `www.kosmos.local` serves the same content; a redirect is a Traefik decision
  for later.
