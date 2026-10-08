## The two panes, `include`d into echochamber.nim after panels.nim:
##   left  - one row per story (the same event reported by >= 2 publishers) with a tone scale, then single articles
##   right - the selected story: most sceptical vs. most optimistic article, the wording that differs, every article

type
  SortMode = enum smDivided, smNewest, smSources, smUnread
  Row = object
    key: string               ## cluster id or article id: stable across rebuilds, identifies the selection
    ci: int                   ## cluster index, -1 for a single article
    members: seq[int32]       ## pts indices, ascending tone
    name, latest: string      ## story keywords / headline; for a single article its headline / publisher
    newest: int64
    minX, maxX: float32
    publishers, unread: int

const
  rowH = 68'f32
  sepH = 30'f32
  artH = 48'f32
  cardH = 262'f32
  sortNames = ["most divided", "newest", "most sources", "unread first"]
  dividedAt = 1.0'f32         ## tone spread from which a story counts as divided
  mixedAt = 0.6'f32

var
  rows: seq[Row]
  sepAt = -1                  ## index of the first single-article row when stories precede it
  sortMode = smDivided
  selKey = ""
  autoSel = true              ## selection is still the automatic first row (the user has not picked anything)
  selRow = -1
  selArt = -1                 ## pts index marked by a click on a scale dot
  listScroll, detailScroll, detailMax = 0'f32
  contrastData: Contrast
  contrastIdx: seq[int]       ## pts index of every article of the selected story (parallel to the compared input)

