## Minimal hand-written COM bindings for Direct2D 1.0 + DirectWrite (adapted from NewsRiver/Windows/src/d2d.nim).
## winim ships no bindings for these, so we call through the vtables directly.
## Every struct-by-value parameter larger than 8 bytes is passed by pointer (MS x64 ABI),
## and the 8-byte by-value points (DrawLine, DrawTextLayout) are packed into one integer register (packPt).
import winim/lean

type
  Obj = object
    vtbl*: ptr UncheckedArray[pointer]
  Com* = ptr Obj

  D2DColor* = object
    r*, g*, b*, a*: float32
  D2DRect* = object
    left*, top*, right*, bottom*: float32
  D2DRoundedRect* = object
    rect*: D2DRect
    radiusX*, radiusY*: float32
  D2DMatrix* = object
    m11*, m12*, m21*, m22*, dx*, dy*: float32
  D2DSizeU* = object
    w*, h*: uint32
  D2DRtProps = object
    rtype, fmt, alpha: uint32
    dpiX, dpiY: float32
    usage, minLevel: uint32
  D2DHwndProps = object
    hwnd: HWND
    w, h: uint32
    present: uint32
  DWriteTrimming = object
    granularity: uint32
    delimiter: uint32
    delimiterCount: int32

const
  D2DERR_RECREATE_TARGET* = 0x8899000C'u32
  alignLeading* = 0'u32
  alignTrailing* = 1'u32
  alignCenter* = 2'u32
  weightRegular* = 400'u32
  weightSemiBold* = 600'u32
  weightBold* = 700'u32

var
  IID_D2D1Factory = GUID(Data1: 0x06152247'i32, Data2: 0x6f50, Data3: 0x465a,
    Data4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  IID_DWriteFactory = GUID(Data1: 0xb859ee5a'i32, Data2: 0xd838, Data3: 0x4b5b,
    Data4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])

proc D2D1CreateFactory(factoryType: uint32, riid: ptr GUID, opts: pointer, output: ptr Com): HRESULT
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}
proc DWriteCreateFactory(factoryType: uint32, riid: ptr GUID, output: ptr Com): HRESULT
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}

proc rgb*(hex: uint32, alpha: float32 = 1.0): D2DColor =
  D2DColor(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
           b: float32(hex and 0xFF) / 255, a: alpha)

proc rect*(x, y, w, h: float32): D2DRect =
  D2DRect(left: x, top: y, right: x + w, bottom: y + h)

proc release*(p: Com) =
  if p != nil: discard cast[proc(s: Com): uint32 {.stdcall.}](p.vtbl[2])(p)

# ---- factories -------------------------------------------------------------------------------
proc createD2DFactory*(): Com =
  if D2D1CreateFactory(0, addr IID_D2D1Factory, nil, addr result) < 0: result = nil

proc createDWriteFactory*(): Com =
  if DWriteCreateFactory(0, addr IID_DWriteFactory, addr result) < 0: result = nil

proc createHwndRenderTarget*(f: Com, hwnd: HWND, w, h: uint32, dpi: float32,
                             premultiplied: bool): Com =
  var props = D2DRtProps(rtype: 0, fmt: 0, alpha: (if premultiplied: 1 else: 3), dpiX: dpi, dpiY: dpi)
  var hwndProps = D2DHwndProps(hwnd: hwnd, w: w, h: h, present: 0)
  let call = cast[proc(s: Com, a: ptr D2DRtProps, b: ptr D2DHwndProps, output: ptr Com): HRESULT {.stdcall.}](f.vtbl[14])
  if call(f, addr props, addr hwndProps, addr result) < 0: result = nil

# ---- render target ---------------------------------------------------------------------------
proc createBrush*(renderTarget: Com, color: D2DColor): Com =
  var col = color
  let call = cast[proc(s: Com, color: ptr D2DColor, bp: pointer, output: ptr Com): HRESULT {.stdcall.}](renderTarget.vtbl[8])
  if call(renderTarget, addr col, nil, addr result) < 0: result = nil

