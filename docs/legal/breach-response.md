# Personal data breach response procedure (Art. 33–34)

> **Status:** DRAFT — pending legal review.
> **Register:** [breach-register.md](breach-register.md). **Controller and
> supervisory authority:** [controller.md](controller.md).

## Scope

A personal data breach is a breach of security leading to the accidental or
unlawful destruction, loss, alteration, unauthorised disclosure of, or access to,
personal data transmitted, stored or otherwise processed (Art. 4(12)).

## Roles and contacts

| Role                           | Contact                                                                                                   | State                                          |
| ------------------------------ | --------------------------------------------------------------------------------------------------------- | ---------------------------------------------- |
| Controller                     | see [controller.md](controller.md)                                                                        | operator confirmation pending                  |
| Privacy / incident intake      | `privacy@talos-cloud.eu`                                                                                       | seeded example — operator confirmation pending |
| Data Protection Officer        | none designated (see [controller.md](controller.md))                                                      | operator/legal confirmation pending            |
| Supervisory authority          | `Autoriteit Persoonsgegevens, Postbus 93374, 2509 AJ Den Haag, https://www.autoriteitpersoonsgegevens.nl` | seeded example — operator confirmation pending |
| Backup contact / incident lead | `TODO(operator)`                                                                                          | `TODO(operator)`                               |

Whoever detects or receives a report contacts the privacy address immediately;
the controller decides on notifications and signs the register entry.

## Detection sources

- Keycloak authentication and administration events (enabled in S7 Task 1).
- The portal audit record for deletion, export and rectification requests
  (S7 Task 2).
- Seeder CronJob failures and job logs; container/pod logs (S7 Task 5).
- The platform administrator, members or external reports.

## Detection hooks (S7 Task 5)

- **Keycloak events** — login, login error and admin user events in the Keycloak
  database once S7 Task 1 enables them (read the realm's event tables/view);
  expiry is 90 days (S6 Task 2).
- **Portal audit record** — `/data/audit/audit.jsonl` (`AUDIT_DIR`) holds one
  JSON line per deletion request, export request and account-data rectification
  (timestamp, actor, subject, action, outcome; no passwords or tokens); swept by
  S6 Task 7.
- **Seeder CronJob failures** — inspect the `seeder` jobs and pod logs in the
  `talos-cloud` namespace; a failed seed leaves its pod behind for two runs.
- **Container/pod logs** — startup and operational errors in the `sites`,
  `keycloak`, `nextcloud` and `forgejo` pods.

Start an investigation by preserving the relevant event rows, audit lines and
job logs, recording when the suspicion was raised in the breach register, and
then following the procedure below. There is no automated alerting or log
collector today; review is manual.

## Procedure

1. **Record and contain** — note when the breach was discovered (UTC) and what
   was observed; stop the exposure without destroying evidence (revoke a session,
   rotate a credential, pause a deployment). Preserve relevant logs.
2. **Assess** — describe the nature of the breach; the categories and approximate
   number of data subjects and records concerned; the likely consequences; the
   measures taken or proposed. Decide whether the breach is likely to result in a
   risk to the rights and freedoms of natural persons (Art. 33(1)) and whether
   it is likely to result in a **high** risk (Art. 34(1)). Record the reasoning.
3. **Notify the supervisory authority** — without undue delay and where feasible
   **within 72 hours** of becoming aware, unless the breach is unlikely to result
   in a risk. Where notification is not made within 72 hours, give the reasons for
   the delay (Art. 33(1)). The notification carries the Art. 33(3) content:
   nature of the breach; contact point; likely consequences; measures taken or
   proposed.
4. **Notify data subjects** — without undue delay where the breach is likely to
   result in a high risk, in clear and plain language, with the Art. 34(2)
   content and the advice of the supervisory authority where applicable; the
   Art. 34(3) exceptions apply only where the data was rendered unintelligible
   (e.g. strong encryption), subsequent measures remove the high risk, or the
   notification would involve disproportionate effort (then a public
   communication).
5. **Record the breach** — make an entry in the live breach register
   (operator-controlled store outside the repository;
   [breach-register.md](breach-register.md) is the template) for **every** breach,
   whether or not it was notified, covering the facts, its effects and the
   remedial action taken (Art. 33(5)).
6. **Review and remediate** — fix the root cause, update this procedure or the
   runbooks, and note the follow-up actions in the register.

## Timelines

- **t0** — awareness of the breach (start of the 72-hour clock).
- **≤ 72 hours** — notification to the supervisory authority where required.
- **Without undue delay** — notification to data subjects where high risk.
- **On closing** — the register entry is completed and retained.

## Notification templates

- `TODO(operator/legal)`: supervisory-authority notification template (Art. 33(3)
  fields).
- `TODO(operator/legal)`: data-subject notification template (Art. 34(2) fields)
  and a public-notice template for the disproportionate-effort case.
