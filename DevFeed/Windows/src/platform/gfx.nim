## Minimal hand-written Direct2D + DirectWrite COM bindings and a tiny
## immediate-mode drawing API on top of them. Vtable indices follow the
## order of the methods in d2d1.h / dwrite.h.
import std/[unicode, monotimes, times]

type
  Guid = object
    d1: uint32
    d2, d3: uint16
    d4: array[8, uint8]

  Color* = object
    r*, g*, b*, a*: float32

  FontKind* = enum
    fkUI, fkUIBold, fkMono, fkMonoBold, fkMonoSmall

  Gfx* = object
    d2d, dw, rt, brush: pointer
    fmts: array[FontKind, pointer]
    hwnd: pointer
    wbuf: seq[uint16]
    cw*: float32          ## monospace cell width (px)
    lineH*: float32       ## monospace line height (px)
    monoFamily*: string
    clipDepth: int

const
  D2DERR_RECREATE_TARGET = 0x8899000C'i32

var
  IID_ID2D1Factory = Guid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a,
    d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  IID_IDWriteFactory = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b,
    d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])

proc D2D1CreateFactory(t: uint32, riid: ptr Guid, opts: pointer,
    ppv: ptr pointer): int32 {.stdcall, dynlib: "d2d1.dll", importc.}
proc DWriteCreateFactory(t: uint32, riid: ptr Guid,
    ppv: ptr pointer): int32 {.stdcall, dynlib: "dwrite.dll", importc.}

template vt(o: pointer): ptr UncheckedArray[pointer] =
  cast[ptr UncheckedArray[pointer]](cast[ptr pointer](o)[])

proc release(o: pointer) =
  if o != nil:
    discard cast[proc(s: pointer): uint32 {.stdcall.}](vt(o)[2])(o)

proc rgb*(v: int, a: float32 = 1.0): Color =
  Color(r: float32((v shr 16) and 255) / 255, g: float32((v shr 8) and 255) / 255,
        b: float32(v and 255) / 255, a: a)

proc mix*(a, b: Color, t: float32): Color =
  Color(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t,
        b: a.b + (b.b - a.b) * t, a: 1)

# ---------------------------------------------------------------- UTF-16 ---

proc toWide(g: var Gfx, s: string): int =
  ## UTF-8 -> reusable UTF-16 buffer. Returns length in code units.
  g.wbuf.setLen(0)
  var i = 0
  while i < s.len:
    var r: Rune
    fastRuneAt(s, i, r, true)
    let c = int(r)
    if c < 0x10000: g.wbuf.add uint16(c)
    else:
      let d = c - 0x10000
      g.wbuf.add uint16(0xD800 + (d shr 10))
      g.wbuf.add uint16(0xDC00 + (d and 0x3FF))
  g.wbuf.len

# ----------------------------------------------------------------- fonts ---

proc createFormat(g: Gfx, family: string, weight: int, size: float32): pointer =
  var w = newSeq[uint16]()
  for r in family.runes: w.add uint16(int(r))
  w.add 0
  var loc = [uint16('e'), uint16('n'), uint16('-'), uint16('u'), uint16('s'), 0]
  discard cast[proc(s: pointer, fam: pointer, coll: pointer, weight, style, stretch: uint32,
      size: float32, loc: pointer, o: ptr pointer): int32 {.stdcall.}](vt(g.dw)[15])(
    g.dw, addr w[0], nil, uint32(weight), 0, 5, size, addr loc[0], addr result)
  if result != nil:
    # no wrap, vertically centred in the layout rect
    discard cast[proc(s: pointer, v: uint32): int32 {.stdcall.}](vt(result)[5])(result, 1)
    discard cast[proc(s: pointer, v: uint32): int32 {.stdcall.}](vt(result)[4])(result, 2)

