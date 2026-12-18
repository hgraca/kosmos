// Terms-acceptance records on the shared volume, one file per member (keyed by
// sha256 of the login). Written by the seeder on account creation and readable
// by the portal; erased with the account's data.
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

function key(login) {
  return crypto.createHash('sha256').update(String(login)).digest('hex');
}

function record(dir, login, termsVersion, acceptedAt) {
  if (!dir || !login || !termsVersion) return false;
  try {
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    const file = path.join(dir, `${key(login)}.json`);
    const tmp = `${file}.${crypto.randomBytes(8).toString('hex')}.tmp`;
    fs.writeFileSync(
      tmp,
      JSON.stringify({
        login,
        termsVersion,
        acceptedAt: acceptedAt || new Date().toISOString(),
      }),
      { mode: 0o600 },
    );
    fs.renameSync(tmp, file);
    fs.chmodSync(file, 0o600);
    return true;
  } catch (error) {
    console.error('[acceptance] the record could not be written:', error.message);
    return false;
  }
}

function read(dir, login) {
  if (!dir || !login) return null;
  try {
    const body = JSON.parse(
      fs.readFileSync(path.join(dir, `${key(login)}.json`), 'utf8'),
    );
    if (!body || typeof body.termsVersion !== 'string') return null;
    return { termsVersion: body.termsVersion, acceptedAt: String(body.acceptedAt || '') };
  } catch {
    return null;
  }
}

module.exports = { key, record, read };
