/**
 * Background work: the fetch pool, settling of new stories, AI rating and the external feeddaemon link.
 * (Port of onResults / startAi / onAiDone / onFeedLink of signalgrid.nim.)
 */
import { type Store } from './store.js';
import { type Story, nowUnix } from './types.js';
import { httpGet } from './http.js';
import { parseFeed } from './feedparse.js';
import { saveCache, saveCacheAsync, saveAiUsage, today } from './config.js';
import {
  applyRatings, knownContext, markJunk, pendingForAi, rateBatch, toAiItems, aiProblem,
} from './ai.js';
import { type DbArticle, type FeedInfo, RemoteDaemon, adoptDaemonFeeds, applyInfo, toStory } from './daemon.js';

const WORKERS = 4;
const POLL_MS = 30_000;

interface Job { fi: number; url: string; etag: string; lastMod: string }

export class Engine {
  private queue: Job[] = [];
  private active = 0;
  private added = 0;
  private failed = 0;
  private settleTimer: NodeJS.Timeout | null = null;
  private timers: NodeJS.Timeout[] = [];
  remote: RemoteDaemon | null = null;
  private pullBusy = false;
  private aiKeys: string[] = [];
  private aiKnownKeys: string[] = [];
  private lastMinute = -1;
  private links: Set<string> | null = null; // links of all known stories (daemon ingest dedupe)
  private daemonTimers: ReturnType<typeof setTimeout>[] = [];

  constructor(private s: Store) {}

  // ---------------------------------------------------------------- lifecycle
  start(): void {
    const s = this.s;
    if (s.noNet || s.synth) { this.armClock(); return; } // no fetching, but clock and ages still advance
    this.timers.push(setInterval(() => this.tick(), 1000));
    this.timers.push(setInterval(() => this.housekeeping(), 30_000));
    if (s.cfg.daemonUrl && !s.cfg.feedDaemonOff) void this.connectDaemon();
    this.tick();
    this.startAi(true); // rate whatever the cache holds unrated
  }

  stop(): void {
    for (const t of this.timers) clearInterval(t);
    if (this.clockTimer) clearTimeout(this.clockTimer);
    for (const t of this.daemonTimers) { clearTimeout(t); clearInterval(t); }
    if (this.settleTimer) clearTimeout(this.settleTimer);
    this.flush();
  }

  /** Save what changed (cache, config is saved on change). */
  flush(): void {
    const s = this.s;
    if (s.synth || !s.dirtyCache) return;
    saveCache(s.dir, s.stories, s.feeds);
    s.dirtyCache = false;
  }

  private saving = false;

  /** Periodic save: async write, one at a time; stop() still uses the synchronous flush. */
  private housekeeping(): void {
    const s = this.s;
    if (s.synth || !s.dirtyCache || this.saving) return;
    this.saving = true;
    s.dirtyCache = false;
    void saveCacheAsync(s.dir, s.stories, s.feeds).finally(() => { this.saving = false; });
  }

  private clockTimer: ReturnType<typeof setTimeout> | null = null;

  /** Offline / synth: one wake-up per minute boundary (no 1 s tick) to repaint the clock and the age column. */
  private armClock(): void {
    const wait = 60_000 - (Date.now() % 60_000) + 50;
    this.clockTimer = setTimeout(() => { this.s.emit(); this.armClock(); }, wait);
  }

  /** Due feeds are queued (own fetching only). */
  private tick(): void {
    const s = this.s;
    const now = nowUnix();
    const minute = Math.floor(now / 60);
    if (minute !== this.lastMinute) { this.lastMinute = minute; s.emit(); } // clock and ages only change per minute
    if (s.useDaemon || s.noNet) return;
    s.feeds.forEach((f, i) => { if (f.status !== 'loading' && f.nextFetch <= now) this.enqueue(i); });
  }

  // ---------------------------------------------------------------- fetch pool
  enqueue(fi: number): void {
    const s = this.s;
    const f = s.feeds[fi];
    if (!f || s.noNet || f.status === 'loading') return;
    f.status = 'loading';
    // ETag / Last-Modified survive restarts, but a 304 is only useful while the cached stories of the feed are still here
    const cond = f.total > 0;
    this.queue.push({ fi, url: f.url, etag: cond ? f.etag : '', lastMod: cond ? f.lastMod : '' });
    this.pump();
    s.emit();
  }

  private pump(): void {
    while (this.active < WORKERS && this.queue.length > 0) {
      const job = this.queue.shift()!;
      this.active++;
      void this.run(job).finally(() => { this.active--; this.pump(); });
    }
  }

