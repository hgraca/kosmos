// Reads the gateway's environment once at boot. Remote environments with their
// own object storage use Hetzner; local and demo front Garage.
function configFromEnv(env = process.env) {
  const environment = env.TALOS_CLOUD_ENV || 'local';
  const backend =
    env.GATEWAY_BACKEND || (environment === 'staging' || environment === 'prod' ? 'hetzner' : 'garage');
  const number = (value, fallback) => {
    const n = Number(value);
    return Number.isInteger(n) && n > 0 ? n : fallback;
  };
  return {
    environment,
    backend,
    s3Port: number(env.S3_PORT, 9000),
    adminPort: number(env.ADMIN_PORT, 9001),
    stateFile: env.STATE_FILE || '/state/state.json',
    quotasFile: env.QUOTAS_FILE || '/etc/talos-cloud/bucket-quotas.json',
    adminToken: env.ADMIN_TOKEN || '',
    garage: {
      adminUrl: env.GARAGE_ADMIN_URL || 'http://garage:3903',
      adminToken: env.GARAGE_ADMIN_TOKEN || '',
      s3Url: env.GARAGE_S3_URL || 'http://garage:3900',
      region: env.GARAGE_S3_REGION || 'garage',
      upstreamKeyName: env.GARAGE_UPSTREAM_KEY_NAME || 's3-gateway-upstream',
    },
    hetzner: {
      endpoint: env.HETZNER_S3_ENDPOINT || 'https://nbg1.your-objectstorage.com',
      region: env.HETZNER_S3_REGION || 'nbg1',
      accessKeyId: env.HETZNER_S3_ACCESS_KEY || '',
      secretAccessKey: env.HETZNER_S3_SECRET_KEY || '',
    },
  };
}

module.exports = { configFromEnv };
