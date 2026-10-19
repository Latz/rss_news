## Minimal hand-written Direct2D + DirectWrite bindings (raw COM vtable calls).
## winim does not ship d2d1/dwrite headers, so only the handful of methods the
## renderer needs are declared, by vtable slot.
import winim/lean
import glass

type
  Color* = object
    r*, g*, b*, a*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  PtF* = object
    x*, y*: float32
  Ellipse = object
    p: PtF
    rx, ry: float32
  Guid = object
    d1: uint32
    d2, d3: uint16
    d4: array[8, uint8]
  PixelFormat = object
    format, alphaMode: int32
  RtProps = object
    kind: int32
    pf: PixelFormat
    dpiX, dpiY: float32
    usage, minLevel: int32
  HwndRtProps = object
    hwnd: pointer
    w, h: uint32
    present: int32
  SizeU = object
    w, h: uint32

  Gfx* = object
    factory, dwrite, rt, brush: pointer
    hwnd: HWND
    dpi*: float32
    glassOn*: bool            ## the target has an alpha channel (blur-behind active)
    fmtSmall*, fmtNorm*, fmtBold*, fmtTitle*, fmtMono*: pointer

proc D2D1CreateFactory(kind: int32, riid: ptr Guid, opts: pointer, outp: ptr pointer): int32
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}
proc DWriteCreateFactory(kind: int32, riid: ptr Guid, outp: ptr pointer): int32
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}

template slot(o: pointer, i: int): pointer =
  cast[ptr UncheckedArray[pointer]](cast[ptr pointer](o)[])[i]

proc release(o: pointer) =
  if o != nil: discard cast[proc(t: pointer): uint32 {.stdcall.}](slot(o, 2))(o)

proc rgba*(r, g, b: float32, a: float32 = 1): Color = Color(r: r, g: g, b: b, a: a)
proc withAlpha*(c: Color, a: float32): Color = Color(r: c.r, g: c.g, b: c.b, a: a)
proc hex*(v: uint32, a: float32 = 1): Color =
  Color(r: float32((v shr 16) and 255) / 255, g: float32((v shr 8) and 255) / 255,
        b: float32(v and 255) / 255, a: a)

proc hsv*(h, s, v: float32, a: float32 = 1): Color =
  let hh = (h - float32(int(h))) * 6
  let i = int(hh)
  let f = hh - float32(i)
  let p = v * (1 - s)
  let q = v * (1 - s * f)
  let t = v * (1 - s * (1 - f))
  case i mod 6
  of 0: Color(r: v, g: t, b: p, a: a)
  of 1: Color(r: q, g: v, b: p, a: a)
  of 2: Color(r: p, g: v, b: t, a: a)
  of 3: Color(r: p, g: q, b: v, a: a)
  of 4: Color(r: t, g: p, b: v, a: a)
  else: Color(r: v, g: p, b: q, a: a)

proc makeFormat(g: Gfx, family: string, size: float32, weight: int32): pointer =
  let fam: LPWSTR = family
  let loc: LPWSTR = "en-us"
  var fmt: pointer
  discard cast[proc(t: pointer, f: pointer, c: pointer, w, st, sr: int32, sz: float32,
                    l: pointer, o: ptr pointer): int32 {.stdcall.}](slot(g.dwrite, 15))(
    g.dwrite, cast[pointer](fam), nil, weight, 0, 5, size, cast[pointer](loc), addr fmt)
  if fmt != nil:
    discard cast[proc(t: pointer, v: int32): int32 {.stdcall.}](slot(fmt, 5))(fmt, 1) # no wrap
  fmt

proc createDevice(g: var Gfx): bool =
  var rc: RECT
  GetClientRect(g.hwnd, addr rc)
  var rp = RtProps(dpiX: g.dpi, dpiY: g.dpi)
  if g.glassOn: rp.pf = PixelFormat(format: 0, alphaMode: 1)   # premultiplied alpha, fixed at creation
  var hp = HwndRtProps(hwnd: cast[pointer](g.hwnd), w: uint32(max(rc.right, 1)),
                       h: uint32(max(rc.bottom, 1)), present: 0)
  var rt: pointer
  let hr = cast[proc(t: pointer, a: ptr RtProps, b: ptr HwndRtProps, o: ptr pointer): int32 {.stdcall.}](
    slot(g.factory, 14))(g.factory, addr rp, addr hp, addr rt)
  if hr < 0: return false
  g.rt = rt
  var c = Color(r: 1, g: 1, b: 1, a: 1)
  var br: pointer
  discard cast[proc(t: pointer, c: ptr Color, p: pointer, o: ptr pointer): int32 {.stdcall.}](
    slot(g.rt, 8))(g.rt, addr c, nil, addr br)
  g.brush = br
  if g.glassOn:   # ClearType is unreliable on alpha targets; grayscale text (D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE)
    cast[proc(t: pointer, m: int32) {.stdcall.}](slot(g.rt, 34))(g.rt, 2)
  true

