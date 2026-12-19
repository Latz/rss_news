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

proc tipImageUrlOf(state: BoardState): string =
  ## The feed picture of the hovered row's article ("" if none).
  if state.hoverRow >= 0 and state.hoverRow < state.view.rows.len: state.board[state.view.rows[state.hoverRow]].imageUrl else: ""

proc heroImageUrlOf(state: BoardState): string =
  ## The hero's picture: its own, else the first one of the story's other publishers.
  if state.view.hero < 0: return ""
  if state.board[state.view.hero].imageUrl.len > 0: return state.board[state.view.hero].imageUrl
  for sourceIndex in state.view.info.getOrDefault(state.view.hero).sourceIdx:
    if state.board[sourceIndex].imageUrl.len > 0: return state.board[sourceIndex].imageUrl

proc syncHeroImage(state: var BoardState) =
  ## Keeps the picture state in step with the hero: drops the old picture when the hero changed and
  ## starts the download of the new one (one at a time; the image message continues from there).
  let url = heroImageUrlOf(state)
  if url != state.heroImageUrl:
    state.heroImage = DecodedImage()
    state.heroImageUrl = url
  if not state.ready or imageBusy(): return
  if url.len == 0:   # the feed names no picture: look at the article's own page (once per link)
    if state.view.hero >= 0:
      let link = state.board[state.view.hero].link
      if (link.startsWith("http://") or link.startsWith("https://")) and link notin state.pagesWithoutImage:
        discard requestPageImage(link, state.wakeTarget, state.imageMsg)
    return
  if state.heroImage.width > 0 or url in state.failedImages: return
  discard requestImage(url, state.wakeTarget, state.imageMsg)

proc syncTipImage(state: var BoardState) =
  ## Fetches the hovered row's feed picture for its tooltip (the one image worker is shared with the hero).
  let url = tipImageUrlOf(state)
  if url.len == 0 or url in state.tipImages or url in state.failedImages or not state.ready or imageBusy(): return
  discard requestImage(url, state.wakeTarget, state.imageMsg)

var recomputeHeld* = false   ## startup sets several view options in a row: one recompute at the end instead of one each

proc recompute*(state: var BoardState, animate = false) =
  ## `animate`: new articles arrived - rows that moved glide to their slot, a new one fades in.
  if recomputeHeld: return
  let wasFading = state.fadeStart != 0 and fadeAlpha(state) < 1
  let oldKeys = state.rowKeys   # the shown stories' keys (the view's board indices belong to the previous board)
  state.fadeStart = 0; state.fadeOldValid = false   # the old content's indices may not fit the new board: no crossfade across a recompute
  state.rowAnimStart = 0; state.rowFrom.setLen(0)
  let lock = state.heroLocks.getOrDefault(state.activeTab)
  state.view = selectView(state.board, state.activeTab, state.heroMaxAgeSecs, rowCount(state.height.float32, state.subRows), perCategory = state.perCategory, minScore = state.minScore,
                      lock = lock, holdSeconds = state.heroHoldSeconds, breakScore = state.heroBreakScore,
                      heroAgePenalty = state.heroAgePenalty,
                      dismissed = state.dismissed, preferred = state.preferredCategories, avoided = state.avoidedCategories,
                      excluded = state.excludedTerms,
                      interest = state.interest, ratingModel = state.ratingModel, feedBias = state.feedBias)
  recordScores(state.trend, state.view.leadScores)
  if state.expandedHeroKey != state.view.heroKey: state.expandedHeroKey = ""
  if state.view.heroKey.len == 0: state.heroLocks.del(state.activeTab)
  elif state.view.heroKey != lock.key:   # a new hero: its hold time starts now
    state.heroLocks[state.activeTab] = HeroLock(key: state.view.heroKey, since: getTime())
  state.regions = computeRegions(state.width.float32, state.height.float32, state.subRows)
  state.rowKeys = state.view.rows.mapIt(trendKey(state.board[it]))
  if animate and not wasFading and oldKeys.len > 0 and state.rowKeys.len > 0:
    var changed = false
    for rowPos, key in state.rowKeys:
      let was = oldKeys.find(key)
      state.rowFrom.add(was)
      if was != rowPos: changed = true
    if changed:
      state.rowAnimStart = nowTicks()
      if state.startRowAnim != nil: state.startRowAnim()
    else: state.rowFrom.setLen(0)
  syncHeroImage(state)

