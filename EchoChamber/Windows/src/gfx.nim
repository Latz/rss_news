## Direct2D/DirectWrite drawing for common/src/app.nim: the immediate-mode primitives it calls, the fonts and the
## render target of the window. The window code creates the factories/fonts and the first target.
import winim/lean
import d2d except rgb, rect
import uitypes, platform, glass

var
  d2dF*, dwF*, rt, brush, iconBmp: Com
  fonts*: array[FontId, Com]
  gScale* = 1'f32
  gGlass* = false              ## the target has an alpha channel (blur-behind active)
  wbuf: array[2048, uint16]

proc toD(color: Color): D2DColor = D2DColor(r: color.r, g: color.g, b: color.b, a: color.a)
proc toR(box: Box): D2DRect = D2DRect(left: box.left, top: box.top, right: box.right, bottom: box.bottom)

proc releaseTarget*() =
  release(iconBmp); iconBmp = nil     # device resources go with the target
  release(brush); brush = nil
  release(rt); rt = nil

proc createTarget*(): bool =
  var rect: RECT
  GetClientRect(gHwnd, addr rect)
  rt = createHwndRenderTarget(d2dF, gHwnd, uint32(max(1, rect.right)), uint32(max(1, rect.bottom)), 96 * gScale, gGlass)
  if rt == nil: return false
  setTextAA(rt, 1)   # ClearType is unreliable on alpha targets; grayscale text everywhere
  brush = createBrush(rt, d2d.rgb(0xFFFFFF))
  true

proc gfxResize*(pxW, pxH: int) =
  if rt != nil: rt.resize(uint32(max(1, pxW)), uint32(max(1, pxH)))
proc gfxSetDpi*() =
  if rt != nil: rt.setDpi(96 * gScale)

proc setGlass*(enabled: bool): bool =
  ## Blur-behind on/off; the alpha mode of a render target is fixed at creation, so the target is rebuilt.
  ## True if the DWM accepted blur-behind.
  gGlass = enableBlurBehind(gHwnd, enabled) and enabled
  releaseTarget()
  gGlass

proc beginFrame*(background: Color): bool =
  if rt == nil and not createTarget(): return false
  rt.beginDraw()
  rt.clear(toD(background))
  true

proc endFrame*(): bool =
  ## False: the target was lost (device reset); it is recreated by the next frame.
  if rt.endDraw() == D2DERR_RECREATE_TARGET:
    releaseTarget()
    return false
  true

proc drawText*(text: string, font: FontId, box: Box, color: Color) =
  if text.len == 0: return
  let n = MultiByteToWideChar(CP_UTF8, 0, text.cstring, int32(text.len), cast[LPWSTR](addr wbuf[0]), 2047)
  if n <= 0: return
  brush.setColor(toD(color))
  drawTextW(rt, addr wbuf[0], uint32(n), fonts[font], toR(box), brush)

proc fill*(box: Box, rad: float32, color: Color) =
  brush.setColor(toD(color))
  if rad > 0: rt.fillRound(toR(box), rad, brush) else: rt.fillRect(toR(box), brush)

proc stroke*(box: Box, rad, width: float32, color: Color) =
  brush.setColor(toD(color))
  rt.strokeRound(toR(box), rad, width, brush)

proc fillCircle*(cx, cy, box: float32, color: Color) =
  brush.setColor(toD(color))
  rt.fillEllipse(cx, cy, box, brush)

proc strokeCircle*(cx, cy, box, width: float32, color: Color) =
  brush.setColor(toD(color))
  rt.strokeEllipse(cx, cy, box, width, brush)

proc line*(x0, y0, x1, y1, width: float32, color: Color) =
  brush.setColor(toD(color))
  rt.drawLine(x0, y0, x1, y1, width, brush)

proc pushClip*(box: Box) = rt.pushClip(toR(box))
proc popClip*() = rt.popClip()

proc drawBgra*(data: string, size: int, dest: Box) =
  ## Premultiplied BGRA pixels (size x size); the bitmap is a device resource, rebuilt with the target.
  if iconBmp == nil: iconBmp = createBitmap(rt, size, size, unsafeAddr data[0])
  if iconBmp != nil: rt.drawBitmap(iconBmp, toR(dest))

proc initFonts*() {.thread.} =
  ## DirectWrite's first factory creation enumerates system fonts (~100 ms); the window code runs this on a thread while
  ## the main thread creates the Direct2D target. Only raw COM pointers are shared.
  {.cast(gcsafe).}:
    dwF = createDWriteFactory()
    if dwF == nil: return
    fonts[fTitle] = dwF.createTextFormat("Segoe UI", 13, weightSemiBold, alignLeading)
    fonts[fBody] = dwF.createTextFormat("Segoe UI", 12, weightRegular, alignLeading)
    fonts[fSmall] = dwF.createTextFormat("Segoe UI", 11.5, weightRegular, alignLeading)
    fonts[fAxisL] = dwF.createTextFormat("Segoe UI", 11, weightRegular, alignLeading, false)
    fonts[fTitleC] = dwF.createTextFormat("Segoe UI", 13, weightSemiBold, alignCenter)
    fonts[fAxisC] = dwF.createTextFormat("Segoe UI", 11, weightRegular, alignCenter, false)
    fonts[fAxisR] = dwF.createTextFormat("Segoe UI", 11, weightRegular, alignTrailing, false)
    fonts[fQuad] = dwF.createTextFormat("Segoe UI", 11, weightSemiBold, alignLeading, false)
    fonts[fBig] = dwF.createTextFormat("Segoe UI", 28, weightSemiBold, alignLeading, false)
    fonts[fHead] = dwF.createTextFormat("Segoe UI", 18, weightSemiBold, alignLeading, false)
    fonts[fRow] = dwF.createTextFormat("Segoe UI", 13, weightSemiBold, alignLeading, false)
    fonts[fRowN] = dwF.createTextFormat("Segoe UI", 13, weightRegular, alignLeading, false)
