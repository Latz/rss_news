## Direct2D page renderer: paper, ink, rules, images, page-flip compositing, completion screen.
import std/tables
import winim/lean
import std/monotimes
import model, d2d, layout

var profImgMs*, profTextMs*, profDrawMs*: float
proc nowMs(): float = float(getMonoTime().ticks) / 1e6

type
  Palette = object
    paper, ink, muted, hair, accent, grainTint: Color

  PageCache = object
    layouts: seq[Com]
    hyph: seq[seq[Pt]]       # per slot: where soft-hyphen line breaks need a drawn hyphen
    hyL: seq[Com]            # per slot: a "-" layout in the slot's style

  ImageEntry* = tuple[bmp: Com, w, h: int]
  ImageProvider* = proc(rt: Com, a: string, maxW: int): ImageEntry {.closure.}

  Renderer* = object
    factory*, rt*: Com
    ss*: StyleSet
    dark*: bool
    pal: Palette
    brush: Com
    grain: Com
    grainBmp: Com
    layouts: Table[int, PageCache]
    images: Table[string, ImageEntry]
    provider*: ImageProvider
    bannerRect*: array[4, float32]      # last drawn banner (x, y, w, h) for click handling

const
  LightPal = Palette(paper: Color(r: 0.984, g: 0.976, b: 0.961, a: 1),   # #fbf9f5
                     ink: Color(r: 0.110, g: 0.102, b: 0.090, a: 1),
                     muted: Color(r: 0.435, g: 0.416, b: 0.376, a: 1),
                     hair: Color(r: 0.78, g: 0.76, b: 0.71, a: 1),
                     accent: Color(r: 0.60, g: 0.16, b: 0.11, a: 1),
                     grainTint: Color(r: 0.35, g: 0.28, b: 0.15, a: 1))
  DarkPal = Palette(paper: Color(r: 0.102, g: 0.098, b: 0.090, a: 1),    # #1a1917
                    ink: Color(r: 0.91, g: 0.894, b: 0.847, a: 1),
                    muted: Color(r: 0.60, g: 0.58, b: 0.53, a: 1),
                    hair: Color(r: 0.24, g: 0.23, b: 0.20, a: 1),
                    accent: Color(r: 0.88, g: 0.53, b: 0.42, a: 1),
                    grainTint: Color(r: 1, g: 0.95, b: 0.85, a: 1))

proc setDark*(r: var Renderer, dark: bool) =
  r.dark = dark
  r.pal = if dark: DarkPal else: LightPal

proc initGrain(r: var Renderer) =
  ## 96x96 tile of faint warm noise, tiled over the paper (alpha <= ~4%).
  const N = 96
  var px = newSeq[uint32](N * N)
  var seed = 0x2545F491'u32
  for i in 0 ..< px.len:
    seed = seed xor (seed shl 13); seed = seed xor (seed shr 17); seed = seed xor (seed shl 5)
    let grain = (seed shr 8) and 0x0F                      # 0..15 of 255
    let tint = r.pal.grainTint
    px[i] = (grain shl 24) or (uint32(tint.r * grain.float32) shl 16) or (uint32(tint.g * grain.float32) shl 8) or uint32(tint.b * grain.float32)
  r.grainBmp = rawBitmap(r.rt, N, N, addr px[0])
  if r.grainBmp != nil: r.grain = tiledBrush(r.rt, r.grainBmp)

proc hasImage*(r: Renderer, id: string): bool = id in r.images

proc dropLayouts*(r: var Renderer) =
  for _, pageCache in r.layouts:
    for layout in pageCache.layouts: release layout
    for layout in pageCache.hyL: release layout
  r.layouts.clear()

proc dropImages*(r: var Renderer) =
  for _, image in r.images: release image.bmp
  r.images.clear()

var initTimes*: array[4, float]      # d2d factory, render target, style set, grain (ms)

proc newRenderer*(wnd: HWND, w, h: int, dwrite: Com, scale: float32, fonts: Fonts, dark: bool): Renderer =
  var time = nowMs()
  template lap(i: int) =
    initTimes[i] = nowMs() - time
    time = nowMs()
  result.factory = d2dFactory()
  lap 0
  result.rt = createHwndTarget(result.factory, wnd, w, h)
  lap 1
  result.ss = newStyleSet(dwrite, scale, fonts)
  lap 2
  result.setDark dark
  result.brush = solidBrush(result.rt, result.pal.ink)
  result.initGrain()
  lap 3