proc onSize*(state: var BoardState, width, height: int32) =
  let resized = width != state.width or height != state.height
  state.width = width; state.height = height
  # A drag fires this for every pixel: only a changed row count needs a new selection, otherwise just move the boxes.
  if resized and rowCount(height.float32, state.subRows) == state.regions.rows.len:
    state.regions = computeRegions(width.float32, height.float32, state.subRows)
    state.fadeStart = 0; state.fadeOldValid = false; state.rowAnimStart = 0; state.rowFrom.setLen(0)   # as recompute does
  else: recompute(state)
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
                     excludedTerms: seq[string] = @[], heroAgePenaltyPct: int = 25, perCategory: int = 0) =
  gBoard.preferredCategories = preferredCategories
  gBoard.avoidedCategories = avoidedCategories
  gBoard.excludedTerms = excludedTerms
  gBoard.subRows = subRows
  gBoard.perCategory = perCategory
  gBoard.minScore = minScore
  gBoard.heroMaxAgeSecs = heroMaxAgeHours * 3600
  gBoard.heroHoldSeconds = heroHoldHours * 3600
  gBoard.heroBreakScore = heroBreakScore
  gBoard.heroAgePenalty = heroAgePenaltyPct.float / 100.0
  recompute(gBoard)
  requestRender()

proc setFeedBias*(bias: Table[string, int]) =
  gBoard.feedBias = bias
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

proc stepOpacity*(state: var BoardState, notches: int) =
  ## Ctrl + mouse wheel: up = more opaque, down = more transparent; the result is handed on for saving.
  let percent = clamp(state.opacityPct + notches * OpacityStep, MinWindowOpacity, 100)
  if percent == state.opacityPct: return
  setWindowOpacity(percent)
  if not state.onOpacity.isNil: state.onOpacity(percent)

proc setThemeMode*(mode: ThemeMode) =
  ## Live change of the colour scheme (dark / light / follow the system) of the main window; dialogs opened
  ## afterwards pick it up through `resolvePalette`.
  gThemeMode = mode
  gBoard.palette = resolvePalette().withOpacity(gBoard.opacityPct)
  inc gBoard.themeGen
  requestRender()

proc refreshPalette*(state: var BoardState) =
  ## The system theme may have changed ("auto" follows it).
  let newPalette = resolvePalette().withOpacity(state.opacityPct)
  if newPalette != state.palette:
    state.palette = newPalette
    inc state.themeGen
    requestRender()

proc initBoard*(state: var BoardState, width, height: int32, onTop: bool, opacityPct: int) =
  ## Start values before the platform creates its window.
  state.opacityPct = clamp(opacityPct, MinWindowOpacity, 100)
  state.palette = resolvePalette().withOpacity(state.opacityPct)
  state.hoverTab = -1; state.hoverRow = -1; state.hoverSource = -1; state.hoverTrend = -1; state.hoverAuthor = -1
  state.activeTab = AllTab
  state.tabs = @[AllTab]
  state.subRows = 6
  state.heroMaxAgeSecs = 24 * 3600
  state.heroAgePenalty = HeroAgePenaltyPerHour
  state.alwaysOnTop = onTop
  state.width = width; state.height = height

# ---------------------------------------------------------------- input

proc hitTest*(state: BoardState, x, y: float32): Hit =
  result = (-1, -1, -1, false, false, false, false, false, -1, -1)
  if state.regions.gearBtn.contains(x, y): result.gear = true; return
  if state.onTray != nil and state.regions.trayBtn.contains(x, y): result.tray = true; return
  if state.regions.closeBtn.contains(x, y): result.close = true; return
  if y < TabBarH:
    for tabPos, tabRect in state.tabRects:
      if tabRect.contains(x, y): result.tab = tabPos; return
    return
  if state.view.hero >= 0 and state.regions.hero.contains(x, y):
    result.hero = true
    if state.heroTrendRect.contains(x, y): result.trend = 0
    for authorPos, authorRect in state.authorRects:
      if authorRect.contains(x, y): result.author = authorPos; return
    if state.heroPill.contains(x, y): result.pill = true
    else:
      for sourcePos, sourceRect in state.sourceRects:
        if sourceRect.contains(x, y): result.source = sourcePos; break
    return
  let row = rowAt(state.regions, x, y)
  if row >= 0 and row < state.view.rows.len:
    result.row = row
    if row < state.rowTrendRects.len and state.rowTrendRects[row].contains(x, y): result.trend = row + 1

proc isDragZone*(state: BoardState, x, y: float32): bool =
  ## Empty tab-bar space and the status bar move the window.
  let hit = hitTest(state, x, y)
  (y < TabBarH and hit.tab < 0 and not hit.close and not hit.gear and not hit.tray) or y >= state.regions.status.y

