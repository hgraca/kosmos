// Time-based one-time codes, for the second-factor spec.
//
// Keycloak's enrolment page hands the page a TOTP secret and expects back the
// six-digit code an authenticator app would compute from it. This is that
// computation: RFC 6238 (TOTP) over RFC 4226 (HOTP), SHA-1, six digits and
// thirty-second steps — the provider's defaults.

const crypto = require('node:crypto');

const BASE32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

function base32Decode(encoded) {
  const clean = String(encoded).toUpperCase().replace(/\s+/g, '').replace(/=+$/, '');
  let bits = 0;
  let buffer = 0;
  const bytes = [];
  for (const character of clean) {
    const index = BASE32.indexOf(character);
    if (index < 0) throw new Error(`not base32: ${character}`);
    buffer = (buffer << 5) | index;
    bits += 5;
    if (bits >= 8) {
      bytes.push((buffer >>> (bits - 8)) & 0xff);
      bits -= 8;
    }
  }
  return Buffer.from(bytes);
}

function hotp(secret, counter, digits = 6) {
  const message = Buffer.alloc(8);
  message.writeBigUInt64BE(BigInt(counter));
  const digest = crypto.createHmac('sha1', base32Decode(secret)).update(message).digest();
  const offset = digest[digest.length - 1] & 0x0f;
  const binary =
    ((digest[offset] & 0x7f) << 24) |
    (digest[offset + 1] << 16) |
    (digest[offset + 2] << 8) |
    digest[offset + 3];
  return String(binary % 10 ** digits).padStart(digits, '0');
}

function totp(secret, options = {}) {
  const { at = Date.now(), period = 30, digits = 6 } = options;
  return hotp(secret, Math.floor(at / 1000 / period), digits);
}

module.exports = { base32Decode, hotp, totp };
