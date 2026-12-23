// Deployment-configurable contact channels. The same lookup is used by the
// Astro build and the Node server so display and delivery cannot disagree.
const viteEnv = import.meta.env || {};
const procEnv = (typeof process !== 'undefined' && process.env) || {};

export const PRIVACY_CONTACT =
  viteEnv.PUBLIC_PRIVACY_CONTACT || procEnv.PUBLIC_PRIVACY_CONTACT || 'privacy@talos-cloud.eu';
export const CONTROLLER_CONTACT =
  viteEnv.PUBLIC_CONTROLLER_CONTACT || procEnv.PUBLIC_CONTROLLER_CONTACT || 'hallo@talos-cloud.eu';
