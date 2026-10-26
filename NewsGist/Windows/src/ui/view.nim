## Direct2D/DirectWrite view of NewsGist (wingpu: D3D11 + D2D device context + DirectComposition swapchain).
## Geometry is in pixels (the bitmap is 96 dpi, so 1 DIP = 1 px); sizes are multiplied by the DPI scale.
## Layout: article list on the left, article text on the right, compression slider along the bottom.
import std/unicode
import winim/lean
import wingpu
import newsgist/[controls, pruner]

type
  Brush = enum bBg, bPanel, bText, bMuted, bAccent, bTrack, bSel, bLine, bThumb
  Font = enum fRowTitle, fRowSub, fHead, fBody, fPct, fLabel

  Row* = object
    title*, sub*: string

  ViewModel* = object
    rows*: seq[Row]
    selected*, firstRow*: int
    headline*, byline*, body*: string
    ratio*: float
    bodyScroll*: float32
    barInfo*: string            ## right side of the slider bar ("12 of 40 sentences")
    contentH*, viewH*: float32  ## out: set by draw, used to clamp the scroll

  Geom* = object
    listW*, barH*, rowH*: float32
    trackL*, trackR*, trackY*: float32
    width*, height*: float32

const FontFamily = "Segoe UI"

var
  gpu: Gpu
  hwndView: HWND
  scale* = 1.0'f32
  dark = false
  fonts: array[Font, ComP]
  pxW = 1'i32
  pxH = 1'i32

proc palette(dark: bool): array[Brush, ColorF] =
  if dark:
    [bBg: rgbColor(0x181A1F), bPanel: rgbColor(0x20232A), bText: rgbColor(0xE6E8EC),
     bMuted: rgbColor(0x8D93A0), bAccent: rgbColor(0x4C9AFF), bTrack: rgbColor(0x3A3F4B),
     bSel: rgbColor(0x2D3340), bLine: rgbColor(0x2C303A), bThumb: rgbColor(0xF2F4F8)]
  else:
    [bBg: rgbColor(0xFFFFFF), bPanel: rgbColor(0xF3F4F6), bText: rgbColor(0x1B1E24),
     bMuted: rgbColor(0x6B7280), bAccent: rgbColor(0x1F6FEB), bTrack: rgbColor(0xD2D6DD),
     bSel: rgbColor(0xDDE6F5), bLine: rgbColor(0xE2E5EA), bThumb: rgbColor(0xFFFFFF)]

proc toUtf16Z(text: string): seq[uint16] =
  for rune in text.runes:
    let codepoint = rune.int
    if codepoint >= 0x10000:
      let offset = codepoint - 0x10000
      result.add uint16(0xD800 + (offset shr 10))
      result.add uint16(0xDC00 + (offset and 0x3FF))
    else:
      result.add uint16(codepoint)
  result.add 0

proc releaseFonts() =
  for font in fonts.mitems:
    if font != nil: release(font)

proc makeFonts() =
  releaseFonts()
  let dpiScale = scale
  fonts[fRowTitle] = createFormat(FontFamily, true, 14 * dpiScale, false)
  fonts[fRowSub] = createFormat(FontFamily, false, 12 * dpiScale, false)
  fonts[fHead] = createFormat(FontFamily, true, 24 * dpiScale, false, wrap = true)
  fonts[fBody] = createFormat(FontFamily, false, 17 * dpiScale, false, wrap = true)
  fonts[fPct] = createFormat(FontFamily, true, 22 * dpiScale, false)
  fonts[fLabel] = createFormat(FontFamily, false, 13 * dpiScale, false)

proc geom*(): Geom =
  let dpiScale = scale
  result.width = pxW.float32
  result.height = pxH.float32
  result.listW = min(300 * dpiScale, result.width * 0.4)
  result.barH = 68 * dpiScale
  result.rowH = 52 * dpiScale
  result.trackL = 150 * dpiScale
  result.trackR = max(result.trackL + 100 * dpiScale, result.width - 250 * dpiScale)
  result.trackY = result.height - result.barH / 2

proc rowsVisible*(): int = max(1, int((geom().height - geom().barH) / geom().rowH))

proc rowAt*(x, y: float32): int =
  ## Row index (relative to the first visible row) under the pointer, or -1.
  let geometry = geom()
  if x < 0 or x >= geometry.listW or y < 0 or y >= geometry.height - geometry.barH: -1
  else: int(y / geometry.rowH)

proc inBar*(y: float32): bool = y >= geom().height - geom().barH
proc inList*(x, y: float32): bool = x < geom().listW and y < geom().height - geom().barH

proc initView*(hwnd: HWND, dpiScale: float32, useDark: bool): bool =
  hwndView = hwnd
  scale = dpiScale
  dark = useDark
  makeFonts()
  var rect: RECT
  GetClientRect(hwnd, addr rect)
  pxW = max(1, rect.right)
  pxH = max(1, rect.bottom)
  initGpu(gpu, hwnd, pxW, pxH, palette(dark))

proc resizeView*(w, h: int) =
  pxW = int32(max(1, w))
  pxH = int32(max(1, h))

proc setDpiScale*(dpiScale: float32) =
  scale = dpiScale
  makeFonts()

proc setDark*(darkMode: bool) =
  dark = darkMode
  if gpu.deviceContext != nil: discard setBrushColors(gpu, palette(dark))