  private async run(job: Job): Promise<void> {
    const s = this.s;
    const t0 = Date.now();
    const r = await httpGet(job.url, job.etag, job.lastMod);
    const f = s.feeds.find((x) => x.url === job.url); // the list may have changed while the request ran
    if (!f) return;
    const fi = s.feeds.indexOf(f);
    const now = nowUnix();
    f.ms = Date.now() - t0;
    f.lastFetch = now;
    let items: Story[] = [];
    let ok = false;
    let err = r.err;
    if (r.status === 304) ok = true;
    else if (!r.err) {
      items = parseFeed(r.body, job.url, now);
      ok = items.length > 0;
      if (!ok) err = 'no entries';
    }
    if (ok) {
      f.status = 'ok';
      f.err = '';
      f.nextFetch = now + s.cfg.interval + Math.floor(Math.random() * s.cfg.interval * 0.1); // jitter: feeds drift apart
      if ((r.etag && r.etag !== f.etag) || (r.lastMod && r.lastMod !== f.lastMod)) s.dirtyCache = true; // persisted for conditional GET
      if (r.etag) f.etag = r.etag;
      if (r.lastMod) f.lastMod = r.lastMod;
    } else {
      f.status = 'err';
      f.err = err;
      f.nextFetch = now + Math.min(s.cfg.interval, 180);
      this.failed++;
    }
    for (const it of items) {
      if (s.seen.has(it.id)) continue;
      s.seen.add(it.id);
      it.feed = fi;
      s.stories.push(it);
      this.links?.add(it.link);
      this.added++;
    }
    this.scheduleSettle();
  }

  /** Once the burst of results has settled: sort, recompute, rate, rebuild. */
  private scheduleSettle(): void {
    if (this.settleTimer) return;
    this.settleTimer = setTimeout(() => {
      this.settleTimer = null;
      this.settle();
    }, 200);
  }

  settle(): void {
    const s = this.s;
    const keep = s.currentId();
    const added = this.added;
    const failed = this.failed;
    this.added = 0;
    this.failed = 0;
    if (added > 0) {
      s.sortAndCap();
      s.dirtyCache = true;
    }
    s.recompute();
    this.startAi(added > 0);
    s.rebuildView(keep);
    if (added > 0 || failed > 0 || this.queue.length === 0) {
      if (this.queue.length === 0 && this.active === 0) {
        s.msg = added > 0 ? `+${added} new stories` : 'no new stories';
        if (failed > 0) s.msg += `  (${failed} feed errors)`;
      }
    }
    if (added > 0) this.housekeeping();
    s.emit();
  }

  refreshAll(only: number[] = []): void {
    const s = this.s;
    if (s.useDaemon && this.remote && !s.noNet) {
      void this.remote.refresh().then(() => setTimeout(() => void this.pull(), 3000));
    } else if (only.length === 0) s.feeds.forEach((_, i) => this.enqueue(i));
    else only.forEach((i) => this.enqueue(i));
    s.msg = 'refreshing...';
    s.emit();
  }

  loadingCount(): number {
    return this.s.feeds.filter((f) => f.status === 'loading').length;
  }

  // ---------------------------------------------------------------- AI rating
  /** Rates the stories that have no rating yet in one request (single flight). Nothing happens without a key. */
  startAi(scanJunk = false): void {
    const s = this.s;
    if (s.aiBusy || !s.aiActive()) return;
    const tnow = nowUnix();
    const ai = s.cfg.ai;
    if (scanJunk && markJunk(s.stories, ai, tnow) > 0) s.dirtyCache = true;
    const idx = pendingForAi(s.stories, ai, tnow);
    if (idx.length === 0) return;
    const names = s.feeds.map((f) => f.name);
    const items = toAiItems(s.stories, idx, names, tnow, ai.snippetChars);
    const ctx = knownContext(s.stories, names, idx, idx, tnow);
    this.aiKeys = idx.map((i) => s.stories[i]!.id);
    this.aiKnownKeys = ctx.indices.map((i) => s.stories[i]!.id);
    const cats = [...new Set(s.stories.map((st) => st.cat).filter(Boolean))];
    const d = new Date();
    const timeLine = `${today()} ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')} ${d.toLocaleDateString('en-US', { weekday: 'long' })}`;
    s.aiBusy = true;
    s.emit();
    void rateBatch(ai, items, cats, ctx.items, timeLine).then((o) => {
      s.aiBusy = false;
      const byId = new Map<string, number>();
      s.stories.forEach((st, i) => byId.set(st.id, i)); // the list may have been re-sorted while the request ran
      applyRatings(s.stories, this.aiKeys.map((k) => byId.get(k) ?? -1), o, this.aiKnownKeys.map((k) => byId.get(k) ?? -1));
      this.aiKeys = [];
      this.aiKnownKeys = [];
      s.dirtyCache = true;
      const u = s.aiUsage;
      if (o.ok) {
        s.aiRated += o.ratings.length;
        s.aiLastErr = '';
        if (u.day !== today()) Object.assign(u, { day: today(), reqs: 0, prompt: 0, cached: 0, compl: 0 });
        u.reqs++;
        u.prompt += o.promptTokens;
        u.cached += o.cachedTokens;
        u.compl += o.completionTokens;
        if (!s.synth) saveAiUsage(s.dir, u);
      } else s.aiLastErr = o.error;
      s.rebuildView(s.currentId());
      if (o.ok) this.startAi(); // more than one batch may be pending
    });
  }

