# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users

Privacy-conscious individuals and families come first: people who want one
account for mail, files, office and a website without handing their whole digital
life to a hyperscaler. They are not necessarily technical, but they choose on
jurisdiction, cost and trust rather than on features.

Organisations — companies and teams — are the second audience, arriving once the
personal product is proven. Their needs are real and recorded below, but they do
not drive first-launch decisions.

## Product Purpose

Talos Cloud is a European cloud: one account reaching identity, websites, git hosting,
files, mail, calendar and office documents. It exists so a person can move their
digital life onto infrastructure under European law without losing the
convenience of one sign-on across every app.

Success at launch is one person signing up, moving their mail and files across,
and never meeting a second password.

## Positioning

One identity across self-hosted open-source applications, operated as a service.
The mechanism a neighbouring product could not truthfully copy: every app signs
in through one identity provider, so signing in once reaches everything and
signing out once ends every session the platform can reach.

The claim around that mechanism is jurisdiction — where data is held and who can
compel it — not who owns the hardware.

## Operating Context

People reach Talos Cloud from a browser and from phone clients for mail, calendar and
files; sign-up and administration happen on the web. They arrive comparing it to
Google Workspace and Microsoft 365, and they judge it on data location, exit
terms and whether the tools are open source — not on feature parity. People who
develop on the platform meet the same account in git hosting and in the site CMS.

## Capabilities and Constraints

At launch one account provides single sign-on, a website at the person's own
address, git hosting, and Nextcloud (drive, euro-office, mail, calendar). Later:
Coolify for deploying applications and OpenBao for secrets. Organisations get
their own members and roles, kept apart from every other organisation. Every
service is open source.

- **Open decision — hosting.** Launch runs on European infrastructure rented from
  a provider, not servers Talos Cloud owns. Product copy states jurisdiction, never
  ownership.
- **Open decision — pricing.** Undecided. No surface may publish a price.
- There is no plugin ecosystem, and none is planned.

## Brand Commitments

The tagline is **"Talos — The European Cloud"** and is binding. The wordmark is **Talos**;
the product name is Talos Cloud and the platform's own organisation is `talos-cloud`.

Voice: plain, factual, European, unsentimental. Claims must be defensible in
public; under-promising beats a date that then moves.

Calls to action, in order: create an account (live on the development cluster),
then a `mailto:` to talk to us, then a news subscription.

## Evidence on Hand

No customers, logos, testimonials, benchmarks or press exist. None may be
fabricated.

The product demonstrates itself in development: one cluster running identity,
sites, git hosting and Nextcloud. The real stack is Kubernetes (k3d locally),
Keycloak, Forgejo, Nextcloud, Traefik and Garage — all named on the site as what
it is built on.

## Product Principles

1. **One product.** An extra login, a repeated consent screen or a visual seam is
   a defect to remove, not a quirk to document.
2. **No unused doors.** Expose a route, host or service only when something
   consumes it.
3. **Jurisdiction, not rhetoric.** Say where data is and who can compel it — not
   whose hardware it happens to sit on.
4. **Open by default.** Every service is open source and the configuration is
   readable.
5. **Under-promise.** A claim that cannot be defended publicly does not ship.

## Accessibility & Inclusion

WCAG 2.2 AA is the floor for every surface: body text, interactive controls, form
labels, errors and focus indicators, in both light and dark mode. Copy is written
in plain language for people who are not infrastructure engineers.
