/** The `:` command line (port of runCmd / aiCmd / daemonCmd). Bare `:sort`, `:ai`, `:del` and `:add <url>` open a picker. */
import { type Store, type SortCol } from './store.js';
import { type Engine } from './engine.js';
import { newFeed, hostOf, nowUnix } from './types.js';
import { MAX_FEEDS, cfgPath, importAiConfig } from './config.js';
import { aiProblem, eligibleForAi, validIgnore } from './ai.js';
import { RemoteDaemon } from './daemon.js';

const SORT_COLS: Record<string, SortCol> = {
  age: 'age', source: 'source', feed: 'source', cover: 'cover', coverage: 'cover', ai: 'ai', score: 'ai', title: 'title', headline: 'title',
};

function touchAi(s: Store): void {
  s.cfg.aiTouched = true;
  s.hooks.saveConfig();
}

function resetAiTries(s: Store): void {
  for (const st of s.stories) if (!st.aiDone) st.aiTries = 0;
}

function addFeed(s: Store, e: Engine, url: string, cat: string, name: string): void {
  const f = newFeed({ cat: cat.toUpperCase(), name, url });
  s.feeds.push(f);
  s.buildNav();
  s.hooks.saveConfig();
  s.hooks.feedAdded(f);
  if (!s.useDaemon || s.noNet) e.enqueue(s.feeds.length - 1);
  s.msg = 'added ' + name;
  s.emit();
}

function aiCmd(s: Store, e: Engine, p: string[]): void {
  const ai = s.cfg.ai;
  const sub = (p[1] ?? '').toLowerCase();
  switch (sub) {
    case 'on': case 'off':
      ai.enabled = sub === 'on';
      touchAi(s);
      resetAiTries(s);
      s.rebuildView(s.currentId());
      if (ai.enabled && aiProblem(ai)) s.msg = `AI on, but ${aiProblem(ai)}: set @aiurl / @aimodel / @aikey (or @aikeyenv) in feeds.txt`;
      else { s.msg = 'AI ' + sub; e.startAi(true); }
      break;
    case 'key':
      if (p.length < 3) { s.msg = 'usage: :ai key <api key>'; return; }
      ai.apiKey = p[2]!;
      touchAi(s);
      resetAiTries(s);
      s.aiLastErr = '';
      s.msg = 'AI key saved (stored in feeds.txt)';
      e.startAi(true);
      break;
    case 'model':
      if (p.length < 3) { s.msg = 'model: ' + ai.model; return; }
      ai.model = p[2]!;
      touchAi(s);
      s.msg = 'AI model ' + ai.model;
      break;
    case 'url':
      if (p.length < 3) { s.msg = 'url: ' + ai.baseUrl; return; }
      ai.baseUrl = p[2]!;
      touchAi(s);
      s.msg = 'AI url ' + ai.baseUrl;
      break;
    case 'api':
      if (p.length < 3 || !['openai', 'anthropic'].includes(p[2]!.toLowerCase())) { s.msg = `api: ${ai.api}   usage: :ai api openai|anthropic`; return; }
      ai.api = p[2]!.toLowerCase() as 'openai' | 'anthropic';
      touchAi(s);
      s.msg = 'AI api style ' + ai.api;
      break;
    case 'rerate': {
      if (!s.aiActive()) { s.msg = 'AI is not active (:ai on, :ai key <key>)'; return; }
      const tnow = nowUnix();
      let n = 0;
      for (const st of s.stories) {
        if (n >= ai.maxBatch) break;
        if (eligibleForAi(st, ai, tnow)) { st.aiDone = false; st.aiTries = 0; st.lead = ''; n++; }
      }
      s.dirtyCache = true;
      s.msg = `re-rating ${n} stories`;
      e.startAi(true);
      break;
    }
    case 'import': {
      const from = importAiConfig(s.cfg, cfgPath(s.dir));
      if (!from) { s.msg = 'no AI settings found in the Windows version (set SIGNALGRID_IMPORT=<path to its feeds.txt>)'; return; }
      s.hooks.saveConfig();
      resetAiTries(s);
      s.rebuildView(s.currentId());
      s.msg = 'AI settings taken over from ' + from;
      e.startAi(true);
      break;
    }
    case 'status': case '':
      s.msg = `AI ${ai.enabled ? 'on' : 'off'}  ${ai.api} ${ai.model} @ ${ai.baseUrl}` + (aiProblem(ai) ? `  (${aiProblem(ai)})` : '');
      break;
    default:
      s.msg = 'usage: :ai on|off | key <k> | model <m> | url <u> | api openai|anthropic | rerate | import | status';
  }
}

