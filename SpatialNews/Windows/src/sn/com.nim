## Minimal raw COM bindings: Direct2D, DirectWrite, WIC. No external deps.
## Every interface is a `ComPtr`; methods are called through the vtable.

type
  ComObj* = object
    vtbl*: ptr UncheckedArray[pointer]
  ComPtr* = ptr ComObj
  HResult* = int32

  ComGuid* = object
    d1*: uint32
    d2*, d3*: uint16
    d4*: array[8, uint8]

  DColor* = object
    r*, g*, b*, a*: float32
  DPoint* = object
    x*, y*: float32
  DRect* = object
    l*, t*, r*, b*: float32
  DEllipse* = object
    c*: DPoint
    rx*, ry*: float32
  DRoundRect* = object
    rc*: DRect
    rx*, ry*: float32
  DSizeU* = object
    w*, h*: uint32
  DMatrix* = object
    m11*, m12*, m21*, m22*, dx*, dy*: float32
  DStop* = object
    pos*: float32
    col*: DColor
  DRadialProps* = object
    center*, origin*: DPoint
    rx*, ry*: float32
  DBezier* = object
    p1*, p2*, p3*: DPoint
  DRtProps* = object
    rtType*, fmt*, alpha*: uint32
    dpiX*, dpiY*: float32
    usage*, minLevel*: uint32
  DHwndProps* = object
    hwnd*: pointer
    size*: DSizeU
    present*: uint32
  DBitmapProps* = object
    fmt*, alpha*: uint32
    dpiX*, dpiY*: float32

const
  D2DERR_RECREATE_TARGET* = cast[int32](0x8899000C'u32)

# ---------------------------------------------------------------- imports
proc D2D1CreateFactory(t: uint32, riid: ptr ComGuid, opts: pointer, factoryOut: ptr ComPtr): HResult
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}
proc DWriteCreateFactory(t: uint32, riid: ptr ComGuid, factoryOut: ptr ComPtr): HResult
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}
proc CoInitializeEx*(res: pointer, flags: uint32): HResult
  {.stdcall, dynlib: "ole32.dll", importc: "CoInitializeEx".}
proc CoCreateInstance*(clsid: ptr ComGuid, outer: pointer, ctx: uint32, riid: ptr ComGuid,
                       pp: ptr ComPtr): HResult
  {.stdcall, dynlib: "ole32.dll", importc: "CoCreateInstance".}
proc MultiByteToWideChar(cp, flags: uint32, s: pointer, n: int32, w: pointer, wn: int32): int32
  {.stdcall, dynlib: "kernel32.dll", importc: "MultiByteToWideChar".}

