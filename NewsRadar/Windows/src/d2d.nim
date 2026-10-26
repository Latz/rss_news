## Minimal hand-written Direct2D + DirectWrite COM bindings (winim ships none).
## Vtable slot numbers follow d2d1.h / dwrite.h; every call goes through a typed wrapper below.
import winim/lean
import util

type
  ComObj* = ptr ComRec
  ComRec = object
    vt: ptr UncheckedArray[pointer]
  Guid = object
    d1: uint32
    d2, d3: uint16
    d4: array[8, byte]

  Point2F* = object
    x*, y*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  ColorF* = object
    r*, g*, b*, a*: float32
  Matrix3x2* = object
    m11*, m12*, m21*, m22*, dx*, dy*: float32
  EllipseF* = object
    center*: Point2F
    rx*, ry*: float32
  RoundedRectF* = object
    rect*: RectF
    rx*, ry*: float32
  GradientStop* = object
    pos*: float32
    color*: ColorF
  RtProps = object
    rtType, format, alphaMode: uint32
    dpiX, dpiY: float32
    usage, minLevel: uint32
  HwndRtProps = object
    hwnd: HWND
    w, h: uint32
    present: uint32
  RadialProps = object
    center, origin: Point2F
    rx, ry: float32

const
  D2DERR_RECREATE_TARGET* = 0x8899000C'u32
  FontWeightNormal* = 400'u32
  FontWeightSemiBold* = 600'u32
  FontWeightBold* = 700'u32
  AlignLeading* = 0'u32
  AlignTrailing* = 1'u32
  AlignCenter* = 2'u32

proc D2D1CreateFactory(factoryType: uint32, riid: ptr Guid, opts: pointer, pp: ptr ComObj): int32
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}
proc DWriteCreateFactory(factoryType: uint32, riid: ptr Guid, pp: ptr ComObj): int32
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}

template slot(o: ComObj, i: int, T: typedesc): untyped = cast[T](o.vt[i])

proc rgba*(red, green, blue: float32, alpha: float32 = 1.0): ColorF = ColorF(r: red, g: green, b: blue, a: alpha)
proc rectF*(left, top, right, bottom: float32): RectF = RectF(left: left, top: top, right: right, bottom: bottom)
proc pt*(x, y: float32): Point2F = Point2F(x: x, y: y)
proc pack(point: Point2F): uint64 =
  var roundedCopy = point
  copyMem(addr result, addr roundedCopy, 8)

proc release*(o: ComObj) =
  if o != nil: discard slot(o, 2, proc(s: ComObj): uint32 {.stdcall.})(o)

# ---------------------------------------------------------------- factories
proc createFactory*(): ComObj =
  var guid = Guid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a, d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  if D2D1CreateFactory(0, addr guid, nil, addr result) < 0: result = nil

proc createDWrite*(): ComObj =
  var guid = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b, d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  if DWriteCreateFactory(0, addr guid, addr result) < 0: result = nil

proc createHwndTarget*(factory: ComObj, hwnd: HWND, w, h: int): ComObj =
  var props = RtProps(dpiX: 96, dpiY: 96)
  var targetProps = HwndRtProps(hwnd: hwnd, w: w.uint32, h: h.uint32, present: 0)
  let hr = slot(factory, 14, proc(s: ComObj, a: ptr RtProps, b: ptr HwndRtProps, o: ptr ComObj): int32 {.stdcall.})(
    factory, addr props, addr targetProps, addr result)
  if hr < 0: result = nil

proc createPath*(factory: ComObj): ComObj =
  if slot(factory, 10, proc(s: ComObj, o: ptr ComObj): int32 {.stdcall.})(factory, addr result) < 0: result = nil

proc createTextFormat*(dwriteFactory: ComObj, family: string, weight: uint32, size: float32): ComObj =
  let fam = wz(family)
  let loc = wz("de-DE")
  let hr = slot(dwriteFactory, 15, proc(s: ComObj, fam: ptr uint16, coll: pointer, w, style, stretch: uint32, size: float32,
                             loc: ptr uint16, o: ptr ComObj): int32 {.stdcall.})(
    dwriteFactory, unsafeAddr fam[0], nil, weight, 0, 5, size, unsafeAddr loc[0], addr result)
  if hr < 0: return nil
  # no wrapping by default
  discard slot(result, 5, proc(s: ComObj, v: uint32): int32 {.stdcall.})(result, 1)

proc setAlign*(textFormat: ComObj, horiz: uint32, vert: uint32 = 0) =
  discard slot(textFormat, 3, proc(s: ComObj, v: uint32): int32 {.stdcall.})(textFormat, horiz)
  discard slot(textFormat, 4, proc(s: ComObj, v: uint32): int32 {.stdcall.})(textFormat, vert)