proc familyExists(g: Gfx, family: string): bool =
  var coll: pointer
  if cast[proc(s: pointer, o: ptr pointer, upd: int32): int32 {.stdcall.}](vt(g.dw)[3])(
      g.dw, addr coll, 0) < 0: return false
  var w: seq[uint16]
  for r in family.runes: w.add uint16(int(r))
  w.add 0
  var idx: uint32
  var exists: int32
  discard cast[proc(s: pointer, n: pointer, i: ptr uint32, e: ptr int32): int32 {.stdcall.}](
    vt(coll)[5])(coll, addr w[0], addr idx, addr exists)
  release(coll)
  exists != 0

proc measureWidth(g: Gfx, f: pointer, s: string): float32 =
  var w: seq[uint16]
  for r in s.runes: w.add uint16(int(r))
  var layout: pointer
  if cast[proc(s: pointer, str: pointer, n: uint32, f: pointer, mw, mh: float32,
      o: ptr pointer): int32 {.stdcall.}](vt(g.dw)[18])(
      g.dw, addr w[0], uint32(w.len), f, 10000, 1000, addr layout) < 0: return 8
  var m: array[9, float32]
  discard cast[proc(s: pointer, o: pointer): int32 {.stdcall.}](vt(layout)[60])(layout, addr m)
  release(layout)
  m[3]  # widthIncludingTrailingWhitespace

proc buildFonts*(g: var Gfx, scale: float32, monoSize: float32) =
  for f in g.fmts.mitems:
    release(f); f = nil
  let ui = "Segoe UI"
  g.fmts[fkUI] = g.createFormat(ui, 400, 12.5 * scale)
  g.fmts[fkUIBold] = g.createFormat(ui, 600, 12.5 * scale)
  g.fmts[fkMono] = g.createFormat(g.monoFamily, 400, monoSize * scale)
  g.fmts[fkMonoBold] = g.createFormat(g.monoFamily, 700, monoSize * scale)
  g.fmts[fkMonoSmall] = g.createFormat(g.monoFamily, 400, (monoSize - 1.5) * scale)
  g.cw = g.measureWidth(g.fmts[fkMono], "0000000000") / 10
  g.lineH = float32(int(monoSize * scale * 1.6))

proc textWidth*(g: Gfx, f: FontKind, s: string): float32 =
  g.measureWidth(g.fmts[f], s)

# ---------------------------------------------------------------- target ---

