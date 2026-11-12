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

template slot(comObject: pointer, i: int): pointer =
  cast[ptr UncheckedArray[pointer]](cast[ptr pointer](comObject)[])[i]

proc release(comObject: pointer) =
  if comObject != nil: discard cast[proc(t: pointer): uint32 {.stdcall.}](slot(comObject, 2))(comObject)

proc rgba*(red, green, blue: float32, alpha: float32 = 1): Color = Color(r: red, g: green, b: blue, a: alpha)
proc withAlpha*(color: Color, alpha: float32): Color = Color(r: color.r, g: color.g, b: color.b, a: alpha)
proc hex*(value: uint32, alpha: float32 = 1): Color =
  Color(r: float32((value shr 16) and 255) / 255, g: float32((value shr 8) and 255) / 255,
        b: float32(value and 255) / 255, a: alpha)

proc hsv*(h, saturation, value: float32, alpha: float32 = 1): Color =
  let sector = (h - float32(int(h))) * 6
  let i = int(sector)
  let fraction = sector - float32(i)
  let brightness = value * (1 - saturation)
  let second = value * (1 - saturation * fraction)
  let third = value * (1 - saturation * (1 - fraction))
  case i mod 6
  of 0: Color(r: value, g: third, b: brightness, a: alpha)
  of 1: Color(r: second, g: value, b: brightness, a: alpha)
  of 2: Color(r: brightness, g: value, b: third, a: alpha)
  of 3: Color(r: brightness, g: second, b: value, a: alpha)
  of 4: Color(r: third, g: brightness, b: value, a: alpha)
  else: Color(r: value, g: brightness, b: second, a: alpha)

proc makeFormat(gfx: Gfx, family: string, size: float32, weight: int32): pointer =
  let fam: LPWSTR = family
  let loc: LPWSTR = "en-us"
  var fmt: pointer
  discard cast[proc(t: pointer, f: pointer, c: pointer, w, st, sr: int32, sz: float32,
                    l: pointer, o: ptr pointer): int32 {.stdcall.}](slot(gfx.dwrite, 15))(
    gfx.dwrite, cast[pointer](fam), nil, weight, 0, 5, size, cast[pointer](loc), addr fmt)
  if fmt != nil:
    discard cast[proc(t: pointer, v: int32): int32 {.stdcall.}](slot(fmt, 5))(fmt, 1) # no wrap
  fmt

proc createDevice(gfx: var Gfx): bool =
  var rect: RECT
  GetClientRect(gfx.hwnd, addr rect)
  var rtProps = RtProps(dpiX: gfx.dpi, dpiY: gfx.dpi)
  if gfx.glassOn: rtProps.pf = PixelFormat(format: 0, alphaMode: 1)   # premultiplied alpha, fixed at creation
  var targetProps = HwndRtProps(hwnd: cast[pointer](gfx.hwnd), w: uint32(max(rect.right, 1)),
                       h: uint32(max(rect.bottom, 1)), present: 0)
  var renderTarget: pointer
  let drawResult = cast[proc(t: pointer, alpha: ptr RtProps, b: ptr HwndRtProps, comObject: ptr pointer): int32 {.stdcall.}](
    slot(gfx.factory, 14))(gfx.factory, addr rtProps, addr targetProps, addr renderTarget)
  if drawResult < 0: return false
  gfx.rt = renderTarget
  var color = Color(r: 1, g: 1, b: 1, a: 1)
  var brush: pointer
  discard cast[proc(t: pointer, color: ptr Color, props: pointer, comObject: ptr pointer): int32 {.stdcall.}](
    slot(gfx.rt, 8))(gfx.rt, addr color, nil, addr brush)
  gfx.brush = brush
  if gfx.glassOn:   # ClearType is unreliable on alpha targets; grayscale text (D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE)
    cast[proc(t: pointer, m: int32) {.stdcall.}](slot(gfx.rt, 34))(gfx.rt, 2)
  true

proc discardDevice*(gfx: var Gfx) =
  release(gfx.brush); gfx.brush = nil
  release(gfx.rt); gfx.rt = nil

proc ready*(gfx: Gfx): bool = gfx.rt != nil

proc initGfx*(gfx: var Gfx, hwnd: HWND): bool =
  gfx.hwnd = hwnd
  let screenDc = GetDC(0)
  gfx.dpi = float32(GetDeviceCaps(screenDc, LOGPIXELSX))
  ReleaseDC(0, screenDc)
  var iD2D = Guid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a,
                  d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  if D2D1CreateFactory(0, addr iD2D, nil, addr gfx.factory) < 0: return false
  var iDW = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b,
                 d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  if DWriteCreateFactory(0, addr iDW, addr gfx.dwrite) < 0: return false
  gfx.fmtSmall = gfx.makeFormat("Segoe UI", 11, 400)
  gfx.fmtNorm = gfx.makeFormat("Segoe UI", 13, 400)
  gfx.fmtBold = gfx.makeFormat("Segoe UI Semibold", 13, 600)
  gfx.fmtTitle = gfx.makeFormat("Segoe UI Semibold", 16, 600)
  gfx.fmtMono = gfx.makeFormat("Consolas", 11, 400)
  gfx.createDevice()

