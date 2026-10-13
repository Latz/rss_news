/**
 * AI rating of headlines (OpenAI Chat Completions or any compatible endpoint, or Anthropic messages). Port of ai.nim.
 * All new stories of a refresh go out in ONE request, each reduced to `id|source code|age|title|snippet`; the model
 * answers with strict JSON. Everything except `rateBatch` is pure. Any failure is reported as `ok = false`.
 */
import { type Story, lowTitle } from './types.js';
import { httpPostJson } from './http.js';

export const MAX_TITLE_CHARS = 200;
export const MAX_AI_TRIES = 2;
export const KNOWN_ID_BASE = 1000;
export const MAX_KNOWN = 12;
export const KNOWN_MAX_AGE_SECS = 24 * 3600;
export const MAX_KNOWN_TITLE_CHARS = 80;
export const MAX_HEADLINE_CHARS = 140;
export const MAX_INTEREST_CHARS = 600;
export const MAX_CATEGORY_CHARS = 24;
export const FALLBACK_CATEGORY = 'Misc';
export const CONTENT_TYPES = ['standard', 'breaking', 'analysis', 'roundup', 'sponsored'] as const;
export const CT_STANDARD = 0;
export const CT_BREAKING = 1;
export const CT_ANALYSIS = 2;
export const CT_ROUNDUP = 3;
export const CT_SPONSORED = 4;
const UNRATED_BASE = 4.0;
const HEURISTIC_MAX = 7;

export interface AiCfg {
  enabled: boolean;
  api: 'openai' | 'anthropic';
  baseUrl: string;
  model: string;
  apiKey: string;
  interests: string;
  lang: string;
  keyEnv: string;
  jsonMode: 'schema' | 'object' | 'none';
  maxTokens: number;
  headers: [string, string][];
  maxBatch: number;
  timeoutSec: number;
  snippetChars: number;
  maxAgeHours: number;
  minScore: number;
  excluded: string[];
}

export interface AiItem { id: number; source: string; age: string; title: string; snippet: string }
export interface AiRating {
  id: number; category: string; score: number; summary: string; headline: string;
  storyRef: number; contentType: number; timeless: boolean;
}
export interface AiOutcome {
  ok: boolean; error: string; ratings: AiRating[];
  promptTokens: number; cachedTokens: number; completionTokens: number;
}

export function defaultAiCfg(): AiCfg {
  return {
    enabled: false, api: 'openai', baseUrl: '', model: '', apiKey: '', interests: '', lang: 'English', keyEnv: '',
    jsonMode: 'schema', maxTokens: 4096, headers: [], maxBatch: 40, timeoutSec: 60, snippetChars: 200,
    maxAgeHours: 36, minScore: 0, excluded: [],
  };
}

const failed = (error: string): AiOutcome =>
  ({ ok: false, error, ratings: [], promptTokens: 0, cachedTokens: 0, completionTokens: 0 });

export function effectiveKey(c: AiCfg): string {
  if (c.apiKey) return c.apiKey;
  if (c.keyEnv) return process.env[c.keyEnv] ?? '';
  return '';
}

/** What is missing before a request can go out ("" = nothing). */
export function aiProblem(c: AiCfg): string {
  if (!c.baseUrl.trim()) return 'no url';
  if (!c.model.trim()) return 'no model';
  if (!effectiveKey(c)) return 'no key';
  return '';
}

export const aiAvailable = (c: AiCfg): boolean => c.enabled && aiProblem(c) === '';

export function fmtTok(n: number): string {
  if (n < 1000) return String(n);
  if (n < 999_950) return (n / 1000).toFixed(1) + 'k';
  return (n / 1_000_000).toFixed(1) + 'M';
}

export function usageLine(inTok: number, cachedTok: number, outTok: number): string {
  let r = 'in ' + fmtTok(inTok);
  if (cachedTok > 0 && inTok > 0) r += ' (' + Math.min(100, Math.floor((cachedTok * 100) / inTok)) + '% cached)';
  return r + '  out ' + fmtTok(outTok);
}

