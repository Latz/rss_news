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

proc D2D1CreateFactory(ft: uint32, riid: ptr Guid, opts: pointer, pp: ptr ComObj): int32
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}
proc DWriteCreateFactory(ft: uint32, riid: ptr Guid, pp: ptr ComObj): int32
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}

template slot(o: ComObj, i: int, T: typedesc): untyped = cast[T](o.vt[i])

proc rgba*(r, g, b: float32, a: float32 = 1.0): ColorF = ColorF(r: r, g: g, b: b, a: a)
proc rectF*(l, t, r, b: float32): RectF = RectF(left: l, top: t, right: r, bottom: b)
proc pt*(x, y: float32): Point2F = Point2F(x: x, y: y)
proc pack(p: Point2F): uint64 =
  var q = p
  copyMem(addr result, addr q, 8)

proc release*(o: ComObj) =
  if o != nil: discard slot(o, 2, proc(s: ComObj): uint32 {.stdcall.})(o)

# ---------------------------------------------------------------- factories
proc createFactory*(): ComObj =
  var g = Guid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a, d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  if D2D1CreateFactory(0, addr g, nil, addr result) < 0: result = nil

proc createDWrite*(): ComObj =
  var g = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b, d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  if DWriteCreateFactory(0, addr g, addr result) < 0: result = nil

proc createHwndTarget*(f: ComObj, hwnd: HWND, w, h: int): ComObj =
  var p = RtProps(dpiX: 96, dpiY: 96)
  var hp = HwndRtProps(hwnd: hwnd, w: w.uint32, h: h.uint32, present: 0)
  let hr = slot(f, 14, proc(s: ComObj, a: ptr RtProps, b: ptr HwndRtProps, o: ptr ComObj): int32 {.stdcall.})(
    f, addr p, addr hp, addr result)
  if hr < 0: result = nil

proc createPath*(f: ComObj): ComObj =
  if slot(f, 10, proc(s: ComObj, o: ptr ComObj): int32 {.stdcall.})(f, addr result) < 0: result = nil

proc createTextFormat*(dw: ComObj, family: string, weight: uint32, size: float32): ComObj =
  let fam = wz(family)
  let loc = wz("de-DE")
  let hr = slot(dw, 15, proc(s: ComObj, fam: ptr uint16, coll: pointer, w, style, stretch: uint32, size: float32,
                             loc: ptr uint16, o: ptr ComObj): int32 {.stdcall.})(
    dw, unsafeAddr fam[0], nil, weight, 0, 5, size, unsafeAddr loc[0], addr result)
  if hr < 0: return nil
  # no wrapping by default
  discard slot(result, 5, proc(s: ComObj, v: uint32): int32 {.stdcall.})(result, 1)

proc setAlign*(tf: ComObj, horiz: uint32, vert: uint32 = 0) =
  discard slot(tf, 3, proc(s: ComObj, v: uint32): int32 {.stdcall.})(tf, horiz)
  discard slot(tf, 4, proc(s: ComObj, v: uint32): int32 {.stdcall.})(tf, vert)

proc setWrap*(tf: ComObj, wrap: bool) =
  discard slot(tf, 5, proc(s: ComObj, v: uint32): int32 {.stdcall.})(tf, if wrap: 0 else: 1)

# ---------------------------------------------------------------- geometry sink
proc openSink*(path: ComObj): ComObj =
  if slot(path, 17, proc(s: ComObj, o: ptr ComObj): int32 {.stdcall.})(path, addr result) < 0: result = nil

proc beginFigure*(sink: ComObj, p: Point2F, filled = true) =
  slot(sink, 5, proc(s: ComObj, p: uint64, t: uint32) {.stdcall.})(sink, pack(p), if filled: 0 else: 1)

proc addLines*(sink: ComObj, pts: openArray[Point2F]) =
  if pts.len > 0:
    slot(sink, 6, proc(s: ComObj, p: ptr Point2F, n: uint32) {.stdcall.})(sink, unsafeAddr pts[0], pts.len.uint32)

