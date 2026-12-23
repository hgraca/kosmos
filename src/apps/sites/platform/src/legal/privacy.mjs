// Privacy notice content (Art. 13). Values mirror docs/legal/ and the
// compliance profile's seeded example; operator/legal confirmation is pending.
import { PRIVACY_CONTACT, CONTROLLER_CONTACT } from './contact.mjs';

export const PRIVACY_VERSION = '2026-12-18';
export const PRIVACY_LAST_UPDATED = '18 December 2026';

export const PRIVACY_SECTIONS = [
  {
    heading: 'Who we are',
    paragraphs: [
      `The controller is Talos Cloud B.V., Keizersgracht 123, 1015 CJ Amsterdam, Nederland (${CONTROLLER_CONTACT}). For privacy and data-subject requests contact ${PRIVACY_CONTACT}.`,
      'No Data Protection Officer is designated: Talos Cloud is not a public authority and does not carry out large-scale systematic monitoring or large-scale processing of special-category data. Privacy requests reach the contact above.',
    ],
  },
  {
    heading: 'What we process and why',
    paragraphs: [
      'We process account and identity data (your issued Talos Cloud address, recovery email address, name, groups, password and optional second factor) to create and sign you in, and to run the service.',
      'We process what you store and share in the drive and collaboration apps, mail, the git forge and your websites and CMS in order to provide those services.',
      'We process tester sign-up email addresses to send the tester confirmation. We process security and audit logs (sign-in and administration events, deletion/export request actions, operational logs) to keep the service secure and to demonstrate compliance.',
    ],
  },
  {
    heading: 'Lawful bases',
    paragraphs: [
      'The core service (account, drive, collaboration, mail, forge, websites) is processed under the contract with you (Art. 6(1)(b) GDPR).',
      'The tester sign-up list rests on your consent (Art. 6(1)(a)); you can withdraw it by unsubscribing.',
      'Security and audit logs and backups rest on our legitimate interest in protecting the service and its users (Art. 6(1)(f)). The full legitimate-interest assessments are recorded in the controller records.',
    ],
  },
  {
    heading: 'Providing your data (Art. 13(2)(e))',
    paragraphs: [
      'Creating an account requires a name, the issued login address (suggested from your name and editable before submission), a recovery email address and a password. That provision is a contractual requirement to enter and keep the service contract; without it the account cannot be created or provided.',
    ],
  },
  {
    heading: 'Recipients and transfers',
    paragraphs: [
      'The service runs on self-hosted software (Keycloak, Nextcloud, Garage, Forgejo, Euro-Office, Whiteboard, Talk, PostgreSQL, Valkey) on infrastructure in the European Economic Area; the hosting provider role is pending operator confirmation. Member-added mail accounts connect to the provider the member chooses.',
      'No analytics, tracking, advertising or third-party cookies or scripts are used, and no page loads an external origin. Decap CMS is served from our own assets.',
    ],
  },
  {
    heading: 'How long we keep it',
    paragraphs: [
      'Account data is kept while the account exists and removed 24 hours after a confirmed removal request across the services (with the documented residual limitations for Nextcloud audit/shared records and the operator path for protected accounts).',
      'Export archives last 24 hours. Backups are kept 30 days, tester sign-ups 12 months, deletion tombstones 30 days, Keycloak events 90 days and the portal audit record 12 months (proposed defaults pending operator confirmation). Nextcloud shared/audit residuals are removed by the recipient/administrator or documented as a limitation.',
    ],
  },
  {
    heading: 'Your rights',
    paragraphs: [
      `You have the right to access your data, to rectify it, to erase it, to restrict or object to processing, and to data portability (Art. 15–22 GDPR). You can download your data at /account/export and remove your account at /account/deletion; for any right write to ${PRIVACY_CONTACT}.`,
      'You have the right to lodge a complaint with the supervisory authority: Autoriteit Persoonsgegevens, Postbus 93374, 2509 AJ Den Haag, https://www.autoriteitpersoonsgegevens.nl (Art. 13(2)(d), Art. 77).',
    ],
  },
  {
    heading: 'No automated decisions or data from elsewhere',
    paragraphs: [
      'We make no automated decisions about you and carry out no profiling (Art. 22). We do not obtain your data from third parties; the data comes from you (and, for the issued login, is suggested from your name).',
      'We may update this notice and will publish the current version here.',
    ],
  },
];