/** Cuts to at most `maxChars` chars; prefers a sentence end, then a word boundary (each only if it costs <= 1/5). */
export function clip(text: string, maxChars: number): string {
  const trimmed = text.trim();
  if (trimmed.length <= maxChars) return trimmed;
  let cut = maxChars;
  if (cut > 0 && cut < trimmed.length) {
    const lo = trimmed.charCodeAt(cut);
    if (lo >= 0xdc00 && lo <= 0xdfff) cut--; // do not split a surrogate pair
  }
  const floor = Math.floor((maxChars * 4) / 5);
  let sentenceEnd = -1;
  let wordEnd = -1;
  for (let pos = cut - 1; pos >= floor; pos--) {
    if (pos < 0) break;
    const ch = trimmed[pos]!;
    if ('.!?'.includes(ch) && (pos + 1 >= trimmed.length || trimmed[pos + 1] === ' ')) { sentenceEnd = pos + 1; break; }
    if (wordEnd < 0 && ch === ' ') wordEnd = pos;
  }
  if (sentenceEnd > 0) return trimmed.slice(0, sentenceEnd);
  if (wordEnd > 0) cut = wordEnd;
  return trimmed.slice(0, cut).trim() + '...';
}

// ---------------------------------------------------------------- local pre-filters
const AD_MARKERS = ['anzeige', 'sponsored content', 'sponsored', 'advertorial', 'werbung', 'promoted',
  'gesponsert', 'partnerinhalt', 'partner-content', 'bezahlte partnerschaft', 'paid post'];

