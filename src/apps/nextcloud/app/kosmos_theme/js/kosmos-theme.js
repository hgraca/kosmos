/*
 * Applies the visitor's Kosmos design choice to Nextcloud.
 *
 * The choice lives in a `kosmos-theme=<variant>:<mode>` cookie on the shared
 * parent domain, which every Kosmos surface reads: the site writes it, this file
 * sets the two attributes the generated token sheet switches on. The default is
 * the platform's own variant in light, so a visitor who has not chosen anything
 * still sees Kosmos rather than Nextcloud's palette.
 *
 * Nextcloud's own light/dark switch is deliberately not consulted: one product
 * means one place where the look is chosen.
 */
(function () {
  'use strict';

  var VARIANTS = ['slate', 'zinc', 'nord', 'dracula', 'night', 'safe', 'contrast'];
  var variant = 'slate';
  var mode = 'light';

  var match = document.cookie.match(/(?:^|;\s*)kosmos-theme=([^;]*)/);
  if (match) {
    var parts = decodeURIComponent(match[1]).split(':');
    if (VARIANTS.indexOf(parts[0]) !== -1) variant = parts[0];
    if (parts[1] === 'dark' || parts[1] === 'light') mode = parts[1];
  }

  var root = document.documentElement;
  root.setAttribute('data-kosmos', variant);
  root.setAttribute('data-mode', mode);
})();