proc ensureDevice*(gfx: var Gfx): bool =
  if gfx.rt == nil: return gfx.createDevice()
  true

proc setGlass*(gfx: var Gfx, enabled: bool): bool =
  ## Blur-behind on/off. The alpha mode of a render target is fixed at creation, so the device is rebuilt by the
  ## next ensureDevice. True if the DWM accepted blur-behind.
  gfx.glassOn = enableBlurBehind(gfx.hwnd, enabled) and enabled
  gfx.discardDevice()
  gfx.glassOn

proc resize*(gfx: var Gfx, w, h: int) =
  if gfx.rt == nil: return
  var size = SizeU(w: uint32(max(w, 1)), h: uint32(max(h, 1)))
  discard cast[proc(t: pointer, size: ptr SizeU): int32 {.stdcall.}](slot(gfx.rt, 58))(gfx.rt, addr size)

## Logical (DIP) size of the render target; with explicit dpi == pixel * 96 / dpi.
proc size*(gfx: Gfx): tuple[w, h: float32] =
  var rect: RECT
  GetClientRect(gfx.hwnd, addr rect)
  let k = 96'f32 / gfx.dpi
  (float32(rect.right) * k, float32(rect.bottom) * k)

proc beginDraw*(gfx: Gfx) =
  cast[proc(t: pointer) {.stdcall.}](slot(gfx.rt, 48))(gfx.rt)

proc endDraw*(gfx: Gfx): int32 =
  cast[proc(t: pointer, alpha, b: pointer): int32 {.stdcall.}](slot(gfx.rt, 49))(gfx.rt, nil, nil)

proc clear*(gfx: Gfx, color: Color) =
  var colorCopy = color
  cast[proc(t: pointer, color: ptr Color) {.stdcall.}](slot(gfx.rt, 47))(gfx.rt, addr colorCopy)

proc setColor(gfx: Gfx, color: Color) =
  var colorCopy = color
  cast[proc(t: pointer, color: ptr Color) {.stdcall.}](slot(gfx.brush, 8))(gfx.brush, addr colorCopy)

proc fillRect*(gfx: Gfx, x, y, w, h: float32, color: Color) =
  gfx.setColor color
  var rect = RectF(left: x, top: y, right: x + w, bottom: y + h)
  cast[proc(t: pointer, rect: ptr RectF, b: pointer) {.stdcall.}](slot(gfx.rt, 17))(gfx.rt, addr rect, gfx.brush)

proc strokeRect*(gfx: Gfx, x, y, w, h: float32, color: Color, strokeWidth: float32 = 1) =
  gfx.setColor color
  var rect = RectF(left: x, top: y, right: x + w, bottom: y + h)
  cast[proc(t: pointer, rect: ptr RectF, b: pointer, w: float32, s: pointer) {.stdcall.}](
    slot(gfx.rt, 16))(gfx.rt, addr rect, gfx.brush, strokeWidth, nil)

proc line*(gfx: Gfx, x0, y0, x1, y1: float32, color: Color, strokeWidth: float32 = 1) =
  gfx.setColor color
  cast[proc(t: pointer, alpha, b: PtF, brush: pointer, w: float32, s: pointer) {.stdcall.}](
    slot(gfx.rt, 15))(gfx.rt, PtF(x: x0, y: y0), PtF(x: x1, y: y1), gfx.brush, strokeWidth, nil)

proc fillCircle*(gfx: Gfx, x, y, radius: float32, color: Color) =
  gfx.setColor color
  var ellipse = Ellipse(p: PtF(x: x, y: y), rx: radius, ry: radius)
  cast[proc(t: pointer, ellipse: ptr Ellipse, b: pointer) {.stdcall.}](slot(gfx.rt, 21))(gfx.rt, addr ellipse, gfx.brush)

proc strokeCircle*(gfx: Gfx, x, y, r: float32, color: Color, strokeWidth: float32 = 1) =
  gfx.setColor color
  var ellipse = Ellipse(p: PtF(x: x, y: y), rx: r, ry: r)
  cast[proc(t: pointer, ellipse: ptr Ellipse, b: pointer, w: float32, s: pointer) {.stdcall.}](
    slot(gfx.rt, 20))(gfx.rt, addr ellipse, gfx.brush, strokeWidth, nil)

