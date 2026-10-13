/** Draws the whole UI into a Screen (port of the former Ink components). */
import { type Store } from '../store.js';
import { type Engine } from '../engine.js';
import { type Screen, strWidth } from './screen.js';
import { aiProblem, CONTENT_TYPES, effInt, usageLine } from '../ai.js';
import { related } from '../analytics.js';
import { ageStr, fit, hostOf, nowUnix, wrap } from '../types.js';
import { C, heat, spark } from '../ui/theme.js';

const SPINNER = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'];
export const spinner = (frame: number): string => SPINNER[frame % SPINNER.length]!;

const AGE_W = 5, SRC_W = 12, COV_W = 4, AI_W = 3;

/** related() scans the whole signal window: redo it only when the selection or the analytics change. */
let relCache = { store: null as Store | null, gen: -1, idx: -1, len: -1, rel: [] as number[] };

/** Paints a left-to-right run of segments; returns the end x. */
type Seg = [text: string, fg?: string, bold?: boolean];
function run(sc: Screen, x: number, y: number, segs: Seg[], bg?: string, maxX?: number): number {
  for (const [t, fg, bold] of segs) x = sc.text(x, y, t, fg, bg, bold ?? false, maxX);
  return x;
}

/** Pads / truncates to exactly `w` cells (by display width). */
function cellText(s: string, w: number, right = false): string {
  let t = fit(s, w);
  while (strWidth(t) > w) t = fit(t, Array.from(t).length - 1);
  const pad = ' '.repeat(Math.max(0, w - strWidth(t)));
  return right ? pad + t : t + pad;
}

function paneTitle(sc: Screen, x: number, y: number, w: number, title: string, color: string): void {
  sc.fill(x, y, w, 1, C.row);
  sc.text(x + 1, y, title, color, C.row, true, x + w);
}

// ---------------------------------------------------------------- header
function drawHeader(sc: Screen, s: Store, e: Engine, frame: number): void {
  const w = sc.w;
  const now = new Date();
  const clock = `${String(now.getHours()).padStart(2, '0')}:${String(now.getMinutes()).padStart(2, '0')}`;
  let unread = 0, ok = 0, bad = 0;
  for (const f of s.feeds) {
    unread += f.unread;
    if (f.status === 'ok') ok++;
    else if (f.status === 'err') bad++;
  }
  sc.fill(0, 0, w, 1, C.bar);
  let x = run(sc, 1, 0, [['SIGNALGRID', C.accent, true], ['  ' + clock + '  48h ', C.dim], [spark(s.gspark, w >= 110 ? 48 : 24), C.hot]], C.bar);
  const loading = e.loadingCount();
  const right: Seg[] = [
    ['STORIES ', C.dim], [String(s.stories.length), C.text, true],
    ['  UNREAD ', C.dim], [String(unread), C.accent, true],
    ['  FEEDS ', C.dim], [`${ok}/${s.feeds.length}`, C.good, true],
  ];
  if (bad > 0) right.push([` ${bad} err`, C.bad, true]);
  if (loading > 0) right.push([`  ${spinner(frame)} fetching ${loading}`, C.warn, true]);
  else if (s.feedStatus) right.push(['  ' + s.feedStatus, C.dim]);
  const rw = right.reduce((a, [t]) => a + strWidth(t), 0);
  const rx = Math.max(x + 2, w - 1 - rw);
  run(sc, rx, 0, right, C.bar, w - 1);
}