proc restyle*(r: var Renderer, dwrite: Com, scale: float32, fonts: Fonts) =
  r.dropLayouts()
  r.ss.free()
  r.ss = newStyleSet(dwrite, scale, fonts)

proc setDarkMode*(r: var Renderer, dark: bool) =
  r.setDark dark
  release r.grain; release r.grainBmp
  r.grain = nil; r.grainBmp = nil
  r.initGrain()

proc trimImages*(r: var Renderer, pages: seq[PageLayout], keepFrom, keepTo: int) =
  ## Release decoded images (and text layouts) for pages outside [keepFrom, keepTo].
  var keep: seq[string]
  for i in max(0, keepFrom) .. min(pages.high, keepTo):
    for slot in pages[i].slots:
      if slot.kind == skImage: keep.add slot.articleId
  var drop: seq[string]
  for id, image in r.images:
    if id notin keep: drop.add id
  for id in drop:
    release r.images[id].bmp
    r.images.del id
  var lines: seq[int]
  for pageIndex in r.layouts.keys:
    if pageIndex < keepFrom or pageIndex > keepTo: lines.add pageIndex
  for pageIndex in lines:
    for layout in r.layouts[pageIndex].layouts: release layout
    for layout in r.layouts[pageIndex].hyL: release layout
    r.layouts.del pageIndex

proc styleColor(r: Renderer, style: TextStyle): Color =
  case style
  of tsKicker: r.pal.accent
  of tsFolio, tsByline, tsMastSub, tsHint, tsDoneSub: r.pal.muted
  else: r.pal.ink

proc layoutsFor(r: var Renderer, pageIndex: int, page: PageLayout): PageCache =
  if pageIndex in r.layouts: return r.layouts[pageIndex]
  let t0 = nowMs()
  defer: profTextMs += nowMs() - t0
  var pageCache = PageCache(layouts: newSeq[Com](page.slots.len), hyph: newSeq[seq[Pt]](page.slots.len),
                     hyL: newSeq[Com](page.slots.len))
  let dash = @[uint16 0x2D]                      # ASCII hyphen: Georgia has it, no font fallback
  for i, slot in page.slots:
    if slot.kind != skText: continue
    var w = slot.rect[2]
    var h = slot.rect[3]
    if slot.clip: h += 600
    if slot.style == tsDropCap: w = 400; h = slot.rect[3] * 2
    let layout = r.ss.layoutOf(slot.text, 0, slot.text.len, slot.style, slot.size, w, h, slot.boldLen)
    if layout == nil: continue
    if slot.align >= 0 and slot.style != tsDropCap: setAlign(layout, uint32 slot.align)
    pageCache.layouts[i] = layout
    # DirectWrite breaks lines at U+00AD but draws no hyphen: hang one at each such line end
    if slot.style in {tsBody, tsBrief}:
      var pos = 0
      var lineTop = 0'f32
      for line in lineMetrics(layout):
        # the soft hyphen may be counted as trailing whitespace: scan back over spaces to find it
        var k = pos + int(line.length) - int(line.newlineLen) - 1
        while k >= pos and slot.text[k] == 0x20'u16: dec k
        if k > pos and slot.text[k] == 0xAD'u16:
          let caret = caretPos(layout, k, false)
          if lineTop < slot.rect[3] - 1: pageCache.hyph[i].add Pt(x: caret.x, y: lineTop)   # skip look-ahead lines
        pos += int(line.length)
        lineTop += line.height
      if pageCache.hyph[i].len > 0:
        pageCache.hyL[i] = r.ss.layoutOf(dash, 0, 1, slot.style, slot.size, 200, 200)
  r.layouts[pageIndex] = pageCache
  pageCache

proc imageFor(r: var Renderer, id: string, maxW: int): ImageEntry =
  if id in r.images: return r.images[id]
  result = (nil, 0, 0)
  let t0 = nowMs()
  defer: profImgMs += nowMs() - t0
  if r.provider != nil:
    result = r.provider(r.rt, id, maxW)
  r.images[id] = result

