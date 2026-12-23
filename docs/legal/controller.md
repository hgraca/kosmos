# Controller, DPO and representative record

> **Status:** DRAFT — pending legal review.
> **Source:** `talos-cloud-core.compliance_profile` (singleton row `id = 1`, edited at
> `/backoffice/compliance`). Values quoted are the seeded Dutch examples and are
> marked **operator confirmation pending**.

## Controller (Art. 4(7), 24)

| Field                      | Recorded value                                                                     | State                         |
| -------------------------- | ---------------------------------------------------------------------------------- | ----------------------------- |
| Legal name and address     | `Talos Cloud B.V., Keizersgracht 123, 1015 CJ Amsterdam, Nederland`                     | operator confirmation pending |
| Contact                    | `hallo@talos-cloud.eu`                                                                  | operator confirmation pending |
| Privacy / DSAR contact     | `privacy@talos-cloud.eu, beheerd door de ops-mailbox; mailto:-link op /privacy`         | operator confirmation pending |
| Jurisdiction and languages | `Nederlands recht; geen Duitse §5 DDG-impressum; pagina's in Nederlands en Engels` | operator confirmation pending |

- The identity above feeds the planned `/privacy`, `/imprint` and `/terms` pages
  (S2 — not published yet) and the permission notices. The privacy contact value
  above is the seeded string verbatim; it means the `privacy@talos-cloud.eu` mailbox,
  monitored by the ops mailbox, to be linked from `/privacy` once S2 lands.
- `TODO(operator)`: replace the seeded example identity, address and contacts with
  the real ones before any real processing; `privacy@` must be a monitored mailbox.
- `TODO(operator)`: confirm the language(s) the legal pages are published in.

## Supervisory authority (Art. 77)

| Field     | Recorded value                                                                                            | State                         |
| --------- | --------------------------------------------------------------------------------------------------------- | ----------------------------- |
| Authority | `Autoriteit Persoonsgegevens, Postbus 93374, 2509 AJ Den Haag, https://www.autoriteitpersoonsgegevens.nl` | operator confirmation pending |

Used as the Art. 13(2)(d) complaint pointer in the privacy notice (S2 Task 1).

## EU representative (Art. 27)

- Decision: `Gevestigd in Nederland — geen EU-vertegenwoordiger (Art. 27) nodig`
  (**operator confirmation pending**).
- Art. 27 only requires a representative where the controller is not established
  in the Union; confirm the establishment before relying on this.
- `TODO(operator)`: if the controller is not established in the EU, name the
  representative's address and add it to the privacy notice.

## Data Protection Officer (Art. 37)

- Decision: `Geen FG vereist; privacyverzoeken naar privacy@talos-cloud.eu`
  (**operator confirmation pending**).
- Art. 37(1) screening (engineering reading, for counsel to confirm): Talos Cloud is
  not a public authority and does not carry out large-scale systematic monitoring
  of data subjects or large-scale processing of special-category or criminal
  data. No DPO is designated; the privacy contact handles requests. If a DPO is
  appointed later, record the name and contact here and in the privacy notice.
- `TODO(operator/legal)`: confirm the screening conclusion.

## Imprint fields

- Recorded: `B.V., KVK 12345678, btw NL123456789B01, vertegenwoordigd door Jan Jansen, +31 20 123 4567`
  (**seeded example — operator confirmation pending**).
- Consumed by `/imprint` (S2 Task 3). Per the recorded jurisdiction the German §5
  DDG imprint does not apply; the Netherlands requires identification of the
  operator, which these fields supply.
- `TODO(operator)`: the KVK number, VAT number, representative and phone look like
  examples; replace them with the real registration data.

## Jurisdiction and languages

- Recorded: `Nederlands recht; geen Duitse §5 DDG-impressum; pagina's in Nederlands en Engels`
  (**operator confirmation pending**).
- Confirm the governing law named in the terms (S2 Task 4) and the languages of the
  legal pages.

## Legal reviewer and timing

- Recorded: `In-house jurist / advocatenkantoor X; controle vóór eerste echte aanmelding`
  (**operator confirmation pending**).
- Every document in this directory stays `DRAFT — pending legal review` until a
  qualified adviser signs off; record reviewer, date and scope here when that
  happens.

## Hosting location and launch scope

- Recorded: `Productie bij Leaseweb Amsterdam (NL/EEA); publieke testerlancering`
  (**operator confirmation pending**).
- The sign-up terms state that data is stored and processed in the EEA
  (`src/apps/sites/platform/src/pages/signup.astro`); confirm the hosting
  arrangement matches before publication.
- `TODO(operator)`: name the hosting provider's role and DPA status in
  [processors-and-transfers.md](processors-and-transfers.md).

## Lawful basis and DPIA sign-off

- Recorded: `Akkoord: overeenkomst voor kern, toestemming voor testerlijst, gerechtvaardigd belang voor auditlogs; DPIA niet vereist`
  (**operator confirmation pending**).
- See [lawful-bases.md](lawful-bases.md) and [dpia-screening.md](dpia-screening.md)
  for the detail that a sign-off covers.
