## Direct2D / DirectWrite renderer with three semantic-zoom levels.
import std/[tables, math, strutils, times, algorithm]
from std/unicode import runeLen
import types, com, camera

const
  FontFamily = "Segoe UI"
  Bg = DColor(r: 0.040, g: 0.047, b: 0.070, a: 1)
  CardFill = DColor(r: 0.098, g: 0.112, b: 0.158, a: 1)
  CardFillHero = DColor(r: 0.118, g: 0.134, b: 0.188, a: 1)
  TextMain = DColor(r: 0.94, g: 0.95, b: 0.98, a: 1)
  TextDim = DColor(r: 0.70, g: 0.74, b: 0.82, a: 1)

type
  BitmapEntry = tuple[bmp: ComPtr, w, h: int]
  Gfx* = object
    d2d*, dw*, rt*, brush*: ComPtr
    radial: array[10, ComPtr]
    fmts: Table[int, ComPtr]
    bitmaps: Table[string, BitmapEntry]
    hwnd*: pointer
    w*, h*: int
    fps*: float
    status*: string
    deviceLost*: bool
    wantImages*: seq[string]       ## ids of visible LOD3 cards still lacking a bitmap
    vis: seq[ptr Article]
    palette: array[10, DColor]

proc hsv(h, saturation, v: float32): DColor =
  let i = int(floor(h * 6)) mod 6
  let fraction = h * 6 - floor(h * 6)
  let value = v * (1 - saturation)
  let second = v * (1 - fraction * saturation)
  let third = v * (1 - (1 - fraction) * saturation)
  case i
  of 0: color(v, third, value)
  of 1: color(second, v, value)
  of 2: color(value, v, third)
  of 3: color(value, second, v)
  of 4: color(third, value, v)
  else: color(v, value, second)

proc withA(color: DColor, alpha: float32): DColor = DColor(r: color.r, g: color.g, b: color.b, a: color.a * alpha)

proc smooth(startValue, to, x: float): float =
  let position = clamp((x - startValue) / (to - startValue), 0.0, 1.0)
  position * position * (3 - 2 * position)

# ------------------------------------------------------------------ resources
proc releaseTargetResources(gfx: var Gfx) =
  for format in gfx.fmts.values: comRelease(format)
  gfx.fmts.clear()
  for bitmap in gfx.bitmaps.values: comRelease(bitmap.bmp)
  gfx.bitmaps.clear()
  for i in 0 ..< gfx.radial.len:
    comRelease(gfx.radial[i])
    gfx.radial[i] = nil
  comRelease(gfx.brush)
  gfx.brush = nil
  comRelease(gfx.rt)
  gfx.rt = nil

proc createTarget(gfx: var Gfx): bool =
  if d2dCreateHwndTarget(gfx.d2d, gfx.hwnd, gfx.w.uint32, gfx.h.uint32, gfx.rt) < 0 or gfx.rt == nil:
    return false
  rtSetTextAA(gfx.rt, 2)
  if rtSolidBrush(gfx.rt, color(1, 1, 1), gfx.brush) < 0: return false
  for i in 0 ..< 10:
    let baseColor = gfx.palette[i]
    let stops = [DStop(pos: 0, col: withA(baseColor, 0.62)), DStop(pos: 0.5, col: withA(baseColor, 0.24)),
                 DStop(pos: 1, col: withA(baseColor, 0))]
    var coll: ComPtr
    if rtGradientStops(gfx.rt, stops, coll) < 0: return false
    discard rtRadialBrush(gfx.rt, DRadialProps(rx: 100, ry: 100), coll, gfx.radial[i])
    comRelease(coll)
  true

proc initGfx*(gfx: var Gfx, hwnd: pointer, w, h: int): bool =
  gfx.hwnd = hwnd
  gfx.w = max(1, w)
  gfx.h = max(1, h)
  for i in 0 ..< 10: gfx.palette[i] = hsv((i.float32 * 0.1 + 0.55) mod 1.0, 0.55, 0.98)
  gfx.d2d = d2dCreateFactory()
  gfx.dw = dwCreateFactory()
  if gfx.d2d == nil or gfx.dw == nil: return false
  createTarget(gfx)

