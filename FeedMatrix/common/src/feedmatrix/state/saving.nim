## settings.json and feeds.json: the shared state written to them, the settings read from their file.
##
## Input:  the shared state and the database (saving), settings.json (loadPrefs).
## Output: the files, with their text kept in prefsSeen / feedsSeen; the settings in the shared state; a status message when a
##         file cannot be written.
import std/[sets, strutils, sequtils]
import queries/queries, feedsfile/feedsfile
import ../prefs/prefs, ../prefs/language
import types, colors, variables
import gettext_i18n

useDomain "feedmatrix"

const SortNames: array[SortCol, string] = ["", "age", "source", "title"]   # settings.json "sort"

proc savePrefs*() =
  ## Writes the settings to settings.json.
  ## Input:  none (the settings of the shared state)
  ## Output: the file, prefsSeen; statusMessage when it cannot be written
  try: prefsSeen = writePrefs(prefsPath, Prefs(language: languageName, font: fontName, fontPt: fontPt, readView: $defaultView, wrapHeadlines: wrapHeadlines, density: density, feedBars: feedBars, rankFeeds: rankFeeds, featuredCount: featuredCount, showErrors: showErrors, markAboveRead: markAboveRead, mouseMode: mouseMode, imagesAll: imagesAll, navCols: navCols, readPct: readPct, fetchWorkers: fetchWorkers, blindSearch: blindSearch, theme: themeName,
                                           sort: (if sortRev: "-" else: "") & SortNames[sortCol], lastSource: lastSource, collapsed: toSeq(collapsed), muted: muted, alerts: toSeq(alerts), searches: savedSearches, daemon: daemon))
  except CatchableError as e: statusMessage = tr("settings not saved: $1", [e.msg])

proc loadPrefs*() =
  ## Reads settings.json at the start.
  ## Input:  none (the file at prefsPath)
  ## Output: the settings of the shared state, language and theme set
  let (loaded, text) = readPrefs(prefsPath)
  prefsSeen = text
  languageName = loaded.language
  applyLanguage(languageName)
  fontName = loaded.font
  fontPt = loaded.fontPt
  defaultView = parseEnum[ReadView](loaded.readView, rvAuto)
  wrapHeadlines = loaded.wrapHeadlines
  density = loaded.density
  feedBars = loaded.feedBars
  rankFeeds = loaded.rankFeeds
  featuredCount = loaded.featuredCount
  showErrors = loaded.showErrors
  markAboveRead = loaded.markAboveRead
  mouseMode = loaded.mouseMode
  imagesAll = loaded.imagesAll
  navCols = loaded.navCols
  readPct = loaded.readPct
  fetchWorkers = loaded.fetchWorkers
  blindSearch = loaded.blindSearch
  themeName = loaded.theme
  discard applyTheme(themeName)
  lastSource = loaded.lastSource
  collapsed = toHashSet(loaded.collapsed)
  muted = loaded.muted
  alerts = toHashSet(loaded.alerts)
  savedSearches = loaded.searches
  sortRev = loaded.sort.startsWith("-")
  sortCol = scNone
  for column in SortCol:
    if SortNames[column] == loaded.sort.strip(chars = {'-'}, trailing = false): sortCol = column
  if sortCol == scNone: sortRev = false
  daemon = loaded.daemon

proc writeFeedsFile*() =
  ## The subscriptions after a change made here. The watcher sees the write and finds the text it knows.
  ## Input:  none (the store)
  ## Output: feeds.json, feedsSeen; statusMessage when it cannot be written
  try:
    let text = database.feedsToJson()
    if text != feedsSeen:
      writeFileAtomic(feedsPath, text)
      feedsSeen = text
  except CatchableError as e: statusMessage = tr("feeds.json not saved: $1", [e.msg])
