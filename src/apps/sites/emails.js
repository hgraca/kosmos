// Recovery-address history for erasure: every address an account has carried,
// keyed by sha256 of the login, so tester sign-ups made under a former address
// can be erased with the account instead of lingering. One address per line,
// appended with O_APPEND so concurrent changes cannot overwrite each other.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

function key(login) {
  return crypto.createHash('sha256').update(String(login)).digest('hex');
}

function fileFor(dir, login) {
  return path.join(dir, `${key(login)}.json`);
}

function read(dir, login) {
  if (!dir || !login) return [];
  let raw;
  try {
    raw = fs.readFileSync(fileFor(dir, login), 'utf8');
  } catch (error) {
    if (error.code === 'ENOENT') return [];
    throw error;
  }
  const lines = raw.split('\n');
  const history = [];
  for (const line of lines) {
    if (!line) continue;
    if (!/^[^\s]+@[^\s]+$/.test(line)) throw new Error('the address history is malformed');
    if (!history.includes(line)) history.push(line);
  }
  return history;
}

function record(dir, login, email) {
  if (!dir || !login || !email) return false;
  try {
    const address = String(email).trim().toLowerCase();
    if (!address || !/^[^\s]+@[^\s]+$/.test(address)) return false;
    const known = read(dir, login);
    if (known.includes(address)) return true;
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    fs.chmodSync(dir, 0o700);
    const file = fileFor(dir, login);
    fs.appendFileSync(file, `${address}\n`, { mode: 0o600 });
    fs.chmodSync(file, 0o600);
    return true;
  } catch (error) {
    console.error('[emails] the address history could not be written:', error.message);
    return false;
  }
}

module.exports = { key, fileFor, read, record };
