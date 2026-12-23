const test = require('node:test');
const assert = require('node:assert/strict');

const {
  SOURCE_SITES,
  SOURCE_EDGE,
  RETENTION_DAYS,
  MAX_LIST,
  MAX_PATH_LENGTH,
  SCHEMA,
  ensureSchema,
  dayOf,
  addDays,
  normaliseHost,
  normalisePath,
  isOperatorPath,
  isRecordablePath,
  isPlatformHost,
  dailyKey,
  visitorHash,
  memberIdentity,
  ipIdentity,
  siteView,
  validateRange,
  validateHost,
  recordUsage,
  recordViews,
  recordPageView,
  createViewBuffer,
  forgetMember,
  finaliseUsage,
  queryUsage,
} = require('../usage');

function recordingPool(responder) {
  const calls = [];
  let releases = 0;
  const run = async (sql, params) => {
    calls.push([sql, params]);
    return responder ? responder(sql, params) : { rows: [], rowCount: 0 };
  };
  return {
    calls,
    get releases() {
      return releases;
    },
    query: run,
    async connect() {
      return {
        query: run,
        release() {
          releases += 1;
        },
      };
    },
  };
}

function usagePool(rowsByQuery = {}) {
  return recordingPool((sql) => {
    if (sql.includes('FROM usage_visitors u')) return { rows: rowsByQuery.live || [] };
    if (sql.includes('FROM usage_visitor_days') && sql.includes('GROUP BY day')) {
      return { rows: rowsByQuery.final || [] };
    }
    if (sql.includes('FROM usage_daily') && sql.includes('GROUP BY day')) {
      return { rows: rowsByQuery.dailyViews || [] };
    }
    if (sql.includes('GROUP BY host ORDER BY')) return { rows: rowsByQuery.hosts || [] };
    if (sql.includes('GROUP BY host, path')) return { rows: rowsByQuery.paths || [] };
    if (sql.includes('GROUP BY member_login')) return { rows: rowsByQuery.members || [] };
    return { rows: [] };
  });
}

const DAY = '2026-12-19';

test('the schema stores raw views and the daily rollups', async () => {
  assert.match(SCHEMA, /CREATE TABLE IF NOT EXISTS page_views/);
  assert.match(SCHEMA, /PRIMARY KEY \(day, source, host, path, member_login\)/);
  assert.match(SCHEMA, /PRIMARY KEY \(day, source, host, visitor_hash\)/);
  assert.match(SCHEMA, /PRIMARY KEY \(day, source, host\)/);
  assert.match(SCHEMA, /visitor_hash text/);
  assert.match(SCHEMA, /member_login text/);
  const pool = recordingPool();
  await ensureSchema(pool);
  assert.equal(pool.calls.length, 1);
  assert.equal(pool.calls[0][0], SCHEMA);
});

test('days are UTC dates and addDays crosses month ends', () => {
  assert.equal(dayOf(new Date('2026-12-19T23:59:59Z')), '2026-12-19');
  assert.equal(addDays('2026-12-19', -1), '2026-12-18');
  assert.equal(addDays('2026-12-31', 1), '2027-01-01');
  assert.equal(addDays('2026-03-01', -1), '2026-02-28');
});

test('hosts and paths are normalised before they are stored', () => {
  assert.equal(normaliseHost('Git.Talos-Cloud.Local:443'), 'git.talos-cloud.local');
  assert.equal(normaliseHost('talos-cloud.local'), 'talos-cloud.local');
  assert.equal(normaliseHost(''), '');
  assert.equal(normaliseHost('-bad host'), '');
  assert.equal(normaliseHost('a'.repeat(256)), '');
  assert.equal(normaliseHost('../../etc'), '');

  assert.equal(normalisePath('/apps/files/?dir=/x'), '/apps/files');
  assert.equal(normalisePath('//a//b/'), '/a/b');
  assert.equal(normalisePath('/'), '/');
  assert.equal(normalisePath(''), '/');
  assert.equal(normalisePath('/backoffice%2Fusage'), '/backoffice/usage');
  assert.equal(normalisePath('/%62ackoffice/usage'), '/backoffice/usage');
  assert.equal(normalisePath('/bad%zz'), '');
  assert.equal(normalisePath(`/${'a'.repeat(MAX_PATH_LENGTH + 1)}`), '');
});

