## Direct2D-Bindings: Factory, DeviceContext auf DXGI-Swapchain, Zeichenprimitive.
##
## Eigene FFI-Bindings ueber vtable-Indizes (winim liefert kein Direct2D).
## Indizes (0-basiert, inkl. IUnknown 0..2):
##   ID2D1Factory1::CreateDevice = 17, ID2D1Device::CreateDeviceContext = 4,
##   ID2D1RenderTarget: CreateSolidColorBrush = 8, FillRectangle = 17,
##     FillEllipse = 21, DrawText = 27, DrawTextLayout = 28, SetTransform = 30,
##     SetTextAntialiasMode = 34, Clear = 47, BeginDraw = 48, EndDraw = 49,
##   ID2D1DeviceContext: CreateBitmapFromDxgiSurface = 62, SetTarget = 74,
##   ID2D1SolidColorBrush::SetColor = 8.
import std/[math, widestrs]
import com, d3d, dwrite

type
  ColorF* = object
    r*, g*, b*, a*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  Matrix3x2* = object
    m11*, m12*, m21*, m22*, dx*, dy*: float32
  Point2F* = object
    x*, y*: float32
  EllipseF = object
    x, y, rx, ry: float32
  BitmapProps1 = object
    format, alphaMode: uint32
    dpiX, dpiY: float32
    options: uint32
    colorContext: pointer

  Gfx* = ref object
    ## Grafikkontext: D3D-Device/Swapchain, D2D-DeviceContext, Standard-Brush.
    hwnd: pointer
    widthPx*, heightPx*: int
    dpi*: float32
    d3d: D3d
    factory: Com
    d2dDevice: Com
    dc*: Com
    target: Com
    brush: Com
    drawCalls*: int  ## Zeichenaufrufe des laufenden Frames
    glow: array[12, Com]  ## Glow-Brushes je Farbton-Bucket
    epochCounter: int
    ready*: bool     ## false, solange das Geraet verloren und noch nicht neu aufgebaut ist

