import { afterEach, describe, expect, it, vi } from 'vitest';
import { BROWSER_UAS, httpGet } from '../src/http.js';

afterEach(() => vi.unstubAllGlobals());

describe('httpGet', () => {
  it('sends a browser user agent from the list', async () => {
    const seen: string[] = [];
    vi.stubGlobal('fetch', async (_u: string, init: { headers: Record<string, string> }) => {
      seen.push(init.headers['user-agent']!);
      return new Response('<rss/>', { status: 200 });
    });
    for (let i = 0; i < 5; i++) await httpGet('http://example.invalid/feed');
    expect(seen).toHaveLength(5);
    for (const ua of seen) {
      expect(ua.startsWith('Mozilla/5.0')).toBe(true);
      expect(BROWSER_UAS).toContain(ua);
    }
  });
});