proc drawSlotImage(r: var Renderer, slot: PageSlot, offsetX: float32) =
  let image = r.imageFor(slot.articleId, int(slot.rect[2] * 1.5))
  let dst = rectf(slot.rect[0] + offsetX, slot.rect[1], slot.rect[2], slot.rect[3])
  if image.bmp == nil or image.w == 0:
    setBrushColor(r.brush, r.pal.hair)
    r.rt.fillRect(dst, r.brush)
    return
  # aspect-fill crop, centred
  let aspect = slot.rect[2] / slot.rect[3]
  let aspect2 = float32(image.w) / float32(image.h)
  var src = rectf(0, 0, float32 image.w, float32 image.h)
  if aspect2 > aspect:
    let newWidth = float32(image.h) * aspect
    src = rectf((float32(image.w) - newWidth) / 2, 0, newWidth, float32 image.h)
  else:
    let newHeight = float32(image.w) / aspect
    src = rectf(0, (float32(image.h) - newHeight) / 2, float32 image.w, newHeight)
  r.rt.drawBitmap(image.bmp, dst, src, if r.dark: 0.88 else: 1.0)
  setBrushColor(r.brush, r.pal.hair)
  # hairline frame
  r.rt.drawLine(dst.left, dst.top, dst.right, dst.top, r.brush)
  r.rt.drawLine(dst.left, dst.bottom, dst.right, dst.bottom, r.brush)

proc drawPage*(r: var Renderer, pageIndex: int, page: PageLayout, offsetX: float32, W, H: float32) =
  let slot = r.ss.scale
  r.rt.fillRect(rectf(offsetX, 0, W, H), (setBrushColor(r.brush, r.pal.paper); r.brush))
  if r.grain != nil: r.rt.fillRect(rectf(offsetX, 0, W, H), r.grain)
  let pageCache = r.layoutsFor(pageIndex, page)
  let layouts = pageCache.layouts
  for i, sl in page.slots:
    let x = sl.rect[0] + offsetX
    let y = sl.rect[1]
    case sl.kind
    of skText:
      if layouts[i] == nil: continue
      setBrushColor(r.brush, r.styleColor(sl.style))
      if sl.clip:
        r.rt.pushClip(rectf(x, y, sl.rect[2], sl.rect[3]))
        r.rt.drawLayout(x, y, layouts[i], r.brush)
        r.rt.popClip()
        for hyphenPart in pageCache.hyph[i]: r.rt.drawLayout(x + hyphenPart.x, y + hyphenPart.y, pageCache.hyL[i], r.brush)   # hang outside the clip
      else:
        r.rt.drawLayout(x, y, layouts[i], r.brush)
        for hyphenPart in pageCache.hyph[i]: r.rt.drawLayout(x + hyphenPart.x, y + hyphenPart.y, pageCache.hyL[i], r.brush)
    of skImage: r.drawSlotImage(sl, offsetX)
    of skHRule:
      setBrushColor(r.brush, r.pal.ink)
      let snappedY = float32(int(y)) + 0.5'f32
      r.rt.drawLine(x, snappedY, x + sl.rect[2], snappedY, r.brush, 1)
    of skDoubleRule:
      setBrushColor(r.brush, r.pal.ink)
      let snappedY = float32(int(y)) + 0.5'f32
      r.rt.drawLine(x, snappedY, x + sl.rect[2], snappedY, r.brush, 2.5 * slot)
      r.rt.drawLine(x, snappedY + 5 * slot, x + sl.rect[2], snappedY + 5 * slot, r.brush, 1)
    of skVRule:
      setBrushColor(r.brush, r.pal.hair)
      let snappedX = float32(int(x)) + 0.5'f32
      r.rt.drawLine(snappedX, y, snappedX, y + sl.rect[3], r.brush, 1)
    of skDiamond: discard

