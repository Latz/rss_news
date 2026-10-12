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

func rgba*(r, g, b: float32, a: float32 = 1.0): ColorF =
  ColorF(r: r, g: g, b: b, a: a)

const IdentityMatrix* = Matrix3x2(m11: 1, m22: 1)

func dipWidth*(g: Gfx): float32 = g.widthPx.float32 * 96.0'f32 / g.dpi
  ## Breite des Zeichenbereichs in DIPs.

func dipHeight*(g: Gfx): float32 = g.heightPx.float32 * 96.0'f32 / g.dpi
  ## Hoehe des Zeichenbereichs in DIPs.

proc createTarget(g: Gfx) =
  ## (Neu-)Aufbau der Ziel-Bitmap aus dem Backbuffer.
  var surface = backBufferSurface(g.d3d)
  var props = BitmapProps1(format: FormatB8G8R8A8, alphaMode: AlphaPremultiplied,
    dpiX: g.dpi, dpiY: g.dpi, options: BitmapTargetNoDraw)
  let hr = cast[CreateBitmapFromSurfaceProc](g.dc.vtbl[62])(g.dc, surface,
    addr props, addr g.target)
  comRelease(surface)
  check(hr, "CreateBitmapFromDxgiSurface")
  cast[SetTargetProc](g.dc.vtbl[74])(g.dc, g.target)
  cast[SetUintProc](g.dc.vtbl[34])(g.dc, TextAaGrayscale)

proc releaseDeviceResources(g: Gfx) =
  g.ready = false
  if not g.dc.isNil:
    cast[SetTargetProc](g.dc.vtbl[74])(g.dc, nil)
  comRelease(g.target)
  for i in 0 ..< g.glow.len: comRelease(g.glow[i])
  comRelease(g.brush)
  comRelease(g.dc)
  comRelease(g.d2dDevice)
  destroy(g.d3d)

proc createGlowBrushes(g: Gfx)

proc createDeviceResources(g: Gfx) =
  g.d3d = createD3d(g.hwnd, g.widthPx, g.heightPx)
  check(cast[CreateDeviceProc](g.factory.vtbl[17])(g.factory, g.d3d.dxgiDevice,
    addr g.d2dDevice), "ID2D1Factory1::CreateDevice")
  check(cast[CreateDcProc](g.d2dDevice.vtbl[4])(g.d2dDevice, 0, addr g.dc),
    "CreateDeviceContext")
  var white = rgba(1, 1, 1)
  check(cast[CreateBrushProc](g.dc.vtbl[8])(g.dc, addr white, nil, addr g.brush),
    "CreateSolidColorBrush")
  createGlowBrushes(g)
  createTarget(g)
  g.ready = true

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

proc destroy*(g: Gfx) =
  ## Gibt alle Direct2D/D3D-Ressourcen frei.
  releaseDeviceResources(g)
  comRelease(g.factory)

proc recreate*(g: Gfx) =
  ## Baut nach Geraeteverlust (D2DERR_RECREATE_TARGET, DXGI_ERROR_DEVICE_REMOVED)
  ## alle geraeteabhaengigen Ressourcen neu auf.
  inc g.epochCounter
  releaseDeviceResources(g)
  createDeviceResources(g)

proc resize*(g: Gfx, widthPx, heightPx: int, dpi: float32) =
  ## Passt Swapchain und Ziel-Bitmap an eine neue Groesse/DPI an.
  if widthPx <= 0 or heightPx <= 0: return
  g.widthPx = widthPx
  g.heightPx = heightPx
  g.dpi = dpi
  inc g.epochCounter
  if not g.ready: return  # Geraet verloren: Groesse merken, Neuaufbau nutzt sie
  cast[SetTargetProc](g.dc.vtbl[74])(g.dc, nil)
  comRelease(g.target)
  let hr = resizeBuffers(g.d3d, widthPx, heightPx)
  if hr < 0:
    recreate(g)
    return
  createTarget(g)

proc beginDraw*(g: Gfx) =
  g.drawCalls = 0
  cast[BeginDrawProc](g.dc.vtbl[48])(g.dc)

proc endDraw*(g: Gfx): int32 =
  ## Beendet das Zeichnen; liefert das HRESULT (RecreateTarget beachten).
  cast[EndDrawProc](g.dc.vtbl[49])(g.dc, nil, nil)

proc present*(g: Gfx): int32 =
  ## Zeigt den Frame an (VSync); liefert das HRESULT.
  present(g.d3d, 1)

proc clear*(g: Gfx, c: ColorF) =
  var col = c
  cast[ClearProc](g.dc.vtbl[47])(g.dc, addr col)

proc setColor*(g: Gfx, c: ColorF) =
  ## Setzt Farbe (inkl. Alpha) des gemeinsamen Brushes.
  var col = c
  cast[SetColorProc](g.brush.vtbl[8])(g.brush, addr col)

