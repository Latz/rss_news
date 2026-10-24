## The Newsboard window's behaviour, independent of the platform: state changes (data, view options, pictures), the reaction to
## clicks / hover and the context-menu entries. The state record is in boardstate.nim, the frame drawing in boarddraw.nim,
## the text helpers in boardtext.nim (all three are re-exported from here).
##
## Nothing here knows Win32 or GTK. A platform provides
##   * a window that calls `onSize`, `updateHover`, `clickAt`, ... and `drawFrame` with its canvas, and
##   * a canvas type `C` with these primitives (all coordinates in pixels, colours are `Brush` roles):
##       fillRect(c, left, top, right, bottom, brush)
##       fillRoundedRect(c, left, top, right, bottom, radius, brush)
##       strokeRoundedRect(c, left, top, right, bottom, radius, brush)       1 px line
##       fillEllipse(c, centerX, centerY, radiusX, radiusY, brush)
##       strokeEllipse(c, centerX, centerY, radiusX, radiusY, brush, width)
##       drawTextRaw(c, font, text, box, brush)                              clipped to `box`, wraps at its width
##       measureRaw(c, font, text): float32                                  width of one line
##       textHeightRaw(c, font, text, width): float32                        height when wrapped to `width`
##       clearSurface(c, rgb, alpha)
##       pushOpacity(c, alpha) / popOpacity(c)                               everything drawn in between is blended at `alpha` (tab fade)
##       drawImage(c, key, image, x, y, width, height, radius, border): bool  cover-cropped, rounded; false = failed
##   The text measuring is memoized here (call `clearTextCache()` whenever the fonts are rebuilt).
## Layout geometry (regions, rows, pure ranking) is in layout.nim.

import std/[times, strutils, tables, sets, sequtils]
import ../model, ../config, ../trend, ../i18n, ../eventlog, ../localrank, ../platform
import ../fetcher/imagefetch
import ./[layout, themecolors, boardtypes, boardstate, boardtext, boarddraw]

export layout, themecolors, boardtypes, boardstate, boardtext, boarddraw

# ---------------------------------------------------------------- state / layout

proc requestRender*() =
  if gBoard.invalidate != nil: gBoard.invalidate()

proc tipImageUrlOf(s: BoardState): string =
  ## The feed picture of the hovered row's article ("" if none).
  if s.hoverRow >= 0 and s.hoverRow < s.view.rows.len: s.board[s.view.rows[s.hoverRow]].imageUrl else: ""

proc heroImageUrlOf(s: BoardState): string =
  ## The hero's picture: its own, else the first one of the story's other publishers.
  if s.view.hero < 0: return ""
  if s.board[s.view.hero].imageUrl.len > 0: return s.board[s.view.hero].imageUrl
  for sourceIndex in s.view.info.getOrDefault(s.view.hero).sourceIdx:
    if s.board[sourceIndex].imageUrl.len > 0: return s.board[sourceIndex].imageUrl

proc syncHeroImage(s: var BoardState) =
  ## Keeps the picture state in step with the hero: drops the old picture when the hero changed and
  ## starts the download of the new one (one at a time; the image message continues from there).
  let url = heroImageUrlOf(s)
  if url != s.heroImageUrl:
    s.heroImage = DecodedImage()
    s.heroImageUrl = url
  if not s.ready or imageBusy(): return
  if url.len == 0:   # the feed names no picture: look at the article's own page (once per link)
    if s.view.hero >= 0:
      let link = s.board[s.view.hero].link
      if (link.startsWith("http://") or link.startsWith("https://")) and link notin s.pagesWithoutImage:
        discard requestPageImage(link, s.wakeTarget, s.imageMsg)
    return
  if s.heroImage.width > 0 or url in s.failedImages: return
  discard requestImage(url, s.wakeTarget, s.imageMsg)

proc syncTipImage(s: var BoardState) =
  ## Fetches the hovered row's feed picture for its tooltip (the one image worker is shared with the hero).
  let url = tipImageUrlOf(s)
  if url.len == 0 or url in s.tipImages or url in s.failedImages or not s.ready or imageBusy(): return
  discard requestImage(url, s.wakeTarget, s.imageMsg)

var recomputeHeld* = false   ## startup sets several view options in a row: one recompute at the end instead of one each