const
  IidFactory1 = guid(0xbb12d362'u32, 0xdaee, 0x4b9a,
    [0xaa'u8, 0x1d, 0x14, 0xba, 0x40, 0x1c, 0xfa, 0x1f])
  FormatB8G8R8A8 = 87'u32
  AlphaPremultiplied = 1'u32
  BitmapTargetNoDraw = 3'u32  # TARGET | CANNOT_DRAW
  TextAaGrayscale = 2'u32

proc d2d1CreateFactory(kind: uint32, iid: ptr ComGuid, options: pointer,
    factory: ptr Com): int32
    {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}

type
  CreateDeviceProc = proc(self: Com, dxgiDevice: Com, device: ptr Com): int32 {.stdcall.}
  CreateDcProc = proc(self: Com, options: uint32, dc: ptr Com): int32 {.stdcall.}
  CreateBrushProc = proc(self: Com, color: ptr ColorF, props: pointer,
    brush: ptr Com): int32 {.stdcall.}
  CreateBitmapFromSurfaceProc = proc(self: Com, surface: Com,
    props: ptr BitmapProps1, bitmap: ptr Com): int32 {.stdcall.}
  SetTargetProc = proc(self: Com, image: Com) {.stdcall.}
  FillRectProc = proc(self: Com, rect: ptr RectF, brush: Com) {.stdcall.}
  FillEllipseProc = proc(self: Com, e: ptr EllipseF, brush: Com) {.stdcall.}
  DrawTextProc = proc(self: Com, text: ptr uint16, length: uint32, format: Com,
    rect: ptr RectF, brush: Com, options, measuring: uint32) {.stdcall.}
  DrawLayoutProc = proc(self: Com, origin: Point2F, layout: Com, brush: Com,
    options: uint32) {.stdcall.}
  SetTransformProc = proc(self: Com, m: ptr Matrix3x2) {.stdcall.}
  SetUintProc = proc(self: Com, v: uint32) {.stdcall.}
  ClearProc = proc(self: Com, color: ptr ColorF) {.stdcall.}
  BeginDrawProc = proc(self: Com) {.stdcall.}
  EndDrawProc = proc(self: Com, tag1, tag2: pointer): int32 {.stdcall.}
  SetColorProc = proc(self: Com, color: ptr ColorF) {.stdcall.}

func rgba*(red, gfx, blue: float32, alpha: float32 = 1.0): ColorF =
  ColorF(r: red, g: gfx, b: blue, a: alpha)

const IdentityMatrix* = Matrix3x2(m11: 1, m22: 1)

func dipWidth*(gfx: Gfx): float32 = gfx.widthPx.float32 * 96.0'f32 / gfx.dpi
  ## Breite des Zeichenbereichs in DIPs.

func dipHeight*(gfx: Gfx): float32 = gfx.heightPx.float32 * 96.0'f32 / gfx.dpi
  ## Hoehe des Zeichenbereichs in DIPs.

proc createTarget(gfx: Gfx) =
  ## (Neu-)Aufbau der Ziel-Bitmap aus dem Backbuffer.
  var surface = backBufferSurface(gfx.d3d)
  var props = BitmapProps1(format: FormatB8G8R8A8, alphaMode: AlphaPremultiplied,
    dpiX: gfx.dpi, dpiY: gfx.dpi, options: BitmapTargetNoDraw)
  let status = cast[CreateBitmapFromSurfaceProc](gfx.dc.vtbl[62])(gfx.dc, surface,
    addr props, addr gfx.target)
  comRelease(surface)
  check(status, "CreateBitmapFromDxgiSurface")
  cast[SetTargetProc](gfx.dc.vtbl[74])(gfx.dc, gfx.target)
  cast[SetUintProc](gfx.dc.vtbl[34])(gfx.dc, TextAaGrayscale)

proc releaseDeviceResources(gfx: Gfx) =
  gfx.ready = false
  if not gfx.dc.isNil:
    cast[SetTargetProc](gfx.dc.vtbl[74])(gfx.dc, nil)
  comRelease(gfx.target)
  for i in 0 ..< gfx.glow.len: comRelease(gfx.glow[i])
  comRelease(gfx.brush)
  comRelease(gfx.dc)
  comRelease(gfx.d2dDevice)
  destroy(gfx.d3d)

proc createGlowBrushes(gfx: Gfx)

proc createDeviceResources(gfx: Gfx) =
  gfx.d3d = createD3d(gfx.hwnd, gfx.widthPx, gfx.heightPx)
  check(cast[CreateDeviceProc](gfx.factory.vtbl[17])(gfx.factory, gfx.d3d.dxgiDevice,
    addr gfx.d2dDevice), "ID2D1Factory1::CreateDevice")
  check(cast[CreateDcProc](gfx.d2dDevice.vtbl[4])(gfx.d2dDevice, 0, addr gfx.dc),
    "CreateDeviceContext")
  var white = rgba(1, 1, 1)
  check(cast[CreateBrushProc](gfx.dc.vtbl[8])(gfx.dc, addr white, nil, addr gfx.brush),
    "CreateSolidColorBrush")
  createGlowBrushes(gfx)
  createTarget(gfx)
  gfx.ready = true

proc newGfx*(hwnd: pointer, widthPx, heightPx: int, dpi: float32): Gfx =
  ## Initialisiert Direct2D samt D3D-Swapchain fuer das Fenster `hwnd`.
  result = Gfx(hwnd: hwnd, widthPx: widthPx, heightPx: heightPx, dpi: dpi)
  var iid = IidFactory1
  check(d2d1CreateFactory(0, addr iid, nil, addr result.factory), "D2D1CreateFactory")
  try:
    createDeviceResources(result)
  except GfxError:
    releaseDeviceResources(result)
    comRelease(result.factory)
    raise

proc destroy*(gfx: Gfx) =
  ## Gibt alle Direct2D/D3D-Ressourcen frei.
  releaseDeviceResources(gfx)
  comRelease(gfx.factory)

proc recreate*(gfx: Gfx) =
  ## Baut nach Geraeteverlust (D2DERR_RECREATE_TARGET, DXGI_ERROR_DEVICE_REMOVED)
  ## alle geraeteabhaengigen Ressourcen neu auf.
  inc gfx.epochCounter
  releaseDeviceResources(gfx)
  createDeviceResources(gfx)

proc resize*(gfx: Gfx, widthPx, heightPx: int, dpi: float32) =
  ## Passt Swapchain und Ziel-Bitmap an eine neue Groesse/DPI an.
  if widthPx <= 0 or heightPx <= 0: return
  gfx.widthPx = widthPx
  gfx.heightPx = heightPx
  gfx.dpi = dpi
  inc gfx.epochCounter
  if not gfx.ready: return  # Geraet verloren: Groesse merken, Neuaufbau nutzt sie
  cast[SetTargetProc](gfx.dc.vtbl[74])(gfx.dc, nil)
  comRelease(gfx.target)
  let status = resizeBuffers(gfx.d3d, widthPx, heightPx)
  if status < 0:
    recreate(gfx)
    return
  createTarget(gfx)

proc beginDraw*(gfx: Gfx) =
  gfx.drawCalls = 0
  cast[BeginDrawProc](gfx.dc.vtbl[48])(gfx.dc)

proc endDraw*(gfx: Gfx): int32 =
  ## Beendet das Zeichnen; liefert das HRESULT (RecreateTarget beachten).
  cast[EndDrawProc](gfx.dc.vtbl[49])(gfx.dc, nil, nil)

proc present*(gfx: Gfx): int32 =
  ## Zeigt den Frame an (VSync); liefert das HRESULT.
  present(gfx.d3d, 1)

proc clear*(gfx: Gfx, color: ColorF) =
  var col = color
  cast[ClearProc](gfx.dc.vtbl[47])(gfx.dc, addr col)

proc setColor*(gfx: Gfx, color: ColorF) =
  ## Setzt Farbe (inkl. Alpha) des gemeinsamen Brushes.
  var col = color
  cast[SetColorProc](gfx.brush.vtbl[8])(gfx.brush, addr col)

proc setTransform*(gfx: Gfx, matrix: Matrix3x2) =
  var matrixCopy = matrix
  cast[SetTransformProc](gfx.dc.vtbl[30])(gfx.dc, addr matrixCopy)

proc fillRect*(gfx: Gfx, rect: RectF) =
  var rounded = rect
  cast[FillRectProc](gfx.dc.vtbl[17])(gfx.dc, addr rounded, gfx.brush)
  inc gfx.drawCalls

proc fillEllipse*(gfx: Gfx, x, y, radiusX, radiusY: float32) =
  var ellipse = EllipseF(x: x, y: y, rx: radiusX, ry: radiusY)
  cast[FillEllipseProc](gfx.dc.vtbl[21])(gfx.dc, addr ellipse, gfx.brush)
  inc gfx.drawCalls

proc drawText*(gfx: Gfx, text: string, format: Com, rect: RectF) =
  ## Zeichnet Text ohne Cache (nur fuer HUD/Debug; Labels nutzen `drawLayout`).
  let w = newWideCString(text)
  var rounded = rect
  cast[DrawTextProc](gfx.dc.vtbl[27])(gfx.dc, wptr(w), wlen(w).uint32, format,
    addr rounded, gfx.brush, 0, 0)
  inc gfx.drawCalls

proc drawLayout*(gfx: Gfx, x, y: float32, layout: Com) =
  ## Zeichnet ein gecachtes `IDWriteTextLayout`.
  cast[DrawLayoutProc](gfx.dc.vtbl[28])(gfx.dc, Point2F(x: x, y: y), layout,
    gfx.brush, 0)
  inc gfx.drawCalls

# --- Pfad-Geometrien (Faeden) und Hilfsfunktionen -----------------------------

type
  BezierSegment = object
    p1, p2, p3: Point2F

  PathBuilder* = object
    ## Baut eine `ID2D1PathGeometry` aus offenen Bezier-Figuren.
    geometry: Com
    sink: Com

  OpenProc = proc(self: Com, sink: ptr Com): int32 {.stdcall.}
  CreatePathProc = proc(self: Com, geometry: ptr Com): int32 {.stdcall.}
  BeginFigureProc = proc(self: Com, start: Point2F, figureBegin: uint32) {.stdcall.}
  AddBezierProc = proc(self: Com, seg: ptr BezierSegment) {.stdcall.}
  EndFigureProc = proc(self: Com, figureEnd: uint32) {.stdcall.}
  CloseProc = proc(self: Com): int32 {.stdcall.}
  DrawGeometryProc = proc(self: Com, geometry: Com, brush: Com, width: float32,
    style: pointer) {.stdcall.}

proc newPath*(gfx: Gfx): PathBuilder =
  ## Beginnt eine neue Pfadgeometrie (ID2D1Factory::CreatePathGeometry = 10,
  ## ID2D1PathGeometry::Open = 17).
  check(cast[CreatePathProc](gfx.factory.vtbl[10])(gfx.factory, addr result.geometry),
    "CreatePathGeometry")
  check(cast[OpenProc](result.geometry.vtbl[17])(result.geometry, addr result.sink),
    "ID2D1PathGeometry::Open")

proc beginFigure*(path: PathBuilder, x, y: float32) =
  ## Startet eine offene Figur (ID2D1GeometrySink::BeginFigure = 5).
  cast[BeginFigureProc](path.sink.vtbl[5])(path.sink, Point2F(x: x, y: y), 1)

proc bezierTo*(path: PathBuilder, c1x, c1y, c2x, c2y, x, y: float32) =
  ## Kubische Bezier-Kurve (ID2D1GeometrySink::AddBezier = 11).
  var seg = BezierSegment(p1: Point2F(x: c1x, y: c1y), p2: Point2F(x: c2x, y: c2y),
    p3: Point2F(x: x, y: y))
  cast[AddBezierProc](path.sink.vtbl[11])(path.sink, addr seg)

proc endFigure*(path: PathBuilder) =
  ## Beendet die Figur offen (EndFigure = 8).
  cast[EndFigureProc](path.sink.vtbl[8])(path.sink, 0)

proc finish*(path: var PathBuilder): Com =
  ## Schliesst den Sink (Close = 9) und liefert die Geometrie (Aufrufer gibt frei).
  let status = cast[CloseProc](path.sink.vtbl[9])(path.sink)
  comRelease(path.sink)
  if status < 0:
    comRelease(path.geometry)
    check(status, "GeometrySink::Close")
  result = path.geometry
  path.geometry = nil

proc drawGeometry*(gfx: Gfx, geometry: Com, width: float32) =
  ## Zeichnet die Kontur einer Geometrie (ID2D1RenderTarget::DrawGeometry = 22).
  cast[DrawGeometryProc](gfx.dc.vtbl[22])(gfx.dc, geometry, gfx.brush, width, nil)
  inc gfx.drawCalls

func hsv*(h, saturation, value: float32, alpha: float32 = 1.0): ColorF =
  ## HSV (h in 0..1) nach RGB.
  let sector = (h - floor(h)) * 6.0'f32
  let i = sector.int
  let fraction = sector - i.float32
  let path = value * (1 - saturation)
  let second = value * (1 - saturation * fraction)
  let third = value * (1 - saturation * (1 - fraction))
  case i mod 6
  of 0: rgba(value, third, path, alpha)
  of 1: rgba(second, value, path, alpha)
  of 2: rgba(path, value, third, alpha)
  of 3: rgba(path, second, value, alpha)
  of 4: rgba(third, path, value, alpha)
  else: rgba(value, path, second, alpha)

# --- Radial-Gradient-Glow fuer Fruchtkoerper ---------------------------------

type
  GradientStop = object
    position: float32
    color: ColorF
  RadialBrushProps = object
    center, originOffset: Point2F
    radiusX, radiusY: float32
  CreateStopsProc = proc(self: Com, stops: ptr GradientStop, count, gamma, extend: uint32,
    collection: ptr Com): int32 {.stdcall.}
  CreateRadialBrushProc = proc(self: Com, props: ptr RadialBrushProps, brushProps: pointer,
    stops: Com, brush: ptr Com): int32 {.stdcall.}
  SetOpacityProc = proc(self: Com, opacity: float32) {.stdcall.}
  SetCenterProc = proc(self: Com, center: Point2F) {.stdcall.}
  SetRadiusProc = proc(self: Com, r: float32) {.stdcall.}

const GlowBuckets* = 12  ## Anzahl vorberechneter Glow-Farbtoene

proc createGlowBrushes(gfx: Gfx) =
  ## Je Farbton-Bucket ein Radial-Gradient-Brush (Mitte hell, aussen transparent).
  ## RenderTarget::CreateGradientStopCollection = 9, CreateRadialGradientBrush = 11;
  ## Brush: SetOpacity = 4, RadialGradientBrush: SetCenter = 8, SetRadiusX/Y = 10/11.
  for i in 0 ..< GlowBuckets:
    let h = (i.float32 + 0.5'f32) / GlowBuckets.float32
    var stops = [
      GradientStop(position: 0.0'f32, color: hsv(h, 0.40'f32, 1.0'f32, 0.80'f32)),
      GradientStop(position: 0.30'f32, color: hsv(h, 0.55'f32, 1.0'f32, 0.32'f32)),
      GradientStop(position: 0.65'f32, color: hsv(h, 0.65'f32, 0.95'f32, 0.09'f32)),
      GradientStop(position: 1.0'f32, color: hsv(h, 0.70'f32, 0.90'f32, 0.0'f32))]
    var collection: Com
    check(cast[CreateStopsProc](gfx.dc.vtbl[9])(gfx.dc, addr stops[0], 4, 0, 0,
      addr collection), "CreateGradientStopCollection")
    var props = RadialBrushProps(radiusX: 1, radiusY: 1)
    let status = cast[CreateRadialBrushProc](gfx.dc.vtbl[11])(gfx.dc, addr props, nil,
      collection, addr gfx.glow[i])
    comRelease(collection)
    check(status, "CreateRadialGradientBrush")

