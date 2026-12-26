// The contact route in action: a valid form sends escaped mail to the
// configured address, bad input and wrong origins are refused, the long-field
// limit admits percent-encoded Unicode, and the throttle holds.
const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const net = require('node:net');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const CONTACT = 'contact@talos-cloud.test';

let smtp;
let sites;
let smtpClosed = false;
let server;

function fakeSmtp() {
  return new Promise((resolve) => {
    const received = { rcpt: [], data: '', sockets: new Set() };
    const srv = net.createServer((socket) => {
      received.sockets.add(socket);
      socket.on('close', () => received.sockets.delete(socket));
      socket.write('220 smtp4dev ESMTP\r\n');
      let inData = false;
      let buffer = '';
      socket.on('data', (chunk) => {
        buffer += chunk.toString('utf8');
        let at;
        while ((at = buffer.indexOf('\r\n')) !== -1) {
          const line = buffer.slice(0, at);
          buffer = buffer.slice(at + 2);
          if (inData) {
            if (line === '.') {
              inData = false;
              socket.write('250 OK\r\n');
            } else {
              received.data += `${line}\r\n`;
            }
            continue;
          }
          if (line.startsWith('EHLO')) socket.write('250-smtp4dev\r\n250 OK\r\n');
          else if (line.startsWith('MAIL FROM')) socket.write('250 OK\r\n');
          else if (line.startsWith('RCPT TO')) {
            received.rcpt.push(line);
            socket.write('250 OK\r\n');
          } else if (line === 'DATA') {
            inData = true;
            socket.write('354 End data with <CR><LF>.<CR><LF>\r\n');
          } else if (line === 'QUIT') {
            socket.write('221 Bye\r\n');
            socket.end();
          }
        }
      });
    });
    srv.listen(0, '127.0.0.1', () =>
      resolve({ server: srv, received, port: srv.address().port }),
    );
  });
}

// The message body is multipart/alternative with base64 parts: join up each
// part and decode it so assertions read the text the recipient would see.
function partsOf(raw) {
  const decoded = [];
  for (const part of raw.split(/--talos-cloud-[0-9a-f]+\r?\n/)) {
    const split = part.search(/\r?\n\r?\n/);
    if (split === -1) continue;
    const headers = part.slice(0, split);
    const body = part.slice(split).replace(/^\r?\n\r?\n/, '');
    if (!headers.includes('multipart')) {
      decoded.push(Buffer.from(body.replace(/\r?\n/g, ''), 'base64').toString('utf8'));
    }
  }
  return decoded;
}

function post({ form, origin = 'https://talos-cloud.local', ip, headers = {} }) {
  const body = new URLSearchParams(form).toString();
  return new Promise((resolve, reject) => {
    const request = http.request(
      {
        host: '127.0.0.1',
        port: sites.address().port,
        method: 'POST',
        path: '/contact',
        headers: {
          host: 'talos-cloud.local',
          origin,
          'content-type': 'application/x-www-form-urlencoded',
          'content-length': Buffer.byteLength(body),
          'x-forwarded-for': ip,
          ...headers,
        },
      },
      (response) => {
        response.resume();
        response.on('end', () =>
          resolve({ status: response.statusCode, location: response.headers.location }),
        );
      },
    );
    request.on('error', reject);
    request.end(body);
  });
}

test.before(async () => {
  smtp = await fakeSmtp();
  process.env.DATA_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'talos-cloud-contact-'));
  process.env.MAIL_HOST = '127.0.0.1';
  process.env.MAIL_PORT = String(smtp.port);
  process.env.MAIL_FROM = 'Talos Cloud <no-reply@talos-cloud.local>';
  process.env.KC_ISSUER = 'https://auth.talos-cloud.local/realms/talos-cloud';
  process.env.PLATFORM_ORG = 'talos-cloud';
  process.env.PLATFORM_HOSTS = 'talos-cloud.local';
  process.env.PUBLIC_CONTROLLER_CONTACT = CONTACT;
  ({ server } = require('../server'));
  sites = server;
  await new Promise((resolve) => sites.listen(0, '127.0.0.1', resolve));
});

test.after(async () => {
  if (sites) await new Promise((resolve) => sites.close(resolve));
  if (smtp && !smtpClosed) {
    for (const socket of smtp.received.sockets) socket.destroy();
    await new Promise((resolve) => smtp.server.close(resolve));
  }
});

test.beforeEach(() => {
  smtp.received.data = '';
  smtp.received.rcpt = [];
});

test('a valid message is delivered to the configured address with escaped html', async () => {
  const answer = await post({
    ip: '203.0.113.1',
    form: {
      name: 'Ada <script>alert(1)</script>',
      email: 'Ada@Example.COM',
      message: 'Hello <b>there</b> & goodbye',
    },
  });
  assert.equal(answer.status, 303);
  assert.equal(answer.location, '/about?contact=sent');
  assert.deepEqual(smtp.received.rcpt, [`RCPT TO:<${CONTACT}>`]);

  // The header fields are flattened onto one line: no injected header.
  assert.match(smtp.received.data, /^Subject: Talos Cloud contact from Ada <script>alert\(1\)<\/script>\r$/m);
  assert.doesNotMatch(smtp.received.data, /\r\nBcc:/);

  const parts = partsOf(smtp.received.data);
  const html = parts.find((part) => part.includes('<p>'));
  const text = parts.find((part) => part.includes('Name:'));
  assert.ok(html, 'the message carries an html part');
  assert.ok(text, 'the message carries a text part');
  assert.ok(html.includes('&lt;script&gt;alert(1)&lt;/script&gt;'));
  assert.ok(!html.includes('<script>'));
  assert.ok(html.includes('&lt;b&gt;there&lt;/b&gt;'));
  assert.ok(html.includes('&amp; goodbye'));
  assert.ok(text.includes('Email: ada@example.com'));
});

