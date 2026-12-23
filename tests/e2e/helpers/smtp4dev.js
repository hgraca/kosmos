// Reading delivered mail out of smtp4dev, for the recovery spec.
//
// The realm mails a one-time reset link to the recovery address in local;
// smtp4dev is that transport. A recovery flow is only proved end to end if the
// spec reads the message a person would read, so it does — through the API, not
// the UI.

const path = require('node:path');
const { execFileSync } = require('node:child_process');

const SMTP4DEV = 'https://smtp4dev.talos-cloud.local';
const KUBECONFIG = path.resolve(__dirname, '../../../.kube/config');

// The provider renders the link into HTML, where a query separator arrives as
// `&amp;`. Decode the few entities that can appear in a URL.
function decodeEntities(text) {
  return String(text || '')
    .replace(/&amp;/gi, '&')
    .replace(/&#0*38;/g, '&')
    .replace(/&quot;/gi, '"')
    .replace(/&#0*39;/g, "'");
}

async function messagesTo(request, address) {
  const response = await request.get(`${SMTP4DEV}/api/messages?pageSize=50`);
  if (!response.ok()) throw new Error(`smtp4dev list: ${response.status()}`);
  const { results = [] } = await response.json();
  const wanted = address.toLowerCase();
  return results.filter((message) =>
    (message.To || message.to || []).some((to) => {
      const value = typeof to === 'string' ? to : (to.Address || to.address || '');
      return String(value).toLowerCase() === wanted;
    }));
}

/**
 * Waits for the newest reset mail to `to` received at or after `since`, and
 * returns the one-time link it carries.
 *
 * @param {import('@playwright/test').APIRequestContext} request
 * @param {{to: string, since: Date, timeoutMs?: number}} options
 * @returns {Promise<{url: string, subject: string}>}
 */
async function waitForResetLink(request, { to, since, timeoutMs = 60_000 }) {
  const deadline = Date.now() + timeoutMs;
  const from = new Date(since).getTime();
  let lastError = 'no matching message';

  while (Date.now() < deadline) {
    const candidates = (await messagesTo(request, to))
      .filter((message) => new Date(message.ReceivedDate || message.receivedDate).getTime() >= from)
      .sort((a, b) => new Date(b.ReceivedDate || b.receivedDate) - new Date(a.ReceivedDate || a.receivedDate));

    for (const message of candidates) {
      const id = message.Id || message.id;
      const detail = await request.get(`${SMTP4DEV}/api/messages/${encodeURIComponent(id)}/source`);
      if (!detail.ok()) {
        lastError = `message ${id}: ${detail.status()}`;
        continue;
      }
      const body = decodeEntities(await detail.text());
      const match = /https:\/\/auth\.talos-cloud\.local\/realms\/talos-cloud\/login-actions\/[^\s"'<>]+/.exec(body);
      if (match) return { url: match[0], subject: message.Subject || message.subject };
      lastError = `message ${id} ("${message.Subject || message.subject}") carries no reset link`;
    }

    await new Promise((resolve) => setTimeout(resolve, 1_000));
  }

  throw new Error(`no reset mail to ${to}: ${lastError}`);
}

/**
 * Sends a message into the local smtp4dev inbox. The SMTP port is cluster-only,
 * so the send runs inside the Nextcloud pod, which has both the egress rule to
 * smtp4dev and Python's standard library.
 *
 * @param {{to: string, subject: string, body: string}} message
 */
function sendMail({ to, subject, body }) {
  const script = [
    'import smtplib, sys',
    'to, subject, body = sys.argv[1:4]',
    'from_addr = "e2e@talos-cloud.local"',
    'msg = "From: %s\\r\\nTo: %s\\r\\nSubject: %s\\r\\n\\r\\n%s\\r\\n" % (from_addr, to, subject, body)',
    'client = smtplib.SMTP("smtp4dev", 1025, timeout=10)',
    'client.sendmail(from_addr, [to], msg)',
    'client.quit()',
  ].join('\n');
  execFileSync(
    'kubectl',
    [
      '--kubeconfig',
      KUBECONFIG,
      '-n',
      'talos-cloud',
      'exec',
      '-i',
      '-c',
      'nextcloud',
      'deployment/nextcloud',
      '--',
      'runuser',
      '-u',
      'www-data',
      '--',
      'python3',
      '-',
      to,
      subject,
      body,
    ],
    { input: script, encoding: 'utf8' },
  );
}

/**
 * Waits for a mail to `to` whose subject matches exactly, received at or after
 * `since`, and returns the message list entry.
 *
 * @param {import('@playwright/test').APIRequestContext} request
 * @param {{to: string, subject: string, since?: Date, timeoutMs?: number}} options
 */
async function waitForMessage(request, { to, subject, since = new Date(0), timeoutMs = 60_000 }) {
  const deadline = Date.now() + timeoutMs;
  const from = new Date(since).getTime();
  while (Date.now() < deadline) {
    const match = (await messagesTo(request, to))
      .filter((message) => String(message.subject || message.Subject || '') === subject)
      .filter((message) => new Date(message.receivedDate || message.ReceivedDate).getTime() >= from)
      .sort(
        (a, b) =>
          new Date(b.receivedDate || b.ReceivedDate) - new Date(a.receivedDate || a.ReceivedDate),
      )[0];
    if (match) {
      return {
        id: match.id || match.Id,
        subject: match.subject || match.Subject || '',
        receivedDate: match.receivedDate || match.ReceivedDate || '',
      };
    }
    await new Promise((resolve) => setTimeout(resolve, 1_000));
  }
  throw new Error(`no mail to ${to} with subject "${subject}"`);
}

/** The decoded plain-text body of one message. */
async function messageText(request, id) {
  const response = await request.get(`${SMTP4DEV}/api/messages/${encodeURIComponent(id)}/plaintext`);
  if (!response.ok()) throw new Error(`smtp4dev plaintext: ${response.status()}`);
  return response.text();
}

/** The decoded HTML body of one message. */
async function messageHtml(request, id) {
  const response = await request.get(`${SMTP4DEV}/api/messages/${encodeURIComponent(id)}/html`);
  if (!response.ok()) throw new Error(`smtp4dev html: ${response.status()}`);
  return response.text();
}

module.exports = {
  messagesTo,
  waitForResetLink,
  waitForMessage,
  messageText,
  messageHtml,
  sendMail,
};
