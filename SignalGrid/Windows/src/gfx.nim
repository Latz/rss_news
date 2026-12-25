## Hand-written Direct2D + DirectWrite COM bindings (vtable calls) and a tiny
## immediate-mode drawing API.  winim ships no D2D/DWrite headers, so only the
## handful of methods SignalGrid needs are declared here.
import std/[math, tables]
import types, color
export color

type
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
    hwnd: int   # HWND, as winim declares it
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
  # nimqc:ignore(sink/cast) reason="GetProcAddress returns an untyped address; signature as in the Windows headers"
  pD2D1CreateFactory = cast[typeof(pD2D1CreateFactory)](GetProcAddress(a, "D2D1CreateFactory"))
  # nimqc:ignore(sink/cast) reason="GetProcAddress returns an untyped address; signature as in the Windows headers"
  pDWriteCreateFactory = cast[typeof(pDWriteCreateFactory)](GetProcAddress(b, "DWriteCreateFactory"))
  discard LoadLibraryA("d3d10warp.dll")     # warm the software rasteriser
  pD2D1CreateFactory != nil and pDWriteCreateFactory != nil
proc GetClientRect(h: int, clientRect: ptr array[4, int32]): int32 {.stdcall, dynlib: "user32", importc.}

var
  iidD2D = Guid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a, d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  iidDW = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b, d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])

# nimqc:ignore(sink/cast) reason="COM vtable entries are untyped; T is the method's signature"
template slot(o: ComPtr, i: int, T: typedesc): untyped = cast[T](o.vtbl[i])

proc release(o: var ComPtr) =
  if o != nil:
    discard slot(o, 2, proc(s: ComPtr): uint32 {.stdcall.})(o)
    o = nil

var
  fact, dwf, rt, brush, fmt, fmtB, fmtI, fmtBI: ComPtr
  generation = 0                 # counts render targets: a bitmap belongs to the target it was made on
  wnd: int
  cw*, rh*, tOff*: float32      ## cell width, row height, text y-offset inside a row
  fontName: string
  fontPx: float32
  useSoftware* = true          ## CPU rasteriser: no GPU driver DLLs, far smaller RAM footprint

proc fontExists(name: string): bool =
  var coll: ComPtr
  if slot(dwf, 3, proc(s: ComPtr, o: ptr ComPtr, u: int32): int32 {.stdcall.})(dwf, addr coll, 0) < 0: return false
  var w = toW(name)
  var idx = 0'u32
  var extent = 0'i32
  discard slot(coll, 5, proc(s: ComPtr, n: ptr uint16, i: ptr uint32, e: ptr int32): int32 {.stdcall.})(coll, addr w[0], addr idx, addr extent)
  release coll
  extent != 0

proc mkFormat(name: string, bold: bool, px: float32, italic = false): ComPtr =
  var w = toW(name)
  var loc = toW("en-us")
  var f: ComPtr
  if slot(dwf, 15, proc(s: ComPtr, fam: ptr uint16, c: pointer, wt, st, sr: uint32, sz: float32,
                         loc: ptr uint16, o: ptr ComPtr): int32 {.stdcall.})(
        dwf, addr w[0], nil, if bold: 700'u32 else: 400'u32, if italic: 2'u32 else: 0'u32, 5, px, addr loc[0], addr f) < 0:
    return nil
  discard slot(f, 5, proc(s: ComPtr, m: uint32): int32 {.stdcall.})(f, 1)   # no wrap
  f

proc measure(f: ComPtr, s: string): TextMetrics =
  var w = toW(s)
  var lay: ComPtr
  if slot(dwf, 18, proc(s: ComPtr, t: ptr uint16, n: uint32, f: ComPtr, maxWidth, maxHeight: float32, o: ptr ComPtr): int32 {.stdcall.})(
       dwf, addr w[0], uint32(w.len - 1), f, 10000, 1000, addr lay) < 0: return
  discard slot(lay, 60, proc(s: ComPtr, m: ptr TextMetrics): int32 {.stdcall.})(lay, addr result)
  release lay

var layouts: Table[string, ComPtr]
var maxLayouts* = 4000   ## cached layouts before all are dropped (~2 MB per 1000); above what one frame draws, else every frame rebuilds them

proc clearLayouts() =
  for k, v in layouts.mpairs: release v
  layouts.clear()

