import { describe, expect, it } from 'vitest';
import {
  applyRatings, buildRequestBody, clip, defaultAiCfg, effInt, effScore, heuristicScore, endpointUrl, hiddenByAi, isAdvertising, isExcluded, markJunk, validIgnore,
  parseAiResponse, pendingForAi, requestHeaders, salvageItems, toAiItems, unwrapJson, usageLine, CT_SPONSORED,
} from '../src/ai.js';
import { newStory } from '../src/types.js';

const NOW = 1_800_000_000;
const st = (id: string, title: string, p: Partial<ReturnType<typeof newStory>> = {}) => newStory({ id, title, t: NOW - 600, ...p });

describe('helpers', () => {
  it('clips at a sentence or word end', () => {
    expect(clip('short', 30)).toBe('short');
    expect(clip('aaaa bbbb cccc dddd eeee ffff', 17)).toBe('aaaa bbbb cccc...');
    expect(clip('Aaaa bbbb cccc dddd. Eeee ffff gggg hhhh', 24)).toBe('Aaaa bbbb cccc dddd.');
  });
  it('detects advertising markers', () => {
    expect(isAdvertising('Anzeige: Buy now', '')).toBe(true);
    expect(isAdvertising('[Werbung] Deal', '')).toBe(true);
    expect(isAdvertising('Great deal (Anzeige)', '')).toBe(true);
    expect(isAdvertising('Sponsoring of the year', '')).toBe(false);
  });
  it('formats token usage', () => {
    expect(usageLine(12345, 8000, 1200)).toBe('in 12.3k (64% cached)  out 1.2k');
  });
  it('unwraps fenced JSON and salvages cut-off answers', () => {
    expect(unwrapJson('```json\n{"a":1}\n```')).toBe('{"a":1}');
    const cut = '{"items":[{"i":1,"s":5},{"i":2,"s":6},{"i":3,"s"';
    expect(salvageItems(cut)).toEqual([{ i: 1, s: 5 }, { i: 2, s: 6 }]);
  });
});

describe('request', () => {
  const cfg = { ...defaultAiCfg(), enabled: true, baseUrl: 'https://api.test/v1/', model: 'm', apiKey: 'k' };
  it('builds endpoint urls and headers', () => {
    expect(endpointUrl(cfg)).toBe('https://api.test/v1/chat/completions');
    expect(endpointUrl({ ...cfg, api: 'anthropic', baseUrl: 'https://a.test/v1/messages' })).toBe('https://a.test/v1/messages');
    expect(requestHeaders(cfg, 'k')).toEqual({ bearer: 'k', headers: [] });
    expect(requestHeaders({ ...cfg, api: 'anthropic' }, 'k').headers).toEqual([['x-api-key', 'k'], ['anthropic-version', '2023-06-01']]);
    expect(requestHeaders(cfg, 'none').bearer).toBe('');
  });
  it('builds an openai body with a json schema, and an anthropic body', () => {
    const items = toAiItems([st('a', 'Quake hits | city')], [0], ['Feed|A'], NOW, 100);
    expect(items[0]!.title).toBe('Quake hits / city');
    const body = JSON.parse(buildRequestBody(items, ['World'], cfg, [], '2026-10-10 12:00 Saturday'));
    expect(body.response_format.type).toBe('json_schema');
    expect(body.messages[1].content).toContain('Categories: [World]');
    expect(body.messages[1].content).toContain('1|S1|10 min ago|Quake hits / city|');
    const ab = JSON.parse(buildRequestBody(items, [], { ...cfg, api: 'anthropic' }));
    expect(ab.system).toContain('Editor');
    expect(ab.response_format).toBeUndefined();
    expect(JSON.parse(buildRequestBody(items, [], { ...cfg, jsonMode: 'object' })).response_format).toEqual({ type: 'json_object' });
  });
});