proc recompute*(s: var BoardState, animate = false) =
  ## `animate`: new articles arrived - rows that moved glide to their slot, a new one fades in.
  if recomputeHeld: return
  let wasFading = s.fadeStart != 0 and fadeAlpha(s) < 1
  let oldKeys = s.rowKeys   # the shown stories' keys (the view's board indices belong to the previous board)
  s.fadeStart = 0; s.fadeOldValid = false   # the old content's indices may not fit the new board: no crossfade across a recompute
  s.rowAnimStart = 0; s.rowFrom.setLen(0)
  let lock = s.heroLocks.getOrDefault(s.activeTab)
  s.view = selectView(s.board, s.activeTab, s.heroMaxAgeSecs, s.subRows, minScore = s.minScore,
                      lock = lock, holdSeconds = s.heroHoldSeconds, breakScore = s.heroBreakScore,
                      heroAgePenalty = s.heroAgePenalty,
                      dismissed = s.dismissed, preferred = s.preferredCategories, avoided = s.avoidedCategories,
                      excluded = s.excludedTerms,
                      interest = s.interest, ratingModel = s.ratingModel)
  recordScores(s.trend, s.view.leadScores)
  if s.expandedHeroKey != s.view.heroKey: s.expandedHeroKey = ""
  if s.view.heroKey.len == 0: s.heroLocks.del(s.activeTab)
  elif s.view.heroKey != lock.key:   # a new hero: its hold time starts now
    s.heroLocks[s.activeTab] = HeroLock(key: s.view.heroKey, since: getTime())
  s.regions = computeRegions(s.width.float32, s.height.float32, s.subRows)
  s.rowKeys = s.view.rows.mapIt(trendKey(s.board[it]))
  if animate and not wasFading and oldKeys.len > 0 and s.rowKeys.len > 0:
    var changed = false
    for rowPos, key in s.rowKeys:
      let was = oldKeys.find(key)
      s.rowFrom.add(was)
      if was != rowPos: changed = true
    if changed:
      s.rowAnimStart = nowTicks()
      if s.startRowAnim != nil: s.startRowAnim()
    else: s.rowFrom.setLen(0)
  syncHeroImage(s)

proc onSize*(s: var BoardState, width, height: int32) =
  s.width = width; s.height = height
  recompute(s)
  requestRender()

proc setBoard*(board: seq[Headline]) =
  gBoard.board = board
  gBoard.loaded = true
  if gBoard.stopSkeleton != nil: gBoard.stopSkeleton()
  recompute(gBoard, animate = true)
  requestRender()

proc setCategories*(categories: seq[string]) =
  gBoard.tabs = tabNames(categories, gBoard.activeTab)
  if gBoard.activeTab notin gBoard.tabs: gBoard.activeTab = AllTab
  recompute(gBoard)
  requestRender()

proc setViewOptions*(subRows, heroMaxAgeHours, minScore: int, heroHoldHours: int = 0, heroBreakScore: int = 10,
                     preferredCategories: seq[string] = @[], avoidedCategories: seq[string] = @[],
                     excludedTerms: seq[string] = @[], heroAgePenaltyPct: int = 25) =
  gBoard.preferredCategories = preferredCategories
  gBoard.avoidedCategories = avoidedCategories
  gBoard.excludedTerms = excludedTerms
  gBoard.subRows = subRows
  gBoard.minScore = minScore
  gBoard.heroMaxAgeSecs = heroMaxAgeHours * 3600
  gBoard.heroHoldSeconds = heroHoldHours * 3600
  gBoard.heroBreakScore = heroBreakScore
  gBoard.heroAgePenalty = heroAgePenaltyPct.float / 100.0
  recompute(gBoard)
  requestRender()

proc setLocalRanking*(interest: InterestProfile, ratingModel: RatingModel) =
  gBoard.interest = interest
  gBoard.ratingModel = ratingModel
  recompute(gBoard)
  requestRender()

proc setDismissed*(keys: HashSet[string]) =
  gBoard.dismissed = keys
  recompute(gBoard)
  requestRender()

proc setStatus*(aiState: string) =
  logEvent(aiState)
  gBoard.aiState = aiState
  requestRender()

proc setFeedState*(text: string) =
  gBoard.feedState = text
  requestRender()

