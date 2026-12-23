# Lawful-basis register (Art. 6)

> **Status:** DRAFT — pending legal review.
> **Source:** the controller's decision is recorded in
> `talos-cloud-core.compliance_profile.lawful_basis_dpia_signoff` (**seeded example,
> operator confirmation pending**): `Akkoord: overeenkomst voor kern, toestemming
voor testerlijst, gerechtvaardigd belang voor auditlogs; DPIA niet vereist`.

## Mapping

| Activity (see [ropa.md](ropa.md))      | Lawful basis                                        | Notes                                                                                                          |
| -------------------------------------- | --------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| 1. Identity and authentication         | Art. 6(1)(b) contract                               | Account and SSO are the service contracted for.                                                                |
| 2. Portal sign-up and sessions         | Art. 6(1)(b) contract                               | Pre-contract steps at the person's request and performance.                                                    |
| 3. Drive and collaboration             | Art. 6(1)(b) contract                               | Member content stored and shared at their direction.                                                           |
| 4. Mail                                | Art. 6(1)(b) contract                               | Member mailbox and service notices; tester mail under activity 7.                                              |
| 5. Git forge                           | Art. 6(1)(b) contract                               | Repositories and organisations are the service.                                                                |
| 6. Member websites and CMS             | Art. 6(1)(b) contract                               | Site hosting and editing are the service.                                                                      |
| 7. Tester sign-up list                 | Art. 6(1)(a) consent (Art. 7)                       | Separate purpose; consent control, proof and unsubscribe are not implemented yet — S3 Task 4 (gap, see below). |
| 8. Backups and restores                | Art. 6(1)(f) legitimate interest                    | Continuity and security; assessment B below.                                                                   |
| 9. Security and audit logs             | Art. 6(1)(f) legitimate interest                    | Security monitoring and accountability; assessment A below.                                                    |
| 10. Deletion and export request queues | Art. 6(1)(b) contract + Art. 6(1)(f) for the record | Handling under contract; the record is assessment D; counsel may prefer Art. 6(1)(c).                          |
| 11. Operator compliance profile        | Art. 6(1)(f) legitimate interest                    | Operating the service compliantly; assessment C below.                                                         |
| 12. Page-view usage statistics         | Art. 6(1)(f) legitimate interest                    | Operating and improving the service; assessment E below.                                                       |

## What is not the lawful basis

- **OIDC consent screen:** the Keycloak consent screen is deliberately disabled
  (`consentRequired: false`, `display.on.consent.screen: false`). The OIDC scope
  grant is not the Art. 13 transparency notice and is not the lawful basis for
  the core service; the basis is Art. 6(1)(b).
- **Terms acceptance:** accepting the Terms of Service is a contract-formation
  event; it is **not** Art. 7(1) consent. Art. 7(1) applies to the tester-list
  consent in activity 7. The sign-up currently only validates the checkbox — no
  version or timestamp is persisted (S3 Task 2 adds the Keycloak attributes), so
  no evidence record exists yet.
- **No cookie banner:** only first-party strictly necessary or functional
  preference cookies are used; no advertising, tracking or third-party cookies.
  Page-view statistics are first-party and cookieless (no client-side script, no
  IP stored, daily-rotated visitor hash), so no consent banner is needed; the
  lawful basis is legitimate interest (activity 12). No analytics scripts or
  third-party requests remain: the Decap CMS bundle is vendored locally since
  S8, as recorded in [processors-and-transfers.md](processors-and-transfers.md).

## Legitimate-interest assessment (Art. 6(1)(f))

### A. Security and audit logs (activities 9)

1. **Interest:** protect the platform, its members and their data against
   unauthorised access, abuse and breaches; demonstrate accountability (Art. 5(2)).
2. **Necessity:** authentication/admin events in Keycloak, the portal audit
   record for sensitive actions (deletion, export, rectification) and operational
   logs are the minimum needed to detect and investigate incidents; no marketing
   or behavioural profiling is involved.
3. **Balancing:** the logging is limited to technical identifiers (login,
   subject, action, timestamp, outcome), stays inside the cluster, is accessible
   only to platform operators, and is retained for 90 days (Keycloak events) or
   12 months (portal audit record) before deletion (S6). Data subjects have a
   contract relationship with the service and may object; the record supports the
   security of their own data.
4. **Conclusion:** legitimate interest is an appropriate basis for activities 9;
   `TODO(operator/legal)` confirm the assessment and the retention periods.

