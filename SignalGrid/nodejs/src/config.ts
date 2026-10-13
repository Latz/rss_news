/** feeds.txt (feed list + @directives), cache.tsv and ai-usage.txt: same formats as the Nim/Windows version. */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { type AiCfg, defaultAiCfg, isRegexEntry } from './ai.js';
import { type Feed, type Story, newFeed, newStory } from './types.js';

export const MAX_FEEDS = 64;

export interface Config {
  interval: number;
  watch: string[];
  font: string; // kept so a feeds.txt shared with the Windows version keeps its @font line
  feedDaemonOff: boolean;
  daemonUrl: string;
  daemonToken: string;
  daemonInsecure: boolean;
  ai: AiCfg;
  aiTouched: boolean;
  feeds: Feed[];
}

export function newConfig(): Config {
  return {
    interval: 600, watch: [], font: '', feedDaemonOff: false, daemonUrl: '', daemonToken: '', daemonInsecure: false,
    ai: defaultAiCfg(), aiTouched: false, feeds: [],
  };
}

export function dataDir(): string {
  if (process.env.SIGNALGRID_HOME) return process.env.SIGNALGRID_HOME;
  if (process.platform === 'win32') return path.join(process.env.APPDATA ?? path.join(os.homedir(), 'AppData', 'Roaming'), 'SignalGrid');
  return path.join(process.env.XDG_CONFIG_HOME ?? path.join(os.homedir(), '.config'), 'signalgrid');
}

export const cfgPath = (dir: string) => path.join(dir, 'feeds.txt');
export const cachePath = (dir: string) => path.join(dir, 'cache.tsv');
const metaPath = (dir: string) => path.join(dir, 'feedmeta.tsv');

/** url, etag, last-modified (tab separated) per feed: lets the next start send conditional GETs. */
function serializeMeta(feeds: Feed[]): string {
  return feeds.filter((f) => f.etag || f.lastMod).map((f) => [f.url, clean(f.etag), clean(f.lastMod)].join('\t')).join('\n') + '\n';
}

export function loadFeedMeta(dir: string, feeds: Feed[]): void {
  try {
    const byUrl = new Map(feeds.map((f) => [f.url, f] as const));
    for (const line of fs.readFileSync(metaPath(dir), 'utf8').split('\n')) {
      const [url, etag, lastMod] = line.split('\t');
      const f = url ? byUrl.get(url) : undefined;
      if (f) { f.etag = etag ?? ''; f.lastMod = lastMod ?? ''; }
    }
  } catch { /* no meta yet */ }
}

/** feeds.txt shipped with the program (the project folder, one level above src/ or dist/). */
function bundledFeeds(): string {
  const here = path.dirname(fileURLToPath(import.meta.url));
  return path.join(here, '..', 'feeds.txt');
}

const HEADER = '# SignalGrid feeds:  CATEGORY | NAME | URL\n';