proc discardDevice*(g: var Gfx) =
  release(g.brush); g.brush = nil
  release(g.rt); g.rt = nil

proc ready*(g: Gfx): bool = g.rt != nil

proc initGfx*(g: var Gfx, hwnd: HWND): bool =
  g.hwnd = hwnd
  let dc = GetDC(0)
  g.dpi = float32(GetDeviceCaps(dc, LOGPIXELSX))
  ReleaseDC(0, dc)
  var iD2D = Guid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a,
                  d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  if D2D1CreateFactory(0, addr iD2D, nil, addr g.factory) < 0: return false
  var iDW = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b,
                 d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  if DWriteCreateFactory(0, addr iDW, addr g.dwrite) < 0: return false
  g.fmtSmall = g.makeFormat("Segoe UI", 11, 400)
  g.fmtNorm = g.makeFormat("Segoe UI", 13, 400)
  g.fmtBold = g.makeFormat("Segoe UI Semibold", 13, 600)
  g.fmtTitle = g.makeFormat("Segoe UI Semibold", 16, 600)
  g.fmtMono = g.makeFormat("Consolas", 11, 400)
  g.createDevice()

proc ensureDevice*(g: var Gfx): bool =
  if g.rt == nil: return g.createDevice()
  true

proc setGlass*(g: var Gfx, on: bool): bool =
  ## Blur-behind on/off. The alpha mode of a render target is fixed at creation, so the device is rebuilt by the
  ## next ensureDevice. True if the DWM accepted blur-behind.
  g.glassOn = enableBlurBehind(g.hwnd, on) and on
  g.discardDevice()
  g.glassOn

proc resize*(g: var Gfx, w, h: int) =
  if g.rt == nil: return
  var s = SizeU(w: uint32(max(w, 1)), h: uint32(max(h, 1)))
  discard cast[proc(t: pointer, s: ptr SizeU): int32 {.stdcall.}](slot(g.rt, 58))(g.rt, addr s)

## Logical (DIP) size of the render target; with explicit dpi == pixel * 96 / dpi.
proc size*(g: Gfx): tuple[w, h: float32] =
  var rc: RECT
  GetClientRect(g.hwnd, addr rc)
  let k = 96'f32 / g.dpi
  (float32(rc.right) * k, float32(rc.bottom) * k)

proc beginDraw*(g: Gfx) =
  cast[proc(t: pointer) {.stdcall.}](slot(g.rt, 48))(g.rt)

proc endDraw*(g: Gfx): int32 =
  cast[proc(t: pointer, a, b: pointer): int32 {.stdcall.}](slot(g.rt, 49))(g.rt, nil, nil)

proc clear*(g: Gfx, c: Color) =
  var cc = c
  cast[proc(t: pointer, c: ptr Color) {.stdcall.}](slot(g.rt, 47))(g.rt, addr cc)

proc setColor(g: Gfx, c: Color) =
  var cc = c
  cast[proc(t: pointer, c: ptr Color) {.stdcall.}](slot(g.brush, 8))(g.brush, addr cc)

proc fillRect*(g: Gfx, x, y, w, h: float32, c: Color) =
  g.setColor c
  var r = RectF(left: x, top: y, right: x + w, bottom: y + h)
  cast[proc(t: pointer, r: ptr RectF, b: pointer) {.stdcall.}](slot(g.rt, 17))(g.rt, addr r, g.brush)

proc strokeRect*(g: Gfx, x, y, w, h: float32, c: Color, sw: float32 = 1) =
  g.setColor c
  var r = RectF(left: x, top: y, right: x + w, bottom: y + h)
  cast[proc(t: pointer, r: ptr RectF, b: pointer, w: float32, s: pointer) {.stdcall.}](
    slot(g.rt, 16))(g.rt, addr r, g.brush, sw, nil)

proc line*(g: Gfx, x0, y0, x1, y1: float32, c: Color, sw: float32 = 1) =
  g.setColor c
  cast[proc(t: pointer, a, b: PtF, br: pointer, w: float32, s: pointer) {.stdcall.}](
    slot(g.rt, 15))(g.rt, PtF(x: x0, y: y0), PtF(x: x1, y: y1), g.brush, sw, nil)

proc fillCircle*(g: Gfx, x, y, r: float32, c: Color) =
  g.setColor c
  var e = Ellipse(p: PtF(x: x, y: y), rx: r, ry: r)
  cast[proc(t: pointer, e: ptr Ellipse, b: pointer) {.stdcall.}](slot(g.rt, 21))(g.rt, addr e, g.brush)

proc strokeCircle*(g: Gfx, x, y, r: float32, c: Color, sw: float32 = 1) =
  g.setColor c
  var e = Ellipse(p: PtF(x: x, y: y), rx: r, ry: r)
  cast[proc(t: pointer, e: ptr Ellipse, b: pointer, w: float32, s: pointer) {.stdcall.}](
    slot(g.rt, 20))(g.rt, addr e, g.brush, sw, nil)