// ---------------------------------------------------------------- sources
function drawSources(sc: Screen, s: Store, x0: number, w: number, y0: number, h: number): void {
  const rows = Math.max(1, h - 1);
  s.navRows = rows;
  const focused = s.focus === 0;
  paneTitle(sc, x0, y0, w, 'SOURCES', focused ? C.accent : C.dim);
  const sparkW = w >= 34 ? 12 : 0;
  for (let r = 0; r < rows; r++) {
    const it = s.nav[s.navTop + r];
    if (!it) continue;
    const y = y0 + 1 + r;
    const sel = s.navTop + r === s.navSel;
    const bg = sel ? (focused ? C.sel : C.selDim) : undefined;
    if (bg) sc.fill(x0, y, w, 1, bg);
    if (it.kind === 'feed') {
      const f = s.feeds[it.idx]!;
      const dot = f.status === 'ok' ? C.good : f.status === 'err' ? C.bad : f.status === 'loading' ? C.warn : C.dimmer;
      const nameW = Math.max(4, w - 4 - 5 - (sparkW ? sparkW + 1 : 0) - 1);
      let x = run(sc, x0 + 2, y, [['●', dot], [' '], [cellText(it.label, nameW), sel ? C.bright : f.color]], bg, x0 + w);
      x = run(sc, x, y, [[cellText(f.unread > 0 ? String(f.unread) : '·', 5, true), f.unread > 0 ? C.accent : C.dimmer]], bg, x0 + w);
      if (sparkW) run(sc, x, y, [[' ' + spark(f.spark, sparkW), C.dim]], bg, x0 + w);
    } else {
      let unread = 0;
      if (it.kind === 'all') unread = s.feeds.reduce((a, f) => a + f.unread, 0);
      else if (it.kind === 'cat') unread = s.feeds.filter((f) => f.cat === it.label).reduce((a, f) => a + f.unread, 0);
      else unread = s.stories.filter((st) => st.star).length;
      const color = it.kind === 'star' ? C.star : sel ? C.bright : C.text;
      run(sc, x0 + 1, y, [
        [cellText(it.kind === 'star' ? '★ ' + it.label : it.label, w - 8), color, true],
        [cellText(unread > 0 ? String(unread) : '·', 6, true), unread > 0 ? C.accent : C.dimmer],
      ], bg, x0 + w);
    }
  }
}

// ---------------------------------------------------------------- stories
function drawStories(sc: Screen, s: Store, x0: number, w: number, y0: number, h: number): void {
  const rows = Math.max(1, h - 2);
  s.listRows = rows;
  const focused = s.focus === 1;
  const ai = s.aiActive();
  const now = nowUnix();
  const titleW = Math.max(8, w - 2 - AGE_W - SRC_W - COV_W - (ai ? AI_W : 0) - 1);
  const arrow = (c: string) => (s.sortCol === c ? (s.sortUp(s.sortCol, s.sortRev) ? '▲' : '▼') : '');
  const sortTag = s.sortCol !== 'none' ? `[by ${s.sortName(s.sortCol)}]` : s.sortHot ? `[${ai ? 'AI score' : 'coverage'}]` : '';
  const nav = s.nav[s.navSel];
  const scope = (nav?.kind === 'feed' ? s.feeds[nav.idx]?.name : nav?.label) ?? 'ALL';
  const pos = s.view.length ? `${s.selPos + 1}/${s.view.length}` : '0';
  const flags = [s.unreadOnly ? 'unread' : '', s.query ? `/${s.query}` : ''].filter(Boolean).join(' ');
  paneTitle(sc, x0, y0, w, `STORIES  ${scope}  ${pos}${flags ? '  ' + flags : ''}${sortTag ? '  ' + sortTag : ''}`, focused ? C.accent : C.dim);
  const head = '  ' + cellText('AGE' + arrow('age'), AGE_W) + cellText('SOURCE' + arrow('source'), SRC_W) + cellText('×' + arrow('cover'), COV_W) +
    (ai ? cellText('AI' + arrow('ai'), AI_W) : '') + 'HEADLINE' + arrow('title');
  sc.text(x0, y0 + 1, head, C.dim, undefined, false, x0 + w);
  for (let r = 0; r < rows; r++) {
    const vi = s.topPos + r;
    const si = s.view[vi];
    if (si === undefined) continue;
    const y = y0 + 2 + r;
    const st = s.stories[si]!;
    const f = s.feeds[st.feed];
    const sel = vi === s.selPos;
    const bg = sel ? (focused ? C.sel : C.selDim) : vi % 2 === 1 ? C.zebra : undefined; // the stripe follows the story
    if (bg) sc.fill(x0, y, w, 1, bg);
    const hit = s.watchHit(st.title);
    const title = st.hero && ai ? st.hero : st.title;
    run(sc, x0, y, [
      st.star ? ['★ ', C.star] : [st.read ? '  ' : '● ', C.accent],
      [cellText(ageStr(now - st.t), AGE_W), heat(now - st.t)],
      [cellText(f?.name ?? '?', SRC_W), f?.color ?? C.dim],
      [cellText(st.cover > 1 ? '×' + st.cover : '·', COV_W), st.cover > 1 ? C.warn : C.dimmer],
      ...(ai ? [[cellText(String(effInt(st, now)), AI_W), st.aiDone || st.cover > 0 ? C.hot : C.dimmer] as Seg] : []),
      [cellText(title, titleW), hit ? C.hot : sel ? C.bright : st.read ? C.dim : C.text, sel || !!hit],
    ], bg, x0 + w);
  }
}

