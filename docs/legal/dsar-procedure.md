# Data subject request procedure (Art. 12, 15–22)

> **Status:** DRAFT — pending legal review.
> **Register:** [dsar-register.md](dsar-register.md). **Controller and
> supervisory authority:** [controller.md](controller.md).

## Contact channel

`privacy@talos-cloud.eu` (seeded example — **operator confirmation pending**) is the
planned privacy contact. **The `/privacy` and `/imprint` pages that will publish
it do not exist yet** (S2 Tasks 1 and 3); until S2 lands, a request can be
recorded by the operator directly into the live register and answered through
the operator's mailbox. `TODO(operator)`: confirm the mailbox is live and
monitored now, and the interim way a data subject can reach it.

Requests reach the privacy mailbox and are entered in the live register
(operator-controlled store outside the repository;
[dsar-register.md](dsar-register.md) is its template) the day they arrive.

## Rights and mechanisms

| Right                         | Mechanism                                                                                                                                                                                                                                                                                                                                                                                                                    | State                                              |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------- |
| Access (Art. 15)              | Signed-in member requests export at `/account/export`; the archive holds `manifest.json` (recording any exclusion), `account.json` (terms acceptance and tester records included), website bundle, Nextcloud data, mail and storage buckets; Nextcloud `tables` are delivered by the operator step below.                                                                                                                       | implemented; tables via operator step              |
| Rectification (Art. 16)       | `/account` edits the recovery email, password and first/last name through the session service. Operator corrects other profile fields via the Keycloak admin API.                                                                                                                                                                                                                                                             | implemented                                        |
| Erasure (Art. 17)             | `/account/deletion` confirms `delete my account`; the seeder executes after the 24-hour grace period across Nextcloud, Forgejo, Garage, sites and Keycloak (PR #60). Tester rows are purged with the lock/guard protocol; declared, admin and token-owning accounts use the operator procedure. Documented residuals: Nextcloud audit log, shared/federated files, some Talk records (S4 Task 5); backups age out with the retention window (S6 Task 1). | implemented                                        |
| Restriction (Art. 18)         | Manual operator action: disable the Keycloak user (`keycloak_disable_user` in `src/scripts/seed-platform.sh`) so the seeder's `enabled != false` filter stops provisioning; pause site sync or remove the ingress where needed; record the action and the restore step in the register.                                                                                                                                | manual; walkthrough S9 Task 3                      |
| Objection (Art. 21)           | Assess the request; where processing rests on Art. 6(1)(f) (audit logs, backups), stop the relevant processing and record the decision; core contract processing is not subject to objection. Disable/restore as for restriction where needed.                                                                                                                                                                               | manual; walkthrough S9 Task 3                      |
| Portability (Art. 20)         | The `/account/export` archive (one-time download); machine-readable files; Nextcloud `tables` are delivered separately by the operator over the verified privacy channel (see below). Re-import into another platform is not supported.                                                                                                                                                                                                                | implemented; tables via operator step              |
| Automated decisions (Art. 22) | None — no automated decision-making or profiling (see [dpia-screening.md](dpia-screening.md)).                                                                                                                                                                                                                                                                                                                               | n/a                                                |

### Nextcloud `tables` and `mail_account` — operator retrieval

The automated export omits Nextcloud `tables` data: the `user_migration` tables
migrator fails on an empty `WHERE` (`src/scripts/export-accounts.sh`). The
archive's `manifest.json` records the `nextcloud/tables` exclusion and its
reason. `mail_account` settings are also excluded from `user_migration`; mail is
exported over IMAP instead (`mail/` in the archive).

**Operator retrieval step for `tables`:** after producing the standard export
for the requester, list the requester's tables from the Nextcloud pod with
`php occ tables:list <login>` (run as `www-data`; it prints JSON), then for every
table owned by or shared with the requester export the table as CSV from its
Tables view (`Export as CSV`; the view API
`/apps/tables/api/1/tables/<tableId>/rows` returns the same rows). Pack the CSVs
into one archive named `nextcloud-tables.zip` (one `<tableId>.csv` per table)
and deliver it separately to the requester over the same verified privacy
channel used to answer the request — `/account/export/download` serves only the
automated archive and cannot carry this file. Record the table ids,
`nextcloud-tables.zip` and its delivery channel in the live DSAR register. If
the requester has no tables, deliver no archive and record that `tables` was
empty; that check is the artifact for the register.

## Identity verification

- For a signed-in member, the portal session (`/login/session`) is the identity
  check; the member can exercise export and deletion directly.
- For a request received by email or another channel, verify against the recovery
  address on file or ask the requester to act from the authenticated account.
- Do not disclose data before verification succeeds; record the method and date in
  the register. Where the controller has reasonable doubts, it may ask for the
  additional information needed to confirm identity (Art. 12(6)).

## Deadlines

- One month from receipt of the request (Art. 12(3)); extendable by two further
  months for complex or numerous requests, notifying the requester within the
  first month of the extension and the reasons.
- Respond without undue delay; if the controller does not act on a request, inform
  the requester without delay of the reasons and the right to complain to the
  supervisory authority and seek a judicial remedy (Art. 12(4)).
- Requests and their handling are recorded in the live register outside the
  repository ([dsar-register.md](dsar-register.md) is its template).

## Register and logs

Record: receipt date, requester, channel, right(s), identity verification, due
date, extension, actions/systems touched, outcome, response sent, closure. Attach
or reference the export archive or deletion request ID without copying personal
data into the register.