proc drawDone*(r: var Renderer, offsetX: float32, W, H: float32, title, sub, hint: string) =
  ## "Edition complete": nothing more to scroll.
  let slot = r.ss.scale
  r.rt.fillRect(rectf(offsetX, 0, W, H), (setBrushColor(r.brush, r.pal.paper); r.brush))
  if r.grain != nil: r.rt.fillRect(rectf(offsetX, 0, W, H), r.grain)
  let cx = offsetX + W / 2
  let cy = H * 0.44'f32
  var maxW = min(W - 80 * slot, 900 * slot)
  proc put(r: var Renderer, style: TextStyle, text: string, y: float32, size = 0'f32): float32 =
    let utf16 = toUtf16(text)
    let layout = r.ss.layoutOf(utf16, 0, utf16.len, style, size, maxW, 2000)
    if layout == nil: return 0
    let h = metrics(layout).height
    setBrushColor(r.brush, r.styleColor(style))
    r.rt.drawLayout(cx - maxW / 2, y, layout, r.brush)
    release layout
    h
  var fontSize = min(40 * slot, W / 16)
  let uTitle = toUtf16(title)
  let titleLayout = r.ss.layoutOf(uTitle, 0, uTitle.len, tsDoneTitle, fontSize, maxW, 2000)
  let titleHeight = if titleLayout != nil: metrics(titleLayout).height else: 0
  # ornament: rule - diamond - rule
  let offsetY = cy - titleHeight / 2 - 36 * slot
  setBrushColor(r.brush, r.pal.accent)
  r.rt.drawLine(cx - 70 * slot, offsetY, cx - 12 * slot, offsetY, r.brush, 1)
  r.rt.drawLine(cx + 12 * slot, offsetY, cx + 70 * slot, offsetY, r.brush, 1)
  for k in 0 ..< 5:               # tiny diamond from stacked lines
    let offset = float32(k) * 1.2 * slot
    r.rt.drawLine(cx - 6 * slot + offset, offsetY - 6 * slot + offset, cx + 6 * slot - offset, offsetY - 6 * slot + offset, r.brush, 1.2 * slot)
    r.rt.drawLine(cx - 6 * slot + offset, offsetY + 6 * slot - offset, cx + 6 * slot - offset, offsetY + 6 * slot - offset, r.brush, 1.2 * slot)
  if titleLayout != nil:
    setBrushColor(r.brush, r.pal.ink)
    r.rt.drawLayout(cx - maxW / 2, cy - titleHeight / 2, titleLayout, r.brush)
    release titleLayout
  var y = cy + titleHeight / 2 + 22 * slot
  y += r.put(tsDoneSub, sub, y) + 30 * slot
  discard r.put(tsHint, hint, y)

proc drawBanner*(r: var Renderer, text: string, W: float32) =
  let slot = r.ss.scale
  let utf16 = toUtf16(text)
  let layout = r.ss.layoutOf(utf16, 0, utf16.len, tsKicker, 12 * slot, 600 * slot, 100)
  if layout == nil: return
  let lineMetrics = metrics(layout)
  let boxWidth = lineMetrics.widthWithWs + 36 * slot
  let boxHeight = lineMetrics.height + 14 * slot
  let x = (W - boxWidth) / 2
  r.bannerRect = [x, 14 * slot, boxWidth, boxHeight]
  setBrushColor(r.brush, r.pal.accent)
  r.rt.fillRect(rectf(x, 14 * slot, boxWidth, boxHeight), r.brush)
  setBrushColor(r.brush, r.pal.paper)
  r.rt.drawLayout(x + 18 * slot, 14 * slot + 7 * slot, layout, r.brush)
  release layout

proc drawShadow*(r: var Renderer, x: float32, dir: int, H: float32) =
  ## Soft edge shadow next to the sliding page seam (dir > 0: shadow to the right of x).
  let slot = r.ss.scale
  for k in 0 ..< 14:
    let alpha = 0.16'f32 * (1 - float32(k) / 14) * (1 - float32(k) / 14)
    setBrushColor(r.brush, Color(r: 0, g: 0, b: 0, a: alpha))
    let snappedX = if dir > 0: x + float32(k) * 1.5 * slot else: x - float32(k + 1) * 1.5 * slot
    r.rt.fillRect(rectf(snappedX, 0, 1.5 * slot, H), r.brush)

proc hit*(r: Renderer, page: PageLayout, x, y: float32): string =
  ## Article id under the pointer if it is a clickable headline / image / brief.
  for slot in page.slots:
    if slot.articleId.len == 0: continue
    if x < slot.rect[0] or x > slot.rect[0] + slot.rect[2] or y < slot.rect[1] or y > slot.rect[1] + slot.rect[3]: continue
    if slot.kind == skImage: return slot.articleId
    if slot.kind == skText and slot.style in {tsHeadLead, tsHeadFeature, tsHead, tsHeadSmall, tsKicker, tsBrief}:
      return slot.articleId
