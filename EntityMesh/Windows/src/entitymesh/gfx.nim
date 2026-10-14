## Direct2D/DirectWrite drawing for common/src/entitymesh/app.nim: the immediate-mode primitives it calls, the fonts and
## the render target of the window (wingpu: D3D11 + Direct2D device context + DirectComposition swapchain). The window
## code calls `gfxInit` once and `gfxResize` / `gfxResume` / `gfxSetDpi` when the window changes.
import winim/lean
import d2d except rgb, rect
from wingpu import nil
import entitymesh/[uitypes, platform, glass]

var
  gpu: wingpu.Gpu
  dwF: Com
  rt, br: Com
  fonts: array[FontId, Com]
  pxW, pxH = 1'i32                   # client size in pixels
  occluded = false                   # the last Present found the window hidden: do not spin the paint loop

proc toD(c: Color): D2DColor = D2DColor(r: c.r, g: c.g, b: c.b, a: c.a)
proc toR(r: Box): D2DRect = D2DRect(left: r.left, top: r.top, right: r.right, bottom: r.bottom)

proc gfxInit*(): bool =
  ## DirectWrite and the fonts; false when DirectWrite is missing.
  dwF = createDWriteFactory()
  if dwF == nil: return false
  fonts[fTitle] = createTextFormat(dwF, "Segoe UI", 16, weightSemiBold, alignLeading, false)
  fonts[fHead] = createTextFormat(dwF, "Segoe UI", 13, weightSemiBold, alignLeading, false)
  fonts[fBody] = createTextFormat(dwF, "Segoe UI", 12.5, weightRegular, alignLeading)
  fonts[fSmall] = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignLeading, false)
  fonts[fLabel] = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignCenter, false)
  fonts[fLabelB] = createTextFormat(dwF, "Segoe UI", 12.5, weightSemiBold, alignCenter, false)
  fonts[fRight] = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignTrailing, false)
  true

proc releaseTarget() =
  wingpu.releaseGpu(gpu)
  rt = nil
  br = nil

proc createTarget*(): bool =
  var rc: RECT
  GetClientRect(gHwnd, addr rc)
  pxW = max(1, rc.right)
  pxH = max(1, rc.bottom)
  if not wingpu.initGpu(gpu, gHwnd, pxW, pxH, [wingpu.rgbColor(0xFFFFFF)]): return false
  # the device context has the vtable of a render target: the d2d.nim drawing procs work on it unchanged
  rt = cast[Com](gpu.deviceContext)
  br = cast[Com](gpu.brushes[0])
  setDpi(rt, 96 * gScale)
  setTextAA(rt, 1)
  true

proc gfxResize*(w, h: int) =
  ## The client size in pixels.
  pxW = int32(w)
  pxH = int32(h)
  occluded = false

proc gfxResume*() = occluded = false

proc gfxSetDpi*() =
  if rt != nil: setDpi(rt, 96 * gScale)

proc frameOccluded*(): bool = occluded

proc setGlass*(on: bool): bool =
  ## Blur-behind on/off; true if the DWM accepted it.
  enableBlurBehind(gHwnd, on)

proc beginFrame*(bg: Color): bool =
  if rt == nil and not createTarget(): return false
  if not wingpu.resizeGpu(gpu, pxW, pxH):
    releaseTarget()
    requestRedraw()
    return false
  setDpi(rt, 96 * gScale)
  wingpu.beginFrame(gpu)
  clear(rt, toD(bg))
  true

proc endFrame*(): bool =
  ## False: the device was lost or the target must be rebuilt; it is recreated by the next frame.
  let hr = wingpu.endDrawFrame(gpu)
  if hr < 0:
    releaseTarget()
    return false
  let ph = wingpu.presentFrame(gpu)                   # paced to the display
  occluded = ph == wingpu.Occluded
  if ph < 0:
    releaseTarget()
    return false
  true

proc fill*(r: Box, rad: float32, c: Color) =
  br.setColor(toD(c))
  if rad > 0: fillRound(rt, toR(r), rad, br) else: fillRect(rt, toR(r), br)

proc stroke*(r: Box, rad, width: float32, c: Color) =
  br.setColor(toD(c))
  strokeRound(rt, toR(r), rad, width, br)

proc fillCircle*(cx, cy, r: float32, c: Color) =
  br.setColor(toD(c))
  fillEllipse(rt, cx, cy, r, br)

proc strokeCircle*(cx, cy, r, width: float32, c: Color) =
  br.setColor(toD(c))
  strokeEllipse(rt, cx, cy, r, width, br)

proc line*(x0, y0, x1, y1, width: float32, c: Color) =
  br.setColor(toD(c))
  drawLine(rt, x0, y0, x1, y1, width, br)

proc lines*(pts: openArray[float32], width: float32, c: Color) =
  ## Many segments (x0, y0, x1, y1 each) of one width and colour.
  br.setColor(toD(c))
  for k in 0 ..< pts.len div 4: drawLine(rt, pts[4 * k], pts[4 * k + 1], pts[4 * k + 2], pts[4 * k + 3], width, br)

proc fillPolygon*(pts: openArray[float32], c: Color) =
  ## Closed polygon of x,y pairs.
  br.setColor(toD(c))
  d2d.fillPolygon(rt, pts, br)

proc drawText*(s: string, font: FontId, r: Box, c: Color) =
  br.setColor(toD(c))
  d2d.drawText(rt, s, fonts[font], toR(r), br)