proc fillGlow*(gfx: Gfx, bucket: int, cx, cy, radius, opacity: float32) =
  ## Zeichnet einen weichen Glow (Radial-Gradient) um (cx, cy).
  let bucketColor = gfx.glow[bucket mod GlowBuckets]
  cast[SetCenterProc](bucketColor.vtbl[8])(bucketColor, Point2F(x: cx, y: cy))
  cast[SetRadiusProc](bucketColor.vtbl[10])(bucketColor, radius)
  cast[SetRadiusProc](bucketColor.vtbl[11])(bucketColor, radius)
  cast[SetOpacityProc](bucketColor.vtbl[4])(bucketColor, opacity)
  var ellipse = EllipseF(x: cx, y: cy, rx: radius, ry: radius)
  cast[FillEllipseProc](gfx.dc.vtbl[21])(gfx.dc, addr ellipse, bucketColor)
  inc gfx.drawCalls

# --- Clipping und Rahmen (UI-Panels) ------------------------------------------

type
  PushClipProc = proc(self: Com, rect: ptr RectF, mode: uint32) {.stdcall.}
  PopClipProc = proc(self: Com) {.stdcall.}
  DrawRectProc = proc(self: Com, rect: ptr RectF, brush: Com, width: float32,
    style: pointer) {.stdcall.}

