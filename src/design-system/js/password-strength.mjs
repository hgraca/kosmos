// How strong a password looks, as a number from 0 to 1.
//
// The guess is bits of entropy: how large the alphabet being drawn from is,
// times how long the password is, discounted when the same few characters are
// repeated. Length alone rated a four-word `burrow maple coffee gull` the same
// as a short mixed string, which is not true.

const CLASSES = [
  { pattern: /[a-z]/, size: 26 },
  { pattern: /[A-Z]/, size: 26 },
  { pattern: /[0-9]/, size: 10 },
  { pattern: /[^A-Za-z0-9]/, size: 33 },
];

// 80 bits is full: enough for a login password nobody is going to guess.
const FULL_BITS = 80;
// Repetition is not length: `aaaaaaaaaaaa` is one choice, not twelve, so the
// length counted is bounded by how many different characters were used.
const LENGTH_PER_DISTINCT = 4;

export function passwordStrength(password) {
  const value = String(password || '');
  if (!value) return 0;

  const alphabet = CLASSES.filter(({ pattern }) => pattern.test(value)).reduce(
    (total, { size }) => total + size,
    0,
  );
  if (!alphabet) return 0;

  const distinct = new Set(value).size;
  const counted = Math.min(value.length, distinct * LENGTH_PER_DISTINCT);
  const bits = counted * Math.log2(alphabet);

  return Math.min(1, Number((bits / FULL_BITS).toFixed(3)));
}