proc setColor*(brush: Com, color: D2DColor) =
  var col = color
  cast[proc(s: Com, color: ptr D2DColor) {.stdcall.}](brush.vtbl[8])(brush, addr col)

proc fillRect*(renderTarget: Com, r: D2DRect, b: Com) =
  var roundedRect = r
  cast[proc(s: Com, r: ptr D2DRect, b: Com) {.stdcall.}](renderTarget.vtbl[17])(renderTarget, addr roundedRect, b)

proc fillRound*(renderTarget: Com, r: D2DRect, rad: float32, b: Com) =
  var roundedRect = D2DRoundedRect(rect: r, radiusX: rad, radiusY: rad)
  cast[proc(s: Com, r: ptr D2DRoundedRect, b: Com) {.stdcall.}](renderTarget.vtbl[19])(renderTarget, addr roundedRect, b)

proc strokeRound*(renderTarget: Com, r: D2DRect, rad, width: float32, b: Com) =
  var roundedRect = D2DRoundedRect(rect: r, radiusX: rad, radiusY: rad)
  cast[proc(s: Com, r: ptr D2DRoundedRect, b: Com, w: float32, st: pointer) {.stdcall.}](renderTarget.vtbl[18])(renderTarget, addr roundedRect, b, width, nil)

proc drawTextW*(renderTarget: Com, s: ptr uint16, n: uint32, fmt: Com, r: D2DRect, b: Com) =
  var roundedRect = r
  # options = CLIP (2), measuring = NATURAL (0)
  cast[proc(s: Com, str: ptr uint16, n: uint32, f: Com, r: ptr D2DRect, b: Com, output, m: uint32) {.stdcall.}](renderTarget.vtbl[27])(renderTarget, s, n, fmt, addr roundedRect, b, 2, 0)

proc setTransform*(renderTarget: Com, translateX, translateY: float32) =
  var m = D2DMatrix(m11: 1, m22: 1, dx: translateX, dy: translateY)
  cast[proc(s: Com, m: ptr D2DMatrix) {.stdcall.}](renderTarget.vtbl[30])(renderTarget, addr m)

proc setTextAA*(renderTarget: Com, mode: uint32) =
  cast[proc(s: Com, m: uint32) {.stdcall.}](renderTarget.vtbl[34])(renderTarget, mode)

proc pushClip*(renderTarget: Com, r: D2DRect) =
  var roundedRect = r
  cast[proc(s: Com, r: ptr D2DRect, antialias: uint32) {.stdcall.}](renderTarget.vtbl[45])(renderTarget, addr roundedRect, 0)

proc popClip*(renderTarget: Com) = cast[proc(s: Com) {.stdcall.}](renderTarget.vtbl[46])(renderTarget)

proc clear*(renderTarget: Com, color: D2DColor) =
  var col = color
  cast[proc(s: Com, color: ptr D2DColor) {.stdcall.}](renderTarget.vtbl[47])(renderTarget, addr col)

proc beginDraw*(renderTarget: Com) = cast[proc(s: Com) {.stdcall.}](renderTarget.vtbl[48])(renderTarget)

proc endDraw*(renderTarget: Com): uint32 =
  uint32(cast[proc(s: Com, a, b: pointer): HRESULT {.stdcall.}](renderTarget.vtbl[49])(renderTarget, nil, nil))

proc setDpi*(renderTarget: Com, dpi: float32) =
  cast[proc(s: Com, x, y: float32) {.stdcall.}](renderTarget.vtbl[51])(renderTarget, dpi, dpi)

proc resize*(renderTarget: Com, w, h: uint32) =
  var pixelSize = D2DSizeU(w: w, h: h)
  discard cast[proc(s: Com, z: ptr D2DSizeU): HRESULT {.stdcall.}](renderTarget.vtbl[58])(renderTarget, addr pixelSize)