export function parseConfig(text: string): Config {
  const c = newConfig();
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line[0] === '#') continue;
    if (line[0] === '@') {
      const p = line.split(/\s+/);
      const arg = line.slice(p[0]!.length).trim();
      const num = (lo: number, hi: number): number => {
        const v = parseInt(arg, 10);
        return Number.isNaN(v) ? -1 : Math.min(hi, Math.max(lo, v));
      };
      const ai = c.ai;
      switch (p[0]) {
        case '@interval': { const v = num(60, 86400); if (v >= 0) c.interval = v; break; }
        case '@watch': c.watch = p.slice(1).map((w) => w.toLowerCase()); break;
        case '@feeddaemon':
          c.feedDaemonOff = (p[1] ?? '').toLowerCase() === 'never';
          if (p.length > 3 && p[1]!.toLowerCase() === 'remote') {
            c.daemonUrl = p[2]!;
            c.daemonToken = p[3]!;
            c.daemonInsecure = (p[4] ?? '').toLowerCase() === 'insecure';
          }
          break;
        case '@font': c.font = arg; break;
        case '@ai': c.aiTouched = true; ai.enabled = ['on', 'true', '1', 'yes'].includes(arg.toLowerCase()); break;
        case '@aiurl': c.aiTouched = true; if (arg) ai.baseUrl = arg; break;
        case '@aimodel': c.aiTouched = true; if (arg) ai.model = arg; break;
        case '@aikey': c.aiTouched = true; ai.apiKey = arg; break;
        case '@ailang': c.aiTouched = true; if (arg) ai.lang = arg; break;
        case '@aibatch': { c.aiTouched = true; const v = num(1, 100); if (v >= 0) ai.maxBatch = v; break; }
        case '@aiage': { c.aiTouched = true; const v = num(0, 720); if (v >= 0) ai.maxAgeHours = v; break; }
        case '@aisnippet': { c.aiTouched = true; const v = num(0, 800); if (v >= 0) ai.snippetChars = v; break; }
        case '@aitimeout': { c.aiTouched = true; const v = num(5, 300); if (v >= 0) ai.timeoutSec = v; break; }
        case '@aiminscore': { c.aiTouched = true; const v = num(0, 10); if (v >= 0) ai.minScore = v; break; }
        case '@aiinterests': c.aiTouched = true; ai.interests = arg; break;
        case '@aiapi': c.aiTouched = true; if (['openai', 'anthropic'].includes(arg.toLowerCase())) ai.api = arg.toLowerCase() as AiCfg['api']; break;
        case '@aikeyenv': c.aiTouched = true; ai.keyEnv = arg; break;
        case '@aijson': c.aiTouched = true; if (['schema', 'object', 'none'].includes(arg.toLowerCase())) ai.jsonMode = arg.toLowerCase() as AiCfg['jsonMode']; break;
        case '@aimaxtokens': { c.aiTouched = true; const v = num(256, 64000); if (v >= 0) ai.maxTokens = v; break; }
        case '@aiheader': {
          c.aiTouched = true;
          const k = arg.indexOf(':');
          if (k > 0) ai.headers.push([arg.slice(0, k).trim(), arg.slice(k + 1).trim()]);
          break;
        }
        case '@aiexclude': c.aiTouched = true; ai.excluded.push(...p.slice(1).map((w) => w.toLowerCase())); break;
        case '@ignore': c.aiTouched = true; if (arg) ai.excluded.push(isRegexEntry(arg) ? arg : arg.toLowerCase()); break; // one entry per line: a /regex/ may hold spaces
      }
      continue;
    }
    const p = line.split('|');
    if (p.length === 3 && p[2]!.trim() && c.feeds.length < MAX_FEEDS) {
      c.feeds.push(newFeed({ cat: p[0]!.trim().toUpperCase(), name: p[1]!.trim(), url: p[2]!.trim() }));
    }
  }
  return c;
}

export function serializeConfig(c: Config): string {
  let s = HEADER + '@interval ' + c.interval + '\n';
  if (c.font) s += '@font ' + c.font + '\n';
  if (c.watch.length) s += '@watch ' + c.watch.join(' ') + '\n';
  if (c.feedDaemonOff) s += '@feeddaemon never\n';
  else if (c.daemonUrl) s += `@feeddaemon remote ${c.daemonUrl} ${c.daemonToken}${c.daemonInsecure ? ' insecure' : ''}\n`;
  if (c.aiTouched) {
    const a = c.ai;
    s += `@ai ${a.enabled ? 'on' : 'off'}\n@aiapi ${a.api}\n`;
    if (a.baseUrl) s += '@aiurl ' + a.baseUrl + '\n';
    if (a.model) s += '@aimodel ' + a.model + '\n';
    if (a.keyEnv) s += '@aikeyenv ' + a.keyEnv + '\n';
    s += `@aijson ${a.jsonMode}\n@aimaxtokens ${a.maxTokens}\n`;
    for (const [k, v] of a.headers) s += `@aiheader ${k}: ${v}\n`;
    s += `@ailang ${a.lang}\n@aibatch ${a.maxBatch}\n@aiage ${a.maxAgeHours}\n`;
    s += `@aisnippet ${a.snippetChars}\n@aitimeout ${a.timeoutSec}\n@aiminscore ${a.minScore}\n`;
    if (a.apiKey) s += '@aikey ' + a.apiKey + '\n';
    if (a.interests) s += '@aiinterests ' + a.interests.replace(/\n/g, ' ') + '\n';
    for (const e of a.excluded) s += '@ignore ' + e + '\n';
  }
  for (const f of c.feeds) s += `${f.cat} | ${f.name} | ${f.url}\n`;
  return s;
}

