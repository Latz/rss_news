/**
 * Central application state + model logic (port of the state/model/navigation/input parts of signalgrid.nim).
 * The UI (src/tui) subscribes and repaints on change; async work (fetcher, AI, daemon) mutates the store
 * and calls `emit()` (coalesced).
 */
import { type Config } from './config.js';
import { type Story, type Feed, nowUnix, lowTitle } from './types.js';
import { recomputeCover } from './analytics.js';
import { aiAvailable, effScore, heuristicScore, hiddenByAi } from './ai.js';

export type NavKind = 'all' | 'star' | 'cat' | 'feed';
export interface NavItem { kind: NavKind; idx: number; label: string }
export type Mode = 'normal' | 'search' | 'cmd';
export type SortCol = 'none' | 'age' | 'source' | 'cover' | 'ai' | 'title';

export interface PickerItem { label: string; value: string }
export interface Picker { title: string; items: PickerItem[]; onSelect: (value: string) => void }

export const MAX_STORIES = 5000;

const collator = new Intl.Collator(undefined, { sensitivity: 'base' });

export interface InputKey {
  upArrow: boolean; downArrow: boolean; leftArrow: boolean; rightArrow: boolean; pageUp: boolean; pageDown: boolean;
  home: boolean; end: boolean; return: boolean; escape: boolean; ctrl: boolean; shift: boolean; tab: boolean;
  backspace: boolean; delete: boolean; meta: boolean;
}

export class Store {
  version = 0;
  private listeners = new Set<() => void>();
  private pending = false;

  dir = '';
  cfg!: Config;
  feeds: Feed[] = [];
  stories: Story[] = [];
  seen = new Set<string>();
  view: number[] = [];
  nav: NavItem[] = [];
  navSel = 0;
  navTop = 0;
  selPos = 0;
  topPos = 0;
  focus: 0 | 1 = 1; // 0 = sources, 1 = stories
  mode: Mode = 'normal';
  query = '';
  cmdBuf = '';
  unreadOnly = false;
  showHelp = false;
  sortHot = false;
  sortCol: SortCol = 'none';
  sortRev = false;
  showPreview = true;
  count = 0;
  pendingG = false;
  msg = '';
  gspark: number[] = new Array(48).fill(0);
  picker: Picker | null = null;
  pickerIdx = 0;
  inputCur = 0; // cursor position (code points) in the search / command line
  busy = ''; // short text with a spinner in the status bar ("testing external daemon...")

  noNet = false;
  synth = false;
  dirtyCache = false;
  feedStatus = ''; // which way fetches: daemon or own
  useDaemon = false; // the external daemon fetches, the own fetcher is idle

  // AI state
  aiBusy = false;
  aiRated = 0;
  aiLastErr = '';
  aiUsage = { day: '', reqs: 0, prompt: 0, cached: 0, compl: 0 };

  // layout captured at paint time
  listRows = 20;
  navRows = 20;
  layout = { navW: 0, storiesX: 0, storiesW: 0 };

  // hooks wired by the fetcher / commands (kept as plain callbacks to avoid import cycles)
  hooks = {
    refresh: (_only?: number[]) => {},
    startAi: (_scanJunk?: boolean) => {},
    quit: () => {},
    feedAdded: (_f: Feed) => {},
    feedRemoved: (_url: string) => {},
    saveConfig: () => {},
    openUrl: (_u: string) => {},
    copy: (_s: string) => {},
  };

  // ---------------------------------------------------------------- subscription
  subscribe = (fn: () => void): (() => void) => {
    this.listeners.add(fn);
    return () => { this.listeners.delete(fn); };
  };
  getVersion = (): number => this.version;

  /** Coalesced change notification (at most one render per tick). */
  emit(): void {
    if (this.pending) return;
    this.pending = true;
    this.timer = setTimeout(() => this.fire(), 16);
  }

  private timer: ReturnType<typeof setTimeout> | null = null;

  private fire(): void {
    this.pending = false;
    this.timer = null;
    this.version++;
    for (const l of this.listeners) l();
  }

  /** Notify subscribers now and drop the coalescing timer, so one keypress renders once, not twice. */
  emitNow(): void {
    if (this.timer) clearTimeout(this.timer);
    this.fire();
  }

  setMsg(m: string): void { this.msg = m; this.emit(); }

