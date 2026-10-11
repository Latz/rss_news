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
    let a = (seed shr 8) and 0x0F                      # 0..15 of 255
    let c = r.pal.grainTint
    px[i] = (a shl 24) or (uint32(c.r * a.float32) shl 16) or (uint32(c.g * a.float32) shl 8) or uint32(c.b * a.float32)
  r.grainBmp = rawBitmap(r.rt, N, N, addr px[0])
  if r.grainBmp != nil: r.grain = tiledBrush(r.rt, r.grainBmp)

proc hasImage*(r: Renderer, id: string): bool = id in r.images

proc dropLayouts*(r: var Renderer) =
  for _, pc in r.layouts:
    for l in pc.layouts: release l
    for l in pc.hyL: release l
  r.layouts.clear()

proc dropImages*(r: var Renderer) =
  for _, e in r.images: release e.bmp
  r.images.clear()

var initTimes*: array[4, float]      # d2d factory, render target, style set, grain (ms)

proc newRenderer*(wnd: HWND, w, h: int, dw: Com, scale: float32, fonts: Fonts, dark: bool): Renderer =
  var t = nowMs()
  template lap(i: int) =
    initTimes[i] = nowMs() - t
    t = nowMs()
  result.factory = d2dFactory()
  lap 0
  result.rt = createHwndTarget(result.factory, wnd, w, h)
  lap 1
  result.ss = newStyleSet(dw, scale, fonts)
  lap 2
  result.setDark dark
  result.brush = solidBrush(result.rt, result.pal.ink)
  result.initGrain()
  lap 3

proc restyle*(r: var Renderer, dw: Com, scale: float32, fonts: Fonts) =
  r.dropLayouts()
  r.ss.free()
  r.ss = newStyleSet(dw, scale, fonts)

proc setDarkMode*(r: var Renderer, dark: bool) =
  r.setDark dark
  release r.grain; release r.grainBmp
  r.grain = nil; r.grainBmp = nil
  r.initGrain()

proc trimImages*(r: var Renderer, pages: seq[PageLayout], keepFrom, keepTo: int) =
  ## Release decoded images (and text layouts) for pages outside [keepFrom, keepTo].
  var keep: seq[string]
  for i in max(0, keepFrom) .. min(pages.high, keepTo):
    for s in pages[i].slots:
      if s.kind == skImage: keep.add s.articleId
  var drop: seq[string]
  for id, e in r.images:
    if id notin keep: drop.add id
  for id in drop:
    release r.images[id].bmp
    r.images.del id
  var dl: seq[int]
  for pi in r.layouts.keys:
    if pi < keepFrom or pi > keepTo: dl.add pi
  for pi in dl:
    for l in r.layouts[pi].layouts: release l
    for l in r.layouts[pi].hyL: release l
    r.layouts.del pi

proc styleColor(r: Renderer, ts: TextStyle): Color =
  case ts
  of tsKicker: r.pal.accent
  of tsFolio, tsByline, tsMastSub, tsHint, tsDoneSub: r.pal.muted
  else: r.pal.ink

proc layoutsFor(r: var Renderer, pi: int, pg: PageLayout): PageCache =
  if pi in r.layouts: return r.layouts[pi]
  let t0 = nowMs()
  defer: profTextMs += nowMs() - t0
  var pc = PageCache(layouts: newSeq[Com](pg.slots.len), hyph: newSeq[seq[Pt]](pg.slots.len),
                     hyL: newSeq[Com](pg.slots.len))
  let dash = @[uint16 0x2D]                      # ASCII hyphen: Georgia has it, no font fallback
  for i, s in pg.slots:
    if s.kind != skText: continue
    var w = s.rect[2]
    var h = s.rect[3]
    if s.clip: h += 600
    if s.style == tsDropCap: w = 400; h = s.rect[3] * 2
    let l = r.ss.layoutOf(s.text, 0, s.text.len, s.style, s.size, w, h, s.boldLen)
    if l == nil: continue
    if s.align >= 0 and s.style != tsDropCap: setAlign(l, uint32 s.align)
    pc.layouts[i] = l
    # DirectWrite breaks lines at U+00AD but draws no hyphen: hang one at each such line end
    if s.style in {tsBody, tsBrief}:
      var pos = 0
      var lineTop = 0'f32
      for ln in lineMetrics(l):
        # the soft hyphen may be counted as trailing whitespace: scan back over spaces to find it
        var k = pos + int(ln.length) - int(ln.newlineLen) - 1
        while k >= pos and s.text[k] == 0x20'u16: dec k
        if k > pos and s.text[k] == 0xAD'u16:
          let cp = caretPos(l, k, false)
          if lineTop < s.rect[3] - 1: pc.hyph[i].add Pt(x: cp.x, y: lineTop)   # skip look-ahead lines
        pos += int(ln.length)
        lineTop += ln.height
      if pc.hyph[i].len > 0:
        pc.hyL[i] = r.ss.layoutOf(dash, 0, 1, s.style, s.size, 200, 200)
  r.layouts[pi] = pc
  pc