proc pushClip*(gfx: Gfx, rect: RectF) =
  ## Begrenzt das Zeichnen auf `r` (PushAxisAlignedClip = 45, aliased).
  var rounded = rect
  cast[PushClipProc](gfx.dc.vtbl[45])(gfx.dc, addr rounded, 1)

proc popClip*(gfx: Gfx) =
  ## Hebt das letzte `pushClip` auf (PopAxisAlignedClip = 46).
  cast[PopClipProc](gfx.dc.vtbl[46])(gfx.dc)

proc strokeRect*(gfx: Gfx, rect: RectF, width: float32 = 1.0) =
  ## Zeichnet einen Rechteckrahmen (DrawRectangle = 16).
  var rounded = rect
  cast[DrawRectProc](gfx.dc.vtbl[16])(gfx.dc, addr rounded, gfx.brush, width, nil)
  inc gfx.drawCalls

# --- Offscreen-Bitmaps (Cache fuer statische Ebenen) ---------------------------

type
  SizeU = object
    width, height: uint32
  CreateBitmapProc = proc(self: Com, size: SizeU, data: pointer, pitch: uint32,
    props: ptr BitmapProps1, bitmap: ptr Com): int32 {.stdcall.}
  DrawBitmapProc = proc(self: Com, bitmap: Com, dest: ptr RectF, opacity: float32,
    mode: uint32, source: pointer) {.stdcall.}

