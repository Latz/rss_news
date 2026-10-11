## Minimal hand-rolled COM vtable bindings for Direct2D, DirectWrite and WIC.
## winim has no D2D/DWrite, so every method used by Papercut is declared here.
## Vtable indices were checked against the mingw-w64 d2d1.h / dwrite.h headers.
import winim/lean
import winim/inc/objbase

type
  ComObj = object
    vtbl: ptr UncheckedArray[pointer]
  Com* = ptr ComObj

  Color* = object
    r*, g*, b*, a*: float32
  Pt* = object
    x*, y*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  SizeU = object
    w, h: uint32
  TextRange* = object
    start*, length*: uint32
  LineMetrics* = object
    length*, trailingWs*, newlineLen*: uint32
    height*, baseline*: float32
    isTrimmed*: int32
  TextMetrics* = object
    left*, top*, width*, widthWithWs*, height*, layoutWidth*, layoutHeight*: float32
    maxBidiDepth*, lineCount*: uint32

  RTProps = object
    kind: uint32
    format, alphaMode: uint32
    dpiX, dpiY: float32
    usage, minLevel: uint32
  HwndRTProps = object
    hwnd: HWND
    size: SizeU
    present: uint32

const
  IID_ID2D1Factory = GUID(Data1: 0x06152247'i32, Data2: 0x6f50, Data3: 0x465a,
    Data4: [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  IID_IDWriteFactory = GUID(Data1: 0xb859ee5a'i32, Data2: 0xd838, Data3: 0x4b5b,
    Data4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  CLSID_WICImagingFactory = GUID(Data1: 0xcacaf262'i32, Data2: 0x9370, Data3: 0x4615,
    Data4: [0xa1'u8, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a])
  IID_IWICImagingFactory = GUID(Data1: 0xec5ec8a9'i32, Data2: 0xc395, Data3: 0x4314,
    Data4: [0x9c'u8, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70])
  GUID_WICPixelFormat32bppPBGRA = GUID(Data1: 0x6fddc324'i32, Data2: 0x4e03, Data3: 0x4bfe,
    Data4: [0xb1'u8, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10])

  FontWeightNormal* = 400'u32
  FontWeightSemiBold* = 600'u32
  FontWeightBold* = 700'u32
  FontStyleNormal* = 0'u32
  FontStyleItalic* = 2'u32

proc D2D1CreateFactory(kind: uint32, riid: ptr GUID, opts: pointer, f: ptr Com): HRESULT
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}
proc DWriteCreateFactory(kind: uint32, riid: ptr GUID, f: ptr Com): HRESULT
  {.stdcall, dynlib: "dwrite.dll", importc: "DWriteCreateFactory".}
proc SHCreateMemStream(init: pointer, cb: uint32): Com
  {.stdcall, dynlib: "shlwapi.dll", importc: "SHCreateMemStream".}

template vt(o: Com, i: int): pointer = o.vtbl[i]

proc release*(o: Com) =
  if o != nil:
    discard cast[proc(t: Com): uint32 {.stdcall.}](vt(o, 2))(o)

proc color*(hex: uint32, a: float32 = 1.0): Color =
  Color(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
        b: float32(hex and 0xFF) / 255, a: a)

proc rectf*(x, y, w, h: float32): RectF = RectF(left: x, top: y, right: x + w, bottom: y + h)

# ---------------------------------------------------------------- Direct2D
proc d2dFactory*(): Com =
  var g = IID_ID2D1Factory
  if D2D1CreateFactory(0, addr g, nil, addr result) < 0: result = nil

var softwareTarget* = false      # D2D1_RENDER_TARGET_TYPE_SOFTWARE: no GPU driver, far less memory/start-up work

proc createHwndTarget*(f: Com, wnd: HWND, w, h: int): Com =
  # type 1 = SOFTWARE, 0 = DEFAULT (hardware when available)
  var rp = RTProps(kind: (if softwareTarget: 1 else: 0), dpiX: 96, dpiY: 96)   # 96 dpi => 1 DIP == 1 px
  var hp = HwndRTProps(hwnd: wnd, size: SizeU(w: uint32 w, h: uint32 h), present: 0)
  if cast[proc(t: Com, a: ptr RTProps, b: ptr HwndRTProps, o: ptr Com): HRESULT {.stdcall.}](vt(f, 14))(
      f, addr rp, addr hp, addr result) < 0: result = nil

proc resize*(rt: Com, w, h: int): HRESULT {.discardable.} =
  var s = SizeU(w: uint32 max(w, 1), h: uint32 max(h, 1))
  cast[proc(t: Com, s: ptr SizeU): HRESULT {.stdcall.}](vt(rt, 58))(rt, addr s)

proc beginDraw*(rt: Com) = cast[proc(t: Com) {.stdcall.}](vt(rt, 48))(rt)
proc endDraw*(rt: Com): HRESULT =
  cast[proc(t: Com, a, b: pointer): HRESULT {.stdcall.}](vt(rt, 49))(rt, nil, nil)
proc clear*(rt: Com, c: Color) =
  var cc = c
  cast[proc(t: Com, c: ptr Color) {.stdcall.}](vt(rt, 47))(rt, addr cc)

proc solidBrush*(rt: Com, c: Color): Com =
  var cc = c
  if cast[proc(t: Com, c: ptr Color, p: pointer, o: ptr Com): HRESULT {.stdcall.}](vt(rt, 8))(
      rt, addr cc, nil, addr result) < 0: result = nil

proc setBrushColor*(b: Com, c: Color) =
  var cc = c
  cast[proc(t: Com, c: ptr Color) {.stdcall.}](vt(b, 8))(b, addr cc)

proc setBrushOpacity*(b: Com, o: float32) =
  cast[proc(t: Com, o: float32) {.stdcall.}](vt(b, 4))(b, o)

proc fillRect*(rt: Com, r: RectF, brush: Com) =
  var rr = r
  cast[proc(t: Com, r: ptr RectF, b: Com) {.stdcall.}](vt(rt, 17))(rt, addr rr, brush)

proc drawLine*(rt: Com, x0, y0, x1, y1: float32, brush: Com, width: float32 = 1) =
  cast[proc(t: Com, a, b: Pt, br: Com, w: float32, s: pointer) {.stdcall.}](vt(rt, 15))(
    rt, Pt(x: x0, y: y0), Pt(x: x1, y: y1), brush, width, nil)

proc drawLayout*(rt: Com, x, y: float32, layout, brush: Com) =
  # options = D2D1_DRAW_TEXT_OPTIONS_NONE (0): no snapping, no clip, keeps the typeset geometry exact
  cast[proc(t: Com, o: Pt, l: Com, b: Com, opt: uint32) {.stdcall.}](vt(rt, 28))(
    rt, Pt(x: x, y: y), layout, brush, 0)

proc drawBitmap*(rt: Com, bmp: Com, dest, src: RectF, opacity: float32 = 1) =
  var d = dest
  var s = src
  # interpolation mode 1 = linear
  cast[proc(t: Com, b: Com, d: ptr RectF, o: float32, i: uint32, s: ptr RectF) {.stdcall.}](vt(rt, 26))(
    rt, bmp, addr d, opacity, 1, addr s)

proc pushClip*(rt: Com, r: RectF) =
  var rr = r
  cast[proc(t: Com, r: ptr RectF, aa: uint32) {.stdcall.}](vt(rt, 45))(rt, addr rr, 1)  # aliased
proc popClip*(rt: Com) = cast[proc(t: Com) {.stdcall.}](vt(rt, 46))(rt)

# ---------------------------------------------------------------- DirectWrite
proc dwFactory*(): Com =
  var g = IID_IDWriteFactory
  if DWriteCreateFactory(0, addr g, addr result) < 0: result = nil

proc hasFont*(f: Com, family: string): bool =
  var col: Com
  if cast[proc(t: Com, o: ptr Com, u: int32): HRESULT {.stdcall.}](vt(f, 3))(f, addr col, 0) < 0: return false
  var idx: uint32
  var exists: int32
  var w = newWideCString(family)
  discard cast[proc(t: Com, n: pointer, i: ptr uint32, e: ptr int32): HRESULT {.stdcall.}](vt(col, 5))(
    col, cast[pointer](w[0].unsafeAddr), addr idx, addr exists)
  release col
  result = exists != 0

proc textFormat*(f: Com, family: string, size: float32, weight, style: uint32): Com =
  var w = newWideCString(family)
  var loc = newWideCString("de-DE")
  if cast[proc(t: Com, fam: pointer, coll: pointer, wt, st, stretch: uint32, sz: float32,
               loc: pointer, o: ptr Com): HRESULT {.stdcall.}](vt(f, 15))(
      f, cast[pointer](w[0].unsafeAddr), nil, weight, style, 5, size,
      cast[pointer](loc[0].unsafeAddr), addr result) < 0: result = nil

proc setAlign*(fmt: Com, a: uint32) =
  discard cast[proc(t: Com, a: uint32): HRESULT {.stdcall.}](vt(fmt, 3))(fmt, a)
proc setParaAlign*(fmt: Com, a: uint32) =
  discard cast[proc(t: Com, a: uint32): HRESULT {.stdcall.}](vt(fmt, 4))(fmt, a)
proc setWrap*(fmt: Com, noWrap: bool) =
  discard cast[proc(t: Com, a: uint32): HRESULT {.stdcall.}](vt(fmt, 5))(fmt, if noWrap: 1 else: 0)
proc setLineSpacing*(fmt: Com, spacing, baseline: float32) =
  # DWRITE_LINE_SPACING_METHOD_UNIFORM = 1
  discard cast[proc(t: Com, m: uint32, s, b: float32): HRESULT {.stdcall.}](vt(fmt, 10))(fmt, 1, spacing, baseline)

proc textLayout*(f: Com, text: ptr uint16, len: int, fmt: Com, w, h: float32): Com =
  if cast[proc(t: Com, s: pointer, n: uint32, fm: Com, w, h: float32, o: ptr Com): HRESULT {.stdcall.}](vt(f, 18))(
      f, text, uint32 len, fmt, w, h, addr result) < 0: result = nil

proc setMaxWidth*(l: Com, w: float32) =
  discard cast[proc(t: Com, w: float32): HRESULT {.stdcall.}](vt(l, 28))(l, w)
proc setMaxHeight*(l: Com, h: float32) =
  discard cast[proc(t: Com, h: float32): HRESULT {.stdcall.}](vt(l, 29))(l, h)
proc setFontWeight*(l: Com, weight: uint32, start, length: int) =
  discard cast[proc(t: Com, w: uint32, r: TextRange): HRESULT {.stdcall.}](vt(l, 32))(
    l, weight, TextRange(start: uint32 start, length: uint32 length))

proc metrics*(l: Com): TextMetrics =
  discard cast[proc(t: Com, m: ptr TextMetrics): HRESULT {.stdcall.}](vt(l, 60))(l, addr result)

proc lineMetrics*(l: Com): seq[LineMetrics] =
  let m = metrics(l)
  result = newSeq[LineMetrics](int m.lineCount)
  if m.lineCount == 0: return
  var actual: uint32
  discard cast[proc(t: Com, p: ptr LineMetrics, n: uint32, a: ptr uint32): HRESULT {.stdcall.}](vt(l, 59))(
    l, addr result[0], m.lineCount, addr actual)
  result.setLen int actual

# ---------------------------------------------------------------- WIC image decode
var wicFactory: Com

proc wic(): Com =
  if wicFactory == nil:
    var g1 = CLSID_WICImagingFactory
    var g2 = IID_IWICImagingFactory
    if CoCreateInstance(addr g1, nil, CLSCTX_INPROC_SERVER, addr g2, cast[ptr pointer](addr wicFactory)) < 0:
      wicFactory = nil
  wicFactory

proc decodeBitmap*(rt: Com, data: string, maxW: int): tuple[bmp: Com, w, h: int] =
  ## JPEG/PNG/GIF bytes -> D2D bitmap, downscaled to <= maxW wide (keeps memory low).
  result = (nil, 0, 0)
  let wf = wic()
  if wf == nil or data.len == 0: return
  let strm = SHCreateMemStream(unsafeAddr data[0], uint32 data.len)
  if strm == nil: return
  var dec, frame, scaler, conv: Com
  defer:
    release conv; release scaler; release frame; release dec; release strm
  if cast[proc(t: Com, s: Com, v: pointer, o: uint32, d: ptr Com): HRESULT {.stdcall.}](vt(wf, 4))(
      wf, strm, nil, 0, addr dec) < 0: return
  if cast[proc(t: Com, i: uint32, f: ptr Com): HRESULT {.stdcall.}](vt(dec, 13))(dec, 0, addr frame) < 0: return
  var w, h: uint32
  discard cast[proc(t: Com, w, h: ptr uint32): HRESULT {.stdcall.}](vt(frame, 3))(frame, addr w, addr h)
  if w == 0 or h == 0: return
  var src = frame
  var ow = int w
  var oh = int h
  if ow > maxW:
    oh = max(1, int(float(h) * float(maxW) / float(w)))
    ow = maxW
    if cast[proc(t: Com, o: ptr Com): HRESULT {.stdcall.}](vt(wf, 11))(wf, addr scaler) < 0: return
    if cast[proc(t: Com, s: Com, w, h: uint32, m: uint32): HRESULT {.stdcall.}](vt(scaler, 8))(
        scaler, frame, uint32 ow, uint32 oh, 3) < 0: return   # Fant
    src = scaler
  if cast[proc(t: Com, o: ptr Com): HRESULT {.stdcall.}](vt(wf, 10))(wf, addr conv) < 0: return
  var pf = GUID_WICPixelFormat32bppPBGRA
  if cast[proc(t: Com, s: Com, f: ptr GUID, d: uint32, p: pointer, a: float64, tr: uint32): HRESULT {.stdcall.}](vt(conv, 8))(
      conv, src, addr pf, 0, nil, 0.0, 0) < 0: return
  var bmp: Com
  if cast[proc(t: Com, s: Com, p: pointer, o: ptr Com): HRESULT {.stdcall.}](vt(rt, 5))(
      rt, conv, nil, addr bmp) < 0: return
  result = (bmp, ow, oh)

# ---------------------------------------------------------------- raw bitmaps / paper grain
type
  BitmapProps = object
    format, alphaMode: uint32
    dpiX, dpiY: float32
  BitmapBrushProps = object
    extX, extY, interp: uint32

proc rawBitmap*(rt: Com, w, h: int, bgraPremul: pointer): Com =
  ## 32bpp premultiplied BGRA pixels -> D2D bitmap.
  var bp = BitmapProps(format: 87, alphaMode: 1, dpiX: 96, dpiY: 96)   # B8G8R8A8_UNORM, premultiplied
  if cast[proc(t: Com, s: SizeU, d: pointer, pitch: uint32, p: ptr BitmapProps, o: ptr Com): HRESULT {.stdcall.}](vt(rt, 4))(
      rt, SizeU(w: uint32 w, h: uint32 h), bgraPremul, uint32(w * 4), addr bp, addr result) < 0: result = nil

proc tiledBrush*(rt: Com, bmp: Com): Com =
  var p = BitmapBrushProps(extX: 1, extY: 1, interp: 0)    # WRAP, nearest
  if cast[proc(t: Com, b: Com, p: ptr BitmapBrushProps, bp: pointer, o: ptr Com): HRESULT {.stdcall.}](vt(rt, 7))(
      rt, bmp, addr p, nil, addr result) < 0: result = nil

# ---------------------------------------------------------------- hit testing (hyphen placement)
type HitMetrics = object
  textPos, length: uint32
  left, top, width, height: float32
  bidi: uint32
  isText, isTrimmed: int32

proc caretPos*(l: Com, textPos: int, trailing: bool): Pt =
  ## Layout-relative position of a character edge (used to hang hyphens at line ends).
  var hm: HitMetrics
  discard cast[proc(t: Com, p: uint32, tr: int32, x, y: ptr float32, m: ptr HitMetrics): HRESULT {.stdcall.}](vt(l, 65))(
    l, uint32 textPos, (if trailing: 1 else: 0), addr result.x, addr result.y, addr hm)
  result.y = hm.top

# ---------------------------------------------------------------- image size (thread-safe, no globals)
proc imageSize*(data: string): tuple[w, h: int] =
  ## Pixel size of JPEG/PNG/GIF bytes via WIC; (0,0) if undecodable. Caller thread must be COM-initialised.
  result = (0, 0)
  {.cast(gcsafe).}:
    if data.len == 0: return
    var g1 = CLSID_WICImagingFactory
    var g2 = IID_IWICImagingFactory
    var wf: Com
    if CoCreateInstance(addr g1, nil, CLSCTX_INPROC_SERVER, addr g2, cast[ptr pointer](addr wf)) < 0: return
    let strm = SHCreateMemStream(unsafeAddr data[0], uint32 data.len)
    var dec, frame: Com
    defer:
      release frame; release dec; release strm; release wf
    if strm == nil: return
    if cast[proc(t: Com, s: Com, v: pointer, o: uint32, d: ptr Com): HRESULT {.stdcall.}](vt(wf, 4))(
        wf, strm, nil, 0, addr dec) < 0: return
    if cast[proc(t: Com, i: uint32, f: ptr Com): HRESULT {.stdcall.}](vt(dec, 13))(dec, 0, addr frame) < 0: return
    var w, h: uint32
    discard cast[proc(t: Com, w, h: ptr uint32): HRESULT {.stdcall.}](vt(frame, 3))(frame, addr w, addr h)
    result = (int w, int h)

# ---------------------------------------------------------------- thread-safe pixel decode
proc decodePixels*(data: string, maxW: int): tuple[pix: string, w, h: int] =
  ## JPEG/PNG/GIF bytes -> premultiplied BGRA pixels, downscaled to <= maxW wide. No globals: safe on any
  ## COM-initialised thread, so page images can be decoded off the UI thread.
  result = ("", 0, 0)
  if data.len == 0: return
  {.cast(gcsafe).}:
    var g1 = CLSID_WICImagingFactory
    var g2 = IID_IWICImagingFactory
    var wf: Com
    if CoCreateInstance(addr g1, nil, CLSCTX_INPROC_SERVER, addr g2, cast[ptr pointer](addr wf)) < 0: return
    let strm = SHCreateMemStream(unsafeAddr data[0], uint32 data.len)
    var dec, frame, scaler, conv: Com
    defer:
      release conv; release scaler; release frame; release dec; release strm; release wf
    if strm == nil: return
    if cast[proc(t: Com, s: Com, v: pointer, o: uint32, d: ptr Com): HRESULT {.stdcall.}](vt(wf, 4))(
        wf, strm, nil, 0, addr dec) < 0: return
    if cast[proc(t: Com, i: uint32, f: ptr Com): HRESULT {.stdcall.}](vt(dec, 13))(dec, 0, addr frame) < 0: return
    var w, h: uint32
    discard cast[proc(t: Com, w, h: ptr uint32): HRESULT {.stdcall.}](vt(frame, 3))(frame, addr w, addr h)
    if w == 0 or h == 0: return
    var src = frame
    var ow = int w
    var oh = int h
    if ow > maxW:
      oh = max(1, int(float(h) * float(maxW) / float(w)))
      ow = maxW
      if cast[proc(t: Com, o: ptr Com): HRESULT {.stdcall.}](vt(wf, 11))(wf, addr scaler) < 0: return
      if cast[proc(t: Com, s: Com, w, h: uint32, m: uint32): HRESULT {.stdcall.}](vt(scaler, 8))(
          scaler, frame, uint32 ow, uint32 oh, 3) < 0: return
      src = scaler
    if cast[proc(t: Com, o: ptr Com): HRESULT {.stdcall.}](vt(wf, 10))(wf, addr conv) < 0: return
    var pf = GUID_WICPixelFormat32bppPBGRA
    if cast[proc(t: Com, s: Com, f: ptr GUID, d: uint32, p: pointer, a: float64, tr: uint32): HRESULT {.stdcall.}](vt(conv, 8))(
        conv, src, addr pf, 0, nil, 0.0, 0) < 0: return
    var buf = newString(ow * oh * 4)
    # IWICBitmapSource::CopyPixels(prc, stride, size, buffer)
    if cast[proc(t: Com, rc: pointer, stride: uint32, size: uint32, b: pointer): HRESULT {.stdcall.}](vt(conv, 7))(
        conv, nil, uint32(ow * 4), uint32(buf.len), addr buf[0]) < 0: return
    result = (buf, ow, oh)
