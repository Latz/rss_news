## settings.json and feeds.json changed by someone else: the running program follows them.
##
## Input:  the two files; a text already known (written here) is skipped.
## Output: the settings applied in the shared state; the subscriptions in the database made to match the file; a status message, also
##         for a file that is not valid.
import std/[sets, strutils, tables]
import feedlink
import queries/queries, feedsfile/feedsfile
import reader2/daemonfeed, reader2/settings
import ../prefs/prefs, ../state/state, ../model/model
import ownfetch, daemonevents
import gettext_i18n

useDomain "feedmatrix"

proc reloadFeedsFile*(startup = false) =
  ## feeds.json changed (or is read at start): the store is made to match it. At start nothing is reloaded, appInit does.
  ## Input:  startup: true = called by appInit
  ## Output: the store changed, lists reloaded, the daemon told, statusMessage; nothing when the text is the known one
  let text = try: readFile(feedsPath) except CatchableError: return
  if text == feedsSeen: return
  feedsSeen = text
  let applied = database.applyFeedsJson(text)
  if not applied.ok:
    statusMessage = tr("feeds.json not applied: $1", [applied.error])
    return
  if startup: feedsFileWins = applied.added + applied.removed + applied.changed > 0
  else:
    reloadCounts()
    rebuildView()
    recomputeHeat()
    linkSetFeeds(database.toEntries())
    if applied.added > 0 and linkBuiltinActive(): startRefreshNow()
  statusMessage = tr("feeds.json: $1 added, $2 removed, $3 changed", [$applied.added, $applied.removed, $applied.changed])

proc reloadPrefsFile*() =
  ## settings.json changed: font, page text and daemon follow it.
  ## Input:  none (the file at prefsPath)
  ## Output: the settings of the shared state changed; statusMessage when the file is no valid JSON
  let text = try: readFile(prefsPath) except CatchableError: return
  if text == prefsSeen: return
  prefsSeen = text
  let parsed = parsePrefs(text)
  if not parsed.ok:
    statusMessage = tr("settings.json is not valid JSON, the settings stay as they are")
    return
  let loadedPrefs = parsed.prefs
  if loadedPrefs.font != fontName or loadedPrefs.fontPt != fontPt:
    fontName = loadedPrefs.font
    fontPt = loadedPrefs.fontPt
    applyFont()
  if loadedPrefs.readView != $defaultView:
    defaultView = parseEnum[ReadView](loadedPrefs.readView, rvAuto)
    readFor = 0                         # shown again in the new view
  wrapHeadlines = loadedPrefs.wrapHeadlines
  feedBars = loadedPrefs.feedBars
  if loadedPrefs.rankFeeds != rankFeeds or loadedPrefs.featuredCount != featuredCount:
    rankFeeds = loadedPrefs.rankFeeds
    featuredCount = loadedPrefs.featuredCount
    rankSnap.clear()
    reloadCounts()
  if loadedPrefs.showErrors != showErrors:
    showErrors = loadedPrefs.showErrors
    reloadCounts()
  alerts = toHashSet(loadedPrefs.alerts)
  navCols = loadedPrefs.navCols
  readPct = loadedPrefs.readPct
  fetchWorkers = loadedPrefs.fetchWorkers   # used from the next refresh on
  blindSearch = loadedPrefs.blindSearch
  if loadedPrefs.theme != themeName: setTheme(loadedPrefs.theme)
  if loadedPrefs.language != languageName: setLanguage(loadedPrefs.language)
  if loadedPrefs.daemon != daemon:
    daemon = loadedPrefs.daemon
    daemonRowid = 0
    restartLink(linkConfig())
