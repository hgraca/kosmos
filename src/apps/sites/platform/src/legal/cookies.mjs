// Every cookie the platform's own domains set, with its purpose and lifetime.
export const COOKIE_STATEMENT =
  'No analytics, tracking, advertising or third-party cookies are used; Kosmos sets only first-party strictly necessary and functional preference cookies.';

export const COOKIES = [
  {
    name: 'kosmos_cms',
    provider: 'Kosmos portal (kosmos.local)',
    purpose: 'Signed session for the portal, account pages and CMS',
    lifetime: '8 hours (capped by the 30-minute realm idle)',
    category: 'Strictly necessary',
    consent: 'No',
  },
  {
    name: 'kosmos_cms_state',
    provider: 'Kosmos portal (kosmos.local)',
    purpose: 'OIDC state for the CMS sign-in flow',
    lifetime: '10 minutes',
    category: 'Strictly necessary',
    consent: 'No',
  },
  {
    name: 'kosmos_login_state_*',
    provider: 'Kosmos portal (kosmos.local)',
    purpose: 'OIDC state for the portal sign-in and second-factor flow',
    lifetime: '10 minutes',
    category: 'Strictly necessary',
    consent: 'No',
  },
  {
    name: 'kosmos_cms_<ref>, kosmos_cms_<ref>_state',
    provider: 'Kosmos preview instance (<branch>.kosmos.local)',
    purpose: 'Session and OIDC state on a branch preview, where PLATFORM_REF is not HEAD',
    lifetime: '8 hours / 10 minutes (capped by the 30-minute realm idle)',
    category: 'Strictly necessary',
    consent: 'No',
  },
  {
    name: 'kosmos-theme',
    provider: 'Kosmos design system (all Kosmos hosts)',
    purpose: 'Stores the chosen visual variant and light/dark preference',
    lifetime: '1 year',
    category: 'Functional preference',
    consent: 'No',
  },
  {
    name: '_oauth2_proxy / _traefik_oauth2',
    provider: 'oauth2-proxy (admin surfaces)',
    purpose: 'SSO session for the Traefik dashboard and Garage console',
    lifetime: '30 minutes (refreshed while active)',
    category: 'Strictly necessary',
    consent: 'No',
  },
  {
    name: 'AUTH_SESSION_ID, KEYCLOAK_IDENTITY, KEYCLOAK_SESSION',
    provider: 'Keycloak (auth.kosmos.local)',
    purpose: 'Sign-in and single sign-on session',
    lifetime: 'Idle 30 minutes',
    category: 'Strictly necessary',
    consent: 'No',
  },
  {
    name: 'Nextcloud session cookie',
    provider: 'Nextcloud (cloud.kosmos.local)',
    purpose: 'Drive session',
    lifetime: 'Nextcloud session lifetime',
    category: 'Strictly necessary',
    consent: 'No',
  },
  {
    name: 'Forgejo session cookie',
    provider: 'Forgejo (git.kosmos.local)',
    purpose: 'Forge session after OIDC sign-in',
    lifetime: 'Forgejo session lifetime',
    category: 'Strictly necessary',
    consent: 'No',
  },
];