proc endFigure*(sink: ComObj, closed = true) =
  slot(sink, 8, proc(s: ComObj, v: uint32) {.stdcall.})(sink, if closed: 1 else: 0)

proc closeSink*(sink: ComObj) =
  discard slot(sink, 9, proc(s: ComObj): int32 {.stdcall.})(sink)

# ---------------------------------------------------------------- brushes
proc solidBrush*(rt: ComObj, c: ColorF): ComObj =
  var col = c
  if slot(rt, 8, proc(s: ComObj, c: ptr ColorF, props: pointer, o: ptr ComObj): int32 {.stdcall.})(
       rt, addr col, nil, addr result) < 0: result = nil

proc setColor*(b: ComObj, c: ColorF) =
  var col = c
  slot(b, 8, proc(s: ComObj, c: ptr ColorF) {.stdcall.})(b, addr col)

proc setOpacity*(b: ComObj, o: float32) =
  slot(b, 4, proc(s: ComObj, o: float32) {.stdcall.})(b, o)

proc setBrushTransform*(b: ComObj, m: Matrix3x2) =
  var mm = m
  slot(b, 5, proc(s: ComObj, m: ptr Matrix3x2) {.stdcall.})(b, addr mm)

proc radialBrush*(rt: ComObj, stops: openArray[GradientStop]): ComObj =
  ## Unit-radius radial gradient centred on (0,0); position/size it with setBrushTransform.
  var coll: ComObj
  if slot(rt, 9, proc(s: ComObj, st: ptr GradientStop, n: uint32, gamma, ext: uint32, o: ptr ComObj): int32 {.stdcall.})(
       rt, unsafeAddr stops[0], stops.len.uint32, 0, 0, addr coll) < 0: return nil
  var rp = RadialProps(rx: 1, ry: 1)
  let hr = slot(rt, 11, proc(s: ComObj, p: ptr RadialProps, bp: pointer, c: ComObj, o: ptr ComObj): int32 {.stdcall.})(
    rt, addr rp, nil, coll, addr result)
  release(coll)
  if hr < 0: result = nil

# ---------------------------------------------------------------- render target
proc beginDraw*(rt: ComObj) = slot(rt, 48, proc(s: ComObj) {.stdcall.})(rt)
proc endDraw*(rt: ComObj): uint32 =
  cast[uint32](slot(rt, 49, proc(s: ComObj, a, b: pointer): int32 {.stdcall.})(rt, nil, nil))
proc resizeTarget*(rt: ComObj, w, h: int) =
  var sz = [w.uint32, h.uint32]
  discard slot(rt, 58, proc(s: ComObj, p: ptr uint32): int32 {.stdcall.})(rt, addr sz[0])
proc clear*(rt: ComObj, c: ColorF) =
  var col = c
  slot(rt, 47, proc(s: ComObj, c: ptr ColorF) {.stdcall.})(rt, addr col)
proc setTransform*(rt: ComObj, m: Matrix3x2) =
  var mm = m
  slot(rt, 30, proc(s: ComObj, m: ptr Matrix3x2) {.stdcall.})(rt, addr mm)
proc identity*(rt: ComObj) = setTransform(rt, Matrix3x2(m11: 1, m22: 1))

proc drawLine*(rt: ComObj, a, b: Point2F, br: ComObj, w: float32) =
  slot(rt, 15, proc(s: ComObj, a, b: uint64, br: ComObj, w: float32, st: pointer) {.stdcall.})(
    rt, pack(a), pack(b), br, w, nil)
proc drawRect*(rt: ComObj, r: RectF, br: ComObj, w: float32) =
  var rr = r
  slot(rt, 16, proc(s: ComObj, r: ptr RectF, br: ComObj, w: float32, st: pointer) {.stdcall.})(rt, addr rr, br, w, nil)