proc setWindowOpacity*(percent: int) =
  ## Live change of the main window's opacity (the settings window's slider): the brushes are rebuilt through
  ## the theme generation, the surface itself is cleared with the palette's alpha in `drawFrame`.
  gBoard.opacityPct = clamp(percent, MinWindowOpacity, 100)
  gBoard.palette = gBoard.palette.withOpacity(gBoard.opacityPct)
  inc gBoard.themeGen
  requestRender()

const OpacityStep* = 5   ## percent per wheel notch

proc stepOpacity*(s: var BoardState, notches: int) =
  ## Ctrl + mouse wheel: up = more opaque, down = more transparent; the result is handed on for saving.
  let percent = clamp(s.opacityPct + notches * OpacityStep, MinWindowOpacity, 100)
  if percent == s.opacityPct: return
  setWindowOpacity(percent)
  if not s.onOpacity.isNil: s.onOpacity(percent)

proc setThemeMode*(mode: ThemeMode) =
  ## Live change of the colour scheme (dark / light / follow the system) of the main window; dialogs opened
  ## afterwards pick it up through `resolvePalette`.
  gThemeMode = mode
  gBoard.palette = resolvePalette().withOpacity(gBoard.opacityPct)
  inc gBoard.themeGen
  requestRender()

proc refreshPalette*(s: var BoardState) =
  ## The system theme may have changed ("auto" follows it).
  let newPalette = resolvePalette().withOpacity(s.opacityPct)
  if newPalette != s.palette:
    s.palette = newPalette
    inc s.themeGen
    requestRender()

proc initBoard*(s: var BoardState, width, height: int32, onTop: bool, opacityPct: int) =
  ## Start values before the platform creates its window.
  s.opacityPct = clamp(opacityPct, MinWindowOpacity, 100)
  s.palette = resolvePalette().withOpacity(s.opacityPct)
  s.hoverTab = -1; s.hoverRow = -1; s.hoverSource = -1; s.hoverTrend = -1; s.hoverAuthor = -1
  s.activeTab = AllTab
  s.tabs = @[AllTab]
  s.subRows = 6
  s.heroMaxAgeSecs = 24 * 3600
  s.heroAgePenalty = HeroAgePenaltyPerHour
  s.alwaysOnTop = onTop
  s.width = width; s.height = height

# ---------------------------------------------------------------- input

proc hitTest*(s: BoardState, x, y: float32): Hit =
  result = (-1, -1, -1, false, false, false, false, -1, -1)
  if s.regions.gearBtn.contains(x, y): result.gear = true; return
  if s.regions.closeBtn.contains(x, y): result.close = true; return
  if y < TabBarH:
    for tabPos, tabRect in s.tabRects:
      if tabRect.contains(x, y): result.tab = tabPos; return
    return
  if s.view.hero >= 0 and s.regions.hero.contains(x, y):
    result.hero = true
    if s.heroTrendRect.contains(x, y): result.trend = 0
    for authorPos, authorRect in s.authorRects:
      if authorRect.contains(x, y): result.author = authorPos; return
    if s.heroPill.contains(x, y): result.pill = true
    else:
      for sourcePos, sourceRect in s.sourceRects:
        if sourceRect.contains(x, y): result.source = sourcePos; break
    return
  let row = rowAt(s.regions, x, y)
  if row >= 0 and row < s.view.rows.len:
    result.row = row
    if row < s.rowTrendRects.len and s.rowTrendRects[row].contains(x, y): result.trend = row + 1

proc isDragZone*(s: BoardState, x, y: float32): bool =
  ## Empty tab-bar space and the status bar move the window.
  let hit = hitTest(s, x, y)
  (y < TabBarH and hit.tab < 0 and not hit.close and not hit.gear) or y >= s.regions.status.y

proc isHot*(s: BoardState): bool =
  ## The pointer is on something clickable (hand cursor).
  s.hoverTab >= 0 or s.hoverRow >= 0 or s.hoverHero or s.hoverClose or s.hoverGear or s.hoverPill or s.hoverSource >= 0 or
    s.hoverAuthor >= 0

