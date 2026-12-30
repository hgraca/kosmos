# Processor and transfer register (Art. 28, 44–49)

> **Status:** DRAFT — pending legal review.
> **Source:** the hosting/processor details come from
> `talos-cloud-core.compliance_profile.hosting_launch_scope` (**seeded example,
> operator confirmation pending**): `Productie bij Leaseweb Amsterdam
(NL/EEA); publieke testerlancering`.

## Controller and roles

Talos Cloud is the controller for the platform and member-account processing described
in [ropa.md](ropa.md). The software components below are self-hosted services
operated by the controller; they are not separate processors. If the offering
later serves organisations, a controller-to-processor relationship and a DPA must
be put in place for their content.

## Self-hosted components (not processors)

| Component                                             | Role                                                                                                                                                                                                                                  | Location                              | Third-country transfer             | DPA                                                                   |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------- | ---------------------------------- | --------------------------------------------------------------------- |
| Keycloak                                              | identity provider                                                                                                                                                                                                                     | in-cluster                            | none                               | not applicable                                                        |
| PostgreSQL (shared)                                   | databases: `keycloak`, `forgejo`, `nextcloud`, `eurooffice`, `inbuxa`, `talos-cloud-core`                                                                                                                                             | in-cluster                            | none                               | not applicable                                                        |
| Nextcloud (+ baked-in extensions)                     | drive and groupware                                                                                                                                                                                                                   | in-cluster; data in Garage            | none                               | not applicable                                                        |
| Euro-Office (`office.talos-cloud.local`)              | document editor for Nextcloud Office; cache/runtime state on `storage/euro-office`, database `eurooffice`                                                                                                                             | in-cluster                            | none                               | not applicable                                                        |
| Valkey                                                | cache and PHP sessions for Nextcloud                                                                                                                                                                                                  | in-cluster                            | none                               | not applicable                                                        |
| Whiteboard (`whiteboard.talos-cloud.local`)           | real-time websocket server for the Nextcloud Whiteboard app; no persistent store (emptyDir `/tmp` scratch, boards saved in Nextcloud Files)                                                                                           | in-cluster                            | none                               | not applicable                                                        |
| Talk HPB/SFU and TURN (`signaling.talos-cloud.local`) | Nextcloud Talk signaling, SFU media relaying and TURN/STUN; no persistent store (abandoned TURN allocations expire after 2 minutes; conversations in Nextcloud)                                                                       | in-cluster                            | none                               | not applicable                                                        |
| S3 gateway / Garage                                   | S3 object storage (member buckets `<uuid>-<label>`); Gateway in-cluster, Garage local/demo; staging/prod in Hetzner Object Storage (hosting provider, below)                                                                          | in-cluster / Hetzner Object Storage   | none if EEA — see hosting provider | service not applicable; hosting provider `TODO(operator)` — see below |
| Forgejo                                               | git forge                                                                                                                                                                                                                             | in-cluster                            | none                               | not applicable                                                        |
| Sites portal / builder / sync                         | portal, site hosting, builds                                                                                                                                                                                                          | in-cluster                            | none                               | not applicable                                                        |
| Seeder, storage service, session service              | provisioning, export/deletion execution, account attributes                                                                                                                                                                           | in-cluster                            | none                               | not applicable                                                        |
| Traefik, oauth2-proxy, CoreDNS                        | ingress, admin SSO, in-cluster DNS                                                                                                                                                                                                    | in-cluster                            | none                               | not applicable                                                        |
| Inbuxa (staging and prod)                             | self-hosted mail server for member mailboxes and platform senders (`mail.<domain>`); metadata in the `inbuxa` database, message blobs in the Hetzner Object Storage bucket `talos-cloud-<env>-inbuxa-blobs` (hosting provider, below) | in-cluster / Hetzner Object Storage   | none if EEA — see hosting provider | service not applicable; hosting provider `TODO(operator)` — see below |
| smtp4dev (local only)                                 | local inbox, in-memory                                                                                                                                                                                                                | in-cluster, `ENVIRONMENTS=local` only | none                               | not applicable                                                        |

## External recipients and processors

| Recipient / processor            | Purpose                                                                                                                            | Location                                   | Transfer mechanism                                                                                                     | DPA status                                                    |
| -------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| Hosting provider                 | infrastructure hosting (`Leaseweb Amsterdam` per the seeded example)                                                               | NL/EEA — **operator confirmation pending** | none if EEA                                                                                                            | `TODO(operator)` — confirm provider, role and DPA             |
| Mail provider                    | none configured; mail runs on self-hosted Inbuxa (staging/prod; message blobs in Hetzner Object Storage) and smtp4dev (local only) | in-cluster / Hetzner Object Storage        | none if EEA — hosting provider above                                                                                   | not applicable; hosting provider `TODO(operator)` — see above |
| Member-configured mail providers | external IMAP/SMTP accounts a member adds in Nextcloud Mail; sync and export connect to the chosen server                          | member-chosen — may be outside the EEA     | member's own arrangement with the provider; `TODO(operator/legal)` record the privacy-notice wording and transfer note | not a Talos Cloud processor — chosen by the member            |

**Removed:** the `unpkg.com` Decap CMS bundle request is gone since S8 — the
bundle is vendored and served from each site's own `/admin/decap-cms.js`. No
external recipient or third-country transfer remains in the self-hosted stack
(hosting provider confirmation above).

## Other recipients

- Members' own recipients: sharing in Nextcloud (files/calendars), Git
  collaborators, site visitors — at the member's direction.
- No third-party analytics, tracking, advertising, tag manager, font CDN or
  third-party cookies are used; page-view statistics are computed first-party in
  the cluster (activity 12) and add no external recipient. No analytics scripts
  are used, and no page loads an external origin (the Decap bundle is vendored
  locally since S8).

## Transfers (Art. 44–49)

- No third-party runtime request remains: the Decap CMS bundle is vendored and
  served from each site's own `/admin/` since S8.
- All processing is inside the hosting environment recorded as EEA
  (**operator confirmation pending**); confirm the provider's role, location and
  DPA before relying on the absence of a transfer.
- Confirming the hosting location is in the EEA matches the statement in the
  sign-up terms (`src/apps/sites/platform/src/pages/signup.astro`).
- If an external service outside the EEA is ever added, record the transfer
  mechanism (adequacy decision or Art. 46 safeguards) and the DPA here before use.

## Rule for new external services

Any new external service or third-party request must be recorded in this register
— recipient, purpose, location, transfer mechanism, DPA status — and, where it is
a processor, backed by an Art. 28 DPA before it is used.
