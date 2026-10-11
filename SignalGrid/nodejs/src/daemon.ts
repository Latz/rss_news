/**
 * SignalGrid's side of the link to the external (Linux) feeddaemon over HTTP: POST <url>/rpc with a bearer token.
 * Rows of the daemon become Stories (same ids as the own parser's, so switching never duplicates), and the feed list
 * travels both ways. The local Windows pipe daemon is not supported by this port.
 */
import { type Feed, type Story, hostOf, newFeed, newStory, storyId, truncRunes } from './types.js';
import { httpPostJson } from './http.js';

export const DAEMON_APP_ID = 'signalgrid';
export const NOT_REACHABLE = 'daemon not reachable';

export interface DbArticle {
  rowid: number; feedUrl: string; feedTitle: string; title: string; url: string; guid: string;
  summary: string; publishedAt: number;
}

export interface FeedInfo {
  url: string; name: string; lastFetch: string; articles: number;
  httpStatus: number; consecutiveErrors: number; disabled: boolean; hasState: boolean;
}

export interface RpcReply { ok?: boolean; error?: string; [k: string]: any } // eslint-disable-line @typescript-eslint/no-explicit-any

export function toStory(row: DbArticle, feed: number, now: number): Story {
  const t = row.publishedAt <= 0 || row.publishedAt > now ? now : row.publishedAt;
  const title = truncRunes(row.title || row.url, 300);
  return newStory({
    id: storyId(row.feedUrl, row.guid, row.url, title), feed, t, title, link: row.url, summary: truncRunes(row.summary, 500),
  });
}

/** Enabled feeds the daemon holds and feeds.txt lacks are appended (category MISC). True if the list grew. */
export function adoptDaemonFeeds(feeds: Feed[], list: { url: string; name: string }[], max = 64): boolean {
  let grew = false;
  for (const e of list) {
    if (feeds.length >= max) break;
    if (feeds.some((f) => f.url === e.url)) continue;
    feeds.push(newFeed({ cat: 'MISC', name: e.name || hostOf(e.url), url: e.url }));
    grew = true;
  }
  return grew;
}

/** The daemon's view of one feed in the status columns (ok / error, last fetch). */
export function applyInfo(f: Feed, i: FeedInfo, now: number): void {
  if (!i.lastFetch) f.status = 'new';
  else if (i.disabled || (i.hasState && i.consecutiveErrors > 0)) {
    f.status = 'err';
    f.err = i.disabled ? 'disabled by the daemon' : `HTTP ${i.httpStatus}, ${i.consecutiveErrors} errors`;
  } else {
    f.status = 'ok';
    f.err = '';
  }
  f.lastFetch = now;
}

export function parseFeedInfo(r: RpcReply): FeedInfo[] {
  return (Array.isArray(r.feeds) ? r.feeds : []).map((f: RpcReply) => ({
    url: String(f.url ?? ''), name: String(f.name ?? ''), lastFetch: String(f.last_fetch ?? ''),
    articles: Number(f.articles ?? 0), hasState: f.http_status !== undefined,
    httpStatus: Number(f.http_status ?? 0), consecutiveErrors: Number(f.consecutive_errors ?? 0), disabled: f.disabled === true,
  }));
}

export class RemoteDaemon {
  lastSeen = 0;
  failStreak = 0;
  unacked = 0;
  feedCount = 0;

  constructor(
    readonly url: string, readonly token: string, readonly insecure: boolean,
    readonly intervalMinutes: number, readonly appId = DAEMON_APP_ID,
  ) {}

  /** A transport failure is {ok:false, error:"daemon not reachable"}; a 401 is "invalid or missing token". */
  async call(req: Record<string, unknown>): Promise<RpcReply> {
    if (req.action !== 'ping' && !req.app_id) req.app_id = this.appId;
    const r = await httpPostJson(this.url.replace(/\/+$/, '') + '/rpc', this.token, JSON.stringify(req), this.insecure);
    let out: RpcReply;
    if (r.err) out = { ok: false, error: NOT_REACHABLE, detail: r.err };
    else if (r.status === 401) out = { ok: false, error: 'invalid or missing token' };
    else {
      try {
        const j = JSON.parse(r.body);
        out = j && typeof j === 'object' && !Array.isArray(j) ? j : { ok: false, error: 'malformed reply' };
      } catch { out = { ok: false, error: 'HTTP ' + r.status }; }
    }
    if (out.ok !== true && out.error === NOT_REACHABLE) this.failStreak++; else this.failStreak = 0;
    return out;
  }

