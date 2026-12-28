// The in-cluster S3 gateway: one administration API and one S3 data endpoint
// for member buckets, in front of Garage (local/demo) or Hetzner Object Storage
// (staging/prod).
const http = require('node:http');
const { configFromEnv } = require('./config');
const { Store } = require('./store');
const { Upstream } = require('./upstream');
const { createAdminHandler } = require('./admin');
const { createS3Handler } = require('./s3proxy');

function createGateway(env = process.env) {
  const config = configFromEnv(env);
  const store = new Store({ file: config.stateFile, quotasFile: config.quotasFile });
  const upstream = new Upstream(config);
  const adminServer = http.createServer(createAdminHandler({ config, store, upstream }));
  const s3Server = http.createServer(createS3Handler({ store, upstream }));
  return {
    config,
    store,
    upstream,
    adminServer,
    s3Server,
    async reconcileUsage() {
      const buckets = store.listBuckets();
      if (buckets.length === 0) return;
      await upstream.ready();
      for (const bucket of buckets) {
        const usage = await upstream.bucketUsage(bucket);
        store.replaceUsage(bucket.id, usage);
        for (const [uploadId, upload] of Object.entries(store.uploadsOf(bucket.id))) {
          if (!upload.key) continue;
          const parts = await upstream.listParts(bucket, upload.key, uploadId);
          if (parts === null) store.clearUpload(bucket.id, uploadId, { persist: false });
          else store.replaceUploadParts(bucket.id, uploadId, parts, { persist: false });
        }
      }
      store.persist();
    },
    async listen({ adminPort = config.adminPort, s3Port = config.s3Port } = {}) {
      // Reconcile the persisted usage counters with the backend before serving:
      // a crash between a backend write and the counter persist must not leave
      // a bucket able to exceed its quota after restart.
      await this.reconcileUsage();
      await new Promise((resolve) => adminServer.listen(adminPort, '0.0.0.0', resolve));
      await new Promise((resolve) => s3Server.listen(s3Port, '0.0.0.0', resolve));
      return { adminPort: adminServer.address().port, s3Port: s3Server.address().port };
    },
    async close() {
      await Promise.all([
        new Promise((resolve) => adminServer.close(resolve)),
        new Promise((resolve) => s3Server.close(resolve)),
      ]);
    },
  };
}

if (require.main === module) {
  const gateway = createGateway();
  gateway
    .listen()
    .then(({ adminPort, s3Port }) =>
      console.log(`[s3-gateway] admin :${adminPort}, s3 :${s3Port} (${gateway.config.backend} backend)`),
    )
    .catch((error) => {
      console.error(`[s3-gateway] ${error.message}`);
      process.exit(1);
    });
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.on(signal, () => {
      gateway.close().then(() => process.exit(0));
    });
  }
}

module.exports = { createGateway };
