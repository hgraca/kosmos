/*
 * Theme runtime for Talos Cloud applications.
 *
 * One place resolves the visitor's choice — `light`, `dark`, or `auto` — and
 * applies it to the root element. `auto` follows the sun at the visitor's
 * location: geolocation is requested only when they pick it, never on load, and
 * a plain 07:00–19:00 local estimate covers a refusal or an unsupported device.
 *
 * The choice is also mirrored into a cookie on the parent domain, which is how
 * it reaches the identity pages at their own hostname; see `shareChoice`.
 */

const STORAGE_KEY = 'talos-cloud-theme';
const PLACE_KEY = 'talos-cloud-theme-place';
const COOKIE_NAME = 'talos-cloud-theme';
const COOKIE_MAX_AGE = 60 * 60 * 24 * 365;
const RECHECK_MS = 15 * 60 * 1000;
const MODES = ['light', 'dark', 'auto'];

const read = (key) => {
  try {
    return JSON.parse(localStorage.getItem(key) || 'null');
  } catch (error) {
    return null;
  }
};

const write = (key, value) => {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch (error) {
    /* private mode: the choice simply does not persist */
  }
};

/**
 * The choice must reach the identity provider, which answers on its own
 * hostname, and localStorage does not cross origins. A cookie on the shared
 * parent domain is the one transport that survives every redirect of a sign-in,
 * so the site mirrors the choice there for the login theme to read.
 */
const parentDomain = () => {
  const host = location.hostname;
  // An IP or a bare `localhost` has no parent to share a cookie with.
  if (!host.includes('.') || /^[\d.]+$/.test(host)) return null;
  return host.split('.').length > 2 ? host.split('.').slice(-2).join('.') : host;
};

const shareChoice = (variant, mode) => {
  const domain = parentDomain();
  if (!domain) return;
  try {
    // The resolved mode, never `auto`: only this origin knows the place.
    document.cookie = `${COOKIE_NAME}=${variant}:${mode}; path=/; domain=${domain}; max-age=${COOKIE_MAX_AGE}; samesite=lax`;
  } catch (error) {
    /* a blocked cookie only costs the identity pages their variant */
  }
};

export function readChoice() {
  const saved = read(STORAGE_KEY) || {};
  return {
    variant: typeof saved.variant === 'string' ? saved.variant : null,
    mode: MODES.includes(saved.mode) ? saved.mode : 'light',
    resolved: saved.resolved,
  };
}

/** Sunrise and sunset for a moment and a place, using the standard sunrise equation. */
export function sunTimes(date, lat, lon) {
  const rad = Math.PI / 180;
  // The day count is anchored at noon UTC: a midnight anchor lands a day early.
  const noon = Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate(), 12);
  const days = Math.floor((noon - Date.UTC(2000, 0, 1, 12)) / 86400000) + 0.0008;
  const meanSolar = days - lon / 360;
  const anomaly = (357.5291 + 0.98560028 * meanSolar) % 360;
  const centre =
    1.9148 * Math.sin(anomaly * rad) +
    0.02 * Math.sin(2 * anomaly * rad) +
    0.0003 * Math.sin(3 * anomaly * rad);
  const longitude = (anomaly + centre + 180 + 102.9372) % 360;
  const transit =
    2451545.0 +
    meanSolar +
    0.0053 * Math.sin(anomaly * rad) -
    0.0069 * Math.sin(2 * longitude * rad);
  const sinDeclination = Math.sin(longitude * rad) * Math.sin(23.4397 * rad);
  const cosDeclination = Math.cos(Math.asin(sinDeclination));
  const cosHour =
    (Math.sin(-0.833 * rad) - Math.sin(lat * rad) * sinDeclination) /
    (Math.cos(lat * rad) * cosDeclination);

  const toDate = (julian) => new Date((julian - 2440587.5) * 86400000);
  if (cosHour > 1) return { polar: 'night' };
  if (cosHour < -1) return { polar: 'day' };

  const hours = Math.acos(cosHour) / rad;
  return { sunrise: toDate(transit - hours / 360), sunset: toDate(transit + hours / 360) };
}