// ---------------------------------------------------------------- intel
function drawIntel(sc: Screen, s: Store, x0: number, w: number, y0: number, h: number): void {
  paneTitle(sc, x0, y0, w, 'INTEL', C.dim);  const st = s.selected();
  let y = y0 + 1;
  const end = y0 + h;
  const inner = w - 2;
  const x = x0 + 1;
  const line = (segs: Seg[]) => { if (y < end) run(sc, x, y, segs, undefined, x0 + w - 1); y++; };
  if (!st) { line([['nothing selected', C.dim]]); return; }
  const now = nowUnix();
  const f = s.feeds[st.feed];
  const ai = s.aiActive();
  for (const l of wrap(ai && st.hero ? st.hero : st.title, inner).slice(0, 4)) line([[l, C.bright, true]]);
  y++;
  line([[f?.name ?? '?', f?.color ?? C.dim], [`  ${ageStr(now - st.t)} ago  ${hostOf(st.link)}`, C.dim]]);
  if (st.cover > 1) line([[`×${st.cover} sources cover this`, C.warn]]);
  if (ai && st.aiDone) line([['score ', C.dim], [String(effInt(st, now)), C.hot, true], [`  ${st.cat}  ${CONTENT_TYPES[st.ctype] ?? ''}`, C.dim]]);
  y++;
  const body = (ai && st.aiSum) || st.summary;
  if (body) {
    for (const l of wrap(body, inner).slice(0, 8)) line([[l, C.text]]);
    y++;
  }
  const selIdx = s.view[s.selPos]!;
  if (relCache.store !== s || relCache.gen !== s.gen || relCache.idx !== selIdx || relCache.len !== s.stories.length) {
    relCache = { store: s, gen: s.gen, idx: selIdx, len: s.stories.length, rel: related(s.stories, selIdx) };
  }
  const rel = relCache.rel;
  if (rel.length) {
    line([['ALSO COVERED BY', C.dim, true]]);
    for (const i of rel) {
      const r = s.stories[i]!;
      line([[cellText(s.feeds[r.feed]?.name ?? '?', 11), s.feeds[r.feed]?.color ?? C.dim], [fit(r.title, inner - 11), C.text]]);
    }
    y++;
  }
  if (f) {
    line([['FEED', C.dim, true]]);
    line([['● ' + f.status, f.status === 'ok' ? C.good : f.status === 'err' ? C.bad : C.warn],
      [`  ${f.total} stories  ${f.unread} unread${f.ms ? `  ${f.ms}ms` : ''}`, C.dim]]);
    line([[spark(f.spark), C.hot], [' 24h', C.dim]]);
    if (f.err) line([[fit(f.err, inner), C.bad]]);
  }
}

