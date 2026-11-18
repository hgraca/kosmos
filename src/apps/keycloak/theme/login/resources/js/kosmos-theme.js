/*
 * Applies the visitor's Kosmos design choice to the identity pages.
 *
 * The site saves the choice in localStorage, which is scoped to the site's own
 * origin and therefore invisible here: the identity provider answers on its own
 * hostname. The design system's runtime mirrors the same choice into a
 * `kosmos-theme=<variant>:<mode>` cookie on the shared parent domain, and this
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
