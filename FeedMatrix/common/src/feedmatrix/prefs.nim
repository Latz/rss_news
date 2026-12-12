## FeedMatrix's settings as settings.json next to the database, e.g.
##   {"font": "Cascadia Mono", "fontSize": 13, "readView": "auto", "feedDaemon": "auto", "daemonUrl": "", "daemonToken": "", "daemonInsecure": false, "fetchWorkers": 16, "blindSearch": "standard", "theme": "blue-dark", "lastSource": "feed:12"}
## Keys this program does not know survive a save. The daemon token is stored DPAPI-encrypted for the Windows user (as
## before). A settings.txt from earlier versions is read once when there is no settings.json yet.
import std/[json, os, strutils, tables]
import feedbackend
import winsys
import reader2/settings
import ../../../common/src/feedsfile   # writeFileAtomic
from theme import AutoTheme

const
  DefaultFont* = when defined(windows): "Cascadia Mono" else: "Monospace"   # Linux: fontconfig's monospace alias
  DefaultTheme* = when defined(windows): Themes[0] else: AutoTheme          # Linux: follows the desktop (portal)
  DefaultPt* = 13
  FontSizes* = 8 .. 40
  FetchWorkers* = 1 .. 16        # parallel fetch threads (feedcore caps at 16)

type Prefs* = object
  font*: string
  fontPt*: int
  readView*: string              # READ's default view: one of ReadViews
  wrapHeadlines*: bool
  density*: int                  # row spacing everywhere: index into Densities (light, normal, dense, insane)
  feedBars*: bool                # 24-hour bars next to each feed in SOURCES
  rankFeeds*: bool               # feeds used often (clicks, reading time) move up in their folder
  featuredCount*: int            # feeds listed under ★ FEATURED
  showErrors*: bool              # the ⚠ ERRORS group is listed
  markAboveRead*: bool           # a click on a headline marks the headlines above it read
  mouseMode*: bool               # button bars above and below the panes (F11, :mouse)
  imagesAll*: bool               # every feed shows its pictures, over the setting per feed (:images all)
  navCols*: int                  # feed list width in characters
  readPct*: int                  # READ pane, percent of the room right of the feed list
  fetchWorkers*: int             # parallel fetch threads of the own fetcher
  blindSearch*: string           # one of BlindSearches
  theme*: string                 # one of Themes
  sort*: string                  # headline order: "" (time), "age", "source", "title"; "-" before it: reversed
  lastSource*: string            # SOURCES row selected at the last exit: "all", "starred", "folder:<id>", "feed:<id>"
  collapsed*: seq[int64]         # folder ids closed in SOURCES
  muted*: seq[string]            # :mute words: headlines holding one are hidden and marked read
  daemon*: DaemonSettings

proc defaultPrefs*(): Prefs = Prefs(font: DefaultFont, fontPt: DefaultPt, readView: "auto", density: 1, featuredCount: 10, showErrors: true, navCols: 32, readPct: 55, fetchWorkers: 16, blindSearch: "standard", theme: DefaultTheme, lastSource: "all")

proc isKind(root: JsonNode, key: string, kinds: set[JsonNodeKind]): bool =
  ## `root{key}` is nil for a missing key, so it cannot be asked for its kind.
  root.hasKey(key) and root[key].kind in kinds

proc fromJson*(root: JsonNode): Prefs =
  ## Missing or wrongly typed keys give the defaults, the font size is clamped.
  result = defaultPrefs()
  if root.kind != JObject: return
  if root.isKind("font", {JString}) and root["font"].getStr.strip().len > 0: result.font = root["font"].getStr.strip()
  if root.isKind("fontSize", {JInt, JFloat}): result.fontPt = clamp(root["fontSize"].getInt, FontSizes.a, FontSizes.b)
  if root.isKind("pageText", {JBool}) and not root["pageText"].getBool: result.readView = "feed"   # before readView: page text off
  if root.isKind("readView", {JString}) and root["readView"].getStr in ReadViews: result.readView = root["readView"].getStr
  if root.isKind("wrapHeadlines", {JBool}): result.wrapHeadlines = root["wrapHeadlines"].getBool
  if root.isKind("denseDisplay", {JBool}) and root["denseDisplay"].getBool: result.density = 2   # before layout: the old on/off switch
  if root.isKind("layout", {JString}) and root["layout"].getStr in Densities: result.density = Densities.find(root["layout"].getStr)
  if root.isKind("feedBars", {JBool}): result.feedBars = root["feedBars"].getBool
  if root.isKind("rankFeeds", {JBool}): result.rankFeeds = root["rankFeeds"].getBool
  if root.isKind("featuredCount", {JInt, JFloat}): result.featuredCount = clamp(root["featuredCount"].getInt, 0, 50)
  if root.isKind("showErrors", {JBool}): result.showErrors = root["showErrors"].getBool
  if root.isKind("markAboveRead", {JBool}): result.markAboveRead = root["markAboveRead"].getBool
  if root.isKind("mouseMode", {JBool}): result.mouseMode = root["mouseMode"].getBool
  if root.isKind("imagesAll", {JBool}): result.imagesAll = root["imagesAll"].getBool
  if root.isKind("navCols", {JInt, JFloat}): result.navCols = clamp(root["navCols"].getInt, NavCols.a, NavCols.b)
  if root.isKind("readPct", {JInt, JFloat}): result.readPct = clamp(root["readPct"].getInt, ReadPcts.a, ReadPcts.b)
  if root.isKind("fetchWorkers", {JInt, JFloat}): result.fetchWorkers = clamp(root["fetchWorkers"].getInt, FetchWorkers.a, FetchWorkers.b)
  if root.isKind("blindSearch", {JString}) and root["blindSearch"].getStr in BlindSearches: result.blindSearch = root["blindSearch"].getStr
  if root.isKind("theme", {JString}) and (root["theme"].getStr in Themes or root["theme"].getStr == AutoTheme): result.theme = root["theme"].getStr
  if root.isKind("sort", {JString}): result.sort = root["sort"].getStr
  if root.isKind("lastSource", {JString}): result.lastSource = root["lastSource"].getStr
  if root.isKind("collapsed", {JArray}):
    for n in root["collapsed"]:
      if n.kind == JInt: result.collapsed.add n.getBiggestInt
  if root.isKind("muted", {JArray}):
    for n in root["muted"]:
      if n.kind == JString and n.getStr.len > 0: result.muted.add n.getStr
  result.daemon.setting = case root{"feedDaemon"}.getStr
                          of "never": dsNever
                          of "remote": dsRemote
                          else: dsAuto
  result.daemon.url = root{"daemonUrl"}.getStr
  result.daemon.token = unprotectSecret(root{"daemonToken"}.getStr)
  result.daemon.insecure = root{"daemonInsecure"}.getBool

