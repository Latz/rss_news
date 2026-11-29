## Shared UI plumbing (click targets, small drawing helpers) and the reading-habit drawer (key H),
## `include`d into echochamber.nim (they share its drawing state and helpers).
## The drawer shows the filter-bubble index, the tone/publisher mix of what was read vs. what was on offer,
## and suggestions from the other side. Everything clickable registers a rectangle in `hits` while it draws.

type
  HitKind = enum hkRow, hkDot, hkArticle, hkSort, hkMenu, hkMenuItem, hkClose, hkOk, hkCancel, hkTab, hkProvider, hkModel, hkField, hkReveal, hkDropdown, hkTest, hkFeedOn, hkFeedDel, hkFeedAdd, hkDaemon
  Dialog = enum dlgNone, dlgSettings, dlgAbout, dlgDebug
  Hit = object
    r: Box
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

proc inRect(box: Box, x, y: float32): bool = x >= box.left and x <= box.right and y >= box.top and y <= box.bottom

proc drawerRect(): Box =
  rect(winW - drawerW - 12, headerH, drawerW, max(120'f32, winH - headerH - footerH - 8))

proc menuPopupRect(): Box = rect(10, 42, 170, float32(menuItems.len) * 30 + 10)

proc dialogRect(): Box =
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

proc hotIn(box: Box, inDrawer = false): bool =
  inRect(box, mouseX, mouseY) and (inDrawer or not panelCaptures(mouseX, mouseY))

proc addHit(box, clip: Box, kind: HitKind, idx: int, aux = 0) =
  ## Registers `r` cut to `clip`, so scrolled-away parts of a row are not clickable.
  let clipped = Box(left: max(box.left, clip.left), top: max(box.top, clip.top),
                  right: min(box.right, clip.right), bottom: min(box.bottom, clip.bottom))
  if clipped.right > clipped.left and clipped.bottom > clipped.top: hits.add Hit(r: clipped, kind: kind, idx: idx, aux: aux)

proc withA(color: Color, alpha: float32): Color = Color(r: color.r, g: color.g, b: color.b, a: alpha)

proc f2(x: float32): string = formatFloat(x, ffDecimal, 2)

proc bar(x, y, w, h: float32, frac: float32, color: Color, fromCenter = false) =
  ## Track with a filled part; fromCenter: frac in -1..1 grows left or right from the middle.
  fillC(rect(x, y, w, h), theme.grid)
  if fromCenter:
    let mid = x + w / 2
    let len = clamp(frac, -1'f32, 1'f32) * w / 2
    fillC(rect(min(mid, mid + len), y, abs(len), h), color)
    fillC(rect(mid - 0.5, y - 2, 1, h + 4), theme.gridStrong)
  else:
    fillC(rect(x, y, w * clamp(frac, 0'f32, 1'f32), h), color)

proc scoreColor(score: int): Color =
  if score < 0: theme.faint
  elif score < 25: theme.optimist
  elif score < 55: rgb(0xE0A800)
  else: theme.sceptic

proc drawHabits() =
  let drawerBox = drawerRect()
  fill(drawerBox, 12, theme.tipBg)
  stroke(drawerBox, 12, 1, theme.tipBorder)
  let x0 = drawerBox.left + 18
  let w = drawerW - 36
  var y = drawerBox.top + 14
  text("Reading habits  ·  last " & $habitStats.windowDays & " days", fTitle, rect(x0, y, w - 40, 22), theme.text)
  text("H", fAxisR, rect(drawerBox.right - 50, y + 3, 32, 16), theme.faint)
  y += 30
  if habitStats.readCount == 0:
    text("Click articles to read them. The monitor then shows how one-sided your reading is compared with " &
         "what was on offer, and suggests the other side.", fSmall, rect(x0, y, w, 64), theme.dim)
    return
  # bubble index
  let score = habitStats.score
  text(if score < 0: "–" else: $score, fBig, rect(x0, y, 96, 38), scoreColor(score))
  text(if score < 0: "Need " & $MinReads & " reads (have " & $habitStats.readCount & ")"
       elif score < 25: "Open reading"
       elif score < 55: "Somewhat narrow"
       else: "Narrow – filter bubble risk", fTitle, rect(x0 + 100, y + 8, w - 100, 22), scoreColor(score))
  y += 42
  bar(x0, y, w, 7, if score < 0: 0'f32 else: float32(score) / 100, scoreColor(score))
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
  for bucket in 0 .. 9:
    if allTotal > 0: maxFrac = max(maxFrac, float32(habitStats.allHist[bucket]) / float32(allTotal))
    maxFrac = max(maxFrac, float32(habitStats.readHist[bucket]) / float32(habitStats.readCount))
  const chartH = 60'f32
  let barWidth = w / 10
  for bucket in 0 .. 9:
    let allFraction = if allTotal > 0: float32(habitStats.allHist[bucket]) / float32(allTotal) else: 0'f32
    let readFraction = float32(habitStats.readHist[bucket]) / float32(habitStats.readCount)
    let allHeight = chartH * allFraction / maxFrac
    let readHeight = chartH * readFraction / maxFrac
    fillC(rect(x0 + float32(bucket) * barWidth + 2, y + chartH - allHeight, barWidth / 2 - 2, allHeight), rgb(0x8A92A3, 0.55))
    fillC(rect(x0 + float32(bucket) * barWidth + barWidth / 2, y + chartH - readHeight, barWidth / 2 - 2, readHeight), theme.accent)
  fillC(rect(x0, y + chartH, w, 1), theme.gridStrong)
  text("sceptical", fAxisL, rect(x0, y + chartH + 3, 100, 14), theme.faint)
  text("optimistic", fAxisR, rect(x0 + w - 100, y + chartH + 3, 100, 14), theme.faint)
  y += chartH + 26
  # publishers
  text("Publishers you read  (bar = your share, tick = share of offer)", fQuad, rect(x0, y, w, 16), theme.dim)
  y += 22
  for i in 0 ..< min(5, habitStats.publishers.len):
    let publisher = habitStats.publishers[i]
    text(publisher.domain, fSmall, rect(x0, y, 150, 16), theme.text)
    let share = float32(publisher.reads) / float32(habitStats.readCount)
    bar(x0 + 156, y + 5, w - 156 - 36, 7, share, theme.accent)
    if allTotal > 0:
      let tx = x0 + 156 + (w - 156 - 36) * clamp(float32(publisher.avail) / float32(allTotal), 0'f32, 1'f32)
      fillC(rect(tx - 0.5, y + 2, 1.5, 13), theme.text)
    text($int(share * 100) & "%", fAxisR, rect(x0 + w - 34, y, 34, 16), theme.dim)
    y += 20
  y += 8
  # suggestions
  if habitStats.suggestions.len > 0:
    text("Widen your view", fQuad, rect(x0, y, w, 16), theme.dim)
    y += 22
    for suggestion in habitStats.suggestions:
      if not idToIdx.hasKey(suggestion.id): continue
      let index = int(idToIdx[suggestion.id])
      let box = rect(x0, y, w, 46)
      if hotIn(box, true): fill(box, 8, theme.grid)
      text(cut(suggestion.title, 70), fSmall, rect(x0 + 8, y + 4, w - 16, 16), theme.text)
      text(suggestion.domain & "  ·  tone " & f2(suggestion.x) & "  ·  " & cut(suggestion.reason, 54), fAxisL, rect(x0 + 8, y + 24, w - 16, 14), theme.faint)
      hits.add Hit(r: box, kind: hkArticle, idx: index)
      y += 48
