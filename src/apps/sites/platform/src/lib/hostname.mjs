// A login's DNS label, not the forge username.
export function hostnameOf(local) {
  return String(local || '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-|-$/g, '');
}

const DNS_LABEL = /^[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$/;

// A label the resolver will accept — the guard a page needs before it offers a
// link to a host that cannot exist.
export function isHostname(value) {
  return DNS_LABEL.test(String(value || ''));
}
