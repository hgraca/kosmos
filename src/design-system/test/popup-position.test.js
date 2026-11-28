import assert from 'node:assert/strict';
import test from 'node:test';

import { popupPosition } from '../js/popup-position.mjs';

const WIDTH = 460;
const HEIGHT = 640;

const screen = (over = {}) => ({
  availLeft: 0,
  availTop: 0,
  availWidth: 1920,
  availHeight: 1040,
  ...over,
});

const window = (over = {}) => ({
  screen: screen(),
  screenX: 0,
  screenY: 0,
  outerWidth: 1920,
  outerHeight: 1040,
  ...over,
});

test('centres on the screen when it reports its origin', () => {
  assert.deepEqual(popupPosition(window(), WIDTH, HEIGHT), {
    left: 730,
    top: 200,
  });
});

test('centres on the second screen, not on the primary one', () => {
  const second = window({ screen: screen({ availLeft: 1920 }), screenX: 2400 });
  assert.deepEqual(popupPosition(second, WIDTH, HEIGHT), {
    left: 2650,
    top: 200,
  });
});

test('keeps the negative origin of a screen placed left of the primary one', () => {
  const left = window({ screen: screen({ availLeft: -1920 }), screenX: -1200 });
  assert.deepEqual(popupPosition(left, WIDTH, HEIGHT), {
    left: -1190,
    top: 200,
  });
});

test('centres on the window when the browser reports no screen origin', () => {
  const noOrigin = window({
    screen: screen({ availLeft: undefined, availTop: undefined }),
    screenX: 100,
    screenY: 80,
    outerWidth: 1200,
    outerHeight: 800,
  });
  assert.deepEqual(popupPosition(noOrigin, WIDTH, HEIGHT), {
    left: 470,
    top: 160,
  });
});

test('centres on the window inside a screen with a menu bar', () => {
  const menuBar = window({
    screen: screen({ availLeft: undefined, availTop: undefined, availWidth: 1920, availHeight: 1040 }),
    screenX: 300,
    screenY: 200,
    outerWidth: 1000,
    outerHeight: 700,
  });
  assert.deepEqual(popupPosition(menuBar, WIDTH, HEIGHT), {
    left: 570,
    top: 230,
  });
});

test('rounds to whole pixels', () => {
  const odd = window({ screen: screen({ availWidth: 1367, availHeight: 769 }) });
  const { left, top } = popupPosition(odd, WIDTH, HEIGHT);
  assert.ok(Number.isInteger(left) && Number.isInteger(top), `${left} / ${top}`);
});
