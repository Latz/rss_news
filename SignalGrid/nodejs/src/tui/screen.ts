/**
 * Cell-buffer renderer: the UI is drawn into a w x h grid of cells (char, fg, bg, bold); `flush` compares the grid with
 * what is on the terminal and writes only the changed cells, with absolute cursor moves and minimal SGR changes, inside
 * one synchronized-output block. Truecolor. Runs on the alternate screen.
 */

export const DEFAULT = -1;

const colorCache = new Map<string, number>();
/** "#rrggbb" -> 0xrrggbb (cached), undefined/"" -> DEFAULT. */
export function rgb(c?: string): number {
  if (!c) return DEFAULT;
  let v = colorCache.get(c);
  if (v === undefined) {
    v = parseInt(c.slice(1), 16);
    if (colorCache.size >= 4096) colorCache.clear(); // heat() makes a new hex per age step: keep the cache bounded
    colorCache.set(c, v);
  }
  return v;
}

/** Terminal cell width of a code point: 0 (combining), 2 (wide / emoji) or 1. */
export function cpWidth(cp: number): number {
  if (cp < 0x300) return 1;
  if ((cp >= 0x300 && cp <= 0x36f) || (cp >= 0x200b && cp <= 0x200f) || (cp >= 0xfe00 && cp <= 0xfe0f) || cp === 0x200d) return 0;
  if ((cp >= 0x1100 && cp <= 0x115f) || (cp >= 0x2e80 && cp <= 0xa4cf) || (cp >= 0xac00 && cp <= 0xd7a3) ||
      (cp >= 0xf900 && cp <= 0xfaff) || (cp >= 0xfe30 && cp <= 0xfe6f) || (cp >= 0xff00 && cp <= 0xff60) ||
      (cp >= 0xffe0 && cp <= 0xffe6) || (cp >= 0x1f300 && cp <= 0x1f64f) || (cp >= 0x1f900 && cp <= 0x1faff) ||
      (cp >= 0x20000 && cp <= 0x3fffd)) return 2;
  return 1;
}

export function strWidth(s: string): number {
  let w = 0;
  for (const ch of s) w += cpWidth(ch.codePointAt(0)!);
  return w;
}

export class Screen {
  w = 0;
  h = 0;
  private ch: string[] = [];
  private fg: Int32Array = new Int32Array(0);
  private bg: Int32Array = new Int32Array(0);
  private bold: Uint8Array = new Uint8Array(0);
  private pch: string[] = [];
  private pfg: Int32Array = new Int32Array(0);
  private pbg: Int32Array = new Int32Array(0);
  private pbold: Uint8Array = new Uint8Array(0);
  private fresh = true; // nothing valid on the terminal: repaint everything

  resize(w: number, h: number): void {
    if (w === this.w && h === this.h) return;
    this.w = w;
    this.h = h;
    const n = w * h;
    this.ch = new Array(n).fill(' ');
    this.fg = new Int32Array(n).fill(DEFAULT);
    this.bg = new Int32Array(n).fill(DEFAULT);
    this.bold = new Uint8Array(n);
    this.pch = new Array(n).fill('');
    this.pfg = new Int32Array(n);
    this.pbg = new Int32Array(n);
    this.pbold = new Uint8Array(n);
    this.fresh = true;
  }

  /** The terminal was cleared / switched: forget what is on it. */
  invalidate(): void { this.fresh = true; }

  clear(): void {
    this.ch.fill(' ');
    this.fg.fill(DEFAULT);
    this.bg.fill(DEFAULT);
    this.bold.fill(0);
  }

  fill(x: number, y: number, w: number, h: number, bg?: string): void {
    const c = rgb(bg);
    for (let r = Math.max(0, y); r < Math.min(this.h, y + h); r++) {
      for (let k = Math.max(0, x); k < Math.min(this.w, x + w); k++) {
        const i = r * this.w + k;
        this.ch[i] = ' ';
        this.bg[i] = c;
        this.fg[i] = DEFAULT;
        this.bold[i] = 0;
      }
    }
  }

  /**
   * Draws `s` at (x, y), clipped to [x, maxX) (default: the screen edge); a background of undefined keeps what is
   * already in the cell. Returns the x after the last drawn cell.
   */
  text(x: number, y: number, s: string, fg?: string, bg?: string, bold = false, maxX = this.w): number {
    if (y < 0 || y >= this.h) return x;
    const limit = Math.min(maxX, this.w);
    const f = rgb(fg);
    const b = bg === undefined ? null : rgb(bg);
    for (const chr of s) {
      const cw = cpWidth(chr.codePointAt(0)!);
      if (cw === 0) continue;
      if (x + cw > limit) break;
      if (x >= 0) {
        const i = y * this.w + x;
        this.ch[i] = chr;
        this.fg[i] = f;
        if (b !== null) this.bg[i] = b;
        this.bold[i] = bold ? 1 : 0;
        if (cw === 2) { // the right half belongs to the wide char
          this.ch[i + 1] = '';
          this.fg[i + 1] = f;
          if (b !== null) this.bg[i + 1] = b;
        }
      }
      x += cw;
    }
    return x;
  }

  /** The current frame as plain text, one string per row (tests, debugging). */
  dump(): string[] {
    const rows: string[] = [];
    for (let y = 0; y < this.h; y++) rows.push(this.ch.slice(y * this.w, (y + 1) * this.w).join('').replace(/\s+$/, ''));
    return rows;
  }

  /** Cell background at (x, y) of the current frame (to keep a row stripe under text). */
  bgAt(x: number, y: number): number { return this.bg[y * this.w + x]!; }

  /** Writes the difference to the terminal through `write`. */
  flush(write: (s: string) => void): void {
    const { w, h } = this;
    let out = '';
    let curFg = -2;
    let curBg = -2;
    let curBold = -1;
    let cx = -1;
    let cy = -1;
    if (this.fresh) out += '\x1b[0m\x1b[2J';
    const sgr = (f: number, b: number, bo: number): string => {
      if (f === curFg && b === curBg && bo === curBold) return '';
      curFg = f; curBg = b; curBold = bo;
      let s = '\x1b[0';
      if (bo) s += ';1';
      if (f !== DEFAULT) s += `;38;2;${(f >> 16) & 255};${(f >> 8) & 255};${f & 255}`;
      if (b !== DEFAULT) s += `;48;2;${(b >> 16) & 255};${(b >> 8) & 255};${b & 255}`;
      return s + 'm';
    };
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x;
        const c = this.ch[i]!;
        if (c === '') { this.pch[i] = ''; continue; }
        if (!this.fresh && c === this.pch[i] && this.fg[i] === this.pfg[i] && this.bg[i] === this.pbg[i] && this.bold[i] === this.pbold[i]) continue;
        if (cx !== x || cy !== y) out += `\x1b[${y + 1};${x + 1}H`;
        out += sgr(this.fg[i]!, this.bg[i]!, this.bold[i]!) + c;
        this.pch[i] = c;
        this.pfg[i] = this.fg[i]!;
        this.pbg[i] = this.bg[i]!;
        this.pbold[i] = this.bold[i]!;
        cx = x + (cpWidth(c.codePointAt(0)!) === 2 ? 2 : 1);
        cy = y;
        if (cx >= w) { cx = -1; cy = -1; } // the cursor stays on the last column: re-position explicitly
      }
    }
    this.fresh = false;
    if (out) write('\x1b[?2026h' + out + '\x1b[0m\x1b[?2026l');
  }
}
