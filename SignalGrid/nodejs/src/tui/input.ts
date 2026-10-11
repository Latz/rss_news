/** Raw terminal input -> key events (and mouse events). Handles CSI / SS3 sequences, Ctrl letters, Esc and SGR mouse reports. */
import { type InputKey } from '../store.js';
import { type MouseEvent, parseMouse } from '../mouse.js';

export interface KeyEvent { input: string; key: InputKey }

export function makeKey(p: Partial<InputKey> = {}): InputKey {
  return {
    upArrow: false, downArrow: false, leftArrow: false, rightArrow: false, pageUp: false, pageDown: false, home: false,
    end: false, return: false, escape: false, ctrl: false, shift: false, tab: false, backspace: false, delete: false, meta: false, ...p,
  };
}

const CSI_FINAL: Record<string, Partial<InputKey>> = {
  A: { upArrow: true }, B: { downArrow: true }, C: { rightArrow: true }, D: { leftArrow: true }, H: { home: true }, F: { end: true },
  Z: { tab: true, shift: true },
};
const CSI_TILDE: Record<string, Partial<InputKey>> = {
  '1': { home: true }, '7': { home: true }, '4': { end: true }, '8': { end: true }, '3': { delete: true },
  '5': { pageUp: true }, '6': { pageDown: true },
};

export interface Parsed { keys: KeyEvent[]; mouse: MouseEvent[] }

export function parseInput(data: string, lastClick: { x: number; y: number; t: number }): Parsed {
  const { events: mouse, rest } = parseMouse(data, lastClick);
  const keys: KeyEvent[] = [];
  const s = rest;
  let i = 0;
  while (i < s.length) {
    const c = s[i]!;
    if (c === '\x1b') {
      const n = s[i + 1];
      if (n === '[' || n === 'O') {
        let j = i + 2;
        while (j < s.length && s.charCodeAt(j) >= 0x30 && s.charCodeAt(j) <= 0x3f) j++; // parameter bytes
        const params = s.slice(i + 2, j);
        const fin = s[j] ?? '';
        const mod = /;(\d+)$/.exec(params);
        const ctrl = mod !== null && ((parseInt(mod[1]!, 10) - 1) & 4) !== 0;
        const base = (fin === '~' ? CSI_TILDE[params.split(';')[0]!] : CSI_FINAL[fin]) ?? null;
        if (base) keys.push({ input: '', key: makeKey({ ...base, ctrl }) });
        i = j + 1;
        continue;
      }
      if (n === undefined) { keys.push({ input: '', key: makeKey({ escape: true }) }); i++; continue; }
      // Alt + key
      keys.push({ input: n, key: makeKey({ meta: true }) });
      i += 2;
      continue;
    }
    if (c === '\r' || c === '\n') keys.push({ input: '', key: makeKey({ return: true }) });
    else if (c === '\t') keys.push({ input: '', key: makeKey({ tab: true }) });
    else if (c === '\x7f' || c === '\b') keys.push({ input: '', key: makeKey({ backspace: true }) });
    else if (c.charCodeAt(0) < 32) keys.push({ input: String.fromCharCode(c.charCodeAt(0) + 96), key: makeKey({ ctrl: true }) });
    else {
      const cp = s.codePointAt(i)!;
      const ch = String.fromCodePoint(cp);
      keys.push({ input: ch, key: makeKey() });
      i += ch.length;
      continue;
    }
    i++;
  }
  return { keys, mouse };
}