proc toW*(s: string): seq[uint16] =
  ## UTF-8 -> NUL-terminated UTF-16. `result.len - 1` is the char count.
  if s.len == 0: return @[0'u16]
  let n = MultiByteToWideChar(65001, 0, unsafeAddr s[0], s.len.int32, nil, 0)
  result = newSeq[uint16](n + 1)
  if n > 0:
    discard MultiByteToWideChar(65001, 0, unsafeAddr s[0], s.len.int32, addr result[0], n)

# ---------------------------------------------------------------- helpers
template vcall(o: ComPtr, idx: int, T: typedesc): untyped = cast[T](o.vtbl[idx])

proc comRelease*(o: ComPtr) =
  if o != nil:
    discard vcall(o, 2, proc(s: ComPtr): uint32 {.stdcall.})(o)

proc color*(red, green, blue: float32, alpha: float32 = 1): DColor = DColor(r: red, g: green, b: blue, a: alpha)
proc rect*(left, top, right, bottom: float32): DRect = DRect(l: left, t: top, r: right, b: bottom)
proc pt*(x, y: float32): DPoint = DPoint(x: x, y: y)

const
  GuidD2DFactory* = ComGuid(d1: 0x06152247'u32, d2: 0x6f50, d3: 0x465a,
    d4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  GuidDWFactory* = ComGuid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b,
    d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  ClsidWicFactory* = ComGuid(d1: 0xcacaf262'u32, d2: 0x9370, d3: 0x4615,
    d4: [0xa1'u8, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a])
  GuidWicFactory* = ComGuid(d1: 0xec5ec8a9'u32, d2: 0xc395, d3: 0x4314,
    d4: [0x9c'u8, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70])
  GuidWicPBGRA* = ComGuid(d1: 0x6fddc324'u32, d2: 0x4e03, d3: 0x4bfe,
    d4: [0xb1'u8, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10])

# ---------------------------------------------------------------- factories
proc d2dCreateFactory*(): ComPtr =
  var guid = GuidD2DFactory
  if D2D1CreateFactory(0, addr guid, nil, addr result) < 0: result = nil

proc dwCreateFactory*(): ComPtr =
  var guid = GuidDWFactory
  if DWriteCreateFactory(0, addr guid, addr result) < 0: result = nil

proc d2dCreateHwndTarget*(f: ComPtr, hwnd: pointer, w, h: uint32, renderTarget: var ComPtr): HResult =
  var rtProps = DRtProps(dpiX: 96, dpiY: 96)
  var targetProps = DHwndProps(hwnd: hwnd, size: DSizeU(w: w, h: h), present: 0)
  vcall(f, 14, proc(s: ComPtr, a: ptr DRtProps, b: ptr DHwndProps, o: ptr ComPtr): HResult {.stdcall.})(
    f, addr rtProps, addr targetProps, addr renderTarget)

proc d2dCreatePath*(f: ComPtr, geo: var ComPtr): HResult =
  vcall(f, 10, proc(s: ComPtr, o: ptr ComPtr): HResult {.stdcall.})(f, addr geo)

# ---------------------------------------------------------------- render target
proc rtBeginDraw*(renderTarget: ComPtr) =
  vcall(renderTarget, 48, proc(s: ComPtr) {.stdcall.})(renderTarget)
proc rtEndDraw*(renderTarget: ComPtr): HResult =
  vcall(renderTarget, 49, proc(s: ComPtr, a, b: pointer): HResult {.stdcall.})(renderTarget, nil, nil)
proc rtResize*(renderTarget: ComPtr, w, h: uint32) =
  var size = DSizeU(w: w, h: h)
  discard vcall(renderTarget, 58, proc(s: ComPtr, p: ptr DSizeU): HResult {.stdcall.})(renderTarget, addr size)
proc rtClear*(renderTarget: ComPtr, color: DColor) =
  var colorCopy = color
  vcall(renderTarget, 47, proc(s: ComPtr, p: ptr DColor) {.stdcall.})(renderTarget, addr colorCopy)
proc rtSetTransform*(renderTarget: ComPtr, m: DMatrix) =
  var matrixCopy = m
  vcall(renderTarget, 30, proc(s: ComPtr, p: ptr DMatrix) {.stdcall.})(renderTarget, addr matrixCopy)
proc rtIdentity*(renderTarget: ComPtr) = rtSetTransform(renderTarget, DMatrix(m11: 1, m22: 1))
proc rtSetAA*(renderTarget: ComPtr, mode: uint32) =
  vcall(renderTarget, 32, proc(s: ComPtr, m: uint32) {.stdcall.})(renderTarget, mode)
proc rtSetTextAA*(renderTarget: ComPtr, mode: uint32) =
  vcall(renderTarget, 34, proc(s: ComPtr, m: uint32) {.stdcall.})(renderTarget, mode)

proc rtSolidBrush*(renderTarget: ComPtr, color: DColor, brush: var ComPtr): HResult =
  var colorCopy = color
  vcall(renderTarget, 8, proc(s: ComPtr, color: ptr DColor, bp: pointer, o: ptr ComPtr): HResult {.stdcall.})(
    renderTarget, addr colorCopy, nil, addr brush)

proc rtGradientStops*(renderTarget: ComPtr, stops: openArray[DStop], coll: var ComPtr): HResult =
  vcall(renderTarget, 9, proc(s: ComPtr, st: ptr DStop, n: uint32, gamma, ext: uint32,
                    o: ptr ComPtr): HResult {.stdcall.})(
    renderTarget, unsafeAddr stops[0], stops.len.uint32, 0, 0, addr coll)

proc rtRadialBrush*(renderTarget: ComPtr, props: DRadialProps, stops: ComPtr, brush: var ComPtr): HResult =
  var p = props
  vcall(renderTarget, 11, proc(s: ComPtr, p: ptr DRadialProps, bp: pointer, st: ComPtr,
                     o: ptr ComPtr): HResult {.stdcall.})(renderTarget, addr p, nil, stops, addr brush)

proc rtCreateBitmap*(renderTarget: ComPtr, w, h: uint32, data: pointer, pitch: uint32, bmp: var ComPtr): HResult =
  var bp = DBitmapProps(fmt: 87, alpha: 1, dpiX: 96, dpiY: 96)
  vcall(renderTarget, 4, proc(s: ComPtr, sz: DSizeU, d: pointer, pitch: uint32, p: ptr DBitmapProps,
                    o: ptr ComPtr): HResult {.stdcall.})(
    renderTarget, DSizeU(w: w, h: h), data, pitch, addr bp, addr bmp)

proc brushSetColor*(blue: ComPtr, color: DColor) =
  var colorCopy = color
  vcall(blue, 8, proc(s: ComPtr, p: ptr DColor) {.stdcall.})(blue, addr colorCopy)
proc brushSetOpacity*(b: ComPtr, o: float32) =
  vcall(b, 4, proc(s: ComPtr, o: float32) {.stdcall.})(b, o)
proc radialSetCenter*(b: ComPtr, p: DPoint) =
  vcall(b, 8, proc(s: ComPtr, p: DPoint) {.stdcall.})(b, p)
proc radialSetRadii*(b: ComPtr, radiusX, radiusY: float32) =
  vcall(b, 10, proc(s: ComPtr, r: float32) {.stdcall.})(b, radiusX)
  vcall(b, 11, proc(s: ComPtr, r: float32) {.stdcall.})(b, radiusY)

proc rtDrawLine*(renderTarget: ComPtr, a, b: DPoint, brush: ComPtr, w: float32) =
  vcall(renderTarget, 15, proc(s: ComPtr, a, b: DPoint, br: ComPtr, w: float32, st: ComPtr) {.stdcall.})(
    renderTarget, a, b, brush, w, nil)
proc rtDrawRect*(renderTarget: ComPtr, right: DRect, brush: ComPtr, w: float32) =
  var roundedRect = right
  vcall(renderTarget, 16, proc(s: ComPtr, right: ptr DRect, br: ComPtr, w: float32, st: ComPtr) {.stdcall.})(
    renderTarget, addr roundedRect, brush, w, nil)
proc rtFillRect*(renderTarget: ComPtr, right: DRect, brush: ComPtr) =
  var roundedRect = right
  vcall(renderTarget, 17, proc(s: ComPtr, right: ptr DRect, br: ComPtr) {.stdcall.})(renderTarget, addr roundedRect, brush)
proc rtDrawRound*(renderTarget: ComPtr, right: DRect, rad: float32, brush: ComPtr, w: float32) =
  var roundedRect = DRoundRect(rc: right, rx: rad, ry: rad)
  vcall(renderTarget, 18, proc(s: ComPtr, right: ptr DRoundRect, br: ComPtr, w: float32, st: ComPtr) {.stdcall.})(
    renderTarget, addr roundedRect, brush, w, nil)
proc rtFillRound*(renderTarget: ComPtr, right: DRect, rad: float32, brush: ComPtr) =
  var roundedRect = DRoundRect(rc: right, rx: rad, ry: rad)
  vcall(renderTarget, 19, proc(s: ComPtr, right: ptr DRoundRect, br: ComPtr) {.stdcall.})(renderTarget, addr roundedRect, brush)
proc rtDrawEllipse*(renderTarget: ComPtr, c: DPoint, radiusX, radiusY: float32, brush: ComPtr, w: float32) =
  var ellipse = DEllipse(c: c, rx: radiusX, ry: radiusY)
  vcall(renderTarget, 20, proc(s: ComPtr, ellipse: ptr DEllipse, br: ComPtr, w: float32, st: ComPtr) {.stdcall.})(
    renderTarget, addr ellipse, brush, w, nil)
proc rtFillEllipse*(renderTarget: ComPtr, c: DPoint, radiusX, radiusY: float32, brush: ComPtr) =
  var ellipse = DEllipse(c: c, rx: radiusX, ry: radiusY)
  vcall(renderTarget, 21, proc(s: ComPtr, ellipse: ptr DEllipse, br: ComPtr) {.stdcall.})(renderTarget, addr ellipse, brush)
proc rtDrawGeometry*(renderTarget: ComPtr, geo, brush: ComPtr, w: float32) =
  vcall(renderTarget, 22, proc(s: ComPtr, g, b: ComPtr, w: float32, st: ComPtr) {.stdcall.})(
    renderTarget, geo, brush, w, nil)
proc rtDrawBitmap*(renderTarget: ComPtr, bmp: ComPtr, dst: DRect, opacity: float32, src: DRect) =
  var destination = dst
  var source = src
  vcall(renderTarget, 26, proc(s: ComPtr, b: ComPtr, d: ptr DRect, o: float32, mode: uint32,
                     source: ptr DRect) {.stdcall.})(renderTarget, bmp, addr destination, opacity, 1, addr source)
proc rtDrawText*(renderTarget: ComPtr, text: seq[uint16], fmt: ComPtr, right: DRect, brush: ComPtr, clip: bool) =
  if text.len <= 1: return
  var roundedRect = right
  vcall(renderTarget, 27, proc(s: ComPtr, t: pointer, n: uint32, f: ComPtr, r: ptr DRect, b: ComPtr,
                     opt, mm: uint32) {.stdcall.})(
    renderTarget, unsafeAddr text[0], (text.len - 1).uint32, fmt, addr roundedRect, brush, (if clip: 3'u32 else: 0'u32), 0)
proc rtPushClip*(renderTarget: ComPtr, right: DRect) =
  var roundedRect = right
  vcall(renderTarget, 45, proc(s: ComPtr, right: ptr DRect, aa: uint32) {.stdcall.})(renderTarget, addr roundedRect, 0)
proc rtPopClip*(renderTarget: ComPtr) =
  vcall(renderTarget, 46, proc(s: ComPtr) {.stdcall.})(renderTarget)

# ---------------------------------------------------------------- path geometry
proc geoOpen*(geo: ComPtr, sink: var ComPtr): HResult =
  vcall(geo, 17, proc(s: ComPtr, o: ptr ComPtr): HResult {.stdcall.})(geo, addr sink)
proc sinkBegin*(sink: ComPtr, p: DPoint, filled: bool) =
  vcall(sink, 5, proc(s: ComPtr, p: DPoint, f: uint32) {.stdcall.})(sink, p, (if filled: 0'u32 else: 1'u32))
proc sinkBezier*(sink: ComPtr, a, b, c: DPoint) =
  var seg = DBezier(p1: a, p2: b, p3: c)
  vcall(sink, 11, proc(s: ComPtr, p: ptr DBezier) {.stdcall.})(sink, addr seg)
proc sinkEnd*(sink: ComPtr, closed: bool) =
  vcall(sink, 8, proc(s: ComPtr, f: uint32) {.stdcall.})(sink, (if closed: 1'u32 else: 0'u32))
proc sinkClose*(sink: ComPtr) =
  discard vcall(sink, 9, proc(s: ComPtr): HResult {.stdcall.})(sink)

# ---------------------------------------------------------------- DirectWrite
proc dwTextFormat*(f: ComPtr, family: string, weight: uint32, size: float32,
                   wrap, align: uint32, fmt: var ComPtr): HResult =
  let fam = toW(family)
  let loc = toW("en-us")
  result = vcall(f, 15, proc(s: ComPtr, fam: pointer, coll: pointer, w, st, str: uint32,
                             sz: float32, loc: pointer, o: ptr ComPtr): HResult {.stdcall.})(
    f, unsafeAddr fam[0], nil, weight, 0, 5, size, unsafeAddr loc[0], addr fmt)
  if result >= 0 and fmt != nil:
    discard vcall(fmt, 3, proc(s: ComPtr, a: uint32): HResult {.stdcall.})(fmt, align)
    discard vcall(fmt, 5, proc(s: ComPtr, a: uint32): HResult {.stdcall.})(fmt, wrap)

# ---------------------------------------------------------------- WIC
proc wicCreateFactory*(): ComPtr =
  var c = ClsidWicFactory
  var i = GuidWicFactory
  if CoCreateInstance(addr c, nil, 1, addr i, addr result) < 0: result = nil

proc wicDecoderFromFile*(f: ComPtr, path: seq[uint16], dec: var ComPtr): HResult =
  vcall(f, 3, proc(s: ComPtr, p: pointer, vendor: pointer, access, opt: uint32,
                   o: ptr ComPtr): HResult {.stdcall.})(
    f, unsafeAddr path[0], nil, 0x80000000'u32, 0, addr dec)
proc wicFrame*(dec: ComPtr, frame: var ComPtr): HResult =
  vcall(dec, 13, proc(s: ComPtr, i: uint32, o: ptr ComPtr): HResult {.stdcall.})(dec, 0, addr frame)
proc wicSize*(src: ComPtr, w, h: var uint32): HResult =
  vcall(src, 3, proc(s: ComPtr, w, h: ptr uint32): HResult {.stdcall.})(src, addr w, addr h)
proc wicScaler*(f: ComPtr, scaler: var ComPtr): HResult =
  vcall(f, 11, proc(s: ComPtr, o: ptr ComPtr): HResult {.stdcall.})(f, addr scaler)
proc wicScalerInit*(scaler, src: ComPtr, w, h: uint32): HResult =
  vcall(scaler, 8, proc(s: ComPtr, src: ComPtr, w, h, mode: uint32): HResult {.stdcall.})(scaler, src, w, h, 3)
proc wicConverter*(f: ComPtr, cv: var ComPtr): HResult =
  vcall(f, 10, proc(s: ComPtr, o: ptr ComPtr): HResult {.stdcall.})(f, addr cv)
proc wicConverterInit*(wicConverter, src: ComPtr): HResult =
  var guid = GuidWicPBGRA
  vcall(wicConverter, 8, proc(s: ComPtr, src: ComPtr, fmt: ptr ComGuid, dither: uint32, pal: pointer,
                    alpha: float64, pt: uint32): HResult {.stdcall.})(wicConverter, src, addr guid, 0, nil, 0.0, 0)
proc wicCopyPixels*(src: ComPtr, stride, size: uint32, buf: pointer): HResult =
  vcall(src, 7, proc(s: ComPtr, r: pointer, stride, size: uint32, b: pointer): HResult {.stdcall.})(
    src, nil, stride, size, buf)
