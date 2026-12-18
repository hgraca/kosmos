// Deployment-configurable contact channels (Vite PUBLIC_* env at build time).
const env = import.meta.env || {};

export const PRIVACY_CONTACT = env.PUBLIC_PRIVACY_CONTACT || 'privacy@kosmos.nl';
export const CONTROLLER_CONTACT = env.PUBLIC_CONTROLLER_CONTACT || 'hallo@kosmos.nl';
