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

proc D2D1CreateFactory(factoryType: uint32, riid: ptr Guid, opts: pointer,
    ppv: ptr pointer): int32 {.stdcall, dynlib: "d2d1.dll", importc.}
proc DWriteCreateFactory(factoryType: uint32, riid: ptr Guid,
    ppv: ptr pointer): int32 {.stdcall, dynlib: "dwrite.dll", importc.}

template vt(comObject: pointer): ptr UncheckedArray[pointer] =
  cast[ptr UncheckedArray[pointer]](cast[ptr pointer](comObject)[])

proc release(o: pointer) =
  if o != nil:
    discard cast[proc(s: pointer): uint32 {.stdcall.}](vt(o)[2])(o)

proc rgb*(value: int, alpha: float32 = 1.0): Color =
  Color(r: float32((value shr 16) and 255) / 255, g: float32((value shr 8) and 255) / 255,
        b: float32(value and 255) / 255, a: alpha)

proc mix*(first, second: Color, progress: float32): Color =
  Color(r: first.r + (second.r - first.r) * progress, g: first.g + (second.g - first.g) * progress,
        b: first.b + (second.b - first.b) * progress, a: 1)

# ---------------------------------------------------------------- UTF-16 ---

proc toWide(gfx: var Gfx, text: string): int =
  ## UTF-8 -> reusable UTF-16 buffer. Returns length in code units.
  gfx.wbuf.setLen(0)
  var i = 0
  while i < text.len:
    var rune: Rune
    fastRuneAt(text, i, rune, true)
    let codepoint = int(rune)
    if codepoint < 0x10000: gfx.wbuf.add uint16(codepoint)
    else:
      let offset = codepoint - 0x10000
      gfx.wbuf.add uint16(0xD800 + (offset shr 10))
      gfx.wbuf.add uint16(0xDC00 + (offset and 0x3FF))
  gfx.wbuf.len

# ----------------------------------------------------------------- fonts ---

proc createFormat(gfx: Gfx, family: string, weight: int, size: float32): pointer =
  var w = newSeq[uint16]()
  for rune in family.runes: w.add uint16(int(rune))
  w.add 0
  var loc = [uint16('e'), uint16('n'), uint16('-'), uint16('u'), uint16('s'), 0]
  discard cast[proc(s: pointer, fam: pointer, coll: pointer, weight, style, stretch: uint32,
      size: float32, loc: pointer, o: ptr pointer): int32 {.stdcall.}](vt(gfx.dw)[15])(
    gfx.dw, addr w[0], nil, uint32(weight), 0, 5, size, addr loc[0], addr result)
  if result != nil:
    # no wrap, vertically centred in the layout rect
    discard cast[proc(s: pointer, flag: uint32): int32 {.stdcall.}](vt(result)[5])(result, 1)
    discard cast[proc(s: pointer, flag: uint32): int32 {.stdcall.}](vt(result)[4])(result, 2)

proc familyExists(gfx: Gfx, family: string): bool =
  var coll: pointer
  if cast[proc(s: pointer, comObject: ptr pointer, upd: int32): int32 {.stdcall.}](vt(gfx.dw)[3])(
      gfx.dw, addr coll, 0) < 0: return false
  var w: seq[uint16]
  for rune in family.runes: w.add uint16(int(rune))
  w.add 0
  var idx: uint32
  var exists: int32
  discard cast[proc(s: pointer, n: pointer, i: ptr uint32, e: ptr int32): int32 {.stdcall.}](
    vt(coll)[5])(coll, addr w[0], addr idx, addr exists)
  release(coll)
  exists != 0

proc measureWidth(gfx: Gfx, format: pointer, text: string): float32 =
  var w: seq[uint16]
  for rune in text.runes: w.add uint16(int(rune))
  var layout: pointer
  if cast[proc(s: pointer, str: pointer, n: uint32, f: pointer, mw, mh: float32,
      o: ptr pointer): int32 {.stdcall.}](vt(gfx.dw)[18])(
      gfx.dw, addr w[0], uint32(w.len), format, 10000, 1000, addr layout) < 0: return 8
  var matrix: array[9, float32]
  discard cast[proc(text: pointer, comObject: pointer): int32 {.stdcall.}](vt(layout)[60])(layout, addr matrix)
  release(layout)
  matrix[3]  # widthIncludingTrailingWhitespace

proc buildFonts*(gfx: var Gfx, scale: float32, monoSize: float32) =
  for format in gfx.fmts.mitems:
    release(format); format = nil
  const ui = "Segoe UI"
  gfx.fmts[fkUI] = gfx.createFormat(ui, 400, 12.5 * scale)
  gfx.fmts[fkUIBold] = gfx.createFormat(ui, 600, 12.5 * scale)
  gfx.fmts[fkMono] = gfx.createFormat(gfx.monoFamily, 400, monoSize * scale)
  gfx.fmts[fkMonoBold] = gfx.createFormat(gfx.monoFamily, 700, monoSize * scale)
  gfx.fmts[fkMonoSmall] = gfx.createFormat(gfx.monoFamily, 400, (monoSize - 1.5) * scale)
  gfx.cw = gfx.measureWidth(gfx.fmts[fkMono], "0000000000") / 10
  gfx.lineH = float32(int(monoSize * scale * 1.6))

proc textWidth*(gfx: Gfx, font: FontKind, text: string): float32 =
  gfx.measureWidth(gfx.fmts[font], text)

# ---------------------------------------------------------------- target ---

