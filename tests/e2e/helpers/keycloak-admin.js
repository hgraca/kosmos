// The narrow administration the auth specs need to stay repeatable.
//
// They change a real account's password and second factor, and a test that fails
// half-way must not leave the next run — or the next spec — with an account it
// cannot sign in to. So each one starts from a known state and puts it back
// afterwards. The master-realm administrator performs it, as the console user
// does; the specs never hold a realm password of their own.

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const AUTH = 'https://auth.talos-cloud.local';
const REALM = 'talos-cloud';

const { credentials, slugFor } = require('./auth');

// A spec that creates an account is a throwaway: its removal request is written
// where the portal writes one, with the grace already over, so the next seed
// pass erases it instead of reconciling it on every pass from now on.
function deletionDir() {
  if (process.env.TALOS_CLOUD_PROJECT_ROOT) {
    return path.join(process.env.TALOS_CLOUD_PROJECT_ROOT, 'storage/sites/deletions');
  }
  const common = execFileSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], {
    cwd: __dirname,
    encoding: 'utf8',
  }).trim();
  return path.join(path.dirname(common), 'storage/sites/deletions');
}

function headers(token) {
  return { authorization: `Bearer ${token}` };
}

async function adminToken(request) {
  const console = credentials('console');
  const response = await request.post(`${AUTH}/realms/master/protocol/openid-connect/token`, {
    form: {
      grant_type: 'password',
      client_id: 'admin-cli',
      username: console.username,
      password: console.password,
    },
  });
  if (!response.ok()) throw new Error(`admin token: ${response.status()} ${await response.text()}`);
  return (await response.json()).access_token;
}

async function userId(request, token, username) {
  const response = await request.get(
    `${AUTH}/admin/realms/${REALM}/users?exact=true&username=${encodeURIComponent(username)}`,
    { headers: headers(token) },
  );
  if (!response.ok()) throw new Error(`find ${username}: ${response.status()}`);
  const [user] = await response.json();
  if (!user) throw new Error(`no realm user ${username}`);
  return user.id;
}

async function setPasswordWith(request, token, id, password) {
  const response = await request.put(`${AUTH}/admin/realms/${REALM}/users/${id}/reset-password`, {
    headers: headers(token),
    data: { type: 'password', value: password, temporary: false },
  });
  if (!response.ok()) throw new Error(`reset password: ${response.status()} ${await response.text()}`);
}

async function removeSecondFactorsWith(request, token, id) {
  const listed = await request.get(`${AUTH}/admin/realms/${REALM}/users/${id}/credentials`, {
    headers: headers(token),
  });
  if (!listed.ok()) throw new Error(`list credentials: ${listed.status()}`);
  for (const credential of await listed.json()) {
    if (credential.type !== 'otp') continue;
    const removed = await request.delete(
      `${AUTH}/admin/realms/${REALM}/users/${id}/credentials/${credential.id}`,
      { headers: headers(token) },
    );
    if (!removed.ok()) throw new Error(`remove second factor: ${removed.status()}`);
  }
}

// Puts the account back to the state the suite expects: its declared password, no
// second factor, and no required action left over from an interrupted run. Only
// `requiredActions` is sent, which the provider merges — the email (the recovery
// address) is never touched.
async function ensureAccount(request, account) {
  const token = await adminToken(request);
  const id = await userId(request, token, account.username);
  await removeSecondFactorsWith(request, token, id);
  const cleared = await request.put(`${AUTH}/admin/realms/${REALM}/users/${id}`, {
    headers: headers(token),
    data: { requiredActions: [] },
  });
  if (!cleared.ok()) throw new Error(`clear required actions: ${cleared.status()}`);
  await setPasswordWith(request, token, id, account.password);
}

async function setPassword(request, account, password) {
  const token = await adminToken(request);
  const id = await userId(request, token, account.username);
  await setPasswordWith(request, token, id, password);
}

// The address a reset is mailed to: the realm's `email` attribute, which is the
// person's own — never their login, which is the username.
async function recoveryAddress(request, account) {
  const token = await adminToken(request);
  const id = await userId(request, token, account.username);
  const response = await request.get(`${AUTH}/admin/realms/${REALM}/users/${id}`, {
    headers: headers(token),
  });
  if (!response.ok()) throw new Error(`read ${account.username}: ${response.status()}`);
  const { email } = await response.json();
  if (!email) throw new Error(`${account.username} has no recovery address`);
  return email;
}

