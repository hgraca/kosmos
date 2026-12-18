# Data subject request procedure (Art. 12, 15–22)

> **Status:** DRAFT — pending legal review.
> **Register:** [dsar-register.md](dsar-register.md). **Controller and
> supervisory authority:** [controller.md](controller.md).

## Contact channel

`privacy@kosmos.nl` (seeded example — **operator confirmation pending**) is the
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
| Access (Art. 15)              | Signed-in member requests export at `/account/export`; the archive holds `account.json`, website bundle, Nextcloud data, mail and storage buckets (PR #61); Nextcloud `tables` data is not included (see below). Terms/consent and tester records are added in S5.                                                                                                                                                           | partial — tables omitted (S5 Task 3); additions S5 |
| Rectification (Art. 16)       | `/account` edits the recovery email and password through the session service; first/last name edit is S5 Task 4. Operator corrects other profile fields via the Keycloak admin API.                                                                                                                                                                                                                                          | implemented; name S5                               |
| Erasure (Art. 17)             | `/account/deletion` confirms `delete my account`; the seeder executes after the 24-hour grace period across Nextcloud, Forgejo, Garage, sites and Keycloak (PR #60). Tester row and request files: S4; admin/token/declared accounts: operator procedure S4 Task 6. Documented residuals: Nextcloud audit log, shared/federated files, some Talk records (S4 Task 5); backups age out with the retention window (S6 Task 1). | implemented; gaps in S4                            |
| Restriction (Art. 18)         | Manual operator action: disable the Keycloak user (`keycloak_disable_user`, `src/scripts/seed-platform.sh:977-996`) so the seeder's `enabled != false` filter stops provisioning; pause site sync or remove the ingress where needed; record the action and the restore step in the register.                                                                                                                                | manual; walkthrough S9 Task 3                      |
| Objection (Art. 21)           | Assess the request; where processing rests on Art. 6(1)(f) (audit logs, backups), stop the relevant processing and record the decision; core contract processing is not subject to objection. Disable/restore as for restriction where needed.                                                                                                                                                                               | manual; walkthrough S9 Task 3                      |
| Portability (Art. 20)         | The `/account/export` archive (one-time download); machine-readable files; Nextcloud `tables` data is not included (see below). Re-import into another platform is not supported.                                                                                                                                                                                                                                            | partial — tables omitted (S5 Task 3)               |
| Automated decisions (Art. 22) | None — no automated decision-making or profiling (see [dpia-screening.md](dpia-screening.md)).                                                                                                                                                                                                                                                                                                                               | n/a                                                |

### Nextcloud `tables` and `mail_account` — current gap

The automated export omits Nextcloud `tables` data: the `user_migration` tables
migrator fails on an empty `WHERE` (`src/scripts/export-accounts.sh`), and the
manual retrieval route is not defined until S5 Task 3. Access and portability
are therefore **partial** until S5 Task 3.

**Interim operator step (until S5 Task 3):** after producing the standard export
for the requester, the operator retrieves the requester's Nextcloud `tables`
data from the `nextcloud` database (or the Tables app export) and delivers it
with the archive through the same delivery route; record the action and the
artifact in the live DSAR register. `TODO(operator)`: confirm the exact query or
command and artifact; S5 Task 3 either automates the export or documents this
step with the artifact the requester receives.

`mail_account` settings are excluded from `user_migration`; mail is exported over
IMAP instead (`mail/` in the archive). Record which route was used in the
register.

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
