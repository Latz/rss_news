/** Tolerant RSS 2.0 / Atom / RDF parser (no XML library). Port of feedparse.nim. */
import { type Story, newStory, storyId, truncRunes } from './types.js';

const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const TAG_END = new Set(['>', ' ', '\t', '\r', '\n', '/']);

function daysFromCivil(y: number, m: number, d: number): number {
  if (m <= 2) y--;
  const era = Math.floor(y / 400);
  const yoe = y - era * 400;
  const mp = (m + 9) % 12;
  const doy = Math.floor((153 * mp + 2) / 5) + d - 1;
  const doe = yoe * 365 + Math.floor(yoe / 4) - Math.floor(yoe / 100) + doy;
  return era * 146097 + doe - 719468;
}

function zoneSecs(z: string): number {
  switch (z.toUpperCase()) {
    case '': case 'GMT': case 'UT': case 'UTC': case 'Z': return 0;
    case 'EST': return -5 * 3600;
    case 'EDT': return -4 * 3600;
    case 'CST': return -6 * 3600;
    case 'CDT': return -5 * 3600;
    case 'MST': return -7 * 3600;
    case 'MDT': return -6 * 3600;
    case 'PST': return -8 * 3600;
    case 'PDT': return -7 * 3600;
  }
  if (z.length >= 3 && (z[0] === '+' || z[0] === '-')) {
    const sign = z[0] === '-' ? -1 : 1;
    const s = z.slice(1).replace(':', '');
    const h = parseInt(s.slice(0, 2), 10);
    const m = s.length >= 4 ? parseInt(s.slice(2, 4), 10) : 0;
    if (!Number.isNaN(h) && !Number.isNaN(m)) return sign * (h * 3600 + m * 60);
  }
  return 0;
}

function num(x: string): number {
  if (!/^\d+$/.test(x)) throw new Error('nan');
  return parseInt(x, 10);
}

/** RFC 822 and ISO 8601 -> unix seconds, 0 on failure. */
export function parseDate(raw: string): number {
  const s = raw.trim();
  if (s.length < 8) return 0;
  try {
    if (/\d/.test(s[0]!) && s.length >= 10 && s[4] === '-') {
      const y = num(s.slice(0, 4));
      const mo = num(s.slice(5, 7));
      const d = num(s.slice(8, 10));
      let h = 0, mi = 0, sec = 0, off = 0;
      if (s.length >= 16 && 'Tt '.includes(s[10]!)) {
        h = num(s.slice(11, 13));
        mi = num(s.slice(14, 16));
        let p = 16;
        if (s.length >= 19 && s[16] === ':') { sec = num(s.slice(17, 19)); p = 19; }
        if (p < s.length && s[p] === '.') { p++; while (p < s.length && /\d/.test(s[p]!)) p++; }
        if (p < s.length) off = zoneSecs(s.slice(p).trim());
      }
      return daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + sec - off;
    }
    const tk = s.replace(/,/g, ' ').split(/\s+/).filter(Boolean);
    if (tk.length > 0 && /[A-Za-z]/.test(tk[0]![0]!)) tk.shift();
    if (tk.length < 4) return 0;
    const d = num(tk[0]!);
    const mon = MONTHS.indexOf(tk[1]!.slice(0, 3).toLowerCase());
    if (mon < 0) return 0;
    let y = num(tk[2]!);
    if (y < 100) y += y < 70 ? 2000 : 1900;
    const hms = tk[3]!.split(':');
    const h = num(hms[0]!);
    const mi = hms.length > 1 ? num(hms[1]!) : 0;
    const sec = hms.length > 2 ? num(hms[2]!) : 0;
    const off = tk.length > 4 ? zoneSecs(tk[4]!) : 0;
    return daysFromCivil(y, mon + 1, d) * 86400 + h * 3600 + mi * 60 + sec - off;
  } catch {
    return 0;
  }
}

const NAMED_ENT: Record<string, string> = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', hellip: '…', mdash: '—', ndash: '–',
  rsquo: '’', lsquo: '‘', ldquo: '“', rdquo: '”', copy: '©', raquo: '»', laquo: '«',
};

export function decodeEntities(s: string): string {
  if (!s.includes('&')) return s;
  let out = '';
  let i = 0;
  while (i < s.length) {
    if (s[i] === '&') {
      const semi = s.indexOf(';', i + 1);
      if (semi > i + 1 && semi - i <= 10) {
        const name = s.slice(i + 1, semi);
        let rep = '';
        if (name[0] === '#') {
          const n = name[1] === 'x' || name[1] === 'X' ? parseInt(name.slice(2), 16) : parseInt(name.slice(1), 10);
          if (n > 0 && n < 0x110000) rep = String.fromCodePoint(n);
        } else rep = NAMED_ENT[name] ?? '';
        if (rep) { out += rep; i = semi + 1; continue; }
      }
    }
    out += s[i];
    i++;
  }
  return out;
}

