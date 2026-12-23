/*
 * Applies the visitor's Talos Cloud design choice to the identity pages.
 *
 * The site saves the choice in localStorage, which is scoped to the site's own
 * origin and therefore invisible here: the identity provider answers on its own
 * hostname. The design system's runtime mirrors the same choice into a
 * `talos-cloud-theme=<variant>:<mode>` cookie on the shared parent domain, and this
 * reads it back and sets the two attributes the generated tokens.css switches
 * on. It runs in <head>, before the first paint, so the page never flashes the
 * default variant.
 *
 * The mode is already resolved there (an `auto` choice is written as the light
 * or dark it resolved to), because resolving `auto` needs the visitor's place,
 * which only the site holds.
 */
(function () {
  'use strict';

  var VARIANTS = ['slate', 'zinc', 'nord', 'dracula', 'night', 'safe', 'contrast'];
  var variant = 'slate';
  var mode = 'light';

  var match = document.cookie.match(/(?:^|;\s*)talos-cloud-theme=([^;]*)/);
  if (match) {
    var parts = decodeURIComponent(match[1]).split(':');
    if (VARIANTS.indexOf(parts[0]) !== -1) variant = parts[0];
    if (parts[1] === 'dark' || parts[1] === 'light') mode = parts[1];
  }

  var root = document.documentElement;
  root.setAttribute('data-talos-cloud', variant);
  root.setAttribute('data-mode', mode);
})();

/*
 * The portal opens this page in a popup sized for a form that is not this one,
 * which leaves a tall window around a small card. Fit the window to the card,
 * with 10px of margin on every side. `resizeTo` takes the outer size, so the
 * browser's chrome is measured and added back. A narrower window can make the
 * card taller, so the height is measured a second time once the width is set.
 */
(function () {
  'use strict';
  if (window.name.indexOf('talos-cloud-sign-in') !== 0 || !window.opener) return;

  var chrome = function () {
    return {
      width: Math.max(0, window.outerWidth - window.innerWidth),
      height: Math.max(0, window.outerHeight - window.innerHeight),
    };
  };

  // The shell stretches to the window, so it cannot be measured: the card and the
  // footer are what the page is. Their box plus 10px a side is the window.
  var content = function () {
    var parts = document.querySelectorAll(
      '.talos-cloud-card, .talos-cloud-footer-band, .talos-cloud-note-row, .talos-cloud-card-footer',
    );
    var box = { width: 0, height: 0 };
    for (var i = 0; i < parts.length; i += 1) {
      var rect = parts[i].getBoundingClientRect();
      if (!rect.width) continue;
      box.width = Math.max(box.width, rect.width);
      box.height = Math.max(box.height, rect.bottom);
    }
    return box;
  };

  var fit = function (width) {
    var box = content();
    if (!box.height) return;
    var frame = chrome();
    var target = width || Math.ceil(box.width + 20 + frame.width);
    window.resizeTo(target, Math.ceil(box.height + 20 + frame.height));
    return target;
  };

  var settle = function () {
    var width = fit(0);
    if (width) window.setTimeout(function () { fit(width); }, 80);
  };

  if (document.readyState === 'complete') settle();
  else window.addEventListener('load', settle);
})();