proc updateHover*(s: var BoardState, x, y: float32) =
  let hit = hitTest(s, x, y)
  if hit.row != s.hoverRow or hit.trend != s.hoverTrend:   # another row or arrow: its tooltip starts over
    s.tipVisible = false
    if s.setTipTimer != nil:
      s.setTipTimer(false)
      if hit.row >= 0 or hit.trend >= 0: s.setTipTimer(true)
  if hit.tab != s.hoverTab or hit.row != s.hoverRow or hit.hero != s.hoverHero or hit.close != s.hoverClose or
     hit.gear != s.hoverGear or hit.pill != s.hoverPill or hit.source != s.hoverSource or hit.trend != s.hoverTrend or
     hit.author != s.hoverAuthor:
    s.hoverTab = hit.tab; s.hoverRow = hit.row; s.hoverHero = hit.hero; s.hoverClose = hit.close
    s.hoverGear = hit.gear; s.hoverPill = hit.pill; s.hoverSource = hit.source; s.hoverTrend = hit.trend
    s.hoverAuthor = hit.author
    syncTipImage(s)   # a hovered row's picture starts downloading during the tooltip delay
    requestRender()

proc showTip*(s: var BoardState) =
  ## The tooltip delay timer fired: show the row's (or arrow's) tooltip if the pointer is still on it.
  if s.hoverRow >= 0 or s.hoverTrend >= 0:
    s.tipVisible = true
    requestRender()

proc openArticle(s: BoardState, article: Headline) =
  if s.openUrl != nil: activateArticle(article, s.openUrl, s.onArticleClick)

proc showTab(s: var BoardState, tab: string) =
  ## Switches tabs. An author page lives only while it is the active tab: leaving it removes its tab.
  var tabs: seq[string]
  for existing in s.tabs:
    if not existing.isAuthorTab or existing == tab: tabs.add(existing)
    else: s.heroLocks.del(existing)
  if tab.isAuthorTab and tab notin tabs: tabs.insert(tab, 1)   # right after "Alle", as tabNames places it
  s.tabs = tabs
  s.activeTab = tab
  let previousView = s.view   # crossfade: the old content stays drawn (fading out) while the new one fades in
  let previousImage = s.heroImage
  let previousImageUrl = s.heroImageUrl
  recompute(s)
  s.fadeOld = previousView; s.fadeOldImage = previousImage; s.fadeOldImageUrl = previousImageUrl
  s.fadeOldValid = previousView.hero >= 0 or previousView.rows.len > 0
  s.fadeStart = nowTicks()
  if s.startFade != nil: s.startFade()
  requestRender()

proc openAuthor*(s: var BoardState, name: string) =
  ## Opens the author page of `name`: a tab with every article of that person on the board.
  if name.len > 0: showTab(s, authorTab(name))

proc clickAt*(s: var BoardState, x, y: float32) =
  ## A completed left click (button released without dragging the window).
  s.tipVisible = false
  let hit = hitTest(s, x, y)
  if hit.gear:
    if s.onGear != nil: s.onGear()
  elif hit.close:
    if s.onQuit != nil: s.onQuit()
  elif hit.tab >= 0 and hit.tab < s.tabs.len:
    let tab = s.tabs[hit.tab]
    # a click on the open author page closes it (its label carries the "×")
    showTab(s, if tab.isAuthorTab and tab == s.activeTab: AllTab else: tab)
  elif hit.author >= 0 and hit.author < s.authorTargets.len:
    openAuthor(s, s.authorTargets[hit.author])
  elif hit.pill:   # fold the hero's other sources in or out
    s.expandedHeroKey = if s.expandedHeroKey == s.view.heroKey: "" else: s.view.heroKey
    requestRender()
  elif hit.source >= 0 and hit.source < s.sourceTargets.len:
    openArticle(s, s.board[s.sourceTargets[hit.source]])
  elif hit.hero and s.view.hero >= 0:
    openArticle(s, s.board[s.view.hero])
  elif hit.row >= 0:
    openArticle(s, s.board[s.view.rows[hit.row]])

proc articleAt*(s: BoardState, x, y: float32): int =
  ## Board index of the article under the point (hero or row), -1 if none.
  let hit = hitTest(s, x, y)
  if hit.hero and s.view.hero >= 0: s.view.hero
  elif hit.row >= 0 and hit.row < s.view.rows.len: s.view.rows[hit.row]
  else: -1