proc setWrap*(textFormat: ComObj, wrap: bool) =
  discard slot(textFormat, 5, proc(s: ComObj, v: uint32): int32 {.stdcall.})(textFormat, if wrap: 0 else: 1)

# ---------------------------------------------------------------- geometry sink
proc openSink*(path: ComObj): ComObj =
  if slot(path, 17, proc(s: ComObj, o: ptr ComObj): int32 {.stdcall.})(path, addr result) < 0: result = nil

proc beginFigure*(sink: ComObj, point: Point2F, filled = true) =
  slot(sink, 5, proc(s: ComObj, point: uint64, t: uint32) {.stdcall.})(sink, pack(point), if filled: 0 else: 1)

proc addLines*(sink: ComObj, pts: openArray[Point2F]) =
  if pts.len > 0:
    slot(sink, 6, proc(s: ComObj, point: ptr Point2F, n: uint32) {.stdcall.})(sink, unsafeAddr pts[0], pts.len.uint32)

proc endFigure*(sink: ComObj, closed = true) =
  slot(sink, 8, proc(s: ComObj, v: uint32) {.stdcall.})(sink, if closed: 1 else: 0)

proc closeSink*(sink: ComObj) =
  discard slot(sink, 9, proc(s: ComObj): int32 {.stdcall.})(sink)

# ---------------------------------------------------------------- brushes
proc solidBrush*(renderTarget: ComObj, color: ColorF): ComObj =
  var col = color
  if slot(renderTarget, 8, proc(s: ComObj, color: ptr ColorF, props: pointer, o: ptr ComObj): int32 {.stdcall.})(
       renderTarget, addr col, nil, addr result) < 0: result = nil

proc setColor*(brush: ComObj, color: ColorF) =
  var col = color
  slot(brush, 8, proc(s: ComObj, color: ptr ColorF) {.stdcall.})(brush, addr col)

proc setOpacity*(b: ComObj, o: float32) =
  slot(b, 4, proc(s: ComObj, o: float32) {.stdcall.})(b, o)

proc setBrushTransform*(transformTarget: ComObj, matrix: Matrix3x2) =
  var matrixCopy = matrix
  slot(transformTarget, 5, proc(s: ComObj, matrix: ptr Matrix3x2) {.stdcall.})(transformTarget, addr matrixCopy)

proc radialBrush*(renderTarget: ComObj, stops: openArray[GradientStop]): ComObj =
  ## Unit-radius radial gradient centred on (0,0); position/size it with setBrushTransform.
  var coll: ComObj
  if slot(renderTarget, 9, proc(s: ComObj, st: ptr GradientStop, n: uint32, gamma, ext: uint32, o: ptr ComObj): int32 {.stdcall.})(
       renderTarget, unsafeAddr stops[0], stops.len.uint32, 0, 0, addr coll) < 0: return nil
  var radialProps = RadialProps(rx: 1, ry: 1)
  let hr = slot(renderTarget, 11, proc(s: ComObj, p: ptr RadialProps, bp: pointer, c: ComObj, o: ptr ComObj): int32 {.stdcall.})(
    renderTarget, addr radialProps, nil, coll, addr result)
  release(coll)
  if hr < 0: result = nil

# ---------------------------------------------------------------- render target
proc beginDraw*(renderTarget: ComObj) = slot(renderTarget, 48, proc(s: ComObj) {.stdcall.})(renderTarget)
proc endDraw*(renderTarget: ComObj): uint32 =
  cast[uint32](slot(renderTarget, 49, proc(s: ComObj, a, b: pointer): int32 {.stdcall.})(renderTarget, nil, nil))
proc resizeTarget*(renderTarget: ComObj, w, h: int) =
  var pixelSize = [w.uint32, h.uint32]
  discard slot(renderTarget, 58, proc(s: ComObj, p: ptr uint32): int32 {.stdcall.})(renderTarget, addr pixelSize[0])
proc clear*(renderTarget: ComObj, color: ColorF) =
  var col = color
  slot(renderTarget, 47, proc(s: ComObj, color: ptr ColorF) {.stdcall.})(renderTarget, addr col)
proc setTransform*(renderTarget: ComObj, matrix: Matrix3x2) =
  var matrixCopy = matrix
  slot(renderTarget, 30, proc(s: ComObj, matrix: ptr Matrix3x2) {.stdcall.})(renderTarget, addr matrixCopy)
proc identity*(renderTarget: ComObj) = setTransform(renderTarget, Matrix3x2(m11: 1, m22: 1))

proc drawLine*(renderTarget: ComObj, a, endPoint: Point2F, brush: ComObj, w: float32) =
  slot(renderTarget, 15, proc(s: ComObj, a, endPoint: uint64, brush: ComObj, w: float32, st: pointer) {.stdcall.})(
    renderTarget, pack(a), pack(endPoint), brush, w, nil)