  private friendly(r: RpcReply): string {
    return r.error === NOT_REACHABLE ? 'daemon not found' : 'Daemon: ' + (r.error ?? 'error');
  }

  /** "" = fine, else the reason (also proves the token is accepted). */
  async ping(): Promise<string> {
    const r = await this.call({ action: 'ping' });
    return r.ok === true ? '' : this.friendly(r);
  }

  /** `:daemon test` text: "" = fine. */
  async check(): Promise<string> {
    const r = await this.call({ action: 'ping' });
    if (r.ok === true) return '';
    if (r.error === NOT_REACHABLE) {
      const d = String(r.detail ?? '');
      if (/certificate/i.test(d)) return 'certificate not trusted (use `insecure`)';
      if (/ECONNREFUSED/.test(d)) return 'not reachable (connection refused)';
      return 'not reachable (' + d + ')';
    }
    return r.error ?? 'error';
  }

  /** register, then hand over `local` once if the daemon holds no subscriptions yet. Returns the daemon's feed list. */
  async engage(local: { url: string; name: string }[]): Promise<{ error: string; info: FeedInfo[] }> {
    let r = await this.call({ action: 'register', interval_minutes: this.intervalMinutes });
    if (r.ok !== true) return { error: this.friendly(r), info: [] };
    this.lastSeen = Number(r.acked_up_to ?? 0);
    r = await this.call({ action: 'list_feeds' });
    if (r.ok !== true) return { error: this.friendly(r), info: [] };
    if ((r.feeds ?? []).length === 0 && local.length > 0) {
      const s = await this.call({ action: 'set_feeds', feeds: local.map((f) => ({ url: f.url, name: f.name })) });
      if (s.ok !== true) return { error: this.friendly(s), info: [] };
      r = await this.call({ action: 'list_feeds' });
      if (r.ok !== true) return { error: this.friendly(r), info: [] };
    }
    return { error: '', info: parseFeedInfo(r) };
  }

  async listFeeds(): Promise<FeedInfo[] | null> {
    const r = await this.call({ action: 'list_feeds' });
    return r.ok === true ? parseFeedInfo(r) : null;
  }

  async subscribe(url: string, name: string): Promise<void> {
    await this.call({ action: 'subscribe', url, name, interval_minutes: this.intervalMinutes });
  }

  async unsubscribe(url: string): Promise<void> { await this.call({ action: 'unsubscribe', url }); }
  async refresh(): Promise<void> { await this.call({ action: 'refresh' }); }

  /** Fetches what is new (up to 5 pages of 1000). `upTo` > 0 means: ingest the rows, then ack(upTo). */
  async pull(): Promise<{ ok: boolean; rows: DbArticle[]; upTo: number }> {
    const rows: DbArticle[] = [];
    let upTo = 0;
    for (let page = 0; page < 5; page++) {
      const r = await this.call({ action: 'articles', after_id: this.lastSeen, limit: 1000 });
      if (r.ok !== true) return { ok: false, rows, upTo };
      for (const a of r.articles ?? []) {
        rows.push({
          rowid: Number(a.id ?? 0), feedUrl: String(a.feed_url ?? ''), feedTitle: String(a.feed_title ?? ''),
          title: String(a.title ?? ''), url: String(a.url ?? ''), guid: String(a.guid ?? ''),
          summary: String(a.summary ?? ''), publishedAt: Number(a.published_at ?? 0),
        });
      }
      const last = Number(r.last_id ?? 0);
      if (last > this.lastSeen) { this.lastSeen = last; upTo = last; }
      if (r.more !== true) break;
    }
    return { ok: true, rows, upTo };
  }

  async ack(upTo: number): Promise<void> {
    await this.call({ action: 'ack', up_to_id: upTo });
    const r = await this.call({ action: 'status' });
    if (r.ok === true) {
      const a = (r.apps ?? []).find((x: RpcReply) => x.app_id === this.appId);
      if (a) { this.unacked = Number(a.unacked ?? 0); this.feedCount = Number(a.feeds ?? 0); }
    }
  }

  statusText(): string {
    return 'External feed daemon active' + (this.feedCount ? ` · ${this.feedCount} feeds · ${this.unacked} unacknowledged` : '');
  }
}
