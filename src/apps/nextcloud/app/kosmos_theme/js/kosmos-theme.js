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

  // Mirror the mode onto Nextcloud's body attrs;
  // dark rules read them; body mapping outranks.
  var theme = mode === 'dark' ? 'dark' : 'light';

  function applyNextcloudTheme() {
    var body = document.body;
    if (!body) {
      return;
    }
    var highContrast = false;
    var supplementary = [];
    Array.prototype.slice.call(body.attributes).forEach(function (attribute) {
      if (attribute.name.indexOf('data-theme-') === 0) {
        var id = attribute.name.slice('data-theme-'.length);
        body.removeAttribute(attribute.name);
        if (id === 'light-highcontrast' || id === 'dark-highcontrast') {
          highContrast = true;
        } else if (id === 'opendyslexic' || id === 'reduced-motion') {
          supplementary.push(id);
        }
      }
    });
    var primary = highContrast ? theme + '-highcontrast' : theme;
    body.setAttribute('data-theme-' + primary, '');
    supplementary.forEach(function (id) {
      body.setAttribute('data-theme-' + id, '');
    });
    body.setAttribute('data-themes', [primary].concat(supplementary).join(','));
  }

  if (document.body) {
    applyNextcloudTheme();
  } else {
    document.addEventListener('DOMContentLoaded', applyNextcloudTheme);
  }
})();