proc drawRect*(renderTarget: ComObj, rect: RectF, brush: ComObj, w: float32) =
  var roundedRect = rect
  slot(renderTarget, 16, proc(s: ComObj, rect: ptr RectF, brush: ComObj, w: float32, st: pointer) {.stdcall.})(renderTarget, addr roundedRect, brush, w, nil)
proc fillRect*(renderTarget: ComObj, rect: RectF, brush: ComObj) =
  var roundedRect = rect
  slot(renderTarget, 17, proc(s: ComObj, rect: ptr RectF, brush: ComObj) {.stdcall.})(renderTarget, addr roundedRect, brush)
proc fillRound*(renderTarget: ComObj, rect: RectF, rad: float32, brush: ComObj) =
  var roundedRect = RoundedRectF(rect: rect, rx: rad, ry: rad)
  slot(renderTarget, 19, proc(s: ComObj, rect: ptr RoundedRectF, brush: ComObj) {.stdcall.})(renderTarget, addr roundedRect, brush)
proc drawRound*(renderTarget: ComObj, rect: RectF, rad: float32, brush: ComObj, w: float32) =
  var roundedRect = RoundedRectF(rect: rect, rx: rad, ry: rad)
  slot(renderTarget, 18, proc(s: ComObj, rect: ptr RoundedRectF, brush: ComObj, w: float32, st: pointer) {.stdcall.})(
    renderTarget, addr roundedRect, brush, w, nil)
proc drawCircle*(renderTarget: ComObj, x, y, r: float32, brush: ComObj, w: float32) =
  var ellipse = EllipseF(center: pt(x, y), rx: r, ry: r)
  slot(renderTarget, 20, proc(s: ComObj, ellipse: ptr EllipseF, brush: ComObj, w: float32, st: pointer) {.stdcall.})(renderTarget, addr ellipse, brush, w, nil)
proc fillCircle*(renderTarget: ComObj, x, y, r: float32, brush: ComObj) =
  var ellipse = EllipseF(center: pt(x, y), rx: r, ry: r)
  slot(renderTarget, 21, proc(s: ComObj, ellipse: ptr EllipseF, brush: ComObj) {.stdcall.})(renderTarget, addr ellipse, brush)
proc drawGeometry*(renderTarget, g, brush: ComObj, w: float32) =
  slot(renderTarget, 22, proc(s: ComObj, g, brush: ComObj, w: float32, st: pointer) {.stdcall.})(renderTarget, g, brush, w, nil)
proc fillGeometry*(renderTarget, g, brush: ComObj) =
  slot(renderTarget, 23, proc(s: ComObj, g, brush: ComObj, ob: pointer) {.stdcall.})(renderTarget, g, brush, nil)
proc pushClip*(renderTarget: ComObj, rect: RectF) =
  var roundedRect = rect
  slot(renderTarget, 45, proc(s: ComObj, rect: ptr RectF, mode: uint32) {.stdcall.})(renderTarget, addr roundedRect, 1)
proc popClip*(renderTarget: ComObj) = slot(renderTarget, 46, proc(s: ComObj) {.stdcall.})(renderTarget)

var tbuf: array[1024, uint16]
proc drawText*(renderTarget: ComObj, s: string, textFormat: ComObj, rect: RectF, brush: ComObj) =
  let n = toUtf16(s, tbuf)
  if n == 0: return
  var roundedRect = rect
  slot(renderTarget, 27, proc(s: ComObj, str: ptr uint16, len: uint32, tf: ComObj, r: ptr RectF, br: ComObj,
                    opts, mm: uint32) {.stdcall.})(renderTarget, addr tbuf[0], n.uint32, textFormat, addr roundedRect, brush, 4, 0)

# ---------------------------------------------------------------- offscreen cache
proc createCompatibleTarget*(renderTarget: ComObj, w, h: int): ComObj =
  ## Bitmap render target sharing resources (brushes) with `rt`, pixel size w x h.
  var pixelSize = [w.uint32, h.uint32]
  if slot(renderTarget, 12, proc(s: ComObj, ds: pointer, dp: ptr uint32, fmt: pointer, opts: uint32, o: ptr ComObj): int32 {.stdcall.})(
       renderTarget, nil, addr pixelSize[0], nil, 0, addr result) < 0: result = nil

proc getBitmap*(btRt: ComObj): ComObj =
  if slot(btRt, 57, proc(s: ComObj, o: ptr ComObj): int32 {.stdcall.})(btRt, addr result) < 0: result = nil

proc drawBitmap*(renderTarget, bmp: ComObj, dest: RectF) =
  var destination = dest
  slot(renderTarget, 26, proc(s: ComObj, b: ComObj, destination: ptr RectF, op: float32, mode: uint32, src: pointer) {.stdcall.})(
    renderTarget, bmp, addr destination, 1.0, 0, nil)