proc setTransform*(g: Gfx, m: Matrix3x2) =
  var mm = m
  cast[SetTransformProc](g.dc.vtbl[30])(g.dc, addr mm)

proc fillRect*(g: Gfx, r: RectF) =
  var rr = r
  cast[FillRectProc](g.dc.vtbl[17])(g.dc, addr rr, g.brush)
  inc g.drawCalls

proc fillEllipse*(g: Gfx, x, y, rx, ry: float32) =
  var e = EllipseF(x: x, y: y, rx: rx, ry: ry)
  cast[FillEllipseProc](g.dc.vtbl[21])(g.dc, addr e, g.brush)
  inc g.drawCalls

proc drawText*(g: Gfx, text: string, format: Com, r: RectF) =
  ## Zeichnet Text ohne Cache (nur fuer HUD/Debug; Labels nutzen `drawLayout`).
  let w = newWideCString(text)
  var rr = r
  cast[DrawTextProc](g.dc.vtbl[27])(g.dc, wptr(w), wlen(w).uint32, format,
    addr rr, g.brush, 0, 0)
  inc g.drawCalls

proc drawLayout*(g: Gfx, x, y: float32, layout: Com) =
  ## Zeichnet ein gecachtes `IDWriteTextLayout`.
  cast[DrawLayoutProc](g.dc.vtbl[28])(g.dc, Point2F(x: x, y: y), layout,
    g.brush, 0)
  inc g.drawCalls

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

proc newPath*(g: Gfx): PathBuilder =
  ## Beginnt eine neue Pfadgeometrie (ID2D1Factory::CreatePathGeometry = 10,
  ## ID2D1PathGeometry::Open = 17).
  check(cast[CreatePathProc](g.factory.vtbl[10])(g.factory, addr result.geometry),
    "CreatePathGeometry")
  check(cast[OpenProc](result.geometry.vtbl[17])(result.geometry, addr result.sink),
    "ID2D1PathGeometry::Open")

proc beginFigure*(p: PathBuilder, x, y: float32) =
  ## Startet eine offene Figur (ID2D1GeometrySink::BeginFigure = 5).
  cast[BeginFigureProc](p.sink.vtbl[5])(p.sink, Point2F(x: x, y: y), 1)

proc bezierTo*(p: PathBuilder, c1x, c1y, c2x, c2y, x, y: float32) =
  ## Kubische Bezier-Kurve (ID2D1GeometrySink::AddBezier = 11).
  var seg = BezierSegment(p1: Point2F(x: c1x, y: c1y), p2: Point2F(x: c2x, y: c2y),
    p3: Point2F(x: x, y: y))
  cast[AddBezierProc](p.sink.vtbl[11])(p.sink, addr seg)

proc endFigure*(p: PathBuilder) =
  ## Beendet die Figur offen (EndFigure = 8).
  cast[EndFigureProc](p.sink.vtbl[8])(p.sink, 0)

proc finish*(p: var PathBuilder): Com =
  ## Schliesst den Sink (Close = 9) und liefert die Geometrie (Aufrufer gibt frei).
  let hr = cast[CloseProc](p.sink.vtbl[9])(p.sink)
  comRelease(p.sink)
  if hr < 0:
    comRelease(p.geometry)
    check(hr, "GeometrySink::Close")
  result = p.geometry
  p.geometry = nil

proc drawGeometry*(g: Gfx, geometry: Com, width: float32) =
  ## Zeichnet die Kontur einer Geometrie (ID2D1RenderTarget::DrawGeometry = 22).
  cast[DrawGeometryProc](g.dc.vtbl[22])(g.dc, geometry, g.brush, width, nil)
  inc g.drawCalls

func hsv*(h, s, v: float32, a: float32 = 1.0): ColorF =
  ## HSV (h in 0..1) nach RGB.
  let hh = (h - floor(h)) * 6.0'f32
  let i = hh.int
  let f = hh - i.float32
  let p = v * (1 - s)
  let q = v * (1 - s * f)
  let t = v * (1 - s * (1 - f))
  case i mod 6
  of 0: rgba(v, t, p, a)
  of 1: rgba(q, v, p, a)
  of 2: rgba(p, v, t, a)
  of 3: rgba(p, q, v, a)
  of 4: rgba(t, p, v, a)
  else: rgba(v, p, q, a)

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

proc createGlowBrushes(g: Gfx) =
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
    check(cast[CreateStopsProc](g.dc.vtbl[9])(g.dc, addr stops[0], 4, 0, 0,
      addr collection), "CreateGradientStopCollection")
    var props = RadialBrushProps(radiusX: 1, radiusY: 1)
    let hr = cast[CreateRadialBrushProc](g.dc.vtbl[11])(g.dc, addr props, nil,
      collection, addr g.glow[i])
    comRelease(collection)
    check(hr, "CreateRadialGradientBrush")

