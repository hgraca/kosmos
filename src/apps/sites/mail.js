// The smallest SMTP client the portal needs: one multipart message, with an
// optional authenticated TLS submission for a real server (Inbuxa). Local keeps
// the plain, unauthenticated dev inbox.
const crypto = require('node:crypto');
const net = require('node:net');
const tls = require('node:tls');
const { DEFAULT_DOMAIN } = require('./hosts');

const TIMEOUT_MS = 10_000;

function addressOf(from) {
  const match = /<([^>]+)>/.exec(from);
  return match ? match[1] : from;
}

function base64Lines(value) {
  return Buffer.from(value, 'utf8').toString('base64').replace(/.{1,76}/g, '$&\r\n');
}

// One header line, whatever a caller put in the value: a newline would start a
// header of the sender's choosing.
function headerValue(value) {
  return String(value ?? '').replace(/[\r\n]+/g, ' ').trim();
}

// A Subject header carries ASCII only: anything else becomes RFC 2047 UTF-8
// encoded-words, folded so each stays within the header's 75-character limit.
function encodeSubject(value) {
  if (/^[\x20-\x7E]*$/.test(value)) return value;
  const words = [];
  let chunk = '';
  let size = 0;
  for (const char of value) {
    const bytes = Buffer.byteLength(char, 'utf8');
    if (size + bytes > 45) {
      words.push(`=?UTF-8?B?${Buffer.from(chunk, 'utf8').toString('base64')}?=`);
      chunk = '';
      size = 0;
    }
    chunk += char;
    size += bytes;
  }
  if (chunk) words.push(`=?UTF-8?B?${Buffer.from(chunk, 'utf8').toString('base64')}?=`);
  return words.join('\r\n ');
}

function buildMessage({ from, to, subject, text, html }) {
const boundary = `talos-cloud-${crypto.randomBytes(12).toString('hex')}`;
  const id = crypto.randomBytes(12).toString('hex');
  const senderDomain = addressOf(from).split('@').pop() || DEFAULT_DOMAIN;
  return [
    `From: ${headerValue(from)}`,
    `To: ${headerValue(to)}`,
    `Subject: ${encodeSubject(headerValue(subject))}`,
    `Date: ${new Date().toUTCString()}`,
    `Message-ID: <${id}@${senderDomain}>`,
    'MIME-Version: 1.0',
    `Content-Type: multipart/alternative; boundary="${boundary}"`,
    '',
    `--${boundary}`,
    'Content-Type: text/plain; charset=utf-8',
    'Content-Transfer-Encoding: base64',
    '',
    base64Lines(text),
    `--${boundary}`,
    'Content-Type: text/html; charset=utf-8',
    'Content-Transfer-Encoding: base64',
    '',
    base64Lines(html),
    `--${boundary}--`,
    '',
  ].join('\r\n');
}

function dotStuff(message) {
  return message
    .split('\r\n')
    .map((line) => (line.startsWith('.') ? `.${line}` : line))
    .join('\r\n');
}

function connectSmtp({ host, port, secure, socketFactory }) {
  if (socketFactory) return socketFactory({ host, port, secure });
  if (!secure) return net.createConnection({ host, port });
  const options = { host, port };
  if (host && !net.isIP(host)) options.servername = host;
  return tls.connect(options);
}

function deliver({
  host,
  port = 1025,
  secure = false,
  user = '',
  password = '',
  from,
  to,
  subject,
  text,
  html,
  timeoutMs = TIMEOUT_MS,
  socketFactory,
}) {
  return new Promise((resolve, reject) => {
    const socket = connectSmtp({ host, port, secure, socketFactory });
    // expect is the previous reply; send is the next command.
    const steps = [{ expect: [220], send: `EHLO ${DEFAULT_DOMAIN}` }];
    if (user) {
      const token = Buffer.from(`\0${user}\0${password}`, 'utf8').toString('base64');
      steps.push({ expect: [250], send: `AUTH PLAIN ${token}` });
      steps.push({ expect: [235], send: `MAIL FROM:<${addressOf(from)}>` });
    } else {
      steps.push({ expect: [250], send: `MAIL FROM:<${addressOf(from)}>` });
    }
    steps.push(
      { expect: [250], send: `RCPT TO:<${to}>` },
      { expect: [250, 251], send: 'DATA' },
      { expect: [354], send: `${dotStuff(buildMessage({ from, to, subject, text, html }))}.` },
      { expect: [250], send: 'QUIT' },
      { expect: [221] },
    );

    let index = 0;
    let buffer = '';
    let lines = [];
    let settled = false;

    const finish = (error) => {
      if (settled) return;
      settled = true;
      socket.destroy();
      if (error) reject(error);
      else resolve();
    };

    socket.setTimeout(timeoutMs, () => finish(new Error('SMTP timed out')));
    socket.on('error', finish);
    socket.on('close', () => finish(new Error('SMTP connection closed')));

    socket.on('data', (chunk) => {
      buffer += chunk.toString('utf8');
      let newline;
      while ((newline = buffer.indexOf('\r\n')) !== -1) {
        const line = buffer.slice(0, newline);
        buffer = buffer.slice(newline + 2);
        lines.push(line);
        if (!/^\d{3} /.test(line)) continue;

        const code = Number(line.slice(0, 3));
        const reply = lines.join('\n');
        lines = [];
        const step = steps[index];
        if (!step) {
          finish(new Error(`SMTP: unexpected reply ${reply}`));
          return;
        }
        if (!step.expect.includes(code)) {
          finish(new Error(`SMTP: expected ${step.expect.join('/')} but got ${reply}`));
          return;
        }
        index += 1;
        if (step.send === undefined) {
          finish();
          return;
        }
        socket.write(`${step.send}\r\n`);
      }
    });
  });
}

function createMailer({
  host,
  port = 1025,
  secure = false,
  user = '',
  password = '',
  from,
  timeoutMs,
} = {}) {
  return async function send(to, message) {
    if (!host) {
      console.warn('[mail] no SMTP host configured; message not sent');
      return false;
    }
    await deliver({ host, port, secure, user, password, from, to, ...message, timeoutMs });
    return true;
  };
}

module.exports = { buildMessage, deliver, createMailer };
