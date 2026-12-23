// Runs one seed pass inside the cluster on demand.
//
// The seeder CronJob runs the same script on its own every minute and shares a
// lease with every other seed pass. A test that needs a seed step now (a data
// export is built by one) creates the CronJob's own job with a lock wait, so it
// waits for the pass in flight and then does its own.

const path = require('node:path');
const { execFileSync } = require('node:child_process');

// The suite runs from tests/e2e; the cluster credentials live at the repo root.
const KUBECONFIG = path.resolve(__dirname, '../../../.kube/config');

function kubectl(args, options = {}) {
  return execFileSync('kubectl', ['--kubeconfig', KUBECONFIG, '-n', 'talos-cloud', ...args], {
    encoding: 'utf8',
    ...options,
  });
}

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const SKIPPED = 'another run holds the platform lock';

/** One seed job, waited for; tells whether it skipped on the lease. */
async function seedOnce({ timeoutMs, lockWaitSeconds }) {
  const name = `e2e-seed-${Date.now().toString(36)}`;
  const cron = JSON.parse(kubectl(['get', 'cronjob', 'seeder', '-o', 'json']));
  const template = cron.spec.jobTemplate;
  const job = {
    apiVersion: 'batch/v1',
    kind: 'Job',
    metadata: {
      name,
      namespace: cron.metadata.namespace,
      labels: template.metadata?.labels,
    },
    spec: { ...template.spec },
  };
  job.spec.ttlSecondsAfterFinished = 300;
  job.spec.template.spec.containers[0].env = [
    ...(job.spec.template.spec.containers[0].env || []),
    { name: 'SEED_LOCK_WAIT_SECONDS', value: String(lockWaitSeconds) },
  ];

  kubectl(['create', '-f', '-'], { input: JSON.stringify(job) });
  try {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const state = JSON.parse(kubectl(['get', 'job', name, '-o', 'json'])).status || {};
      if ((state.succeeded || 0) >= 1) {
        const log = kubectl(['logs', `job/${name}`, '--tail=20']);
        return log.includes(SKIPPED) ? 'skipped' : 'done';
      }
      if ((state.failed || 0) >= 1) {
        throw new Error('the seed pass failed');
      }
      await pause(1000);
    }
    throw new Error('the seed pass did not complete in time');
  } finally {
    // Also on timeout: a job left running holds the platform lease and its ttl
    // only starts once it finishes.
    try {
      kubectl(['delete', 'job', name, '--ignore-not-found'], { stdio: 'ignore' });
    } catch {
      // The original failure matters more than the cleanup.
    }
  }
}

/**
 * Runs a seed pass and waits for it to finish. The lease wait and the pass
 * share the budget: 120s of waiting leaves 300s for the pass itself. A pass
 * that skipped on the lease is tried once more; a timeout or failure ends it.
 *
 * @param {{timeoutMs?: number, lockWaitSeconds?: number, attempts?: number}} options
 */
async function runSeedPass({ timeoutMs = 420_000, lockWaitSeconds = 120, attempts = 2 } = {}) {
  for (let attempt = 0; attempt < attempts; attempt += 1) {
    if ((await seedOnce({ timeoutMs, lockWaitSeconds })) === 'done') {
      return;
    }
  }
  throw new Error('another seed pass kept holding the platform lock');
}

module.exports = { runSeedPass };
