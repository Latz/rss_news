## Hand-written Direct2D + DirectWrite COM bindings (vtable calls) and a tiny
## immediate-mode drawing API.  winim ships no D2D/DWrite headers, so only the
## handful of methods SignalGrid needs are declared here.
import std/[math, tables]
import types

type
  Color* = object
    r*, g*, b*, a*: float32
  Rectf = object
    left, top, right, bottom: float32
  Ptf = object
    x, y: float32
  Ellipse = object
    p: Ptf
    rx, ry: float32
  SizeU = object
    w, h: uint32
  Com = object
    vtbl: ptr UncheckedArray[pointer]
  ComPtr = ptr Com
  Guid = object
    d1: uint32
    d2, d3: uint16
    d4: array[8, uint8]
  RTProps = object
    kind, format, alphaMode: uint32
    dpiX, dpiY: float32
    usage, minLevel: uint32
  HwndRTProps = object
    hwnd: pointer
    size: SizeU
    present: uint32
  TextMetrics = object
    left, top, width, widthIncl, height, layoutW, layoutH: float32
    bidi, lineCount: uint32

proc LoadLibraryA(n: cstring): pointer {.stdcall, dynlib: "kernel32", importc.}
proc GetProcAddress(h: pointer, n: cstring): pointer {.stdcall, dynlib: "kernel32", importc.}

var
  pD2D1CreateFactory: proc(t: uint32, riid: ptr Guid, opts: pointer, outp: ptr ComPtr): int32 {.stdcall.}
  pDWriteCreateFactory: proc(t: uint32, riid: ptr Guid, outp: ptr ComPtr): int32 {.stdcall.}

proc d2dPreload*(): bool =
  ## Load d2d1/dwrite lazily so the loader work can overlap window creation.
  let a = LoadLibraryA("d2d1.dll")
  let b = LoadLibraryA("dwrite.dll")
  if a == nil or b == nil: return false
  pD2D1CreateFactory = cast[typeof(pD2D1CreateFactory)](GetProcAddress(a, "D2D1CreateFactory"))
  pDWriteCreateFactory = cast[typeof(pDWriteCreateFactory)](GetProcAddress(b, "DWriteCreateFactory"))
  discard LoadLibraryA("d3d10warp.dll")     # warm the software rasteriser
  pD2D1CreateFactory != nil and pDWriteCreateFactory != nil
proc GetClientRect(h: pointer, r: ptr array[4, int32]): int32 {.stdcall, dynlib: "user32", importc.}

var
  iidD2D = Guid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a, d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  iidDW = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b, d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])

proc col*(hex: uint32, a: float32 = 1.0): Color =
  Color(r: float32((hex shr 16) and 255) / 255, g: float32((hex shr 8) and 255) / 255,
        b: float32(hex and 255) / 255, a: a)

proc lerp*(a, b: Color, t: float32): Color =
  let k = clamp(t, 0'f32, 1'f32)
  Color(r: a.r + (b.r - a.r) * k, g: a.g + (b.g - a.g) * k, b: a.b + (b.b - a.b) * k, a: a.a + (b.a - a.a) * k)

proc withA*(c: Color, a: float32): Color = Color(r: c.r, g: c.g, b: c.b, a: a)

template slot(o: ComPtr, i: int, T: typedesc): untyped = cast[T](o.vtbl[i])

proc release(o: var ComPtr) =
  if o != nil:
    discard slot(o, 2, proc(s: ComPtr): uint32 {.stdcall.})(o)
    o = nil

var
  fact, dwf, rt, brush, fmt, fmtB: ComPtr
  wnd: pointer
  cw*, rh*, tOff*: float32      ## cell width, row height, text y-offset inside a row
  fontName: string
  fontPx: float32
  useSoftware* = true          ## CPU rasteriser: no GPU driver DLLs, far smaller RAM footprint

proc fontExists(name: string): bool =
  var coll: ComPtr
  if slot(dwf, 3, proc(s: ComPtr, o: ptr ComPtr, u: int32): int32 {.stdcall.})(dwf, addr coll, 0) < 0: return false
  var w = toW(name)
  var idx = 0'u32
  var ex = 0'i32
  discard slot(coll, 5, proc(s: ComPtr, n: ptr uint16, i: ptr uint32, e: ptr int32): int32 {.stdcall.})(coll, addr w[0], addr idx, addr ex)
  release coll
  ex != 0

