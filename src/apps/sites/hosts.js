// The hosts that answer with the platform's own site.
//
// `kosmos.local` and `www.kosmos.local` on the shared instance; a branch's
// instance answers on its own hosts, which is why the list is configuration
// rather than a literal: the same image runs both.
const DEFAULT_DOMAIN = 'kosmos.local';

function platformHosts(value, domain = DEFAULT_DOMAIN) {
  const hosts = String(value || '')
    .split(',')
    .map((host) => host.trim().toLowerCase())
    .filter(Boolean);
  if (hosts.length === 0) return new Set([domain, `www.${domain}`]);
  return new Set(hosts);
}

// The domain an instance's cookies belong to: its own host, without the `www.`
// alias. A branch instance's session then stays off the shared one instead of
// overwriting its nonce.
function platformScope(hosts, domain = DEFAULT_DOMAIN) {
  const list = [...hosts];
  return list.find((host) => !host.startsWith('www.')) || list[0] || domain;
}

// Which ref of the platform's repository is served. `HEAD` is the shared
// instance following the default branch; a branch instance serves its own ref.
function platformRef(value) {
  const ref = String(value || '').trim();
  return ref || 'HEAD';
}

// The CMS session cookie's name. A branch instance keeps its own, so the shared
// instance's cookie — sent to every name under the domain — is never read by
// code the branch ships.
function cookieName(ref) {
  const value = String(ref || '').trim();
  if (!value || value === 'HEAD') return 'kosmos_cms';
  return `kosmos_cms_${value.replace(/[^a-z0-9]+/gi, '_').toLowerCase()}`;
}

module.exports = { platformHosts, platformRef, platformScope, cookieName };
