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

proc D2D1CreateFactory(ft: uint32, riid: ptr GUID, opts: pointer, o: ptr Com): HRESULT
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}
proc DWriteCreateFactory(ft: uint32, riid: ptr GUID, o: ptr Com): HRESULT
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}

proc rgb*(hex: uint32, a: float32 = 1.0): D2DColor =
  D2DColor(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
           b: float32(hex and 0xFF) / 255, a: a)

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
  var p = D2DRtProps(rtype: 0, fmt: 0, alpha: (if premultiplied: 1 else: 3), dpiX: dpi, dpiY: dpi)
  var hp = D2DHwndProps(hwnd: hwnd, w: w, h: h, present: 0)
  let fn = cast[proc(s: Com, a: ptr D2DRtProps, b: ptr D2DHwndProps, o: ptr Com): HRESULT {.stdcall.}](f.vtbl[14])
  if fn(f, addr p, addr hp, addr result) < 0: result = nil

# ---- render target ---------------------------------------------------------------------------
proc createBrush*(rt: Com, c: D2DColor): Com =
  var col = c
  let fn = cast[proc(s: Com, c: ptr D2DColor, bp: pointer, o: ptr Com): HRESULT {.stdcall.}](rt.vtbl[8])
  if fn(rt, addr col, nil, addr result) < 0: result = nil

proc setColor*(brush: Com, c: D2DColor) =
  var col = c
  cast[proc(s: Com, c: ptr D2DColor) {.stdcall.}](brush.vtbl[8])(brush, addr col)

proc fillRect*(rt: Com, r: D2DRect, b: Com) =
  var rr = r
  cast[proc(s: Com, r: ptr D2DRect, b: Com) {.stdcall.}](rt.vtbl[17])(rt, addr rr, b)

proc fillRound*(rt: Com, r: D2DRect, rad: float32, b: Com) =
  var rr = D2DRoundedRect(rect: r, radiusX: rad, radiusY: rad)
  cast[proc(s: Com, r: ptr D2DRoundedRect, b: Com) {.stdcall.}](rt.vtbl[19])(rt, addr rr, b)

proc strokeRound*(rt: Com, r: D2DRect, rad, width: float32, b: Com) =
  var rr = D2DRoundedRect(rect: r, radiusX: rad, radiusY: rad)
  cast[proc(s: Com, r: ptr D2DRoundedRect, b: Com, w: float32, st: pointer) {.stdcall.}](rt.vtbl[18])(rt, addr rr, b, width, nil)

proc drawTextW*(rt: Com, s: ptr uint16, n: uint32, fmt: Com, r: D2DRect, b: Com) =
  var rr = r
  # options = CLIP (2), measuring = NATURAL (0)
  cast[proc(s: Com, str: ptr uint16, n: uint32, f: Com, r: ptr D2DRect, b: Com, o, m: uint32) {.stdcall.}](rt.vtbl[27])(rt, s, n, fmt, addr rr, b, 2, 0)

proc setTransform*(rt: Com, tx, ty: float32) =
  var m = D2DMatrix(m11: 1, m22: 1, dx: tx, dy: ty)
  cast[proc(s: Com, m: ptr D2DMatrix) {.stdcall.}](rt.vtbl[30])(rt, addr m)

proc setTextAA*(rt: Com, mode: uint32) =
  cast[proc(s: Com, m: uint32) {.stdcall.}](rt.vtbl[34])(rt, mode)

proc pushClip*(rt: Com, r: D2DRect) =
  var rr = r
  cast[proc(s: Com, r: ptr D2DRect, aa: uint32) {.stdcall.}](rt.vtbl[45])(rt, addr rr, 0)

proc popClip*(rt: Com) = cast[proc(s: Com) {.stdcall.}](rt.vtbl[46])(rt)

proc clear*(rt: Com, c: D2DColor) =
  var col = c
  cast[proc(s: Com, c: ptr D2DColor) {.stdcall.}](rt.vtbl[47])(rt, addr col)

