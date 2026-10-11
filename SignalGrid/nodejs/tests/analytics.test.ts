import { describe, expect, it } from 'vitest';
import { recomputeCover, related, tokens } from '../src/analytics.js';
import { newStory } from '../src/types.js';

describe('tokens', () => {
  it('keeps distinct meaningful lowercase words >= 4 chars', () => {
    expect(tokens('The Big Storm hits Texas; storm warning!')).toEqual(['storm', 'hits', 'texas', 'warning']);
  });
});

describe('recomputeCover / related', () => {
  const now = 1_800_000_000;
  const mk = (feed: number, title: string, age = 60) => newStory({ id: title + feed, feed, t: now - age, title });
  it('counts distinct feeds sharing two tokens', () => {
    const st = [
      mk(0, 'Earthquake strikes Chile coast'), mk(1, 'Chile earthquake damages coastal towns', 120),
      mk(2, 'Earthquake rattles Chile overnight', 180), mk(1, 'Chile earthquake second report', 200), mk(3, 'Unrelated sports final', 240),
    ];
    recomputeCover(st, now);
    expect(st[0]!.cover).toBe(3);
    expect(st[4]!.cover).toBe(0);
    const rel = related(st, 0);
    expect(rel).toContain(1);
    expect(rel).toContain(2);
    expect(rel).not.toContain(4);
  });
  it('ignores stories older than 48 h', () => {
    const st = [mk(0, 'Earthquake strikes Chile coast'), mk(1, 'Chile earthquake damages coast', 3 * 86400)];
    recomputeCover(st, now);
    expect(st[0]!.cover).toBe(0);
  });
});