test('operator surfaces are kept out of the report', () => {
  assert.equal(isOperatorPath('/admin'), true);
  assert.equal(isOperatorPath('/admin/'), true);
  assert.equal(isOperatorPath('/backoffice'), true);
  assert.equal(isOperatorPath('/backoffice/usage'), true);
  assert.equal(isOperatorPath('/account'), false);
  assert.equal(isOperatorPath('/administrator'), false);
  assert.equal(isRecordablePath('/'), true);
  assert.equal(isRecordablePath('/admin'), false);
  assert.equal(isRecordablePath(''), false);
  // An encoded spelling resolves to the operator page on the server too.
  assert.equal(isRecordablePath(normalisePath('/backoffice%2Fusage')), false);
  assert.equal(isRecordablePath(normalisePath('/%62ackoffice/usage')), false);
});

test('a platform host is the bare domain or one of its subdomains', () => {
  assert.equal(isPlatformHost('talos-cloud.local'), true);
  assert.equal(isPlatformHost('git.talos-cloud.local'), true);
  assert.equal(isPlatformHost('user1.talos-cloud.local'), true);
  assert.equal(isPlatformHost('evil-talos-cloud.local'), false);
  assert.equal(isPlatformHost('talos-cloud.local.evil'), false);
});

test('the visitor hash rotates by day and never reveals the input', () => {
  const first = visitorHash('secret', DAY, ipIdentity('198.51.100.7'));
  const again = visitorHash('secret', DAY, ipIdentity('198.51.100.7'));
  const tomorrow = visitorHash('secret', addDays(DAY, 1), ipIdentity('198.51.100.7'));
  const otherSecret = visitorHash('other', DAY, ipIdentity('198.51.100.7'));
  const otherIp = visitorHash('secret', DAY, ipIdentity('198.51.100.8'));
  assert.equal(first, again);
  assert.notEqual(first, tomorrow);
  assert.notEqual(first, otherSecret);
  assert.notEqual(first, otherIp);
  assert.match(first, /^[0-9a-f]{32}$/);
  assert.equal(first.includes('198.51.100.7'), false);
  assert.equal(visitorHash('secret', DAY, ''), '');
  assert.equal(visitorHash('', DAY, ipIdentity('198.51.100.7')), '');
  assert.deepEqual(dailyKey('secret', DAY), dailyKey('secret', DAY));
  assert.notDeepEqual(dailyKey('secret', DAY), dailyKey('secret', tomorrow));
  assert.equal(ipIdentity('unknown'), '');
});

test('siteView records only an HTML GET 200 from a recordable path', () => {
  const view = siteView({
    host: 'talos-cloud.local:443',
    path: '/about?x=1',
    method: 'GET',
    status: 200,
    login: 'user1@talos-cloud.local',
    ip: '198.51.100.7',
    day: DAY,
  });
  assert.deepEqual(view, {
    day: DAY,
    host: 'talos-cloud.local',
    path: '/about',
    status: 200,
    memberLogin: 'user1@talos-cloud.local',
    clientIp: '198.51.100.7',
  });
  assert.equal(siteView({ host: 'talos-cloud.local', path: '/', method: 'POST', status: 200 }), null);
  assert.equal(siteView({ host: 'talos-cloud.local', path: '/', method: 'GET', status: 404 }), null);
  assert.equal(siteView({ host: 'talos-cloud.local', path: '/backoffice', status: 200 }), null);
  assert.equal(siteView({ host: 'talos-cloud.local', path: '/backoffice%2Fusage', status: 200 }), null);
  assert.equal(siteView({ host: '', path: '/', status: 200 }), null);
  assert.equal(siteView({ host: 'talos-cloud.local', path: '/', status: 200, day: DAY }).memberLogin, '');
});