proc curve*(g: Gfx, x0, y0, x1, y1: float32, c: Color, sw: float32 = 1) =
  ## S-shaped cubic Bezier (horizontal tangents at both ends) drawn as short segments.
  let dx = (x1 - x0) * 0.5'f32
  const segs = 16
  var px = x0
  var py = y0
  for i in 1 .. segs:
    let t = float32(i) / segs
    let u = 1 - t
    let b0 = u * u * u
    let b1 = 3 * u * u * t
    let b2 = 3 * u * t * t
    let b3 = t * t * t
    let x = b0 * x0 + b1 * (x0 + dx) + b2 * (x1 - dx) + b3 * x1
    let y = b0 * y0 + b1 * y0 + b2 * y1 + b3 * y1
    g.line(px, py, x, y, c, sw)
    px = x
    py = y

proc glow*(g: Gfx, x, y, r: float32, c: Color) =
  ## Soft halo: concentric discs, alpha fading outwards.
  const steps = 6
  for i in countdown(steps, 1):
    let k = float32(i) / steps
    g.fillCircle(x, y, r * k, c.withAlpha(c.a * (1 - k) * 0.55'f32 + 0.04'f32))

proc sparkle*(g: Gfx, x, y, r: float32, c: Color) =
  ## Four-pointed star: two crossed strokes (long) and two diagonals (short) around a core.
  g.line(x - r, y, x + r, y, c, 2)
  g.line(x, y - r, x, y + r, c, 2)
  let d = r * 0.62'f32
  g.line(x - d, y - d, x + d, y + d, c, 1.4)
  g.line(x - d, y + d, x + d, y - d, c, 1.4)
  g.fillCircle(x, y, r * 0.42'f32, c)

proc fillPoly*(g: Gfx, pts: openArray[PtF], c: Color) =
  ## Filled closed polygon (a path geometry with straight segments).
  if pts.len < 3: return
  var geo, sink: pointer
  if cast[proc(t: pointer, o: ptr pointer): int32 {.stdcall.}](slot(g.factory, 10))(g.factory, addr geo) < 0: return
  if cast[proc(t: pointer, o: ptr pointer): int32 {.stdcall.}](slot(geo, 17))(geo, addr sink) < 0:
    release(geo)
    return
  cast[proc(t: pointer, p: PtF, kind: int32) {.stdcall.}](slot(sink, 5))(sink, pts[0], 0)   # BeginFigure, filled
  for i in 1 ..< pts.len:
    cast[proc(t: pointer, p: PtF) {.stdcall.}](slot(sink, 10))(sink, pts[i])                 # AddLine
  cast[proc(t: pointer, kind: int32) {.stdcall.}](slot(sink, 8))(sink, 1)                    # EndFigure, closed
  discard cast[proc(t: pointer): int32 {.stdcall.}](slot(sink, 9))(sink)                     # Close
  g.setColor c
  cast[proc(t: pointer, geo: pointer, b: pointer, ob: pointer) {.stdcall.}](slot(g.rt, 23))(g.rt, geo, g.brush, nil)
  release(sink)
  release(geo)

proc pushClip*(g: Gfx, x, y, w, h: float32) =
  var r = RectF(left: x, top: y, right: x + w, bottom: y + h)
  cast[proc(t: pointer, r: ptr RectF, aa: int32) {.stdcall.}](slot(g.rt, 45))(g.rt, addr r, 1)

proc popClip*(g: Gfx) =
  cast[proc(t: pointer) {.stdcall.}](slot(g.rt, 46))(g.rt)

proc text*(g: Gfx, s: string, fmt: pointer, x, y, w, h: float32, c: Color) =
  if s.len == 0 or fmt == nil: return
  var buf: array[300, uint16]
  let n = MultiByteToWideChar(CP_UTF8, 0, cstring(s), int32(min(s.len, 290)),
                              cast[LPWSTR](addr buf[0]), 299)
  if n <= 0: return
  g.setColor c
  var r = RectF(left: x, top: y, right: x + w, bottom: y + h)
  # options = D2D1_DRAW_TEXT_OPTIONS_CLIP (2), measuring = NATURAL (0)
  cast[proc(t: pointer, s: pointer, n: uint32, f: pointer, r: ptr RectF, b: pointer,
            o, m: int32) {.stdcall.}](slot(g.rt, 27))(
    g.rt, addr buf[0], uint32(n), fmt, addr r, g.brush, 2, 0)

proc dispose*(g: var Gfx) =
  g.discardDevice()
  for f in [g.fmtSmall, g.fmtNorm, g.fmtBold, g.fmtTitle, g.fmtMono]: release(f)
  release(g.dwrite)
  release(g.factory)
