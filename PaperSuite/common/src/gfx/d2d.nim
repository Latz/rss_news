## Direct2D on a plain window: ID2D1HwndRenderTarget (an ID2D1RenderTarget), no D3D swap chain needed for a
## drawer that repaints only on input. Drawing units are DIPs: the target carries the window's DPI.
##
## vtable indices (0-based, IUnknown = 0..2, ID2D1Resource::GetFactory = 3):
##   ID2D1Factory:      CreateHwndRenderTarget = 14
##   ID2D1RenderTarget: CreateSolidColorBrush = 8, DrawRectangle = 16, FillRectangle = 17,
##                      FillRoundedRectangle = 19, DrawText = 27, DrawTextLayout = 28, Clear = 47,
##                      BeginDraw = 48, EndDraw = 49, PushAxisAlignedClip = 45, PopAxisAlignedClip = 46
##   ID2D1HwndRenderTarget: Resize = 58
##   ID2D1SolidColorBrush: SetColor = 8
import std/widestrs
import com, dwrite

type
  ColorF* = object
    r*, g*, b*, a*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  Point2F* = object
    x*, y*: float32
  RoundedRectF = object
    rect: RectF
    radiusX, radiusY: float32
  PixelFormat = object
    format, alphaMode: uint32
  RenderTargetProps = object
    kind: uint32
    pixelFormat: PixelFormat
    dpiX, dpiY: float32
    usage, minLevel: uint32
  HwndRenderTargetProps = object
    hwnd: pointer
    width, height: uint32
    presentOptions: uint32

  Canvas* = ref object
    hwnd: pointer
    factory: Com
    rt: Com
    brush: Com
    dpi: float32
    widthPx, heightPx: int
    ready*: bool

