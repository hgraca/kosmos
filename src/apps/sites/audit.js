// Append-only portal audit trail for sensitive member actions: deletion and
// export requests and account-data rectification. Whitelisted fields only.
const fs = require('node:fs');
const path = require('node:path');

const ACTIONS = new Set([
  'deletion.request',
  'export.request',
  'rectification.email',
  'rectification.name',
  'rectification.password',
]);

function auditPath(dir) {
  return path.join(dir, 'audit.jsonl');
}

function record(dir, entry = {}) {
  try {
    const { actor, subject, action, outcome } = entry;
    if (!dir || typeof actor !== 'string' || !actor) return false;
    if (typeof action !== 'string' || !ACTIONS.has(action)) return false;
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    fs.chmodSync(dir, 0o700);
    const line = JSON.stringify({
      at: new Date().toISOString(),
      actor,
      subject: typeof subject === 'string' ? subject : '',
      action,
      outcome: typeof outcome === 'string' ? outcome : 'ok',
    });
    fs.appendFileSync(auditPath(dir), `${line}\n`, { mode: 0o600 });
    fs.chmodSync(auditPath(dir), 0o600);
    return true;
  } catch (error) {
    console.error('[audit] the entry could not be written:', error.message);
    return false;
  }
}

module.exports = { ACTIONS, auditPath, record };
