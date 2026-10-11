/** Shared data types and tiny helpers. Story ids are 16-char hex strings (the Nim app's uint64 ids). */

export interface Story {
  id: string;
  feed: number;
  t: number; // unix publish time
  cover: number; // number of distinct sources covering the same topic
  sig: Uint32Array | null; // 256-bit token signature (recent stories only)
  read: boolean;
  star: boolean;
  aiDone: boolean;
  timeless: boolean;
  score: number; // AI importance in hundredths (100..1000), 0 = not rated
  aiTries: number;
  ctype: number; // index into ContentTypes
  lead: string; // id of the story this one was folded into ("" = own lead)
  title: string;
  link: string;
  summary: string;
  cat: string;
  aiSum: string;
  hero: string;
  low?: string; // lowercase title, filled lazily (search / exclusion matching)
}

/** Lowercase title, computed once per story. */
export function lowTitle(s: Story): string {
  return s.low ??= s.title.toLowerCase();
}

export type FeedStatus = 'new' | 'loading' | 'ok' | 'err';

export interface Feed {
  name: string;
  url: string;
  cat: string;
  status: FeedStatus;
  err: string;
  lastFetch: number;
  nextFetch: number;
  etag: string;
  lastMod: string;
  unread: number;
  total: number;
  spark: number[]; // stories per hour, oldest first (24)
  color: string; // #rrggbb
  ms: number;
}

export function newStory(p: Partial<Story> = {}): Story {
  return {
    id: '', feed: 0, t: 0, cover: 0, sig: null, read: false, star: false, aiDone: false, timeless: false,
    score: 0, aiTries: 0, ctype: 0, lead: '', title: '', link: '', summary: '', cat: '', aiSum: '', hero: '',
    ...p,
  };
}

export function newFeed(p: Partial<Feed> & { name: string; url: string; cat: string }): Feed {
  return {
    status: 'new', err: '', lastFetch: 0, nextFetch: 0, etag: '', lastMod: '', unread: 0, total: 0,
    spark: new Array(24).fill(0), color: feedColor(p.name), ms: 0, ...p,
  };
}

/** FNV-1a 64 on two 32-bit halves (no BigInt per byte). prime = 2^40 + 0x1b3. */
export function fnv64(s: string): bigint {
  let lo = 0x84222325; // offset basis 0xcbf29ce484222325
  let hi = 0xcbf29ce4;
  for (const b of Buffer.from(s, 'utf8')) {
    lo = (lo ^ b) >>> 0;
    const p = lo * 0x1b3; // < 2^41, exact
    const carry = Math.floor(p / 0x100000000);
    hi = ((hi * 0x1b3 + carry + ((lo << 8) >>> 0)) % 0x100000000) >>> 0;
    lo = p % 0x100000000;
  }
  return (BigInt(hi) << 32n) | BigInt(lo);
}

export function idHex(h: bigint): string {
  return h.toString(16).padStart(16, '0');
}

export function storyId(feedUrl: string, guid: string, link: string, title: string): string {
  return idHex(fnv64(feedUrl + '|' + (guid.length > 0 ? guid : link + title)));
}

/** Truncate to `cols` code points, appending an ellipsis when cut. */
export function fit(s: string, cols: number): string {
  if (cols <= 0) return '';
  if (s.length <= cols) return s;
  const a = Array.from(s);
  if (a.length <= cols) return s;
  if (cols === 1) return '…';
  return a.slice(0, cols - 1).join('') + '…';
}

export function truncRunes(s: string, n: number): string {
  if (s.length <= n) return s;
  const a = Array.from(s);
  return a.length <= n ? s : a.slice(0, n).join('') + '…';
}

export function wrap(s: string, cols: number): string[] {
  const out: string[] = [];
  let line = '';
  let ll = 0;
  for (const w of s.split(/\s+/).filter(Boolean)) {
    let word = Array.from(w);
    if (word.length > cols) {
      if (ll > 0) { out.push(line); line = ''; ll = 0; }
      while (word.length > cols) { out.push(word.slice(0, cols).join('')); word = word.slice(cols); }
      line = word.join('');
      ll = word.length;
      continue;
    }
    if (ll === 0) { line = w; ll = word.length; }
    else if (ll + 1 + word.length <= cols) { line += ' ' + w; ll += 1 + word.length; }
    else { out.push(line); line = w; ll = word.length; }
  }
  if (ll > 0) out.push(line);
  return out;
}

function hsl(h: number, s: number, l: number): string {
  const f = (n: number) => {
    const k = (n + h / 30) % 12;
    const a = s * Math.min(l, 1 - l);
    return l - a * Math.max(-1, Math.min(Math.min(k - 3, 9 - k), 1));
  };
  const c = (v: number) => Math.floor(v * 255).toString(16).padStart(2, '0');
  return '#' + c(f(0)) + c(f(8)) + c(f(4));
}

export function feedColor(name: string): string {
  return hsl(Number(fnv64(name) % 360n), 0.55, 0.68);
}

export function hostOf(u: string): string {
  let s = u;
  const p = s.indexOf('://');
  if (p >= 0) s = s.slice(p + 3);
  const m = s.search(/[/?:]/);
  if (m >= 0) s = s.slice(0, m);
  return s.startsWith('www.') ? s.slice(4) : s;
}

export function ageStr(s: number): string {
  if (s < 60) return 'now';
  if (s < 3600) return Math.floor(s / 60) + 'm';
  if (s < 86400) return Math.floor(s / 3600) + 'h';
  if (s < 86400 * 14) return Math.floor(s / 86400) + 'd';
  return Math.floor(s / 86400 / 7) + 'w';
}

export const nowUnix = (): number => Math.floor(Date.now() / 1000);
