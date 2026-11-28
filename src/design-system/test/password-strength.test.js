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
  const mixed = passwordStrength('Abcdefgh1jklmnop');
  assert.ok(mixed > plain, 'the same length, more kinds, must score higher');
});

test('repeating one character is not length', async () => {
  const { passwordStrength } = await load();
  assert.ok(passwordStrength('aaaaaaaaaaaaaaaaaaaa') < 0.3);
  assert.ok(passwordStrength('a'.repeat(200)) < 0.3);
});

test('it tops out at one, never above', async () => {
  const { passwordStrength } = await load();
  assert.equal(passwordStrength('Abcdefgh1jklmnop!'), 1);
  assert.equal(passwordStrength('x'.repeat(200) + 'Ab1!'), 1);
  assert.ok(passwordStrength('abcdefghijklmnop') < 1);
});

test('a generated passphrase fills the bar', async () => {
  const { passwordStrength } = await load();
  for (const sample of [
    'burrow maple coffee gull eagle',
    'mosaic moth needle locket hammock',
    'compass galley brass daisy compass',
  ]) {
    assert.equal(passwordStrength(sample), 1, sample);
  }
});
