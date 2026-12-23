---
title: Talos Cloud — The European Cloud SaaS
description: An EU-sovereign, open-source cloud. One account for identity, websites, git hosting, files, mail and office — hosted in Europe and yours to audit.
badge: Built in Europe
status: In development
headline: Talos Cloud — The European Cloud SaaS
intro: One account for everything you need to work. Email, a website, git
  hosting and a complete office suite, hosted in Europe and built entirely on
  open source.
primaryCta:
  label: See what you get
  href: "#suite"
secondaryCta:
  label: Why Talos Cloud
  href: "#commitments"
stack:
  - name: Kubernetes
  - name: Nextcloud
  - name: Forgejo
  - name: Keycloak
  - name: Traefik
  - name: Garage
assurances:
  - text: Hosted in Europe
  - text: Privacy by design
  - text: Open source, front to back
  - text: Auditable end to end
stats:
  - value: 100%
    label: open source
  - value: "1"
    label: account for everything
  - value: "6"
    label: apps at launch
  - value: "0"
    label: foreign jurisdiction
tester:
  label: Tester sign-up
  heading: Sign up as a tester to use Talos Cloud for free while testing
  intro: Leave your email address and we will let you know as soon as the
    testing phase opens.
  fieldLabel: Your email address
  button: Sign up as a tester
  success: Thanks — you are on the tester list. We will notify you when the testing phase starts.
  unsubscribed: You have been removed from the tester list.
  consent: Please agree to the Privacy Notice and to receiving the tester email.
  invalid: That does not look like an email address. Try again.
  unavailable: We could not save your sign-up just now. Try again in a moment.
suite:
  label: The Talos Cloud suite
  heading: Your European cloud
  intro: Every app signs in through one identity, so a person who signs in once
    moves between them without a second password.
  products:
    - name: Talos Cloud Identity
      status: At launch
      live: true
      summary: Single sign-on across every service. Sign in once, and every app
        already knows who you are.
      variant: identity
      accent: info
    - name: Talos Cloud Sites
      status: At launch
      live: true
      summary: A website at your own address, edited in the browser and served
        from the same account.
      variant: web
      accent: secondary
    - name: Talos Cloud Git
      status: At launch
      live: true
      summary: Repositories, review and CI, held on infrastructure you can point
        at and read.
      variant: git
      accent: accent
    - name: Talos Cloud Drive
      status: At launch
      live: true
      summary: Files and sync that stay in Europe, with sharing that answers to
        you rather than to an advertiser.
      variant: files
      accent: success
    - name: Talos Cloud Mail
      status: At launch
      live: true
      summary: Email and calendar on the same account and the same domain as
        everything else.
      variant: mail
      accent: primary
    - name: Talos Cloud Office
      status: At launch
      live: true
      summary: Documents, spreadsheets and presentations that open the formats
        you already use.
      variant: office
      accent: warning
    - name: Coolify
      status: Later
      live: false
      summary: Deploy and run your own applications from the same platform.
      variant: deploy
      accent: secondary
    - name: OpenBao
      status: Later
      live: false
      summary: Secrets management for everything you build and run.
      variant: secrets
      accent: info
audience:
  label: Who is it for
  heading: One platform, two shapes
  intro: One person on their own, or a group that holds its people together.
  cards:
    - name: Individuals
      summary: A single account, and every tool underneath it. Your own address,
        your own files, your own mail — nothing shared unless you choose to.
      variant: one
    - name: Families, businesses & organisations
      summary: A place to hold your people. Members and their roles, shared
        websites and repositories, kept apart from every other group.
      variant: group
migration:
  label: Start in minutes
  heading: Move at your own pace
  intro: Nothing forces a cutover on day one, and nothing is lost along the way.
  steps:
    - step: "01"
      name: Connect
      summary: Point Talos Cloud at the account you use today.
    - step: "02"
      name: Import
      summary: Bring your mail, calendars and files across.
    - step: "03"
      name: Keep working
      summary: Run both side by side until you are ready to switch.
  promise:
    heading: Our promise
    points:
      - text: No forced cutover on day one
      - text: No downtime
      - text: No lost files or history
    closing: Switching is reversible. You stay in control of your data
      throughout.
compare:
  label: Compare
  heading: Talos Cloud, Google Workspace, Microsoft 365
  intro: The differences are structural, not cosmetic.
  rows:
    - feature: Infrastructure jurisdiction
      talos-cloud: European
      google: US
      microsoft: US
    - feature: Source code
      talos-cloud: Open, auditable
      google: Proprietary
      microsoft: Proprietary
    - feature: Where data is held
      talos-cloud: Europe
      google: Global
      microsoft: Global
    - feature: US CLOUD Act exposure
      talos-cloud: None
      google: Exposed
      microsoft: Exposed
    - feature: Signing out across apps
      talos-cloud: One action, most apps
      google: Per app
      microsoft: Per app
    - feature: Leaving with your data
      talos-cloud: Export any time
      google: Vendor tooling
      microsoft: Vendor tooling
commitments:
  label: Our commitments
  heading: Built on trust, not surveillance
  intro: While others profit from your data, we protect it. Talos Cloud is designed
    around privacy, security and user sovereignty.
  points:
    - text: Your data stays in Europe.
    - text: Privacy and data protection by design — see the privacy notice at /privacy.
    - text: Every service is open source, and open to audit.
    - text: No vendor lock-in — export anything, any time.
    - text: No third-party tracking, no profiling, no adverts.
    - text: Transparent about what we run, and why.
faq:
  heading: Frequently asked questions
  items:
    - question: What is Talos Cloud?
      answer: Talos Cloud is a European cloud platform. One account gives a person or
        an organisation identity, a website, git hosting and a full office suite,
        all running on European infrastructure, under European law.
    - question: What do I get with one account?
      answer: Single sign-on across every app, a website at your own address,
        repositories with review and CI, files and sync, email and calendar, and
        documents, spreadsheets and presentations.
    - question: How hard is it to move from Google Workspace or Microsoft 365?
      answer: You connect the account you use today, import your mail, calendars
        and files, and then run both side by side for as long as you need. There
        is no forced cutover.
    - question: Where is my data stored, and why does jurisdiction matter?
      answer: In Europe, under European law. Jurisdiction decides who can compel
        access to your data, which is why it is the first question we answer
        rather than the last.
    - question: How does Talos Cloud handle privacy and data protection?
      answer: Privacy by design — data minimisation, export and deletion are part of
        how the platform works. See the privacy notice at /privacy and the terms at
        /terms; the compliance records are published as drafts pending legal review.
    - question: Can I use my own domain?
      answer: Not yet. Sites answer at your own address on the platform's domain today; a
        domain of your own is planned for after launch.
    - question: Can I share files with people outside Talos Cloud?
      answer: Sharing is part of the plan — explicit, scoped and revocable, and it
        works for people who do not have an account.
    - question: When can I start using Talos Cloud?
      answer: Talos Cloud is in development. The site you are reading will say so until
        it is not, and we would rather under-promise than publish a date we then
        move.
footerTagline: Talos Cloud — The European Cloud SaaS
footerNote: Built in Europe on free software.
---
