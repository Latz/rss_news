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
proc listRect(): Box = rect(marginX, headerH, listW, max(60'f32, winH - headerH - footerH))

proc detailRect(): Box =
  let x = marginX + listW + 16
  rect(x, headerH, max(240'f32, winW - x - marginX), max(60'f32, winH - headerH - footerH))

proc rowY(i: int): float32 =
  ## Top of row i in list content coordinates (the separator header sits in the sepH above the first single).
  float32(i) * rowH + (if sepAt >= 0 and i >= sepAt: sepH else: 0'f32)

proc listMaxScroll(): float32 =
  let listBox = listRect()
  let content = if rows.len == 0: 0'f32 else: rowY(rows.high) + rowH
  max(0'f32, content - (listBox.bottom - listBox.top))

proc toneX(tone, x0, x1: float32): float32 = x0 + (clamp(tone, -1'f32, 1'f32) + 1) / 2 * (x1 - x0)

# ---- words --------------------------------------------------------------------------------------
proc verdict(spread: float32): string =
  if spread >= dividedAt: "divided" elif spread >= mixedAt: "mixed" else: "consistent"

proc toneWord(x: float32): string =
  if x < -0.15: "sceptical" elif x > 0.15: "optimistic" else: "neutral"

proc kindWord(y: float32): string =
  if y > 0.6: "data-driven" elif y < 0.2: "opinion-like" else: "mixed"

proc toneColor(x: float32): Color =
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

proc rowLess(left, right: Row): int =
  case sortMode
  of smDivided: result = cmp(right.maxX - right.minX, left.maxX - left.minX)
  of smNewest: result = 0
  of smSources: result = cmp(right.publishers, left.publishers)
  of smUnread: result = cmp(right.unread, left.unread)
  if result == 0: result = cmp(right.newest, left.newest)
  if result == 0: result = cmp(left.key, right.key)

proc memberTone(a, right: int32): int = cmp(pts[a].x, pts[right].x)

proc rebuildRows() =
  var stories, singles: seq[Row]
  for clusterIndex in 0 ..< clusters.len:
    if clMembers[clusterIndex].len < 2: continue
    var row = Row(key: clusters[clusterIndex].id, ci: clusterIndex, name: storyTitles.getOrDefault(clusters[clusterIndex].id, clusters[clusterIndex].name), members: clMembers[clusterIndex],
                minX: 2, maxX: -2, publishers: clusters[clusterIndex].publishers)
    row.members.sort(memberTone)
    for member in row.members:
      let dot = pts[member]
      row.minX = min(row.minX, dot.x); row.maxX = max(row.maxX, dot.x)
      if dot.publishedAt >= row.newest:
        row.newest = dot.publishedAt; row.latest = dot.title
      if not dot.read: inc row.unread
    stories.add row
  for i in 0 ..< pts.len:
    if i < clOf.len and clOf[i] >= 0 and clMembers[clOf[i]].len >= 2: continue
    let dot = pts[i]
    singles.add Row(key: dot.id, ci: -1, members: @[int32(i)], name: dot.title, latest: dot.domain, newest: dot.publishedAt,
                    minX: dot.x, maxX: dot.x, publishers: 1, unread: (if dot.read: 0 else: 1))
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
  for row in rows.mitems:
    row.unread = 0
    for member in row.members:
      if not pts[member].read: inc row.unread

proc selectRow(i: int) =
  if i < 0 or i >= rows.len: return
  selRow = i; selKey = rows[i].key; autoSel = false
  selArt = -1; detailScroll = 0
  loadSelection()

proc ensureVisible(i: int) =
  let listBox = listRect()
  let viewH = listBox.bottom - listBox.top
  let top = rowY(i) - (if i == sepAt: sepH else: 0'f32)
  let bot = rowY(i) + rowH
  if top < listScroll: listScroll = top
  elif bot > listScroll + viewH: listScroll = bot - viewH
  listScroll = clamp(listScroll, 0'f32, listMaxScroll())

proc moveSelection(delta: int) =
  if rows.len == 0: return
  let nextIndex = clamp((if selRow < 0: 0 else: selRow + delta), 0, rows.high)
  selectRow(nextIndex)
  ensureVisible(nextIndex)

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
  fill(rect(x, y, w, 16), 8, if hot: theme.sceptic else: withA(theme.dim, 0.22))
  text(label, fAxisC, rect(x, y + 1, w, 14), if hot: theme.pillText else: theme.dim)
  w

proc drawScale(row: Row, rowIndex: int, x0, x1, cy: float32, clip: Box) =
  ## One dot per article on the sceptical..optimistic line; the bar behind them spans the story's tone range.
  let mid = (x0 + x1) / 2
  fillC(rect(x0, cy - 1, x1 - x0, 2), theme.gridStrong)
  fillC(rect(mid - 0.5, cy - 6, 1, 12), theme.gridStrong)
  if row.members.len > 1:
    let x = toneX(row.minX, x0, x1)
    fillC(rect(x, cy - 3, toneX(row.maxX, x0, x1) - x, 6), withA(theme.dim, 0.30))
  for member in row.members:
    let dot = pts[member]
    let sx = toneX(dot.x, x0, x1)
    fillCircle(sx, cy, 5, withA(toneColor(dot.x), if dot.read: 0.55'f32 else: 1.0'f32))
    if int(member) == selArt:
      strokeCircle(sx, cy, 8, 1.5, theme.text)
    if row.ci >= 0: addHit(rect(sx - 8, cy - 9, 16, 18), clip, hkDot, int(member), rowIndex)

proc drawRow(i: int, y: float32, listBox: Box) =
  let row = rows[i]
  let x = listBox.left
  let w = listBox.right - listBox.left
  let box = rect(x, y, w, rowH)
  if i == selRow:
    fillC(box, theme.accentSoft)
    fillC(rect(x, y, 3, rowH), theme.accent)
  elif hotIn(box) and inRect(listBox, mouseX, mouseY):
    fillC(box, theme.glassHover)
  fillC(rect(x + 12, y + rowH - 1, w - 24, 1), theme.grid)
  addHit(box, listBox, hkRow, i)
  if row.unread > 0:
    fillCircle(x + 13, y + 18, 3.5, theme.accent)
  text(row.name, fRow, rect(x + 24, y + 9, w - 24 - 134, 18), theme.text)
  text(if row.ci >= 0: $row.publishers & " sources · " & ago(row.newest) else: ago(row.newest),
       fAxisR, rect(x + w - 12 - 124, y + 11, 124, 16), theme.dim)
  drawScale(row, i, x + 24, x + w - 24, y + 40, listBox)
  if row.ci >= 0:
    let spread = row.maxX - row.minX
    let pillWidth = pill(verdict(spread), x + 24, y + 50, spread >= dividedAt)
    text(row.latest, fAxisL, rect(x + 24 + pillWidth + 8, y + 51, max(40'f32, w - 48 - pillWidth - 8), 14), theme.faint)
  else:
    let dot = pts[row.members[0]]
    text(dot.domain & "  ·  " & toneWord(dot.x) & "  ·  " & kindWord(dot.y), fAxisL, rect(x + 24, y + 51, w - 48, 14), theme.faint)

proc drawList() =
  let listBox = listRect()
  glassCard(listBox, 10)
  pushClip(listBox)
  let viewH = listBox.bottom - listBox.top
  let maxS = listMaxScroll()
  listScroll = clamp(listScroll, 0'f32, maxS)
  if rows.len == 0:
    text("No articles yet. " & status, fBody, rect(listBox.left + 16, listBox.top + 14, listBox.right - listBox.left - 32, 40), theme.dim)
  for i in 0 ..< rows.len:
    let y = listBox.top - listScroll + rowY(i)
    if y + rowH < listBox.top or y > listBox.bottom: continue
    if i == sepAt:
      text("SINGLE ARTICLES  ·  no other publisher covers these yet", fQuad,
           rect(listBox.left + 24, y - sepH + 9, listBox.right - listBox.left - 48, 16), theme.faint)
    drawRow(i, y, listBox)
  if maxS > 0:
    let content = viewH + maxS
    let thumbHeight = max(24'f32, (viewH - 8) * viewH / content)
    let ty = listBox.top + 4 + (viewH - 8 - thumbHeight) * listScroll / maxS
    fill(rect(listBox.right - 6, ty, 3, thumbHeight), 1.5, theme.gridStrong)
  popClip()

# ---- drawing: detail ----------------------------------------------------------------------------
proc termLine(label: string, words: seq[string], x, y, w: float32, color: Color) =
  text(label & (if words.len == 0: "–" else: words.join(", ")), fSmall, rect(x, y, w, 16), color)

proc card(side: int, x, y, w: float32, pointIndex: int, terms, only: seq[string], clip: Box) =
  ## side 0: most sceptical article, 1: most optimistic, 2: a lone article.
  let dot = pts[pointIndex]
  let col = if side == 0: theme.sceptic elif side == 1: theme.optimist else: theme.accent
  let box = rect(x, y, w, cardH)
  let hot = hotIn(box) and inRect(clip, mouseX, mouseY)
  glassCard(box, 10, hot)
  if hot:
    stroke(box, 10, 1.6, theme.accent)
  fillC(rect(x + 10, y, w - 20, 3), col)
  let head = if side == 0: (if dot.x <= -0.15: "◀ MOST SCEPTICAL" else: "◀ LOWEST TONE")
             elif side == 1: (if dot.x >= 0.15: "MOST OPTIMISTIC ▶" else: "HIGHEST TONE ▶")
             else: "ARTICLE"
  text(head, fQuad, rect(x + 14, y + 12, w - 28, 16), col)
  text(dot.domain & "  ·  " & ago(dot.publishedAt) & (if dot.read: "  ·  read" else: ""), fSmall,
       rect(x + 14, y + 32, w - 28, 16), theme.dim)
  text(dot.title, fTitle, rect(x + 14, y + 54, w - 28, 60), theme.text)
  text(cut(dot.teaser, 150), fSmall, rect(x + 14, y + 116, w - 28, 48), theme.dim)
  if side < 2:
    termLine("Tone words:  ", terms, x + 14, y + 168, w - 28, col)
    termLine("Only in this half:  ", only, x + 14, y + 186, w - 28, theme.dim)
  text("tone", fSmall, rect(x + 14, y + cardH - 50, 40, 14), theme.faint)
  bar(x + 54, y + cardH - 46, w - 54 - 70, 6, dot.x, col, true)
  text(f2(dot.x), fAxisR, rect(x + w - 62, y + cardH - 51, 48, 14), theme.text)
  text("facts", fSmall, rect(x + 14, y + cardH - 28, 40, 14), theme.faint)
  bar(x + 54, y + cardH - 24, w - 54 - 70, 6, dot.y, theme.accent)
  text(f2(dot.y), fAxisR, rect(x + w - 62, y + cardH - 29, 48, 14), theme.text)
  addHit(box, clip, hkArticle, pointIndex)

proc drawArticleRow(pointIndex: int, x, y, w: float32, clip: Box) =
  if y + artH < clip.top or y > clip.bottom: return
  let dot = pts[pointIndex]
  let box = rect(x, y, w, artH)
  if pointIndex == selArt: fill(box, 8, theme.accentSoft)
  elif hotIn(box) and inRect(clip, mouseX, mouseY): fill(box, 8, theme.glassHover)
  else: fillC(rect(x + 8, y + artH - 1, w - 16, 1), theme.grid)
  fillCircle(x + 18, y + 20, 5, toneColor(dot.x))
  if dot.bookmarked:
    strokeCircle(x + 18, y + 20, 9, 1.6, theme.accent)
  let textW = max(60'f32, w - 36 - 126)
  text(dot.title, if dot.read: fRowN else: fRow, rect(x + 36, y + 7, textW, 18), if dot.read: theme.dim else: theme.text)
  text(dot.domain & "  ·  " & ago(dot.publishedAt) & "  ·  tone " & f2(dot.x), fAxisL, rect(x + 36, y + 28, textW, 14), theme.faint)
  text(kindWord(dot.y), fAxisR, rect(x + w - 114, y + 8, 102, 14), theme.faint)
  bar(x + w - 114, y + 27, 102, 6, dot.y, theme.dim)
  addHit(box, clip, hkArticle, pointIndex)

proc drawDetail() =
  let detailBox = detailRect()
  detailScroll = clamp(detailScroll, 0'f32, detailMax)
  pushClip(detailBox)
  let x0 = detailBox.left
  let w = detailBox.right - detailBox.left
  var y = detailBox.top - detailScroll
  let top0 = y
  if selRow < 0 or selRow >= rows.len:
    text(if rows.len == 0: "Waiting for articles…  (F5 refreshes the feeds)" else: "Select a story on the left.",
         fBody, rect(x0 + 8, detailBox.top + 8, w - 16, 20), theme.dim)
    detailMax = 0
    popClip()
    return
  let row = rows[selRow]
  if row.ci < 0:
    text("Single article", fHead, rect(x0 + 2, y + 2, w - 4, 26), theme.text)
    y += 32
    text("No second publisher has reported on this yet, so there is nothing to compare.", fSmall,
         rect(x0 + 2, y, w - 4, 16), theme.dim)
    y += 28
    card(2, x0, y, min(w, 640'f32), int(row.members[0]), @[], @[], detailBox)
    y += cardH
  else:
    let spread = row.maxX - row.minX
    text(row.name, fHead, rect(x0 + 2, y + 2, w - 4, 26), theme.text)
    y += 32
    let pillWidth = pill(verdict(spread), x0 + 2, y + 1, spread >= dividedAt)
    text($contrastIdx.len & " articles from " & $row.publishers & " publishers  ·  tone spread " & f2(spread) &
         (if spread < MinSpread: "  –  all coverage has the same tone" else: ""),
         fSmall, rect(x0 + 2 + pillWidth + 10, y, max(60'f32, w - pillWidth - 14), 16), theme.dim)
    y += 28
    if contrastData.left >= 0 and contrastData.right >= 0 and contrastData.left != contrastData.right:
      const gap = 16'f32
      let colW = (w - gap) / 2
      card(0, x0, y, colW, contrastIdx[contrastData.left], contrastData.leftTerms, contrastData.leftOnly, detailBox)
      card(1, x0 + colW + gap, y, colW, contrastIdx[contrastData.right], contrastData.rightTerms, contrastData.rightOnly, detailBox)
      y += cardH + 18
    text("ALL ARTICLES  ·  sceptical to optimistic  ·  click opens, right click bookmarks", fQuad,
         rect(x0 + 2, y, w - 4, 16), theme.faint)
    y += 24
    for dotIndex in contrastData.order:
      drawArticleRow(contrastIdx[dotIndex], x0, y, w, detailBox)
      y += artH
  y += 16
  detailMax = max(0'f32, (y - top0) - (detailBox.bottom - detailBox.top))
  if detailMax > 0:
    let viewH = detailBox.bottom - detailBox.top
    let thumbHeight = max(24'f32, (viewH - 8) * viewH / (viewH + detailMax))
    let ty = detailBox.top + 4 + (viewH - 8 - thumbHeight) * detailScroll / detailMax
    fill(rect(detailBox.right - 4, ty, 3, thumbHeight), 1.5, theme.gridStrong)
  popClip()

proc drawDotTip(pointIndex: int) =
  let dot = pts[pointIndex]
  const boxWidth = 380'f32
  const thumbHeight = 62'f32
  var x = mouseX + 14
  var y = mouseY + 16
  if x + boxWidth > winW - 8: x = mouseX - boxWidth - 10
  if y + thumbHeight > winH - 8: y = mouseY - thumbHeight - 10
  x = max(8'f32, x); y = max(8'f32, y)
  let box = rect(x, y, boxWidth, thumbHeight)
  fill(box, 8, theme.tipBg)
  stroke(box, 8, 1, theme.tipBorder)
  text(dot.title, fSmall, rect(x + 12, y + 8, boxWidth - 24, 32), theme.text)
  text(dot.domain & "  ·  " & ago(dot.publishedAt) & "  ·  tone " & f2(dot.x), fAxisL, rect(x + 12, y + 42, boxWidth - 24, 14), theme.faint)