  aiStatusProblem(): string { return aiProblem(this.s.cfg.ai); }

  // ---------------------------------------------------------------- external feeddaemon
  async connectDaemon(): Promise<void> {
    const s = this.s;
    const c = s.cfg;
    for (const h of this.daemonTimers) { clearTimeout(h); clearInterval(h); } // a reconnect replaces the old retry / poll timers
    this.daemonTimers = [];
    this.remote = new RemoteDaemon(c.daemonUrl, c.daemonToken, c.daemonInsecure, Math.max(1, Math.round(c.interval / 60)));
    s.feedStatus = 'connecting to daemon...';
    s.emit();
    const { error, info } = await this.remote.engage(s.feeds.map((f) => ({ url: f.url, name: f.name })));
    if (error) {
      s.useDaemon = false;
      s.feedStatus = error + ' - own fetching';
      s.emit();
      this.daemonTimers.push(setTimeout(() => void this.connectDaemon(), 60_000));
      return;
    }
    s.useDaemon = true;
    s.feedStatus = this.remote.statusText();
    if (adoptDaemonFeeds(s.feeds, info.map((i) => ({ url: i.url, name: i.name })))) {
      s.buildNav();
      s.hooks.saveConfig();
    }
    this.applyInfos(info);
    await this.pull();
    this.daemonTimers.push(setInterval(() => void this.pull(), POLL_MS));
  }

  private applyInfos(info: FeedInfo[]): void {
    const now = nowUnix();
    for (const i of info) {
      const f = this.s.feeds.find((x) => x.url === i.url);
      if (f) applyInfo(f, i, now);
    }
  }

  /** Pull new articles, ingest, ack. After repeated failures the own fetching takes over. */
  async pull(): Promise<void> {
    const s = this.s;
    const d = this.remote;
    if (!d || this.pullBusy) return;
    this.pullBusy = true;
    try {
      const r = await d.pull();
      if (!r.ok) {
        if (d.failStreak >= 3 && s.useDaemon) {
          s.useDaemon = false;
          s.feedStatus = 'daemon unreachable - own fetching';
          this.tick();
        }
        return;
      }
      if (!s.useDaemon) {
        s.useDaemon = true;
        s.feedStatus = d.statusText();
      }
      if (r.rows.length > 0 || r.upTo > 0) {
        this.ingestRows(r.rows);
        this.flush();
        const [, info] = await Promise.all([r.upTo > 0 ? d.ack(r.upTo) : null, d.listFeeds()]);
        if (info) this.applyInfos(info);
        s.feedStatus = d.statusText();
      }
    } finally {
      this.pullBusy = false;
      s.emit();
    }
  }

  private ingestRows(rows: DbArticle[]): void {
    const s = this.s;
    const now = nowUnix();
    const links = (this.links ??= new Set(s.stories.map((x) => x.link))); // kept across pulls
    const byUrl = new Map<string, number>();
    s.feeds.forEach((f, i) => byUrl.set(f.url, i));
    let added = 0;
    for (const row of rows) {
      const fi = byUrl.get(row.feedUrl);
      if (fi === undefined || !row.url || links.has(row.url)) continue;
      const st = toStory(row, fi, now);
      if (s.seen.has(st.id)) continue;
      s.seen.add(st.id);
      links.add(st.link);
      s.stories.push(st);
      added++;
    }
    const keep = s.currentId();
    if (added > 0) {
      s.sortAndCap();
      s.dirtyCache = true;
    }
    s.recompute();
    this.startAi(added > 0);
    s.rebuildView(keep);
    if (added > 0) s.msg = `+${added} new stories`;
  }
}
