/*
 * Applies the visitor's Talos Cloud design choice to Argo CD.
 *
 * Argo CD's UI is a single-page application whose index.html is embedded in
 * the server binary, so there is no server template hook (the way Forgejo has
 * `header.tmpl`). The theme proxy in front of the server injects this script
 * before `</head>` instead, so it still runs before the first paint.
 *
 * The choice comes from `?talos-cloud-theme=<variant>[:<mode>]` on the URL
 * first — a link can carry a theme without touching the cookie — then from
 * the `talos-cloud-theme=<variant>:<mode>` cookie the site mirrors onto the
 * shared parent domain. Without either, the variant is Slate and the mode is
 * left to the operating system, exactly as the site itself does. A query
 * choice is mirrored back into the cookie so it survives following a link.
 */
(function () {
  'use strict';

  var VARIANTS = ['slate', 'zinc', 'nord', 'dracula', 'night', 'safe', 'contrast'];
  var COOKIE_NAME = 'talos-cloud-theme';
  var COOKIE_MAX_AGE = 60 * 60 * 24 * 365;

  function parse(raw) {
    var choice = { variant: null, mode: null };
    if (!raw) return choice;
    var parts = String(raw).split(':');
    if (VARIANTS.indexOf(parts[0]) !== -1) choice.variant = parts[0];
    if (parts[1] === 'dark' || parts[1] === 'light') choice.mode = parts[1];
    return choice;
  }

  var query = null;
  try {
    query = new URLSearchParams(window.location.search).get(COOKIE_NAME);
  } catch (error) {
    query = null;
  }

  var cookie = null;
  var match = document.cookie.match(/(?:^|;\s*)talos-cloud-theme=([^;]*)/);
  if (match) {
    try {
      cookie = decodeURIComponent(match[1]);
    } catch (error) {
      // A malformed cookie is ignored; the default variant still applies.
      cookie = null;
    }
  }

  var chosen = parse(query || cookie);
  var variant = chosen.variant || 'slate';
  var mode = chosen.mode;

  var root = document.documentElement;
  var dark = window.matchMedia('(prefers-color-scheme: dark)');
  root.setAttribute('data-talos-cloud', variant);
  if (mode) {
    root.setAttribute('data-mode', mode);
    root.style.colorScheme = mode;
  } else {
    // No explicit mode: the tokens follow the OS and keep native controls in step.
    var sync = function () {
      root.style.colorScheme = dark.matches ? 'dark' : 'light';
    };
    sync();
    if (dark.addEventListener) dark.addEventListener('change', sync);
  }

  // Re-share a query choice on the platform's parent domain, the same way the
  // site's own theme runtime does, so the identity pages and every sibling
  // application follow the visitor. A variant-only query is stored with the
  // mode resolved now, because the cookie format is always variant:mode.
  if (query) {
    var resolvedMode = mode || (dark.matches ? 'dark' : 'light');
    var host = window.location.hostname;
    var labels = host.split('.');
    if (host.indexOf('.') !== -1 && !/^[\d.]+$/.test(host)) {
      var domain = labels.length > 2 ? labels.slice(-2).join('.') : host;
      try {
        document.cookie =
          COOKIE_NAME +
          '=' +
          variant +
          ':' +
          resolvedMode +
          '; path=/; domain=' +
          domain +
          '; max-age=' +
          COOKIE_MAX_AGE +
          '; samesite=lax';
      } catch (error) {
        /* a blocked cookie only costs the other surfaces the variant */
      }
    }
  }
})();
