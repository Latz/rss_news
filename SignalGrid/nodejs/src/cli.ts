#!/usr/bin/env node
/** SignalGrid - keyboard-first, ultra-dense RSS/Atom terminal (Node.js + Ink). */
import fs from 'node:fs';
import path from 'node:path';
import open from 'open';
import { runTiming, startCpuLog } from './perf.js';
import clipboard from 'clipboardy';
import { runTui } from './tui/app.js';
import { Store } from './store.js';
import { Engine } from './engine.js';
import {
  cfgPath, dataDir, importAiConfig, loadAiUsage, loadCache, loadConfig, loadFeedMeta, newConfig, saveConfig,
} from './config.js';
import { newFeed, newStory, nowUnix, storyId } from './types.js';

const args = process.argv.slice(2);
const flag = (n: string) => args.includes(n);

if (flag('--help') || flag('-h')) {
  console.log([
    'signalgrid [--offline] [--synth N] [--timing] [--cpu-log]',
    '  --offline   no network (no fetching, no AI, no daemon)',
    '  --synth N   N fake stories, never persisted',
    '  --timing    headless benchmark of the hot paths, writes timing.txt',
    '  --cpu-log   log CPU / frames / RSS every 10 s to cpu.txt (data dir)',
  ].join('\n'));
  process.exit(0);
}

if (!process.stdin.isTTY && !process.env.SIGNALGRID_ALLOW_NO_TTY && !flag('--timing')) {
  console.error('signalgrid needs an interactive terminal (stdin is not a TTY).');
  process.exit(1);
}

const store = new Store();
store.dir = dataDir();
store.noNet = flag('--offline');
const synthIdx = args.indexOf('--synth');
const synthN = synthIdx >= 0 ? Math.max(0, parseInt(args[synthIdx + 1] ?? '5000', 10) || 5000) : 0;
store.synth = synthN > 0;

function synth(n: number): void {
  const cfg = newConfig();
  const cats = ['WORLD', 'TECH', 'SCIENCE', 'BUSINESS'];
  for (let i = 0; i < 20; i++) cfg.feeds.push(newFeed({ cat: cats[i % 4]!, name: `Feed ${i + 1}`, url: `https://example.com/${i}.xml`, status: 'ok' }));
  store.cfg = cfg;
  store.feeds = cfg.feeds;
  const words = ['market', 'storm', 'election', 'launch', 'quantum', 'climate', 'merger', 'outage', 'protest', 'rocket', 'vaccine', 'summit', 'inflation', 'chip', 'ocean'];
  const now = nowUnix();
  for (let i = 0; i < n; i++) {
    const w = (k: number) => words[(i * 7 + k * 13) % words.length]!;
    const title = `${w(0)} ${w(1)} update ${w(2)} case ${i}`;
    store.stories.push(newStory({
      id: storyId('synth', '', String(i), title), feed: i % 20, t: now - i * 40, title, link: `https://example.com/${i}`,
      summary: `Synthetic story number ${i} about ${w(0)} and ${w(1)}.`, read: i % 3 === 0,
    }));
  }
}

if (store.synth) synth(synthN);
else {
  store.cfg = loadConfig(store.dir);
  if (!store.noNet && !store.cfg.ai.baseUrl) { // no AI provider here yet: take the one of the Windows version
    const from = importAiConfig(store.cfg, cfgPath(store.dir));
    if (from) { saveConfig(store.dir, store.cfg); store.msg = 'AI settings taken over from ' + from; }
  }
  store.feeds = store.cfg.feeds;
  store.stories = loadCache(store.dir, store.feeds, store.seen);
  loadFeedMeta(store.dir, store.feeds);
  store.aiUsage = loadAiUsage(store.dir);
}

const engine = new Engine(store);
store.hooks.refresh = (only) => engine.refreshAll(only);
store.hooks.startAi = (scan) => engine.startAi(scan);
store.hooks.saveConfig = () => { if (!store.synth) saveConfig(store.dir, store.cfg); };
store.hooks.openUrl = (u) => {
  if (/^https?:\/\//.test(u)) void open(u).catch(() => store.setMsg('could not open the browser'));
};
store.hooks.copy = (s) => { void clipboard.write(s).catch(() => store.setMsg('clipboard not available')); };
store.hooks.feedAdded = (f) => { if (engine.remote && store.useDaemon) void engine.remote.subscribe(f.url, f.name); };
store.hooks.feedRemoved = (url) => { if (engine.remote && store.useDaemon) void engine.remote.unsubscribe(url); };

store.stories.sort((a, b) => b.t - a.t);
store.buildNav();
store.recompute();
store.rebuildView();
if (store.feeds.length === 0 && !store.synth) store.msg = 'no feeds - add one with :add <url> [CATEGORY] [name]';

if (flag('--timing')) {
  const report = runTiming(store, engine);
  fs.writeFileSync(path.join(store.dir, 'timing.txt'), report);
  console.log(report);
  process.exit(0);
}

if (flag('--cpu-log') && !store.synth) startCpuLog(store, engine);

const mouse = !flag('--no-mouse');
runTui(store, engine, { mouse });