// ---------------------------------------------------------------- status bar
function aiStatus(s: Store): { text: string; bad: boolean } {
  const ai = s.cfg.ai;
  if (s.noNet || s.synth) return { text: '', bad: false };
  if (!ai.enabled) return { text: ai.baseUrl ? 'AI off (:ai on)' : 'AI off (:ai import)', bad: false };
  const problem = aiProblem(ai);
  if (problem) return { text: `AI: ${problem} - local ranking`, bad: true };
  const u = s.aiUsage;
  const usage = 'today ' + usageLine(u.prompt, u.cached, u.compl);
  if (s.aiLastErr) return { text: fit('AI error: ' + s.aiLastErr, 50) + '  ' + usage, bad: true };
  if (s.aiBusy) return { text: 'AI rating...  ' + usage, bad: false };
  return { text: `AI ${fit(ai.model, 24)}  ${s.aiRated} rated  ${usage}`, bad: false };
}

/** Returns the terminal column of the text cursor while a line is being edited, else -1. */
function drawStatus(sc: Screen, s: Store, frame: number): number {
  const y = sc.h - 1;
  const w = sc.w;
  sc.fill(0, y, w, 1, C.bar);
  const chip = s.mode === 'search' ? ' SEARCH ' : s.mode === 'cmd' ? ' COMMAND ' : ' NORMAL ';
  let x = sc.text(0, y, chip, C.bar, s.mode === 'normal' ? C.dimmer : C.accent, true);
  x += 1;
  let cursor = -1;
  const ai = w >= 100 ? aiStatus(s) : { text: '', bad: false };
  let aiW = 0;
  if (ai.text) {
    const spin = s.aiBusy ? spinner(frame) + ' ' : '';
    aiW = strWidth(spin + ai.text) + 1;
    sc.text(w - aiW, y, spin, C.warn, C.bar, false, w);
    sc.text(w - aiW + strWidth(spin), y, ai.text, ai.bad ? C.warn : C.dim, C.bar, false, w);
  }
  const limit = w - aiW - 1;
  if (s.mode === 'search' || s.mode === 'cmd') {
    const prefix = s.mode === 'search' ? '/' : ':';
    const buf = s.mode === 'search' ? s.query : s.cmdBuf;
    x = sc.text(x, y, prefix, C.accent, C.bar, false, limit);
    const before = Array.from(buf).slice(0, s.inputCur).join('');
    sc.text(x, y, buf, C.text, C.bar, false, limit);
    cursor = x + strWidth(before);
  } else if (s.busy) {
    sc.text(x, y, spinner(frame) + ' ' + s.busy, C.warn, C.bar, false, limit);
  } else if (s.msg) {
    sc.text(x, y, s.msg, C.text, C.bar, false, limit);
  } else if (s.count > 0 || s.pendingG) {
    sc.text(x, y, (s.count > 0 ? String(s.count) : '') + (s.pendingG ? 'g' : ''), C.dim, C.bar, false, limit);
  } else {
    sc.text(x, y, '? help  / search  : command', C.dimmer, C.bar, false, limit);
  }
  return cursor;
}

// ---------------------------------------------------------------- overlays
const HELP: [string, string][] = [
  ['j k / ↑ ↓', 'move (counts: 5j, 12G)'],
  ['gg G Home End', 'first / last'],
  ['Ctrl-d Ctrl-u PgDn PgUp', 'half / full page'],
  ['h l Tab ← →', 'switch pane'],
  ['Enter  o', 'open story in browser (marks read)'],
  ['m Space  M', 'toggle read  /  mark view read'],
  ['s  S', 'star  /  starred view'],
  ['u', 'unread only'],
  ['n N', 'next / previous unread'],
  ['w', 'sort by AI score (coverage without AI) / time'],
  ['a f x i t', 'sort by age, source, coverage ×N, AI, title (again = reverse)'],
  ['y', 'copy link'],
  ['p', 'toggle intel pane'],
  ['r  R', 'refresh all  /  refresh selected scope'],
  ['/  Ctrl-F', 'live filter (Esc clears, Enter keeps)'],
  [':', 'command line'],
  ['Esc', 'clear filter, then unread-only, then back to stories'],
  ['mouse', 'click select · double click open · click titles sort · wheel scroll'],
  ['?  F1', 'this help'],
];
const CMDS = [
  ':add <url> [CAT] [name]  :del  :watch kw...  :ignore word|/regex/  :unignore ...  :sort [hot|time|age|source|cover|ai|title]  :interval S  :read  :refresh',
  ':daemon remote <url> <token> [insecure]|local|never|test  :ai [on|off|key k|model m|url u|api openai|anthropic|rerate|status]  :q',
];

