#!/usr/bin/env node
// The seeder's administration client, run inside the gateway pod through
// kubectl exec: one POST to the local administration API with a JSON body on
// stdin, and the response body on stdout.
const endpoint = process.argv[2];
if (!endpoint) {
  console.error('usage: admin-cli.js <Endpoint> < body.json');
  process.exit(2);
}

async function readStdin() {
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  return Buffer.concat(chunks).toString('utf8');
}

(async () => {
  const raw = (await readStdin()).trim();
  const body = raw || '{}';
  try {
    JSON.parse(body);
  } catch {
    console.error('admin-cli: stdin is not JSON');
    process.exit(2);
  }
  const port = Number(process.env.ADMIN_PORT || 9001);
  const token = process.env.ADMIN_TOKEN || '';
  const answer = await fetch(`http://127.0.0.1:${port}/v2/${encodeURIComponent(endpoint)}`, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${token}`,
      'content-type': 'application/json',
    },
    body,
  });
  const text = await answer.text();
  if (!answer.ok) {
    console.error(text || `admin-cli: ${endpoint} answered ${answer.status}`);
    process.exit(1);
  }
  process.stdout.write(text);
})().catch((error) => {
  console.error(`admin-cli: ${error.message}`);
  process.exit(1);
});
