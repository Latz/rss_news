/** Palette and small drawing helpers shared by the panes. */
import { fit } from '../types.js';

export const C = {
  bg: '#0d0e11', panel: '#101216', bar: '#0a0b0d', row: '#14171c', line: '#1f232b', text: '#c9d1d9',
  bright: '#f0f6fc', dim: '#6e7681', dimmer: '#3d434c', accent: '#58a6ff', sel: '#16273d', selDim: '#151a22',
  zebra: '#14161b', hot: '#ff7b3a', good: '#3fb950', bad: '#f85149', warn: '#d29922', star: '#f2cc60',
};

const SPARK = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'];

/** Bars for `vals`, folded down to at most `width` characters (summing neighbours). */
export function spark(vals: number[], width = vals.length): string {
  let v = vals;
  if (width < vals.length) {
    const k = Math.ceil(vals.length / width);
    v = [];
    for (let i = 0; i < vals.length; i += k) v.push(vals.slice(i, i + k).reduce((a, b) => a + b, 0));
  }
  const mx = Math.max(1, ...v);
  return v.map((x) => (x === 0 ? '▁' : SPARK[Math.min(7, Math.max(0, Math.ceil((x / mx) * 8) - 1))]!)).join('');
}

const STOPS: [number, number][] = [[0, 0xff5722], [900, 0xff9800], [3600, 0xffca28], [21600, 0x9ccc65], [86400, 0x26a69a], [259200, 0x546e7a]];

const hex = (n: number) => '#' + n.toString(16).padStart(6, '0');

/** Age -> heat colour (fresh = orange-red, old = grey-blue). */
export function heat(age: number): string {
  const last = STOPS[STOPS.length - 1]!;
  if (age >= last[0]) return hex(last[1]);
  for (let i = 1; i < STOPS.length; i++) {
    if (age < STOPS[i]![0]) {
      const [t0, c0] = STOPS[i - 1]!;
      const [t1, c1] = STOPS[i]!;
      const t = (age - t0) / (t1 - t0);
      const ch = (sh: number) => Math.round(((c0 >> sh) & 255) * (1 - t) + ((c1 >> sh) & 255) * t);
      return hex((ch(16) << 16) | (ch(8) << 8) | ch(0));
    }
  }
  return hex(last[1]);
}

/** Fixed-width cell: truncated with an ellipsis, padded with spaces. */
export function cell(s: string, w: number, right = false): string {
  const t = fit(s, w);
  const pad = ' '.repeat(Math.max(0, w - Array.from(t).length));
  return right ? pad + t : t + pad;
}
