## FeedMatrix's settings as settings.json next to the database, e.g.
##   {"font": "Cascadia Mono", "fontSize": 13, "readView": "auto", "feedDaemon": "auto", "daemonUrl": "", "daemonToken": "", "daemonInsecure": false, "fetchWorkers": 16, "blindSearch": "standard", "theme": "blue-dark", "lastSource": "feed:12"}
## Keys this program does not know survive a save. The daemon token is stored DPAPI-encrypted for the Windows user.
##
## Input:  the path of the file, or its text (parsePrefs) or JSON (fromJson); the settings to write (Prefs).
## Output: the settings, the default for each missing or wrong key; the file, with the text now in it.
import std/[json, os, strutils]
import feedbackend
import winsys
import reader2/settings
import feedsfile/feedsfile   # writeFileAtomic
from theme import AutoTheme
from language import AutoLanguage

const
  DefaultFont* = when defined(windows): "Cascadia Mono" else: "Monospace"   # Linux: fontconfig's monospace alias
  DefaultTheme* = when defined(windows): Themes[0] else: AutoTheme          # Linux: follows the desktop (portal)
  DefaultPt* = 13
  FontSizes* = 8 .. 40
  FetchWorkers* = 1 .. 16        # parallel fetch threads (feedcore caps at 16)

type SavedSearch* = object       # a row under / SEARCH in SOURCES
  id*: int64                     # > 0, stays the same when it is renamed
  name*, words*: string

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
  language*: string              # "auto" or a locale with a file in lang ("de"), "en" = the source texts
  sort*: string                  # headline order: "" (time), "age", "source", "title"; "-" before it: reversed
  lastSource*: string            # SOURCES row selected at the last exit: "all", "starred", "folder:<id>", "feed:<id>"
  collapsed*: seq[int64]         # folder ids closed in SOURCES
  muted*: seq[string]            # :mute words: headlines holding one are hidden and marked read
  alerts*: seq[string]           # addresses of the feeds whose new stories are announced by a system message
  searches*: seq[SavedSearch]    # `/words > name`
  daemon*: DaemonSettings

proc defaultPrefs*(): Prefs =
  ## The settings of a new installation.
  ## Input:  none
  ## Output: the settings
  Prefs(font: DefaultFont, fontPt: DefaultPt, readView: "auto", density: 1, featuredCount: 10, showErrors: true, navCols: 32, readPct: 55, fetchWorkers: 16, blindSearch: "standard", language: AutoLanguage, theme: DefaultTheme, lastSource: "all")

proc isKind(root: JsonNode, key: string, kinds: set[JsonNodeKind]): bool =
  ## `root{key}` is nil for a missing key, so it cannot be asked for its kind.
  ## Input:  root: the object; key: the key; kinds: the JSON types allowed
  ## Output: true: the key is there with such a value
  root.hasKey(key) and root[key].kind in kinds

proc take(root: JsonNode, key: string, value: var bool) =
  ## Reads an on / off value.
  ## Input:  root: the object; key: the key
  ## Output: value; unchanged when the key is missing or wrongly typed
  if root.isKind(key, {JBool}): value = root[key].getBool

proc take(root: JsonNode, key: string, value: var int, allowed: Slice[int]) =
  ## Reads a number.
  ## Input:  root: the object; key: the key; allowed: the range it is clamped to
  ## Output: value; unchanged when the key is missing or wrongly typed
  if root.isKind(key, {JInt, JFloat}): value = clamp(root[key].getInt, allowed.a, allowed.b)

proc take(root: JsonNode, key: string, value: var string) =
  ## Reads a text.
  ## Input:  root: the object; key: the key
  ## Output: value; unchanged when the key is missing or wrongly typed
  if root.isKind(key, {JString}): value = root[key].getStr

proc take(root: JsonNode, key: string, value: var string, choices: openArray[string]) =
  ## Reads one of several texts.
  ## Input:  root: the object; key: the key; choices: the texts allowed
  ## Output: value; unchanged when the key is missing, wrongly typed or not one of them
  if root.isKind(key, {JString}) and root[key].getStr in choices: value = root[key].getStr

iterator entries(root: JsonNode, key: string): JsonNode =
  ## The entries of a list.
  ## Input:  root: the object; key: the key
  ## Output: each entry; none when the key is missing or no list
  if root.isKind(key, {JArray}):
    for entry in root[key]: yield entry

proc takeSearches(root: JsonNode, prefs: var Prefs) =
  ## Reads the saved searches; those without name or words are left out.
  ## Input:  root: the object
  ## Output: prefs.searches, each with an id of its own
  var highest = 0'i64
  for n in root.entries("searches"):
    var search = SavedSearch(id: n{"id"}.getBiggestInt, name: n{"name"}.getStr.strip(), words: n{"words"}.getStr.strip())
    if search.name.len == 0 or search.words.len == 0: continue
    if search.id <= highest: search.id = highest + 1   # added by hand: no id, or one already used
    highest = search.id
    prefs.searches.add search