proc beginDraw*(rt: Com) = cast[proc(s: Com) {.stdcall.}](rt.vtbl[48])(rt)

proc endDraw*(rt: Com): uint32 =
  uint32(cast[proc(s: Com, a, b: pointer): HRESULT {.stdcall.}](rt.vtbl[49])(rt, nil, nil))

proc setDpi*(rt: Com, dpi: float32) =
  cast[proc(s: Com, x, y: float32) {.stdcall.}](rt.vtbl[51])(rt, dpi, dpi)

proc resize*(rt: Com, w, h: uint32) =
  var sz = D2DSizeU(w: w, h: h)
  discard cast[proc(s: Com, z: ptr D2DSizeU): HRESULT {.stdcall.}](rt.vtbl[58])(rt, addr sz)

# ---- DirectWrite -----------------------------------------------------------------------------
proc createTextFormat*(dw: Com, family: string, size: float32, weight, align: uint32,
                       wrap: bool = true): Com =
  var wfam: array[64, uint16]
  discard MultiByteToWideChar(CP_UTF8, 0, family.cstring, int32(family.len), cast[LPWSTR](addr wfam[0]), 63)
  var loc = [uint16('e'.ord), uint16('n'.ord), uint16('-'.ord), uint16('u'.ord), uint16('s'.ord), 0'u16]
  let fn = cast[proc(s: Com, fam: ptr uint16, coll: pointer, w, style, stretch: uint32, sz: float32,
                     loc: ptr uint16, o: ptr Com): HRESULT {.stdcall.}](dw.vtbl[15])
  if fn(dw, addr wfam[0], nil, weight, 0, 5, size, addr loc[0], addr result) < 0: return nil
  discard cast[proc(s: Com, a: uint32): HRESULT {.stdcall.}](result.vtbl[3])(result, align)  # SetTextAlignment
  if not wrap:
    discard cast[proc(s: Com, a: uint32): HRESULT {.stdcall.}](result.vtbl[5])(result, 1)  # NO_WRAP
  # character-granularity ellipsis trimming
  var sign: Com
  let mk = cast[proc(s: Com, f: Com, o: ptr Com): HRESULT {.stdcall.}](dw.vtbl[20])
  if mk(dw, result, addr sign) >= 0 and sign != nil:
    var tr = DWriteTrimming(granularity: 1)
    discard cast[proc(s: Com, t: ptr DWriteTrimming, i: Com): HRESULT {.stdcall.}](result.vtbl[9])(result, addr tr, sign)
    release(sign)

# ---- additions for EchoChamber -----------------------------------------------------------------
type D2DEllipse* = object
  x*, y*, rx*, ry*: float32

proc fillEllipse*(rt: Com, cx, cy, r: float32, b: Com) =
  var e = D2DEllipse(x: cx, y: cy, rx: r, ry: r)
  cast[proc(s: Com, e: ptr D2DEllipse, b: Com) {.stdcall.}](rt.vtbl[21])(rt, addr e, b)

proc strokeEllipse*(rt: Com, cx, cy, r, width: float32, b: Com) =
  var e = D2DEllipse(x: cx, y: cy, rx: r, ry: r)
  cast[proc(s: Com, e: ptr D2DEllipse, b: Com, w: float32, st: pointer) {.stdcall.}](rt.vtbl[20])(rt, addr e, b, width, nil)

proc strokeRect*(rt: Com, r: D2DRect, width: float32, b: Com) =
  var rr = r
  cast[proc(s: Com, r: ptr D2DRect, b: Com, w: float32, st: pointer) {.stdcall.}](rt.vtbl[16])(rt, addr rr, b, width, nil)

proc setBrushOpacity*(brush: Com, a: float32) =
  cast[proc(s: Com, a: float32) {.stdcall.}](brush.vtbl[4])(brush, a)

proc wideStr*(s: string): seq[uint16] =
  ## UTF-8 -> UTF-16 (no terminator).
  if s.len == 0: return @[]
  let n = MultiByteToWideChar(CP_UTF8, 0, s.cstring, int32(s.len), nil, 0)
  result = newSeq[uint16](n)
  discard MultiByteToWideChar(CP_UTF8, 0, s.cstring, int32(s.len), cast[LPWSTR](addr result[0]), n)

proc drawText*(rt: Com, s: string, fmt: Com, r: D2DRect, b: Com) =
  let w = wideStr(s)
  if w.len > 0: drawTextW(rt, unsafeAddr w[0], uint32(w.len), fmt, r, b)

proc packPt(x, y: float32): uint64 =
  uint64(cast[uint32](x)) or (uint64(cast[uint32](y)) shl 32)

proc createTextLayout*(dw: Com, s: string, fmt: Com, w, h: float32): Com =
  ## IDWriteFactory::CreateTextLayout (slot 18): the text shaped once, drawn many times by drawTextLayout.
  let ws = wideStr(s)
  if ws.len == 0: return nil
  let fn = cast[proc(f: Com, str: ptr uint16, n: uint32, fmt: Com, mw, mh: float32, o: ptr Com): HRESULT {.stdcall.}](dw.vtbl[18])
  if fn(dw, unsafeAddr ws[0], uint32(ws.len), fmt, w, h, addr result) < 0: result = nil

proc drawTextLayout*(rt: Com, x, y: float32, layout: Com, b: Com) =
  ## ID2D1RenderTarget::DrawTextLayout (slot 28), clipped to the layout box like drawText.
  cast[proc(s: Com, origin: uint64, l: Com, b: Com, o: uint32) {.stdcall.}](rt.vtbl[28])(rt, packPt(x, y), layout, b, 2)

proc drawLine*(rt: Com, x0, y0, x1, y1, width: float32, b: Com) =
  ## ID2D1RenderTarget::DrawLine(D2D1_POINT_2F, D2D1_POINT_2F, brush, width, style): each point is 8 bytes,
  ## which the MS x64 ABI passes by value in an integer register.
  cast[proc(s: Com, p0, p1: uint64, b: Com, w: float32, st: pointer) {.stdcall.}](rt.vtbl[15])(
    rt, packPt(x0, y0), packPt(x1, y1), b, width, nil)

proc fillPolygon*(rt: Com, pts: openArray[float32], b: Com) =
  ## Fills the closed polygon of x,y pairs through a short-lived ID2D1PathGeometry (a handful per frame at most).
  ## Vtable slots: RenderTarget.GetFactory 3, Factory.CreatePathGeometry 10, PathGeometry.Open 17,
  ## GeometrySink.BeginFigure 5 / AddLines 6 / EndFigure 8 / Close 9, RenderTarget.FillGeometry 23.
  let n = pts.len div 2
  if n < 3: return
  var factory: Com
  cast[proc(s: Com, o: ptr Com) {.stdcall.}](rt.vtbl[3])(rt, addr factory)
  if factory == nil: return
  var geo, sink: Com
  if cast[proc(s: Com, o: ptr Com): HRESULT {.stdcall.}](factory.vtbl[10])(factory, addr geo) >= 0 and geo != nil:
    if cast[proc(s: Com, o: ptr Com): HRESULT {.stdcall.}](geo.vtbl[17])(geo, addr sink) >= 0 and sink != nil:
      cast[proc(s: Com, p: uint64, f: uint32) {.stdcall.}](sink.vtbl[5])(sink, packPt(pts[0], pts[1]), 0)   # FIGURE_BEGIN_FILLED
      cast[proc(s: Com, p: ptr float32, c: uint32) {.stdcall.}](sink.vtbl[6])(sink, unsafeAddr pts[2], uint32(n - 1))
      cast[proc(s: Com, f: uint32) {.stdcall.}](sink.vtbl[8])(sink, 1)                                       # FIGURE_END_CLOSED
      discard cast[proc(s: Com): HRESULT {.stdcall.}](sink.vtbl[9])(sink)
      release(sink)
      cast[proc(s: Com, g: Com, b: Com, o: Com) {.stdcall.}](rt.vtbl[23])(rt, geo, b, nil)
    release(geo)
  release(factory)
