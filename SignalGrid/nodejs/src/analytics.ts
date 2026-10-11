/** Topic coverage ("how many sources mention this") and related-story lookup. Port of analytics.nim. */
import { type Story } from './types.js';

const STOP = new Set(['that', 'this', 'with', 'from', 'have', 'will', 'your', 'about', 'after', 'what',
  'when', 'into', 'more', 'been', 'than', 'their', 'they', 'over', 'says', 'just', 'were', 'does',
  'could', 'would', 'should', 'here', 'there', 'which', 'while', 'being', 'also', 'only',
  'make', 'makes', 'made', 'first', 'year', 'years', 'week', 'news', 'report', 'reports']);

export function tokens(title: string): string[] {
  const result: string[] = [];
  let cur = '';
  const flush = () => {
    if (cur.length >= 4 && !STOP.has(cur) && !result.includes(cur)) result.push(cur);
    cur = '';
  };
  for (let i = 0; i < title.length; i++) {
    const c = title.charCodeAt(i);
    if ((c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c === 45) cur += title[i]; // a-z 0-9 -
    else if (c >= 65 && c <= 90) cur += String.fromCharCode(c + 32); // A-Z
    else flush(); // anything else (incl. non-ASCII, surrogates) separates tokens
  }
  flush();
  return result;
}

export const SIG_WINDOW = 1500;

/** Low 8 bits of fnv64(t): they depend only on the low byte of the state, so plain ints give the exact value. */
function fnvLow8(t: string): number {
  let h = 0x25; // low byte of the offset basis 0xcbf29ce484222325
  for (const b of Buffer.from(t, 'utf8')) h = ((h ^ b) * 0xb3) & 0xff; // low byte of the prime 0x100000001b3
  return h;
}

function sigOf(toks: string[]): Uint32Array {
  const sig = new Uint32Array(8);
  for (const t of toks) {
    const b = fnvLow8(t);
    sig[b >> 5]! |= 1 << (b & 31);
  }
  return sig;
}

function popcount(v: number): number {
  v -= (v >>> 1) & 0x55555555;
  v = (v & 0x33333333) + ((v >>> 2) & 0x33333333);
  return (((v + (v >>> 4)) & 0x0f0f0f0f) * 0x01010101) >>> 24;
}

/** cover = number of distinct feeds with a story sharing >= 2 meaningful title tokens. `stories` is newest-first. */
export function recomputeCover(stories: Story[], now: number): void {
  const post = new Map<string, number[]>();
  const toks: string[][] = [];
  for (let i = 0; i < stories.length; i++) {
    const s = stories[i]!;
    s.cover = 0;
    if (now - s.t > 48 * 3600 || i >= SIG_WINDOW) {
      for (let j = i + 1; j < stories.length; j++) stories[j]!.cover = 0;
      break;
    }
    toks.push(tokens(s.title));
    s.sig = sigOf(toks[i]!);
    for (const t of toks[i]!) {
      const l = post.get(t);
      if (l) l.push(i); else post.set(t, [i]);
    }
  }
  for (let i = 0; i < toks.length; i++) {
    const overlap = new Map<number, number>();
    for (const t of toks[i]!) {
      const l = post.get(t)!;
      if (l.length > 60) continue; // too generic to be a signal
      for (const j of l) if (j !== i) overlap.set(j, (overlap.get(j) ?? 0) + 1);
    }
    const feeds = new Set<number>([stories[i]!.feed]);
    let found = false;
    for (const [j, c] of overlap) {
      if (c >= 2 && stories[j]!.feed !== stories[i]!.feed) { feeds.add(stories[j]!.feed); found = true; }
    }
    if (found) stories[i]!.cover = Math.min(feeds.size, 99);
  }
}

export function related(stories: Story[], sel: number, limit = 6): number[] {
  const base = tokens(stories[sel]!.title);
  if (base.length === 0) return [];
  const bs = sigOf(base);
  const scored: [number, number][] = [];
  const n = Math.min(stories.length, SIG_WINDOW);
  for (let i = 0; i < n; i++) {
    const s = stories[i]!;
    if (i === sel || !s.sig) continue;
    if (Math.abs(s.t - stories[sel]!.t) > 72 * 3600) continue;
    if (s.feed === stories[sel]!.feed) continue;
    let bits = 0;
    for (let k = 0; k < 8; k++) bits += popcount(bs[k]! & s.sig[k]!);
    if (bits < 2) continue;
    let shared = 0;
    for (const t of tokens(s.title)) if (base.includes(t)) shared++;
    if (shared >= 2) scored.push([shared, i]);
  }
  scored.sort((a, b) => b[0] - a[0] || a[1] - b[1]);
  return scored.slice(0, limit).map((x) => x[1]);
}
