// The password bar: a hint, not a gate. It never refuses a password.
const test = require('node:test');
const assert = require('node:assert/strict');

const load = () => import('../../design-system/js/password-strength.mjs');

test('an empty field is empty', async () => {
  const { passwordStrength } = await load();
  assert.equal(passwordStrength(''), 0);
  assert.equal(passwordStrength(null), 0);
});

test('length moves it more than anything else', async () => {
  const { passwordStrength } = await load();
  const short = passwordStrength('abc');
  const long = passwordStrength('abcdefghijkl');
  assert.ok(long > short, 'twelve characters must beat three');
  assert.ok(long < 1);
});

test('variety adds to it', async () => {
  const { passwordStrength } = await load();
  const plain = passwordStrength('abcdefghijklmnop');
  const mixed = passwordStrength('Abcdefgh1jklmnop!');
  assert.ok(mixed > plain, 'the same length, more kinds, must score higher');
});

test('it tops out at one, never above', async () => {
  const { passwordStrength } = await load();
  assert.equal(passwordStrength('abcdefghijklmnop'), 0.6 + 0.1);
  assert.equal(passwordStrength('Abcdefgh1jklmnop!'), 1);
  assert.equal(passwordStrength('x'.repeat(200) + 'Ab1!'), 1);
});

test('a five-word passphrase scores as strong', async () => {
  const { passwordStrength } = await load();
  assert.ok(passwordStrength('burrow maple coffee gull eagle') >= 0.65);
});
