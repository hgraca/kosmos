// The generated passphrase: five words the person can read and retype.
const test = require('node:test');
const assert = require('node:assert/strict');

// The design system ships ES modules; the test runner is CommonJS.
const load = () => import('../../design-system/js/passphrase.mjs');

test('five words, separated by spaces', async () => {
  const { passphrase } = await load();
  const generated = passphrase();
  const words = generated.split(' ');
  assert.equal(words.length, 5);
  assert.equal(generated, words.join(' '));
});

test('every word is one of the list, and the list is 256 long', async () => {
  const { passphrase, WORDS } = await load();
  // 256 is what makes one random byte an unbiased pick; a different length
  // would silently weight the first words and leave the rest unreachable.
  assert.equal(WORDS.length, 256);
  assert.equal(new Set(WORDS).size, 256, 'a repeated word would skew the pick');
  for (const word of passphrase().split(' ')) {
    assert.ok(WORDS.includes(word), `${word} is not in the list`);
    assert.match(word, /^[a-z]+$/, `${word} must be typeable`);
  }
});

test('a longer passphrase asks for more words', async () => {
  const { passphrase } = await load();
  assert.equal(passphrase(8).split(' ').length, 8);
});

test('two passphrases are not the same', async () => {
  const { passphrase } = await load();
  const many = new Set(Array.from({ length: 20 }, () => passphrase()));
  assert.ok(many.size > 1, 'the pick must come from the platform generator');
});