async function removeSecondFactors(request, account) {
  const token = await adminToken(request);
  const id = await userId(request, token, account.username);
  await removeSecondFactorsWith(request, token, id);
}

async function requiredActions(request, account) {
  const token = await adminToken(request);
  const id = await userId(request, token, account.username);
  const response = await request.get(`${AUTH}/admin/realms/${REALM}/users/${id}`, {
    headers: headers(token),
  });
  if (!response.ok()) throw new Error(`read ${account.username}: ${response.status()}`);
  return (await response.json()).requiredActions || [];
}

// A provider account in the local stub IdP. Each social sign-up needs a fresh
// subject, or the next run would find the previous run's federated link already
// holding the address it asks for.
async function ensureSocialStubUser(request, { email, name, password, emailVerified = true }) {
  const token = await adminToken(request);
  const lookup = () =>
    request.get(
      `${AUTH}/admin/realms/social-stub/users?exact=true&username=${encodeURIComponent(email)}`,
      { headers: headers(token) },
    );
  let listed = await lookup();
  if (!listed.ok()) throw new Error(`find stub user ${email}: ${listed.status()}`);
  let [user] = await listed.json();
  if (!user) {
    const [first, ...rest] = String(name || '').split(/\s+/).filter(Boolean);
    const created = await request.post(`${AUTH}/admin/realms/social-stub/users`, {
      headers: headers(token),
      data: {
        username: email,
        email,
        enabled: true,
        emailVerified: Boolean(emailVerified),
        firstName: first || 'Social',
        lastName: rest.join(' ') || 'User',
      },
    });
    if (!created.ok()) {
      throw new Error(`create stub user ${email}: ${created.status()} ${await created.text()}`);
    }
    listed = await lookup();
    [user] = await listed.json();
    if (!user) throw new Error(`stub user ${email} was not created`);
  } else if (Boolean(user.emailVerified) !== Boolean(emailVerified)) {
    const updated = await request.put(`${AUTH}/admin/realms/social-stub/users/${user.id}`, {
      headers: headers(token),
      data: { emailVerified: Boolean(emailVerified) },
    });
    if (!updated.ok()) {
      throw new Error(`set stub emailVerified: ${updated.status()} ${await updated.text()}`);
    }
  }
  const passwordSet = await request.put(
    `${AUTH}/admin/realms/social-stub/users/${user.id}/reset-password`,
    { headers: headers(token), data: { type: 'password', value: password, temporary: false } },
  );
  if (!passwordSet.ok()) {
    throw new Error(`set stub password: ${passwordSet.status()} ${await passwordSet.text()}`);
  }
  return user.id;
}

// The identity providers linked to one realm account.
async function federatedIdentities(request, username) {
  const token = await adminToken(request);
  const id = await userId(request, token, username);
  const response = await request.get(
    `${AUTH}/admin/realms/${REALM}/users/${id}/federated-identity`,
    { headers: headers(token) },
  );
  if (!response.ok()) {
    throw new Error(`federated identities for ${username}: ${response.status()}`);
  }
  return response.json();
}

async function scheduleRemoval(request, username) {
  const token = await adminToken(request);
  const id = await userId(request, token, username);
  const slug = slugFor(username);
  const hash = (value) => crypto.createHash('sha256').update(value).digest('hex');
  const now = Math.floor(Date.now() / 1000);
  const requestId = crypto.randomBytes(8).toString('hex');
  const slugHash = hash(slug);
  const loginHash = hash(username);
  const record = {
    slugHash,
    loginHash,
    requestId,
    login: username,
    slug,
    sub: id.toLowerCase(),
    status: 'pending',
    requestedAt: now,
    dueAt: now - 1,
    emailHashes: [hash(username.toLowerCase())],
  };
  const dir = deletionDir();
  fs.mkdirSync(dir, { recursive: true });
  const target = path.join(dir, `${slugHash}.${requestId}.json`);
  // Written beside the target and renamed: the seeder never reads half a file.
  const temp = `${target}.${process.pid}.tmp`;
  fs.writeFileSync(temp, `${JSON.stringify(record)}\n`, { mode: 0o600 });
  fs.renameSync(temp, target);
}

module.exports = {
  ensureAccount,
  ensureSocialStubUser,
  federatedIdentities,
  setPassword,
  removeSecondFactors,
  recoveryAddress,
  requiredActions,
  scheduleRemoval,
};