proc curve*(gfx: Gfx, x0, y0, x1, y1: float32, color: Color, strokeWidth: float32 = 1) =
  ## S-shaped cubic Bezier (horizontal tangents at both ends) drawn as short segments.
  let dx = (x1 - x0) * 0.5'f32
  if abs(y1 - y0) < 0.5'f32:   # level ends: the curve is a straight line
    gfx.line(x0, y0, x1, y1, color, strokeWidth)
    return
  # about one segment per 6 px of extent: a story of thousands of short edges was ~100k segments per frame
  let segs = clamp(int(max(abs(x1 - x0), abs(y1 - y0)) / 6'f32), 2, 16)
  var px = x0
  var py = y0
  for i in 1 .. segs:
    let t = float32(i) / float32(segs)
    let remaining = 1 - t
    let b0 = remaining * remaining * remaining
    let weight1 = 3 * remaining * remaining * t
    let weight2 = 3 * remaining * t * t
    let weight3 = t * t * t
    let x = b0 * x0 + weight1 * (x0 + dx) + weight2 * (x1 - dx) + weight3 * x1
    let y = b0 * y0 + weight1 * y0 + weight2 * y1 + weight3 * y1
    gfx.line(px, py, x, y, color, strokeWidth)
    px = x
    py = y

proc glow*(gfx: Gfx, x, y, r: float32, color: Color) =
  ## Soft halo: concentric discs, alpha fading outwards.
  const steps = 6
  for i in countdown(steps, 1):
    let k = float32(i) / steps
    gfx.fillCircle(x, y, r * k, color.withAlpha(color.a * (1 - k) * 0.55'f32 + 0.04'f32))

proc sparkle*(gfx: Gfx, x, y, r: float32, color: Color) =
  ## Four-pointed star: two crossed strokes (long) and two diagonals (short) around a core.
  gfx.line(x - r, y, x + r, y, color, 2)
  gfx.line(x, y - r, x, y + r, color, 2)
  let inner = r * 0.62'f32
  gfx.line(x - inner, y - inner, x + inner, y + inner, color, 1.4)
  gfx.line(x - inner, y + inner, x + inner, y - inner, color, 1.4)
  gfx.fillCircle(x, y, r * 0.42'f32, color)

proc fillPoly*(gfx: Gfx, pts: openArray[PtF], color: Color) =
  ## Filled closed polygon (a path geometry with straight segments).
  if pts.len < 3: return
  var geo, sink: pointer
  if cast[proc(t: pointer, comObject: ptr pointer): int32 {.stdcall.}](slot(gfx.factory, 10))(gfx.factory, addr geo) < 0: return
  if cast[proc(t: pointer, comObject: ptr pointer): int32 {.stdcall.}](slot(geo, 17))(geo, addr sink) < 0:
    release(geo)
    return
  cast[proc(t: pointer, p: PtF, kind: int32) {.stdcall.}](slot(sink, 5))(sink, pts[0], 0)   # BeginFigure, filled
  for i in 1 ..< pts.len:
    cast[proc(t: pointer, p: PtF) {.stdcall.}](slot(sink, 10))(sink, pts[i])                 # AddLine
  cast[proc(t: pointer, kind: int32) {.stdcall.}](slot(sink, 8))(sink, 1)                    # EndFigure, closed
  discard cast[proc(t: pointer): int32 {.stdcall.}](slot(sink, 9))(sink)                     # Close
  gfx.setColor color
  cast[proc(t: pointer, geo: pointer, b: pointer, opacityBrush: pointer) {.stdcall.}](slot(gfx.rt, 23))(gfx.rt, geo, gfx.brush, nil)
  release(sink)
  release(geo)

proc pushClip*(gfx: Gfx, x, y, w, h: float32) =
  var rect = RectF(left: x, top: y, right: x + w, bottom: y + h)
  cast[proc(t: pointer, rect: ptr RectF, antialias: int32) {.stdcall.}](slot(gfx.rt, 45))(gfx.rt, addr rect, 1)

proc popClip*(gfx: Gfx) =
  cast[proc(t: pointer) {.stdcall.}](slot(gfx.rt, 46))(gfx.rt)

proc text*(gfx: Gfx, s: string, fmt: pointer, x, y, w, h: float32, color: Color) =
  if s.len == 0 or fmt == nil: return
  var buf: array[300, uint16]
  let n = MultiByteToWideChar(CP_UTF8, 0, cstring(s), int32(min(s.len, 290)),
                              cast[LPWSTR](addr buf[0]), 299)
  if n <= 0: return
  gfx.setColor color
  var rect = RectF(left: x, top: y, right: x + w, bottom: y + h)
  # options = D2D1_DRAW_TEXT_OPTIONS_CLIP (2), measuring = NATURAL (0)
  cast[proc(t: pointer, s: pointer, n: uint32, f: pointer, r: ptr RectF, b: pointer,
            o, m: int32) {.stdcall.}](slot(gfx.rt, 27))(
    gfx.rt, addr buf[0], uint32(n), fmt, addr rect, gfx.brush, 2, 0)

proc dispose*(gfx: var Gfx) =
  gfx.discardDevice()
  for font in [gfx.fmtSmall, gfx.fmtNorm, gfx.fmtBold, gfx.fmtTitle, gfx.fmtMono]: release(font)
  release(gfx.dwrite)
  release(gfx.factory)