  // ---------------------------------------------------------------- model
  aiActive(): boolean { return !this.noNet && !this.synth && aiAvailable(this.cfg.ai); }

  cats(): string[] {
    const r: string[] = [];
    for (const f of this.feeds) if (!r.includes(f.cat)) r.push(f.cat);
    return r;
  }

  /** Bumped by every recompute(); invalidates per-selection caches (related stories). */
  gen = 0;

  recompute(): void {
    this.gen++;
    const now = nowUnix();
    for (const f of this.feeds) { f.unread = 0; f.total = 0; f.spark.fill(0); }
    this.gspark.fill(0);
    for (const s of this.stories) {
      const f = this.feeds[s.feed];
      if (!f) continue;
      f.total++;
      if (!s.read) f.unread++;
      const h = Math.floor((now - s.t) / 3600);
      if (h >= 0 && h < 24) f.spark[23 - h]!++;
      if (h >= 0 && h < 48) this.gspark[47 - h]!++;
    }
    recomputeCover(this.stories, now);
  }

  currentId(): string {
    /** '' while the cursor rests on the first row, so the view keeps following the newest story. */
    return this.selPos > 0 && this.selPos < this.view.length ? this.stories[this.view[this.selPos]!]!.id : '';
  }

  /** A word never spans the title / feed-name boundary (words have no spaces), so each part is searched separately. */
  private storyMatches(i: number, words: string[], feedLow: string[]): boolean {
    const s = this.stories[i]!;
    const t = lowTitle(s);
    const fn = feedLow[s.feed] ?? '';
    return words.every((w) => t.includes(w) || fn.includes(w));
  }

  rebuildView(keep = ''): void {
    const view: number[] = [];
    const tnow = nowUnix();
    const words = this.query.toLowerCase().split(/\s+/).filter(Boolean);
    const it: NavItem = this.nav[this.navSel] ?? { kind: 'all', idx: 0, label: 'ALL' };
    const ai = this.cfg.ai;
    const feedLow = words.length ? this.feeds.map((f) => f.name.toLowerCase()) : [];
    for (let i = 0; i < this.stories.length; i++) {
      const s = this.stories[i]!;
      if (it.kind === 'star' && !s.star) continue;
      if (it.kind === 'cat' && this.feeds[s.feed]?.cat !== it.label) continue;
      if (it.kind === 'feed' && s.feed !== it.idx) continue;
      if (this.unreadOnly && s.read && !s.star) continue;
      if (words.length && !this.storyMatches(i, words, feedLow)) continue;
      if (ai.enabled && hiddenByAi(s, ai, tnow)) continue;
      view.push(i);
    }
    const st = this.stories;
    const byTime = (a: number, b: number) => st[b]!.t - st[a]!.t;
    if (this.sortCol !== 'none') {
      const col: SortCol = this.sortCol === 'ai' && !this.aiActive() ? 'cover' : this.sortCol;
      const eff = new Map<number, number>();
      if (col === 'ai') for (const v of view) eff.set(v, effScore(st[v]!, tnow));
      const rev = this.sortRev;
      const feeds = this.feeds;
      view.sort((a, b) => {
        let c = 0;
        switch (col) {
          case 'age': c = st[b]!.t - st[a]!.t; break;
          case 'source': c = collator.compare(feeds[st[a]!.feed]?.name ?? '', feeds[st[b]!.feed]?.name ?? ''); break;
          case 'cover': c = st[b]!.cover - st[a]!.cover; break;
          case 'ai': c = eff.get(b)! - eff.get(a)!; break;
          case 'title': c = collator.compare(st[a]!.title, st[b]!.title); break;
        }
        if (rev) c = -c;
        return c !== 0 ? c : byTime(a, b);
      });
    } else if (this.sortHot) {
      const useAi = this.aiActive();
      const eff = new Map<number, number>();
      // without the AI: coverage scaled by age, so new stories rise
      for (const v of view) eff.set(v, useAi ? effScore(st[v]!, tnow) : heuristicScore(st[v]!.cover, Math.max(0, tnow - st[v]!.t)));
      view.sort((a, b) => {
        if (eff.get(a) !== eff.get(b)) return eff.get(b)! - eff.get(a)!;
        const ca = st[a]!.cover;
        const cb = st[b]!.cover;
        return ca !== cb ? cb - ca : byTime(a, b);
      });
    }
    this.view = view;
    this.selPos = 0;
    if (keep) {
      const p = view.findIndex((v) => st[v]!.id === keep);
      if (p >= 0) this.selPos = p;
    }
    this.topPos = Math.min(this.topPos, Math.max(0, view.length - 1));
    this.ensureVisible();
    this.emit();
  }