proc gfxFont*(name: string, px: float32) =
  ## (Re)create the regular/bold text formats and derive the cell metrics.
  clearLayouts()
  release fmt
  release fmtB
  release fmtI
  release fmtBI
  var use = "Consolas"
  for cand in [name, "Cascadia Mono", "JetBrains Mono", "Consolas"]:
    if cand.len > 0 and fontExists(cand):
      use = cand
      break
  fontName = use
  fontPx = px
  fmt = mkFormat(use, false, px)
  fmtB = mkFormat(use, true, px)
  fmtI = mkFormat(use, false, px, italic = true)
  fmtBI = mkFormat(use, true, px, italic = true)
  let metrics = measure(fmt, "MMMMMMMMMMMMMMMMMMMM")
  cw = if metrics.width > 1: metrics.width / 20 else: px * 0.55
  let lineHeight = if metrics.height > 1: metrics.height else: px * 1.3
  rh = ceil(lineHeight) + 3
  tOff = (rh - lineHeight) / 2

proc gfxName*(): string = fontName

proc gfxInit*(hwnd: int, name: string, px: float32): bool =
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
  inc generation
  var clientRect: array[4, int32]
  discard GetClientRect(wnd, addr clientRect)
  var props = RTProps(kind: (if useSoftware: 1'u32 else: 0'u32), dpiX: 96, dpiY: 96)
  var targetProps = HwndRTProps(hwnd: wnd, size: SizeU(w: uint32(max(1, clientRect[2])), h: uint32(max(1, clientRect[3]))))
  if slot(fact, 14, proc(s: ComPtr, p: ptr RTProps, h: ptr HwndRTProps, o: ptr ComPtr): int32 {.stdcall.})(
       fact, addr props, addr targetProps, addr rt) < 0: return false
  var color = col(0xffffff)
  slot(rt, 8, proc(s: ComPtr, color: ptr Color, p: pointer, o: ptr ComPtr): int32 {.stdcall.})(rt, addr color, nil, addr brush) >= 0

proc gfxResize*(w, h: uint32) =
  if rt == nil: return
  var s = SizeU(w: max(1'u32, w), h: max(1'u32, h))
  discard slot(rt, 58, proc(x: ComPtr, p: ptr SizeU): int32 {.stdcall.})(rt, addr s)

proc gfxBegin*() =
  slot(rt, 48, proc(s: ComPtr) {.stdcall.})(rt)

proc gfxEnd*(): bool =
  ## false => the device was lost; caller must drop the target and repaint.
  let drawResult = slot(rt, 49, proc(s: ComPtr, a, b: pointer): int32 {.stdcall.})(rt, nil, nil)
  drawResult >= 0

proc clear*(color: Color) =
  var colorCopy = color
  slot(rt, 47, proc(s: ComPtr, color: ptr Color) {.stdcall.})(rt, addr colorCopy)

proc setBrush(color: Color) =
  var colorCopy = color
  slot(brush, 8, proc(s: ComPtr, color: ptr Color) {.stdcall.})(brush, addr colorCopy)

proc fillRect*(x, y, w, h: float32, color: Color) =
  if w <= 0 or h <= 0: return
  setBrush(color)
  var rect = Rectf(left: x, top: y, right: x + w, bottom: y + h)
  slot(rt, 17, proc(s: ComPtr, rect: ptr Rectf, b: ComPtr) {.stdcall.})(rt, addr rect, brush)

proc strokeRect*(x, y, w, h: float32, color: Color) =
  setBrush(color)
  var rect = Rectf(left: x + 0.5, top: y + 0.5, right: x + w - 0.5, bottom: y + h - 0.5)
  slot(rt, 16, proc(s: ComPtr, rect: ptr Rectf, b: ComPtr, wd: float32, st: pointer) {.stdcall.})(rt, addr rect, brush, 1, nil)

proc dot*(cx, cy, r: float32, color: Color) =
  setBrush(color)
  var e = Ellipse(p: Ptf(x: cx, y: cy), rx: r, ry: r)
  slot(rt, 21, proc(s: ComPtr, e: ptr Ellipse, b: ComPtr) {.stdcall.})(rt, addr e, brush)

proc codepointAt(s: string, i: int): tuple[codepoint, byteCount: int] {.inline.} =
  let b = s[i].ord
  if b < 0x80: return (b, 1)
  elif b < 0xE0: result = (b and 0x1F, 2)
  elif b < 0xF0: result = (b and 0x0F, 3)
  else: result = (b and 0x07, 4)
  for k in 1 ..< result.byteCount:
    result.codepoint = (result.codepoint shl 6) or (if i + k < s.len: s[i + k].ord and 0x3F else: 0)

