/** `--timing`: headless benchmark of the hot paths (use with --synth N). Writes timing.txt to the data dir. */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { type Store } from './store.js';
import { type Engine } from './engine.js';
import { Screen } from './tui/screen.js';
import { draw } from './tui/view.js';
import { related } from './analytics.js';
import { saveCache } from './config.js';

function bench(name: string, n: number, fn: (i: number) => void): string {
  const ts: number[] = [];
  for (let i = 0; i < n; i++) {
    const t0 = performance.now();
    fn(i);
    ts.push(performance.now() - t0);
  }
  ts.sort((a, b) => a - b);
  const med = ts[Math.floor(n / 2)]!;
  const p95 = ts[Math.min(n - 1, Math.floor(n * 0.95))]!;
  return `${name.padEnd(22)} median ${med.toFixed(2).padStart(8)} ms   p95 ${p95.toFixed(2).padStart(8)} ms   (n=${n})`;
}

export function runTiming(store: Store, engine: Engine): string {
  const lines: string[] = [`stories ${store.stories.length}, feeds ${store.feeds.length}`];
  const sc = new Screen();
  sc.resize(160, 50);
  let sink = 0;
  const write = (s: string) => { sink += s.length; };

  lines.push(bench('draw+flush (j/k)', 430, (i) => {
    store.moveSel(i % 2 ? 1 : -1);
    draw(sc, store, engine, i);
    sc.flush(write);
  }));
  lines.push(bench('draw (idle, no change)', 200, (i) => { draw(sc, store, engine, 0); sc.flush(write); }));
  lines.push(bench('rebuildView', 50, () => store.rebuildView()));
  lines.push(bench('rebuildView (query)', 50, () => { store.query = 'market'; store.rebuildView(); }));
  store.query = ''; store.rebuildView();
  lines.push(bench('recompute', 20, () => store.recompute()));
  lines.push(bench('related', 50, () => { related(store.stories, store.view[store.selPos]!); }));

  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sg-timing-'));
  lines.push(bench('saveCache', 10, () => saveCache(dir, store.stories, store.feeds)));
  fs.rmSync(dir, { recursive: true, force: true });

  const m = process.memoryUsage();
  lines.push(`rss ${(m.rss / 1048576).toFixed(1)} MB, heapUsed ${(m.heapUsed / 1048576).toFixed(1)} MB (out ${sink} B)`);
  return lines.join('\n') + '\n';
}

/** Render counter, bumped by the TUI on every repaint (read by --cpu-log). */
export const stats = { frames: 0 };

/**
 * `--cpu-log`: every `everyMs` appends one line to cpu.txt in the data dir: CPU seconds used in the interval, frames drawn,
 * RSS, and whether the app was busy (fetching / AI / daemon pull), so idle intervals can be told apart.
 */
export function startCpuLog(store: Store, engine: Engine, everyMs = 10_000): string {
  const file = path.join(store.dir, 'cpu.txt');
  fs.writeFileSync(file, `# signalgrid cpu log, ${new Date().toISOString()}, interval ${everyMs / 1000}s, stories ${store.stories.length}, offline ${store.noNet}\n`
    + '# t(s)  cpu(s)  cpu%   frames  rss(MB)  state\n');
  const t0 = Date.now();
  let last = process.cpuUsage();
  let lastT = t0;
  let lastFrames = stats.frames;
  let busy = false;
  const probe = setInterval(() => { busy ||= engine.loadingCount() > 0 || store.aiBusy || store.busy !== ''; }, 500);
  const timer = setInterval(() => {
    const now = Date.now();
    const c = process.cpuUsage(last);
    const cpu = (c.user + c.system) / 1e6;
    const wall = (now - lastT) / 1000;
    const frames = stats.frames - lastFrames;
    const line = [
      ((now - t0) / 1000).toFixed(0).padStart(5), cpu.toFixed(3).padStart(7), ((cpu / wall) * 100).toFixed(1).padStart(5) + '%',
      String(frames).padStart(7), (process.memoryUsage().rss / 1048576).toFixed(1).padStart(8), busy ? 'busy' : 'idle',
    ].join('  ');
    try { fs.appendFileSync(file, line + '\n'); } catch { /* ignore */ }
    last = process.cpuUsage();
    lastT = now;
    lastFrames = stats.frames;
    busy = false;
  }, everyMs);
  timer.unref();
  probe.unref();
  return file;
}
