## Drawing one frame of the board on a platform canvas (see boardview.nim for the primitives a canvas provides).

import std/[times, monotimes, unicode, strutils, math, tables, sets]
import ../model, ../config, ../dedup, ../trend, ../i18n
import ./[layout, themecolors, boardtypes, boardstate, boardtext]

# ---------------------------------------------------------------- drawing

proc drawScoreDots[C](canvas: var C, score: int, x, y: float32) =
  ## Ten dots, `score` of them filled (9 of 10 = ●●●●●●●●●○): the importance at a glance.
  mixin fillEllipse, strokeEllipse
  let filled = if score >= StrongScore: brHighlight else: brAccent
  let centerY = y + 9
  for dot in 0 ..< 10:
    let centerX = x + dot.float32 * (ScoreDotSize + ScoreDotGap) + ScoreDotSize / 2
    if dot < score:
      fillEllipse(canvas, centerX, centerY, ScoreDotSize / 2, ScoreDotSize / 2, filled)
    else:
      strokeEllipse(canvas, centerX, centerY, ScoreDotSize / 2 - 0.5, ScoreDotSize / 2 - 0.5, brOld, 1)

proc shimmerBar[C](canvas: var C, x, y, w, h: float32) =
  ## One placeholder bar. A light wave runs diagonally across the window: the brightness comes from
  ## stacking the skeleton brush 1..4 times (only fixed-alpha brushes exist).
  mixin fillRoundedRect
  let phase = (uint64(nowTicks()) mod 1_000_000'u64).float / 420.0 - (x + y).float / 170.0
  let level = int((0.5 + 0.5 * sin(phase)) * 3.99)
  for _ in 0 .. level:
    fillRoundedRect(canvas, x, y, x + w, y + h, min(h / 2, 8'f32), brSkeleton)

proc drawCard[C](canvas: var C, card: Box, hover: bool) =
  ## Soft shadow (three growing, faint layers), then the glass card.
  mixin fillRoundedRect, strokeRoundedRect, fillRect
  for layer in 0 .. 2:
    let grow = layer.float32 * 2.5
    fillRoundedRect(canvas, card.x - grow, card.y + 3 - grow, card.x + card.w + grow, card.y + card.h + 5 + grow, CardRadius + grow, brShadow)
  fillRoundedRect(canvas, card.x, card.y, card.x + card.w, card.y + card.h, CardRadius, if hover: brGlassHover else: brGlass)
  strokeRoundedRect(canvas, card.x + 0.5, card.y + 0.5, card.x + card.w - 0.5, card.y + card.h - 0.5, CardRadius, brGlassBorder)
  fillRect(canvas, card.x + CardRadius, card.y + 1, card.x + card.w - CardRadius, card.y + 2, brSpecular)

proc drawSkeleton[C](canvas: var C, state: var BoardState) =
  ## Shown until the first articles arrive: the hero card and the rows as shimmering outlines, so the
  ## layout is already in place when the data lands.
  mixin fillEllipse
  let card = state.regions.hero
  drawCard(canvas, card, false)
  let innerX = card.x + 16
  let innerWidth = card.w - 32
  shimmerBar(canvas, innerX, card.y + 14, 96, 18)   # feed badge
  var textWidth = innerWidth
  if innerWidth + 32 >= HeroImageMinCardWidth:
    textWidth = innerWidth - HeroImageWidth.float32 - HeroImageGap
    shimmerBar(canvas, innerX + innerWidth - HeroImageWidth.float32, card.y + 42, HeroImageWidth.float32, HeroImageHeight.float32)
  # branding instead of the headline bars: name, and a pulsing dot with the loading hint
  drawText(canvas, frTitle, "Newsboard", Box(x: innerX, y: card.y + 42, w: textWidth, h: 34), brNormal)
  let pulse = 0.5 + 0.5 * sin((uint64(nowTicks()) mod 1_000_000'u64).float / 260.0)
  for _ in 0 .. int(pulse * 2.99):
    fillEllipse(canvas, innerX + 5, card.y + 93, 5, 5, brAccentSoft)
  fillEllipse(canvas, innerX + 5, card.y + 93, 2.5, 2.5, brAccent)
  drawText(canvas, frTab, tr("Loading feeds…"), Box(x: innerX + 18, y: card.y + 82, w: textWidth - 18, h: 22), brOld)
  for line, fraction in [1.0'f32, 0.92, 0.55]:                              # teaser text
    shimmerBar(canvas, innerX, card.y + 108 + line.float32 * 18, textWidth * fraction, 10)
  const rowFractions = [0.82'f32, 0.66, 0.9, 0.58, 0.74, 0.86, 0.62, 0.78]
  for rowPos, row in state.regions.rows:
    let titleMax = card.w - 4 - 14 - 78 - 8
    shimmerBar(canvas, row.x + 14, row.y + row.h / 2 - 6, titleMax * rowFractions[rowPos mod rowFractions.len], 12)
    shimmerBar(canvas, card.x + card.w - 4 - 56, row.y + row.h / 2 - 5, 56, 10)   # time stamp

proc drawHero[C](canvas: var C, state: var BoardState) =
  mixin fillRoundedRect, strokeRoundedRect, drawImage
  let card = state.regions.hero
  state.heroTrendRect = Box()
  state.authorRects.setLen(0)
  state.authorTargets.setLen(0)
  if state.view.hero < 0:
    if not state.loaded:
      drawSkeleton(canvas, state)
    else:
      drawText(canvas, frTab, tr("No stories in this category."), Box(x: card.x, y: card.y, w: card.w, h: 40), brOld)
    return
  let article = state.board[state.view.hero]
  let storyInfo = state.view.info.getOrDefault(state.view.hero)
  drawCard(canvas, card, state.hoverHero)
  if article.aiDone:   # 2 px bar along the top edge: as wide as the score (score 9 = 90 % of the edge)
    let barWidth = (card.w - 2 * CardRadius) * clamp(storyInfo.effScore, 0, 10).float32 / 10
    fillRoundedRect(canvas, card.x + CardRadius, card.y + 1, card.x + CardRadius + barWidth, card.y + 3, 1,
                    if storyInfo.effScore >= StrongScore: brHighlight else: brAccent)
  let innerX = card.x + 16
  let innerWidth = card.w - 32
  var cursorY = card.y + 14
  let badgeW = drawBadge(canvas, article.feedTitle, innerX, cursorY, innerWidth * 0.5)
  var metaText = relativeTime(article.displayTime(), getTime())
  if article.category.len > 0: metaText = displayCategory(article.category) & (if metaText.len > 0: "  ·  " & metaText else: "")
  # right side of the header: the score dots, the breaking pill left of them, then the trend arrow
  var rightEdge = innerX + innerWidth
  if article.aiDone:
    drawScoreDots(canvas, storyInfo.effScore, rightEdge - ScoreDotsWidth, cursorY)
    rightEdge -= ScoreDotsWidth + 10
    if isBreaking(article, storyInfo):
      let breakingWidth = pillWidthOf(canvas, frBadge, breakingLabel())
      discard drawPill(canvas, breakingLabel(), rightEdge - breakingWidth, cursorY, frBadge, brHighlight, brNew)
      rightEdge -= breakingWidth + 8
  if isRising(state.trend, trendKey(article), storyInfo.effScore):   # rated or not: each has its own history
    state.heroTrendRect = Box(x: rightEdge - 16, y: cursorY, w: 16, h: 18)
    drawText(canvas, frSmall, TrendArrow, state.heroTrendRect, brHighlight)
    rightEdge -= 20
  # category · time · by <names>: each name opens that author's page
  let metaX = innerX + badgeW + 10
  let metaRight = rightEdge - 8
  let names = authorNames(article.author)
  if names.len > 0: metaText.add((if metaText.len > 0: "  ·  " else: "") & tr("by"))
  drawText(canvas, frSmall, metaText, Box(x: metaX, y: cursorY, w: metaRight - metaX, h: 18), brOld)
  var nameX = metaX + measure(canvas, frSmall, metaText) + 5
  for namePos, name in names:
    let room = metaRight - nameX
    if room < 24: break
    let shown = ellipsize(canvas, frSmall, name, room)
    let nameWidth = min(measure(canvas, frSmall, shown), room)
    let nameRect = Box(x: nameX, y: cursorY, w: nameWidth, h: 18)
    if namePos == state.hoverAuthor:
      fillRoundedRect(canvas, nameRect.x - 4, nameRect.y, nameRect.x + nameRect.w + 4, nameRect.y + nameRect.h, 8, brGlassHover)
    drawText(canvas, frSmall, shown, Box(x: nameX, y: cursorY, w: nameWidth + 2, h: 18), brNormal)
    state.authorRects.add(nameRect)
    state.authorTargets.add(name)
    nameX += nameWidth
    if namePos < names.high:
      drawText(canvas, frSmall, ",", Box(x: nameX, y: cursorY, w: 8, h: 18), brOld)
      nameX += measure(canvas, frSmall, ",") + 6
  cursorY += 28
  var showImage = state.heroImage.width > 0 and innerWidth + 32 >= HeroImageMinCardWidth
  var textWidth = innerWidth
  if showImage:
    let imageX = innerX + innerWidth - HeroImageWidth.float32
    # the bitmap covers the box: the backend centres it, the overflow is cropped by the rounded corners
    if drawImage(canvas, state.heroImageUrl, state.heroImage, imageX, cursorY, HeroImageWidth.float32, HeroImageHeight.float32, 10, brGlassBorder):
      textWidth = innerWidth - HeroImageWidth.float32 - HeroImageGap
    else:
      state.failedImages.incl(state.heroImageUrl)
      state.heroImage = DecodedImage()
  let title = clipTitle(if article.heroTitle.len > 0: article.heroTitle else: article.title, 150)
  # a headline taller than its 58 px box gets the smaller font
  let titleFont = if textHeightOf(canvas, frTitle, title, textWidth) > 58'f32: frTitleSmall else: frTitle
  let titleHeight = block:
    let measured = textHeightOf(canvas, titleFont, title, textWidth)
    if measured > 0: min(measured, 58'f32) else: 58'f32
  drawText(canvas, titleFont, title,Box(x: innerX, y: cursorY, w: textWidth, h: 58), brNormal)
  cursorY += titleHeight + 8
  state.heroPill = Box()
  state.sourceRects.setLen(0)
  state.sourceTargets.setLen(0)
  let sourceCount = storyInfo.pubs.len   # independent publishers, the lead's included
  let expanded = sourceCount > 1 and state.expandedHeroKey == state.view.heroKey
  if sourceCount > 1:
    let label = trf("{0} sources", sourceCount) & (if expanded: " ▴" else: " ▾")
    let pillWidth = pillWidthOf(canvas, frSmall, label)
    fillRoundedRect(canvas, innerX, cursorY, innerX + pillWidth, cursorY + 20, 10, if state.hoverPill: brAccent else: brAccentSoft)
    drawText(canvas, frSmall, label, Box(x: innerX + 8, y: cursorY, w: pillWidth - 8, h: 20), if state.hoverPill: brNew else: brNormal)
    state.heroPill = Box(x: innerX, y: cursorY, w: pillWidth, h: 20)
    cursorY += 26
  if expanded:   # one line per other publisher: "Source · title", click opens that article
    const SourceLineHeight = 20'f32
    let capacity = max(0, int((card.y + card.h - 8 - cursorY) / SourceLineHeight))
    var shownCount = storyInfo.sourceIdx.len
    if shownCount > capacity: shownCount = max(0, capacity - 1)   # keep a line for "+n weitere"
    for sourcePos in 0 ..< shownCount:
      let memberIndex = storyInfo.sourceIdx[sourcePos]
      let member = state.board[memberIndex]
      let sourceName = if member.feedTitle.len > 0: member.feedTitle else: publisherOf(member)
      let sourceRect = Box(x: innerX, y: cursorY, w: textWidth, h: SourceLineHeight)
      if sourcePos == state.hoverSource:
        fillRoundedRect(canvas, sourceRect.x - 4, sourceRect.y, sourceRect.x + sourceRect.w + 4, sourceRect.y + sourceRect.h, 8, brGlassHover)
      drawText(canvas, frSmall, ellipsize(canvas, frSmall, sourceName & "  ·  " & member.title, textWidth), sourceRect, brNormal)
      state.sourceRects.add(sourceRect)
      state.sourceTargets.add(memberIndex)
      cursorY += SourceLineHeight
    if shownCount < storyInfo.sourceIdx.len and capacity > 0:
      drawText(canvas, frSmall, trf("+ {0} more", (storyInfo.sourceIdx.len - shownCount)),
               Box(x: innerX, y: cursorY, w: textWidth, h: SourceLineHeight), brOld)
  else:
    let articleText = clipTitle(heroText(article), HeroTextMaxChars)
    let reasonHeight = if article.reasoning.len > 0: 24'f32 else: 0'f32
    let textHeight = card.y + card.h - cursorY - 8 - reasonHeight
    drawText(canvas, frBody, fitText(canvas, frBody, articleText, textWidth, textHeight),
             Box(x: innerX, y: cursorY, w: textWidth, h: textHeight), brOld)
    if article.reasoning.len > 0:   # optional: why the AI chose this score
      drawText(canvas, frSmall, trf("Why: {0}", article.reasoning), Box(x: innerX, y: card.y + card.h - 28, w: textWidth, h: 20), brOld)

proc drawRows[C](canvas: var C, state: var BoardState) =
  mixin fillRoundedRect, strokeRoundedRect, pushOpacity, popOpacity
  let now = getTime()
  state.rowTrendRects.setLen(0)
  let slide = rowAnimProgress(state)   # < 1 for a moment after new articles arrived
  for rowPos, boardIndex in state.view.rows:
    var row = state.regions.rows[rowPos]
    var fadeIn = false
    if slide < 1 and rowPos < state.rowFrom.len:
      let oldPos = state.rowFrom[rowPos]
      if oldPos < 0: fadeIn = true   # a new story: it appears in place
      elif oldPos < state.regions.rows.len: row.y += (state.regions.rows[oldPos].y - row.y) * (1 - slide)   # glide from the old slot
    if fadeIn: pushOpacity(canvas, slide)
    defer:
      if fadeIn: popOpacity(canvas)
    state.rowTrendRects.add(Box())
    let article = state.board[boardIndex]
    if rowPos == state.hoverRow:
      fillRoundedRect(canvas, row.x, row.y + 2, row.x + row.w, row.y + row.h - 2, 12, brGlassHover)
      strokeRoundedRect(canvas, row.x + 0.5, row.y + 2.5, row.x + row.w - 0.5, row.y + row.h - 2.5, 12, brGlassBorder)
    const timeWidth = 78'f32
    let rightEdge = state.regions.hero.x + state.regions.hero.w - 4   # the hero card's right edge
    let textX = row.x + 14   # sources and the short text live in the row's tooltip
    let storyInfo = state.view.info.getOrDefault(boardIndex)
    let breaking = isBreaking(article, storyInfo)
    let rising = isRising(state.trend, trendKey(article), storyInfo.effScore)
    if breaking:   # accent bar at the left edge
      fillRoundedRect(canvas, row.x + 1, row.y + 8, row.x + 4, row.y + row.h - 8, 1.5, brHighlight)
    let titleWidth = rightEdge - timeWidth - 8 - textX - (if rising: 18'f32 else: 0'f32)
    if rising:
      state.rowTrendRects[rowPos] = Box(x: rightEdge - timeWidth - 18, y: row.y, w: 16, h: row.h)
      drawText(canvas, frSmall, TrendArrow, state.rowTrendRects[rowPos], brHighlight)
    let shownTitle = if article.heroTitle.len > 0: article.heroTitle else: article.title
    drawText(canvas, frRow, ellipsize(canvas, frRow, shownTitle, titleWidth), Box(x: textX, y: row.y, w: titleWidth, h: row.h),
             if breaking: brHighlight else: brNormal)
    let timeText = relativeTime(article.displayTime(), now)
    let timeTextWidth = min(measure(canvas, frSmall, timeText) + 2, timeWidth)   # right-aligned: the text ends at rightEdge
    drawText(canvas, frSmall, timeText, Box(x: rightEdge - timeTextWidth, y: row.y, w: timeTextWidth + 2, h: row.h), brOld)

proc drawPanel[C](canvas: var C, x, y, w, h: float32) =
  ## A nearly opaque panel: readable over the rows below, whatever the window opacity.
  mixin fillRoundedRect, strokeRoundedRect
  for fill in [brPanel, brGlass]:
    fillRoundedRect(canvas, x, y, x + w, y + h, 12, fill)
  strokeRoundedRect(canvas, x + 0.5, y + 0.5, x + w - 0.5, y + h - 0.5, 12, brGlassBorder)

proc drawTooltip[C](canvas: var C, state: var BoardState) =
  ## The hovered row's tooltip: source pills (the row's source, then the story's other publishers)
  ## and the short text, in a glass panel below the row (above it near the bottom of the window).
  mixin fillRoundedRect, strokeRoundedRect, drawImage
  if not state.tipVisible or state.hoverTrend >= 0 or state.hoverRow < 0 or state.hoverRow >= state.view.rows.len: return
  let boardIndex = state.view.rows[state.hoverRow]
  let article = state.board[boardIndex]
  let row = state.regions.rows[state.hoverRow]
  var sources = tooltipSources(article, state.view.info.getOrDefault(boardIndex))
  if sources.len > MaxTooltipPills:
    sources = sources[0 ..< MaxTooltipPills - 1] & @["+" & $(sources.len - MaxTooltipPills + 1)]
  let text = clipTitle(tooltipText(article), 320)
  if sources.len == 0 and text.len == 0: return
  let panelWidth = min(TooltipMaxWidth, state.width.float32 - 2 * Pad)
  let innerWidth = panelWidth - 2 * TooltipPad
  const PillHeight = 18'f32
  const PillGap = 6'f32
  # pills left to right, wrapping into further lines
  var pills: seq[tuple[x, y: float32, name: string]]
  var cursorX = 0'f32
  var cursorY = 0'f32
  for name in sources:
    let pillWidth = measure(canvas, frBadge, ellipsize(canvas, frBadge, name, 136)) + 14   # as drawBadge sizes it
    if cursorX > 0 and cursorX + pillWidth > innerWidth:
      cursorX = 0; cursorY += PillHeight + PillGap
    pills.add((x: cursorX, y: cursorY, name: name))
    cursorX += pillWidth + PillGap
  let pillsHeight = if pills.len > 0: cursorY + PillHeight else: 0'f32
  # the feed picture of the article, once it is downloaded and decoded: left of the text
  let imageUrl = article.imageUrl
  let tipImage = state.tipImages.getOrDefault(imageUrl)
  let showImage = tipImage.width > 0
  let textWidth = if showImage: innerWidth - TipImageWidth.float32 - 12 else: innerWidth
  let shownText = fitText(canvas, frBody, text, textWidth, 84)   # about 4 lines
  let textHeight = if shownText.len > 0: textHeightOf(canvas, frBody, shownText, textWidth) else: 0'f32
  let bodyHeight = max(textHeight, if showImage: TipImageHeight.float32 else: 0'f32)
  let panelHeight = 2 * TooltipPad + pillsHeight + (if pillsHeight > 0 and bodyHeight > 0: 8'f32 else: 0'f32) + bodyHeight
  let panelX = clamp(row.x + 24, Pad, max(Pad, state.width.float32 - Pad - panelWidth))
  let panelY = max(row.y - panelHeight - 2, TabBarH + 2)   # always above the headline
  drawPanel(canvas, panelX, panelY, panelWidth, panelHeight)
  for pill in pills:
    discard drawBadge(canvas, pill.name, panelX + TooltipPad + pill.x, panelY + TooltipPad + pill.y, 150)
  let bodyY = panelY + TooltipPad + pillsHeight + (if pillsHeight > 0: 8'f32 else: 0'f32)
  var textX = panelX + TooltipPad
  if showImage:
    let imageX = panelX + TooltipPad
    if drawImage(canvas, imageUrl, tipImage, imageX, bodyY, TipImageWidth.float32, TipImageHeight.float32, 8, brGlassBorder):
      textX += TipImageWidth.float32 + 12
    else:
      state.failedImages.incl(imageUrl)
      state.tipImages.del(imageUrl)
  if shownText.len > 0:
    drawText(canvas, frBody, shownText, Box(x: textX, y: bodyY, w: textWidth, h: textHeight + 2), brNormal)

proc drawTrendTooltip[C](canvas: var C, state: var BoardState) =
  ## Explains the rising arrow under the pointer: how far the story's score climbed and since when.
  if not state.tipVisible or state.hoverTrend < 0: return
  var key = ""
  var score = 0
  var anchor = Box()
  if state.hoverTrend == 0:
    if state.view.hero < 0: return
    key = trendKey(state.board[state.view.hero])
    score = state.view.info.getOrDefault(state.view.hero).effScore
    anchor = state.heroTrendRect
  else:
    let rowPos = state.hoverTrend - 1
    if rowPos >= state.view.rows.len or rowPos >= state.rowTrendRects.len: return
    let boardIndex = state.view.rows[rowPos]
    key = trendKey(state.board[boardIndex])
    score = state.view.info.getOrDefault(boardIndex).effScore
    anchor = state.rowTrendRects[rowPos]
  let text = trendExplanation(state.trend, key, score)
  if text.len == 0 or anchor.w <= 0: return
  let panelWidth = min(260'f32, state.width.float32 - 2 * Pad)
  let innerWidth = panelWidth - 2 * TooltipPad
  let textHeight = textHeightOf(canvas, frBody, text, innerWidth)
  let panelHeight = 2 * TooltipPad + textHeight
  let panelX = clamp(anchor.x + anchor.w / 2 - panelWidth / 2, Pad, max(Pad, state.width.float32 - Pad - panelWidth))
  let above = anchor.y - panelHeight - 4
  let panelY = if above >= TabBarH + 2: above else: anchor.y + anchor.h + 4   # below it when there is no room above
  drawPanel(canvas, panelX, panelY, panelWidth, panelHeight)
  drawText(canvas, frBody, text, Box(x: panelX + TooltipPad, y: panelY + TooltipPad, w: innerWidth, h: textHeight + 2), brNormal)

proc drawTabs[C](canvas: var C, state: var BoardState) =
  mixin fillRoundedRect, fillRect, fillEllipse
  let bar = state.regions.tabBar
  state.tabRects.setLen(0)
  var tabX = Pad
  if not state.loaded:   # placeholder pills until the real categories are known
    for width in [58'f32, 84, 72, 96, 66]:
      if tabX + width > state.regions.gearBtn.x - Pad: break
      shimmerBar(canvas, tabX, 9, width, bar.h - 18)
      tabX += width + 8
  else:
    for tabPos, name in state.tabs:
      let shownName = tabLabel(name)
      let tabWidth = measure(canvas, frTab, shownName) + 18
      if tabX + tabWidth > state.regions.gearBtn.x - Pad: break   # no room left: never reach into the gear icon
      let tabRect = Box(x: tabX, y: 0, w: tabWidth, h: bar.h)
      state.tabRects.add(tabRect)
      let active = name == state.activeTab
      if active:
        fillRoundedRect(canvas, tabRect.x, 7, tabRect.x + tabRect.w, bar.h - 7, (bar.h - 14) / 2, brAccentSoft)
      elif tabPos == state.hoverTab:
        fillRoundedRect(canvas, tabRect.x, 7, tabRect.x + tabRect.w, bar.h - 7, (bar.h - 14) / 2, brGlass)
      drawText(canvas, frTab, shownName, Box(x: tabRect.x + 9, y: 0, w: tabWidth - 9, h: bar.h),
               if active or tabPos == state.hoverTab: brNormal else: brOld)
      tabX += tabWidth + 2
  # settings icon: three horizontal sliders (line + knob). Same muted brush as the close "x" at rest; the whole
  # button cell is the hit area, the hover shows a soft rounded highlight and the full-contrast brush.
  let gear = state.regions.gearBtn
  let gearX = gear.x + gear.w / 2
  let gearY = gear.h / 2
  if state.hoverGear:
    fillRoundedRect(canvas, gearX - 14, gearY - 15, gearX + 14, gearY + 15, 8, brGlass)
  let gearBrush = if state.hoverGear: brNormal else: brIconDim
  const knobOffsets = [-3'f32, 3, -1]   # knob position per slider, relative to the icon centre
  for slider in 0 ..< 3:
    let lineY = gearY + (slider - 1).float32 * 5.5
    fillRect(canvas, gearX - 7, lineY - 0.5, gearX + 7, lineY + 0.5, gearBrush)
    fillEllipse(canvas, gearX + knobOffsets[slider], lineY, 1.8, 1.8, gearBrush)
  # tray button: a "minimize" bar near the bottom of the cell, same look as the settings icon
  if state.onTray != nil:
    let tray = state.regions.trayBtn
    let trayX = tray.x + tray.w / 2
    let trayY = tray.h / 2
    if state.hoverTray:
      fillRoundedRect(canvas, trayX - 14, trayY - 15, trayX + 14, trayY + 15, 8, brGlass)
    let trayBrush = if state.hoverTray: brNormal else: brIconDim
    fillRect(canvas, trayX - 6, trayY + 4, trayX + 6, trayY + 5.5, trayBrush)
  # close button
  let closeButton = state.regions.closeBtn
  let closeX = closeButton.x + closeButton.w / 2
  let closeY = closeButton.h / 2
  if state.hoverClose: fillEllipse(canvas, closeX, closeY, 15, 15, brGlassHover)
  let closeBrush = if state.hoverClose: brNormal else: brOld
  # a drawn "x" would need lines; two thin squares are enough at this size
  for offset in -5 .. 5:
    fillRect(canvas, closeX + offset.float32 - 0.5, closeY + offset.float32 - 0.5, closeX + offset.float32 + 0.5, closeY + offset.float32 + 0.5,
             closeBrush)
    fillRect(canvas, closeX + offset.float32 - 0.5, closeY - offset.float32 - 0.5, closeX + offset.float32 + 0.5, closeY - offset.float32 + 0.5,
             closeBrush)

proc drawStatus[C](canvas: var C, state: var BoardState) =
  let statusBar = state.regions.status
  var parts: seq[string]   # no story count: the board shows what there is to read
  if not state.loaded: parts.add tr("Loading feeds…")
  if state.view.hidden > 0: parts.add trf("{0} hidden", state.view.hidden)
  if state.view.excluded > 0: parts.add trf("{0} excluded", state.view.excluded)
  if state.lastUpdate.toUnix() > 0: parts.add trf("updated {0}", state.lastUpdate.local().format("HH:mm"))
  let leftText = parts.join("  ·  ")
  let lineH = statusBar.h - 18'f32   # the first line keeps its former height, the feed source gets the rest
  drawText(canvas, frStatus, leftText, Box(x: Pad, y: statusBar.y, w: statusBar.w * 0.55, h: lineH), brOld)
  drawText(canvas, frStatus, state.aiState, Box(x: statusBar.w * 0.55, y: statusBar.y, w: statusBar.w * 0.45 - Pad, h: lineH), brOld)
  drawText(canvas, frStatus, state.feedState, Box(x: Pad, y: statusBar.y + lineH - 4, w: statusBar.w - 2 * Pad, h: 22), brOld)

proc drawFrame*[C](canvas: var C, state: var BoardState) =
  ## One complete frame. The surface is cleared translucent so the desktop (blurred, where the platform can) shows through.
  mixin clearSurface, strokeRoundedRect, fillRect, pushOpacity, popOpacity
  clearSurface(canvas, state.palette.bg, state.palette.tintAlpha)
  drawTabs(canvas, state)
  let fade = fadeAlpha(state)   # < 1 only for a moment after a tab switch
  if fade < 1 and state.fadeOldValid:   # crossfade: the previous tab's content fades out under the new one
    pushOpacity(canvas, 1 - fade)
    swap(state.view, state.fadeOld); swap(state.heroImage, state.fadeOldImage); swap(state.heroImageUrl, state.fadeOldImageUrl)
    drawHero(canvas, state)
    drawRows(canvas, state)
    swap(state.view, state.fadeOld); swap(state.heroImage, state.fadeOldImage); swap(state.heroImageUrl, state.fadeOldImageUrl)
    popOpacity(canvas)
    state.heroPill = Box()   # the hit rectangles belong to the new content only
    state.sourceRects.setLen(0); state.sourceTargets.setLen(0)
  if fade < 1: pushOpacity(canvas, fade)
  drawHero(canvas, state)
  drawRows(canvas, state)
  if fade < 1: popOpacity(canvas)
  drawStatus(canvas, state)
  drawTooltip(canvas, state)
  drawTrendTooltip(canvas, state)
  # rounded rim + a faint top highlight; the corners outside the radius stay transparent
  let windowWidth = state.width.float32
  let windowHeight = state.height.float32
  strokeRoundedRect(canvas, 0.5, 0.5, windowWidth - 0.5, windowHeight - 0.5, WindowRadius, brGlassBorder)
  fillRect(canvas, WindowRadius, 1, windowWidth - WindowRadius, 2, brSpecular)
