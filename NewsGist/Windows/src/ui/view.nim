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

proc toUtf16Z(s: string): seq[uint16] =
  for r in s.runes:
    let c = r.int
    if c >= 0x10000:
      let v = c - 0x10000
      result.add uint16(0xD800 + (v shr 10))
      result.add uint16(0xDC00 + (v and 0x3FF))
    else:
      result.add uint16(c)
  result.add 0

proc releaseFonts() =
  for f in fonts.mitems:
    if f != nil: release(f)

proc makeFonts() =
  releaseFonts()
  let s = scale
  fonts[fRowTitle] = createFormat(FontFamily, true, 14 * s, false)
  fonts[fRowSub] = createFormat(FontFamily, false, 12 * s, false)
  fonts[fHead] = createFormat(FontFamily, true, 24 * s, false, wrap = true)
  fonts[fBody] = createFormat(FontFamily, false, 17 * s, false, wrap = true)
  fonts[fPct] = createFormat(FontFamily, true, 22 * s, false)
  fonts[fLabel] = createFormat(FontFamily, false, 13 * s, false)

proc geom*(): Geom =
  let s = scale
  result.width = pxW.float32
  result.height = pxH.float32
  result.listW = min(300 * s, result.width * 0.4)
  result.barH = 68 * s
  result.rowH = 52 * s
  result.trackL = 150 * s
  result.trackR = max(result.trackL + 100 * s, result.width - 250 * s)
  result.trackY = result.height - result.barH / 2

proc rowsVisible*(): int = max(1, int((geom().height - geom().barH) / geom().rowH))

proc rowAt*(x, y: float32): int =
  ## Row index (relative to the first visible row) under the pointer, or -1.
  let g = geom()
  if x < 0 or x >= g.listW or y < 0 or y >= g.height - g.barH: -1
  else: int(y / g.rowH)

proc inBar*(y: float32): bool = y >= geom().height - geom().barH
proc inList*(x, y: float32): bool = x < geom().listW and y < geom().height - geom().barH

proc initView*(hwnd: HWND, dpiScale: float32, useDark: bool): bool =
  hwndView = hwnd
  scale = dpiScale
  dark = useDark
  makeFonts()
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  pxW = max(1, rc.right)
  pxH = max(1, rc.bottom)
  initGpu(gpu, hwnd, pxW, pxH, palette(dark))

proc resizeView*(w, h: int) =
  pxW = int32(max(1, w))
  pxH = int32(max(1, h))

proc setDpiScale*(s: float32) =
  scale = s
  makeFonts()

proc setDark*(on: bool) =
  dark = on
  if gpu.deviceContext != nil: discard setBrushColors(gpu, palette(dark))

proc fillBox(l, t, r, b: float32, br: Brush, radius = 0'f32) =
  if radius > 0: fillRoundedRect(gpu.deviceContext, l, t, r, b, radius, gpu.brushes[ord br])
  else: fillRect(gpu.deviceContext, l, t, r, b, gpu.brushes[ord br])

proc drawText(f: Font, s: string, x, y, w, h: float32, br: Brush): float32 =
  ## Draws wrapped/clipped text; returns the laid-out height.
  var layout = createLayout(fonts[f], toUtf16Z(s), w, h)
  if layout == nil: return 0
  result = metrics(layout).height
  drawLayout(gpu.deviceContext, x, y, layout, gpu.brushes[ord br])
  release(layout)

proc drawFrame(vm: var ViewModel) =
  let g = geom()
  let s = scale
  let dc = gpu.deviceContext
  clear(dc, palette(dark)[bBg])

  # article list
  fillBox(0, 0, g.listW, g.height - g.barH, bPanel)
  pushClip(dc, 0, 0, g.listW, g.height - g.barH)
  var y = 0'f32
  var i = vm.firstRow
  while i < vm.rows.len and y < g.height - g.barH:
    if i == vm.selected: fillBox(0, y, g.listW, y + g.rowH, bSel)
    discard drawText(fRowTitle, vm.rows[i].title, 14 * s, y + 6 * s, g.listW - 28 * s, 22 * s,
                     if i == vm.selected: bText else: bText)
    discard drawText(fRowSub, vm.rows[i].sub, 14 * s, y + 28 * s, g.listW - 28 * s, 18 * s, bMuted)
    fillBox(0, y + g.rowH - 1, g.listW, y + g.rowH, bLine)
    y += g.rowH
    inc i
  popClip(dc)
  fillBox(g.listW - 1, 0, g.listW, g.height - g.barH, bLine)

  # article text
  let tl = g.listW + 1
  let pad = 32 * s
  let tw = max(50 * s, g.width - tl - 2 * pad)
  vm.viewH = g.height - g.barH
  pushClip(dc, tl, 0, g.width, g.height - g.barH)
  var ty = 28 * s - vm.bodyScroll
  if vm.headline.len > 0:
    ty += drawText(fHead, vm.headline, tl + pad, ty, tw, 4000, bText) + 6 * s
  if vm.byline.len > 0:
    ty += drawText(fLabel, vm.byline, tl + pad, ty, tw, 24 * s, bMuted) + 14 * s
  ty += drawText(fBody, vm.body, tl + pad, ty, tw, 100000, bText)
  vm.contentH = ty + vm.bodyScroll + 28 * s
  popClip(dc)

  # slider bar
  fillBox(0, g.height - g.barH, g.width, g.height, bPanel)
  fillBox(0, g.height - g.barH, g.width, g.height - g.barH + 1, bLine)
  discard drawText(fLabel, "Compression", 20 * s, g.trackY - 10 * s, 120 * s, 20 * s, bMuted)
  let tx = thumbX(vm.ratio, g.trackL, g.trackR)
  fillBox(g.trackL, g.trackY - 3 * s, g.trackR, g.trackY + 3 * s, bTrack, 3 * s)
  fillBox(g.trackL, g.trackY - 3 * s, tx, g.trackY + 3 * s, bAccent, 3 * s)
  let gx = thumbX(PruneThreshold, g.trackL, g.trackR)     # clause stripping starts here
  fillBox(gx - s, g.trackY - 9 * s, gx + s, g.trackY - 5 * s, bMuted)
  fillEllipse(dc, tx, g.trackY, 9 * s, 9 * s, gpu.brushes[ord bThumb])
  strokeEllipse(dc, tx, g.trackY, 9 * s, 9 * s, gpu.brushes[ord bAccent], 2 * s)
  discard drawText(fLabel, "100%", g.trackL - 4 * s, g.trackY + 12 * s, 60 * s, 18 * s, bMuted)
  discard drawText(fLabel, "10%", g.trackR - 22 * s, g.trackY + 12 * s, 60 * s, 18 * s, bMuted)
  discard drawText(fPct, $percent(vm.ratio) & "%", g.trackR + 22 * s, g.trackY - 16 * s, 80 * s, 32 * s, bText)
  discard drawText(fLabel, vm.barInfo, g.trackR + 100 * s, g.trackY - 10 * s, 140 * s, 20 * s, bMuted)

proc renderView*(vm: var ViewModel): bool =
  ## One frame. False when the device was lost; the next call rebuilds it.
  if gpu.deviceContext == nil:
    if not initGpu(gpu, hwndView, pxW, pxH, palette(dark)): return false
  if not resizeGpu(gpu, pxW, pxH):
    releaseGpu(gpu)
    return false
  beginFrame(gpu)
  drawFrame(vm)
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
