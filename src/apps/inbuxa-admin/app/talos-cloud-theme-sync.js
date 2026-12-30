/*
 * Keeps the console on the Talos Cloud theme choice.
 *
 * The shared cookie reader has already set data-talos-cloud and data-mode on
 * the root. The console's own boot code writes a data-palette attribute and
 * toggles the .dark class from localStorage or the operating system; this
 * keeps those neutralised: data-palette is cleared and .dark mirrors the
 * design-system mode. The console's own palette picker and theme toggle thus
 * have no effect.
 */
(function () {
  'use strict';

  var root = document.documentElement;

  function applyTheme() {
    var mode = root.getAttribute('data-mode') === 'dark' ? 'dark' : 'light';
    if (root.hasAttribute('data-palette')) {
      root.removeAttribute('data-palette');
    }
    if (root.classList.contains('dark') !== (mode === 'dark')) {
      root.classList.toggle('dark', mode === 'dark');
    }
  }

  applyTheme();
  document.addEventListener('DOMContentLoaded', applyTheme);
  if (typeof MutationObserver === 'function') {
    new MutationObserver(applyTheme).observe(root, {
      attributes: true,
      attributeFilter: ['class', 'data-palette', 'data-mode'],
    });
  }
})();