test('the range and host filters are validated', () => {
  assert.deepEqual(validateRange(''), { days: 30 });
  assert.deepEqual(validateRange(undefined), { days: 30 });
  assert.deepEqual(validateRange('7'), { days: 7 });
  assert.deepEqual(validateRange(365), { days: 365 });
  assert.deepEqual(validateRange('0'), { error: 'days' });
  assert.deepEqual(validateRange('366'), { error: 'days' });
  assert.deepEqual(validateRange('7.5'), { error: 'days' });
  assert.deepEqual(validateRange('x'), { error: 'days' });
  assert.deepEqual(validateRange('0x10'), { error: 'days' });
  assert.deepEqual(validateRange('1e2'), { error: 'days' });
  assert.deepEqual(validateRange(' 7 '), { error: 'days' });
  assert.deepEqual(validateHost(''), { host: '' });
  assert.deepEqual(validateHost('Git.Talos-Cloud.Local'), { host: 'git.talos-cloud.local' });
  assert.deepEqual(validateHost('not a host'), { error: 'host' });
});

test('recordPageView stores the raw view and the rollups without an IP', async () => {
  const pool = recordingPool();
  await recordPageView(
    pool,
    siteView({ host: 'talos-cloud.local', path: '/', status: 200, ip: '198.51.100.7', day: DAY }),
    'secret',
  );
  assert.deepEqual(
    pool.calls.map(([sql]) => sql.split(' ')[0]),
    ['BEGIN', 'INSERT', 'INSERT', 'INSERT', 'COMMIT'],
  );
  const [, rawParams] = pool.calls[1];
  assert.match(pool.calls[1][0], /INSERT INTO page_views/);
  assert.deepEqual(rawParams.slice(0, 5), [[DAY], ['talos-cloud.local'], ['/'], [200], [null]]);
  assert.match(rawParams[5][0], /^[0-9a-f]{32}$/);
  assert.match(pool.calls[2][0], /GROUP BY day, host, path, member_login/);
  assert.match(pool.calls[2][0], /ON CONFLICT \(day, source, host, path, member_login\)/);
  assert.deepEqual(pool.calls[2][1], [[DAY], ['talos-cloud.local'], ['/'], [null], SOURCE_SITES]);
  assert.match(pool.calls[3][0], /INSERT INTO usage_visitors/);
  assert.match(pool.calls[3][0], /UNION ALL/);
  assert.match(pool.calls[3][0], /WHERE hash IS NOT NULL/);
  assert.deepEqual(pool.calls[3][1], [[DAY], ['talos-cloud.local'], [rawParams[5][0]], SOURCE_SITES]);
  assert.equal(pool.calls[4][0], 'COMMIT');
  assert.equal(pool.releases, 1);
  assert.equal(JSON.stringify(pool.calls).includes('198.51.100.7'), false);
});

test('recordPageView attributes a signed-in view to the member', async () => {
  const pool = recordingPool();
  const view = siteView({
    host: 'user1.talos-cloud.local',
    path: '/',
    status: 200,
    login: 'user1@talos-cloud.local',
    ip: '198.51.100.7',
    day: DAY,
  });
  await recordPageView(pool, view, 'secret');
  assert.equal(pool.calls[1][1][4][0], 'user1@talos-cloud.local');
  assert.equal(pool.calls[2][1][3][0], 'user1@talos-cloud.local');
  assert.equal(pool.calls[3][1][2][0], visitorHash('secret', DAY, memberIdentity('user1@talos-cloud.local')));
});

test('recordPageView leaves the visitor columns empty without an identity', async () => {
  const pool = recordingPool();
  const view = { day: DAY, host: 'talos-cloud.local', path: '/', status: 200, memberLogin: '', clientIp: '' };
  await recordPageView(pool, view, 'secret');
  assert.equal(pool.calls[1][1][5][0], null);
  assert.equal(pool.calls[3][1][2][0], null);
});

