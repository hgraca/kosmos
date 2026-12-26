// The IMAP destination: create a folder and append a raw message, against a
// scripted server on a local socket.
const test = require('node:test');
const assert = require('node:assert/strict');
const net = require('node:net');

const { ImapClient, connectImap, imapUtf7, quoteMailbox, imapDate } = require('../import-imap');

function startServer() {
  const commands = [];
  const appended = [];
  const server = net.createServer((socket) => {
    socket.write('* OK [CAPABILITY IMAP4rev1] smtp4dev ready\r\n');
    let buffer = '';
    let literal = null; // { remaining, body, after }
    const handleLine = (line) => {
      commands.push(line);
      const tag = line.split(' ')[0];
      if (/\sAPPEND\s/.test(` ${line} `) && /\{\d+\}$/.test(line)) {
        const size = Number(/\{(\d+)\}$/.exec(line)[1]);
        literal = { tag, remaining: size + 2, body: '', size };
        socket.write('+ Ready for literal data\r\n');
        return;
      }
      if (/\sLOGIN\s/.test(line)) {
        socket.write(`${tag} OK LOGIN completed\r\n`);
        return;
      }
      if (/\sCREATE\s/.test(line)) {
        if (/existing/.test(line)) socket.write(`${tag} NO Folder 'existing' already exists\r\n`);
        else socket.write(`${tag} OK CREATE completed\r\n`);
        return;
      }
      if (/\sLOGOUT\s/.test(line)) {
        socket.write(`* BYE Logging out\r\n${tag} OK LOGOUT completed\r\n`);
        return;
      }
      socket.write(`${tag} BAD unknown\r\n`);
    };
    socket.on('data', (chunk) => {
      if (literal) {
        const text = chunk.toString('binary');
        const take = Math.min(literal.remaining, text.length);
        literal.body += text.slice(0, take);
        literal.remaining -= take;
        const rest = text.slice(take);
        if (literal.remaining === 0) {
          appended.push({ tag: literal.tag, body: Buffer.from(literal.body.slice(0, literal.size), 'binary') });
          const tag = literal.tag;
          literal = null;
          socket.write(`${tag} OK APPEND completed\r\n`);
          if (rest) buffer += rest;
        } else {
          return;
        }
      } else {
        buffer += chunk.toString('binary');
      }
      let index;
      while ((index = buffer.indexOf('\r\n')) >= 0 && !literal) {
        const line = buffer.slice(0, index);
        buffer = buffer.slice(index + 2);
        handleLine(line);
      }
    });
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      resolve({ server, port: server.address().port, commands, appended });
    });
  });
}

test('modified UTF-7 and quoting keep mailbox names safe on the wire', () => {
  assert.equal(imapUtf7('Inbox'), 'Inbox');
  assert.equal(imapUtf7('A&B'), 'A&-B');
  assert.equal(imapUtf7('Café'), 'Caf&AOk-');
  assert.equal(quoteMailbox('Google/INBOX'), '"Google/INBOX"');
  assert.equal(quoteMailbox('a"b'), '"a\\"b"');
  assert.equal(imapDate(new Date('2026-01-05T09:07:03Z')), '"05-Jan-2026 09:07:03 +0000"');
});

test('login, create and append send the tagged commands and the raw message', async () => {
  const fake = await startServer();
  try {
    const client = await connectImap({ host: '127.0.0.1', port: fake.port, user: 'user1', password: 'pw' });
    assert.equal((await client.create('Google/INBOX')).created, true);
    const raw = Buffer.from('Subject: Hi\r\n\r\nHello\r\n');
    await client.append('Google/INBOX', raw, { date: new Date('2026-01-05T09:00:00Z') });
    await client.logout();

    assert.equal(fake.commands[0], 'A1 LOGIN "user1" "pw"');
    assert.equal(fake.commands[1], 'A2 CREATE "Google/INBOX"');
    assert.equal(
      fake.commands[2],
      `A3 APPEND "Google/INBOX" (\\Seen) "05-Jan-2026 09:00:00 +0000" {${raw.length}}`,
    );
    assert.equal(fake.commands[3], 'A4 LOGOUT');
    assert.equal(fake.appended.length, 1);
    assert.deepEqual(fake.appended[0].body, raw);
  } finally {
    fake.server.close();
  }
});

test('creating a folder that already exists succeeds on a re-run', async () => {
  const fake = await startServer();
  try {
    const client = new ImapClient({ host: '127.0.0.1', port: fake.port });
    await client.open();
    const answer = await client.create('existing');
    assert.equal(answer.created, false);
    client.close();
  } finally {
    fake.server.close();
  }
});

test('a refused command rejects with the server status', async () => {
  const server = net.createServer((socket) => {
    socket.write('* OK ready\r\n');
    socket.on('data', () => socket.write('A1 NO permission denied\r\n'));
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    const client = new ImapClient({ host: '127.0.0.1', port: server.address().port });
    await client.open();
    await assert.rejects(() => client.command('SELECT "bad"'), /NO: permission denied/);
    client.close();
  } finally {
    server.close();
  }
});