proc fillGlow*(g: Gfx, bucket: int, cx, cy, radius, opacity: float32) =
  ## Zeichnet einen weichen Glow (Radial-Gradient) um (cx, cy).
  let b = g.glow[bucket mod GlowBuckets]
  cast[SetCenterProc](b.vtbl[8])(b, Point2F(x: cx, y: cy))
  cast[SetRadiusProc](b.vtbl[10])(b, radius)
  cast[SetRadiusProc](b.vtbl[11])(b, radius)
  cast[SetOpacityProc](b.vtbl[4])(b, opacity)
  var e = EllipseF(x: cx, y: cy, rx: radius, ry: radius)
  cast[FillEllipseProc](g.dc.vtbl[21])(g.dc, addr e, b)
  inc g.drawCalls

# --- Clipping und Rahmen (UI-Panels) ------------------------------------------

type
  PushClipProc = proc(self: Com, rect: ptr RectF, mode: uint32) {.stdcall.}
  PopClipProc = proc(self: Com) {.stdcall.}
  DrawRectProc = proc(self: Com, rect: ptr RectF, brush: Com, width: float32,
    style: pointer) {.stdcall.}

proc pushClip*(g: Gfx, r: RectF) =
  ## Begrenzt das Zeichnen auf `r` (PushAxisAlignedClip = 45, aliased).
  var rr = r
  cast[PushClipProc](g.dc.vtbl[45])(g.dc, addr rr, 1)

proc popClip*(g: Gfx) =
  ## Hebt das letzte `pushClip` auf (PopAxisAlignedClip = 46).
  cast[PopClipProc](g.dc.vtbl[46])(g.dc)

proc strokeRect*(g: Gfx, r: RectF, width: float32 = 1.0) =
  ## Zeichnet einen Rechteckrahmen (DrawRectangle = 16).
  var rr = r
  cast[DrawRectProc](g.dc.vtbl[16])(g.dc, addr rr, g.brush, width, nil)
  inc g.drawCalls

# --- Offscreen-Bitmaps (Cache fuer statische Ebenen) ---------------------------

type
  SizeU = object
    width, height: uint32
  CreateBitmapProc = proc(self: Com, size: SizeU, data: pointer, pitch: uint32,
    props: ptr BitmapProps1, bitmap: ptr Com): int32 {.stdcall.}
  DrawBitmapProc = proc(self: Com, bitmap: Com, dest: ptr RectF, opacity: float32,
    mode: uint32, source: pointer) {.stdcall.}

proc epoch*(g: Gfx): int = g.epochCounter
  ## Zaehler, der bei Resize/Geraetewechsel steigt: gecachte Bitmaps sind dann ungueltig.

proc createOffscreen*(g: Gfx): Com =
  ## Legt eine Render-Target-Bitmap in Fenstergroesse an
  ## (ID2D1DeviceContext::CreateBitmap = 57). Aufrufer gibt frei.
  var props = BitmapProps1(format: FormatB8G8R8A8, alphaMode: AlphaPremultiplied,
    dpiX: g.dpi, dpiY: g.dpi, options: 1)  # D2D1_BITMAP_OPTIONS_TARGET
  check(cast[CreateBitmapProc](g.dc.vtbl[57])(g.dc,
    SizeU(width: g.widthPx.uint32, height: g.heightPx.uint32), nil, 0, addr props,
    addr result), "CreateBitmap (Offscreen)")

proc beginOffscreen*(g: Gfx, bitmap: Com) =
  ## Leitet das Zeichnen in `bitmap` um (eigenes BeginDraw/EndDraw-Paar; darf nicht
  ## innerhalb des Haupt-Frames stehen).
  cast[SetTargetProc](g.dc.vtbl[74])(g.dc, bitmap)
  beginDraw(g)

proc endOffscreen*(g: Gfx): int32 =
  ## Beendet das Offscreen-Zeichnen und stellt den Backbuffer als Ziel wieder her.
  result = endDraw(g)
  cast[SetTargetProc](g.dc.vtbl[74])(g.dc, g.target)

proc drawOffscreen*(g: Gfx, bitmap: Com) =
  ## Blittet eine Offscreen-Bitmap deckungsgleich ueber den ganzen Bereich
  ## (ID2D1RenderTarget::DrawBitmap = 26, lineare Interpolation).
  var dest = RectF(left: 0, top: 0, right: g.dipWidth, bottom: g.dipHeight)
  cast[DrawBitmapProc](g.dc.vtbl[26])(g.dc, bitmap, addr dest, 1.0, 1, nil)
  inc g.drawCalls
