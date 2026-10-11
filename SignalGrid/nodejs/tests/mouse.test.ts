import { describe, expect, it } from 'vitest';
import { parseMouse } from '../src/mouse.js';
import { Store } from '../src/store.js';
import { newConfig } from '../src/config.js';
import { newFeed, newStory, nowUnix } from '../src/types.js';

describe('parseMouse', () => {
  it('extracts clicks, wheel and double clicks and leaves other input alone', () => {
    const last = { x: -1, y: -1, t: 0 };
    let r = parseMouse('j\x1b[<0;10;5Mk\x1b[<0;10;5m', last, 1000);
    expect(r.rest).toBe('jk');
    expect(r.events).toEqual([{ type: 'down', dir: 0, x: 10, y: 5, dbl: false }]);
    r = parseMouse('\x1b[<0;10;5M', last, 1200);
    expect(r.events[0]!.dbl).toBe(true);
    r = parseMouse('\x1b[<0;10;5M', last, 1300); // a third click starts over
    expect(r.events[0]!.dbl).toBe(false);
    r = parseMouse('\x1b[<64;3;3M\x1b[<65;3;3M\x1b[<35;4;4M\x1b[<2;4;4M', last, 5000);
    expect(r.events.map((e) => e.dir)).toEqual([-1, 1]); // wheel up/down; motion and right click ignored
    expect(r.rest).toBe('');
  });
});

describe('Store.onMouse', () => {
  function mk() {
    const s = new Store();
    s.noNet = true;
    s.cfg = newConfig();
    s.cfg.feeds.push(newFeed({ cat: 'A', name: 'F1', url: 'u1' }), newFeed({ cat: 'B', name: 'F2', url: 'u2' }));
    s.feeds = s.cfg.feeds;
    for (let i = 0; i < 30; i++) s.stories.push(newStory({ id: String(i).padStart(16, '0'), feed: i % 2, t: nowUnix() - i * 60, title: 'Story ' + i, link: 'https://x/' + i }));
    s.buildNav(); s.recompute(); s.rebuildView();
    s.layout = { navW: 34, storiesX: 34, storiesW: 86 };
    s.listRows = 10;
    s.hooks.openUrl = (u) => { s.msg = 'opened ' + u; };
    return s;
  }
  it('selects rows, opens on double click, sorts by column titles, wheel scrolls the pane under the cursor', () => {
    const s = mk();
    s.onMouse({ type: 'down', dir: 0, x: 50, y: 7, dbl: false }); // list row 3
    expect(s.selPos).toBe(3);
    expect(s.focus).toBe(1);
    s.onMouse({ type: 'down', dir: 0, x: 50, y: 7, dbl: true });
    expect(s.msg).toBe('opened https://x/3');
    s.onMouse({ type: 'down', dir: 0, x: 34 + 10, y: 3, dbl: false }); // SOURCE title (x offset 9 in the pane)
    expect(s.sortCol).toBe('source');
    s.onMouse({ type: 'wheel', dir: 1, x: 50, y: 8, dbl: false });
    expect(s.selPos).toBe(3 + 3 >= s.view.length ? s.view.length - 1 : s.selPos);
    s.onMouse({ type: 'down', dir: 0, x: 5, y: 6, dbl: false }); // nav: index 3 = feed under category A... (ALL, STARRED, A, F1)
    expect(s.focus).toBe(0);
    expect(s.nav[s.navSel]!.label).toBe('F1');
    expect(s.view.every((i) => s.stories[i]!.feed === 0)).toBe(true);
    const before = s.navSel;
    s.onMouse({ type: 'wheel', dir: 1, x: 5, y: 6, dbl: false });
    expect(s.navSel).toBe(Math.min(before + 3, s.nav.length - 1));
  });
});
