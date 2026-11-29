// A session the portal may act on: it exists, and it is not older than the token
// it was built from. One rule, in one place, so the routes that need it cannot
// disagree about what "signed in" means.

function usableSession(session, now, ttl) {
  if (!session) return false;
  const obtained = Number(session.obtained || 0);
  if (!obtained) return false;
  return now - obtained <= ttl;
}

module.exports = { usableSession };