proc isHot*(state: BoardState): bool =
  ## The pointer is on something clickable (hand cursor).
  state.hoverTab >= 0 or state.hoverRow >= 0 or state.hoverHero or state.hoverClose or state.hoverGear or state.hoverTray or state.hoverPill or state.hoverSource >= 0 or
    state.hoverAuthor >= 0

proc updateHover*(state: var BoardState, x, y: float32) =
  let hit = hitTest(state, x, y)
  if hit.row != state.hoverRow or hit.trend != state.hoverTrend:   # another row or arrow: its tooltip starts over
    state.tipVisible = false
    if state.setTipTimer != nil:
      state.setTipTimer(false)
      if hit.row >= 0 or hit.trend >= 0: state.setTipTimer(true)
  if hit.tab != state.hoverTab or hit.row != state.hoverRow or hit.hero != state.hoverHero or hit.close != state.hoverClose or
     hit.gear != state.hoverGear or hit.tray != state.hoverTray or hit.pill != state.hoverPill or hit.source != state.hoverSource or hit.trend != state.hoverTrend or
     hit.author != state.hoverAuthor:
    state.hoverTab = hit.tab; state.hoverRow = hit.row; state.hoverHero = hit.hero; state.hoverClose = hit.close
    state.hoverGear = hit.gear; state.hoverTray = hit.tray; state.hoverPill = hit.pill; state.hoverSource = hit.source; state.hoverTrend = hit.trend
    state.hoverAuthor = hit.author
    syncTipImage(state)   # a hovered row's picture starts downloading during the tooltip delay
    requestRender()

proc showTip*(state: var BoardState) =
  ## The tooltip delay timer fired: show the row's (or arrow's) tooltip if the pointer is still on it.
  if state.hoverRow >= 0 or state.hoverTrend >= 0:
    state.tipVisible = true
    requestRender()

proc openArticle(state: BoardState, article: Headline) =
  if state.openUrl != nil: activateArticle(article, state.openUrl, state.onArticleClick)

proc showTab(state: var BoardState, tab: string) =
  ## Switches tabs. An author page lives only while it is the active tab: leaving it removes its tab.
  var tabs: seq[string]
  for existing in state.tabs:
    if not existing.isAuthorTab or existing == tab: tabs.add(existing)
    else: state.heroLocks.del(existing)
  if tab.isAuthorTab and tab notin tabs: tabs.insert(tab, 1)   # right after "Alle", as tabNames places it
  state.tabs = tabs
  state.activeTab = tab
  let previousView = state.view   # crossfade: the old content stays drawn (fading out) while the new one fades in
  let previousImage = state.heroImage
  let previousImageUrl = state.heroImageUrl
  recompute(state)
  state.fadeOld = previousView; state.fadeOldImage = previousImage; state.fadeOldImageUrl = previousImageUrl
  state.fadeOldValid = previousView.hero >= 0 or previousView.rows.len > 0
  state.fadeStart = nowTicks()
  if state.startFade != nil: state.startFade()
  requestRender()

proc openAuthor*(state: var BoardState, name: string) =
  ## Opens the author page of `name`: a tab with every article of that person on the board.
  if name.len > 0: showTab(state, authorTab(name))

proc clickAt*(state: var BoardState, x, y: float32) =
  ## A completed left click (button released without dragging the window).
  state.tipVisible = false
  let hit = hitTest(state, x, y)
  if hit.gear:
    if state.onGear != nil: state.onGear()
  elif hit.tray:
    state.onTray()
  elif hit.close:
    if state.onQuit != nil: state.onQuit()
  elif hit.tab >= 0 and hit.tab < state.tabs.len:
    let tab = state.tabs[hit.tab]
    # a click on the open author page closes it (its label carries the "×")
    showTab(state, if tab.isAuthorTab and tab == state.activeTab: AllTab else: tab)
  elif hit.author >= 0 and hit.author < state.authorTargets.len:
    openAuthor(state, state.authorTargets[hit.author])
  elif hit.pill:   # fold the hero's other sources in or out
    state.expandedHeroKey = if state.expandedHeroKey == state.view.heroKey: "" else: state.view.heroKey
    requestRender()
  elif hit.source >= 0 and hit.source < state.sourceTargets.len:
    openArticle(state, state.board[state.sourceTargets[hit.source]])
  elif hit.hero and state.view.hero >= 0:
    openArticle(state, state.board[state.view.hero])
  elif hit.row >= 0:
    openArticle(state, state.board[state.view.rows[hit.row]])

proc articleAt*(state: BoardState, x, y: float32): int =
  ## Board index of the article under the point (hero or row), -1 if none.
  let hit = hitTest(state, x, y)
  if hit.hero and state.view.hero >= 0: state.view.hero
  elif hit.row >= 0 and hit.row < state.view.rows.len: state.view.rows[hit.row]
  else: -1