describe('response + ratings', () => {
  const answer = (items: unknown[], extra = {}) => JSON.stringify({
    choices: [{ message: { content: JSON.stringify({ items }) } }],
    usage: { prompt_tokens: 100, completion_tokens: 20, prompt_tokens_details: { cached_tokens: 50 } }, ...extra,
  });
  it('parses valid ratings, clamps scores and drops unknown ids', () => {
    const o = parseAiResponse(answer([
      { i: 1, c: 'sonstiges', s: 12.345, u: ' sum ', r: 0, h: 'H', t: true, k: 'breaking' },
      { i: 2, c: 'Tech', s: 0, u: '', r: 1, h: '', t: false, k: 'bogus' },
      { i: 9, c: 'X', s: 5, u: '', r: 0, h: '', t: false, k: 'standard' },
    ]), [1, 2], ['Tech']);
    expect(o.ok).toBe(true);
    expect(o.ratings).toHaveLength(2);
    expect(o.ratings[0]).toMatchObject({ id: 1, category: 'Misc', score: 10, summary: 'sum', contentType: 1, timeless: true });
    expect(o.ratings[1]).toMatchObject({ id: 2, category: 'Tech', score: 1, storyRef: 1, contentType: 0 });
    expect([o.promptTokens, o.cachedTokens, o.completionTokens]).toEqual([100, 50, 20]);
  });
  it('parses anthropic answers and reports errors', () => {
    const body = JSON.stringify({
      content: [{ type: 'text', text: '{"items":[{"i":1,"c":"A","s":5,"u":"","r":1,"h":"","t":false,"k":"standard"}]}' }],
      usage: { input_tokens: 10, cache_read_input_tokens: 5, output_tokens: 3 },
    });
    const o = parseAiResponse(body, [1], []);
    expect(o.ok).toBe(true);
    expect(o.promptTokens).toBe(15);
    expect(parseAiResponse('{"error":{"message":"bad key\\nmore"}}', [1], []).error).toBe('bad key');
    expect(parseAiResponse('nope', [1], []).ok).toBe(false);
    expect(parseAiResponse(answer([]), [1], []).error).toBe('no usable ratings');
  });
  it('applies ratings, folds followers into the lead and counts failed tries', () => {
    const stories = [st('a', 'one'), st('b', 'two'), st('c', 'three')];
    const o = parseAiResponse(answer([
      { i: 1, c: 'A', s: 8, u: 'u', r: 1, h: 'lead', t: false, k: 'standard' },
      { i: 2, c: 'A', s: 5, u: '', r: 1, h: '', t: false, k: 'standard' },
    ]), [1, 2, 3], []);
    applyRatings(stories, [0, 1, 2], o);
    expect(stories[0]).toMatchObject({ aiDone: true, score: 800, hero: 'lead', lead: '' });
    expect(stories[1]).toMatchObject({ aiDone: true, lead: 'a' });
    expect(stories[2]).toMatchObject({ aiDone: false, aiTries: 1 });
    applyRatings(stories, [2], { ...o, ok: false });
    expect(stories[2]!.aiTries).toBe(2);
    expect(pendingForAi(stories, { ...defaultAiCfg(), maxBatch: 10 }, NOW)).toEqual([]);
  });
});

describe('local rules and ranking', () => {
  it('rates ads locally and hides them', () => {
    const stories = [st('a', 'Anzeige: shoes'), st('b', 'News')];
    expect(markJunk(stories, defaultAiCfg(), NOW)).toBe(1);
    expect(stories[0]).toMatchObject({ aiDone: true, score: 100, ctype: CT_SPONSORED });
    expect(hiddenByAi(stories[0]!, defaultAiCfg(), NOW)).toBe(true);
    expect(hiddenByAi(stories[1]!, defaultAiCfg(), NOW)).toBe(false);
  });
  it('ranks: coverage bonus, breaking bonus, roundup cap, staleness, heuristic cap', () => {
    const base = st('a', 't', { aiDone: true, score: 500, t: NOW - 7 * 3600 });
    expect(effScore(base, NOW)).toBeCloseTo(5.5625, 5); // 7 h: +0.5625 fresh
    expect(effScore({ ...base, cover: 3 }, NOW)).toBeCloseTo(7.5625, 5);
    expect(effScore({ ...base, ctype: 1 }, NOW)).toBeCloseTo(6.5625, 5);
    expect(effScore({ ...base, cover: 5, ctype: 1 }, NOW)).toBeCloseTo(7.5625, 5); // bonuses together capped at +2
    expect(effScore({ ...base, cover: 5, ctype: 1, t: NOW - 600 }, NOW)).toBeCloseTo(8 - 3 * 600 / 172800, 5); // freshness outside the cap
    expect(effScore({ ...base, score: 1000, ctype: 1, cover: 3 }, NOW)).toBeCloseTo(12.5625, 5); // no clamp at 10
    expect(effScore({ ...base, ctype: 3, score: 900 }, NOW)).toBe(5);
    expect(effScore({ ...base, t: NOW - 36 * 3600 }, NOW)).toBeCloseTo(3.75, 5);
    expect(heuristicScore(2, 600)).toBeGreaterThan(heuristicScore(3, 30 * 3600)); // without the AI: new beats old
    expect(effScore(st('u', 't', { cover: 9 }), NOW)).toBeLessThanOrEqual(7);
    expect(effInt({ ...base, score: 1000, cover: 5, ctype: 1 }, NOW)).toBe(10);
    expect(hiddenByAi(base, { ...defaultAiCfg(), minScore: 7 }, NOW)).toBe(true);
    const rx = { ...defaultAiCfg(), excluded: ['/^show hn|\\bcrypto\\b/'] };
    expect(isExcluded('Show HN: my tool', rx.excluded)).toBe(true);
    expect(isExcluded('All about Crypto today', rx.excluded)).toBe(true);
    expect(isExcluded('Cryptography news', rx.excluded)).toBe(false);
    expect(isExcluded('anything', ['/(/'])).toBe(false);
    expect(validIgnore('/(/')).not.toBe('');
    expect(validIgnore('word')).toBe('');
    expect(hiddenByAi({ ...base, cat: 'Sport' }, { ...defaultAiCfg(), excluded: ['sport'] }, NOW)).toBe(true);
  });
});