proc menuEntries*(s: BoardState, target: int): seq[MenuEntry] =
  ## The context menu. `target` = board index of the article under the cursor (-1 = none): adds the feedback entries.
  if target >= 0:
    result.add MenuEntry(command: mcSave, label: tr("Save – more like this"))
    result.add MenuEntry(command: mcDismiss, label: tr("Hide – less like this"))
    let names = authorNames(s.board[target].author)
    for namePos in 0 ..< min(names.len, MaxMenuAuthors):
      if authorTab(names[namePos]) != s.activeTab:
        result.add MenuEntry(command: MenuCommand(ord(mcAuthor1) + namePos), label: trf("Articles by {0}", names[namePos]))
    result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcRefresh, label: tr("Refresh now"))
  if not s.noAlwaysOnTop:
    result.add MenuEntry(command: mcToggleTop, label: tr("Always on top"), checked: s.alwaysOnTop)
  result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcSettings, label: tr("Settings…"))
  result.add MenuEntry(command: mcOpenFeeds, label: tr("Open feeds.json"))
  result.add MenuEntry(command: mcOpenSettings, label: tr("Open settings.json"))
  result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcQuit, label: tr("Quit"))

proc runMenuCommand*(s: var BoardState, command: MenuCommand, target: int) =
  template call(callback: proc ()) =
    if not callback.isNil: callback()
  case command
  of mcRefresh: call(s.onRefresh)
  of mcToggleTop: call(s.onToggleTop)
  of mcSettings: call(s.onGear)
  of mcSave, mcDismiss:
    if target >= 0 and target < s.board.len and not s.onSignal.isNil:
      s.onSignal(s.board[target], if command == mcSave: skSave else: skDismiss)
  of mcAuthor1, mcAuthor2, mcAuthor3:
    if target >= 0 and target < s.board.len:
      let names = authorNames(s.board[target].author)
      let namePos = ord(command) - ord(mcAuthor1)
      if namePos < names.len: openAuthor(s, names[namePos])
  of mcOpenFeeds: call(s.onOpenFeeds)
  of mcOpenSettings: call(s.onOpenSettings)
  of mcQuit: call(s.onQuit)

proc handleImageDone*(s: var BoardState) =
  ## The image worker has a result: store the decoded picture (hero or the hovered row's) or note the failure.
  let (ready, outcome) = pollImage()
  if not ready: return
  if outcome.pageUrl.len > 0:   # answer of a page lookup
    if outcome.pageImageUrl.len > 0 and not s.onPageImage.isNil:
      s.onPageImage(outcome.pageUrl, outcome.pageImageUrl)   # sets the url on the board; the picture follows
    else:
      s.pagesWithoutImage.incl(outcome.pageUrl)
  elif outcome.path.len == 0:
    s.failedImages.incl(outcome.url)
  elif outcome.url == s.heroImageUrl and s.decodeImage != nil:   # (the hero may have changed while it downloaded)
    s.heroImage = s.decodeImage(outcome.path, HeroImageWidth, HeroImageHeight)
    if s.heroImage.width == 0: s.failedImages.incl(outcome.url)
  if outcome.pageUrl.len == 0 and outcome.path.len > 0 and outcome.url == tipImageUrlOf(s) and
     outcome.url notin s.tipImages and s.decodeImage != nil:   # the hovered row's picture for its tooltip
    if s.tipImages.len >= MaxTipImages:
      s.tipImages.clear()
    let decoded = s.decodeImage(outcome.path, TipImageWidth, TipImageHeight)
    if decoded.width > 0: s.tipImages[outcome.url] = decoded
    else: s.failedImages.incl(outcome.url)
  syncHeroImage(s)   # next picture, if the hero moved on
  syncTipImage(s)
  requestRender()

proc handleUiEvent*(s: var BoardState, event: UiEvent): bool =
  ## Worker results that only need the matching callback of newsboard.nim. False = not one of these events.
  template call(callback: proc ()) =
    if not callback.isNil: callback()
  result = true
  case event
  of ueNone: result = false
  of ueFetchDone: call(s.onFetchDone)
  of ueAiDone: call(s.onAiDone)
  of ueEmbedDone: call(s.onEmbedDone)
  of ueImageDone: handleImageDone(s)
  of ueTopicsDone: call(s.onTopicsDone)
  of ueFeedLink: call(s.onFeedLink)
  of ueDaemonRead: call(s.onDaemonRead)
  of ueMergeStep: call(s.onMergeStep)
