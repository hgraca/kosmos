// The smallest IMAP client the importer needs: log in, create folders and
// append raw messages to them. The destination is endpoint-configurable, so
// the same code writes to smtp4dev locally and to a real IMAP server elsewhere.
const net = require('node:net');
const tls = require('node:tls');

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

// IMAP mailbox names carry modified UTF-7: printable ASCII as it is, everything
// else in a `&...-` base64 run of UTF-16BE code units.
function imapUtf7(text) {
  let out = '';
  let run = [];
  const flush = () => {
    if (!run.length) return;
    const bytes = Buffer.alloc(run.length * 2);
    run.forEach((unit, index) => bytes.writeUInt16BE(unit, index * 2));
    out += `&${bytes.toString('base64').replace(/=+$/, '').replace(/\//g, ',')}-`;
    run = [];
  };
  for (const char of String(text || '')) {
    const code = char.codePointAt(0);
    if (code >= 0x20 && code <= 0x7e) {
      flush();
      out += char === '&' ? '&-' : char;
      continue;
    }
    if (code <= 0xffff) {
      run.push(code);
    } else {
      const offset = code - 0x10000;
      run.push(0xd800 + (offset >> 10), 0xdc00 + (offset & 0x3ff));
    }
  }
  flush();
  return out;
}

function quoteMailbox(name) {
  return `"${imapUtf7(name).replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;
}

function imapDate(date = new Date()) {
  const d = date instanceof Date ? date : new Date(date);
  const pad = (value) => String(value).padStart(2, '0');
  return `"${pad(d.getUTCDate())}-${MONTHS[d.getUTCMonth()]}-${d.getUTCFullYear()} ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())}:${pad(d.getUTCSeconds())} +0000"`;
}

function quoteString(value) {
  return `"${String(value).replace(/\\/g, '\\\\').replace(/"/g, '\\"')}"`;
}

class ImapClient {
  constructor({ host, port = 143, secure = false, timeoutMs = 30000, socketFactory } = {}) {
    this.host = host;
    this.port = port;
    this.secure = secure;
    this.timeoutMs = timeoutMs;
    this.socketFactory = socketFactory || (secure ? tls.connect : net.connect);
    this.socket = null;
    this.buffer = '';
    this.tag = 0;
    this.current = null;
    this.greeting = null;
    this.ready = null;
  }

  open() {
    return new Promise((resolve, reject) => {
      const options = { host: this.host, port: this.port };
      if (this.secure && this.socketFactory === tls.connect) options.servername = this.host;
      const socket = this.socketFactory(options);
      this.socket = socket;
      const fail = (error) => {
        this.rejectAll(error);
        reject(error);
      };
      socket.setTimeout(this.timeoutMs, () => fail(new Error('imap timed out')));
      socket.on('error', fail);
      socket.on('data', (chunk) => this.onData(chunk));
      socket.on('close', () => this.rejectAll(new Error('imap connection closed')));
      this.ready = new Promise((done) => {
        this.onGreeting = done;
      });
      // The greeting may arrive synchronously for a fake socket.
      if (this.greeting) resolve(this.greeting);
      else this.ready.then(resolve, fail);
    });
  }

  rejectAll(error) {
    if (this.current) {
      const pending = this.current;
      this.current = null;
      pending.reject(error);
    }
  }

  onData(chunk) {
    this.buffer += chunk.toString('binary');
    let index;
    while ((index = this.buffer.indexOf('\r\n')) >= 0) {
      const line = this.buffer.slice(0, index);
      this.buffer = this.buffer.slice(index + 2);
      this.onLine(line);
    }
  }

  onLine(line) {
    if (!this.greeting && /^\* (OK|PREAUTH|BYE)/.test(line)) {
      this.greeting = line;
      const done = this.onGreeting;
      this.onGreeting = null;
      if (done) done(line);
      return;
    }
    const pending = this.current;
    if (!pending) {
      this.untagged = this.untagged || [];
      this.untagged.push(line);
      return;
    }
    if (line.startsWith('+')) {
      if (pending.onContinuation) {
        const next = pending.onContinuation;
        pending.onContinuation = null;
        next(line);
      }
      return;
    }
    const match = /^(\S+) (OK|NO|BAD)(?: (.*))?$/i.exec(line);
    if (match && match[1] === pending.tag) {
      this.current = null;
      const status = match[2].toUpperCase();
      if (status === 'OK') pending.resolve({ status, text: match[3] || '', untagged: pending.untagged });
      else pending.reject(Object.assign(new Error(`imap ${status}: ${match[3] || ''}`), { status, text: match[3] || '' }));
      return;
    }
    pending.untagged.push(line);
  }

  command(line, { literal } = {}) {
    return new Promise((resolve, reject) => {
      if (this.current) {
        reject(new Error('imap command already in flight'));
        return;
      }
      const tag = `A${++this.tag}`;
      const pending = { tag, resolve, reject, untagged: [], onContinuation: null };
      if (literal) {
        pending.onContinuation = () => {
          this.socket.write(literal);
          this.socket.write('\r\n');
        };
      }
      this.current = pending;
      try {
        this.socket.write(`${tag} ${line}\r\n`);
      } catch (error) {
        this.current = null;
        reject(error);
      }
    });
  }

  async login(user, password) {
    return this.command(`LOGIN ${quoteString(user)} ${quoteString(password)}`);
  }

  // A folder that already exists is a success: a re-run appends into the same
  // mirrored folder rather than failing on it.
  async create(folder) {
    try {
      await this.command(`CREATE ${quoteMailbox(folder)}`);
      return { created: true };
    } catch (error) {
      if (error && error.status === 'NO' && /already exists/i.test(error.text || '')) {
        return { created: false };
      }
      throw error;
    }
  }

  async append(folder, raw, { flags = ['\\Seen'], date = new Date() } = {}) {
    const body = Buffer.isBuffer(raw) ? raw : Buffer.from(raw);
    const flagList = flags.length ? `(${flags.join(' ')}) ` : '';
    const line = `APPEND ${quoteMailbox(folder)} ${flagList}${imapDate(date)} {${body.length}}`;
    return this.command(line, { literal: body });
  }

  async logout() {
    try {
      await this.command('LOGOUT');
    } catch {
      // The server closing the connection after LOGOUT is normal.
    }
    this.close();
  }

  close() {
    if (this.socket) {
      try {
        this.socket.end();
      } catch {
        // Already closed.
      }
      this.socket = null;
    }
  }
}

async function connectImap({ host, port = 143, secure = false, user = '', password = '', timeoutMs, socketFactory } = {}) {
  const client = new ImapClient({ host, port, secure, timeoutMs, socketFactory });
  await client.open();
  if (user) await client.login(user, password);
  return client;
}

module.exports = { ImapClient, connectImap, imapUtf7, quoteMailbox, imapDate };
