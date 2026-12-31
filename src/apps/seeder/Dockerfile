# The reconcile loop: the platform seed, run inside the cluster so a new account
# becomes a forge account, a site and a bucket without a workstation.
FROM alpine:3.20

RUN apk add --no-cache aws-cli bash ca-certificates curl git jq openssl procps \
      zip unzip \
 && curl -fsSLo /usr/local/bin/kubectl \
      https://dl.k8s.io/release/v1.31.4/bin/linux/amd64/kubectl \
 && chmod +x /usr/local/bin/kubectl

WORKDIR /app
# The seed resolves the template and the platform site by repository-relative
# path, so the layout under /app mirrors the checkout.
COPY src/scripts/seed-platform.sh /app/seed-platform.sh
# The seed takes its Lease through the shared lock, which backup and restore use
# too: one implementation of an expiring lock, not one per job.
COPY src/scripts/lease-lock.sh /app/lease-lock.sh
# The backup CronJob runs the same script `make backup` does, from this image:
# it is copied with the helpers it sources, and with the gateway manifest the
# volume helper reads its pinned busybox image from.
COPY src/scripts/backup.sh /app/src/scripts/backup.sh
COPY src/scripts/restore.sh /app/src/scripts/restore.sh
COPY src/scripts/lease-lock.sh /app/src/scripts/lease-lock.sh
COPY src/scripts/gitops-sync.sh /app/src/scripts/gitops-sync.sh
COPY src/scripts/drive-fence.sh /app/src/scripts/drive-fence.sh
COPY src/scripts/garage-store.sh /app/src/scripts/garage-store.sh
COPY src/scripts/s3-gateway-store.sh /app/src/scripts/s3-gateway-store.sh
COPY src/scripts/object-backup.sh /app/src/scripts/object-backup.sh
COPY src/scripts/backup-requests.sh /app/src/scripts/backup-requests.sh
COPY src/apps/s3-gateway/k8s/deployment.yaml /app/src/apps/s3-gateway/k8s/deployment.yaml
# The restore Job's helper pods take their pinned busybox from these manifests.
COPY src/apps/garage/k8s/garage.yaml /app/src/apps/garage/k8s/garage.yaml
COPY src/apps/forgejo/k8s/forgejo.yaml /app/src/apps/forgejo/k8s/forgejo.yaml
COPY src/apps/nextcloud/k8s/helmchart.yaml /app/src/apps/nextcloud/k8s/helmchart.yaml
COPY src/scripts/template-secrets.sh /app/template-secrets.sh
COPY src/scripts/template-secrets.sh /app/src/scripts/template-secrets.sh
COPY src/scripts/app-applies.sh /app/app-applies.sh
COPY src/scripts/app-applies.sh /app/src/scripts/app-applies.sh
COPY src/scripts/export-accounts.sh /app/src/scripts/export-accounts.sh
# The in-cluster counterpart of the Nextcloud bootstrap and seed steps, which
# read these scripts by repository-relative path from the working directory.
COPY src/scripts/wait-for-workload.sh /app/src/scripts/wait-for-workload.sh
COPY src/apps/keycloak/scripts/provision-client.sh /app/src/apps/keycloak/scripts/provision-client.sh
COPY src/apps/keycloak/scripts/bootstrap.sh /app/src/apps/keycloak/scripts/bootstrap.sh
COPY src/apps/keycloak/scripts/realm-attributes.sh /app/src/apps/keycloak/scripts/realm-attributes.sh
COPY src/apps/sites/scripts/roll-secrets.sh /app/src/apps/sites/scripts/roll-secrets.sh
COPY src/apps/nextcloud/scripts/bootstrap.sh /app/src/apps/nextcloud/scripts/bootstrap.sh
COPY src/apps/nextcloud/scripts/seed.sh /app/src/apps/nextcloud/scripts/seed.sh
# The shared rule reads ENVIRONMENTS/DISABLED from the module directory; without
# the marker every environment would believe the dev mail server runs.
COPY src/apps/smtp4dev /app/src/apps/smtp4dev
COPY src/apps/inbuxa /app/src/apps/inbuxa
# The seed applies the bucket quota policy, so the file it reads travels with it:
# a path that exists only on a workstation fails every in-cluster reconcile.
COPY src/apps/s3-gateway/config/bucket-quotas.json /app/src/apps/s3-gateway/config/bucket-quotas.json
COPY src/scripts/qa-hosts.sh /app/qa-hosts.sh
COPY src/apps/sites/template /app/src/apps/sites/template
COPY src/apps/sites/platform /app/src/apps/sites/platform
# The platform site builds against the design system it is copied with.
COPY src/design-system /app/src/design-system

USER 1000:1000
CMD ["bash", "/app/seed-platform.sh"]