proc fillRect*(rt: ComObj, r: RectF, br: ComObj) =
  var rr = r
  slot(rt, 17, proc(s: ComObj, r: ptr RectF, br: ComObj) {.stdcall.})(rt, addr rr, br)
proc fillRound*(rt: ComObj, r: RectF, rad: float32, br: ComObj) =
  var rr = RoundedRectF(rect: r, rx: rad, ry: rad)
  slot(rt, 19, proc(s: ComObj, r: ptr RoundedRectF, br: ComObj) {.stdcall.})(rt, addr rr, br)
proc drawRound*(rt: ComObj, r: RectF, rad: float32, br: ComObj, w: float32) =
  var rr = RoundedRectF(rect: r, rx: rad, ry: rad)
  slot(rt, 18, proc(s: ComObj, r: ptr RoundedRectF, br: ComObj, w: float32, st: pointer) {.stdcall.})(
    rt, addr rr, br, w, nil)
proc drawCircle*(rt: ComObj, x, y, r: float32, br: ComObj, w: float32) =
  var e = EllipseF(center: pt(x, y), rx: r, ry: r)
  slot(rt, 20, proc(s: ComObj, e: ptr EllipseF, br: ComObj, w: float32, st: pointer) {.stdcall.})(rt, addr e, br, w, nil)
proc fillCircle*(rt: ComObj, x, y, r: float32, br: ComObj) =
  var e = EllipseF(center: pt(x, y), rx: r, ry: r)
  slot(rt, 21, proc(s: ComObj, e: ptr EllipseF, br: ComObj) {.stdcall.})(rt, addr e, br)
proc drawGeometry*(rt, g, br: ComObj, w: float32) =
  slot(rt, 22, proc(s: ComObj, g, br: ComObj, w: float32, st: pointer) {.stdcall.})(rt, g, br, w, nil)
proc fillGeometry*(rt, g, br: ComObj) =
  slot(rt, 23, proc(s: ComObj, g, br: ComObj, ob: pointer) {.stdcall.})(rt, g, br, nil)
proc pushClip*(rt: ComObj, r: RectF) =
  var rr = r
  slot(rt, 45, proc(s: ComObj, r: ptr RectF, mode: uint32) {.stdcall.})(rt, addr rr, 1)
proc popClip*(rt: ComObj) = slot(rt, 46, proc(s: ComObj) {.stdcall.})(rt)

var tbuf: array[1024, uint16]
proc drawText*(rt: ComObj, s: string, tf: ComObj, r: RectF, br: ComObj) =
  let n = toUtf16(s, tbuf)
  if n == 0: return
  var rr = r
  slot(rt, 27, proc(s: ComObj, str: ptr uint16, len: uint32, tf: ComObj, r: ptr RectF, br: ComObj,
                    opts, mm: uint32) {.stdcall.})(rt, addr tbuf[0], n.uint32, tf, addr rr, br, 4, 0)

# ---------------------------------------------------------------- offscreen cache
proc createCompatibleTarget*(rt: ComObj, w, h: int): ComObj =
  ## Bitmap render target sharing resources (brushes) with `rt`, pixel size w x h.
  var sz = [w.uint32, h.uint32]
  if slot(rt, 12, proc(s: ComObj, ds: pointer, dp: ptr uint32, fmt: pointer, opts: uint32, o: ptr ComObj): int32 {.stdcall.})(
       rt, nil, addr sz[0], nil, 0, addr result) < 0: result = nil

proc getBitmap*(btRt: ComObj): ComObj =
  if slot(btRt, 57, proc(s: ComObj, o: ptr ComObj): int32 {.stdcall.})(btRt, addr result) < 0: result = nil

proc drawBitmap*(rt, bmp: ComObj, dest: RectF) =
  var d = dest
  slot(rt, 26, proc(s: ComObj, b: ComObj, d: ptr RectF, op: float32, mode: uint32, src: pointer) {.stdcall.})(
    rt, bmp, addr d, 1.0, 0, nil)
