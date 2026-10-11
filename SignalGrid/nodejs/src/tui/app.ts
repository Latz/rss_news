/** Terminal session: alternate screen, raw input, render loop, line editing for search / command line, pickers. */
import { type Store, type InputKey, type Mode } from '../store.js';
import { type Engine } from '../engine.js';
import { runCmd } from '../commands.js';
import { Screen } from './screen.js';
import { draw } from './view.js';
import { parseInput } from './input.js';
import { stats } from '../perf.js';

export interface TuiOptions { mouse: boolean }

export function runTui(store: Store, engine: Engine, opts: TuiOptions): void {
  const out = process.stdout;
  const inp = process.stdin;
  const sc = new Screen();
  let frame = 0;
  let lastPicker: unknown = null;
  let prevMode: Mode = store.mode;
  const lastClick = { x: -1, y: -1, t: 0 };
  let quitting = false;

  const write = (s: string) => { out.write(s); };

  function render(): void {
    if (quitting) return;
    sc.resize(Math.max(20, out.columns || 100), Math.max(6, out.rows || 30));
    if (store.picker !== lastPicker) { lastPicker = store.picker; store.pickerIdx = 0; }
    stats.frames++;
    const cursor = draw(sc, store, engine, frame);
    sc.flush(write);
    write(cursor >= 0 ? `\x1b[${sc.h};${cursor + 1}H\x1b[?25h` : '\x1b[?25l');
  }

  function quit(): void {
    if (quitting) return;
    quitting = true;
    engine.stop();
    write((opts.mouse ? '\x1b[?1006l\x1b[?1000l' : '') + '\x1b[?25h\x1b[0m\x1b[?1049l');
    try { inp.setRawMode(false); } catch { /* not a tty */ }
    process.exit(0);
  }
  store.hooks.quit = quit;

  // ---------------------------------------------------------------- line editing
  function edit(ev: { input: string; key: InputKey }): void {
    const s = store;
    const search = s.mode === 'search';
    const get = () => (search ? s.query : s.cmdBuf);
    const set = (v: string, cur: number) => {
      if (search) s.setQuery(v); else s.cmdBuf = v;
      s.inputCur = Math.max(0, Math.min(cur, Array.from(v).length));
    };
    const chars = Array.from(get());
    const k = ev.key;
    if (k.escape) {
      if (!search) s.cmdBuf = '';
      s.leaveInput(true);
    } else if (k.return) {
      if (search) s.leaveInput(false);
      else {
        const line = s.cmdBuf;
        s.cmdBuf = '';
        s.mode = 'normal';
        runCmd(s, engine, line);
      }
    } else if (k.backspace) {
      if (chars.length === 0) s.leaveInput(false);
      else if (s.inputCur > 0) {
        chars.splice(s.inputCur - 1, 1);
        set(chars.join(''), s.inputCur - 1);
      }
    } else if (k.delete) {
      if (s.inputCur < chars.length) { chars.splice(s.inputCur, 1); set(chars.join(''), s.inputCur); }
    } else if (k.leftArrow) s.inputCur = Math.max(0, s.inputCur - 1);
    else if (k.rightArrow) s.inputCur = Math.min(chars.length, s.inputCur + 1);
    else if (k.home) s.inputCur = 0;
    else if (k.end) s.inputCur = chars.length;
    else if (k.ctrl) {
      if (ev.input === 'a') s.inputCur = 0;
      else if (ev.input === 'e') s.inputCur = chars.length;
      else if (ev.input === 'u') set(chars.slice(s.inputCur).join(''), 0);
      else if (ev.input === 'k') set(chars.slice(0, s.inputCur).join(''), s.inputCur);
      else if (ev.input === 'w') {
        let i = s.inputCur;
        while (i > 0 && chars[i - 1] === ' ') i--;
        while (i > 0 && chars[i - 1] !== ' ') i--;
        chars.splice(i, s.inputCur - i);
        set(chars.join(''), i);
      }
    } else if (ev.input && !k.meta) {
      const ins = Array.from(ev.input).filter((c) => c >= ' ');
      chars.splice(s.inputCur, 0, ...ins);
      set(chars.join(''), s.inputCur + ins.length);
    }
    s.emit();
  }

  function pick(ev: { input: string; key: InputKey }): void {
    const p = store.picker!;
    const n = p.items.length;
    const k = ev.key;
    if (k.escape) store.picker = null;
    else if (k.upArrow || ev.input === 'k') store.pickerIdx = (store.pickerIdx + n - 1) % n;
    else if (k.downArrow || ev.input === 'j' || k.tab) store.pickerIdx = (store.pickerIdx + 1) % n;
    else if (k.home) store.pickerIdx = 0;
    else if (k.end) store.pickerIdx = n - 1;
    else if (k.return) {
      const value = p.items[store.pickerIdx]!.value;
      store.picker = null;
      p.onSelect(value);
    }
    store.emit();
  }

  function onKey(ev: { input: string; key: InputKey }): void {
    if (ev.key.ctrl && ev.input === 'c') { quit(); return; }
    if (store.showHelp) { store.showHelp = false; store.emit(); return; }
    if (store.picker) { pick(ev); return; }
    if (store.mode !== 'normal') { edit(ev); return; }
    store.onKey(ev.input, ev.key);
    const now: Mode = store.mode as Mode; // onKey may have switched it (TS narrowed it to 'normal' above)
    if (now !== prevMode) store.inputCur = now === 'search' ? Array.from(store.query).length : 0; // entered search / command line
  }

  // ---------------------------------------------------------------- terminal setup
  if (!inp.isTTY) throw new Error('stdin is not a TTY');
  inp.setRawMode(true);
  inp.resume();
  write('\x1b[?1049h' + (opts.mouse ? '\x1b[?1000h\x1b[?1006h' : '') + '\x1b[?25l');
  process.on('exit', () => {
    if (!quitting) write((opts.mouse ? '\x1b[?1006l\x1b[?1000l' : '') + '\x1b[?25h\x1b[0m\x1b[?1049l');
  });

  inp.on('data', (d: Buffer) => {
    const { keys, mouse } = parseInput(d.toString('utf8'), lastClick);
    for (const m of mouse) store.onMouse(m);
    for (const k of keys) {
      prevMode = store.mode;
      onKey(k);
    }
    store.emitNow(); // keys feel instant: render now and cancel the coalescing timer (no second frame)
  });
  out.on('resize', () => { sc.invalidate(); render(); });
  store.subscribe(render);

  // spinner / clock: only repaint on a timer while something animates
  setInterval(() => {
    if (engine.loadingCount() > 0 || store.aiBusy || store.busy) { frame++; render(); }
  }, 100);

  engine.start();
  render();
}