function daemonCmd(s: Store, e: Engine, p: string[]): void {
  const c = s.cfg;
  const sub = (p[1] ?? '').toLowerCase();
  switch (sub) {
    case 'remote':
      if (p.length < 4 || !p[2]!.startsWith('http')) { s.msg = 'usage: :daemon remote <http(s)://host:port> <token> [insecure]'; return; }
      c.daemonUrl = p[2]!;
      c.daemonToken = p[3]!;
      c.daemonInsecure = (p[4] ?? '').toLowerCase() === 'insecure';
      c.feedDaemonOff = false;
      s.hooks.saveConfig();
      s.msg = 'external daemon saved - restart SignalGrid to use it (:daemon test checks it now)';
      break;
    case 'local': case 'auto':
      c.daemonUrl = ''; c.daemonToken = ''; c.feedDaemonOff = false;
      s.hooks.saveConfig();
      s.msg = 'own fetching (no daemon) - restart SignalGrid to apply';
      break;
    case 'never': case 'off':
      c.daemonUrl = ''; c.daemonToken = ''; c.feedDaemonOff = true;
      s.hooks.saveConfig();
      s.msg = 'daemon off, own fetching only - restart SignalGrid to apply';
      break;
    case 'test': {
      if (!c.daemonUrl) { s.msg = 'no external daemon configured (:daemon remote <url> <token> [insecure])'; return; }
      s.busy = 'testing external daemon...';
      const d = e.remote ?? new RemoteDaemon(c.daemonUrl, c.daemonToken, c.daemonInsecure, 10);
      void d.check().then((r) => {
        s.busy = '';
        s.msg = r ? 'external daemon: ' + r : 'external daemon: connection ok';
        s.emit();
      });
      break;
    }
    default:
      s.msg = 'usage: :daemon remote <url> <token> [insecure] | local | never | test';
  }
}