  sortName(c: SortCol): string {
    return { age: 'age', source: 'source', cover: 'coverage', ai: 'AI score', title: 'headline', none: 'time' }[c];
  }

  /** true when the column reads ascending (arrow up): age, source and headline start ascending, coverage and AI descending */
  sortUp(c: SortCol, rev: boolean): boolean {
    return (c === 'age' || c === 'source' || c === 'title') !== rev;
  }

  sortBy(c: SortCol): void {
    if (c === 'none') return;
    if (c === 'ai' && !this.aiActive()) { this.setMsg('AI not active (:ai on)'); return; }
    if (this.sortCol === c) this.sortRev = !this.sortRev;
    else { this.sortCol = c; this.sortRev = false; }
    this.rebuildView(this.currentId());
    const up = this.sortUp(c, this.sortRev);
    const how = c === 'age' ? (up ? 'newest first' : 'oldest first')
      : c === 'source' || c === 'title' ? (up ? 'A-Z' : 'Z-A')
      : up ? 'low to high' : 'high to low';
    this.msg = `sort: ${this.sortName(c)} ${how}`;
  }

  buildNav(): void {
    const nav: NavItem[] = [{ kind: 'all', idx: 0, label: 'ALL' }, { kind: 'star', idx: 0, label: 'STARRED' }];
    for (const c of this.cats()) {
      nav.push({ kind: 'cat', idx: 0, label: c });
      this.feeds.forEach((f, i) => { if (f.cat === c) nav.push({ kind: 'feed', idx: i, label: f.name }); });
    }
    this.nav = nav;
    this.navSel = Math.min(Math.max(this.navSel, 0), nav.length - 1);
  }

  sortAndCap(): void {
    this.stories.sort((a, b) => b.t - a.t);
    if (this.stories.length > MAX_STORIES) {
      const kept: Story[] = [];
      let plain = 0;
      for (const s of this.stories) {
        if (s.star || plain < MAX_STORIES) {
          if (!s.star) plain++;
          kept.push(s);
        }
      }
      this.stories = kept;
    }
  }

  scopeFeeds(): number[] {
    const it = this.nav[this.navSel];
    const r: number[] = [];
    this.feeds.forEach((f, i) => {
      if (!it || it.kind === 'all' || it.kind === 'star' || (it.kind === 'cat' && f.cat === it.label) || (it.kind === 'feed' && i === it.idx)) r.push(i);
    });
    return r;
  }

  watchHit(title: string): string {
    if (!this.cfg.watch.length) return '';
    const t = title.toLowerCase();
    return this.cfg.watch.find((w) => t.includes(w)) ?? '';
  }

  markRead(i: number, v: boolean): void {
    const s = this.stories[i]!;
    if (s.read === v) return;
    s.read = v;
    const f = this.feeds[s.feed];
    if (f) f.unread += v ? -1 : 1;
    this.dirtyCache = true;
  }

  deleteFeed(fi: number): void {
    const url = this.feeds[fi]!.url;
    this.hooks.feedRemoved(url);
    const kept: Story[] = [];
    for (const s of this.stories) {
      if (s.feed === fi) continue;
      if (s.feed > fi) s.feed--;
      kept.push(s);
    }
    this.stories = kept;
    this.feeds.splice(fi, 1);
    this.buildNav();
    this.recompute();
    this.rebuildView();
    this.hooks.saveConfig();
    this.dirtyCache = true;
  }

  // ---------------------------------------------------------------- navigation
  ensureVisible(): void {
    const rows = Math.max(1, this.listRows);
    const so = Math.min(2, Math.floor(rows / 4));
    if (this.selPos < this.topPos + so) this.topPos = Math.max(0, this.selPos - so);
    if (this.selPos > this.topPos + rows - 1 - so) this.topPos = Math.max(0, this.selPos - rows + 1 + so);
  }

