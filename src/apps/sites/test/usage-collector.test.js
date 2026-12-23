const test = require('node:test');
const assert = require('node:assert/strict');

const { SOURCE_EDGE, visitorHash, ipIdentity } = require('../usage');
const {
  isBotUserAgent,
  isPageRequestPath,
  sitesHostsFrom,
  classifyAccessEntry,
  classifyLogBody,
  decodeOtlpLogs,
  createAggregator,
} = require('../usage-collector');

const DAY = '2026-12-19';

function accessEntry(overrides = {}) {
  return {
    ClientHost: '198.51.100.7',
    DownstreamStatus: 200,
    RequestHost: 'git.talos-cloud.local',
    RequestMethod: 'GET',
    RequestPath: '/user/login?next=/',
    StartUTC: `${DAY}T10:00:00Z`,
    'request_Accept': 'text/html,application/xhtml+xml',
    'request_User-Agent': 'Mozilla/5.0 (X11; Linux x86_64) Firefox/130.0',
    ...overrides,
  };
}

function varint(value) {
  const bytes = [];
  let rest = BigInt(value);
  while (rest >= 0x80n) {
    bytes.push(Number((rest & 0x7fn) | 0x80n));
    rest >>= 7n;
  }
  bytes.push(Number(rest));
  return Buffer.from(bytes);
}

function lengthField(number, payload) {
  return Buffer.concat([varint((number << 3) | 2), varint(payload.length), payload]);
}

// Builds the ExportLogsServiceRequest Traefik posts: each body is a LogRecord
// body string_value.
function otlpPayload(bodies) {
  const records = bodies.map((body) =>
    lengthField(2, lengthField(5, lengthField(1, Buffer.from(body, 'utf8')))),
  );
  return lengthField(1, lengthField(2, Buffer.concat(records)));
}

test('OTLP log bodies decode, malformed buffers throw and empty input is empty', () => {
  const first = JSON.stringify(accessEntry());
  const second = JSON.stringify(accessEntry({ RequestPath: '/explore/repos' }));
  assert.deepEqual(decodeOtlpLogs(otlpPayload([first, second])), [first, second]);
  assert.deepEqual(decodeOtlpLogs(Buffer.alloc(0)), []);
  assert.deepEqual(decodeOtlpLogs(null), []);
  assert.throws(() => decodeOtlpLogs(Buffer.from([0x0a, 0x7f, 0x01])));
});

test('a log body classifies as a page view only when it is one', () => {
  const view = classifyLogBody(JSON.stringify(accessEntry()));
  assert.deepEqual(view, {
    day: DAY,
    host: 'git.talos-cloud.local',
    path: '/user/login',
    clientIp: '198.51.100.7',
  });
  assert.equal(classifyLogBody('not json'), null);
  assert.equal(classifyLogBody(JSON.stringify(accessEntry({ RequestMethod: 'POST' }))), null);
});

test('only an HTML browser GET for a platform host is a page view', () => {
  const view = classifyAccessEntry(accessEntry());
  assert.deepEqual(view, {
    day: DAY,
    host: 'git.talos-cloud.local',
    path: '/user/login',
    clientIp: '198.51.100.7',
  });
  assert.equal(classifyAccessEntry(accessEntry({ RequestMethod: 'POST' })), null);
  assert.equal(classifyAccessEntry(accessEntry({ DownstreamStatus: 404 })), null);
  assert.equal(classifyAccessEntry(accessEntry({ 'request_Accept': 'application/json' })), null);
  assert.equal(classifyAccessEntry(accessEntry({ 'request_Accept': '' })), null);
  assert.equal(classifyAccessEntry(accessEntry({ 'request_User-Agent': 'curl/8.14.1' })), null);
  assert.equal(classifyAccessEntry(accessEntry({ 'request_User-Agent': '' })), null);
  assert.equal(classifyAccessEntry(accessEntry({ RequestHost: 'evil.example' })), null);
  assert.equal(classifyAccessEntry(accessEntry({ RequestHost: 'talos-cloud.local:443' })).host, 'talos-cloud.local');
  assert.equal(classifyAccessEntry(accessEntry({ DownstreamStatus: 304 })).path, '/user/login');
  assert.equal(classifyAccessEntry(null), null);
});

