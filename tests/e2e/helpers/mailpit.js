// Reading delivered mail out of Mailpit, for the recovery spec.
//
// The realm mails a one-time reset link to the recovery address in local; Mailpit
// is that transport. A recovery flow is only proved end to end if the spec reads
// the message a person would read, so it does — through the API, not the UI.

const MAILPIT = 'https://mailpit.kosmos.local';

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
  const response = await request.get(`${MAILPIT}/api/v1/messages`);
  if (!response.ok()) throw new Error(`mailpit list: ${response.status()}`);
  const { messages = [] } = await response.json();
  const wanted = address.toLowerCase();
  return messages.filter((message) =>
    (message.To || []).some((to) => String(to.Address).toLowerCase() === wanted));
}

/**
 * Waits for the newest reset mail to `to` created at or after `since`, and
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
      .filter((message) => new Date(message.Created).getTime() >= from)
      .sort((a, b) => new Date(b.Created) - new Date(a.Created));

    for (const message of candidates) {
      const detail = await request.get(`${MAILPIT}/api/v1/message/${encodeURIComponent(message.ID)}`);
      if (!detail.ok()) {
        lastError = `message ${message.ID}: ${detail.status()}`;
        continue;
      }
      const body = await detail.json();
      const match = /https:\/\/auth\.kosmos\.local\/realms\/kosmos\/login-actions\/[^\s"'<>]+/
        .exec(decodeEntities(body.HTML || body.Text || ''));
      if (match) return { url: match[0], subject: message.Subject };
      lastError = `message ${message.ID} ("${message.Subject}") carries no reset link`;
    }

    await new Promise((resolve) => setTimeout(resolve, 1_000));
  }

  throw new Error(`no reset mail to ${to}: ${lastError}`);
}

module.exports = { messagesTo, waitForResetLink };
