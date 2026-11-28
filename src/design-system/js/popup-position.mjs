/**
 * Where a popup is placed, in the virtual-desktop coordinates `window.open` takes.
 *
 * `left`/`top` are measured from the primary screen's top-left, while
 * `screen.availWidth`/`availHeight` describe a single screen — the one the window
 * is on. Centring on the size alone therefore lands on the primary monitor as soon
 * as a second one exists. Where the browser reports the screen's own origin
 * (`availLeft`/`availTop`), centre inside that screen; otherwise centre on the
 * window, which is always on the screen the person is looking at.
 */
export function popupPosition(win, width, height) {
  const screen = win.screen;
  const hasOrigin = Number.isFinite(screen.availLeft) && Number.isFinite(screen.availTop);

  const area = hasOrigin
    ? { x: screen.availLeft, y: screen.availTop, w: screen.availWidth, h: screen.availHeight }
    : { x: win.screenX, y: win.screenY, w: win.outerWidth, h: win.outerHeight };

  return {
    left: Math.round(area.x + (area.w - width) / 2),
    top: Math.round(area.y + (area.h - height) / 2),
  };
}