test('recordViews writes a batch of views in one transaction', async () => {
  const pool = recordingPool();
  const first = siteView({ host: 'talos-cloud.local', path: '/a', status: 200, ip: '198.51.100.7', day: DAY });
  const second = siteView({ host: 'talos-cloud.local', path: '/a', status: 200, ip: '198.51.100.8', day: DAY });
  const answer = await recordViews(pool, [first, second], 'secret');
  assert.deepEqual(answer, { recorded: 2 });
  assert.equal(pool.calls.length, 5);
  assert.deepEqual(pool.calls[1][1][2], ['/a', '/a']);
  assert.equal(pool.calls[1][1][5].length, 2);
  assert.equal(new Set(pool.calls[1][1][5]).size, 2);
  assert.match(pool.calls[2][0], /GROUP BY day, host, path, member_login/);
  assert.deepEqual(await recordViews(pool, [], 'secret'), { recorded: 0 });
});

test('createViewBuffer bounds its queue and flushes in one batch', async () => {
  const pool = recordingPool();
  const errors = [];
  const buffer = createViewBuffer({
    pool,
    ensureSchema: async () => {},
    secret: 'secret',
    maxPending: 2,
    onError: (error) => errors.push(error.message),
  });
  const view = siteView({ host: 'talos-cloud.local', path: '/', status: 200, ip: '198.51.100.7', day: DAY });
  assert.equal(buffer.add(view), true);
  assert.equal(buffer.add(view), true);
  assert.equal(buffer.add(view), false);
  assert.equal(buffer.pending, 2);
  assert.equal(buffer.dropped, 1);
  await buffer.drain();
  assert.equal(buffer.pending, 0);
  assert.deepEqual(
    pool.calls.map(([sql]) => sql.split(' ')[0]),
    ['BEGIN', 'INSERT', 'INSERT', 'INSERT', 'COMMIT'],
  );
  assert.equal(pool.calls[1][1][0].length, 2);
  assert.deepEqual(errors, []);
});

test('createViewBuffer reports a failed batch and stays bounded', async () => {
  const pool = recordingPool((sql) => {
    if (sql.startsWith('INSERT INTO page_views')) throw new Error('db down');
    return { rowCount: 0 };
  });
  const errors = [];
  const buffer = createViewBuffer({
    pool,
    secret: 'secret',
    maxPending: 4,
    onError: (error) => errors.push(error.message),
  });
  buffer.add(siteView({ host: 'talos-cloud.local', path: '/', status: 200, day: DAY }));
  await buffer.drain();
  assert.deepEqual(errors, ['db down']);
  assert.equal(buffer.dropped, 1);
  assert.equal(buffer.pending, 0);
  assert.equal(pool.calls.some(([sql]) => sql === 'ROLLBACK'), true);
});

