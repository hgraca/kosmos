// Runs one seed pass inside the cluster on demand.
//
// The seeder CronJob runs the same script on its own every minute and shares a
// lease with every other seed pass. A test that needs a seed step now (a data
// export is built by one) creates the CronJob's own job with a lock wait, so it
// does its pass instead of leaving it to the next tick.

const path = require('node:path');
const { execFileSync } = require('node:child_process');

// The suite runs from tests/e2e; the cluster credentials live at the repo root.
const KUBECONFIG = path.resolve(__dirname, '../../../.kube/config');

function kubectl(args, options = {}) {
  return execFileSync('kubectl', ['--kubeconfig', KUBECONFIG, '-n', 'kosmos', ...args], {
    encoding: 'utf8',
    ...options,
  });
}

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Creates a job from the seeder CronJob's template, waits for it to finish and
 * removes it. The cron's job gives up when another seed holds the lease; this
 * one waits for it instead (SEED_LOCK_WAIT_SECONDS).
 *
 * @param {{timeoutMs?: number, lockWaitSeconds?: number}} options
 */
async function runSeedPass({ timeoutMs = 120_000, lockWaitSeconds = 60 } = {}) {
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
  delete job.spec.ttlSecondsAfterFinished;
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
        return;
      }
      if ((state.failed || 0) >= 1) {
        throw new Error('the seed pass failed');
      }
      await pause(1000);
    }
    throw new Error('the seed pass did not complete in time');
  } finally {
    kubectl(['delete', 'job', name, '--ignore-not-found'], { stdio: 'ignore' });
  }
}

module.exports = { runSeedPass };