proc imageFor(r: var Renderer, id: string, maxW: int): ImageEntry =
  if id in r.images: return r.images[id]
  result = (nil, 0, 0)
  let t0 = nowMs()
  defer: profImgMs += nowMs() - t0
  if r.provider != nil:
    result = r.provider(r.rt, id, maxW)
  r.images[id] = result

proc drawSlotImage(r: var Renderer, s: PageSlot, ox: float32) =
  let e = r.imageFor(s.articleId, int(s.rect[2] * 1.5))
  let dst = rectf(s.rect[0] + ox, s.rect[1], s.rect[2], s.rect[3])
  if e.bmp == nil or e.w == 0:
    setBrushColor(r.brush, r.pal.hair)
    r.rt.fillRect(dst, r.brush)
    return
  # aspect-fill crop, centred
  let da = s.rect[2] / s.rect[3]
  let sa = float32(e.w) / float32(e.h)
  var src = rectf(0, 0, float32 e.w, float32 e.h)
  if sa > da:
    let nw = float32(e.h) * da
    src = rectf((float32(e.w) - nw) / 2, 0, nw, float32 e.h)
  else:
    let nh = float32(e.w) / da
    src = rectf(0, (float32(e.h) - nh) / 2, float32 e.w, nh)
  r.rt.drawBitmap(e.bmp, dst, src, if r.dark: 0.88 else: 1.0)
  setBrushColor(r.brush, r.pal.hair)
  # hairline frame
  r.rt.drawLine(dst.left, dst.top, dst.right, dst.top, r.brush)
  r.rt.drawLine(dst.left, dst.bottom, dst.right, dst.bottom, r.brush)

proc drawPage*(r: var Renderer, pi: int, pg: PageLayout, ox: float32, W, H: float32) =
  let s = r.ss.scale
  r.rt.fillRect(rectf(ox, 0, W, H), (setBrushColor(r.brush, r.pal.paper); r.brush))
  if r.grain != nil: r.rt.fillRect(rectf(ox, 0, W, H), r.grain)
  let pc = r.layoutsFor(pi, pg)
  let ls = pc.layouts
  for i, sl in pg.slots:
    let x = sl.rect[0] + ox
    let y = sl.rect[1]
    case sl.kind
    of skText:
      if ls[i] == nil: continue
      setBrushColor(r.brush, r.styleColor(sl.style))
      if sl.clip:
        r.rt.pushClip(rectf(x, y, sl.rect[2], sl.rect[3]))
        r.rt.drawLayout(x, y, ls[i], r.brush)
        r.rt.popClip()
        for hp in pc.hyph[i]: r.rt.drawLayout(x + hp.x, y + hp.y, pc.hyL[i], r.brush)   # hang outside the clip
      else:
        r.rt.drawLayout(x, y, ls[i], r.brush)
        for hp in pc.hyph[i]: r.rt.drawLayout(x + hp.x, y + hp.y, pc.hyL[i], r.brush)
    of skImage: r.drawSlotImage(sl, ox)
    of skHRule:
      setBrushColor(r.brush, r.pal.ink)
      let yy = float32(int(y)) + 0.5'f32
      r.rt.drawLine(x, yy, x + sl.rect[2], yy, r.brush, 1)
    of skDoubleRule:
      setBrushColor(r.brush, r.pal.ink)
      let yy = float32(int(y)) + 0.5'f32
      r.rt.drawLine(x, yy, x + sl.rect[2], yy, r.brush, 2.5 * s)
      r.rt.drawLine(x, yy + 5 * s, x + sl.rect[2], yy + 5 * s, r.brush, 1)
    of skVRule:
      setBrushColor(r.brush, r.pal.hair)
      let xx = float32(int(x)) + 0.5'f32
      r.rt.drawLine(xx, y, xx, y + sl.rect[3], r.brush, 1)
    of skDiamond: discard