  ensureNavVisible(): void {
    const rows = Math.max(1, this.navRows);
    if (this.navSel < this.navTop) this.navTop = this.navSel;
    if (this.navSel >= this.navTop + rows) this.navTop = this.navSel - rows + 1;
  }

  moveSel(d: number): void {
    if (this.focus === 0) {
      const n = Math.min(Math.max(this.navSel + d, 0), this.nav.length - 1);
      if (n !== this.navSel) {
        this.navSel = n;
        this.ensureNavVisible();
        this.topPos = 0;
        this.rebuildView();
      }
    } else if (this.view.length > 0) {
      this.selPos = Math.min(Math.max(this.selPos + d, 0), this.view.length - 1);
      this.ensureVisible();
    }
  }

  gotoSel(p: number): void {
    if (this.focus === 0) this.moveSel(p - this.navSel);
    else if (this.view.length > 0) {
      this.selPos = Math.min(Math.max(p, 0), this.view.length - 1);
      this.ensureVisible();
    }
  }

  nextUnread(dir: number): void {
    for (let i = this.selPos + dir; i >= 0 && i < this.view.length; i += dir) {
      if (!this.stories[this.view[i]!]!.read) { this.selPos = i; this.ensureVisible(); return; }
    }
    this.msg = 'no more unread';
  }

  selected(): Story | undefined {
    const i = this.view[this.selPos];
    return i === undefined ? undefined : this.stories[i];
  }

  openSel(): void {
    const i = this.view[this.selPos];
    if (i === undefined) return;
    this.hooks.openUrl(this.stories[i]!.link);
    this.markRead(i, true);
  }

  toggleHot(): void {
    this.sortCol = 'none';
    this.sortRev = false;
    this.sortHot = !this.sortHot;
    this.rebuildView(this.currentId());
    this.msg = 'sort: ' + (this.sortHot ? (this.aiActive() ? 'AI score' : 'coverage') : 'time');
  }

  // ---------------------------------------------------------------- input (normal mode)
  onKey(input: string, key: InputKey): void {
    if (this.showHelp) { this.showHelp = false; this.emit(); return; }
    if (key.ctrl) {
      const half = Math.max(1, Math.floor((this.focus === 1 ? this.listRows : this.navRows) / 2));
      switch (input) {
        case 'd': this.moveSel(half); break;
        case 'u': this.moveSel(-half); break;
        case 'f': this.mode = 'search'; break;
        case 'l': this.hooks.refresh(); this.msg = 'refreshing...'; break;
        default: return;
      }
      this.count = 0;
      this.emit();
      return;
    }
    const special = this.specialKey(key);
    if (special) { this.count = 0; this.emit(); return; }
    for (const ch of input) this.normalChar(ch); // fast typing / paste can batch several keys into one event
  }

  private specialKey(key: InputKey): boolean {
    const n = Math.max(1, this.count);
    if (key.downArrow) this.moveSel(n);
    else if (key.upArrow) this.moveSel(-n);
    else if (key.pageDown) this.moveSel(this.listRows - 1);
    else if (key.pageUp) this.moveSel(-(this.listRows - 1));
    else if (key.home) this.gotoSel(0);
    else if (key.end) this.gotoSel(this.focus === 0 ? this.nav.length - 1 : this.view.length - 1);
    else if (key.return) { if (this.focus === 0) this.focus = 1; else this.openSel(); }
    else if (key.escape) {
      if (this.query) { this.query = ''; this.rebuildView(this.currentId()); }
      else if (this.unreadOnly) { this.unreadOnly = false; this.rebuildView(this.currentId()); }
      else this.focus = 1;
    } else if (key.tab) this.focus = this.focus === 0 ? 1 : 0;
    else if (key.leftArrow) this.focus = 0;
    else if (key.rightArrow) this.focus = 1;
    else return false;
    return true;
  }

