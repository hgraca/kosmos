// The header signs in through a popup and out in place; every page that shows
// session-owned content waits for the same events and reads the session the same
// way. One ask outranks the one before it: a slow answer must never repaint a
// page whose session has already moved on.

/**
 * Watches the portal session and hands each answer to `show`, or null when the
 * visitor is signed out. `onError` paints a failed request (which is not the
 * same as a signed-out visitor). Returns a `refresh` function for a page that
 * changes something the session carries.
 */
export function watchSession(show, onError) {
  let ask = 0;
  const refresh = async () => {
    const mine = ++ask;
    try {
      const response = await fetch('/login/session', { headers: { accept: 'application/json' } });
      const session = await response.json();
      if (mine !== ask) return;
      show(session.signedIn ? session : null);
    } catch {
      if (mine !== ask) return;
      // A failure is not a signed-out visitor: the page says so, if it can.
      if (onError) onError();
    }
  };

  window.addEventListener('message', (event) => {
    if (event.origin !== window.location.origin) return;
    if (event.data && event.data.type === 'talos-cloud-signed-in') refresh();
  });

  // Signing out empties the page and voids any answer still in flight, so
  // whoever uses this browser next never sees who was here before.
  window.addEventListener('talos-cloud-signed-out', () => {
    ask += 1;
    show(null);
    refresh();
  });

  refresh();
  return refresh;
}
