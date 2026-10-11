## Shared UI plumbing (click targets, small drawing helpers) and the reading-habit drawer (key H),
## `include`d into echochamber.nim (they share its drawing state and helpers).
## The drawer shows the filter-bubble index, the tone/publisher mix of what was read vs. what was on offer,
## and suggestions from the other side. Everything clickable registers a rectangle in `hits` while it draws.

type
  HitKind = enum hkRow, hkDot, hkArticle, hkSort, hkMenu, hkMenuItem, hkClose, hkOk, hkCancel, hkTab, hkProvider, hkModel, hkField, hkReveal, hkDropdown, hkTest, hkFeedOn, hkFeedDel, hkFeedAdd, hkDaemon
  Dialog = enum dlgNone, dlgSettings, dlgAbout, dlgDebug
  Hit = object
    r: D2DRect
    kind: HitKind
    idx: int                ## hkRow: row index; hkDot / hkArticle: pts index
    aux: int                ## hkDot: row index of the story the dot belongs to

var
  hits: seq[Hit]
  drawerHitStart = 0        ## hits from this index on belong to the drawer (drawn last, on top)
  habitsOpen = false
  habitStats: HabitStats
  menuOpen = false          ## the hamburger's dropdown (settingsmenu.nim)
  dialog = dlgNone          ## the modal window in front of everything

const
  drawerW = 450'f32
  menuItems = ["Settings", "About", "Debug", "Quit"]

proc inRect(r: D2DRect, x, y: float32): bool = x >= r.left and x <= r.right and y >= r.top and y <= r.bottom

