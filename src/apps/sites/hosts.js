// The hosts that answer with the platform's own site.
//
// `talos-cloud.local` and `www.talos-cloud.local` on the shared instance; a branch's
// instance answers on its own hosts, which is why the list is configuration
// rather than a literal: the same image runs both. The domain itself comes
// from the deployment's PLATFORM_DOMAIN, derived from the platform's name.
const DEFAULT_DOMAIN = process.env.PLATFORM_DOMAIN || 'talos-cloud.local';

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
  if (!value || value === 'HEAD') return 'talos_cloud_cms';
  return `talos_cloud_cms_${value.replace(/[^a-z0-9]+/gi, '_').toLowerCase()}`;
}

// The DNS label an account answers on, and the lead of every bucket name it owns.
// The seeder builds the same label — one account, one namespace, whatever asks —
// so this rule is the seed's `slugify_name` and the pages' `hostnameOf`, and the
// three are held together by a test.
function slugFor(login) {
  return String(login || '')
    .split('@')[0]
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

module.exports = { DEFAULT_DOMAIN, platformHosts, platformRef, platformScope, cookieName, slugFor };