const
  IidFactory = guid(0x06152247'u32, 0x6f50, 0x465a,
    [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  PresentRetainContents = 0'u32

proc d2d1CreateFactory(kind: uint32, iid: ptr ComGuid, options: pointer, factory: ptr Com): int32
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}

type
  CreateHwndRtProc = proc(self: Com, props: ptr RenderTargetProps, hprops: ptr HwndRenderTargetProps,
    rt: ptr Com): int32 {.stdcall.}
  CreateBrushProc = proc(self: Com, color: ptr ColorF, props: pointer, brush: ptr Com): int32 {.stdcall.}
  FillRectProc = proc(self: Com, rect: ptr RectF, brush: Com) {.stdcall.}
  FillRoundedProc = proc(self: Com, rr: ptr RoundedRectF, brush: Com) {.stdcall.}
  DrawRectProc = proc(self: Com, rect: ptr RectF, brush: Com, width: float32, style: pointer) {.stdcall.}
  DrawTextProc = proc(self: Com, text: ptr uint16, length: uint32, format: Com, rect: ptr RectF, brush: Com,
    options, measuring: uint32) {.stdcall.}
  DrawLayoutProc = proc(self: Com, origin: Point2F, layout: Com, brush: Com, options: uint32) {.stdcall.}
  ClearProc = proc(self: Com, color: ptr ColorF) {.stdcall.}
  BeginDrawProc = proc(self: Com) {.stdcall.}
  EndDrawProc = proc(self: Com, tag1, tag2: pointer): int32 {.stdcall.}
  PushClipProc = proc(self: Com, rect: ptr RectF, mode: uint32) {.stdcall.}
  PopClipProc = proc(self: Com) {.stdcall.}
  ResizeProc = proc(self: Com, size: ptr array[2, uint32]): int32 {.stdcall.}
  SetColorProc = proc(self: Com, color: ptr ColorF) {.stdcall.}

func rgba*(r, g, b: float32, a: float32 = 1.0): ColorF = ColorF(r: r, g: g, b: b, a: a)

func rgb8*(hex: uint32, a: float32 = 1.0): ColorF =
  ## 0xRRGGBB -> ColorF.
  ColorF(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
         b: float32(hex and 0xFF) / 255, a: a)

func rect*(l, t, r, b: float32): RectF = RectF(left: l, top: t, right: r, bottom: b)

proc createTarget(c: Canvas) =
  var props = RenderTargetProps(dpiX: c.dpi, dpiY: c.dpi)
  var hp = HwndRenderTargetProps(hwnd: c.hwnd, width: uint32(max(c.widthPx, 1)), height: uint32(max(c.heightPx, 1)),
                                 presentOptions: PresentRetainContents)
  check(cast[CreateHwndRtProc](c.factory.vtbl[14])(c.factory, addr props, addr hp, addr c.rt),
        "CreateHwndRenderTarget")
  var white = rgba(1, 1, 1)
  check(cast[CreateBrushProc](c.rt.vtbl[8])(c.rt, addr white, nil, addr c.brush), "CreateSolidColorBrush")
  c.ready = true

proc newCanvas*(hwnd: pointer, widthPx, heightPx: int, dpi: float32): Canvas =
  result = Canvas(hwnd: hwnd, widthPx: widthPx, heightPx: heightPx, dpi: dpi)
  var iid = IidFactory
  check(d2d1CreateFactory(0, addr iid, nil, addr result.factory), "D2D1CreateFactory")
  try:
    createTarget(result)
  except GfxError:
    comRelease(result.factory)
    raise

proc releaseTarget(c: Canvas) =
  c.ready = false
  comRelease(c.brush)
  comRelease(c.rt)

proc destroy*(c: Canvas) =
  releaseTarget(c)
  comRelease(c.factory)

proc recreate*(c: Canvas) =
  ## After D2DERR_RECREATE_TARGET (display change, remote session switch): rebuild the target.
  releaseTarget(c)
  createTarget(c)

proc resize*(c: Canvas, widthPx, heightPx: int, dpi: float32) =
  c.widthPx = widthPx
  c.heightPx = heightPx
  if dpi != c.dpi:
    c.dpi = dpi
    recreate(c)                    # the DPI is part of the target properties
  elif c.ready:
    var size = [uint32(max(widthPx, 1)), uint32(max(heightPx, 1))]
    check(cast[ResizeProc](c.rt.vtbl[58])(c.rt, addr size), "Resize")

func widthDip*(c: Canvas): float32 = c.widthPx.float32 * 96'f32 / c.dpi
func heightDip*(c: Canvas): float32 = c.heightPx.float32 * 96'f32 / c.dpi

proc beginDraw*(c: Canvas) = cast[BeginDrawProc](c.rt.vtbl[48])(c.rt)

proc endDraw*(c: Canvas): int32 =
  ## 0 or a HRESULT; `RecreateTarget` means: call `recreate` and draw again.
  cast[EndDrawProc](c.rt.vtbl[49])(c.rt, nil, nil)

proc clear*(c: Canvas, col: ColorF) =
  var cc = col
  cast[ClearProc](c.rt.vtbl[47])(c.rt, addr cc)

proc setColor(c: Canvas, col: ColorF) =
  var cc = col
  cast[SetColorProc](c.brush.vtbl[8])(c.brush, addr cc)

proc fillRect*(c: Canvas, r: RectF, col: ColorF) =
  c.setColor(col)
  var rr = r
  cast[FillRectProc](c.rt.vtbl[17])(c.rt, addr rr, c.brush)

proc fillRound*(c: Canvas, r: RectF, radius: float32, col: ColorF) =
  c.setColor(col)
  var rr = RoundedRectF(rect: r, radiusX: radius, radiusY: radius)
  cast[FillRoundedProc](c.rt.vtbl[19])(c.rt, addr rr, c.brush)

proc strokeRect*(c: Canvas, r: RectF, width: float32, col: ColorF) =
  c.setColor(col)
  var rr = r
  cast[DrawRectProc](c.rt.vtbl[16])(c.rt, addr rr, c.brush, width, nil)

proc drawText*(c: Canvas, text: string, format: Com, r: RectF, col: ColorF, clip = false) =
  ## `clip` = D2D1_DRAW_TEXT_OPTIONS_CLIP: text is cut at the rectangle (grid cells).
  if text.len == 0: return
  c.setColor(col)
  let w = newWideCString(text)
  var rr = r
  cast[DrawTextProc](c.rt.vtbl[27])(c.rt, wptr(w), wlen(w).uint32, format, addr rr, c.brush,
    if clip: 2 else: 0, 0)

proc drawLayout*(c: Canvas, x, y: float32, layout: Com, col: ColorF) =
  c.setColor(col)
  cast[DrawLayoutProc](c.rt.vtbl[28])(c.rt, Point2F(x: x, y: y), layout, c.brush, 0)

proc pushClip*(c: Canvas, r: RectF) =
  var rr = r
  cast[PushClipProc](c.rt.vtbl[45])(c.rt, addr rr, 1)

proc popClip*(c: Canvas) = cast[PopClipProc](c.rt.vtbl[46])(c.rt)
