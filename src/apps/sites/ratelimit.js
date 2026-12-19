// A fixed-window counter per client, kept small on purpose.
//
// Both tables are bounded: an unbounded one is the defect an unbounded request
// body is, only slower. A key that arrives when the table is full is charged to
// a shared overflow bucket instead of evicting somebody's live window — evicting
// hands a real person a fresh allowance, which is worse than a tighter one for a
// stranger.

const MAX_KEYS = 10_000;

function createLimiter({ windowMs, max, maxKeys = MAX_KEYS }) {
  const windows = new Map();
  const overflow = { start: null, count: 0 };

  function verdict(window, now) {
    const allowed = window.count <= max;
    return {
      allowed,
      retryAfterSeconds: allowed
        ? 0
        : Math.max(1, Math.ceil((window.start + windowMs - now) / 1000)),
    };
  }

  function charge(window, now) {
    if (window.start === null || now - window.start >= windowMs) {
      window.start = now;
      window.count = 0;
    }
    window.count += 1;
    return verdict(window, now);
  }

  // Only expired windows go. Dropping a live one would reset a limit somebody is
  // in the middle of, so the oldest live key is never the eviction candidate.
  function prune(now) {
    if (windows.size <= maxKeys / 2) return;
    for (const [key, window] of windows) {
      if (now - window.start >= windowMs) windows.delete(key);
    }
  }

  function take(key, now = Date.now()) {
    prune(now);
    const window = windows.get(key);
    if (window) return charge(window, now);
    if (windows.size >= maxKeys) return charge(overflow, now);
    const created = { start: null, count: 0 };
    windows.set(key, created);
    return charge(created, now);
  }

  return {
    take,
    get size() {
      return windows.size;
    },
  };
}

// Traefik appends the address it saw to X-Forwarded-For, so the right-most
// element is the one the client could not choose. The left-most is whatever the
// client sent.
function clientAddress(req) {
  const header = req.headers && req.headers['x-forwarded-for'];
  if (typeof header === 'string') {
    const parts = header.split(',');
    const last = parts[parts.length - 1].trim();
    if (last) return last;
  }
  const socket = req.socket;
  return (socket && socket.remoteAddress) || 'unknown';
}

const SIGNUP_LIMIT = createLimiter({ windowMs: 60_000, max: 5 });
const TESTER_LIMIT = createLimiter({ windowMs: 60_000, max: 10 });
const START_LIMIT = createLimiter({ windowMs: 60_000, max: 20 });
const VOUCHER_LIMIT = createLimiter({ windowMs: 60_000, max: 30 });
const PROFILE_LIMIT = createLimiter({ windowMs: 60_000, max: 30 });
const FEEDBACK_LIMIT = createLimiter({ windowMs: 60_000, max: 30 });
const CONTACT_LIMIT = createLimiter({ windowMs: 60_000, max: 5 });

module.exports = {
  createLimiter,
  clientAddress,
  SIGNUP_LIMIT,
  TESTER_LIMIT,
  START_LIMIT,
  VOUCHER_LIMIT,
  PROFILE_LIMIT,
  FEEDBACK_LIMIT,
  CONTACT_LIMIT,
};
