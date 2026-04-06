# Kosmos
Self-hosted cloud backed by nextcloud

## Applications

- [x] Traefik: Reverse proxy
- [x] Wordpress: Website builder
  - [x] template: saas-software-technology.0.8.8
  - [x] plugin: daggerhart-openid-connect-generic.3.11.3
  - [x] plugin: login-logout-menu.1.5.2
- [x] Authentik: SSO provider
- [ ] NextCloud: Cloud office suite
- [ ] Forgejo: GitHub clone
- [ ] Coolify: PaaS, GitOps manager, alternative to Heroku 
- [x] OpenBao: secrets management (FOSS fork of HashiCorp Vault)
- [ ] Ofelia:  job scheduler designed for use with Docker
- [ ] Mailpit:

## Infrastructure services

- [x] MariaDB
- [ ] PostgreSQL
- [x] ValKey: Redis caching
- [ ] Minio: S3 DB
- [ ] Registry: Docker container registry
- [x] vector: Logs aggregator
- [x] Loki: Logs database
- [x] Grafana: Logs visualizer

## Security services

- [ ] Blocklist:
- [ ] Crowdsec:
- [ ] ip-reputation-filter:

## In-cluster DNS (CoreDNS)

Pods inside k3s cannot resolve `*.kosmos.local` hostnames because those records only exist in the host machine's `/etc/hosts`. To fix this, the platform uses a custom CoreDNS configuration.

During `make apply`, after all apps are deployed, the script `src/apps/coredns/scripts/set-coredns-hosts.sh` runs automatically. It:

1. Discovers the Traefik reverse proxy's ClusterIP
2. Discovers all Ingress hostnames across the cluster (e.g., `authentik.kosmos.local`, `www.kosmos.local`)
3. Generates a CoreDNS server block mapping every hostname to Traefik's ClusterIP
4. Writes it to a `coredns-custom` ConfigMap in `kube-system`
5. Restarts CoreDNS to pick up the changes

This means any pod can resolve `*.kosmos.local` hostnames and reach other services through Traefik's ingress routing — just like external browser requests do.

Adding a new app with an Ingress resource automatically gets DNS coverage on the next `make apply`. No manual configuration is needed.

### Why this is needed

WordPress's OIDC integration needs to call Authentik's token endpoint at `https://authentik.kosmos.local/`. The JWT `iss` claim must match this public URL exactly, so the call must go through Traefik's HTTPS ingress — not directly to the Authentik service. Without CoreDNS custom config, the hostname wouldn't resolve inside the cluster.
