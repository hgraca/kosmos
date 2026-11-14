# Kosmos

Self-hosted cloud backed by nextcloud

## Applications

- [x] Traefik: Reverse proxy
- [ ] Astro+Decap: Website builder
- [x] Keycloak: Identity and SSO provider
- [x] Forgejo: GitHub clone
- [ ] NextCloud: Cloud office suite
- [ ] Coolify: PaaS, GitOps manager, alternative to Heroku
- [x] OpenBao: secrets management (FOSS fork of HashiCorp Vault)
- [ ] Ofelia: job scheduler designed for use with Docker
- [ ] Mailpit:

## Infrastructure services

- [x] PostgreSQL
- [x] ValKey: Redis caching
- [ ] Minio: S3 DB
- [ ] Registry: Docker container registry
- [ ] SigNoz: Logs, metrics and traces (replaces Vector, Loki and Grafana)

## Security services

- [ ] Blocklist:
- [ ] Crowdsec:
- [ ] ip-reputation-filter:

## In-cluster DNS (CoreDNS)

Pods inside k3s cannot resolve `*.kosmos.local` hostnames because those records only exist in the host machine's `/etc/hosts`. To fix this, the platform uses a custom CoreDNS configuration.

During `make apply`, after all apps are deployed, the script `src/apps/coredns/scripts/set-coredns-hosts.sh` runs automatically. It:

1. Discovers the Traefik reverse proxy's ClusterIP
2. Discovers all Ingress hostnames across the cluster (e.g., `keycloak.kosmos.local`, `forgejo.kosmos.local`)
3. Generates a CoreDNS server block mapping every hostname to Traefik's ClusterIP
4. Writes it to a `coredns-custom` ConfigMap in `kube-system`
5. Restarts CoreDNS to pick up the changes

This means any pod can resolve `*.kosmos.local` hostnames and reach other services through Traefik's ingress routing — just like external browser requests do.

Adding a new app with an Ingress resource automatically gets DNS coverage on the next `make apply`. No manual configuration is needed.

### Why this is needed

Forgejo's OIDC integration needs to call Keycloak's token endpoint at `https://keycloak.kosmos.local/`. The JWT `iss` claim must match this public URL exactly, so the call must go through Traefik's HTTPS ingress — not directly to the Keycloak service. Without CoreDNS custom config, the hostname wouldn't resolve inside the cluster.