test('hosts served by the sites server are not counted by the collector', () => {
  const servedHosts = sitesHostsFrom({
    platformHosts: 'talos-cloud.local,www.talos-cloud.local',
    users: 'user1@talos-cloud.local=user1',
    orgs: 'acme=acme-site',
  });
  assert.equal(servedHosts.has('talos-cloud.local'), true);
  assert.equal(servedHosts.has('www.talos-cloud.local'), true);
  assert.equal(servedHosts.has('user1.talos-cloud.local'), true);
  assert.equal(servedHosts.has('acme-site.talos-cloud.local'), true);
  assert.equal(servedHosts.has('git.talos-cloud.local'), false);
  assert.equal(servedHosts.has('auth.talos-cloud.local'), false);
  const options = { servedHosts };
  assert.equal(classifyAccessEntry(accessEntry({ RequestHost: 'talos-cloud.local' }), options), null);
  assert.equal(
    classifyAccessEntry(accessEntry({ RequestHost: 'user1.talos-cloud.local' }), options),
    null,
  );
  assert.equal(
    classifyAccessEntry(accessEntry({ RequestHost: 'auth.talos-cloud.local' }), options).host,
    'auth.talos-cloud.local',
  );
  assert.equal(classifyAccessEntry(accessEntry(), options).host, 'git.talos-cloud.local');
});

test('assets, API routes and operator surfaces are not page views', () => {
  assert.equal(isPageRequestPath('/about'), true);
  assert.equal(isPageRequestPath('/index.php/apps/files'), true);
  assert.equal(isPageRequestPath('/app.js'), false);
  assert.equal(isPageRequestPath('/assets/logo.PNG'), false);
  assert.equal(isPageRequestPath('/api/v1/versions'), false);
  assert.equal(isPageRequestPath('/oauth2/sign_in'), false);
  assert.equal(isPageRequestPath('/realms/talos-cloud/account'), false);
  assert.equal(isPageRequestPath('/_astro/page'), false);
  assert.equal(isPageRequestPath('/login/callback'), false);
  assert.equal(isPageRequestPath('/logout'), false);
  assert.equal(isPageRequestPath('/sso/signout'), false);
  assert.equal(isPageRequestPath('/backoffice'), false);
  assert.equal(isPageRequestPath('/admin'), false);
  assert.equal(isBotUserAgent('Mozilla/5.0 HeadlessChrome/131.0 Safari/537.36'), false);
  assert.equal(isBotUserAgent('Mozilla/5.0 (Linux; Android 10; CUBOT X30) Chrome/120.0'), false);
  assert.equal(isBotUserAgent('Googlebot/2.1'), true);
  assert.equal(isBotUserAgent('curl/8.14.1'), true);
});

test('the aggregator rolls views up per day, host and path', () => {
  const aggregator = createAggregator({ secret: 'secret' });
  const view = { day: DAY, host: 'git.talos-cloud.local', path: '/user/login', clientIp: '198.51.100.7' };
  aggregator.add(view);
  aggregator.add(view);
  aggregator.add({ ...view, path: '/explore/repos', clientIp: '198.51.100.8' });
  const batch = aggregator.take();
  assert.deepEqual(
    batch.daily.sort((a, b) => (a.path < b.path ? -1 : 1)),
    [
      { day: DAY, source: SOURCE_EDGE, host: 'git.talos-cloud.local', path: '/explore/repos', memberLogin: '', views: 1 },
      { day: DAY, source: SOURCE_EDGE, host: 'git.talos-cloud.local', path: '/user/login', memberLogin: '', views: 2 },
    ],
  );
  const hostHashes = batch.visitors
    .filter((row) => row.host !== '*')
    .map((row) => row.visitorHash)
    .sort();
  const expected = [
    visitorHash('secret', DAY, ipIdentity('198.51.100.7')),
    visitorHash('secret', DAY, ipIdentity('198.51.100.8')),
  ].sort();
  assert.deepEqual(hostHashes, expected);
  // A day-level set carries the day's distinct visitors across hosts.
  assert.deepEqual(
    batch.visitors.filter((row) => row.host === '*').map((row) => row.visitorHash).sort(),
    expected,
  );
  assert.equal(batch.visitors.every((row) => row.source === SOURCE_EDGE), true);
  assert.equal(aggregator.size, 0);
  assert.deepEqual(aggregator.take(), { daily: [], visitors: [] });
});

test('the day separates visitor sets and distinct visitors per host', () => {
  const aggregator = createAggregator({ secret: 'secret' });
  aggregator.add({ day: '2026-12-18', host: 'git.talos-cloud.local', path: '/', clientIp: '198.51.100.7' });
  aggregator.add({ day: DAY, host: 'git.talos-cloud.local', path: '/', clientIp: '198.51.100.7' });
  aggregator.add({ day: DAY, host: 'git.talos-cloud.local', path: '/user/login', clientIp: '198.51.100.7' });
  aggregator.add({ day: DAY, host: 'cloud.talos-cloud.local', path: '/apps/files', clientIp: '198.51.100.7' });
  const batch = aggregator.take();
  const perHost = batch.visitors.filter((row) => row.host !== '*');
  const perDay = batch.visitors.filter((row) => row.host === '*');
  assert.equal(perHost.length, 3);
  assert.equal(new Set(perHost.map((row) => `${row.day}|${row.host}`)).size, 3);
  // Two hosts, one person, one day: the day-level set holds one hash per day.
  assert.deepEqual(perDay.map((row) => row.day).sort(), ['2026-12-18', '2026-12-19']);
  for (const row of perDay) {
    assert.equal(row.visitorHash, visitorHash('secret', row.day, ipIdentity('198.51.100.7')));
  }
});