proc mkFormat(name: string, bold: bool, px: float32): ComPtr =
  var w = toW(name)
  var loc = toW("en-us")
  var f: ComPtr
  if slot(dwf, 15, proc(s: ComPtr, fam: ptr uint16, c: pointer, wt, st, sr: uint32, sz: float32,
                         loc: ptr uint16, o: ptr ComPtr): int32 {.stdcall.})(
        dwf, addr w[0], nil, if bold: 700'u32 else: 400'u32, 0, 5, px, addr loc[0], addr f) < 0:
    return nil
  discard slot(f, 5, proc(s: ComPtr, m: uint32): int32 {.stdcall.})(f, 1)   # no wrap
  f

proc measure(f: ComPtr, s: string): TextMetrics =
  var w = toW(s)
  var lay: ComPtr
  if slot(dwf, 18, proc(s: ComPtr, t: ptr uint16, n: uint32, f: ComPtr, mw, mh: float32, o: ptr ComPtr): int32 {.stdcall.})(
       dwf, addr w[0], uint32(w.len - 1), f, 10000, 1000, addr lay) < 0: return
  discard slot(lay, 60, proc(s: ComPtr, m: ptr TextMetrics): int32 {.stdcall.})(lay, addr result)
  release lay

var layouts: Table[string, ComPtr]

proc clearLayouts() =
  for k, v in layouts.mpairs: release v
  layouts.clear()

proc gfxFont*(name: string, px: float32) =
  ## (Re)create the regular/bold text formats and derive the cell metrics.
  clearLayouts()
  release fmt
  release fmtB
  var use = "Consolas"
  for cand in [name, "Cascadia Mono", "JetBrains Mono", "Consolas"]:
    if cand.len > 0 and fontExists(cand):
      use = cand
      break
  fontName = use
  fontPx = px
  fmt = mkFormat(use, false, px)
  fmtB = mkFormat(use, true, px)
  let m = measure(fmt, "MMMMMMMMMMMMMMMMMMMM")
  cw = if m.width > 1: m.width / 20 else: px * 0.55
  let lh = if m.height > 1: m.height else: px * 1.3
  rh = ceil(lh) + 3
  tOff = (rh - lh) / 2

proc gfxName*(): string = fontName

proc gfxInit*(hwnd: pointer, name: string, px: float32): bool =
  wnd = hwnd
  if pD2D1CreateFactory(0, addr iidD2D, nil, addr fact) < 0: return false
  if pDWriteCreateFactory(0, addr iidDW, addr dwf) < 0: return false
  gfxFont(name, px)
  fmt != nil

proc gfxHasTarget*(): bool = rt != nil

proc gfxDropTarget*() =
  release brush
  release rt

proc gfxEnsureTarget*(): bool =
  if rt != nil: return true
  var r: array[4, int32]
  discard GetClientRect(wnd, addr r)
  var props = RTProps(kind: (if useSoftware: 1'u32 else: 0'u32), dpiX: 96, dpiY: 96)
  var hp = HwndRTProps(hwnd: wnd, size: SizeU(w: uint32(max(1, r[2])), h: uint32(max(1, r[3]))))
  if slot(fact, 14, proc(s: ComPtr, p: ptr RTProps, h: ptr HwndRTProps, o: ptr ComPtr): int32 {.stdcall.})(
       fact, addr props, addr hp, addr rt) < 0: return false
  var c = col(0xffffff)
  slot(rt, 8, proc(s: ComPtr, c: ptr Color, p: pointer, o: ptr ComPtr): int32 {.stdcall.})(rt, addr c, nil, addr brush) >= 0

proc gfxResize*(w, h: uint32) =
  if rt == nil: return
  var s = SizeU(w: max(1'u32, w), h: max(1'u32, h))
  discard slot(rt, 58, proc(x: ComPtr, p: ptr SizeU): int32 {.stdcall.})(rt, addr s)

proc gfxBegin*() =
  slot(rt, 48, proc(s: ComPtr) {.stdcall.})(rt)

proc gfxEnd*(): bool =
  ## false => the device was lost; caller must drop the target and repaint.
  let hr = slot(rt, 49, proc(s: ComPtr, a, b: pointer): int32 {.stdcall.})(rt, nil, nil)
  hr >= 0

proc clear*(c: Color) =
  var cc = c
  slot(rt, 47, proc(s: ComPtr, c: ptr Color) {.stdcall.})(rt, addr cc)

