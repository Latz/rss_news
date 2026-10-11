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

proc hsv(h, s, v: float32): DColor =
  let i = int(floor(h * 6)) mod 6
  let f = h * 6 - floor(h * 6)
  let p = v * (1 - s)
  let q = v * (1 - f * s)
  let t = v * (1 - (1 - f) * s)
  case i
  of 0: color(v, t, p)
  of 1: color(q, v, p)
  of 2: color(p, v, t)
  of 3: color(p, q, v)
  of 4: color(t, p, v)
  else: color(v, p, q)

proc withA(c: DColor, a: float32): DColor = DColor(r: c.r, g: c.g, b: c.b, a: c.a * a)

proc smooth(a, b, x: float): float =
  let t = clamp((x - a) / (b - a), 0.0, 1.0)
  t * t * (3 - 2 * t)

# ------------------------------------------------------------------ resources
proc releaseTargetResources(g: var Gfx) =
  for f in g.fmts.values: comRelease(f)
  g.fmts.clear()
  for e in g.bitmaps.values: comRelease(e.bmp)
  g.bitmaps.clear()
  for i in 0 ..< g.radial.len:
    comRelease(g.radial[i])
    g.radial[i] = nil
  comRelease(g.brush)
  g.brush = nil
  comRelease(g.rt)
  g.rt = nil

proc createTarget(g: var Gfx): bool =
  if d2dCreateHwndTarget(g.d2d, g.hwnd, g.w.uint32, g.h.uint32, g.rt) < 0 or g.rt == nil:
    return false
  rtSetTextAA(g.rt, 2)
  if rtSolidBrush(g.rt, color(1, 1, 1), g.brush) < 0: return false
  for i in 0 ..< 10:
    let c = g.palette[i]
    let stops = [DStop(pos: 0, col: withA(c, 0.62)), DStop(pos: 0.5, col: withA(c, 0.24)),
                 DStop(pos: 1, col: withA(c, 0))]
    var coll: ComPtr
    if rtGradientStops(g.rt, stops, coll) < 0: return false
    discard rtRadialBrush(g.rt, DRadialProps(rx: 100, ry: 100), coll, g.radial[i])
    comRelease(coll)
  true

proc initGfx*(g: var Gfx, hwnd: pointer, w, h: int): bool =
  g.hwnd = hwnd
  g.w = max(1, w)
  g.h = max(1, h)
  for i in 0 ..< 10: g.palette[i] = hsv((i.float32 * 0.1 + 0.55) mod 1.0, 0.55, 0.98)
  g.d2d = d2dCreateFactory()
  g.dw = dwCreateFactory()
  if g.d2d == nil or g.dw == nil: return false
  createTarget(g)

proc resizeGfx*(g: var Gfx, w, h: int) =
  g.w = max(1, w)
  g.h = max(1, h)
  if g.rt != nil: rtResize(g.rt, g.w.uint32, g.h.uint32)

proc recoverDevice(g: var Gfx) =
  releaseTargetResources(g)
  g.deviceLost = true
  discard createTarget(g)

proc hasBitmap*(g: Gfx, id: string): bool = id in g.bitmaps

proc uploadBitmap*(g: var Gfx, id: string, w, h: int, px: string) =
  if g.rt == nil or px.len < w * h * 4 or id in g.bitmaps: return
  var bmp: ComPtr
  if rtCreateBitmap(g.rt, w.uint32, h.uint32, unsafeAddr px[0], (w * 4).uint32, bmp) >= 0 and bmp != nil:
    g.bitmaps[id] = (bmp, w, h)

# ------------------------------------------------------------------ text
proc fmt(g: var Gfx, weight: uint32, size: float32, wrap: bool, align: uint32): ComPtr =
  let q = max(1, int(round(size * 2)))
  let key = weight.int * 100000 + q * 8 + (if wrap: 0 else: 4) + align.int
  if key in g.fmts: return g.fmts[key]
  var f: ComPtr
  if dwTextFormat(g.dw, FontFamily, weight, q.float32 / 2, (if wrap: 0'u32 else: 1'u32), align, f) < 0:
    return nil
  g.fmts[key] = f
  f

proc col(g: var Gfx, c: DColor): ComPtr =
  brushSetColor(g.brush, c)
  g.brush