proc utf16Of(s: string, buf: var array[700, uint16]): int =
  var i = 0
  while i < s.len and result < 690:
    let (codepoint, byteCount) = s.codepointAt(i)
    i += byteCount
    if codepoint >= 0x10000:
      let v = codepoint - 0x10000
      buf[result] = uint16(0xD800 + (v shr 10))
      buf[result + 1] = uint16(0xDC00 + (v and 0x3FF))
      result += 2
    else:
      buf[result] = uint16(codepoint)
      inc result

proc layoutFor(s: string, bold: bool, italic = false): ComPtr =
  ## DrawText builds a DirectWrite layout on every call (the dominant per-frame
  ## cost); layouts are immutable, so cache them by (weight, style, string).
  let key = (if bold: "B" else: "R") & (if italic: "I" else: "") & ":" & s
  result = layouts.getOrDefault(key, nil)
  if result != nil: return
  if layouts.len >= maxLayouts: clearLayouts()
  var buf: array[700, uint16]
  let n = utf16Of(s, buf)
  if slot(dwf, 18, proc(s: ComPtr, t: ptr uint16, n: uint32, f: ComPtr, maxWidth, maxHeight: float32, o: ptr ComPtr): int32 {.stdcall.})(
       dwf, addr buf[0], uint32(n), (if italic: (if bold: fmtBI else: fmtI) elif bold: fmtB else: fmt), 4000, rh, addr result) >= 0:
    layouts[key] = result

proc text*(x, y: float32, s: string, color: Color, bold = false, italic = false) =
  ## `y` is the top of the row; the text is vertically centred inside `rh`.
  if s.len == 0: return
  let lay = layoutFor(s, bold, italic)
  if lay == nil: return
  setBrush(color)
  let o = Ptf(x: x, y: y + tOff)
  slot(rt, 28, proc(s: ComPtr, o: Ptf, l: ComPtr, b: ComPtr, opt: uint32) {.stdcall.})(rt, o, lay, brush, 0)

proc textR*(xRight, y: float32, s: string, color: Color, bold = false) =
  ## Right-aligned (monospace: width == runes * cw).
  var n = 0
  for ch in s:
    if (ch.ord and 0xC0) != 0x80: inc n
  text(xRight - n.float32 * cw, y, s, color, bold)

proc hline*(x, y, w: float32, color: Color) = fillRect(x, y, w, 1, color)
proc vline*(x, y, h: float32, color: Color) = fillRect(x, y, 1, h, color)

proc clipPush*(x, y, w, h: float32) =
  var rect = Rectf(left: x, top: y, right: x + w, bottom: y + h)
  slot(rt, 45, proc(s: ComPtr, rect: ptr Rectf, m: uint32) {.stdcall.})(rt, addr rect, 1)

proc clipPop*() =
  slot(rt, 46, proc(s: ComPtr) {.stdcall.})(rt)

# ---------------------------------------------------------------- pictures
type BitmapProps = object
  format, alphaMode: uint32      # DXGI_FORMAT 87 = B8G8R8A8_UNORM, D2D1_ALPHA_MODE 1 = premultiplied
  dpiX, dpiY: float32

proc gfxGeneration*(): int =
  ## Changes whenever the render target is made anew; bitmaps of an older generation must be released, not drawn.
  generation

proc gfxBitmap*(pixels: pointer, width, height: int): pointer =
  ## A bitmap of `width` x `height` premultiplied BGRA pixels on the current target; nil when it cannot be made.
  if rt == nil or pixels == nil or width <= 0 or height <= 0: return nil
  var props = BitmapProps(format: 87, alphaMode: 1, dpiX: 96, dpiY: 96)
  var bitmap: ComPtr
  if slot(rt, 4, proc(s: ComPtr, size: SizeU, data: pointer, pitch: uint32, p: ptr BitmapProps, o: ptr ComPtr): int32 {.stdcall.})(
       rt, SizeU(w: uint32(width), h: uint32(height)), pixels, uint32(width * 4), addr props, addr bitmap) < 0: return nil
  bitmap

proc drawBitmap*(bitmap: pointer, x, y, w, h: float32) =
  ## Scaled into the rectangle (linear filtering).
  if bitmap == nil or rt == nil: return
  var rect = Rectf(left: x, top: y, right: x + w, bottom: y + h)
  slot(rt, 26, proc(s: ComPtr, b: ComPtr, dest: ptr Rectf, opacity: float32, mode: uint32, src: pointer) {.stdcall.})(
    rt, cast[ComPtr](bitmap), addr rect, 1, 1, nil)  # nimqc:ignore(sink/cast) reason="opaque handle made by gfxBitmap"

proc releaseBitmap*(bitmap: pointer) =
  # nimqc:ignore(sink/cast) reason="opaque handle made by gfxBitmap"
  var b = cast[ComPtr](bitmap)
  release b