proc resizeGfx*(gfx: var Gfx, w, h: int) =
  gfx.w = max(1, w)
  gfx.h = max(1, h)
  if gfx.rt != nil: rtResize(gfx.rt, gfx.w.uint32, gfx.h.uint32)

proc recoverDevice(gfx: var Gfx) =
  releaseTargetResources(gfx)
  gfx.deviceLost = true
  discard createTarget(gfx)

proc hasBitmap*(gfx: Gfx, id: string): bool = id in gfx.bitmaps

proc uploadBitmap*(gfx: var Gfx, id: string, w, h: int, px: string) =
  if gfx.rt == nil or px.len < w * h * 4 or id in gfx.bitmaps: return
  var bmp: ComPtr
  if rtCreateBitmap(gfx.rt, w.uint32, h.uint32, unsafeAddr px[0], (w * 4).uint32, bmp) >= 0 and bmp != nil:
    gfx.bitmaps[id] = (bmp, w, h)

# ------------------------------------------------------------------ text
proc fmt(gfx: var Gfx, weight: uint32, size: float32, wrap: bool, align: uint32): ComPtr =
  let second = max(1, int(round(size * 2)))
  let key = weight.int * 100000 + second * 8 + (if wrap: 0 else: 4) + align.int
  if key in gfx.fmts: return gfx.fmts[key]
  var format: ComPtr
  if dwTextFormat(gfx.dw, FontFamily, weight, second.float32 / 2, (if wrap: 0'u32 else: 1'u32), align, format) < 0:
    return nil
  gfx.fmts[key] = format
  format

proc col(gfx: var Gfx, color: DColor): ComPtr =
  brushSetColor(gfx.brush, color)
  gfx.brush