/** Reads feeds.txt; on first start it is seeded from the shipped feeds.txt. */
export function loadConfig(dir: string): Config {
  const file = cfgPath(dir);
  fs.mkdirSync(dir, { recursive: true });
  if (!fs.existsSync(file)) {
    const src = bundledFeeds();
    try {
      if (fs.existsSync(src)) fs.copyFileSync(src, file);
      else throw new Error('no bundled list');
    } catch {
      fs.writeFileSync(file, HEADER + '# Add feeds here or with :add <url> [CATEGORY] [name]\n@interval 600\n');
    }
  }
  return parseConfig(fs.readFileSync(file, 'utf8'));
}

export function saveConfig(dir: string, c: Config): void {
  try { fs.writeFileSync(cfgPath(dir), serializeConfig(c)); } catch { /* read-only dir */ }
}

// ---------------------------------------------------------------- cache.tsv
const clean = (s: string) => s.replace(/[\t\n\r]/g, ' ');

export function serializeCache(stories: Story[], feeds: Feed[]): string {
  const rows: string[] = [];
  for (const st of stories) {
    const f = feeds[st.feed];
    if (!f) continue;
    rows.push([
      st.id, f.url, String(st.t), (st.read ? 'r' : '') + (st.star ? 's' : ''), clean(st.title), clean(st.link),
      clean(st.summary), (st.score / 100).toFixed(2), (st.aiDone ? 'd' : '') + (st.timeless ? 't' : ''),
      String(st.aiTries), String(st.ctype), st.lead, clean(st.cat), clean(st.aiSum), clean(st.hero),
    ].join('\t'));
  }
  return rows.length ? rows.join('\n') + '\n' : '';
}

export function saveCache(dir: string, stories: Story[], feeds: Feed[]): void {
  const file = cachePath(dir);
  try {
    fs.writeFileSync(metaPath(dir), serializeMeta(feeds));
    fs.writeFileSync(file + '.tmp', serializeCache(stories, feeds));
    fs.renameSync(file + '.tmp', file);
  } catch { /* ignore */ }
}

/** Same as saveCache, but the disk write does not block the event loop (serialization still runs inline). */
export async function saveCacheAsync(dir: string, stories: Story[], feeds: Feed[]): Promise<void> {
  const file = cachePath(dir);
  try {
    const meta = serializeMeta(feeds);
    const body = serializeCache(stories, feeds);
    await fs.promises.writeFile(metaPath(dir), meta);
    await fs.promises.writeFile(file + '.tmp', body);
    await fs.promises.rename(file + '.tmp', file);
  } catch { /* ignore */ }
}