export function runCmd(s: Store, e: Engine, line: string): void {
  const p = line.trim().split(/\s+/).filter(Boolean);
  if (p.length === 0) return;
  switch (p[0]) {
    case 'q': case 'quit': case 'exit': s.hooks.quit(); break;
    case 'r': case 'refresh': e.refreshAll(); break;
    case 'add': {
      if (p.length < 2 || !p[1]!.startsWith('http')) { s.msg = 'usage: :add <url> [category] [name...]'; return; }
      const url = p[1]!.replace(/([?&])utm_source(=[^&#]*)?(&|(?=#)|$)/i, (_m, sep, _v, tail) => (tail === '&' ? sep : '')).replace(/[?&]$/, '');
      if (s.feeds.some((f) => f.url === url)) { s.msg = 'feed already present'; return; }
      if (s.feeds.length >= MAX_FEEDS) { s.msg = `feed limit (${MAX_FEEDS}) reached`; return; }
      const name = p.length > 3 ? p.slice(3).join(' ') : hostOf(url);
      if (p.length > 2) { addFeed(s, e, url, p[2]!, name); return; }
      const cats = s.cats();
      if (!cats.includes('MISC')) cats.push('MISC');
      s.picker = {
        title: `Category for ${name}`,
        items: cats.map((c) => ({ label: c, value: c })),
        onSelect: (cat) => addFeed(s, e, url, cat, name),
      };
      s.emit();
      break;
    }
    case 'del': {
      const it = s.nav[s.navSel];
      if (it?.kind !== 'feed') { s.msg = 'select a feed in the sources pane first'; return; }
      const fi = it.idx;
      const name = s.feeds[fi]!.name;
      s.picker = {
        title: `Remove ${name} and its stories?`,
        items: [{ label: 'No', value: 'no' }, { label: 'Yes, remove', value: 'yes' }],
        onSelect: (v) => {
          if (v !== 'yes') return;
          s.deleteFeed(fi);
          s.msg = 'removed ' + name;
        },
      };
      s.emit();
      break;
    }
    case 'daemon': daemonCmd(s, e, p); break;
    case 'ai':
      if (p.length === 1) {
        s.picker = {
          title: 'AI',
          items: [
            { label: s.cfg.ai.enabled ? 'Turn AI off' : 'Turn AI on', value: s.cfg.ai.enabled ? 'off' : 'on' },
            { label: 'Status', value: 'status' },
            { label: 'Re-rate newest batch', value: 'rerate' },
          ],
          onSelect: (v) => { aiCmd(s, e, ['ai', v]); s.emit(); },
        };
        s.emit();
      } else aiCmd(s, e, p);
      break;
    case 'ignore': case 'unignore': {
      const list = (): string => 'ignored words: ' + (s.cfg.ai.excluded.length ? s.cfg.ai.excluded.join(' ') : 'none');
      if (p.length < 2) { s.msg = list() + '   usage: :ignore <word...> | :unignore <word...>'; return; }
      const rest = line.trim().slice(p[0]!.length).trim();
      const entries = rest.startsWith('/') ? [rest] : p.slice(1).map((w) => w.toLowerCase()); // a /regex/ is one entry, spaces included
      for (const t of entries) {
        if (p[0] === 'ignore') {
          const bad = validIgnore(t);
          if (bad) { s.msg = 'bad regex: ' + bad; return; }
          if (!s.cfg.ai.excluded.includes(t)) s.cfg.ai.excluded.push(t);
        } else s.cfg.ai.excluded = s.cfg.ai.excluded.filter((x) => x !== t);
      }
      s.cfg.aiTouched = true;
      s.hooks.saveConfig();
      s.rebuildView(s.currentId());
      s.msg = list();
      break;
    }
    case 'watch':
      s.cfg.watch = p.slice(1).map((w) => w.toLowerCase());
      s.hooks.saveConfig();
      s.msg = 'watching: ' + s.cfg.watch.join(' ');
      break;
    case 'font': s.msg = 'font is set by the terminal'; break;
    case 'sort': {
      const arg = (p[1] ?? '').toLowerCase();
      const col = SORT_COLS[arg];
      if (col) { s.sortBy(col); break; }
      if (!arg) {
        s.picker = {
          title: 'Sort by',
          items: [
            { label: 'Time (default)', value: 'time' }, { label: 'Hot (AI score / coverage)', value: 'hot' },
            { label: 'Age', value: 'age' }, { label: 'Source', value: 'source' }, { label: 'Coverage ×N', value: 'cover' },
            { label: 'AI score', value: 'ai' }, { label: 'Headline', value: 'title' },
          ],
          onSelect: (v) => runCmd(s, e, 'sort ' + v),
        };
        s.emit();
        break;
      }
      s.sortCol = 'none';
      s.sortRev = false;
      s.sortHot = arg === 'hot';
      s.rebuildView(s.currentId());
      s.msg = 'sort: ' + (s.sortHot ? (s.aiActive() ? 'AI score' : 'coverage') : 'time');
      break;
    }
    case 'interval': {
      const v = parseInt(p[1] ?? '', 10);
      if (!Number.isNaN(v)) {
        s.cfg.interval = Math.min(86400, Math.max(60, v));
        s.hooks.saveConfig();
        s.msg = `interval ${s.cfg.interval}s`;
      }
      break;
    }
    case 'read':
      for (const st of s.stories) st.read = true;
      s.recompute();
      s.rebuildView(s.currentId());
      s.dirtyCache = true;
      s.msg = 'all marked read';
      break;
    case 'help': s.showHelp = true; break;
    default: s.msg = 'unknown command: ' + p[0];
  }
  s.emit();
}