proc setBrush(c: Color) =
  var cc = c
  slot(brush, 8, proc(s: ComPtr, c: ptr Color) {.stdcall.})(brush, addr cc)

proc fillRect*(x, y, w, h: float32, c: Color) =
  if w <= 0 or h <= 0: return
  setBrush(c)
  var r = Rectf(left: x, top: y, right: x + w, bottom: y + h)
  slot(rt, 17, proc(s: ComPtr, r: ptr Rectf, b: ComPtr) {.stdcall.})(rt, addr r, brush)

proc strokeRect*(x, y, w, h: float32, c: Color) =
  setBrush(c)
  var r = Rectf(left: x + 0.5, top: y + 0.5, right: x + w - 0.5, bottom: y + h - 0.5)
  slot(rt, 16, proc(s: ComPtr, r: ptr Rectf, b: ComPtr, wd: float32, st: pointer) {.stdcall.})(rt, addr r, brush, 1, nil)

proc dot*(cx, cy, r: float32, c: Color) =
  setBrush(c)
  var e = Ellipse(p: Ptf(x: cx, y: cy), rx: r, ry: r)
  slot(rt, 21, proc(s: ComPtr, e: ptr Ellipse, b: ComPtr) {.stdcall.})(rt, addr e, brush)

proc utf16Of(s: string, buf: var array[700, uint16]): int =
  var i = 0
  while i < s.len and result < 690:
    let b = s[i].ord
    var cp: int
    var l: int
    if b < 0x80: cp = b; l = 1
    elif b < 0xE0: cp = b and 0x1F; l = 2
    elif b < 0xF0: cp = b and 0x0F; l = 3
    else: cp = b and 0x07; l = 4
    for k in 1 ..< l:
      cp = (cp shl 6) or (if i + k < s.len: s[i + k].ord and 0x3F else: 0)
    i += l
    if cp >= 0x10000:
      let v = cp - 0x10000
      buf[result] = uint16(0xD800 + (v shr 10))
      buf[result + 1] = uint16(0xDC00 + (v and 0x3FF))
      result += 2
    else:
      buf[result] = uint16(cp)
      inc result

proc layoutFor(s: string, bold: bool): ComPtr =
  ## DrawText builds a DirectWrite layout on every call (the dominant per-frame
  ## cost); layouts are immutable, so cache them by (weight, string).
  let key = (if bold: "B" else: "R") & s
  result = layouts.getOrDefault(key, nil)
  if result != nil: return
  if layouts.len >= 800: clearLayouts()
  var buf: array[700, uint16]
  let n = utf16Of(s, buf)
  if slot(dwf, 18, proc(s: ComPtr, t: ptr uint16, n: uint32, f: ComPtr, mw, mh: float32, o: ptr ComPtr): int32 {.stdcall.})(
       dwf, addr buf[0], uint32(n), if bold: fmtB else: fmt, 4000, rh, addr result) >= 0:
    layouts[key] = result

proc text*(x, y: float32, s: string, c: Color, bold = false) =
  ## `y` is the top of the row; the text is vertically centred inside `rh`.
  if s.len == 0: return
  let lay = layoutFor(s, bold)
  if lay == nil: return
  setBrush(c)
  let o = Ptf(x: x, y: y + tOff)
  slot(rt, 28, proc(s: ComPtr, o: Ptf, l: ComPtr, b: ComPtr, opt: uint32) {.stdcall.})(rt, o, lay, brush, 0)

proc textR*(xRight, y: float32, s: string, c: Color, bold = false) =
  ## Right-aligned (monospace: width == runes * cw).
  var n = 0
  for ch in s:
    if (ch.ord and 0xC0) != 0x80: inc n
  text(xRight - n.float32 * cw, y, s, c, bold)

proc hline*(x, y, w: float32, c: Color) = fillRect(x, y, w, 1, c)
proc vline*(x, y, h: float32, c: Color) = fillRect(x, y, 1, h, c)

proc clipPush*(x, y, w, h: float32) =
  var r = Rectf(left: x, top: y, right: x + w, bottom: y + h)
  slot(rt, 45, proc(s: ComPtr, r: ptr Rectf, m: uint32) {.stdcall.})(rt, addr r, 1)

proc clipPop*() =
  slot(rt, 46, proc(s: ComPtr) {.stdcall.})(rt)