function drawHelp(sc: Screen, y0: number, h: number): void {
  let y = y0 + 1;
  const x = 2;
  sc.text(x, y++, 'SIGNALGRID — keys', C.accent, undefined, true);
  y++;
  for (const [k, d] of HELP) {
    if (y >= y0 + h) return;
    sc.text(x, y, k.padEnd(26), C.bright, undefined, true);
    sc.text(x + 26, y++, d, C.text);
  }
  y++;
  sc.text(x, y++, 'COMMANDS', C.dim, undefined, true);
  for (const l of CMDS) if (y < y0 + h) sc.text(x, y++, l, C.text);
  y++;
  if (y < y0 + h) sc.text(x, y, 'any key closes', C.dim);
}

function drawPicker(sc: Screen, s: Store, y0: number): void {
  const p = s.picker!;
  const inner = Math.max(strWidth(p.title), 34, ...p.items.map((i) => strWidth(i.label) + 4));
  const bw = Math.min(sc.w - 2, inner + 6);
  const bh = p.items.length + 5;
  const x = Math.max(0, Math.floor((sc.w - bw) / 2));
  const y = y0 + 2;
  sc.fill(x, y, bw, bh, C.panel);
  const edge = (cx: number, cy: number, ch: string) => sc.text(cx, cy, ch, C.accent, C.panel);
  for (let i = 1; i < bw - 1; i++) { edge(x + i, y, '─'); edge(x + i, y + bh - 1, '─'); }
  for (let j = 1; j < bh - 1; j++) { edge(x, y + j, '│'); edge(x + bw - 1, y + j, '│'); }
  edge(x, y, '╭'); edge(x + bw - 1, y, '╮'); edge(x, y + bh - 1, '╰'); edge(x + bw - 1, y + bh - 1, '╯');
  sc.text(x + 2, y + 1, p.title, C.accent, C.panel, true, x + bw - 1);
  sc.text(x + 2, y + 2, '↑↓ choose · Enter select · Esc cancel', C.dim, C.panel, false, x + bw - 1);
  p.items.forEach((it, i) => {
    const sel = i === s.pickerIdx;
    sc.text(x + 2, y + 4 + i, (sel ? '❯ ' : '  ') + it.label, sel ? C.accent : C.text, C.panel, sel, x + bw - 1);
  });
}

/** Draws a full frame. Returns the text-cursor column (status line) or -1. */
export function draw(sc: Screen, s: Store, e: Engine, frame: number): number {
  sc.clear();
  const w = sc.w;
  const bodyH = sc.h - 2;
  drawHeader(sc, s, e, frame);
  const navW = w >= 90 ? 34 : w >= 60 ? 26 : 0;
  const intelW = s.showPreview && w >= 120 ? Math.min(48, Math.floor(w * 0.32)) : 0;
  const storiesW = w - navW - intelW;
  s.layout = { navW, storiesX: navW, storiesW };
  if (s.showHelp) drawHelp(sc, 1, bodyH);
  else if (s.picker) drawPicker(sc, s, 1);
  else {
    if (navW > 0) drawSources(sc, s, 0, navW, 1, bodyH);
    else s.navRows = 1;
    drawStories(sc, s, navW, storiesW, 1, bodyH);
    if (intelW > 0) drawIntel(sc, s, navW + storiesW, intelW, 1, bodyH);
    for (let y = 1; y <= bodyH; y++) { // pane separators
      if (navW > 0) sc.text(navW - 1, y, '│', C.line);
      if (intelW > 0) sc.text(navW + storiesW, y, '│', C.line);
    }
  }
  return drawStatus(sc, s, frame);
}