function startsWithMarker(text: string): boolean {
  const normalized = text.toLowerCase().replace(/^[\s[(*#|:-]+/, '');
  for (const marker of AD_MARKERS) {
    if (!normalized.startsWith(marker)) continue;
    const rest = normalized.slice(marker.length).replace(/^ +/, '');
    if (rest.length === 0 || ':])|-*'.includes(rest[0]!)) return true;
  }
  return false;
}

export function isAdvertising(title: string, summary: string): boolean {
  if (startsWithMarker(title) || startsWithMarker(summary)) return true;
  const lowered = title.toLowerCase();
  return AD_MARKERS.some((m) => lowered.includes('[' + m + ']') || lowered.includes('(' + m + ')'));
}

/** An ignore entry in slashes is a case-insensitive regular expression: `/^show hn/`. */
export const isRegexEntry = (e: string): boolean => e.length >= 3 && e[0] === '/' && e.endsWith('/');

const ignoreRx = new Map<string, RegExp | null>(); // compiled `/regex/` entries; a bad one is null (never matches)

function entryRegex(e: string): RegExp | null {
  let rx = ignoreRx.get(e);
  if (rx === undefined) {
    try { rx = new RegExp(e.slice(1, -1), 'i'); } catch { rx = null; }
    ignoreRx.set(e, rx);
  }
  return rx;
}

/** '' = fine, else why the `/regex/` entry does not compile (plain words are always fine). */
export function validIgnore(e: string): string {
  if (!isRegexEntry(e)) return '';
  try { new RegExp(e.slice(1, -1), 'i'); return ''; } catch (x) { return (x as Error).message; }
}

/** Entries are lowercase words (substring of the lowercased title) or `/regex/` (case-insensitive, on the title). */
function matchExcluded(title: string, low: string, excluded: string[]): boolean {
  for (const e of excluded) {
    if (e.length === 0) continue;
    if (isRegexEntry(e)) { if (entryRegex(e)?.test(title)) return true; } else if (low.includes(e)) return true;
  }
  return false;
}

export function isExcluded(title: string, excluded: string[]): boolean {
  return excluded.length > 0 && matchExcluded(title, title.toLowerCase(), excluded);
}

/** Same as isExcluded for a story, with its lowercase title computed once. */
export function storyExcluded(s: Story, excluded: string[]): boolean {
  return excluded.length > 0 && matchExcluded(s.title, lowTitle(s), excluded);
}

// ---------------------------------------------------------------- prompt
export function ageLabel(secs: number): string {
  if (secs < 0) return 'just now';
  if (secs < 3600) return Math.max(Math.floor(secs / 60), 1) + ' min ago';
  if (secs < 86400) return Math.floor(secs / 3600) + ' h ago';
  const d = Math.floor(secs / 86400);
  return d + (d === 1 ? ' day ago' : ' days ago');
}

const pipeSafe = (s: string) => s.replaceAll('|', '/');

/** `feedNames[f]` is the name of feed `f`. */
export function toAiItems(stories: Story[], idx: number[], feedNames: string[], now: number, snippetChars: number): AiItem[] {
  return idx.map((si, pos) => {
    const s = stories[si]!;
    return {
      id: pos + 1,
      source: pipeSafe(feedNames[s.feed] ?? ''),
      age: ageLabel(now - s.t),
      title: pipeSafe(clip(s.title, MAX_TITLE_CHARS)),
      snippet: snippetChars > 0 ? pipeSafe(clip(s.summary, snippetChars)) : '',
    };
  });
}

function words(s: string): Set<string> {
  const out = new Set<string>();
  let cur = '';
  for (const ch of s.toLowerCase()) {
    const c = ch.charCodeAt(0);
    if ((c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c > 127) cur += ch;
    else { if (cur.length >= 4) out.add(cur); cur = ''; }
  }
  if (cur.length >= 4) out.add(cur);
  return out;
}

const wordCache = new WeakMap<Story, Set<string>>(); // title and summary of a story never change

function contentWords(s: Story): Set<string> {
  let r = wordCache.get(s);
  if (r) return r;
  r = words(s.title);
  let n = 0;
  for (const w of words(s.summary)) { if (n >= 30) break; r.add(w); n++; }
  wordCache.set(s, r);
  return r;
}

/** At least 3 shared words or 12 % overlap -- generous on purpose, the model makes the real call. */
export function plausiblySameStory(a: Set<string>, b: Set<string>): boolean {
  if (a.size === 0 || b.size === 0) return false;
  let shared = 0;
  for (const w of a) if (b.has(w)) shared++;
  return shared >= 3 || shared / (a.size + b.size - shared) >= 0.12;
}

export const eligibleForAi = (s: Story, c: AiCfg, now: number): boolean =>
  c.maxAgeHours <= 0 || now - s.t <= c.maxAgeHours * 3600;

/** Indices still worth sending (stories are newest-first), capped at maxBatch. */
export function pendingForAi(stories: Story[], c: AiCfg, now: number): number[] {
  const out: number[] = [];
  for (let i = 0; i < stories.length; i++) {
    if (out.length >= c.maxBatch) break;
    const s = stories[i]!;
    if (c.maxAgeHours > 0 && now - s.t > c.maxAgeHours * 3600) break;
    if (!s.aiDone && s.aiTries < MAX_AI_TRIES && s.lead === '' && eligibleForAi(s, c, now) && !storyExcluded(s, c.excluded)) out.push(i);
  }
  return out;
}

/** Advertising never costs a token: rated sponsored / score 1 locally. Returns how many were marked. */
export function markJunk(stories: Story[], c: AiCfg, now: number): number {
  let n = 0;
  for (const s of stories) {
    if (c.maxAgeHours > 0 && now - s.t > c.maxAgeHours * 3600) break;
    if (!s.aiDone && isAdvertising(s.title, s.summary)) {
      s.aiDone = true;
      s.score = 100;
      s.ctype = CT_SPONSORED;
      n++;
    }
  }
  return n;
}

/** Recently rated story leads sent as clustering context. Only leads that look related to a new story are sent. */
export function knownContext(stories: Story[], feedNames: string[], exclude: number[], newIdx: number[], now: number):
  { items: AiItem[]; indices: number[] } {
  const items: AiItem[] = [];
  const indices: number[] = [];
  const newWords = newIdx.map((i) => contentWords(stories[i]!));
  const ex = new Set(exclude);
  for (let i = 0; i < stories.length; i++) {
    if (items.length >= MAX_KNOWN) break;
    const cand = stories[i]!;
    if (now - cand.t > KNOWN_MAX_AGE_SECS) break;
    if (ex.has(i) || !cand.aiDone || cand.lead !== '' || cand.ctype === CT_SPONSORED) continue;
    if (newWords.length > 0) {
      const cw = contentWords(cand);
      if (!newWords.some((w) => plausiblySameStory(cw, w))) continue;
    }
    items.push({
      id: KNOWN_ID_BASE + 1 + items.length, source: pipeSafe(feedNames[cand.feed] ?? ''),
      age: ageLabel(now - cand.t), title: pipeSafe(clip(cand.title, MAX_KNOWN_TITLE_CHARS)), snippet: '',
    });
    indices.push(i);
  }
  return { items, indices };
}

export function sourceCodes(items: AiItem[], known: AiItem[]): { codes: Map<string, string>; legend: string } {
  const codes = new Map<string, string>();
  const parts: string[] = [];
  for (const item of [...items, ...known]) {
    if (item.source && !codes.has(item.source)) {
      const code = 'S' + (codes.size + 1);
      codes.set(item.source, code);
      parts.push(code + '=' + item.source);
    }
  }
  return { codes, legend: parts.length ? 'Sources: ' + parts.join(', ') + '\n' : '' };
}

/** Static text (the answer language is the only variable) so the provider can cache the longest prefix. */
export function systemPrompt(lang: string): string {
  return `Editor: prioritises headlines. Input per line: id|source code|age|title|teaser (codes: "Sources:"). Output ONLY JSON, one entry per id to rate, do not rate known stories (ids > 1000). Write category, summary and headline in {lang}:
{"items":[{"i":1,"c":"Category","s":7,"u":"","r":0,"h":"","t":false,"k":"standard"}]}
{"i":"id",
"c":"category: 1-2 words in {lang}, the topic of the story; use an existing category (exact name) ONLY if the story clearly belongs there by content - a country or region counts only if the story is about it, never because of the source's origin or language; otherwise, if fewer than 8 categories exist, create a new one, else the literal word Misc",
"s":"importance_score 1.00-10.00, a decimal with 2 decimals (e.g. 6.35) so that similar stories get different values: 9-10 crisis, disaster, breaking news, very broad impact; 7-8 nationally significant; 4-6 routine, background, analysis; 1-3 local, tabloid, advertising. Use the whole scale, mostly 3-6",
"u":"one_line_summary: one sentence in {lang}, max. 120 characters, without repeating the title; ONLY if s >= 6, otherwise empty",
"r":"story_ref: the same concrete event in several lines (known ones too): give all of them the id of the most informative one (prefer known ones), otherwise their own id",
"h":"headline: neutral headline in {lang}, max. 90 characters; ONLY if s >= 7 or r != i, otherwise empty",
"t":"timeless: true ONLY for an exclusive interview or in-depth analysis whose value does not decay with the day",
"k":"content_type: breaking (breaking news, first report) / analysis (in-depth analysis with own research) / roundup (link dump, review, podcast) / sponsored (advertising, giveaway) / standard (the rest, when in doubt)"}
Rules:
{"Age":"s rates independently of age (the app factors in freshness itself: bonus < 6 h, penalty > 24 h); use the time only for dates in the title",
"Penalty":"s -2 (min. 1) for opinion pieces (comment, column), clickbait (superlatives, question as headline), stories without substance (nothing new, empty teaser); in addition to the bands",
"Interests":"matching stories higher, do not downgrade the others"}

Calibration examples [title,age,s]:
[["Severe earthquake shakes major city, hundreds feared dead","1 h",9.85],
["Parliament passes law with noticeable consequences for millions of households","3 h",7.40],
["Study: industry expects slightly rising sales","5 h",5.15],
["Manufacturer releases software update","2 h",3.30],
["Local club celebrates 50th anniversary","4 h",1.20]]`.replaceAll('{lang}', lang);
}

export function buildRequestBody(items: AiItem[], categories: string[], c: AiCfg, known: AiItem[] = [], timeLine = ''): string {
  const cats = categories.filter((x) => x.length > 0);
  const interest = clip(c.interests.replace(/[\r\n]/g, ' '), MAX_INTEREST_CHARS);
  const { codes, legend } = sourceCodes(items, known);
  const code = (src: string) => codes.get(src) ?? 'S0';
  let lines = '';
  for (const it of items) lines += `${it.id}|${code(it.source)}|${it.age || 'unknown'}|${it.title}|${it.snippet}\n`;
  let knownBlock = '';
  if (known.length > 0) {
    knownBlock = 'Known (story_ref only):\n';
    for (const k of known) knownBlock += `${k.id}|${code(k.source)}|${k.age || 'unknown'}|${k.title}\n`;
  }
  const itemProps = {
    i: { type: 'integer' }, c: { type: 'string' }, s: { type: 'number' }, u: { type: 'string' },
    r: { type: 'integer' }, h: { type: 'string' }, t: { type: 'boolean' },
    k: { type: 'string', enum: [...CONTENT_TYPES] },
  };
  const schema = {
    type: 'object',
    properties: { items: { type: 'array', items: {
      type: 'object', properties: itemProps, required: ['i', 'c', 's', 'u', 'r', 'h', 't', 'k'], additionalProperties: false } } },
    required: ['items'],
    additionalProperties: false,
  };
  // static lines first, then the ones that change per request (keeps the cacheable prefix long)
  const user = 'Categories: [' + cats.join(', ') + ']\n' +
    (interest ? 'Interests: ' + interest + '\n' : '') +
    (timeLine ? 'Time: ' + timeLine + '\n' : '') +
    legend + knownBlock + 'New:\n' + lines;
  if (c.api === 'anthropic') {
    return JSON.stringify({
      model: c.model, max_tokens: c.maxTokens, temperature: 0, system: systemPrompt(c.lang),
      messages: [{ role: 'user', content: user }],
    });
  }
  const body: Record<string, unknown> = {
    model: c.model, temperature: 0,
    messages: [{ role: 'system', content: systemPrompt(c.lang) }, { role: 'user', content: user }],
  };
  if (c.jsonMode === 'object') body.response_format = { type: 'json_object' };
  else if (c.jsonMode !== 'none') {
    body.response_format = { type: 'json_schema', json_schema: { name: 'headline_ratings', strict: true, schema } };
  }
  return JSON.stringify(body);
}

// ---------------------------------------------------------------- response
export function cleanCategory(raw: string, known: string[] = []): string {
  const single = raw.split(/\s+/).filter(Boolean).join(' ');
  const clipped = single.length > MAX_CATEGORY_CHARS ? clip(single, MAX_CATEGORY_CHARS).replace(/^[. ]+|[. ]+$/g, '') : single;
  if (!clipped) return FALLBACK_CATEGORY;
  const lc = clipped.toLowerCase();
  if (['other', 'misc', 'miscellaneous', 'others', 'sonstige', 'sonstiges'].includes(lc)) return FALLBACK_CATEGORY;
  for (const name of known) if (name.toLowerCase() === lc) return name;
  return clipped;
}

/** Keeps the text from the first `{` to the last `}` (to the end when cut off): tolerates a ```json fence. */
export function unwrapJson(content: string): string {
  const first = content.indexOf('{');
  if (first < 0) return content;
  const last = content.lastIndexOf('}');
  return last > first ? content.slice(first, last + 1) : content.slice(first);
}

/** For a cut-off answer: every complete object of the "items" array is parsed on its own. */
export function salvageItems(text: string): unknown[] {
  const out: unknown[] = [];
  const marker = text.indexOf('"items"');
  if (marker < 0) return out;
  const arrayStart = text.indexOf('[', marker);
  if (arrayStart < 0) return out;
  let depth = 0;
  let objectStart = -1;
  let inString = false;
  let escaped = false;
  for (let pos = arrayStart + 1; pos < text.length; pos++) {
    const ch = text[pos]!;
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === '\\') escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === '"') inString = true;
    else if (ch === '{') { if (depth === 0) objectStart = pos; depth++; }
    else if (ch === '}') {
      if (depth > 0) {
        depth--;
        if (depth === 0 && objectStart >= 0) {
          try { out.push(JSON.parse(text.slice(objectStart, pos + 1))); } catch { /* skip */ }
          objectStart = -1;
        }
      }
    } else if (ch === ']' && depth === 0) break;
  }
  return out;
}

type J = Record<string, any>; // eslint-disable-line @typescript-eslint/no-explicit-any

/** Entries with unknown ids are dropped, scores clamped to 1..10. Fails (ok=false) when no usable rating results. */
export function parseAiResponse(body: string, validIds: number[], categories: string[], knownIds: number[] = []): AiOutcome {
  const known = categories.filter((x) => x.length > 0);
  const result = failed('');
  try {
    const root = JSON.parse(body) as J;
    if (root.error !== undefined && root.error !== null) {
      const m = typeof root.error === 'object' && root.error.message ? String(root.error.message) : 'API error';
      return failed(m.split('\n')[0]!);
    }
    let rawText = '';
    if (Array.isArray(root.content)) {
      for (const part of root.content) if (part?.type === 'text') rawText += part.text ?? '';
      if (root.stop_reason === 'refusal') return failed('refused');
    } else {
      const message = root.choices[0].message as J;
      if (typeof message.refusal === 'string' && message.refusal.length > 0) return failed('refused');
      rawText = String(message.content ?? '');
    }
    const contentText = unwrapJson(rawText);
    let entries: unknown[] = [];
    try {
      const content = JSON.parse(contentText) as J;
      if (content && Array.isArray(content.items)) entries = content.items;
    } catch {
      entries = salvageItems(contentText);
    }
    for (const raw of entries) {
      const e = raw as J;
      if (!e || typeof e !== 'object' || !Number.isInteger(e.i) || typeof e.s !== 'number') continue;
      const id = e.i as number;
      if (!validIds.includes(id)) continue;
      let storyRef = Number.isInteger(e.r) ? (e.r as number) : 0;
      if (storyRef !== id && !validIds.includes(storyRef) && !knownIds.includes(storyRef)) storyRef = 0;
      const ct = CONTENT_TYPES.indexOf(String(e.k ?? '') as (typeof CONTENT_TYPES)[number]);
      result.ratings.push({
        id, category: cleanCategory(String(e.c ?? ''), known),
        score: Math.round(Math.min(10, Math.max(1, e.s)) * 100) / 100,
        summary: String(e.u ?? '').trim(), storyRef,
        headline: clip(String(e.h ?? ''), MAX_HEADLINE_CHARS),
        timeless: e.t === true,
        contentType: ct >= 0 ? ct : CT_STANDARD,
      });
    }
    result.ok = result.ratings.length > 0;
    if (!result.ok) result.error = 'no usable ratings';
    const u = root.usage as J | undefined;
    if (u && typeof u === 'object') {
      if (u.input_tokens !== undefined) {
        result.cachedTokens = u.cache_read_input_tokens ?? 0;
        result.promptTokens = u.input_tokens + result.cachedTokens + (u.cache_creation_input_tokens ?? 0);
        result.completionTokens = u.output_tokens ?? 0;
      } else {
        result.promptTokens = u.prompt_tokens ?? 0;
        result.completionTokens = u.completion_tokens ?? 0;
        result.cachedTokens = u.prompt_tokens_details?.cached_tokens ?? 0;
      }
    }
    return result;
  } catch (err) {
    return failed('bad response: ' + String((err as Error).message).split('\n')[0]);
  }
}

/**
 * `indices[i]` is the story index of batch id i+1 (-1 if it vanished); `knownIdx[k]` that of context id
 * KNOWN_ID_BASE+1+k. On success rated stories get their fields and are folded by story_ref; unrated ones in the batch
 * count one failed try. On failure every story in the batch counts one. Raw RSS fields are never touched.
 */
export function applyRatings(stories: Story[], indices: number[], outcome: AiOutcome, knownIdx: number[] = []): void {
  const rated: boolean[] = new Array(indices.length).fill(false);
  const storyIdx = (id: number): number => {
    if (id >= 1 && id <= indices.length) return indices[id - 1]!;
    if (id > KNOWN_ID_BASE && id - KNOWN_ID_BASE - 1 < knownIdx.length) return knownIdx[id - KNOWN_ID_BASE - 1]!;
    return -1;
  };
  if (outcome.ok) {
    for (const r of outcome.ratings) {
      const si = storyIdx(r.id);
      if (si < 0 || r.id > indices.length) continue;
      const s = stories[si]!;
      s.aiDone = true;
      s.score = Math.round(r.score * 100);
      s.aiSum = r.summary;
      s.cat = r.category;
      s.hero = r.headline;
      s.timeless = r.timeless;
      s.ctype = r.contentType;
      rated[r.id - 1] = true;
    }
    // children[leadId] = indices of stories folded into that lead; built once, kept current while folding
    const children = new Map<string, number[]>();
    const byId = new Map<string, number>();
    stories.forEach((x, k) => {
      byId.set(x.id, k);
      if (x.lead !== '') { const l = children.get(x.lead); if (l) l.push(k); else children.set(x.lead, [k]); }
    });
    for (const r of outcome.ratings) {
      const si = storyIdx(r.id);
      if (si < 0 || r.id > indices.length || r.storyRef === 0 || r.storyRef === r.id) continue;
      const ti = storyIdx(r.storyRef);
      if (ti < 0 || ti === si) continue;
      let lead = ti; // a lead that was itself folded: use its lead
      if (stories[lead]!.lead !== '') {
        const k = byId.get(stories[lead]!.lead);
        if (k !== undefined) lead = k;
      }
      if (lead === si) continue;
      const leadId = stories[lead]!.id;
      const siId = stories[si]!.id;
      const moved = children.get(siId) ?? [];
      children.delete(siId);
      const kids = children.get(leadId) ?? [];
      for (const k of moved) if (k !== si && stories[k]!.lead === siId) { // skip entries made stale by an earlier re-fold
        stories[k]!.lead = leadId; kids.push(k); }
      stories[si]!.lead = leadId;
      kids.push(si);
      children.set(leadId, kids);
    }
  }
  indices.forEach((idx, slot) => { if (idx >= 0 && !rated[slot]) stories[idx]!.aiTries++; });
}

export function endpointUrl(c: AiCfg): string {
  const base = c.baseUrl.trim().replace(/\/+$/, '');
  const path = c.api === 'anthropic' ? '/messages' : '/chat/completions';
  return base.endsWith(path) ? base : base + path;
}

export function requestHeaders(c: AiCfg, key: string): { bearer: string; headers: [string, string][] } {
  const useKey = key.toLowerCase() !== 'none';
  const headers: [string, string][] = [];
  let bearer = '';
  if (c.api === 'anthropic') {
    if (useKey) headers.push(['x-api-key', key]);
    headers.push(['anthropic-version', '2023-06-01']);
  } else if (useKey) bearer = key;
  headers.push(...c.headers);
  return { bearer, headers };
}

/** One HTTPS request. Never throws. */
export async function rateBatch(c: AiCfg, items: AiItem[], categories: string[], known: AiItem[] = [], timeLine = ''): Promise<AiOutcome> {
  if (items.length === 0) return failed('nothing to rate');
  if (!c.enabled || aiProblem(c)) return failed(aiProblem(c));
  try {
    const { bearer, headers } = requestHeaders(c, effectiveKey(c));
    const r = await httpPostJson(endpointUrl(c), bearer, buildRequestBody(items, categories, c, known, timeLine), false, c.timeoutSec * 1000, headers);
    if (r.err) return failed(r.err);
    if (r.status !== 200 && r.body.length === 0) return failed('HTTP ' + r.status);
    const out = parseAiResponse(r.body, items.map((i) => i.id), categories, known.map((i) => i.id));
    if (!out.ok && !out.error) out.error = 'HTTP ' + r.status;
    return out;
  } catch (err) {
    return failed(String((err as Error).message).split('\n')[0]);
  }
}

// ---------------------------------------------------------------- ranking
/** Freshness: +1 for a brand-new story fading to 0 at 6 h; nothing up to 24 h; then fading to -2 at 48 h (not timeless). */
function timeAdjust(age: number, timeless: boolean): number {
  if (age < 6 * 3600) return 1 - age / (6 * 3600);
  if (age > 24 * 3600 && !timeless) return -2 * Math.min(1, (age - 24 * 3600) / (24 * 3600));
  return 0;
}

function heuristicScore(mentions: number, age: number): number {
  const fresh = Math.min(1, Math.max(0.25, 1 - age / (36 * 3600)));
  return Math.min(HEURISTIC_MAX, Math.max(1, UNRATED_BASE * (1 + 0.5 * (Math.max(1, mentions) - 1)) * fresh));
}

export const aiScore = (s: Story): number => s.score / 100;

/** Cap on the summed positive ranking bonuses. */
const MAX_BONUS = 2;

/**
 * Fine-grained ranking value (at least 1, no upper clamp so top stories keep their order): AI score + bonuses
 * (cross-source up to +2, freshness up to +1, breaking/analysis +1; together at most +2) + the full staleness penalty.
 */
export function effScore(s: Story, now: number): number {
  const age = Math.max(0, now - s.t);
  if (!s.aiDone || s.score === 0) return heuristicScore(s.cover, age);
  const fresh = timeAdjust(age, s.timeless);
  let bonus = Math.min(Math.max(1, s.cover) - 1, 2) + Math.max(0, fresh);
  if (s.ctype === CT_BREAKING || s.ctype === CT_ANALYSIS) bonus += 1;
  let e = Math.max(1, aiScore(s) + Math.min(bonus, MAX_BONUS) + Math.min(0, fresh));
  if (s.ctype === CT_ROUNDUP) e = Math.min(e, 5);
  return e;
}

export const effInt = (s: Story, now: number): number => Math.min(10, Math.max(1, Math.round(effScore(s, now))));

/** Sponsored and excluded stories, and rated stories below the minimum score, drop out of the list. */
export function hiddenByAi(s: Story, c: AiCfg, now: number): boolean {
  if (storyExcluded(s, c.excluded)) return true;
  if (!s.aiDone) return false;
  if (s.cat !== '' && isExcluded(s.cat, c.excluded)) return true; // ignore also matches the AI category
  if (s.ctype === CT_SPONSORED) return true;
  return c.minScore > 0 && effInt(s, now) < c.minScore;
}
