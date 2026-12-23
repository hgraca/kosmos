# DPIA screening (Art. 35)

> **Status:** DRAFT — pending legal review.
> **Recorded decision:** `DPIA niet vereist` — part of
> `talos-cloud-core.compliance_profile.lawful_basis_dpia_signoff` (**seeded example,
> operator confirmation pending**).

Art. 35(1) requires a Data Protection Impact Assessment where a processing
operation is likely to result in a high risk to the rights and freedoms of
natural persons, in particular when it uses new technologies and takes account
of the nature, scope, context and purposes of the processing. Art. 35(3) names
the triggers to screen against:

- **(a)** systematic and extensive evaluation of personal aspects based on
  automated processing, including profiling, and on which decisions are based
  that produce legal effects or similarly significantly affect the person;
- **(b)** processing on a large scale of special-category data (Art. 9) or data
  on criminal convictions and offences (Art. 10);
- **(c)** systematic monitoring of a publicly accessible area on a large scale.

## Screening per activity

| Activity ([ropa.md](ropa.md))          | (a) Evaluation / automated decisions                         | (b) Large-scale special / criminal data                                                                                                                       | (c) Monitored public area | Conclusion                                               |
| -------------------------------------- | ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------- | -------------------------------------------------------- |
| 1. Identity and authentication         | No — authentication and group membership only                | No — Access and group data; no special categories collected for the purpose                                                                                   | No                        | No full DPIA required                                    |
| 2. Portal sign-up and sessions         | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 3. Drive and collaboration             | No — storage and groupware, no profiling                     | No — member content may contain special categories, but the controller stores it at the member's direction, not processed at large scale for its own purposes | No                        | No full DPIA required; document the member-content point |
| 4. Mail                                | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 5. Git forge                           | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 6. Member websites and CMS             | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 7. Tester sign-up list                 | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 8. Backups and restores                | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 9. Security and audit logs             | No — security logging, no profiling or automated decisions   | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 10. Deletion and export request queues | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 11. Operator compliance profile        | No                                                           | No                                                                                                                                                            | No                        | No full DPIA required                                    |
| 12. Page-view usage statistics         | No — aggregate counts and daily visitor hashes, no profiling | No — no special categories; no stored IP, no cross-day identifier                                                                                             | No                        | No full DPIA required                                    |

## Art. 35(1) high-risk screening beyond the Art. 35(3) examples

The Art. 35(3) examples do not exhaust the Art. 35(1) high-risk test. The
activities were also screened against the established high-risk criteria (EDPB
Guidelines WP248 rev.01) and against the supervisory authority's list
(Art. 35(4)–(5)):

| Criterion                                                            | Applies?                             | Reasoning                                                                                                                                                              |
| -------------------------------------------------------------------- | ------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Evaluation or scoring, including profiling and predicting            | No                                   | No profiling, scoring or prediction; no behavioural analytics or tracking                                                                                              |
| Automated decision-making with legal or similarly significant effect | No                                   | No Art. 22 decisions                                                                                                                                                   |
| Systematic monitoring                                                | No                                   | No behavioural tracking or public-area monitoring; only first-party aggregate usage counts (activity 12)                                                               |
| Sensitive data or data of a highly personal nature                   | No for the controller's own purposes | Members may store special-category content in their own apps at their direction; the controller does not process it at scale for its own purposes (see Member content) |
| Data processed on a large scale                                      | No                                   | Early-stage self-hosted service; no large-scale systematic processing — confirm volumes with operator                                                                  |
| Matching or combining datasets                                       | No                                   | No combination across sources beyond the single account identity                                                                                                       |
| Data concerning vulnerable data subjects                             | No targeted processing; no age gate  | No processing directed at children or vulnerable groups; the Terms checkbox states a minimum age but no age verification exists today (`TODO(operator/legal)`)         |
| Innovative use or new technological or organisational solution       | No                                   | Standard self-hosted components (Keycloak, Nextcloud, Forgejo, Garage, Euro-Office); no biometrics or AI                                                               |
| Preventing data subjects from exercising a right or using a service  | No                                   | Account export and removal self-service are available; the admin/token-account operator path is recorded in the DSAR procedure                                         |
| Supervisory-authority list (Art. 35(4)–(5))                          | `TODO(operator/legal)`               | Confirm the current Dutch AP list of processing operations requiring a DPIA and record the check; no matching operation is known to engineering                        |

Age gate: sign-up only requires the Terms checkbox; no age verification exists
today — `TODO(operator/legal)` confirm how the Terms minimum-age statement is
presented and whether any age assurance is required.

## No automated decision-making or profiling

Talos Cloud makes no decisions about members based solely on automated processing
(Art. 22) and carries out no profiling or behavioural monitoring. No third-party
analytics or tracking scripts run. First-party cookieless usage statistics
(activity 12 in [ropa.md](ropa.md)) count page views per host and path with a
daily-rotated visitor hash and no stored IP.

## Member content

Members may store special-category data in their drive, mail, calendar, contacts
or other apps. That content is stored and transmitted at the member's direction
under the contract (Art. 6(1)(b)); it is not processed by the controller for its
own purposes or at large scale. `TODO(operator/legal)` confirm that this reading
holds and that no Member State law requires a DPIA.

## Sign-off

- **Screened by:** engineering, 2026-12-18.
- **Conclusion (engineering screening):** no processing activity triggers Art.
  35(3) or the Art. 35(1) high-risk criteria screened above, and none is known to
  appear on the supervisory authority's list; a full DPIA is not required at this
  stage, **subject to the qualified legal confirmation below**. Re-screen when a
  new processing activity, new category of data or large-scale monitoring is
  introduced.
- **Qualified legal confirmation required:** `TODO(operator/legal)` — a qualified
  adviser must confirm the screening, including the applicable
  supervisory-authority list, before it is relied on; record name, role and date.