proc drawDone*(r: var Renderer, ox: float32, W, H: float32, title, sub, hint: string) =
  ## "Edition complete": nothing more to scroll.
  let s = r.ss.scale
  r.rt.fillRect(rectf(ox, 0, W, H), (setBrushColor(r.brush, r.pal.paper); r.brush))
  if r.grain != nil: r.rt.fillRect(rectf(ox, 0, W, H), r.grain)
  let cx = ox + W / 2
  let cy = H * 0.44'f32
  var maxW = min(W - 80 * s, 900 * s)
  proc put(r: var Renderer, ts: TextStyle, text: string, y: float32, size = 0'f32): float32 =
    let u = toUtf16(text)
    let l = r.ss.layoutOf(u, 0, u.len, ts, size, maxW, 2000)
    if l == nil: return 0
    let h = metrics(l).height
    setBrushColor(r.brush, r.styleColor(ts))
    r.rt.drawLayout(cx - maxW / 2, y, l, r.brush)
    release l
    h
  var sz = min(40 * s, W / 16)
  let uTitle = toUtf16(title)
  let lt = r.ss.layoutOf(uTitle, 0, uTitle.len, tsDoneTitle, sz, maxW, 2000)
  let th = if lt != nil: metrics(lt).height else: 0
  # ornament: rule - diamond - rule
  let oy = cy - th / 2 - 36 * s
  setBrushColor(r.brush, r.pal.accent)
  r.rt.drawLine(cx - 70 * s, oy, cx - 12 * s, oy, r.brush, 1)
  r.rt.drawLine(cx + 12 * s, oy, cx + 70 * s, oy, r.brush, 1)
  for k in 0 ..< 5:               # tiny diamond from stacked lines
    let d = float32(k) * 1.2 * s
    r.rt.drawLine(cx - 6 * s + d, oy - 6 * s + d, cx + 6 * s - d, oy - 6 * s + d, r.brush, 1.2 * s)
    r.rt.drawLine(cx - 6 * s + d, oy + 6 * s - d, cx + 6 * s - d, oy + 6 * s - d, r.brush, 1.2 * s)
  if lt != nil:
    setBrushColor(r.brush, r.pal.ink)
    r.rt.drawLayout(cx - maxW / 2, cy - th / 2, lt, r.brush)
    release lt
  var y = cy + th / 2 + 22 * s
  y += r.put(tsDoneSub, sub, y) + 30 * s
  discard r.put(tsHint, hint, y)

proc drawBanner*(r: var Renderer, text: string, W: float32) =
  let s = r.ss.scale
  let u = toUtf16(text)
  let l = r.ss.layoutOf(u, 0, u.len, tsKicker, 12 * s, 600 * s, 100)
  if l == nil: return
  let m = metrics(l)
  let bw = m.widthWithWs + 36 * s
  let bh = m.height + 14 * s
  let x = (W - bw) / 2
  r.bannerRect = [x, 14 * s, bw, bh]
  setBrushColor(r.brush, r.pal.accent)
  r.rt.fillRect(rectf(x, 14 * s, bw, bh), r.brush)
  setBrushColor(r.brush, r.pal.paper)
  r.rt.drawLayout(x + 18 * s, 14 * s + 7 * s, l, r.brush)
  release l

proc drawShadow*(r: var Renderer, x: float32, dir: int, H: float32) =
  ## Soft edge shadow next to the sliding page seam (dir > 0: shadow to the right of x).
  let s = r.ss.scale
  for k in 0 ..< 14:
    let a = 0.16'f32 * (1 - float32(k) / 14) * (1 - float32(k) / 14)
    setBrushColor(r.brush, Color(r: 0, g: 0, b: 0, a: a))
    let xx = if dir > 0: x + float32(k) * 1.5 * s else: x - float32(k + 1) * 1.5 * s
    r.rt.fillRect(rectf(xx, 0, 1.5 * s, H), r.brush)

proc hit*(r: Renderer, pg: PageLayout, x, y: float32): string =
  ## Article id under the pointer if it is a clickable headline / image / brief.
  for s in pg.slots:
    if s.articleId.len == 0: continue
    if x < s.rect[0] or x > s.rect[0] + s.rect[2] or y < s.rect[1] or y > s.rect[1] + s.rect[3]: continue
    if s.kind == skImage: return s.articleId
    if s.kind == skText and s.style in {tsHeadLead, tsHeadFeature, tsHead, tsHeadSmall, tsKicker, tsBrief}:
      return s.articleId
