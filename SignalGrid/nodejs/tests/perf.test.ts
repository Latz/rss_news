import { describe, expect, it, vi } from 'vitest';
import { Store } from '../src/store.js';
import { Engine } from '../src/engine.js';
import { newConfig } from '../src/config.js';
import { fnv64, lowTitle, newStory } from '../src/types.js';
import { applyRatings, storyExcluded, type AiOutcome } from '../src/ai.js';
import { tokens } from '../src/analytics.js';

const MASK = (1n << 64n) - 1n;
function fnvRef(s: string): bigint {
  let h = 14695981039346656037n;
  for (const b of Buffer.from(s, 'utf8')) h = ((h ^ BigInt(b)) * 1099511628211n) & MASK;
  return h;
}

describe('fnv64', () => {
  it('matches the BigInt reference', () => {
    const samples = ['', 'a', 'https://example.com/feed.xml|guid-1', 'Zürich 漢字 ✓', 'x'.repeat(500)];
    for (let i = 0; i < 300; i++) samples.push(Math.random().toString(36) + String.fromCharCode(i * 7));
    for (const s of samples) expect(fnv64(s)).toBe(fnvRef(s));
  });
});

describe('tokens', () => {
  it('splits on non [a-z0-9-], lowercases, drops short / stop / duplicate words', () => {
    expect(tokens('Storm-hits COAST, storm!! Über 2024 news')).toEqual(['storm-hits', 'coast', 'storm', '2024']);
  });
});

describe('search / exclusion helpers', () => {
  it('lowTitle is cached and storyExcluded matches case-insensitively', () => {
    const s = newStory({ title: 'Big SPONSORED Post' });
    expect(lowTitle(s)).toBe('big sponsored post');
    expect(storyExcluded(s, ['sponsored'])).toBe(true);
    expect(storyExcluded(s, ['nothing'])).toBe(false);
  });
});

describe('applyRatings folding', () => {
  const rating = (id: number, storyRef: number) => ({ id, score: 5, summary: '', category: 'X', headline: '', timeless: false, contentType: 0, storyRef });
  it('re-points followers of a folded lead to the new lead', () => {
    const st = ['a', 'b', 'c'].map((id) => newStory({ id, title: id }));
    const out = { ok: true, ratings: [rating(2, 1), rating(3, 2)], error: '', promptTokens: 0, cachedTokens: 0, completionTokens: 0 } as unknown as AiOutcome;
    applyRatings(st, [0, 1, 2], out);
    expect(st[1]!.lead).toBe('a'); // b folded into a
    expect(st[2]!.lead).toBe('a'); // c folded into b, whose lead is a
    expect(st[0]!.lead).toBe('');
  });
});

describe('offline clock', () => {
  it('repaints once per minute without a 1 s tick, and stops with the engine', () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date('2026-01-01T12:00:00.000Z')); // start of a minute
    try {
      const store = new Store();
      store.noNet = true;
      store.cfg = newConfig();
      let renders = 0;
      store.subscribe(() => { renders++; });
      const engine = new Engine(store);
      engine.start();
      vi.advanceTimersByTime(30_000);
      expect(renders).toBe(0); // nothing wakes up inside the minute
      vi.advanceTimersByTime(31_000);
      expect(renders).toBe(1); // minute boundary passed
      vi.advanceTimersByTime(60_000);
      expect(renders).toBe(2);
      engine.stop();
      vi.advanceTimersByTime(120_000);
      expect(renders).toBe(2);
    } finally {
      vi.useRealTimers();
    }
  });
});