  normalChar(c: string): void {
    const had = this.count;
    const n = Math.max(1, this.count);
    if (c >= '0' && c <= '9' && !(c === '0' && this.count === 0)) {
      this.count = this.count * 10 + (c.charCodeAt(0) - 48);
      return;
    }
    this.count = 0;
    if (c !== 'g') this.pendingG = false;
    this.msg = '';
    switch (c) {
      case 'j': this.moveSel(n); break;
      case 'k': this.moveSel(-n); break;
      case 'g':
        if (this.pendingG) { this.gotoSel(0); this.pendingG = false; } else this.pendingG = true;
        break;
      case 'G': this.gotoSel(had > 0 ? had - 1 : this.focus === 0 ? this.nav.length - 1 : this.view.length - 1); break;
      case 'h': this.focus = 0; break;
      case 'l': this.focus = 1; break;
      case 'o': this.openSel(); break;
      case ' ':
      case 'm': {
        const i = this.view[this.selPos];
        if (i !== undefined) this.markRead(i, !this.stories[i]!.read);
        break;
      }
      case 'M':
        for (const v of this.view) this.markRead(v, true);
        this.msg = `marked ${this.view.length} read`;
        break;
      case 'u': this.unreadOnly = !this.unreadOnly; this.rebuildView(this.currentId()); break;
      case 's': {
        const i = this.view[this.selPos];
        if (i !== undefined) { this.stories[i]!.star = !this.stories[i]!.star; this.dirtyCache = true; }
        break;
      }
      case 'S':
        this.navSel = this.nav[this.navSel]?.kind === 'star' ? 0 : 1;
        this.ensureNavVisible();
        this.rebuildView();
        break;
      case '/': this.mode = 'search'; break;
      case ':': this.mode = 'cmd'; this.cmdBuf = ''; break;
      case 'r': this.hooks.refresh(); this.msg = 'refreshing...'; break;
      case 'R': this.hooks.refresh(this.scopeFeeds()); this.msg = 'refreshing...'; break;
      case 'n': this.nextUnread(1); break;
      case 'N': this.nextUnread(-1); break;
      case 'p': this.showPreview = !this.showPreview; break;
      case 'w': this.toggleHot(); break;
      case 'a': this.sortBy('age'); break;
      case 'f': this.sortBy('source'); break;
      case 'x': this.sortBy('cover'); break;
      case 'i': this.sortBy('ai'); break;
      case 't': this.sortBy('title'); break;
      case 'y': {
        const s = this.selected();
        if (s) { this.hooks.copy(s.link); this.msg = 'link copied'; }
        break;
      }
      case '?': this.showHelp = true; break;
      default: break;
    }
    this.emit();
  }

  // ---------------------------------------------------------------- mouse (1-based terminal cells)
  /** Column title under x (cells from the left edge of the stories pane); mirrors the layout of Stories.tsx. */
  headerCol(px: number): SortCol {
    if (px < 2) return 'none';
    if (px < 7) return 'age';
    if (px < 19) return 'source';
    if (px < 23) return 'cover';
    if (this.aiActive() && px < 26) return 'ai';
    return 'title';
  }

  onMouse(ev: { type: 'down' | 'wheel'; dir: number; x: number; y: number; dbl: boolean }): void {
    if (this.showHelp) { if (ev.type === 'down') { this.showHelp = false; this.emit(); } return; }
    if (this.picker || this.mode !== 'normal') return;
    const { navW, storiesX, storiesW } = this.layout;
    const inNav = ev.x <= navW;
    const inStories = ev.x > storiesX && ev.x <= storiesX + storiesW;
    if (ev.type === 'wheel') {
      if (!inNav && !inStories) return;
      this.focus = inNav ? 0 : 1;
      this.moveSel(ev.dir * 3);
      this.emit();
      return;
    }
    if (ev.y < 3) return; // header and pane titles
    if (inNav) {
      this.focus = 0;
      const i = this.navTop + (ev.y - 3);
      if (i >= 0 && i < this.nav.length && i !== this.navSel) {
        this.navSel = i;
        this.topPos = 0;
        this.rebuildView();
      }
    } else if (inStories) {
      this.focus = 1;
      if (ev.y === 3) this.sortBy(this.headerCol(ev.x - storiesX - 1));
      else {
        const p = this.topPos + (ev.y - 4);
        if (p >= 0 && p < this.view.length) {
          this.selPos = p;
          this.ensureVisible();
          if (ev.dbl) this.openSel();
        }
      }
    }
    this.emit();
  }

  // ---------------------------------------------------------------- input (search / command line)
  setQuery(q: string): void {
    this.query = q;
    this.rebuildView();
  }

  leaveInput(clearQuery: boolean): void {
    if (this.mode === 'search' && clearQuery) { this.query = ''; this.rebuildView(); }
    this.mode = 'normal';
    this.emit();
  }
}