export function parseCache(text: string, feeds: Feed[], seen: Set<string>): Story[] {
  const urls = new Map<string, number>();
  feeds.forEach((f, i) => urls.set(f.url, i));
  const out: Story[] = [];
  for (const line of text.split('\n')) {
    if (!line) continue;
    const p = line.replace(/\r$/, '').split('\t');
    if (p.length < 6 || !urls.has(p[1]!)) continue;
    const t = parseInt(p[2]!, 10);
    if (Number.isNaN(t) || !/^[0-9a-fA-F]{1,16}$/.test(p[0]!)) continue;
    const s = newStory({
      id: p[0]!.toLowerCase().padStart(16, '0'), feed: urls.get(p[1]!)!, t,
      read: p[3]!.includes('r'), star: p[3]!.includes('s'), title: p[4]!, link: p[5]!, summary: p[6] ?? '',
    });
    if (p.length > 14) {
      const sc = parseFloat(p[7]!);
      if (!Number.isNaN(sc)) s.score = Math.min(1000, Math.max(0, Math.round(sc * 100)));
      s.aiTries = Math.min(255, Math.max(0, parseInt(p[9]!, 10) || 0));
      s.ctype = Math.min(4, Math.max(0, parseInt(p[10]!, 10) || 0));
      s.lead = p[11] ? p[11].toLowerCase().padStart(16, '0') : '';
      s.aiDone = p[8]!.includes('d');
      s.timeless = p[8]!.includes('t');
      s.cat = p[12]!;
      s.aiSum = p[13]!;
      s.hero = p[14]!;
    }
    if (seen.has(s.id)) continue;
    seen.add(s.id);
    out.push(s);
  }
  return out;
}

export function loadCache(dir: string, feeds: Feed[], seen: Set<string>): Story[] {
  try { return parseCache(fs.readFileSync(cachePath(dir), 'utf8'), feeds, seen); } catch { return []; }
}

// ---------------------------------------------------------------- ai-usage.txt
export interface AiUsage { day: string; reqs: number; prompt: number; cached: number; compl: number }

export const today = (): string => {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

export function loadAiUsage(dir: string): AiUsage {
  const u: AiUsage = { day: today(), reqs: 0, prompt: 0, cached: 0, compl: 0 };
  try {
    const p = fs.readFileSync(path.join(dir, 'ai-usage.txt'), 'utf8').trim().split('\t');
    if (p.length === 5 && p[0] === u.day) {
      u.reqs = parseInt(p[1]!, 10) || 0;
      u.prompt = parseInt(p[2]!, 10) || 0;
      u.cached = parseInt(p[3]!, 10) || 0;
      u.compl = parseInt(p[4]!, 10) || 0;
    }
  } catch { /* none yet */ }
  return u;
}

// ---------------------------------------------------------------- import of the AI settings of the Windows version
/** feeds.txt files of the Windows (Nim) version that may hold the AI settings: its data folder, also seen from WSL. */
export function windowsConfigCandidates(): string[] {
  const out: string[] = [];
  const here = path.dirname(fileURLToPath(import.meta.url));
  if (process.env.SIGNALGRID_IMPORT) out.push(process.env.SIGNALGRID_IMPORT);
  out.push(path.join(here, '..', 'ai.local.txt')); // untracked copy of the @ai lines, reachable from any OS that sees the project
  if (process.env.APPDATA) out.push(path.join(process.env.APPDATA, 'SignalGrid', 'feeds.txt'));
  try { // WSL: the Windows drive is mounted under /mnt/c
    for (const u of fs.readdirSync('/mnt/c/Users')) out.push(`/mnt/c/Users/${u}/AppData/Roaming/SignalGrid/feeds.txt`);
  } catch { /* not WSL */ }
  out.push(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'Windows', 'feeds.txt'));
  return out;
}

/** Copies the AI settings (provider, model, key, tuning) from the first Windows config that has a usable provider. */
export function importAiConfig(cfg: Config, own: string, candidates = windowsConfigCandidates()): string {
  for (const file of candidates) {
    try {
      if (path.resolve(file) === path.resolve(own) || !fs.existsSync(file)) continue;
      const src = parseConfig(fs.readFileSync(file, 'utf8'));
      if (!src.aiTouched || !src.ai.baseUrl || !src.ai.model) continue;
      cfg.ai = { ...src.ai };
      cfg.aiTouched = true;
      return file;
    } catch { /* unreadable: try the next */ }
  }
  return '';
}

export function saveAiUsage(dir: string, u: AiUsage): void {
  const f = path.join(dir, 'ai-usage.txt');
  try {
    fs.writeFileSync(f + '.tmp', [u.day, u.reqs, u.prompt, u.cached, u.compl].join('\t'));
    fs.renameSync(f + '.tmp', f);
  } catch { /* ignore */ }
}
