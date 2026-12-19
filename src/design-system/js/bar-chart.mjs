// Draws bars into a BarChart frame; the markup and classes stay the frame's.

/**
 * Scales a list of bars to percentages of the tallest one.
 *
 * @param {Array<{ label: string, value: number, hint?: string }>} bars
 * @returns {Array<{ label: string, value: number, percent: number, hint: string }>}
 */
export function chartScale(bars) {
  const list = Array.isArray(bars) ? bars : [];
  const peak = list.reduce((max, bar) => Math.max(max, Number(bar && bar.value) || 0), 0);
  return list.map((bar) => {
    const value = Number(bar && bar.value) || 0;
    const scaled = peak > 0 ? Math.round((value / peak) * 100) : 0;
    const percent = value > 0 ? Math.max(1, Math.min(100, scaled)) : 0;
    return {
      label: String((bar && bar.label) || ''),
      value,
      percent,
      hint: String((bar && bar.hint) || ''),
    };
  });
}

/**
 * Replaces the bars inside a BarChart frame with the given values.
 *
 * @param {Element | null} container
 * @param {Array<{ label: string, value: number, hint?: string }>} bars
 * @param {{ label?: string }} [options]
 */
export function renderBars(container, bars, options = {}) {
  if (!container) return;
  const template = container.querySelector('template[data-bar-template]');
  if (!template) return;
  container.setAttribute('role', 'img');
  if (options.label) container.setAttribute('aria-label', options.label);
  for (const old of container.querySelectorAll('[data-bar]')) old.remove();
  for (const bar of chartScale(bars)) {
    const fragment = template.content.cloneNode(true);
    const column = fragment.querySelector('[data-bar]');
    const fill = fragment.querySelector('[data-bar-fill]');
    if (!column || !fill) continue;
    column.setAttribute('title', bar.hint || `${bar.label}: ${bar.value}`);
    column.setAttribute('data-bar', bar.label);
    fill.style.height = `${bar.percent}%`;
    container.append(fragment);
  }
}