### B. Backups and restores (activity 8)

1. **Interest:** continuity of the service and recovery of members' data after
   failure or loss.
2. **Necessity:** the four stores a rebuild cannot recreate (databases, forge,
   drive, garage) are copied for disaster recovery; no backup is used for another
   purpose.
3. **Balancing:** backups are written on the host only, one run at a time, and
   will be access-restricted (S7 Task 3); retention is 30 days (S6 Task 1). A
   deleted member's data persists in a backup until rotation and is not restored
   without re-running erasure (S4 Task 4).
4. **Conclusion:** legitimate interest is an appropriate basis for backups;
   `TODO(operator/legal)` confirm.

### C. Operator compliance profile (activity 11)

1. **Interest:** keeping the controller's legal identity and compliance decisions
   in one recordable place (Art. 30 accountability).
2. **Necessity:** the eleven inputs feed the registers and legal pages; only
   business contact details are held.
3. **Balancing:** accessible only to members of `talos-cloud-admins`; no data subject
   is monitored.
4. **Conclusion:** legitimate interest; `TODO(operator/legal)` confirm, or
   Art. 6(1)(c) if a legal obligation to maintain the record is preferred.

### D. Deletion and export request record (activity 10)

1. **Interest:** demonstrating that a data subject request was handled (Art. 5(2),
   12(3)) and preventing a deleted account's address or slug from being recreated
   while the record is needed.
2. **Necessity:** only a request reference, status, timestamps and — until the
   tombstone expires — a hashed identifier are kept; the request payload and the
   archive are deleted after 24 hours; the tombstone after 30 days (S4 Task 3,
   S6 Task 4). The archive is deleted after a one-time download or 24 hours.
3. **Balancing:** the record stays on the shared volume, accessible only to the
   portal/seeder and the operator; nothing beyond the request state is kept; the
   impact on the data subject is minimal and the record expires.
4. **Conclusion:** legitimate interest for the accountability record; handling the
   request itself runs under the contract. Counsel may prefer Art. 6(1)(c) where
   keeping the record evidences compliance with a legal obligation;
   `TODO(operator/legal)` confirm.

### E. Page-view usage statistics (activity 12)

1. **Interest:** knowing which pages and applications are used to operate,
   secure and improve the platform.
2. **Necessity:** counts per host and path per day, with a daily-rotated visitor
   hash for distinct counts; no IP address, no cookie, no tracking script and no
   cross-site profile are stored. Signed-in views are attributed to the member
   login so the operator can see which surfaces members use.
3. **Balancing:** readable only by `talos-cloud-admins`; raw views and visitor hashes
   are deleted after 30 days; aggregate rollups, plus per-member daily counts
   keyed by login in `usage_daily`, remain for the report until account deletion
   erases them (requesting deletion erases the member's rows and later views
   stay anonymous); visitors cannot be identified across days; the processing is
   confined to the member's own platform. Data subjects have a contract
   relationship with the service and may object; the statistics support the
   service they use.
4. **Conclusion:** legitimate interest is an appropriate basis for activity 12;
   `TODO(operator/legal)` confirm.

## Consent record (Art. 7(1)) — tester list

**Current state — gap.** The tester form collects only an email address today:
there is no consent control, no privacy-notice link, no stored consent
timestamp/version and no unsubscribe mechanism (`tester_signups` holds `email`,
`created_at`, `notified_at`, `claimed_at`). S3 Task 4 adds them (explicit consent
control, proof, unsubscribe link that removes the row).

- Until S3 Task 4 lands, the tester list cannot rely on a demonstrated Art. 7(1)
  consent record; `TODO(operator/legal)`: decide whether to pause the tester form
  meanwhile or adopt another documented basis, and record the decision here.
- Target record once S3 Task 4 lands: explicit consent on the form with the
  privacy notice linked, proof (address, consent timestamp/version) stored, and
  withdrawal as easy as consent (unsubscribe removes the row, S3 Task 4 / S4
  Task 1); the confirmation mail states what was subscribed and how to withdraw.

## Operator / legal sign-off

- Recorded: `Akkoord: overeenkomst voor kern, toestemming voor testerlijst,
gerechtvaardigd belang voor auditlogs; DPIA niet vereist` — **seeded example,
  operator confirmation pending**.
- `TODO(operator/legal)`: confirm each basis and the legitimate-interest
  assessments above; record reviewer and date here.