test('recordUsage writes a batch through unnest and does nothing when empty', async () => {
  const empty = recordingPool();
  assert.deepEqual(await recordUsage(empty, { daily: [], visitors: [] }), { daily: 0, visitors: 0 });
  assert.equal(empty.calls.length, 0);

  const pool = recordingPool();
  const answer = await recordUsage(pool, {
    daily: [{ day: DAY, source: SOURCE_EDGE, host: 'git.talos-cloud.local', path: '/', memberLogin: '', views: 3 }],
    visitors: [{ day: DAY, source: SOURCE_EDGE, host: 'git.talos-cloud.local', visitorHash: 'abc' }],
  });
  assert.deepEqual(answer, { daily: 1, visitors: 1 });
  assert.equal(pool.calls.length, 4);
  assert.equal(pool.calls[0][0], 'BEGIN');
  assert.match(pool.calls[1][0], /unnest\(\$1::date\[\]/);
  assert.deepEqual(pool.calls[1][1], [[DAY], [SOURCE_EDGE], ['git.talos-cloud.local'], ['/'], [''], [3]]);
  assert.deepEqual(pool.calls[2][1], [[DAY], [SOURCE_EDGE], ['git.talos-cloud.local'], ['abc']]);
  assert.equal(pool.calls[3][0], 'COMMIT');
  assert.equal(pool.releases, 1);
});

test('recordUsage rolls back and rethrows when a write fails', async () => {
  const pool = recordingPool((sql) => {
    if (sql.startsWith('INSERT INTO usage_visitors')) throw new Error('boom');
    return { rowCount: 1 };
  });
  await assert.rejects(
    () =>
      recordUsage(pool, {
        daily: [{ day: DAY, source: SOURCE_EDGE, host: 'git.talos-cloud.local', path: '/', views: 1 }],
        visitors: [{ day: DAY, source: SOURCE_EDGE, host: 'git.talos-cloud.local', visitorHash: 'abc' }],
      }),
    /boom/,
  );
  assert.equal(pool.calls.some(([sql]) => sql === 'ROLLBACK'), true);
  assert.equal(pool.calls.some(([sql]) => sql === 'COMMIT'), false);
  assert.equal(pool.releases, 1);
});

test('forgetMember erases raw views, member rollups and visitor hashes', async () => {
  let deletedHashes = null;
  const pool = recordingPool((sql, params) => {
    if (sql.startsWith('SELECT DISTINCT day')) return { rows: [{ day: '2026-12-18' }, { day: DAY }] };
    if (sql.startsWith('DELETE FROM page_views')) return { rowCount: 3 };
    if (sql.startsWith('DELETE FROM usage_daily')) return { rowCount: 2 };
    if (sql.startsWith('DELETE FROM usage_visitors')) {
      deletedHashes = params[0];
      return { rowCount: 4 };
    }
    return { rowCount: 0 };
  });
  const answer = await forgetMember(pool, 'user1@talos-cloud.local', 'secret');
  assert.deepEqual(answer, { removed: true, raw: 3, daily: 2, visitors: 4 });
  assert.equal(pool.calls[0][0], 'BEGIN');
  assert.equal(pool.calls[pool.calls.length - 1][0], 'COMMIT');
  assert.equal(pool.releases, 1);
  assert.deepEqual(deletedHashes, [
    visitorHash('secret', '2026-12-18', memberIdentity('user1@talos-cloud.local')),
    visitorHash('secret', DAY, memberIdentity('user1@talos-cloud.local')),
  ]);
});

test('forgetMember rolls back and rethrows when a delete fails', async () => {
  const pool = recordingPool((sql) => {
    if (sql.startsWith('DELETE FROM usage_daily')) throw new Error('erase failed');
    if (sql.startsWith('SELECT DISTINCT day')) return { rows: [{ day: DAY }] };
    return { rowCount: 1 };
  });
  await assert.rejects(() => forgetMember(pool, 'user1@talos-cloud.local', 'secret'), /erase failed/);
  assert.equal(pool.calls.some(([sql]) => sql === 'ROLLBACK'), true);
  assert.equal(pool.calls.some(([sql]) => sql === 'COMMIT'), false);
  assert.equal(pool.releases, 1);
});

test('forgetMember does nothing for an empty login', async () => {
  const pool = recordingPool();
  assert.deepEqual(await forgetMember(pool, '', 'secret'), { removed: false });
  assert.equal(pool.calls.length, 0);
});

test('finaliseUsage counts finished days and prunes past retention', async () => {
  const pool = recordingPool((sql) => {
    if (sql.startsWith('INSERT INTO usage_visitor_days')) return { rowCount: 2 };
    if (sql.startsWith('DELETE FROM usage_visitors')) return { rowCount: 5 };
    if (sql.startsWith('DELETE FROM page_views')) return { rowCount: 7 };
    return {};
  });
  const answer = await finaliseUsage(pool, DAY);
  assert.deepEqual(answer, { finalised: 2, prunedVisitors: 5, prunedViews: 7 });
  assert.equal(pool.calls.length, 3);
  assert.match(pool.calls[0][0], /WHERE day < \$1::date/);
  assert.match(pool.calls[0][0], /ON CONFLICT \(day, source, host\) DO UPDATE/);
  assert.deepEqual(pool.calls[1][1], [DAY, RETENTION_DAYS]);
  assert.deepEqual(pool.calls[2][1], [DAY, RETENTION_DAYS]);
});

test('queryUsage fills every day of the range and sums rollups', async () => {
  const pool = usagePool({
    dailyViews: [{ day: '2026-12-18', views: '12' }],
    final: [{ day: '2026-12-17', visitors: '4' }],
    live: [{ day: DAY, visitors: '3' }],
    hosts: [{ host: 'talos-cloud.local', views: '10' }, { host: 'git.talos-cloud.local', views: '2' }],
    paths: [{ host: 'talos-cloud.local', path: '/', views: '8' }],
    members: [{ login: 'user1@talos-cloud.local', views: '5' }],
  });
  const answer = await queryUsage(pool, { days: '3', host: '' }, new Date(`${DAY}T12:00:00Z`));
  assert.equal(answer.from, '2026-12-17');
  assert.equal(answer.to, DAY);
  assert.deepEqual(answer.days, [
    { day: '2026-12-17', views: 0, visitors: 4 },
    { day: '2026-12-18', views: 12, visitors: 0 },
    { day: DAY, views: 0, visitors: 3 },
  ]);
  assert.deepEqual(answer.hosts, [
    { host: 'talos-cloud.local', views: 10 },
    { host: 'git.talos-cloud.local', views: 2 },
  ]);
  assert.deepEqual(answer.paths, [{ host: 'talos-cloud.local', path: '/', views: 8 }]);
  assert.deepEqual(answer.members, [{ login: 'user1@talos-cloud.local', views: 5 }]);
  const pathsQuery = pool.calls.find(([sql]) => sql.includes('GROUP BY host, path'));
  assert.match(pathsQuery[0], new RegExp(`LIMIT ${MAX_LIST}`));
  assert.deepEqual(pathsQuery[1], ['2026-12-17', DAY]);
  // The unfiltered visitor count reads the day-level (`*`) hash set.
  const finalQuery = pool.calls.find(
    ([sql]) => sql.includes('FROM usage_visitor_days') && sql.includes('GROUP BY day'),
  );
  assert.deepEqual(finalQuery[1], ['2026-12-17', DAY, '*']);
  const liveQuery = pool.calls.find(([sql]) => sql.includes('FROM usage_visitors u'));
  assert.match(liveQuery[0], /AND u\.host = \$3/);
  assert.deepEqual(liveQuery[1], ['2026-12-17', DAY, '*']);
});

test('queryUsage sums distinct visitor sets per day across hosts, not per host', async () => {
  const pool = usagePool({
    final: [{ day: DAY, visitors: '9' }],
  });
  const answer = await queryUsage(pool, {}, new Date(`${DAY}T12:00:00Z`));
  assert.equal(answer.days.find((day) => day.day === DAY).visitors, 9);
  const finalQuery = pool.calls.find(
    ([sql]) => sql.includes('FROM usage_visitor_days') && sql.includes('GROUP BY day'),
  );
  assert.match(finalQuery[0], /AND host = \$3/);
  assert.notEqual(finalQuery[1][2], 'talos-cloud.local');
});

test('queryUsage applies the host filter to every filtered query', async () => {
  const pool = usagePool();
  await queryUsage(pool, { days: 7, host: 'git.talos-cloud.local' }, new Date(`${DAY}T12:00:00Z`));
  const filtered = pool.calls.filter(([sql]) => sql.includes('host = $3'));
  assert.equal(filtered.length, 5);
  for (const [, params] of filtered) {
    assert.deepEqual(params, ['2026-12-13', DAY, 'git.talos-cloud.local']);
  }
  const hostsQuery = pool.calls.find(([sql]) => sql.includes('GROUP BY host ORDER BY'));
  assert.deepEqual(hostsQuery[1], ['2026-12-13', DAY]);
});

test('queryUsage refuses a bad range or host before querying', async () => {
  const pool = recordingPool();
  assert.deepEqual(await queryUsage(pool, { days: 'many' }), { error: 'days' });
  assert.deepEqual(await queryUsage(pool, { host: 'not a host' }), { error: 'host' });
  assert.equal(pool.calls.length, 0);
});
