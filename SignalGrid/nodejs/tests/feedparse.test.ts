import { describe, expect, it } from 'vitest';
import { parseDate, parseFeed, decodeEntities } from '../src/feedparse.js';
import { fnv64, idHex, storyId } from '../src/types.js';

const NOW = 1_800_000_000;

describe('parseDate', () => {
  it('parses RFC 822', () => {
    expect(parseDate('Tue, 10 Oct 2023 14:30:00 GMT')).toBe(Date.UTC(2023, 9, 10, 14, 30, 0) / 1000);
    expect(parseDate('Tue, 10 Oct 2023 14:30:00 +0200')).toBe(Date.UTC(2023, 9, 10, 12, 30, 0) / 1000);
    expect(parseDate('10 Oct 23 14:30 EST')).toBe(Date.UTC(2023, 9, 10, 19, 30, 0) / 1000);
  });
  it('parses ISO 8601', () => {
    expect(parseDate('2023-10-10T14:30:00Z')).toBe(Date.UTC(2023, 9, 10, 14, 30, 0) / 1000);
    expect(parseDate('2023-10-10T14:30:00.123+02:00')).toBe(Date.UTC(2023, 9, 10, 12, 30, 0) / 1000);
    expect(parseDate('2023-10-10')).toBe(Date.UTC(2023, 9, 10) / 1000);
  });
  it('returns 0 on garbage', () => {
    expect(parseDate('yesterday-ish')).toBe(0);
    expect(parseDate('')).toBe(0);
  });
});

describe('fnv64', () => {
  it('matches the known FNV-1a 64 vectors', () => {
    expect(idHex(fnv64(''))).toBe('cbf29ce484222325');
    expect(idHex(fnv64('a'))).toBe('af63dc4c8601ec8c');
    expect(idHex(fnv64('foobar'))).toBe('85944171f73967e8');
  });
  it('builds story ids from guid or link+title', () => {
    expect(storyId('u', 'g', 'l', 't')).toBe(idHex(fnv64('u|g')));
    expect(storyId('u', '', 'l', 't')).toBe(idHex(fnv64('u|lt')));
  });
});

describe('decodeEntities', () => {
  it('decodes named and numeric entities', () => {
    expect(decodeEntities('a &amp; b &#8217; &#x41; &hellip; &unknown;')).toBe('a & b ’ A … &unknown;');
  });
});

describe('parseFeed', () => {
  it('parses RSS 2.0 with CDATA and HTML summaries', () => {
    const xml = `<?xml version="1.0"?><rss><channel><title>T</title>
      <item><title><![CDATA[Hello &amp; <b>World</b>]]></title><link>https://x.test/1</link>
      <guid isPermaLink="false">g1</guid><pubDate>Tue, 10 Oct 2023 14:30:00 GMT</pubDate>
      <description>&lt;p&gt;Some &lt;i&gt;text&lt;/i&gt; here&lt;/p&gt;</description></item>
      <item><title>Second</title><link>https://x.test/2</link></item></channel></rss>`;
    const r = parseFeed(xml, 'https://x.test/feed', NOW);
    expect(r).toHaveLength(2);
    expect(r[0]!.title).toBe('Hello &amp; World'.replace('&amp;', '&'));
    expect(r[0]!.link).toBe('https://x.test/1');
    expect(r[0]!.summary).toBe('Some text here');
    expect(r[0]!.t).toBe(Date.UTC(2023, 9, 10, 14, 30, 0) / 1000);
    expect(r[0]!.id).toBe(idHex(fnv64('https://x.test/feed|g1')));
    expect(r[1]!.t).toBe(NOW); // no date -> now
  });
  it('parses Atom', () => {
    const xml = `<feed xmlns="http://www.w3.org/2005/Atom"><title>A</title>
      <entry><title>Atom one</title><link rel="self" href="https://x.test/self"/><link rel="alternate" href="https://x.test/a1"/>
      <id>tag:x,1</id><updated>2023-10-10T14:30:00Z</updated><summary>sum</summary></entry></feed>`;
    const r = parseFeed(xml, 'u', NOW);
    expect(r).toHaveLength(1);
    expect(r[0]!.link).toBe('https://x.test/a1');
    expect(r[0]!.summary).toBe('sum');
  });
  it('parses RDF and skips items without a title or link', () => {
    const xml = `<rdf:RDF><item><title>Rdf</title><link>https://x.test/r</link><dc:date>2023-10-10T14:30:00Z</dc:date></item><item></item></rdf:RDF>`;
    const r = parseFeed(xml, 'u', NOW);
    expect(r.map((s) => s.title)).toEqual(['Rdf']);
  });
});