proc createTarget(gfx: var Gfx, w, h: uint32): bool =
  var props: array[7, uint32]   # type, format, alpha, dpiX, dpiY, usage, minLevel
  # D2D1_RENDER_TARGET_TYPE_SOFTWARE: skips D3D/GPU driver init (a text UI doesn't need it)
  props[0] = 1
  props[3] = cast[uint32](96.0'f32)
  props[4] = cast[uint32](96.0'f32)
  type HwndProps = object
    hwnd: pointer
    w, h: uint32
    present: uint32
  var targetProps = HwndProps(hwnd: gfx.hwnd, w: w, h: h, present: 0)
  if cast[proc(s: pointer, p1: pointer, p2: pointer, o: ptr pointer): int32 {.stdcall.}](
      vt(gfx.d2d)[14])(gfx.d2d, addr props, addr targetProps, addr gfx.rt) < 0: return false
  var white = Color(r: 1, g: 1, b: 1, a: 1)
  cast[proc(s: pointer, c: pointer, bp: pointer, o: ptr pointer): int32 {.stdcall.}](
    vt(gfx.rt)[8])(gfx.rt, addr white, nil, addr gfx.brush) >= 0

var gfxTimings*: string

proc initGfx*(gfx: var Gfx, hwnd: pointer, w, h: uint32, scale: float32): bool =
  let t0 = getMonoTime()
  template lap(n: string) = gfxTimings &= n & "=" & $inMilliseconds(getMonoTime() - t0) & " "
  gfx.hwnd = hwnd
  if D2D1CreateFactory(0, addr IID_ID2D1Factory, nil, addr gfx.d2d) < 0: return false
  lap "d2d"
  if DWriteCreateFactory(0, addr IID_IDWriteFactory, addr gfx.dw) < 0: return false
  lap "dw"
  for fam in ["JetBrains Mono", "Cascadia Code", "Cascadia Mono", "Fira Code", "Consolas"]:
    if gfx.familyExists(fam):
      gfx.monoFamily = fam
      break
  if gfx.monoFamily.len == 0: gfx.monoFamily = "Consolas"
  lap "families"
  gfx.buildFonts(scale, 13)
  lap "fonts"
  result = gfx.createTarget(w, h)
  lap "target"

proc resize*(gfx: var Gfx, w, h: uint32) =
  if gfx.rt == nil: return
  var size = [w, h]
  discard cast[proc(s: pointer, position: pointer): int32 {.stdcall.}](vt(gfx.rt)[58])(gfx.rt, addr size)

# --------------------------------------------------------------- drawing ---

proc beginDraw*(gfx: var Gfx, w, h: uint32): bool =
  if gfx.rt == nil:
    if not gfx.createTarget(w, h): return false
  cast[proc(s: pointer) {.stdcall.}](vt(gfx.rt)[48])(gfx.rt)
  gfx.clipDepth = 0
  true

proc endDraw*(gfx: var Gfx) =
  let drawResult = cast[proc(s: pointer, a, b: pointer): int32 {.stdcall.}](vt(gfx.rt)[49])(gfx.rt, nil, nil)
  if drawResult == D2DERR_RECREATE_TARGET:
    release(gfx.brush); release(gfx.rt)
    gfx.brush = nil; gfx.rt = nil

proc clear*(gfx: Gfx, color: Color) =
  var colorCopy = color
  cast[proc(s: pointer, color: pointer) {.stdcall.}](vt(gfx.rt)[47])(gfx.rt, addr colorCopy)

proc setColor(gfx: Gfx, color: Color) =
  var colorCopy = color
  cast[proc(s: pointer, color: pointer) {.stdcall.}](vt(gfx.brush)[8])(gfx.brush, addr colorCopy)

proc fillRect*(gfx: Gfx, x, y, w, h: float32, color: Color) =
  if w <= 0 or h <= 0: return
  gfx.setColor(color)
  var rune = [x, y, x + w, y + h]
  cast[proc(s: pointer, rune: pointer, b: pointer) {.stdcall.}](vt(gfx.rt)[17])(gfx.rt, addr rune, gfx.brush)

proc strokeRect*(gfx: Gfx, x, y, w, h: float32, color: Color, width: float32 = 1) =
  gfx.setColor(color)
  var rune = [x + 0.5, y + 0.5, x + w - 0.5, y + h - 0.5]
  cast[proc(s: pointer, rune: pointer, b: pointer, strokeWidth: float32, strokeStyle: pointer) {.stdcall.}](
    vt(gfx.rt)[16])(gfx.rt, addr rune, gfx.brush, width, nil)

proc pushClip*(gfx: var Gfx, x, y, w, h: float32) =
  var rune = [x, y, x + max(w, 0), y + max(h, 0)]
  cast[proc(s: pointer, rune: pointer, aa: uint32) {.stdcall.}](vt(gfx.rt)[45])(gfx.rt, addr rune, 1)
  inc gfx.clipDepth

proc popClip*(gfx: var Gfx) =
  if gfx.clipDepth > 0:
    cast[proc(s: pointer) {.stdcall.}](vt(gfx.rt)[46])(gfx.rt)
    dec gfx.clipDepth

proc text*(gfx: var Gfx, font: FontKind, s: string, x, y, h: float32, color: Color,
           maxW: float32 = 100000) =
  ## Draws `s` with its left edge at x, vertically centred inside [y, y+h].
  if s.len == 0: return
  let n = gfx.toWide(s)
  gfx.setColor(color)
  var rune = [x, y, x + maxW, y + h]
  cast[proc(s: pointer, str: pointer, n: uint32, f: pointer, r: pointer, b: pointer,
      opt, mm: uint32) {.stdcall.}](vt(gfx.rt)[27])(
    gfx.rt, addr gfx.wbuf[0], uint32(n), gfx.fmts[font], addr rune, gfx.brush, 0, 0)

proc shutdownGfx*(gfx: var Gfx) =
  for f in gfx.fmts: release(f)
  release(gfx.brush); release(gfx.rt); release(gfx.dw); release(gfx.d2d)
