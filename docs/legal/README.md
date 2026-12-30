# Talos Cloud legal & compliance registers

> **Status:** DRAFT — pending legal review. The status legend below explains the
> markers used in every document in this directory.

This directory holds the controller-side records and procedures of the Talos Cloud
GDPR compliance programme (work item `20261218-145109-01-gdpr-compliance`). A
qualified legal adviser signs off every document before the pages that consume
it are published.

## Index

| Document                                                   | Purpose                                                                                             | GDPR                      |
| ---------------------------------------------------------- | --------------------------------------------------------------------------------------------------- | ------------------------- |
| [controller.md](controller.md)                             | Controller identity, supervisory authority, DPO and representative decisions, jurisdiction, hosting | Art. 4(7), 24, 27, 37, 77 |
| [ropa.md](ropa.md)                                         | Record of processing activities                                                                     | Art. 30                   |
| [lawful-bases.md](lawful-bases.md)                         | Lawful basis per activity, legitimate-interest assessment                                           | Art. 6, 7                 |
| [dpia-screening.md](dpia-screening.md)                     | Art. 35(3) screening per activity                                                                   | Art. 35                   |
| [retention-schedule.md](retention-schedule.md)             | Retention period and enforcing mechanism per data category                                          | Art. 5(1)(e)              |
| [breach-response.md](breach-response.md)                   | Personal data breach procedure                                                                      | Art. 33–34                |
| [breach-register.md](breach-register.md)                   | Breach register template (Art. 33(5))                                                               | Art. 33(5)                |
| [dsar-procedure.md](dsar-procedure.md)                     | Data subject request procedure                                                                      | Art. 12, 15–22            |
| [dsar-register.md](dsar-register.md)                       | Data subject request register template                                                              | Art. 12(3), 5(2)          |
| [processors-and-transfers.md](processors-and-transfers.md) | Processors, recipients and transfers                                                                | Art. 28, 44–49            |
| [security.md](security.md)                                 | Accepted risks, transport and backup protection                                                     | Art. 32                   |

## Status legend

- **DRAFT — pending legal review** — written by engineering as a factual record;
  not legal advice. A qualified adviser signs off before publication.
- **operator confirmation pending** — the value is the seeded Dutch example from
  the compliance profile; the controller must confirm or replace it at
  `/backoffice/compliance` before relying on it.
- **Sx** — the GDPR programme story that implements or enforces an item. The
  backlog lives in the local devbot memory vault
  (`.agents/memory/work/`, gitignored and not part of the repository); when a
  story lands, its `Sx Task n` reference is replaced here by the merged mechanism
  or code path (S10 Task 6 checks none survive).
- **TODO(operator)**, **TODO(operator/legal)** — facts only the controller or its
  adviser can supply.

## Source of the operator inputs

`talos-cloud-core.compliance_profile` (singleton row `id = 1`) stores the eleven
inputs: `controller_identity`, `supervisory_authority`, `eu_representative`,
`jurisdiction_languages`, `imprint_fields`, `dpo_decision`, `retention_periods`,
`privacy_contact`, `legal_reviewer`, `lawful_basis_dpia_signoff`,
`hosting_launch_scope`. The administrator edits them at `/backoffice/compliance`
(merged in PR #65); the registers below quote those values and are reconciled
against the row.

## Scope note

The technical mechanisms cited here live in this repository: Keycloak
(`src/apps/keycloak`), the shared PostgreSQL (`src/apps/postgresql`), Nextcloud
(`src/apps/nextcloud`), Forgejo (`src/apps/forgejo`), Garage
(`src/apps/garage`), the portal and sites service (`src/apps/sites`), the seeder
(`src/apps/seeder`, `src/scripts/seed-platform.sh`), backups
(`src/scripts/backup.sh`), smtp4dev (`src/apps/smtp4dev`, local only) and
Inbuxa (`src/apps/inbuxa`, staging and prod).
