// How strong a password looks, as a number from 0 to 1.
//
// Length carries most of it, because length is what costs an attacker most;
// variety adds the rest. Nothing here measures real entropy — the bar is a hint,
// not a guarantee, and the server never refuses a password for being weak.

const CLASSES = [/[a-z]/, /[A-Z]/, /[0-9]/, /[^A-Za-z0-9]/];
const LENGTH_FOR_FULL = 16;

export function passwordStrength(password) {
  const value = String(password || '');
  if (!value) return 0;

  const length = Math.min(value.length / LENGTH_FOR_FULL, 1) * 0.6;
  const kinds = CLASSES.filter((pattern) => pattern.test(value)).length;
  const variety = (kinds / CLASSES.length) * 0.4;

  return Math.min(1, Number((length + variety).toFixed(3)));
}
