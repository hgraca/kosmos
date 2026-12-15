// Reading delivered mail out of smtp4dev, for the recovery spec.
//
// The realm mails a one-time reset link to the recovery address in local;
// smtp4dev is that transport. A recovery flow is only proved end to end if the
// spec reads the message a person would read, so it does — through the API, not
// the UI.

const SMTP4DEV = 'https://smtp4dev.kosmos.local';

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
      const match = /https:\/\/auth\.kosmos\.local\/realms\/kosmos\/login-actions\/[^\s"'<>]+/.exec(body);
      if (match) return { url: match[0], subject: message.Subject || message.subject };
      lastError = `message ${id} ("${message.Subject || message.subject}") carries no reset link`;
    }

    await new Promise((resolve) => setTimeout(resolve, 1_000));
  }

  throw new Error(`no reset mail to ${to}: ${lastError}`);
}

module.exports = { messagesTo, waitForResetLink };