# ---- DirectWrite -----------------------------------------------------------------------------
proc createTextFormat*(dwriteFactory: Com, family: string, size: float32, weight, align: uint32,
                       wrap: bool = true): Com =
  var wfam: array[64, uint16]
  discard MultiByteToWideChar(CP_UTF8, 0, family.cstring, int32(family.len), cast[LPWSTR](addr wfam[0]), 63)
  var loc = [uint16('e'.ord), uint16('n'.ord), uint16('-'.ord), uint16('u'.ord), uint16('s'.ord), 0'u16]
  let call = cast[proc(s: Com, fam: ptr uint16, coll: pointer, w, style, stretch: uint32, sz: float32,
                     loc: ptr uint16, o: ptr Com): HRESULT {.stdcall.}](dwriteFactory.vtbl[15])
  if call(dwriteFactory, addr wfam[0], nil, weight, 0, 5, size, addr loc[0], addr result) < 0: return nil
  discard cast[proc(s: Com, a: uint32): HRESULT {.stdcall.}](result.vtbl[3])(result, align)  # SetTextAlignment
  if not wrap:
    discard cast[proc(s: Com, a: uint32): HRESULT {.stdcall.}](result.vtbl[5])(result, 1)  # NO_WRAP
  # character-granularity ellipsis trimming
  var sign: Com
  let makeFormat = cast[proc(s: Com, f: Com, output: ptr Com): HRESULT {.stdcall.}](dwriteFactory.vtbl[20])
  if makeFormat(dwriteFactory, result, addr sign) >= 0 and sign != nil:
    var trimming = DWriteTrimming(granularity: 1)
    discard cast[proc(s: Com, t: ptr DWriteTrimming, i: Com): HRESULT {.stdcall.}](result.vtbl[9])(result, addr trimming, sign)
    release(sign)

# ---- additions for EchoChamber -----------------------------------------------------------------
type D2DEllipse* = object
  x*, y*, rx*, ry*: float32

proc fillEllipse*(renderTarget: Com, centerX, centerY, r: float32, b: Com) =
  var ellipse = D2DEllipse(x: centerX, y: centerY, rx: r, ry: r)
  cast[proc(s: Com, ellipse: ptr D2DEllipse, b: Com) {.stdcall.}](renderTarget.vtbl[21])(renderTarget, addr ellipse, b)

proc strokeEllipse*(renderTarget: Com, centerX, centerY, r, width: float32, b: Com) =
  var ellipse = D2DEllipse(x: centerX, y: centerY, rx: r, ry: r)
  cast[proc(s: Com, ellipse: ptr D2DEllipse, b: Com, w: float32, st: pointer) {.stdcall.}](renderTarget.vtbl[20])(renderTarget, addr ellipse, b, width, nil)

proc strokeRect*(renderTarget: Com, r: D2DRect, width: float32, b: Com) =
  var roundedRect = r
  cast[proc(s: Com, r: ptr D2DRect, b: Com, w: float32, st: pointer) {.stdcall.}](renderTarget.vtbl[16])(renderTarget, addr roundedRect, b, width, nil)

proc setBrushOpacity*(brush: Com, a: float32) =
  cast[proc(s: Com, a: float32) {.stdcall.}](brush.vtbl[4])(brush, a)

proc wideStr*(s: string): seq[uint16] =
  ## UTF-8 -> UTF-16 (no terminator).
  if s.len == 0: return @[]
  let n = MultiByteToWideChar(CP_UTF8, 0, s.cstring, int32(s.len), nil, 0)
  result = newSeq[uint16](n)
  discard MultiByteToWideChar(CP_UTF8, 0, s.cstring, int32(s.len), cast[LPWSTR](addr result[0]), n)

proc drawText*(renderTarget: Com, s: string, fmt: Com, r: D2DRect, b: Com) =
  let w = wideStr(s)
  if w.len > 0: drawTextW(renderTarget, unsafeAddr w[0], uint32(w.len), fmt, r, b)

proc packPt(x, y: float32): uint64 =
  uint64(cast[uint32](x)) or (uint64(cast[uint32](y)) shl 32)

proc createTextLayout*(dwriteFactory: Com, s: string, fmt: Com, w, h: float32): Com =
  ## IDWriteFactory::CreateTextLayout (slot 18): the text shaped once, drawn many times by drawTextLayout.
  let wide = wideStr(s)
  if wide.len == 0: return nil
  let call = cast[proc(f: Com, str: ptr uint16, n: uint32, fmt: Com, mw, mh: float32, output: ptr Com): HRESULT {.stdcall.}](dwriteFactory.vtbl[18])
  if call(dwriteFactory, unsafeAddr wide[0], uint32(wide.len), fmt, w, h, addr result) < 0: result = nil

proc drawTextLayout*(renderTarget: Com, x, y: float32, layout: Com, b: Com) =
  ## ID2D1RenderTarget::DrawTextLayout (slot 28), clipped to the layout box like drawText.
  cast[proc(s: Com, origin: uint64, l: Com, b: Com, output: uint32) {.stdcall.}](renderTarget.vtbl[28])(renderTarget, packPt(x, y), layout, b, 2)

proc drawLine*(renderTarget: Com, x0, y0, x1, y1, width: float32, b: Com) =
  ## ID2D1RenderTarget::DrawLine(D2D1_POINT_2F, D2D1_POINT_2F, brush, width, style): each point is 8 bytes,
  ## which the MS x64 ABI passes by value in an integer register.
  cast[proc(s: Com, p0, p1: uint64, b: Com, w: float32, st: pointer) {.stdcall.}](renderTarget.vtbl[15])(
    renderTarget, packPt(x0, y0), packPt(x1, y1), b, width, nil)

proc fillPolygon*(renderTarget: Com, pts: openArray[float32], b: Com) =
  ## Fills the closed polygon of x,y pairs through a short-lived ID2D1PathGeometry (a handful per frame at most).
  ## Vtable slots: RenderTarget.GetFactory 3, Factory.CreatePathGeometry 10, PathGeometry.Open 17,
  ## GeometrySink.BeginFigure 5 / AddLines 6 / EndFigure 8 / Close 9, RenderTarget.FillGeometry 23.
  let n = pts.len div 2
  if n < 3: return
  var factory: Com
  cast[proc(s: Com, output: ptr Com) {.stdcall.}](renderTarget.vtbl[3])(renderTarget, addr factory)
  if factory == nil: return
  var geo, sink: Com
  if cast[proc(s: Com, output: ptr Com): HRESULT {.stdcall.}](factory.vtbl[10])(factory, addr geo) >= 0 and geo != nil:
    if cast[proc(s: Com, output: ptr Com): HRESULT {.stdcall.}](geo.vtbl[17])(geo, addr sink) >= 0 and sink != nil:
      cast[proc(s: Com, p: uint64, f: uint32) {.stdcall.}](sink.vtbl[5])(sink, packPt(pts[0], pts[1]), 0)   # FIGURE_BEGIN_FILLED
      cast[proc(s: Com, p: ptr float32, color: uint32) {.stdcall.}](sink.vtbl[6])(sink, unsafeAddr pts[2], uint32(n - 1))
      cast[proc(s: Com, f: uint32) {.stdcall.}](sink.vtbl[8])(sink, 1)                                       # FIGURE_END_CLOSED
      discard cast[proc(s: Com): HRESULT {.stdcall.}](sink.vtbl[9])(sink)
      release(sink)
      cast[proc(s: Com, g: Com, b: Com, output: Com) {.stdcall.}](renderTarget.vtbl[23])(renderTarget, geo, b, nil)
    release(geo)
  release(factory)