proc intoJson*(root: JsonNode, prefs: Prefs) =
  root["font"] = %prefs.font
  root["fontSize"] = %prefs.fontPt
  if root.hasKey("pageText"): root.delete("pageText")   # replaced by readView
  root["readView"] = %prefs.readView
  root["wrapHeadlines"] = %prefs.wrapHeadlines
  if root.hasKey("denseDisplay"): root.delete("denseDisplay")   # replaced by layout
  root["layout"] = %Densities[clamp(prefs.density, 0, Densities.high)]
  root["feedBars"] = %prefs.feedBars
  root["rankFeeds"] = %prefs.rankFeeds
  root["featuredCount"] = %prefs.featuredCount
  root["showErrors"] = %prefs.showErrors
  root["markAboveRead"] = %prefs.markAboveRead
  root["mouseMode"] = %prefs.mouseMode
  root["imagesAll"] = %prefs.imagesAll
  root["navCols"] = %prefs.navCols
  root["readPct"] = %prefs.readPct
  root["fetchWorkers"] = %prefs.fetchWorkers
  root["blindSearch"] = %prefs.blindSearch
  root["theme"] = %prefs.theme
  root["sort"] = %prefs.sort
  root["lastSource"] = %prefs.lastSource
  root["collapsed"] = %prefs.collapsed
  root["muted"] = %prefs.muted
  root["feedDaemon"] = %["auto", "never", "remote"][ord(prefs.daemon.setting)]   # DaemonSetting order: dsAuto, dsNever, dsRemote
  root["daemonUrl"] = %normalizeDaemonUrl(prefs.daemon.url)
  root["daemonToken"] = %protectSecret(prefs.daemon.token)
  root["daemonInsecure"] = %prefs.daemon.insecure

proc parsePrefs*(text: string): tuple[ok: bool, prefs: Prefs] =
  ## ok = false: not a JSON object (the caller keeps what it has).
  try:
    let root = parseJson(text)
    if root.kind == JObject: result = (true, fromJson(root))
  except CatchableError: discard

proc writePrefs*(path: string, prefs: Prefs): string =
  ## Merges `prefs` into the file (unknown keys stay; a file that is not a JSON object is replaced, a copy kept as .bad), writes it only when the
  ## text changes, and returns the text now in the file.
  var root = newJObject()
  if fileExists(path):
    try:
      let old = parseJson(readFile(path))
      if old.kind == JObject: root = old
      else: raise newException(ValueError, "not an object")
    except CatchableError:
      try: copyFile(path, path & ".bad")             # a file with a typo is replaced, but not lost
      except CatchableError: discard
  root.intoJson(prefs)
  result = root.pretty() & "\n"
  let current = try: readFile(path) except CatchableError: ""
  if result != current: writeFileAtomic(path, result)

proc readPrefs*(path, legacyDir: string): tuple[prefs: Prefs, text: string] =
  ## The file's settings and its text. Without a file the settings come from `legacyDir`/settings.txt (defaults if
  ## that is missing too) and are written out as the new file.
  if fileExists(path):
    result.text = try: readFile(path) except CatchableError: ""
    let parsed = parsePrefs(result.text)
    result.prefs = if parsed.ok: parsed.prefs else: defaultPrefs()
    return
  let old = readSettings(legacyDir)
  result.prefs = defaultPrefs()
  result.prefs.font = old.getOrDefault("font", DefaultFont)
  try: result.prefs.fontPt = clamp(parseInt(old.getOrDefault("fontSize", $DefaultPt)), FontSizes.a, FontSizes.b)
  except ValueError: discard
  if old.getOrDefault("pageText", "1") == "0": result.prefs.readView = "feed"
  result.prefs.daemon = loadDaemonSettings(legacyDir)
  result.text = writePrefs(path, result.prefs)