proc txt(g: var Gfx, s: string, weight: uint32, size: float32, x, y, w, h: float32, c: DColor,
         align = 0'u32, wrap = true) =
  if s.len == 0 or c.a <= 0.02: return
  let f = g.fmt(weight, size, wrap, align)
  if f == nil: return
  rtDrawText(g.rt, toW(s), f, rect(x, y, x + w, y + h), g.col(c), true)

proc fitText(s: string, maxChars: int): string =
  if maxChars < 4: return ""
  if s.len <= maxChars: return s
  var cut = maxChars - 1
  while cut > 0 and (s[cut].ord and 0xC0) == 0x80: dec cut
  s[0 ..< cut].strip(leading = false) & "\xE2\x80\xA6"

proc ageStr(sec: int64): string =
  if sec < 90: "now"
  elif sec < 3600: $(sec div 60) & "m"
  elif sec < 86400: $(sec div 3600) & "h"
  else: $(sec div 86400) & "d"

proc pill(g: var Gfx, s: string, x, y, size: float32, fill, tc: DColor): float32 =
  let w = s.runeLen.float32 * size * 0.56 + size * 1.2
  let h = size * 1.65
  rtFillRound(g.rt, rect(x, y, x + w, y + h), h / 2, g.col(fill))
  g.txt(s, 600, size, x + size * 0.6, y + (h - size * 1.3) / 2, w, h, tc, wrap = false)
  w

proc dots(g: var Gfx, n: int, xRight, y, r: float32, on, off: DColor) =
  for i in 0 ..< 5:
    let cx = xRight - r - i.float32 * (r * 2.7)
    rtFillEllipse(g.rt, pt(cx, y), r, r, g.col(if 4 - i < n: on else: off))

# ------------------------------------------------------------------ layers
proc drawTimeGrid(g: var Gfx, s: var CanvasState, now: float, alpha: float) =
  let cam = s.camera
  let vw = s.viewW.float
  let vh = s.viewH.float
  const spans = [900, 1800, 3600, 3 * 3600, 6 * 3600, 12 * 3600, 86400, 3 * 86400, 7 * 86400]
  var span = spans[^1]
  for sp in spans:
    if sp.float / 3600 * XPerHour * cam.zoom >= 120:
      span = sp
      break
  let leftW = cam.x - vw / 2 / cam.zoom
  let rightW = cam.x + vw / 2 / cam.zoom
  let tL = s.t0 + leftW / XPerHour * 3600
  let tR = s.t0 + rightW / XPerHour * 3600
  var t = floor(tL / span.float) * span.float
  var n = 0
  while t <= tR and n < 80:
    let wx = (t - s.t0) / 3600 * XPerHour
    let sx = ((wx - cam.x) * cam.zoom + vw / 2).float32
    rtDrawLine(g.rt, pt(sx, 0), pt(sx, vh.float32), g.col(color(1, 1, 1, 0.045 * alpha.float32)), 1)
    var label: string
    try:
      let d = fromUnix(t.int64).local
      label = if span >= 86400 or (d.hour == 0 and d.minute == 0): d.format("ddd dd MMM")
              else: d.format("HH:mm")
    except CatchableError: label = ""
    g.txt(label, 400, 11, sx + 5, 46, 120, 16, color(0.62, 0.68, 0.80, 0.55 * alpha.float32), wrap = false)
    t += span.float
    inc n
  # "now" marker
  let nx = (((now - s.t0) / 3600 * XPerHour - cam.x) * cam.zoom + vw / 2).float32
  if nx > -10 and nx < vw.float32 + 10:
    rtDrawLine(g.rt, pt(nx, 0), pt(nx, vh.float32), g.col(color(1.0, 0.55, 0.35, 0.28 * alpha.float32)), 1.5)
    g.txt("NOW", 700, 10.5, nx + 5, 62, 60, 14, color(1.0, 0.62, 0.45, 0.8 * alpha.float32), wrap = false)

proc drawBlobs(g: var Gfx, s: var CanvasState, now: float, alpha: float, labelAlpha: float) =
  let cam = s.camera
  let vw = s.viewW.float
  let vh = s.viewH.float
  for cl in s.clusters.values:
    if cl.articles.len == 0 or cl.minX > cl.maxX: continue
    let (cx, cy) = worldToScreen(cam, s.viewW, s.viewH, (cl.minX + cl.maxX) / 2, (cl.minY + cl.maxY) / 2)
    let imp = cl.importanceScore.float
    let rx = max((cl.maxX - cl.minX) / 2 * cam.zoom * 1.3, 26 + 4 * imp)
    let ry = max((cl.maxY - cl.minY) / 2 * cam.zoom * 1.7, 22 + 3 * imp)
    if cx + rx < 0 or cx - rx > vw or cy + ry < 0 or cy - ry > vh: continue
    let b = g.radial[s.islands[cl.islandIdx].colorIdx]
    radialSetCenter(b, pt(cx.float32, cy.float32))
    radialSetRadii(b, rx.float32, ry.float32)
    brushSetOpacity(b, (alpha * (0.45 + 0.055 * imp)).float32)
    rtFillEllipse(g.rt, pt(cx.float32, cy.float32), rx.float32, ry.float32, b)
  # pulsating rings for stories younger than 30 minutes
  let phase0 = (now * 0.7) mod 1.0
  for cl in s.clusters.values:
    if now - cl.newestAt.float > 1800 or cl.articles.len == 0 or cl.minX > cl.maxX: continue
    let (cx, cy) = worldToScreen(cam, s.viewW, s.viewH, cl.centroidX, cl.centroidY)
    if cx < -60 or cx > vw + 60 or cy < -60 or cy > vh + 60: continue
    let acc = g.palette[s.islands[cl.islandIdx].colorIdx]
    rtFillEllipse(g.rt, pt(cx.float32, cy.float32), 4.5, 4.5, g.col(withA(acc, alpha.float32)))
    for k in 0 .. 1:
      let ph = (phase0 + k.float * 0.5) mod 1.0
      rtDrawEllipse(g.rt, pt(cx.float32, cy.float32), (8 + 30 * ph).float32, (8 + 30 * ph).float32,
                    g.col(color(1, 0.72, 0.5, ((1 - ph) * 0.85 * alpha).float32)), 2)
  # island labels (kept inside the viewport while visible; most important placed first, no overlaps)
  if labelAlpha > 0.02:
    var placed: seq[DRect]
    for isl in s.islands:
      if isl.minX > isl.maxX: continue
      let (l, t) = worldToScreen(cam, s.viewW, s.viewH, isl.minX, isl.minY)
      let (r, b) = worldToScreen(cam, s.viewW, s.viewH, isl.maxX, isl.maxY)
      if r < 0 or l > vw or b < 0 or t > vh: continue
      if r - l < 50 and b - t < 30: continue
      let (ccx, ccy) = worldToScreen(cam, s.viewW, s.viewH, isl.centerX, isl.centerY)
      let cxs = clamp(ccx, max(l + 60, 110.0), min(r - 60, vw - 110))
      let cys = clamp(ccy, max(t + 20, 90.0), min(b - 20, vh - 70))
      let lw = (isl.label.runeLen.float * 22 * 0.56).float32 + 24
      let box = rect(cxs.float32 - lw / 2, cys.float32 - 28, cxs.float32 + lw / 2, cys.float32 + 30)
      var clash = false
      for p in placed:
        if box.l < p.r and p.l < box.r and box.t < p.b and p.t < box.b:
          clash = true
          break
      if clash: continue
      placed.add box
      let acc = g.palette[isl.colorIdx]
      let la = labelAlpha.float32
      g.txt(isl.label, 700, 22, (cxs - 200).float32, (cys - 22).float32, 400, 30,
            color(0.97, 0.98, 1, 0.96 * la), align = 2, wrap = false)
      g.txt($isl.clusters.len & (if isl.clusters.len == 1: " story" else: " stories") & " · " &
            $isl.articleCount & " articles", 400, 12.5,
            (cxs - 200).float32, (cys + 8).float32, 400, 18, withA(acc, 0.95 * la), align = 2, wrap = false)

proc cardKindStyle(k: ArticleKind): (string, DColor) =
  case k
  of akBreaking: ("BREAKING", color(0.90, 0.22, 0.25))
  of akAnalysis: ("ANALYSIS", color(0.52, 0.38, 0.88))
  of akRoundup: ("ROUNDUP", color(0.25, 0.60, 0.72))
  of akSponsored: ("SPONSORED", color(0.45, 0.47, 0.52))
  else: ("", color(0, 0, 0))

proc drawCard(g: var Gfx, s: var CanvasState, a: ptr Article, now: float, ac: float,
              detail: bool, tl: (float, float)) =
  let zoom = s.camera.zoom
  let z = zoom.float32
  rtSetTransform(g.rt, DMatrix(m11: z, m22: z, dx: tl[0].float32, dy: tl[1].float32))
  let w = a.width
  let h = a.height
  let cl = s.clusters.getOrDefault(a.clusterId)
  let ci = if cl.islandIdx < s.islands.len: s.islands[cl.islandIdx].colorIdx else: 0
  let acc = g.palette[ci]
  let hov = a.id == s.hoveredArticleId
  let sel = a.id == s.selectedArticleId
  let af = ac.float32
  rtFillRound(g.rt, rect(0, 0, w, h), 10, g.col(withA(if a.isHero: CardFillHero else: CardFill, af * 0.97)))
  rtFillRound(g.rt, rect(0, 0, w, h), 10, g.col(withA(acc, 0.07 * af)))
  rtFillRect(g.rt, rect(0, 12, 4, h - 12), g.col(withA(acc, 0.9 * af)))
  let bw = if sel: 3.0'f32 elif a.isHero or hov: 2.0'f32 else: 1.2'f32
  let bc = if sel: color(1, 1, 1, 0.95) elif hov: color(1, 1, 1, 0.65)
           elif a.isHero: withA(acc, 0.85) else: color(1, 1, 1, 0.11)
  rtDrawRound(g.rt, rect(0.5, 0.5, w - 0.5, h - 0.5), 10, g.col(withA(bc, af)), bw)
  let (kindLabel, kindCol) = cardKindStyle(a.kind)
  let age = max(0'i64, now.int64 - a.publishedAt)
  let pubName = a.publisher.name
  let imp = clamp(int(round(a.importanceScore / 2)), 1, 5)

  if not detail:
    # ---- LOD 2: headline, publisher pill, score dots, age
    let fh = clamp(12.5 / zoom, 17.0, 34.0).float32
    let bodyH = h - 14 - 56
    let lines = max(1, int(bodyH / (fh * 1.28)))
    let cpl = (w - 34) / (fh * 0.57)
    g.txt(fitText(a.title, int(cpl * lines.float32 * 0.9)), 700, fh, 18, 14, w - 34, bodyH, withA(TextMain, af))
    let ps = clamp(10.5 / zoom, 12.0, 22.0).float32
    let py = h - ps * 1.65 - 12
    let pw = g.pill(fitText(pubName, 20), 18, py, ps, withA(acc, 0.28 * af), withA(TextMain, af))
    g.txt(ageStr(age), 400, ps, 18 + pw + 10, py + ps * 0.2, 90, ps * 1.6, withA(TextDim, af), wrap = false)
    g.dots(imp, w - 14, py + ps * 0.82, ps * 0.3, withA(acc, af), color(1, 1, 1, 0.14 * af))
    if kindLabel.len > 0:
      discard g.pill(kindLabel, 16, -ps * 0.85, ps * 0.85, withA(kindCol, af), color(1, 1, 1, af))
  else:
    # ---- LOD 3: image/band, headline, summary, publishers, score
    let sc = w / 320
    let ih = (if a.isHero: 108'f32 else: 84'f32)
    rtPushClip(g.rt, rect(2, 2, w - 2, ih))
    if a.id in g.bitmaps:
      let e = g.bitmaps[a.id]
      let dstA = (w - 4) / (ih - 2)
      let srcA = e.w.float32 / e.h.float32
      var src = rect(0, 0, e.w.float32, e.h.float32)
      if srcA > dstA:
        let nw = e.h.float32 * dstA
        src.l = (e.w.float32 - nw) / 2
        src.r = src.l + nw
      else:
        let nh = e.w.float32 / dstA
        src.t = (e.h.float32 - nh) / 3
        src.b = src.t + nh
      rtDrawBitmap(g.rt, e.bmp, rect(2, 2, w - 2, ih), af, src)
    else:
      rtFillRect(g.rt, rect(2, 2, w - 2, ih), g.col(withA(acc, 0.20 * af)))
      g.txt(a.category.toUpperAscii, 700, 12 * sc, 16, ih / 2 - 9, w - 32, 20, withA(acc, 0.8 * af), wrap = false)
      if a.id notin s.imgState or s.imgState[a.id] == 0:
        if g.wantImages.len < 8: g.wantImages.add a.id
    rtPopClip(g.rt)
    if kindLabel.len > 0:
      discard g.pill(kindLabel, 10, 10, 10 * sc, withA(kindCol, af), color(1, 1, 1, af))
    g.dots(imp, w - 12, 18, 4 * sc, withA(acc, af), color(0, 0, 0, 0.45 * af))
    let fs = (if a.isHero: 18.0'f32 else: 15.0'f32)
    let tlines = 2
    let tY = ih + 9
    let tH = fs * 1.3 * tlines.float32
    g.txt(fitText(a.title, int((w - 32) / (fs * 0.57) * tlines.float32 * 0.9)), 700, fs, 16, tY, w - 30, tH,
          withA(TextMain, af))
    let sY = tY + tH + 3
    let sH = h - 36 - sY
    if sH > 14 and a.summary.len > 0:
      let sfs = 12'f32 * sc
      let slines = max(1, int(sH / (sfs * 1.3)))
      g.txt(fitText(a.summary, int((w - 32) / (sfs * 0.52) * slines.float32 * 0.9)), 400, sfs, 16, sY, w - 30, sH,
            withA(TextDim, af))
    # footer: publishers (lead first), age
    let fy = h - 28
    var px = 16'f32
    let psz = 10.5'f32
    px += g.pill(fitText(pubName, 18), px, fy, psz, withA(acc, 0.32 * af), withA(TextMain, af)) + 6
    var shown = 1
    for p in cl.publishers:
      if p == pubName: continue
      if shown >= 3 or px > w - 120: break
      px += g.pill(fitText(p, 14), px, fy, psz, color(1, 1, 1, 0.08 * af), withA(TextDim, af)) + 6
      inc shown
    let extra = cl.publishers.len - shown
    if extra > 0:
      g.txt("+" & $extra, 600, psz, px, fy + 2, 40, 18, withA(TextDim, af), wrap = false)
    g.txt(ageStr(age), 400, 11, w - 66, fy + 2, 54, 18, withA(TextDim, af), align = 1, wrap = false)

proc hitTest*(s: var CanvasState, sx, sy: float): string =
  let (wx, wy) = screenToWorld(s.camera, s.viewW, s.viewH, sx, sy)
  var heroHit = ""
  for a in s.articles.values:
    if abs(wx - a.worldX) <= a.width.float / 2 and abs(wy - a.worldY) <= a.height.float / 2:
      if a.isHero: heroHit = a.id
      else: result = a.id
  if heroHit.len > 0: result = heroHit

proc drawArcs(g: var Gfx, s: var CanvasState, ac: float, now: float) =
  let cam = s.camera
  let vw = s.viewW.float
  let vh = s.viewH.float
  var drawn = 0
  for cl in s.clusters.values:
    if cl.articles.len < 2 or cl.leadId.len == 0: continue
    if cl.maxX < cam.x - vw / 2 / cam.zoom or cl.minX > cam.x + vw / 2 / cam.zoom: continue
    if cl.maxY < cam.y - vh / 2 / cam.zoom or cl.minY > cam.y + vh / 2 / cam.zoom: continue
    let lead = addr s.articles[cl.leadId]
    let (hx, hy) = worldToScreen(cam, s.viewW, s.viewH, lead.worldX, lead.worldY)
    let acc = g.palette[s.islands[cl.islandIdx].colorIdx]
    for id in cl.articles:
      if id == cl.leadId or drawn > 400: continue
      let a = addr s.articles[id]
      let (ax, ay) = worldToScreen(cam, s.viewW, s.viewH, a.worldX, a.worldY)
      let dx = ax - hx
      let bend = clamp(abs(dx) * 0.45, 20.0, 220.0) * (if dx >= 0: 1.0 else: -1.0)
      var geo, sink: ComPtr
      if d2dCreatePath(g.d2d, geo) < 0 or geo == nil: continue
      if geoOpen(geo, sink) >= 0 and sink != nil:
        sinkBegin(sink, pt(hx.float32, hy.float32), false)
        sinkBezier(sink, pt((hx + bend).float32, hy.float32), pt((ax - bend).float32, ay.float32),
                   pt(ax.float32, ay.float32))
        sinkEnd(sink, false)
        sinkClose(sink)
        rtDrawGeometry(g.rt, geo, g.col(withA(acc, 0.42 * ac.float32)), 1.8)
        inc drawn
      comRelease(sink)
      comRelease(geo)

proc drawCards(g: var Gfx, s: var CanvasState, now: float, ac: float) =
  let cam = s.camera
  let vw = s.viewW.float
  let vh = s.viewH.float
  g.vis.setLen(0)
  for a in s.articles.mvalues:
    let hw = a.width.float / 2 * cam.zoom
    let hh = a.height.float / 2 * cam.zoom
    let (sx, sy) = worldToScreen(cam, s.viewW, s.viewH, a.worldX, a.worldY)
    if sx + hw < 0 or sx - hw > vw or sy + hh < 0 or sy - hh > vh: continue
    g.vis.add addr a
  g.vis.sort(proc(x, y: ptr Article): int =
    proc rank(a: ptr Article): int = (if a.isHero: 1 else: 0)
    cmp(rank(x), rank(y)))
  let detail = cam.zoom >= 0.8
  rtIdentity(g.rt)
  drawArcs(g, s, ac, now)
  var top: seq[ptr Article]
  for a in g.vis:
    if a.id == s.hoveredArticleId or a.id == s.selectedArticleId:
      top.add a
      continue
    let tl = ((a.worldX - a.width.float / 2 - cam.x) * cam.zoom + vw / 2,
              (a.worldY - a.height.float / 2 - cam.y) * cam.zoom + vh / 2)
    drawCard(g, s, a, now, ac, detail, tl)
  for a in top:
    let tl = ((a.worldX - a.width.float / 2 - cam.x) * cam.zoom + vw / 2,
              (a.worldY - a.height.float / 2 - cam.y) * cam.zoom + vh / 2)
    drawCard(g, s, a, now, ac, detail, tl)
  rtIdentity(g.rt)

proc lodOf*(zoom: float): int = (if zoom < 0.3: 1 elif zoom < 0.8: 2 else: 3)

proc drawFrame*(g: var Gfx, s: var CanvasState, now: float): bool =
  ## Renders one frame. Returns true while an animation needs continuous redraw.
  if g.rt == nil:
    recoverDevice(g)
    if g.rt == nil: return false
  g.wantImages.setLen(0)
  s.viewW = g.w
  s.viewH = g.h
  let zoom = s.camera.zoom
  rtBeginDraw(g.rt)
  rtIdentity(g.rt)
  rtClear(g.rt, Bg)
  let blobA = 1.0 - 0.8 * smooth(0.3, 0.7, zoom)
  let labelA = 1.0 - smooth(0.26, 0.42, zoom)
  let cardA = smooth(0.2, 0.34, zoom)
  drawTimeGrid(g, s, now, 1.0)
  drawBlobs(g, s, now, blobA, labelA)
  if cardA > 0.01: drawCards(g, s, now, cardA)
  # ---- HUD
  rtIdentity(g.rt)
  g.txt("SpatialNews", 700, 16, 16, 12, 220, 24, color(0.95, 0.97, 1, 0.95), wrap = false)
  g.txt(g.status, 400, 12, 16, g.h.float32 - 26, g.w.float32 - 200, 18, color(0.7, 0.76, 0.88, 0.8), wrap = false)
  g.txt("LOD " & $lodOf(zoom) & "  \xC2\xB7  " & formatFloat(zoom, ffDecimal, 2) & "x  \xC2\xB7  " &
        formatFloat(g.fps, ffDecimal, 0) & " fps", 400, 12, g.w.float32 - 230, 14, 214, 18,
        color(0.7, 0.76, 0.88, 0.8), align = 1, wrap = false)
  let hr = rtEndDraw(g.rt)
  if hr == D2DERR_RECREATE_TARGET: recoverDevice(g)
  # pulsing rings need continuous redraw in the macro/cluster view
  result = zoom < 0.55