test('a full key table folds extra paths into one overflow bucket', () => {
  const aggregator = createAggregator({ secret: 'secret', maxKeys: 2 });
  for (const requestPath of ['/a', '/b', '/c', '/d']) {
    aggregator.add({ day: DAY, host: 'git.talos-cloud.local', path: requestPath, clientIp: '198.51.100.7' });
  }
  const batch = aggregator.take();
  assert.equal(batch.daily.length, 3);
  assert.deepEqual(
    batch.daily.map((row) => [row.path, row.views]).sort(),
    [
      ['(other)', 2],
      ['/a', 1],
      ['/b', 1],
    ],
  );
  assert.equal(batch.visitors.filter((row) => row.host !== '*').length, 1);
  assert.equal(batch.visitors.filter((row) => row.host === '*').length, 1);
});

test('a full visitor set refuses the view so the caller flushes, never drops a hash', () => {
  const aggregator = createAggregator({ secret: 'secret', maxKeys: 2 });
  const view = (ip) => ({ day: DAY, host: 'git.talos-cloud.local', path: '/', clientIp: ip });
  assert.equal(aggregator.add(view('198.51.100.1')), true);
  assert.equal(aggregator.add(view('198.51.100.2')), true);
  assert.equal(aggregator.full, true);
  // An existing visitor still counts; a new one is refused until a flush.
  assert.equal(aggregator.add(view('198.51.100.1')), true);
  assert.equal(aggregator.add(view('198.51.100.3')), false);
  const flushed = aggregator.take();
  assert.equal(flushed.daily[0].views, 3);
  assert.equal(flushed.visitors.filter((row) => row.host === 'git.talos-cloud.local').length, 2);
  assert.equal(flushed.visitors.filter((row) => row.host === '*').length, 2);
  assert.equal(aggregator.full, false);
  assert.equal(aggregator.add(view('198.51.100.3')), true);
});

test('the day-level visitor set also refuses at its cap', () => {
  const aggregator = createAggregator({ secret: 'secret', maxKeys: 2 });
  assert.equal(
    aggregator.add({ day: DAY, host: 'git.talos-cloud.local', path: '/', clientIp: '198.51.100.1' }),
    true,
  );
  assert.equal(
    aggregator.add({ day: DAY, host: 'cloud.talos-cloud.local', path: '/', clientIp: '198.51.100.2' }),
    true,
  );
  assert.equal(aggregator.full, true);
  assert.equal(
    aggregator.add({ day: DAY, host: 'git.talos-cloud.local', path: '/', clientIp: '198.51.100.3' }),
    false,
  );
  const flushed = aggregator.take();
  assert.equal(flushed.visitors.filter((row) => row.host === '*').length, 2);
});

test('a failed batch restores every hash even when new records filled the set', () => {
  const aggregator = createAggregator({ secret: 'secret', maxKeys: 2 });
  const view = (ip) => ({ day: DAY, host: 'git.talos-cloud.local', path: '/', clientIp: ip });
  aggregator.add(view('198.51.100.1'));
  aggregator.add(view('198.51.100.2'));
  const taken = aggregator.take();
  // New visitors fill the cap while the failed write was in flight.
  aggregator.add(view('198.51.100.3'));
  aggregator.add(view('198.51.100.4'));
  assert.equal(aggregator.add(view('198.51.100.5')), false);
  aggregator.merge(taken);
  const restored = aggregator.take();
  assert.equal(restored.daily[0].views, 4);
  assert.equal(restored.visitors.filter((row) => row.host === 'git.talos-cloud.local').length, 4);
  assert.equal(restored.visitors.filter((row) => row.host === '*').length, 4);
});

test('a failed flush batch merges back without double-counting the day set', () => {
  const aggregator = createAggregator({ secret: 'secret' });
  const view = { day: DAY, host: 'git.talos-cloud.local', path: '/', clientIp: '198.51.100.7' };
  aggregator.add(view);
  aggregator.add(view);
  const taken = aggregator.take();
  assert.equal(taken.daily[0].views, 2);
  aggregator.merge(taken);
  aggregator.add({ ...view, path: '/explore' });
  const again = aggregator.take();
  assert.equal(again.daily.find((row) => row.path === '/').views, 2);
  assert.equal(again.daily.find((row) => row.path === '/explore').views, 1);
  assert.equal(again.visitors.filter((row) => row.host === 'git.talos-cloud.local').length, 1);
  assert.equal(again.visitors.filter((row) => row.host === '*').length, 1);
  assert.deepEqual(aggregator.take(), { daily: [], visitors: [] });
});