function stripTags(s: string): string {
  if (!s.includes('<')) return s;
  let out = '';
  let depth = 0;
  for (const c of s) {
    if (c === '<') { depth++; out += ' '; }
    else if (c === '>') { if (depth > 0) depth--; }
    else if (depth === 0) out += c;
  }
  return out;
}

function unCdata(s: string): [string, boolean] {
  const t = s.trim();
  return t.startsWith('<![CDATA[') && t.endsWith(']]>') ? [t.slice(9, t.length - 3), true] : [s, false];
}

function collapse(s: string): string {
  return s.replace(/[ \t\r\n ]+/g, ' ').trim();
}

function cleanText(raw: string, html: boolean): string {
  let [t, cd] = unCdata(raw);
  if (!cd) t = decodeEntities(t);
  if (html || cd || t.includes('<')) t = stripTags(t);
  return collapse(decodeEntities(t));
}

interface Tag { found: boolean; attrs: string; content: string; next: number }

function findTag(b: string, name: string, start = 0): Tag {
  const res: Tag = { found: false, attrs: '', content: '', next: 0 };
  let pos = start;
  const open = '<' + name;
  for (;;) {
    const i = b.indexOf(open, pos);
    if (i < 0) return res;
    const c = i + open.length;
    if (c >= b.length) return res;
    if (!TAG_END.has(b[c]!)) { pos = c; continue; }
    const gt = b.indexOf('>', c);
    if (gt < 0) return res;
    res.found = true;
    if (b[gt - 1] === '/') {
      res.attrs = b.slice(c, gt - 1);
      res.next = gt + 1;
    } else {
      res.attrs = b.slice(c, gt);
      const e = b.indexOf('</' + name + '>', gt + 1);
      if (e < 0) res.next = gt + 1;
      else { res.content = b.slice(gt + 1, e); res.next = e + name.length + 3; }
    }
    return res;
  }
}

function attr(attrs: string, name: string): string {
  let p = 0;
  for (;;) {
    const i = attrs.indexOf(name + '=', p);
    if (i < 0) return '';
    if (i > 0 && !' \t\r\n'.includes(attrs[i - 1]!)) { p = i + 1; continue; }
    const q = i + name.length + 1;
    if (q >= attrs.length) return '';
    const quote = attrs[q]!;
    if (quote !== '"' && quote !== "'") return '';
    const e = attrs.indexOf(quote, q + 1);
    if (e < 0) return '';
    return decodeEntities(attrs.slice(q + 1, e));
  }
}

function* blocks(xml: string, name: string): Generator<string> {
  let pos = 0;
  const open = '<' + name;
  const close = '</' + name + '>';
  for (;;) {
    const i = xml.indexOf(open, pos);
    if (i < 0) return;
    const c = i + open.length;
    if (c >= xml.length) return;
    if (!TAG_END.has(xml[c]!)) { pos = c; continue; }
    const e = xml.indexOf(close, c);
    if (e < 0) return;
    yield xml.slice(c, e);
    pos = e + close.length;
  }
}

function itemLink(b: string): string {
  let pos = 0;
  let alt = '';
  for (;;) {
    const t = findTag(b, 'link', pos);
    if (!t.found) break;
    pos = t.next;
    const href = attr(t.attrs, 'href');
    const txt = cleanText(t.content, false).trim();
    if (txt.startsWith('http')) return txt;
    if (href) {
      const rel = attr(t.attrs, 'rel');
      if (rel === '' || rel === 'alternate') return href;
      if (!alt && rel !== 'self' && rel !== 'replies' && rel !== 'enclosure') alt = href;
    }
  }
  return alt;
}

/** Stories come back with `feed` = 0; the caller assigns the feed index. */
export function parseFeed(xmlIn: string, feedUrl: string, now: number): Story[] {
  const x = xmlIn.startsWith('﻿') ? xmlIn.slice(1) : xmlIn;
  const isAtom = x.includes('<entry') && !x.includes('<item');
  const out: Story[] = [];
  for (const blk of blocks(x, isAtom ? 'entry' : 'item')) {
    const s = newStory();
    s.title = cleanText(findTag(blk, 'title').content, false);
    s.link = itemLink(blk);
    let guid = cleanText(findTag(blk, 'guid').content, false);
    if (!guid) guid = cleanText(findTag(blk, 'id').content, false);
    if (!s.link && guid.startsWith('http')) s.link = guid;
    if (!s.title) s.title = s.link;
    if (!s.title) continue;
    for (const dt of ['pubDate', 'published', 'dc:date', 'updated', 'date']) {
      const t = findTag(blk, dt);
      if (t.found) {
        s.t = parseDate(cleanText(t.content, false));
        if (s.t > 0) break;
      }
    }
    if (s.t <= 0 || s.t > now) s.t = now;
    let sm = findTag(blk, 'description');
    for (const alt of ['summary', 'content:encoded', 'content']) {
      if (sm.found && sm.content.trim()) break;
      sm = findTag(blk, alt);
    }
    s.summary = truncRunes(cleanText(sm.content, true), 500);
    s.title = truncRunes(s.title, 300);
    s.id = storyId(feedUrl, guid, s.link, s.title);
    out.push(s);
  }
  return out;
}