test('a CRLF in the name cannot inject a mail header', async () => {
  const answer = await post({
    ip: '203.0.113.7',
    form: {
      name: 'Evil\r\nBcc: x@evil.test',
      email: 'evil@example.com',
      message: 'plain',
    },
  });
  assert.equal(answer.status, 303);
  assert.equal(answer.location, '/about?contact=sent');
  assert.doesNotMatch(smtp.received.data, /\r\nBcc: x@evil\.test/);
});

test('a 4,000-character non-ASCII message fits the request limit', async () => {
  const message = '€'.repeat(4000);
  const answer = await post({
    ip: '203.0.113.2',
    form: { name: 'Euro', email: 'euro@example.com', message },
  });
  assert.equal(answer.status, 303);
  assert.equal(answer.location, '/about?contact=sent');
  assert.equal(smtp.received.rcpt.length, 1);
  const text = partsOf(smtp.received.data).find((part) => part.includes('Name:'));
  assert.ok(text.includes(message));
});

test('a non-ASCII name produces an RFC 2047 encoded subject', async () => {
  const answer = await post({
    ip: '203.0.113.6',
    form: { name: 'Zoë Ångström', email: 'zoe@example.com', message: 'héllo' },
  });
  assert.equal(answer.status, 303);
  assert.equal(answer.location, '/about?contact=sent');
  const match = /^Subject: =\?UTF-8\?B\?([^?]+)\?=\r$/m.exec(smtp.received.data);
  assert.ok(match, 'the subject is an encoded-word');
  assert.equal(
    Buffer.from(match[1], 'base64').toString('utf8'),
    'Talos Cloud contact from Zoë Ångström',
  );
});

test('missing or malformed fields are refused without sending mail', async () => {
  for (const [index, form] of [
    { name: '', email: 'a@example.com', message: 'hi' },
    { name: 'Ada', email: 'not-an-address', message: 'hi' },
    { name: 'Ada', email: 'a@example.com', message: '' },
    { name: 'Ada', email: 'a@example.com', message: 'x'.repeat(4001) },
  ].entries()) {
    const answer = await post({ ip: `203.0.113.${20 + index}`, form });
    assert.equal(answer.status, 303, JSON.stringify(form));
    assert.equal(answer.location, '/about?contact=invalid');
  }
  assert.equal(smtp.received.rcpt.length, 0);
});

test('a foreign origin is refused before anything is sent', async () => {
  const answer = await post({
    ip: '203.0.113.3',
    origin: 'https://evil.test',
    form: { name: 'Ada', email: 'ada@example.com', message: 'hi' },
  });
  assert.equal(answer.status, 403);
  assert.equal(smtp.received.rcpt.length, 0);
});

test('a native form post from our own page is accepted', async () => {
  // Referrer-Policy: no-referrer makes a browser send Origin: null on a form
  // submission; Sec-Fetch-Site: same-origin still proves where it came from.
  const answer = await post({
    ip: '203.0.113.11',
    origin: 'null',
    headers: { 'sec-fetch-site': 'same-origin' },
    form: { name: 'Ada', email: 'ada@example.com', message: 'hi' },
  });
  assert.equal(answer.status, 303);
});

test('a null origin from another site is refused', async () => {
  for (const headers of [
    { 'sec-fetch-site': 'cross-site' },
    { 'sec-fetch-site': 'same-site' },
    {},
  ]) {
    const answer = await post({
      ip: '203.0.113.12',
      origin: 'null',
      headers,
      form: { name: 'Ada', email: 'ada@example.com', message: 'hi' },
    });
    assert.equal(answer.status, 403, JSON.stringify(headers));
  }
});

test('the sixth message in a minute from one client is throttled', async () => {
  const form = { name: 'Ada', email: 'ada@example.com', message: 'hi' };
  for (let i = 0; i < 5; i += 1) {
    const answer = await post({ ip: '203.0.113.4', form });
    assert.equal(answer.status, 303);
  }
  const limited = await post({ ip: '203.0.113.4', form });
  assert.equal(limited.status, 429);
});

test('a mail transport failure reports unavailable', async () => {
  for (const socket of smtp.received.sockets) socket.destroy();
  await new Promise((resolve) => smtp.server.close(resolve));
  smtpClosed = true;
  const answer = await post({
    ip: '203.0.113.5',
    form: { name: 'Ada', email: 'ada@example.com', message: 'hi' },
  });
  assert.equal(answer.status, 303);
  assert.equal(answer.location, '/about?contact=unavailable');
});