proc createTarget(g: var Gfx, w, h: uint32): bool =
  var props: array[7, uint32]   # type, format, alpha, dpiX, dpiY, usage, minLevel
  # D2D1_RENDER_TARGET_TYPE_SOFTWARE: skips D3D/GPU driver init (a text UI doesn't need it)
  props[0] = 1
  props[3] = cast[uint32](96.0'f32)
  props[4] = cast[uint32](96.0'f32)
  type HwndProps = object
    hwnd: pointer
    w, h: uint32
    present: uint32
  var hp = HwndProps(hwnd: g.hwnd, w: w, h: h, present: 0)
  if cast[proc(s: pointer, p1: pointer, p2: pointer, o: ptr pointer): int32 {.stdcall.}](
      vt(g.d2d)[14])(g.d2d, addr props, addr hp, addr g.rt) < 0: return false
  var white = Color(r: 1, g: 1, b: 1, a: 1)
  cast[proc(s: pointer, c: pointer, bp: pointer, o: ptr pointer): int32 {.stdcall.}](
    vt(g.rt)[8])(g.rt, addr white, nil, addr g.brush) >= 0

var gfxTimings*: string

proc initGfx*(g: var Gfx, hwnd: pointer, w, h: uint32, scale: float32): bool =
  let t0 = getMonoTime()
  template lap(n: string) = gfxTimings &= n & "=" & $inMilliseconds(getMonoTime() - t0) & " "
  g.hwnd = hwnd
  if D2D1CreateFactory(0, addr IID_ID2D1Factory, nil, addr g.d2d) < 0: return false
  lap "d2d"
  if DWriteCreateFactory(0, addr IID_IDWriteFactory, addr g.dw) < 0: return false
  lap "dw"
  for fam in ["JetBrains Mono", "Cascadia Code", "Cascadia Mono", "Fira Code", "Consolas"]:
    if g.familyExists(fam):
      g.monoFamily = fam
      break
  if g.monoFamily.len == 0: g.monoFamily = "Consolas"
  lap "families"
  g.buildFonts(scale, 13)
  lap "fonts"
  result = g.createTarget(w, h)
  lap "target"

proc resize*(g: var Gfx, w, h: uint32) =
  if g.rt == nil: return
  var sz = [w, h]
  discard cast[proc(s: pointer, p: pointer): int32 {.stdcall.}](vt(g.rt)[58])(g.rt, addr sz)

# --------------------------------------------------------------- drawing ---

proc beginDraw*(g: var Gfx, w, h: uint32): bool =
  if g.rt == nil:
    if not g.createTarget(w, h): return false
  cast[proc(s: pointer) {.stdcall.}](vt(g.rt)[48])(g.rt)
  g.clipDepth = 0
  true

proc endDraw*(g: var Gfx) =
  let hr = cast[proc(s: pointer, a, b: pointer): int32 {.stdcall.}](vt(g.rt)[49])(g.rt, nil, nil)
  if hr == D2DERR_RECREATE_TARGET:
    release(g.brush); release(g.rt)
    g.brush = nil; g.rt = nil

proc clear*(g: Gfx, c: Color) =
  var cc = c
  cast[proc(s: pointer, c: pointer) {.stdcall.}](vt(g.rt)[47])(g.rt, addr cc)

proc setColor(g: Gfx, c: Color) =
  var cc = c
  cast[proc(s: pointer, c: pointer) {.stdcall.}](vt(g.brush)[8])(g.brush, addr cc)

proc fillRect*(g: Gfx, x, y, w, h: float32, c: Color) =
  if w <= 0 or h <= 0: return
  g.setColor(c)
  var r = [x, y, x + w, y + h]
  cast[proc(s: pointer, r: pointer, b: pointer) {.stdcall.}](vt(g.rt)[17])(g.rt, addr r, g.brush)

proc strokeRect*(g: Gfx, x, y, w, h: float32, c: Color, width: float32 = 1) =
  g.setColor(c)
  var r = [x + 0.5, y + 0.5, x + w - 0.5, y + h - 0.5]
  cast[proc(s: pointer, r: pointer, b: pointer, sw: float32, st: pointer) {.stdcall.}](
    vt(g.rt)[16])(g.rt, addr r, g.brush, width, nil)

proc pushClip*(g: var Gfx, x, y, w, h: float32) =
  var r = [x, y, x + max(w, 0), y + max(h, 0)]
  cast[proc(s: pointer, r: pointer, aa: uint32) {.stdcall.}](vt(g.rt)[45])(g.rt, addr r, 1)
  inc g.clipDepth

proc popClip*(g: var Gfx) =
  if g.clipDepth > 0:
    cast[proc(s: pointer) {.stdcall.}](vt(g.rt)[46])(g.rt)
    dec g.clipDepth

proc text*(g: var Gfx, f: FontKind, s: string, x, y, h: float32, c: Color,
           maxW: float32 = 100000) =
  ## Draws `s` with its left edge at x, vertically centred inside [y, y+h].
  if s.len == 0: return
  let n = g.toWide(s)
  g.setColor(c)
  var r = [x, y, x + maxW, y + h]
  cast[proc(s: pointer, str: pointer, n: uint32, f: pointer, r: pointer, b: pointer,
      opt, mm: uint32) {.stdcall.}](vt(g.rt)[27])(
    g.rt, addr g.wbuf[0], uint32(n), g.fmts[f], addr r, g.brush, 0, 0)

proc shutdownGfx*(g: var Gfx) =
  for f in g.fmts: release(f)
  release(g.brush); release(g.rt); release(g.dw); release(g.d2d)
