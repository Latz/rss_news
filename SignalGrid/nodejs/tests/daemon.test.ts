import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import http from 'node:http';
import type { AddressInfo } from 'node:net';
import { RemoteDaemon, adoptDaemonFeeds, applyInfo, toStory } from '../src/daemon.js';
import { newFeed } from '../src/types.js';
import { fnv64, idHex } from '../src/types.js';

let server: http.Server;
let base = '';
const calls: Record<string, unknown>[] = [];
let articlePages = 0;

beforeAll(async () => {
  server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      if (req.headers.authorization !== 'Bearer good') { res.writeHead(401); res.end(); return; }
      const j = JSON.parse(body) as Record<string, unknown>;
      calls.push(j);
      const reply = (o: unknown) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(o)); };
      switch (j.action) {
        case 'ping': return reply({ ok: true });
        case 'register': return reply({ ok: true, acked_up_to: 5 });
        case 'list_feeds':
          return reply({ ok: true, feeds: calls.some((c) => c.action === 'set_feeds') || true ? [{ url: 'https://f.test/rss', name: 'F', last_fetch: '2026-10-10T10:00:00Z', articles: 3, http_status: 200, consecutive_errors: 2 }] : [] });
        case 'articles': {
          articlePages++;
          if (articlePages === 1) return reply({ ok: true, articles: [{ id: 6, feed_url: 'https://f.test/rss', title: 'A', url: 'https://f.test/a', guid: 'g', summary: 's', published_at: 1700000000 }], last_id: 6, more: true });
          return reply({ ok: true, articles: [{ id: 7, feed_url: 'https://f.test/rss', title: 'B', url: 'https://f.test/b', published_at: 0 }], last_id: 7, more: false });
        }
        default: return reply({ ok: true });
      }
    });
  });
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});
afterAll(() => { server.close(); });

describe('RemoteDaemon', () => {
  it('pings with a valid token and rejects a bad one', async () => {
    expect(await new RemoteDaemon(base, 'good', false, 10).ping()).toBe('');
    expect(await new RemoteDaemon(base, 'bad', false, 10).check()).toBe('invalid or missing token');
  });

  it('reports an unreachable daemon', async () => {
    const d = new RemoteDaemon('http://127.0.0.1:1', 'good', false, 10);
    expect(await d.ping()).toBe('daemon not found');
    expect(d.failStreak).toBe(1);
  });

  it('registers, lists feeds and pulls pages until `more` is false', async () => {
    const d = new RemoteDaemon(base, 'good', false, 10);
    const e = await d.engage([{ url: 'https://f.test/rss', name: 'F' }]);
    expect(e.error).toBe('');
    expect(d.lastSeen).toBe(5);
    expect(e.info[0]).toMatchObject({ url: 'https://f.test/rss', consecutiveErrors: 2, hasState: true });
    const r = await d.pull();
    expect(r.ok).toBe(true);
    expect(r.rows.map((x) => x.rowid)).toEqual([6, 7]);
    expect(r.upTo).toBe(7);
    expect(d.lastSeen).toBe(7);
    expect(calls.filter((c) => c.action === 'articles').map((c) => c.after_id)).toEqual([5, 6]);
    await d.ack(7);
    expect(calls.some((c) => c.action === 'ack' && c.up_to_id === 7)).toBe(true);
    expect(calls.find((c) => c.action === 'register')).toMatchObject({ app_id: 'signalgrid', interval_minutes: 10 });
  });
});

describe('mapping', () => {
  it('uses the same story id as the own parser', () => {
    const s = toStory({ rowid: 1, feedUrl: 'u', feedTitle: '', title: 'T', url: 'https://l', guid: 'g', summary: '', publishedAt: 0 }, 2, 1000);
    expect(s.id).toBe(idHex(fnv64('u|g')));
    expect(s).toMatchObject({ feed: 2, t: 1000, link: 'https://l' });
    expect(toStory({ rowid: 1, feedUrl: 'u', feedTitle: '', title: '', url: 'https://l', guid: '', summary: '', publishedAt: 5000 }, 0, 1000).id)
      .toBe(idHex(fnv64('u|https://lhttps://l')));
  });

  it('adopts unknown daemon feeds as MISC and maps feed status', () => {
    const feeds = [newFeed({ cat: 'A', name: 'X', url: 'https://x' })];
    expect(adoptDaemonFeeds(feeds, [{ url: 'https://x', name: 'X' }, { url: 'https://www.new.test/rss', name: '' }])).toBe(true);
    expect(feeds[1]).toMatchObject({ cat: 'MISC', name: 'new.test' });
    applyInfo(feeds[0]!, { url: 'https://x', name: 'X', lastFetch: 't', articles: 1, httpStatus: 500, consecutiveErrors: 3, disabled: false, hasState: true }, 99);
    expect(feeds[0]).toMatchObject({ status: 'err', err: 'HTTP 500, 3 errors', lastFetch: 99 });
  });
});