proc drawerRect(): D2DRect =
  rect(winW - drawerW - 12, headerH, drawerW, max(120'f32, winH - headerH - footerH - 8))

proc menuPopupRect(): D2DRect = rect(10, 42, 170, float32(menuItems.len) * 30 + 10)

proc dialogRect(): D2DRect =
  ## Centered; the settings window is taller than the about window.
  let w = if dialog == dlgAbout: 460'f32 else: 640'f32
  let h = if dialog == dlgAbout: 285'f32 elif dialog == dlgDebug: min(460'f32, max(200'f32, winH - 60))
          else: min(540'f32, max(200'f32, winH - 60))
  rect(max(0'f32, (winW - w) / 2), max(10'f32, (winH - h) / 2), w, h)

proc panelCaptures(x, y: float32): bool =
  ## A dialog is modal: it takes the whole window.
  dialog != dlgNone or (menuOpen and inRect(menuPopupRect(), x, y)) or (habitsOpen and inRect(drawerRect(), x, y))

proc panelAt(x, y: float32): int =
  ## Topmost click target under (x, y); under the open drawer only the drawer's own targets count.
  let lo = if panelCaptures(x, y): drawerHitStart else: 0
  for i in countdown(hits.high, lo):
    if inRect(hits[i].r, x, y): return i
  -1

proc hotIn(r: D2DRect, inDrawer = false): bool =
  inRect(r, mouseX, mouseY) and (inDrawer or not panelCaptures(mouseX, mouseY))

proc addHit(r, clip: D2DRect, kind: HitKind, idx: int, aux = 0) =
  ## Registers `r` cut to `clip`, so scrolled-away parts of a row are not clickable.
  let c = D2DRect(left: max(r.left, clip.left), top: max(r.top, clip.top),
                  right: min(r.right, clip.right), bottom: min(r.bottom, clip.bottom))
  if c.right > c.left and c.bottom > c.top: hits.add Hit(r: c, kind: kind, idx: idx, aux: aux)

proc withA(c: D2DColor, a: float32): D2DColor = D2DColor(r: c.r, g: c.g, b: c.b, a: a)

proc f2(x: float32): string = formatFloat(x, ffDecimal, 2)

proc bar(x, y, w, h: float32, frac: float32, c: D2DColor, fromCenter = false) =
  ## Track with a filled part; fromCenter: frac in -1..1 grows left or right from the middle.
  fillC(rect(x, y, w, h), theme.grid)
  if fromCenter:
    let mid = x + w / 2
    let len = clamp(frac, -1'f32, 1'f32) * w / 2
    fillC(rect(min(mid, mid + len), y, abs(len), h), c)
    fillC(rect(mid - 0.5, y - 2, 1, h + 4), theme.gridStrong)
  else:
    fillC(rect(x, y, w * clamp(frac, 0'f32, 1'f32), h), c)

proc scoreColor(score: int): D2DColor =
  if score < 0: theme.faint
  elif score < 25: theme.optimist
  elif score < 55: rgb(0xE0A800)
  else: theme.sceptic

proc drawHabits() =
  let dr = drawerRect()
  fillRound(rt, dr, 12, (setColor(br, theme.tipBg); br))
  setColor(br, theme.tipBorder)
  strokeRound(rt, dr, 12, 1, br)
  let x0 = dr.left + 18
  let w = drawerW - 36
  var y = dr.top + 14
  text("Reading habits  ·  last " & $habitStats.windowDays & " days", fTitle, rect(x0, y, w - 40, 22), theme.text)
  text("H", fAxisR, rect(dr.right - 50, y + 3, 32, 16), theme.faint)
  y += 30
  if habitStats.readCount == 0:
    text("Click articles to read them. The monitor then shows how one-sided your reading is compared with " &
         "what was on offer, and suggests the other side.", fSmall, rect(x0, y, w, 64), theme.dim)
    return
  # bubble index
  let sc = habitStats.score
  text(if sc < 0: "–" else: $sc, fBig, rect(x0, y, 96, 38), scoreColor(sc))
  text(if sc < 0: "Need " & $MinReads & " reads (have " & $habitStats.readCount & ")"
       elif sc < 25: "Open reading"
       elif sc < 55: "Somewhat narrow"
       else: "Narrow – filter bubble risk", fTitle, rect(x0 + 100, y + 8, w - 100, 22), scoreColor(sc))
  y += 42
  bar(x0, y, w, 7, if sc < 0: 0'f32 else: float32(sc) / 100, scoreColor(sc))
  text("filter-bubble index   0 = open … 100 = narrow", fAxisL, rect(x0, y + 11, w, 14), theme.faint)
  y += 34
  text("Read " & $habitStats.readCount & " articles  ·  mean tone " & f2(habitStats.meanReadX) & "  (on offer " &
       f2(habitStats.meanAllX) & ")", fSmall, rect(x0, y, w, 16), theme.dim)
  text("Fact density read " & f2(habitStats.meanReadY) & "  (on offer " & f2(habitStats.meanAllY) & ")",
       fSmall, rect(x0, y + 17, w, 16), theme.dim)
  text("Publisher diversity " & $int(habitStats.diversity * 100) & " %  ·  stories compared " & $habitStats.storiesCompared &
       " of " & $habitStats.storiesRead, fSmall, rect(x0, y + 34, w, 16), theme.dim)
  y += 62
  # tone histogram
  text("Tone: read (blue) vs. on offer (grey)", fQuad, rect(x0, y, w, 16), theme.dim)
  y += 22
  var allTotal = 0
  for c in habitStats.allHist: allTotal += c
  var maxFrac = 0.01'f32
  for b in 0 .. 9:
    if allTotal > 0: maxFrac = max(maxFrac, float32(habitStats.allHist[b]) / float32(allTotal))
    maxFrac = max(maxFrac, float32(habitStats.readHist[b]) / float32(habitStats.readCount))
  let chartH = 60'f32
  let bw = w / 10
  for b in 0 .. 9:
    let af = if allTotal > 0: float32(habitStats.allHist[b]) / float32(allTotal) else: 0'f32
    let rf = float32(habitStats.readHist[b]) / float32(habitStats.readCount)
    let ah = chartH * af / maxFrac
    let rh = chartH * rf / maxFrac
    fillC(rect(x0 + float32(b) * bw + 2, y + chartH - ah, bw / 2 - 2, ah), rgb(0x8A92A3, 0.55))
    fillC(rect(x0 + float32(b) * bw + bw / 2, y + chartH - rh, bw / 2 - 2, rh), theme.accent)
  fillC(rect(x0, y + chartH, w, 1), theme.gridStrong)
  text("sceptical", fAxisL, rect(x0, y + chartH + 3, 100, 14), theme.faint)
  text("optimistic", fAxisR, rect(x0 + w - 100, y + chartH + 3, 100, 14), theme.faint)
  y += chartH + 26
  # publishers
  text("Publishers you read  (bar = your share, tick = share of offer)", fQuad, rect(x0, y, w, 16), theme.dim)
  y += 22
  for i in 0 ..< min(5, habitStats.publishers.len):
    let pb = habitStats.publishers[i]
    text(pb.domain, fSmall, rect(x0, y, 150, 16), theme.text)
    let share = float32(pb.reads) / float32(habitStats.readCount)
    bar(x0 + 156, y + 5, w - 156 - 36, 7, share, theme.accent)
    if allTotal > 0:
      let tx = x0 + 156 + (w - 156 - 36) * clamp(float32(pb.avail) / float32(allTotal), 0'f32, 1'f32)
      fillC(rect(tx - 0.5, y + 2, 1.5, 13), theme.text)
    text($int(share * 100) & "%", fAxisR, rect(x0 + w - 34, y, 34, 16), theme.dim)
    y += 20
  y += 8
  # suggestions
  if habitStats.suggestions.len > 0:
    text("Widen your view", fQuad, rect(x0, y, w, 16), theme.dim)
    y += 22
    for s in habitStats.suggestions:
      if not idToIdx.hasKey(s.id): continue
      let pi = int(idToIdx[s.id])
      let r = rect(x0, y, w, 46)
      if hotIn(r, true): fillRound(rt, r, 8, (setColor(br, theme.grid); br))
      text(cut(s.title, 70), fSmall, rect(x0 + 8, y + 4, w - 16, 16), theme.text)
      text(s.domain & "  ·  tone " & f2(s.x) & "  ·  " & cut(s.reason, 54), fAxisL, rect(x0 + 8, y + 24, w - 16, 14), theme.faint)
      hits.add Hit(r: r, kind: hkArticle, idx: pi)
      y += 48