proc takeLists(root: JsonNode, prefs: var Prefs) =
  ## Reads the lists: closed folders, muted words, feeds with an alert, saved searches; broken entries are left out.
  ## Input:  root: the object
  ## Output: prefs.collapsed, prefs.muted, prefs.alerts, prefs.searches (each with an id of its own)
  for n in root.entries("collapsed"):
    if n.kind == JInt: prefs.collapsed.add n.getBiggestInt
  for n in root.entries("muted"):
    if n.kind == JString and n.getStr.len > 0: prefs.muted.add n.getStr
  for n in root.entries("alerts"):
    if n.kind == JString: prefs.alerts.add n.getStr
  root.takeSearches(prefs)

proc fromJson*(root: JsonNode): Prefs =
  ## The settings a settings.json holds.
  ## Missing or wrongly typed keys give the defaults, the font size is clamped.
  ## Input:  root: the parsed file
  ## Output: the settings, the daemon token decrypted
  result = defaultPrefs()
  if root.kind != JObject: return
  if root.isKind("font", {JString}) and root["font"].getStr.strip().len > 0: result.font = root["font"].getStr.strip()
  root.take("fontSize", result.fontPt, FontSizes)
  root.take("readView", result.readView, ReadViews)
  root.take("wrapHeadlines", result.wrapHeadlines)
  var layout = Densities[result.density]
  root.take("layout", layout, Densities)
  result.density = Densities.find(layout)
  root.take("feedBars", result.feedBars)
  root.take("rankFeeds", result.rankFeeds)
  root.take("featuredCount", result.featuredCount, 0 .. 50)
  root.take("showErrors", result.showErrors)
  root.take("markAboveRead", result.markAboveRead)
  root.take("mouseMode", result.mouseMode)
  root.take("imagesAll", result.imagesAll)
  root.take("navCols", result.navCols, NavCols)
  root.take("readPct", result.readPct, ReadPcts)
  root.take("fetchWorkers", result.fetchWorkers, FetchWorkers)
  root.take("blindSearch", result.blindSearch, BlindSearches)
  root.take("theme", result.theme, @Themes & AutoTheme)
  if root.isKind("language", {JString}) and root["language"].getStr.len > 0: result.language = root["language"].getStr
  root.take("sort", result.sort)
  root.take("lastSource", result.lastSource)
  root.takeLists(result)
  result.daemon.setting = case root{"feedDaemon"}.getStr
                          of "never": dsNever
                          of "remote": dsRemote
                          else: dsAuto
  result.daemon.url = root{"daemonUrl"}.getStr
  result.daemon.token = unprotectSecret(root{"daemonToken"}.getStr)
  result.daemon.insecure = root{"daemonInsecure"}.getBool

proc intoJson*(root: JsonNode, prefs: Prefs) =
  ## Writes the settings into the JSON object; its other keys stay.
  ## Input:  root: the object; prefs: the settings
  ## Output: `root` with the settings, the daemon token encrypted
  root["font"] = %prefs.font
  root["fontSize"] = %prefs.fontPt
  root["readView"] = %prefs.readView
  root["wrapHeadlines"] = %prefs.wrapHeadlines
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
  root["language"] = %prefs.language
  root["sort"] = %prefs.sort
  root["lastSource"] = %prefs.lastSource
  root["collapsed"] = %prefs.collapsed
  root["muted"] = %prefs.muted
  root["alerts"] = %prefs.alerts
  root["searches"] = %prefs.searches
  root["feedDaemon"] = %["auto", "never", "remote"][ord(prefs.daemon.setting)]   # DaemonSetting order: dsAuto, dsNever, dsRemote
  root["daemonUrl"] = %normalizeDaemonUrl(prefs.daemon.url)
  root["daemonToken"] = %protectSecret(prefs.daemon.token)
  root["daemonInsecure"] = %prefs.daemon.insecure

proc parsePrefs*(text: string): tuple[ok: bool, prefs: Prefs] =
  ## The settings a settings.json holds, from its text.
  ## ok = false: not a JSON object (the caller keeps what it has).
  ## Input:  text: the file's text
  ## Output: ok and the settings
  try:
    let root = parseJson(text)
    if root.kind == JObject: result = (true, fromJson(root))
  except CatchableError: discard

proc writePrefs*(path: string, prefs: Prefs): string =
  ## Merges `prefs` into the file (unknown keys stay; a file that is not a JSON object is replaced, a copy kept as .bad), writes it only when the
  ## text changes, and returns the text now in the file.
  ## Input:  path: the file; prefs: the settings
  ## Output: the text; raises when the file cannot be written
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

proc readPrefs*(path: string): tuple[prefs: Prefs, text: string] =
  ## The file's settings and its text. Without a file the defaults are written out as the new file.
  ## Input:  path: the file
  ## Output: prefs: the settings, the defaults for an unreadable file; text: "" when it cannot be read
  if fileExists(path):
    result.text = try: readFile(path) except CatchableError: ""
    let parsed = parsePrefs(result.text)
    result.prefs = if parsed.ok: parsed.prefs else: defaultPrefs()
    return
  result.prefs = defaultPrefs()
  result.text = writePrefs(path, result.prefs)