proc fillBox(left, top, right, bottom: float32, brush: Brush, radius = 0'f32) =
  if radius > 0: fillRoundedRect(gpu.deviceContext, left, top, right, bottom, radius, gpu.brushes[ord brush])
  else: fillRect(gpu.deviceContext, left, top, right, bottom, gpu.brushes[ord brush])

proc drawText(font: Font, s: string, x, y, w, h: float32, brush: Brush): float32 =
  ## Draws wrapped/clipped text; returns the laid-out height.
  var layout = createLayout(fonts[font], toUtf16Z(s), w, h)
  if layout == nil: return 0
  result = metrics(layout).height
  drawLayout(gpu.deviceContext, x, y, layout, gpu.brushes[ord brush])
  release(layout)

proc drawFrame(viewModel: var ViewModel) =
  let geometry = geom()
  let dpiScale = scale
  let deviceContext = gpu.deviceContext
  clear(deviceContext, palette(dark)[bBg])

  # article list
  fillBox(0, 0, geometry.listW, geometry.height - geometry.barH, bPanel)
  pushClip(deviceContext, 0, 0, geometry.listW, geometry.height - geometry.barH)
  var y = 0'f32
  var i = viewModel.firstRow
  while i < viewModel.rows.len and y < geometry.height - geometry.barH:
    if i == viewModel.selected: fillBox(0, y, geometry.listW, y + geometry.rowH, bSel)
    discard drawText(fRowTitle, viewModel.rows[i].title, 14 * dpiScale, y + 6 * dpiScale, geometry.listW - 28 * dpiScale, 22 * dpiScale,
                     if i == viewModel.selected: bText else: bText)
    discard drawText(fRowSub, viewModel.rows[i].sub, 14 * dpiScale, y + 28 * dpiScale, geometry.listW - 28 * dpiScale, 18 * dpiScale, bMuted)
    fillBox(0, y + geometry.rowH - 1, geometry.listW, y + geometry.rowH, bLine)
    y += geometry.rowH
    inc i
  popClip(deviceContext)
  fillBox(geometry.listW - 1, 0, geometry.listW, geometry.height - geometry.barH, bLine)

  # article text
  let textLeft = geometry.listW + 1
  let pad = 32 * dpiScale
  let textWidth = max(50 * dpiScale, geometry.width - textLeft - 2 * pad)
  viewModel.viewH = geometry.height - geometry.barH
  pushClip(deviceContext, textLeft, 0, geometry.width, geometry.height - geometry.barH)
  var ty = 28 * dpiScale - viewModel.bodyScroll
  if viewModel.headline.len > 0:
    ty += drawText(fHead, viewModel.headline, textLeft + pad, ty, textWidth, 4000, bText) + 6 * dpiScale
  if viewModel.byline.len > 0:
    ty += drawText(fLabel, viewModel.byline, textLeft + pad, ty, textWidth, 24 * dpiScale, bMuted) + 14 * dpiScale
  ty += drawText(fBody, viewModel.body, textLeft + pad, ty, textWidth, 100000, bText)
  viewModel.contentH = ty + viewModel.bodyScroll + 28 * dpiScale
  popClip(deviceContext)

  # slider bar
  fillBox(0, geometry.height - geometry.barH, geometry.width, geometry.height, bPanel)
  fillBox(0, geometry.height - geometry.barH, geometry.width, geometry.height - geometry.barH + 1, bLine)
  discard drawText(fLabel, "Compression", 20 * dpiScale, geometry.trackY - 10 * dpiScale, 120 * dpiScale, 20 * dpiScale, bMuted)
  let tx = thumbX(viewModel.ratio, geometry.trackL, geometry.trackR)
  fillBox(geometry.trackL, geometry.trackY - 3 * dpiScale, geometry.trackR, geometry.trackY + 3 * dpiScale, bTrack, 3 * dpiScale)
  fillBox(geometry.trackL, geometry.trackY - 3 * dpiScale, tx, geometry.trackY + 3 * dpiScale, bAccent, 3 * dpiScale)
  let thumbStartX = thumbX(PruneThreshold, geometry.trackL, geometry.trackR)     # clause stripping starts here
  fillBox(thumbStartX - dpiScale, geometry.trackY - 9 * dpiScale, thumbStartX + dpiScale, geometry.trackY - 5 * dpiScale, bMuted)
  fillEllipse(deviceContext, tx, geometry.trackY, 9 * dpiScale, 9 * dpiScale, gpu.brushes[ord bThumb])
  strokeEllipse(deviceContext, tx, geometry.trackY, 9 * dpiScale, 9 * dpiScale, gpu.brushes[ord bAccent], 2 * dpiScale)
  discard drawText(fLabel, "100%", geometry.trackL - 4 * dpiScale, geometry.trackY + 12 * dpiScale, 60 * dpiScale, 18 * dpiScale, bMuted)
  discard drawText(fLabel, "10%", geometry.trackR - 22 * dpiScale, geometry.trackY + 12 * dpiScale, 60 * dpiScale, 18 * dpiScale, bMuted)
  discard drawText(fPct, $percent(viewModel.ratio) & "%", geometry.trackR + 22 * dpiScale, geometry.trackY - 16 * dpiScale, 80 * dpiScale, 32 * dpiScale, bText)
  discard drawText(fLabel, viewModel.barInfo, geometry.trackR + 100 * dpiScale, geometry.trackY - 10 * dpiScale, 140 * dpiScale, 20 * dpiScale, bMuted)

proc renderView*(viewModel: var ViewModel): bool =
  ## One frame. False when the device was lost; the next call rebuilds it.
  if gpu.deviceContext == nil:
    if not initGpu(gpu, hwndView, pxW, pxH, palette(dark)): return false
  if not resizeGpu(gpu, pxW, pxH):
    releaseGpu(gpu)
    return false
  beginFrame(gpu)
  drawFrame(viewModel)
  if endDrawFrame(gpu) < 0:
    releaseGpu(gpu)
    return false
  if presentFrame(gpu) < 0:
    releaseGpu(gpu)
    return false
  true

proc shutdownView*() =
  releaseFonts()
  releaseGpu(gpu)