proc txt(gfx: var Gfx, text: string, weight: uint32, size: float32, x, y, w, h: float32, color: DColor,
         align = 0'u32, wrap = true) =
  if text.len == 0 or color.a <= 0.02: return
  let f = gfx.fmt(weight, size, wrap, align)
  if f == nil: return
  rtDrawText(gfx.rt, toW(text), f, rect(x, y, x + w, y + h), gfx.col(color), true)

proc fitText(text: string, maxChars: int): string =
  if maxChars < 4: return ""
  if text.len <= maxChars: return text
  var cut = maxChars - 1
  while cut > 0 and (text[cut].ord and 0xC0) == 0x80: dec cut
  text[0 ..< cut].strip(leading = false) & "\xE2\x80\xA6"

proc ageStr(sec: int64): string =
  if sec < 90: "now"
  elif sec < 3600: $(sec div 60) & "m"
  elif sec < 86400: $(sec div 3600) & "h"
  else: $(sec div 86400) & "d"

proc pill(gfx: var Gfx, s: string, x, y, size: float32, fill, textColor: DColor): float32 =
  let w = s.runeLen.float32 * size * 0.56 + size * 1.2
  let h = size * 1.65
  rtFillRound(gfx.rt, rect(x, y, x + w, y + h), h / 2, gfx.col(fill))
  gfx.txt(s, 600, size, x + size * 0.6, y + (h - size * 1.3) / 2, w, h, textColor, wrap = false)
  w

proc dots(gfx: var Gfx, n: int, xRight, y, radius: float32, onColor, off: DColor) =
  for i in 0 ..< 5:
    let cx = xRight - radius - i.float32 * (radius * 2.7)
    rtFillEllipse(gfx.rt, pt(cx, y), radius, radius, gfx.col(if 4 - i < n: onColor else: off))

# ------------------------------------------------------------------ layers
proc drawTimeGrid(gfx: var Gfx, s: var CanvasState, now: float, alpha: float) =
  let cam = s.camera
  let viewWidth = s.viewW.float
  let viewHeight = s.viewH.float
  const spans = [900, 1800, 3600, 3 * 3600, 6 * 3600, 12 * 3600, 86400, 3 * 86400, 7 * 86400]
  var span = spans[^1]
  for textSpan in spans:
    if textSpan.float / 3600 * XPerHour * cam.zoom >= 120:
      span = textSpan
      break
  let leftW = cam.x - viewWidth / 2 / cam.zoom
  let rightW = cam.x + viewWidth / 2 / cam.zoom
  let timeLeft = s.t0 + leftW / XPerHour * 3600
  let timeRight = s.t0 + rightW / XPerHour * 3600
  var tick = floor(timeLeft / span.float) * span.float
  var n = 0
  while tick <= timeRight and n < 80:
    let wx = (tick - s.t0) / 3600 * XPerHour
    let sx = ((wx - cam.x) * cam.zoom + viewWidth / 2).float32
    rtDrawLine(gfx.rt, pt(sx, 0), pt(sx, viewHeight.float32), gfx.col(color(1, 1, 1, 0.045 * alpha.float32)), 1)
    var label: string
    try:
      let date = fromUnix(tick.int64).local
      label = if span >= 86400 or (date.hour == 0 and date.minute == 0): date.format("ddd dd MMM")
              else: date.format("HH:mm")
    except CatchableError: label = ""
    gfx.txt(label, 400, 11, sx + 5, 46, 120, 16, color(0.62, 0.68, 0.80, 0.55 * alpha.float32), wrap = false)
    tick += span.float
    inc n
  # "now" marker
  let nowX = (((now - s.t0) / 3600 * XPerHour - cam.x) * cam.zoom + viewWidth / 2).float32
  if nowX > -10 and nowX < viewWidth.float32 + 10:
    rtDrawLine(gfx.rt, pt(nowX, 0), pt(nowX, viewHeight.float32), gfx.col(color(1.0, 0.55, 0.35, 0.28 * alpha.float32)), 1.5)
    gfx.txt("NOW", 700, 10.5, nowX + 5, 62, 60, 14, color(1.0, 0.62, 0.45, 0.8 * alpha.float32), wrap = false)

proc drawBlobs(gfx: var Gfx, s: var CanvasState, now: float, alpha: float, labelAlpha: float) =
  let cam = s.camera
  let viewWidth = s.viewW.float
  let viewHeight = s.viewH.float
  for cluster in s.clusters.values:
    if cluster.articles.len == 0 or cluster.minX > cluster.maxX: continue
    let (cx, cy) = worldToScreen(cam, s.viewW, s.viewH, (cluster.minX + cluster.maxX) / 2, (cluster.minY + cluster.maxY) / 2)
    let imp = cluster.importanceScore.float
    let radiusX = max((cluster.maxX - cluster.minX) / 2 * cam.zoom * 1.3, 26 + 4 * imp)
    let radiusY = max((cluster.maxY - cluster.minY) / 2 * cam.zoom * 1.7, 22 + 3 * imp)
    if cx + radiusX < 0 or cx - radiusX > viewWidth or cy + radiusY < 0 or cy - radiusY > viewHeight: continue
    let radial = gfx.radial[s.islands[cluster.islandIdx].colorIdx]
    radialSetCenter(radial, pt(cx.float32, cy.float32))
    radialSetRadii(radial, radiusX.float32, radiusY.float32)
    brushSetOpacity(radial, (alpha * (0.45 + 0.055 * imp)).float32)
    rtFillEllipse(gfx.rt, pt(cx.float32, cy.float32), radiusX.float32, radiusY.float32, radial)
  # pulsating rings for stories younger than 30 minutes
  let phase0 = (now * 0.7) mod 1.0
  for cluster in s.clusters.values:
    if now - cluster.newestAt.float > 1800 or cluster.articles.len == 0 or cluster.minX > cluster.maxX: continue
    let (cx, cy) = worldToScreen(cam, s.viewW, s.viewH, cluster.centroidX, cluster.centroidY)
    if cx < -60 or cx > viewWidth + 60 or cy < -60 or cy > viewHeight + 60: continue
    let acc = gfx.palette[s.islands[cluster.islandIdx].colorIdx]
    rtFillEllipse(gfx.rt, pt(cx.float32, cy.float32), 4.5, 4.5, gfx.col(withA(acc, alpha.float32)))
    for k in 0 .. 1:
      let phase = (phase0 + k.float * 0.5) mod 1.0
      rtDrawEllipse(gfx.rt, pt(cx.float32, cy.float32), (8 + 30 * phase).float32, (8 + 30 * phase).float32,
                    gfx.col(color(1, 0.72, 0.5, ((1 - phase) * 0.85 * alpha).float32)), 2)
  # island labels (kept inside the viewport while visible; most important placed first, no overlaps)
  if labelAlpha > 0.02:
    var placed: seq[DRect]
    for isl in s.islands:
      if isl.minX > isl.maxX: continue
      let (l, t) = worldToScreen(cam, s.viewW, s.viewH, isl.minX, isl.minY)
      let (r, radial) = worldToScreen(cam, s.viewW, s.viewH, isl.maxX, isl.maxY)
      if r < 0 or l > viewWidth or radial < 0 or t > viewHeight: continue
      if r - l < 50 and radial - t < 30: continue
      let (ccx, ccy) = worldToScreen(cam, s.viewW, s.viewH, isl.centerX, isl.centerY)
      let cxs = clamp(ccx, max(l + 60, 110.0), min(r - 60, viewWidth - 110))
      let cys = clamp(ccy, max(t + 20, 90.0), min(radial - 20, viewHeight - 70))
      let labelWidth = (isl.label.runeLen.float * 22 * 0.56).float32 + 24
      let box = rect(cxs.float32 - labelWidth / 2, cys.float32 - 28, cxs.float32 + labelWidth / 2, cys.float32 + 30)
      var clash = false
      for placedItem in placed:
        if box.l < placedItem.r and placedItem.l < box.r and box.t < placedItem.b and placedItem.t < box.b:
          clash = true
          break
      if clash: continue
      placed.add box
      let acc = gfx.palette[isl.colorIdx]
      let labelAlphaValue = labelAlpha.float32
      gfx.txt(isl.label, 700, 22, (cxs - 200).float32, (cys - 22).float32, 400, 30,
            color(0.97, 0.98, 1, 0.96 * labelAlphaValue), align = 2, wrap = false)
      gfx.txt($isl.clusters.len & (if isl.clusters.len == 1: " story" else: " stories") & " · " &
            $isl.articleCount & " articles", 400, 12.5,
            (cxs - 200).float32, (cys + 8).float32, 400, 18, withA(acc, 0.95 * labelAlphaValue), align = 2, wrap = false)

proc cardKindStyle(k: ArticleKind): (string, DColor) =
  case k
  of akBreaking: ("BREAKING", color(0.90, 0.22, 0.25))
  of akAnalysis: ("ANALYSIS", color(0.52, 0.38, 0.88))
  of akRoundup: ("ROUNDUP", color(0.25, 0.60, 0.72))
  of akSponsored: ("SPONSORED", color(0.45, 0.47, 0.52))
  else: ("", color(0, 0, 0))

proc drawCard(gfx: var Gfx, s: var CanvasState, article: ptr Article, now: float, animation: float,
              detail: bool, topLeft: (float, float)) =
  let zoom = s.camera.zoom
  let z = zoom.float32
  rtSetTransform(gfx.rt, DMatrix(m11: z, m22: z, dx: topLeft[0].float32, dy: topLeft[1].float32))
  let w = article.width
  let h = article.height
  let cluster = s.clusters.getOrDefault(article.clusterId)
  let colorIndex = if cluster.islandIdx < s.islands.len: s.islands[cluster.islandIdx].colorIdx else: 0
  let acc = gfx.palette[colorIndex]
  let hov = article.id == s.hoveredArticleId
  let sel = article.id == s.selectedArticleId
  let animationAlpha = animation.float32
  rtFillRound(gfx.rt, rect(0, 0, w, h), 10, gfx.col(withA(if article.isHero: CardFillHero else: CardFill, animationAlpha * 0.97)))
  rtFillRound(gfx.rt, rect(0, 0, w, h), 10, gfx.col(withA(acc, 0.07 * animationAlpha)))
  rtFillRect(gfx.rt, rect(0, 12, 4, h - 12), gfx.col(withA(acc, 0.9 * animationAlpha)))
  let borderWidth = if sel: 3.0'f32 elif article.isHero or hov: 2.0'f32 else: 1.2'f32
  let borderColor = if sel: color(1, 1, 1, 0.95) elif hov: color(1, 1, 1, 0.65)
           elif article.isHero: withA(acc, 0.85) else: color(1, 1, 1, 0.11)
  rtDrawRound(gfx.rt, rect(0.5, 0.5, w - 0.5, h - 0.5), 10, gfx.col(withA(borderColor, animationAlpha)), borderWidth)
  let (kindLabel, kindCol) = cardKindStyle(article.kind)
  let age = max(0'i64, now.int64 - article.publishedAt)
  let pubName = article.publisher.name
  let imp = clamp(int(round(article.importanceScore / 2)), 1, 5)

  if not detail:
    # ---- LOD 2: headline, publisher pill, score dots, age
    let fontHeight = clamp(12.5 / zoom, 17.0, 34.0).float32
    let bodyH = h - 14 - 56
    let lines = max(1, int(bodyH / (fontHeight * 1.28)))
    let cpl = (w - 34) / (fontHeight * 0.57)
    gfx.txt(fitText(article.title, int(cpl * lines.float32 * 0.9)), 700, fontHeight, 18, 14, w - 34, bodyH, withA(TextMain, animationAlpha))
    let pillSize = clamp(10.5 / zoom, 12.0, 22.0).float32
    let py = h - pillSize * 1.65 - 12
    let pillWidth = gfx.pill(fitText(pubName, 20), 18, py, pillSize, withA(acc, 0.28 * animationAlpha), withA(TextMain, animationAlpha))
    gfx.txt(ageStr(age), 400, pillSize, 18 + pillWidth + 10, py + pillSize * 0.2, 90, pillSize * 1.6, withA(TextDim, animationAlpha), wrap = false)
    gfx.dots(imp, w - 14, py + pillSize * 0.82, pillSize * 0.3, withA(acc, animationAlpha), color(1, 1, 1, 0.14 * animationAlpha))
    if kindLabel.len > 0:
      discard gfx.pill(kindLabel, 16, -pillSize * 0.85, pillSize * 0.85, withA(kindCol, animationAlpha), color(1, 1, 1, animationAlpha))
  else:
    # ---- LOD 3: image/band, headline, summary, publishers, score
    let scale = w / 320
    let imageHeight = (if article.isHero: 108'f32 else: 84'f32)
    rtPushClip(gfx.rt, rect(2, 2, w - 2, imageHeight))
    if article.id in gfx.bitmaps:
      let bitmap = gfx.bitmaps[article.id]
      let dstA = (w - 4) / (imageHeight - 2)
      let srcA = bitmap.w.float32 / bitmap.h.float32
      var src = rect(0, 0, bitmap.w.float32, bitmap.h.float32)
      if srcA > dstA:
        let newWidth = bitmap.h.float32 * dstA
        src.l = (bitmap.w.float32 - newWidth) / 2
        src.r = src.l + newWidth
      else:
        let newHeight = bitmap.w.float32 / dstA
        src.t = (bitmap.h.float32 - newHeight) / 3
        src.b = src.t + newHeight
      rtDrawBitmap(gfx.rt, bitmap.bmp, rect(2, 2, w - 2, imageHeight), animationAlpha, src)
    else:
      rtFillRect(gfx.rt, rect(2, 2, w - 2, imageHeight), gfx.col(withA(acc, 0.20 * animationAlpha)))
      gfx.txt(article.category.toUpperAscii, 700, 12 * scale, 16, imageHeight / 2 - 9, w - 32, 20, withA(acc, 0.8 * animationAlpha), wrap = false)
      if article.id notin s.imgState or s.imgState[article.id] == 0:
        if gfx.wantImages.len < 8: gfx.wantImages.add article.id
    rtPopClip(gfx.rt)
    if kindLabel.len > 0:
      discard gfx.pill(kindLabel, 10, 10, 10 * scale, withA(kindCol, animationAlpha), color(1, 1, 1, animationAlpha))
    gfx.dots(imp, w - 12, 18, 4 * scale, withA(acc, animationAlpha), color(0, 0, 0, 0.45 * animationAlpha))
    let fontSize = (if article.isHero: 18.0'f32 else: 15.0'f32)
    const tlines = 2
    let textY = imageHeight + 9
    let textHeight = fontSize * 1.3 * tlines.float32
    gfx.txt(fitText(article.title, int((w - 32) / (fontSize * 0.57) * tlines.float32 * 0.9)), 700, fontSize, 16, textY, w - 30, textHeight,
          withA(TextMain, animationAlpha))
    let statusY = textY + textHeight + 3
    let statusHeight = h - 36 - statusY
    if statusHeight > 14 and article.summary.len > 0:
      let sfs = 12'f32 * scale
      let slines = max(1, int(statusHeight / (sfs * 1.3)))
      gfx.txt(fitText(article.summary, int((w - 32) / (sfs * 0.52) * slines.float32 * 0.9)), 400, sfs, 16, statusY, w - 30, statusHeight,
            withA(TextDim, animationAlpha))
    # footer: publishers (lead first), age
    let fy = h - 28
    var px = 16'f32
    const psz = 10.5'f32
    px += gfx.pill(fitText(pubName, 18), px, fy, psz, withA(acc, 0.32 * animationAlpha), withA(TextMain, animationAlpha)) + 6
    var shown = 1
    for publisher in cluster.publishers:
      if publisher == pubName: continue
      if shown >= 3 or px > w - 120: break
      px += gfx.pill(fitText(publisher, 14), px, fy, psz, color(1, 1, 1, 0.08 * animationAlpha), withA(TextDim, animationAlpha)) + 6
      inc shown
    let extra = cluster.publishers.len - shown
    if extra > 0:
      gfx.txt("+" & $extra, 600, psz, px, fy + 2, 40, 18, withA(TextDim, animationAlpha), wrap = false)
    gfx.txt(ageStr(age), 400, 11, w - 66, fy + 2, 54, 18, withA(TextDim, animationAlpha), align = 1, wrap = false)

proc hitTest*(s: var CanvasState, sx, sy: float): string =
  let (wx, wy) = screenToWorld(s.camera, s.viewW, s.viewH, sx, sy)
  var heroHit = ""
  for a in s.articles.values:
    if abs(wx - a.worldX) <= a.width.float / 2 and abs(wy - a.worldY) <= a.height.float / 2:
      if a.isHero: heroHit = a.id
      else: result = a.id
  if heroHit.len > 0: result = heroHit

proc drawArcs(gfx: var Gfx, s: var CanvasState, animation: float, now: float) =
  discard now
  let cam = s.camera
  let viewWidth = s.viewW.float
  let viewHeight = s.viewH.float
  var drawn = 0
  for cluster in s.clusters.values:
    if cluster.articles.len < 2 or cluster.leadId.len == 0: continue
    if cluster.maxX < cam.x - viewWidth / 2 / cam.zoom or cluster.minX > cam.x + viewWidth / 2 / cam.zoom: continue
    if cluster.maxY < cam.y - viewHeight / 2 / cam.zoom or cluster.minY > cam.y + viewHeight / 2 / cam.zoom: continue
    let lead = addr s.articles[cluster.leadId]
    let (hx, hy) = worldToScreen(cam, s.viewW, s.viewH, lead.worldX, lead.worldY)
    let acc = gfx.palette[s.islands[cluster.islandIdx].colorIdx]
    for id in cluster.articles:
      if id == cluster.leadId or drawn > 400: continue
      let a = addr s.articles[id]
      let (ax, ay) = worldToScreen(cam, s.viewW, s.viewH, a.worldX, a.worldY)
      let dx = ax - hx
      let bend = clamp(abs(dx) * 0.45, 20.0, 220.0) * (if dx >= 0: 1.0 else: -1.0)
      var geo, sink: ComPtr
      if d2dCreatePath(gfx.d2d, geo) < 0 or geo == nil: continue
      if geoOpen(geo, sink) >= 0 and sink != nil:
        sinkBegin(sink, pt(hx.float32, hy.float32), false)
        sinkBezier(sink, pt((hx + bend).float32, hy.float32), pt((ax - bend).float32, ay.float32),
                   pt(ax.float32, ay.float32))
        sinkEnd(sink, false)
        sinkClose(sink)
        rtDrawGeometry(gfx.rt, geo, gfx.col(withA(acc, 0.42 * animation.float32)), 1.8)
        inc drawn
      comRelease(sink)
      comRelease(geo)

proc drawCards(gfx: var Gfx, s: var CanvasState, now: float, animation: float) =
  let cam = s.camera
  let viewWidth = s.viewW.float
  let viewHeight = s.viewH.float
  gfx.vis.setLen(0)
  for article in s.articles.mvalues:
    let halfWidth = article.width.float / 2 * cam.zoom
    let halfHeight = article.height.float / 2 * cam.zoom
    let (sx, sy) = worldToScreen(cam, s.viewW, s.viewH, article.worldX, article.worldY)
    if sx + halfWidth < 0 or sx - halfWidth > viewWidth or sy + halfHeight < 0 or sy - halfHeight > viewHeight: continue
    gfx.vis.add addr article
  gfx.vis.sort(proc(x, y: ptr Article): int =
    proc rank(article: ptr Article): int = (if article.isHero: 1 else: 0)
    cmp(rank(x), rank(y)))
  let detail = cam.zoom >= 0.8
  rtIdentity(gfx.rt)
  drawArcs(gfx, s, animation, now)
  var top: seq[ptr Article]
  for article in gfx.vis:
    if article.id == s.hoveredArticleId or article.id == s.selectedArticleId:
      top.add article
      continue
    let topLeft = ((article.worldX - article.width.float / 2 - cam.x) * cam.zoom + viewWidth / 2,
              (article.worldY - article.height.float / 2 - cam.y) * cam.zoom + viewHeight / 2)
    drawCard(gfx, s, article, now, animation, detail, topLeft)
  for article in top:
    let topLeft = ((article.worldX - article.width.float / 2 - cam.x) * cam.zoom + viewWidth / 2,
              (article.worldY - article.height.float / 2 - cam.y) * cam.zoom + viewHeight / 2)
    drawCard(gfx, s, article, now, animation, detail, topLeft)
  rtIdentity(gfx.rt)

proc lodOf*(zoom: float): int = (if zoom < 0.3: 1 elif zoom < 0.8: 2 else: 3)

proc drawFrame*(gfx: var Gfx, s: var CanvasState, now: float): bool =
  ## Renders one frame. Returns true while an animation needs continuous redraw.
  if gfx.rt == nil:
    recoverDevice(gfx)
    if gfx.rt == nil: return false
  gfx.wantImages.setLen(0)
  s.viewW = gfx.w
  s.viewH = gfx.h
  let zoom = s.camera.zoom
  rtBeginDraw(gfx.rt)
  rtIdentity(gfx.rt)
  rtClear(gfx.rt, Bg)
  let blobA = 1.0 - 0.8 * smooth(0.3, 0.7, zoom)
  let labelA = 1.0 - smooth(0.26, 0.42, zoom)
  let cardA = smooth(0.2, 0.34, zoom)
  drawTimeGrid(gfx, s, now, 1.0)
  drawBlobs(gfx, s, now, blobA, labelA)
  if cardA > 0.01: drawCards(gfx, s, now, cardA)
  # ---- HUD
  rtIdentity(gfx.rt)
  gfx.txt("SpatialNews", 700, 16, 16, 12, 220, 24, color(0.95, 0.97, 1, 0.95), wrap = false)
  gfx.txt(gfx.status, 400, 12, 16, gfx.h.float32 - 26, gfx.w.float32 - 200, 18, color(0.7, 0.76, 0.88, 0.8), wrap = false)
  gfx.txt("LOD " & $lodOf(zoom) & "  \xC2\xB7  " & formatFloat(zoom, ffDecimal, 2) & "x  \xC2\xB7  " &
        formatFloat(gfx.fps, ffDecimal, 0) & " fps", 400, 12, gfx.w.float32 - 230, 14, 214, 18,
        color(0.7, 0.76, 0.88, 0.8), align = 1, wrap = false)
  let drawResult = rtEndDraw(gfx.rt)
  if drawResult == D2DERR_RECREATE_TARGET: recoverDevice(gfx)
  # pulsing rings need continuous redraw in the macro/cluster view
  result = zoom < 0.55