# ---- geometry -----------------------------------------------------------------------------------
proc listRect(): D2DRect = rect(marginX, headerH, listW, max(60'f32, winH - headerH - footerH))

proc detailRect(): D2DRect =
  let x = marginX + listW + 16
  rect(x, headerH, max(240'f32, winW - x - marginX), max(60'f32, winH - headerH - footerH))

proc rowY(i: int): float32 =
  ## Top of row i in list content coordinates (the separator header sits in the sepH above the first single).
  float32(i) * rowH + (if sepAt >= 0 and i >= sepAt: sepH else: 0'f32)

proc listMaxScroll(): float32 =
  let lr = listRect()
  let content = if rows.len == 0: 0'f32 else: rowY(rows.high) + rowH
  max(0'f32, content - (lr.bottom - lr.top))

proc toneX(t, x0, x1: float32): float32 = x0 + (clamp(t, -1'f32, 1'f32) + 1) / 2 * (x1 - x0)

# ---- words --------------------------------------------------------------------------------------
proc verdict(spread: float32): string =
  if spread >= dividedAt: "divided" elif spread >= mixedAt: "mixed" else: "consistent"

proc toneWord(x: float32): string =
  if x < -0.15: "sceptical" elif x > 0.15: "optimistic" else: "neutral"

proc kindWord(y: float32): string =
  if y > 0.6: "data-driven" elif y < 0.2: "opinion-like" else: "mixed"

proc toneColor(x: float32): D2DColor =
  if x < -0.2: theme.sceptic elif x > 0.2: theme.optimist else: theme.faint

# ---- selection ----------------------------------------------------------------------------------
proc loadSelection() =
  ## Compares the selected story's articles (cheap for the one story, so only done on selection).
  contrastIdx.setLen 0
  contrastData = Contrast(left: -1, right: -1)
  if selRow < 0 or selRow >= rows.len or rows[selRow].ci < 0: return
  var dots: seq[Dot]
  for i in rows[selRow].members:
    contrastIdx.add int(i)
    dots.add pts[i]
  contrastData = compareStory(dots)

proc rowLess(a, b: Row): int =
  case sortMode
  of smDivided: result = cmp(b.maxX - b.minX, a.maxX - a.minX)
  of smNewest: result = 0
  of smSources: result = cmp(b.publishers, a.publishers)
  of smUnread: result = cmp(b.unread, a.unread)
  if result == 0: result = cmp(b.newest, a.newest)
  if result == 0: result = cmp(a.key, b.key)

proc memberTone(a, b: int32): int = cmp(pts[a].x, pts[b].x)

proc rebuildRows() =
  var stories, singles: seq[Row]
  for ci in 0 ..< clusters.len:
    if clMembers[ci].len < 2: continue
    var r = Row(key: clusters[ci].id, ci: ci, name: storyTitles.getOrDefault(clusters[ci].id, clusters[ci].name), members: clMembers[ci],
                minX: 2, maxX: -2, publishers: clusters[ci].publishers)
    r.members.sort(memberTone)
    for m in r.members:
      let p = pts[m]
      r.minX = min(r.minX, p.x); r.maxX = max(r.maxX, p.x)
      if p.publishedAt >= r.newest:
        r.newest = p.publishedAt; r.latest = p.title
      if not p.read: inc r.unread
    stories.add r
  for i in 0 ..< pts.len:
    if i < clOf.len and clOf[i] >= 0 and clMembers[clOf[i]].len >= 2: continue
    let p = pts[i]
    singles.add Row(key: p.id, ci: -1, members: @[int32(i)], name: p.title, latest: p.domain, newest: p.publishedAt,
                    minX: p.x, maxX: p.x, publishers: 1, unread: (if p.read: 0 else: 1))
  stories.sort(rowLess)
  singles.sort(rowLess)
  sepAt = if stories.len > 0 and singles.len > 0: stories.len else: -1
  rows = stories & singles
  selRow = -1
  for i in 0 ..< rows.len:
    if not autoSel and rows[i].key == selKey:
      selRow = i
      break
  if selRow < 0:
    selArt = -1
    detailScroll = 0
    if rows.len > 0:
      selRow = 0
      selKey = rows[0].key
    else:
      selKey = ""
  loadSelection()

proc recountUnread() =
  for r in rows.mitems:
    r.unread = 0
    for m in r.members:
      if not pts[m].read: inc r.unread

proc selectRow(i: int) =
  if i < 0 or i >= rows.len: return
  selRow = i; selKey = rows[i].key; autoSel = false
  selArt = -1; detailScroll = 0
  loadSelection()

proc ensureVisible(i: int) =
  let lr = listRect()
  let viewH = lr.bottom - lr.top
  let top = rowY(i) - (if i == sepAt: sepH else: 0'f32)
  let bot = rowY(i) + rowH
  if top < listScroll: listScroll = top
  elif bot > listScroll + viewH: listScroll = bot - viewH
  listScroll = clamp(listScroll, 0'f32, listMaxScroll())

proc moveSelection(delta: int) =
  if rows.len == 0: return
  let ni = clamp((if selRow < 0: 0 else: selRow + delta), 0, rows.high)
  selectRow(ni)
  ensureVisible(ni)

proc cycleSort() =
  sortMode = SortMode((ord(sortMode) + 1) mod 4)
  rebuildRows()
  if selRow >= 0: ensureVisible(selRow)

proc openArticle(i: int) =
  if i < 0 or i >= pts.len: return
  openUrl(pts[i].url)
  if not pts[i].read:
    pts[i].read = true
    sendCmd(Cmd(kind: ckMarkRead, id: pts[i].id, flag: true))
    recountUnread()

proc toggleBookmark(i: int) =
  if i < 0 or i >= pts.len: return
  pts[i].bookmarked = not pts[i].bookmarked
  sendCmd(Cmd(kind: ckBookmark, id: pts[i].id, flag: pts[i].bookmarked))

# ---- drawing: list ------------------------------------------------------------------------------
proc pill(label: string, x, y: float32, hot: bool): float32 =
  ## Small rounded tag; returns its width.
  let w = 16 + 6.0'f32 * float32(label.runeLen)
  fillRound(rt, rect(x, y, w, 16), 8, (setColor(br, if hot: theme.sceptic else: withA(theme.dim, 0.22)); br))
  text(label, fAxisC, rect(x, y + 1, w, 14), if hot: theme.pillText else: theme.dim)
  w

proc drawScale(r: Row, ri: int, x0, x1, cy: float32, clip: D2DRect) =
  ## One dot per article on the sceptical..optimistic line; the bar behind them spans the story's tone range.
  let mid = (x0 + x1) / 2
  fillC(rect(x0, cy - 1, x1 - x0, 2), theme.gridStrong)
  fillC(rect(mid - 0.5, cy - 6, 1, 12), theme.gridStrong)
  if r.members.len > 1:
    let a = toneX(r.minX, x0, x1)
    fillC(rect(a, cy - 3, toneX(r.maxX, x0, x1) - a, 6), withA(theme.dim, 0.30))
  for m in r.members:
    let p = pts[m]
    let sx = toneX(p.x, x0, x1)
    setColor(br, withA(toneColor(p.x), if p.read: 0.55'f32 else: 1.0'f32))
    fillEllipse(rt, sx, cy, 5, br)
    if int(m) == selArt:
      setColor(br, theme.text)
      strokeEllipse(rt, sx, cy, 8, 1.5, br)
    if r.ci >= 0: addHit(rect(sx - 8, cy - 9, 16, 18), clip, hkDot, int(m), ri)

proc drawRow(i: int, y: float32, lr: D2DRect) =
  let r = rows[i]
  let x = lr.left
  let w = lr.right - lr.left
  let box = rect(x, y, w, rowH)
  if i == selRow:
    fillC(box, withA(theme.accent, 0.16))
    fillC(rect(x, y, 3, rowH), theme.accent)
  elif hotIn(box) and inRect(lr, mouseX, mouseY):
    fillC(box, theme.grid)
  fillC(rect(x + 12, y + rowH - 1, w - 24, 1), theme.grid)
  addHit(box, lr, hkRow, i)
  if r.unread > 0:
    setColor(br, theme.accent)
    fillEllipse(rt, x + 13, y + 18, 3.5, br)
  text(r.name, fRow, rect(x + 24, y + 9, w - 24 - 134, 18), theme.text)
  text(if r.ci >= 0: $r.publishers & " sources · " & ago(r.newest) else: ago(r.newest),
       fAxisR, rect(x + w - 12 - 124, y + 11, 124, 16), theme.dim)
  drawScale(r, i, x + 24, x + w - 24, y + 40, lr)
  if r.ci >= 0:
    let spread = r.maxX - r.minX
    let pw = pill(verdict(spread), x + 24, y + 50, spread >= dividedAt)
    text(r.latest, fAxisL, rect(x + 24 + pw + 8, y + 51, max(40'f32, w - 48 - pw - 8), 14), theme.faint)
  else:
    let p = pts[r.members[0]]
    text(p.domain & "  ·  " & toneWord(p.x) & "  ·  " & kindWord(p.y), fAxisL, rect(x + 24, y + 51, w - 48, 14), theme.faint)

proc drawList() =
  let lr = listRect()
  fillRound(rt, lr, 10, (setColor(br, theme.panel); br))
  pushClip(rt, lr)
  let viewH = lr.bottom - lr.top
  let maxS = listMaxScroll()
  listScroll = clamp(listScroll, 0'f32, maxS)
  if rows.len == 0:
    text("No articles yet. " & status, fBody, rect(lr.left + 16, lr.top + 14, lr.right - lr.left - 32, 40), theme.dim)
  for i in 0 ..< rows.len:
    let y = lr.top - listScroll + rowY(i)
    if y + rowH < lr.top or y > lr.bottom: continue
    if i == sepAt:
      text("SINGLE ARTICLES  ·  no other publisher covers these yet", fQuad,
           rect(lr.left + 24, y - sepH + 9, lr.right - lr.left - 48, 16), theme.faint)
    drawRow(i, y, lr)
  if maxS > 0:
    let content = viewH + maxS
    let th = max(24'f32, (viewH - 8) * viewH / content)
    let ty = lr.top + 4 + (viewH - 8 - th) * listScroll / maxS
    fillRound(rt, rect(lr.right - 6, ty, 3, th), 1.5, (setColor(br, theme.gridStrong); br))
  popClip(rt)

# ---- drawing: detail ----------------------------------------------------------------------------
proc termLine(label: string, words: seq[string], x, y, w: float32, c: D2DColor) =
  text(label & (if words.len == 0: "–" else: words.join(", ")), fSmall, rect(x, y, w, 16), c)

proc card(side: int, x, y, w: float32, pi: int, terms, only: seq[string], clip: D2DRect) =
  ## side 0: most sceptical article, 1: most optimistic, 2: a lone article.
  let p = pts[pi]
  let col = if side == 0: theme.sceptic elif side == 1: theme.optimist else: theme.accent
  let box = rect(x, y, w, cardH)
  let hot = hotIn(box) and inRect(clip, mouseX, mouseY)
  fillRound(rt, box, 10, (setColor(br, theme.panel); br))
  setColor(br, if hot: theme.accent else: theme.tipBorder)
  strokeRound(rt, box, 10, if hot: 1.6 else: 1.0, br)
  fillC(rect(x + 10, y, w - 20, 3), col)
  let head = if side == 0: (if p.x <= -0.15: "◀ MOST SCEPTICAL" else: "◀ LOWEST TONE")
             elif side == 1: (if p.x >= 0.15: "MOST OPTIMISTIC ▶" else: "HIGHEST TONE ▶")
             else: "ARTICLE"
  text(head, fQuad, rect(x + 14, y + 12, w - 28, 16), col)
  text(p.domain & "  ·  " & ago(p.publishedAt) & (if p.read: "  ·  read" else: ""), fSmall,
       rect(x + 14, y + 32, w - 28, 16), theme.dim)
  text(p.title, fTitle, rect(x + 14, y + 54, w - 28, 60), theme.text)
  text(cut(p.teaser, 150), fSmall, rect(x + 14, y + 116, w - 28, 48), theme.dim)
  if side < 2:
    termLine("Tone words:  ", terms, x + 14, y + 168, w - 28, col)
    termLine("Only in this half:  ", only, x + 14, y + 186, w - 28, theme.dim)
  text("tone", fSmall, rect(x + 14, y + cardH - 50, 40, 14), theme.faint)
  bar(x + 54, y + cardH - 46, w - 54 - 70, 6, p.x, col, true)
  text(f2(p.x), fAxisR, rect(x + w - 62, y + cardH - 51, 48, 14), theme.text)
  text("facts", fSmall, rect(x + 14, y + cardH - 28, 40, 14), theme.faint)
  bar(x + 54, y + cardH - 24, w - 54 - 70, 6, p.y, theme.accent)
  text(f2(p.y), fAxisR, rect(x + w - 62, y + cardH - 29, 48, 14), theme.text)
  addHit(box, clip, hkArticle, pi)

proc drawArticleRow(pi: int, x, y, w: float32, clip: D2DRect) =
  if y + artH < clip.top or y > clip.bottom: return
  let p = pts[pi]
  let box = rect(x, y, w, artH)
  if pi == selArt: fillRound(rt, box, 8, (setColor(br, withA(theme.accent, 0.16)); br))
  elif hotIn(box) and inRect(clip, mouseX, mouseY): fillRound(rt, box, 8, (setColor(br, theme.grid); br))
  else: fillC(rect(x + 8, y + artH - 1, w - 16, 1), theme.grid)
  setColor(br, toneColor(p.x))
  fillEllipse(rt, x + 18, y + 20, 5, br)
  if p.bookmarked:
    setColor(br, theme.accent)
    strokeEllipse(rt, x + 18, y + 20, 9, 1.6, br)
  let textW = max(60'f32, w - 36 - 126)
  text(p.title, if p.read: fRowN else: fRow, rect(x + 36, y + 7, textW, 18), if p.read: theme.dim else: theme.text)
  text(p.domain & "  ·  " & ago(p.publishedAt) & "  ·  tone " & f2(p.x), fAxisL, rect(x + 36, y + 28, textW, 14), theme.faint)
  text(kindWord(p.y), fAxisR, rect(x + w - 114, y + 8, 102, 14), theme.faint)
  bar(x + w - 114, y + 27, 102, 6, p.y, theme.dim)
  addHit(box, clip, hkArticle, pi)

proc drawDetail() =
  let dr = detailRect()
  detailScroll = clamp(detailScroll, 0'f32, detailMax)
  pushClip(rt, dr)
  let x0 = dr.left
  let w = dr.right - dr.left
  var y = dr.top - detailScroll
  let top0 = y
  if selRow < 0 or selRow >= rows.len:
    text(if rows.len == 0: "Waiting for articles…  (F5 refreshes the feeds)" else: "Select a story on the left.",
         fBody, rect(x0 + 8, dr.top + 8, w - 16, 20), theme.dim)
    detailMax = 0
    popClip(rt)
    return
  let r = rows[selRow]
  if r.ci < 0:
    text("Single article", fHead, rect(x0 + 2, y + 2, w - 4, 26), theme.text)
    y += 32
    text("No second publisher has reported on this yet, so there is nothing to compare.", fSmall,
         rect(x0 + 2, y, w - 4, 16), theme.dim)
    y += 28
    card(2, x0, y, min(w, 640'f32), int(r.members[0]), @[], @[], dr)
    y += cardH
  else:
    let spread = r.maxX - r.minX
    text(r.name, fHead, rect(x0 + 2, y + 2, w - 4, 26), theme.text)
    y += 32
    let pw = pill(verdict(spread), x0 + 2, y + 1, spread >= dividedAt)
    text($contrastIdx.len & " articles from " & $r.publishers & " publishers  ·  tone spread " & f2(spread) &
         (if spread < MinSpread: "  –  all coverage has the same tone" else: ""),
         fSmall, rect(x0 + 2 + pw + 10, y, max(60'f32, w - pw - 14), 16), theme.dim)
    y += 28
    if contrastData.left >= 0 and contrastData.right >= 0 and contrastData.left != contrastData.right:
      let gap = 16'f32
      let colW = (w - gap) / 2
      card(0, x0, y, colW, contrastIdx[contrastData.left], contrastData.leftTerms, contrastData.leftOnly, dr)
      card(1, x0 + colW + gap, y, colW, contrastIdx[contrastData.right], contrastData.rightTerms, contrastData.rightOnly, dr)
      y += cardH + 18
    text("ALL ARTICLES  ·  sceptical to optimistic  ·  click opens, right click bookmarks", fQuad,
         rect(x0 + 2, y, w - 4, 16), theme.faint)
    y += 24
    for di in contrastData.order:
      drawArticleRow(contrastIdx[di], x0, y, w, dr)
      y += artH
  y += 16
  detailMax = max(0'f32, (y - top0) - (dr.bottom - dr.top))
  if detailMax > 0:
    let viewH = dr.bottom - dr.top
    let th = max(24'f32, (viewH - 8) * viewH / (viewH + detailMax))
    let ty = dr.top + 4 + (viewH - 8 - th) * detailScroll / detailMax
    fillRound(rt, rect(dr.right - 4, ty, 3, th), 1.5, (setColor(br, theme.gridStrong); br))
  popClip(rt)

proc drawDotTip(pi: int) =
  let p = pts[pi]
  let tw = 380'f32
  let th = 62'f32
  var x = mouseX + 14
  var y = mouseY + 16
  if x + tw > winW - 8: x = mouseX - tw - 10
  if y + th > winH - 8: y = mouseY - th - 10
  x = max(8'f32, x); y = max(8'f32, y)
  let box = rect(x, y, tw, th)
  fillRound(rt, box, 8, (setColor(br, theme.tipBg); br))
  setColor(br, theme.tipBorder)
  strokeRound(rt, box, 8, 1, br)
  text(p.title, fSmall, rect(x + 12, y + 8, tw - 24, 32), theme.text)
  text(p.domain & "  ·  " & ago(p.publishedAt) & "  ·  tone " & f2(p.x), fAxisL, rect(x + 12, y + 42, tw - 24, 14), theme.faint)