/** True while the sun is up. Returns null when the place is unknown. */
export function isDaylight(date, place) {
  if (!place) return null;
  const { sunrise, sunset, polar } = sunTimes(date, place.lat, place.lon);
  if (polar) return polar === 'day';
  return date >= sunrise && date <= sunset;
}

const looksLikeDay = (date) => date.getHours() >= 7 && date.getHours() < 19;

export function resolveMode(mode, place, now = new Date()) {
  if (mode !== 'auto') return mode;
  const daylight = isDaylight(now, place);
  return (daylight === null ? looksLikeDay(now) : daylight) ? 'light' : 'dark';
}

function requestPlace() {
  return new Promise((resolve) => {
    if (!navigator.geolocation) return resolve(read(PLACE_KEY));
    navigator.geolocation.getCurrentPosition(
      (position) => {
        const place = { lat: position.coords.latitude, lon: position.coords.longitude };
        write(PLACE_KEY, place);
        resolve(place);
      },
      () => resolve(read(PLACE_KEY)),
      { timeout: 8000, maximumAge: 6 * 60 * 60 * 1000 },
    );
  });
}

function paintPicker(choice) {
  const picker = document.querySelector('[data-theme-picker]');
  if (!picker) return;
  picker.querySelectorAll('[data-variant]').forEach((button) => {
    button.setAttribute('aria-pressed', String(button.dataset.variant === choice.variant));
  });
  picker.querySelectorAll('[data-mode]').forEach((button) => {
    button.setAttribute('aria-pressed', String(button.dataset.mode === choice.mode));
  });
  // Name the chip for a screen reader; skip a
  // choice the picker does not offer.
  const trigger = picker.querySelector('[data-theme-trigger]');
  if (!trigger) return;
  const name = (attr) =>
    picker.querySelector(`[${attr}][aria-pressed="true"]`)?.getAttribute('aria-label');
  const parts = [name('data-variant'), name('data-mode')].filter(Boolean).join(', ');
  trigger.setAttribute(
    'aria-label',
    parts ? `Design variant and mode: ${parts}` : 'Design variant and mode',
  );
}

export function applyTheme(choice, place) {
  const root = document.documentElement;
  if (choice.variant) root.dataset.talos-cloud = choice.variant;
  const resolved = resolveMode(choice.mode, place);
  root.dataset.modeChoice = choice.mode;
  root.dataset.mode = resolved;
  shareChoice(root.dataset.talos-cloud || 'slate', resolved);
  if (choice.mode === 'auto') write(STORAGE_KEY, { ...choice, resolved });
  return resolved;
}

let started = false;

export function initTheme() {
  if (started) return;
  started = true;

  let choice = readChoice();
  // Record the variant in force, so a later reload keeps it rather than the markup default.
  if (!choice.variant) choice = { ...choice, variant: document.documentElement.dataset.talos-cloud };
  applyTheme(choice, read(PLACE_KEY));
  paintPicker(choice);

  const picker = document.querySelector('[data-theme-picker]');
  if (picker) {
    picker.addEventListener('click', async (event) => {
      const button = event.target.closest('button');
      if (!button) return;
      // The opener carries neither choice, so stop here.
      if (!button.dataset.variant && !button.dataset.mode) return;
      if (button.dataset.variant) choice = { ...choice, variant: button.dataset.variant };
      if (button.dataset.mode) choice = { ...choice, mode: button.dataset.mode };
      write(STORAGE_KEY, choice);
      paintPicker(choice);
      applyTheme(choice, read(PLACE_KEY));
      if (choice.mode === 'auto' && !read(PLACE_KEY)) {
        const place = await requestPlace();
        if (place) applyTheme(choice, place);
      }
    });
  }

  const recheck = () => {
    if (choice.mode === 'auto') applyTheme(choice, read(PLACE_KEY));
  };
  window.setInterval(recheck, RECHECK_MS);
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) recheck();
  });
}
