import { describe, expect, it } from 'vitest';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { loadCache, loadConfig, parseCache, parseConfig, saveCache, saveConfig, serializeConfig } from '../src/config.js';
import { newStory } from '../src/types.js';

const SAMPLE = `# comment
@interval 300
@font Cascadia Mono 13
@watch Foo BAR
@feeddaemon remote https://h:8765 tok insecure
@ai on
@aiapi anthropic
@aiurl https://api.anthropic.com/v1
@aimodel claude-haiku-5-5
@aikeyenv ANTHROPIC_API_KEY
@aiexclude Sport Promi
@aiheader X-Test: yes
World | BBC | https://bbc.test/rss
tech | Heise | https://heise.test/rss
bad line
`;

describe('config', () => {
  it('parses directives and feeds', () => {
    const c = parseConfig(SAMPLE);
    expect(c.interval).toBe(300);
    expect(c.watch).toEqual(['foo', 'bar']);
    expect(c).toMatchObject({ daemonUrl: 'https://h:8765', daemonToken: 'tok', daemonInsecure: true, aiTouched: true });
    expect(c.ai).toMatchObject({ enabled: true, api: 'anthropic', model: 'claude-haiku-5-5', keyEnv: 'ANTHROPIC_API_KEY', excluded: ['sport', 'promi'] });
    expect(c.ai.headers).toEqual([['X-Test', 'yes']]);
    expect(c.feeds.map((f) => [f.cat, f.name])).toEqual([['WORLD', 'BBC'], ['TECH', 'Heise']]);
  });

  it('round-trips through serialize', () => {
    const c = parseConfig(SAMPLE);
    const c2 = parseConfig(serializeConfig(c));
    expect(c2.ai).toEqual(c.ai);
    expect(c2.feeds.map((f) => f.url)).toEqual(c.feeds.map((f) => f.url));
    expect([c2.interval, c2.watch, c2.font, c2.daemonUrl]).toEqual([c.interval, c.watch, c.font, c.daemonUrl]);
  });

  it('seeds a first start from the bundled feeds.txt, and saves/loads the cache incl. AI columns', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sg-'));
    const c = loadConfig(dir);
    expect(c.feeds.length).toBeGreaterThan(5);
    c.feeds = c.feeds.slice(0, 2);
    saveConfig(dir, c);
    const seen = new Set<string>();
    const s = newStory({
      id: '00000000000000ab', feed: 1, t: 1700000000, read: true, star: true, title: 'T\tab', link: 'https://l', summary: 'S',
      score: 765, aiDone: true, timeless: true, aiTries: 1, ctype: 2, lead: '00000000000000cd', cat: 'World', aiSum: 'sum', hero: 'hero',
    });
    saveCache(dir, [s], c.feeds);
    const back = loadCache(dir, c.feeds, seen);
    expect(back).toHaveLength(1);
    expect(back[0]).toMatchObject({
      id: s.id, feed: 1, t: s.t, read: true, star: true, title: 'T ab', score: 765, aiDone: true, timeless: true,
      ctype: 2, lead: s.lead, cat: 'World', aiSum: 'sum', hero: 'hero',
    });
    expect(loadCache(dir, c.feeds, seen)).toHaveLength(0); // already seen
    fs.rmSync(dir, { recursive: true });
  });

  it('reads a cache line in the old 7-column format', () => {
    const c = parseConfig('A | f | https://f.test/rss\n');
    const rows = parseCache('0123456789ABCDEF\thttps://f.test/rss\t1700000000\tr\tTitle\thttps://x\tSum\n', c.feeds, new Set());
    expect(rows[0]).toMatchObject({ id: '0123456789abcdef', read: true, title: 'Title', score: 0 });
  });
});
