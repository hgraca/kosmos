const test = require('node:test');
const assert = require('node:assert/strict');

const { chartScale, renderBars } = require('../js/bar-chart.mjs');

function fakeChart() {
  const bars = [];
  const element = (attrs = {}) => ({
    attrs,
    style: {},
    setAttribute(name, value) {
      this.attrs[name] = String(value);
    },
    getAttribute(name) {
      return this.attrs[name];
    },
  });
  return {
    attrs: {},
    bars,
    setAttribute(name, value) {
      this.attrs[name] = String(value);
    },
    getAttribute(name) {
      return this.attrs[name];
    },
    querySelector(selector) {
      if (selector !== 'template[data-bar-template]') return null;
      return {
        content: {
          cloneNode: () => {
            const column = element();
            const fill = element();
            column.remove = () => {
              const at = bars.indexOf(column);
              if (at >= 0) bars.splice(at, 1);
            };
            return {
              column,
              fill,
              querySelector(sel) {
                if (sel === '[data-bar]') return column;
                if (sel === '[data-bar-fill]') return fill;
                return null;
              },
            };
          },
        },
      };
    },
    querySelectorAll(selector) {
      return selector === '[data-bar]' ? bars.slice() : [];
    },
    append(fragment) {
      fragment.column.fill = fragment.fill;
      bars.push(fragment.column);
    },
  };
}

test('renderBars draws, labels and replaces bars', () => {
  const container = fakeChart();
  renderBars(container, [{ label: 'd1', value: 5, hint: 'five' }], { label: 'Views' });
  assert.equal(container.attrs.role, 'img');
  assert.equal(container.attrs['aria-label'], 'Views');
  assert.equal(container.bars.length, 1);
  assert.equal(container.bars[0].getAttribute('title'), 'five');
  assert.equal(container.bars[0].getAttribute('data-bar'), 'd1');

  renderBars(container, [
    { label: 'd1', value: 1 },
    { label: 'd2', value: 1000 },
  ]);
  assert.equal(container.bars.length, 2);
  assert.equal(container.bars[0].getAttribute('title'), 'd1: 1');
  const heights = container.bars.map((bar) => bar.fill.style.height);
  assert.deepEqual(heights, ['1%', '100%']);
});

test('bars are scaled to percentages of the tallest value', () => {
  assert.deepEqual(
    chartScale([
      { label: '2026-12-17', value: 5, hint: 'five' },
      { label: '2026-12-18', value: 10 },
      { label: '2026-12-19', value: 0 },
    ]),
    [
      { label: '2026-12-17', value: 5, percent: 50, hint: 'five' },
      { label: '2026-12-18', value: 10, percent: 100, hint: '' },
      { label: '2026-12-19', value: 0, percent: 0, hint: '' },
    ],
  );
});

test('an empty or zero series draws no height and tolerates junk input', () => {
  assert.deepEqual(chartScale([]), []);
  assert.deepEqual(chartScale(null), []);
  assert.deepEqual(chartScale([{ label: 'a', value: 0 }]), [
    { label: 'a', value: 0, percent: 0, hint: '' },
  ]);
  assert.deepEqual(chartScale([{ label: 'a', value: -4 }]), [
    { label: 'a', value: -4, percent: 0, hint: '' },
  ]);
});
