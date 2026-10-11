import { describe, expect, it } from 'vitest';
import { Screen, cpWidth, strWidth } from '../src/tui/screen.js';
import { parseInput } from '../src/tui/input.js';
import { draw } from '../src/tui/view.js';
import { Store } from '../src/store.js';
import { Engine } from '../src/engine.js';
import { newConfig } from '../src/config.js';
import { newFeed, newStory, nowUnix, storyId } from '../src/types.js';

const strip = (s: string) => s.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '');

describe('Screen', () => {
  it('measures wide characters', () => {
    expect(cpWidth('a'.codePointAt(0)!)).toBe(1);
    expect(cpWidth('漢'.codePointAt(0)!)).toBe(2);
    expect(cpWidth(0x301)).toBe(0);
    expect(strWidth('a漢b')).toBe(4);
  });

  it('clips text, and flush writes only changed cells', () => {
    const sc = new Screen();
    sc.resize(10, 3);
    sc.text(0, 0, 'hello world', '#ff0000');
    expect(sc.dump()[0]).toBe('hello worl');
    let out = '';
    sc.flush((s) => { out += s; });
    expect(out).toContain('\x1b[2J'); // first paint
    expect(strip(out)).toContain('hello worl');
    out = '';
    sc.flush((s) => { out += s; });
    expect(out).toBe(''); // nothing changed
    sc.clear();
    sc.text(0, 0, 'hellO world', '#ff0000');
    sc.flush((s) => { out += s; });
    expect(strip(out)).toBe('O'); // only the changed cell, positioned absolutely
    expect(out).toContain('\x1b[1;5H');
    expect(out).toContain('38;2;255;0;0');
  });

  it('keeps a wide char in two cells and repaints everything after invalidate', () => {
    const sc = new Screen();
    sc.resize(6, 1);
    sc.text(0, 0, '漢a', '#ffffff');
    expect(sc.dump()[0]).toBe('漢a');
    let out = '';
    sc.flush((s) => { out += s; });
    out = '';
    sc.invalidate();
    sc.flush((s) => { out += s; });
    expect(strip(out)).toContain('漢a');
  });
});

describe('parseInput', () => {
  const click = { x: -1, y: -1, t: 0 };
  it('decodes keys, sequences and mouse reports', () => {
    const p = parseInput('j\x1b[A\x1b[B\x1b[5~\x1b[3~\x1b[1;5C\x1bOH\r\t\x7f\x04ä\x1b[<0;4;5M', click);
    const names = p.keys.map((k) => k.input || Object.entries(k.key).filter(([, v]) => v === true).map(([n]) => n).join('+'));
    expect(names).toEqual(['j', 'upArrow', 'downArrow', 'pageUp', 'delete', 'rightArrow+ctrl', 'home', 'return', 'tab', 'backspace', 'd', 'ä']);
    expect(p.keys[10]!.key.ctrl).toBe(true);
    expect(p.mouse).toHaveLength(1);
    expect(parseInput('\x1b', click).keys[0]!.key.escape).toBe(true);
  });
});

function setup() {
  const store = new Store();
  store.noNet = true;
  store.cfg = newConfig();
  store.cfg.feeds.push(newFeed({ cat: 'WORLD', name: 'Alpha', url: 'https://a.test', status: 'ok' }), newFeed({ cat: 'TECH', name: 'Beta', url: 'https://b.test', status: 'ok' }));
  store.feeds = store.cfg.feeds;
  const now = nowUnix();
  ['Storm hits coast hard', 'Storm coast damage report', 'Quantum chip launched today', 'Election results announced'].forEach((title, i) => {
    store.stories.push(newStory({ id: storyId('x', '', String(i), title), feed: i % 2, t: now - i * 600, title, link: `https://l.test/${i}`, summary: `Summary of ${title}` }));
  });
  store.buildNav(); store.recompute(); store.rebuildView();
  return { store, engine: new Engine(store) };
}

describe('draw', () => {
  it('lays out header, panes and status line, and follows state', () => {
    const { store, engine } = setup();
    const sc = new Screen();
    sc.resize(130, 20);
    draw(sc, store, engine, 0);
    let rows = sc.dump();
    expect(rows[0]).toContain('SIGNALGRID');
    expect(rows[0]).toContain('STORIES 4');
    expect(rows[1]).toContain('SOURCES');
    expect(rows[1]).toContain('STORIES  ALL  1/4');
    expect(rows[1]).toContain('INTEL');
    expect(rows.join('\n')).toContain('Storm hits coast hard');
    expect(rows[19]).toContain('NORMAL');
    expect(store.layout.navW).toBe(34);
    expect(store.listRows).toBe(16);

    store.moveSel(1); store.mode = 'search'; store.setQuery('quantum'); store.inputCur = 7;
    const cursor = draw(sc, store, engine, 0);
    rows = sc.dump();
    expect(rows[19]).toContain('SEARCH');
    expect(rows[19]).toContain('/quantum');
    expect(cursor).toBe(' SEARCH '.length + 1 + 1 + 7);
    expect(rows.join('\n')).toContain('Quantum chip launched today');
    expect(rows.join('\n')).not.toContain('Election results');

    store.mode = 'normal'; store.query = ''; store.rebuildView();
    store.picker = { title: 'Sort by', items: [{ label: 'Age', value: 'age' }, { label: 'Source', value: 'source' }], onSelect: () => {} };
    draw(sc, store, engine, 0);
    expect(sc.dump().join('\n')).toContain('Sort by');
    expect(sc.dump().join('\n')).toContain('❯ Age');
    store.picker = null; store.showHelp = true;
    draw(sc, store, engine, 0);
    expect(sc.dump().join('\n')).toContain('SIGNALGRID — keys');
  });

  it('adapts to a narrow terminal without throwing', () => {
    const { store, engine } = setup();
    const sc = new Screen();
    for (const w of [20, 45, 70, 95]) { sc.resize(w, 8); draw(sc, store, engine, 3); }
    expect(sc.dump()[0]).toContain('SIGNALGRID');
  });
});