proc menuEntries*(state: BoardState, target: int): seq[MenuEntry] =
  ## The context menu. `target` = board index of the article under the cursor (-1 = none): adds the feedback entries.
  if target >= 0:
    result.add MenuEntry(command: mcSave, label: tr("Save – more like this"))
    result.add MenuEntry(command: mcDismiss, label: tr("Hide – less like this"))
    let names = authorNames(state.board[target].author)
    for namePos in 0 ..< min(names.len, MaxMenuAuthors):
      if authorTab(names[namePos]) != state.activeTab:
        result.add MenuEntry(command: MenuCommand(ord(mcAuthor1) + namePos), label: trf("Articles by {0}", names[namePos]))
    result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcRefresh, label: tr("Refresh now"))
  if not state.noAlwaysOnTop:
    result.add MenuEntry(command: mcToggleTop, label: tr("Always on top"), checked: state.alwaysOnTop)
  result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcSettings, label: tr("Settings…"))
  result.add MenuEntry(command: mcOpenFeeds, label: tr("Open feeds.json"))
  result.add MenuEntry(command: mcOpenSettings, label: tr("Open settings.json"))
  result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcQuit, label: tr("Quit"))

proc runMenuCommand*(state: var BoardState, command: MenuCommand, target: int) =
  template call(callback: proc ()) =
    if not callback.isNil: callback()
  case command
  of mcRefresh: call(state.onRefresh)
  of mcToggleTop: call(state.onToggleTop)
  of mcSettings: call(state.onGear)
  of mcSave, mcDismiss:
    if target >= 0 and target < state.board.len and not state.onSignal.isNil:
      state.onSignal(state.board[target], if command == mcSave: skSave else: skDismiss)
  of mcAuthor1, mcAuthor2, mcAuthor3:
    if target >= 0 and target < state.board.len:
      let names = authorNames(state.board[target].author)
      let namePos = ord(command) - ord(mcAuthor1)
      if namePos < names.len: openAuthor(state, names[namePos])
  of mcOpenFeeds: call(state.onOpenFeeds)
  of mcOpenSettings: call(state.onOpenSettings)
  of mcQuit: call(state.onQuit)

proc handleImageDone*(state: var BoardState) =
  ## The image worker has a result: store the decoded picture (hero or the hovered row's) or note the failure.
  let (ready, outcome) = pollImage()
  if not ready: return
  if outcome.pageUrl.len > 0:   # answer of a page lookup
    if outcome.pageImageUrl.len > 0 and not state.onPageImage.isNil:
      state.onPageImage(outcome.pageUrl, outcome.pageImageUrl)   # sets the url on the board; the picture follows
    else:
      state.pagesWithoutImage.incl(outcome.pageUrl)
  elif outcome.path.len == 0:
    state.failedImages.incl(outcome.url)
  elif outcome.url == state.heroImageUrl and state.decodeImage != nil:   # (the hero may have changed while it downloaded)
    state.heroImage = state.decodeImage(outcome.path, HeroImageWidth, HeroImageHeight)
    if state.heroImage.width == 0: state.failedImages.incl(outcome.url)
  if outcome.pageUrl.len == 0 and outcome.path.len > 0 and outcome.url == tipImageUrlOf(state) and
     outcome.url notin state.tipImages and state.decodeImage != nil:   # the hovered row's picture for its tooltip
    if state.tipImages.len >= MaxTipImages:
      state.tipImages.clear()
    let decoded = state.decodeImage(outcome.path, TipImageWidth, TipImageHeight)
    if decoded.width > 0: state.tipImages[outcome.url] = decoded
    else: state.failedImages.incl(outcome.url)
  syncHeroImage(state)   # next picture, if the hero moved on
  syncTipImage(state)
  requestRender()

proc handleUiEvent*(state: var BoardState, event: UiEvent): bool =
  ## Worker results that only need the matching callback of newsboard.nim. False = not one of these events.
  template call(callback: proc ()) =
    if not callback.isNil: callback()
  result = true
  case event
  of ueNone: result = false
  of ueFetchDone: call(state.onFetchDone)
  of ueAiDone: call(state.onAiDone)
  of ueEmbedDone: call(state.onEmbedDone)
  of ueImageDone: handleImageDone(state)
  of ueTopicsDone: call(state.onTopicsDone)
  of ueFeedLink: call(state.onFeedLink)
  of ueDaemonRead: call(state.onDaemonRead)
  of ueMergeStep: call(state.onMergeStep)
