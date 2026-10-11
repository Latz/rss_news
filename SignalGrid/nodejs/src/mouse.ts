/**
 * Mouse support: xterm SGR mouse reports (CSI ? 1000 h, ? 1006 h) are cut out of the raw input and turned into events.
 */

export interface MouseEvent { type: 'down' | 'wheel'; dir: number; x: number; y: number; dbl: boolean }

// ESC [ < button ; x ; y (M = press / motion, m = release)
const SGR = /\x1b\[<(\d+);(\d+);(\d+)([Mm])/g;
const DBL_MS = 400;

export function parseMouse(chunk: string, lastClick: { x: number; y: number; t: number }, now = Date.now()):
  { events: MouseEvent[]; rest: string } {
  const events: MouseEvent[] = [];
  const rest = chunk.replace(SGR, (_m, b: string, x: string, y: string, fin: string) => {
    const code = parseInt(b, 10);
    const cx = parseInt(x, 10);
    const cy = parseInt(y, 10);
    if (code & 32) return ''; // motion
    if (code & 64) {
      if (fin === 'M') events.push({ type: 'wheel', dir: (code & 1) === 0 ? -1 : 1, x: cx, y: cy, dbl: false });
      return '';
    }
    if (fin === 'M' && (code & 3) === 0) { // left button press
      const dbl = lastClick.x === cx && lastClick.y === cy && now - lastClick.t <= DBL_MS;
      Object.assign(lastClick, dbl ? { t: 0 } : { x: cx, y: cy, t: now });
      events.push({ type: 'down', dir: 0, x: cx, y: cy, dbl });
    }
    return '';
  });
  return { events, rest };
}