proc epoch*(gfx: Gfx): int = gfx.epochCounter
  ## Zaehler, der bei Resize/Geraetewechsel steigt: gecachte Bitmaps sind dann ungueltig.

proc createOffscreen*(gfx: Gfx): Com =
  ## Legt eine Render-Target-Bitmap in Fenstergroesse an
  ## (ID2D1DeviceContext::CreateBitmap = 57). Aufrufer gibt frei.
  var props = BitmapProps1(format: FormatB8G8R8A8, alphaMode: AlphaPremultiplied,
    dpiX: gfx.dpi, dpiY: gfx.dpi, options: 1)  # D2D1_BITMAP_OPTIONS_TARGET
  check(cast[CreateBitmapProc](gfx.dc.vtbl[57])(gfx.dc,
    SizeU(width: gfx.widthPx.uint32, height: gfx.heightPx.uint32), nil, 0, addr props,
    addr result), "CreateBitmap (Offscreen)")

proc beginOffscreen*(gfx: Gfx, bitmap: Com) =
  ## Leitet das Zeichnen in `bitmap` um (eigenes BeginDraw/EndDraw-Paar; darf nicht
  ## innerhalb des Haupt-Frames stehen).
  cast[SetTargetProc](gfx.dc.vtbl[74])(gfx.dc, bitmap)
  beginDraw(gfx)

proc endOffscreen*(gfx: Gfx): int32 =
  ## Beendet das Offscreen-Zeichnen und stellt den Backbuffer als Ziel wieder her.
  result = endDraw(gfx)
  cast[SetTargetProc](gfx.dc.vtbl[74])(gfx.dc, gfx.target)

proc drawOffscreen*(gfx: Gfx, bitmap: Com) =
  ## Blittet eine Offscreen-Bitmap deckungsgleich ueber den ganzen Bereich
  ## (ID2D1RenderTarget::DrawBitmap = 26, lineare Interpolation).
  var dest = RectF(left: 0, top: 0, right: gfx.dipWidth, bottom: gfx.dipHeight)
  cast[DrawBitmapProc](gfx.dc.vtbl[26])(gfx.dc, bitmap, addr dest, 1.0, 1, nil)
  inc gfx.drawCalls
