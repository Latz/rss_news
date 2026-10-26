## Persistence: settings.json, editions on disk (JSON + cached images), archive index, small state.
## Layout: %APPDATA%\Papercut\{settings.json, state.json, editions\<id>\{edition.json, <article>.img, read}}
import std/[os, json, jsonutils, tables, algorithm, strutils, hashes]
import model

type
  FeedSource* = object
    name*, url*: string

  Settings* = object
    morningTime*, eveningTime*: string     # "HH:MM", local time
    leadMinutes*: int                      # generation starts this long before publication
    maxArticles*: int                      # 15..25
    manualCooldownMinutes*: int            # throttle for "Neue Ausgabe anfordern"
    keepEditions*: int
    dark*: bool
    renderer*: string                      # "software" (default: low memory, fast start) or "hardware"
    feeds*: seq[FeedSource]
    feedDaemon*: string                    # "" / "auto" (default) or "never": never look for the feeddaemon

  State* = object
    lastManualAt*: int64
    lastSource*: string                    # where the last edition's articles came from (shown on the last page)
    seen*: Table[string, int64]            # article id -> unix time it was printed (cross-edition dedupe)

proc defaultSettings*(): Settings =
  Settings(morningTime: "07:00", eveningTime: "18:00", leadMinutes: 15, maxArticles: 22,
           manualCooldownMinutes: 120, keepEditions: 60, dark: false, renderer: "software",
           feeds: @[
             FeedSource(name: "Tagesschau", url: "https://www.tagesschau.de/index~rss2.xml"),
             FeedSource(name: "Spiegel", url: "https://www.spiegel.de/schlagzeilen/index.rss"),
             FeedSource(name: "Heise", url: "https://www.heise.de/rss/heise-atom.xml"),
             FeedSource(name: "Deutschlandfunk", url: "https://www.deutschlandfunk.de/nachrichten-100.rss"),
             FeedSource(name: "BBC News", url: "https://feeds.bbci.co.uk/news/rss.xml"),
             FeedSource(name: "Ars Technica", url: "https://feeds.arstechnica.com/arstechnica/index")])

proc dataDir*(): string =
  let base = getEnv("PAPERCUT_HOME", getEnv("APPDATA", getHomeDir()) / "Papercut")
  createDir base
  base

proc editionsDir*(): string =
  result = dataDir() / "editions"
  createDir result

proc editionDir*(id: string): string = editionsDir() / id

proc loadSettings*(): Settings =
  let path = dataDir() / "settings.json"
  result = defaultSettings()
  if fileExists(path):
    try:
      result = parseJson(readFile path).jsonTo(Settings, Joptions(allowMissingKeys: true, allowExtraKeys: true))
      if result.feeds.len == 0: result.feeds = defaultSettings().feeds
    except CatchableError: discard
  else:
    writeFile path, pretty(toJson(result))
  result.maxArticles = clamp(result.maxArticles, 15, 25)

proc saveSettings*(settings: Settings) =
  try: writeFile dataDir() / "settings.json", pretty(toJson(settings))
  except CatchableError: discard

proc loadState*(): State =
  try: result = parseJson(readFile dataDir() / "state.json").jsonTo(State, Joptions(allowMissingKeys: true, allowExtraKeys: true))
  except CatchableError: discard

proc saveState*(state: State) =
  try: writeFile dataDir() / "state.json", $toJson(state)
  except CatchableError: discard

proc articleId*(url: string): string =
  ## Stable short id from the URL (fragment and tracking query removed by the caller if wanted).
  toHex(int64(hash(url)) and 0xFFFFFFFFFFFF, 12).toLowerAscii

proc imagePath*(edId, artId: string): string = editionDir(edId) / (artId & ".img")

proc saveEdition*(edition: Edition) =
  let dir = editionDir edition.id
  createDir dir
  var arts = newJArray()
  for id in edition.order:
    if id in edition.articles: arts.add toJson(edition.articles[id])
  let j = %*{"id": edition.id, "editionType": $edition.editionType, "createdAt": edition.createdAt,
             "order": edition.order, "articles": arts}
  let tmp = dir / "edition.json.tmp"
  writeFile tmp, $j
  moveFile tmp, dir / "edition.json"          # atomic publish: readers never see a half-written edition

proc loadEdition*(id: string): Edition =
  let path = editionDir(id) / "edition.json"
  let j = parseJson(readFile path)
  result.id = j["id"].getStr
  result.editionType = parseEnum[EditionType](j["editionType"].getStr, etMorning)
  result.createdAt = j["createdAt"].getBiggestInt
  for orderId in j["order"]: result.order.add orderId.getStr
  for article in j["articles"]:
    let art = article.jsonTo(Article, Joptions(allowMissingKeys: true, allowExtraKeys: true))
    result.articles[art.id] = art
  result.isRead = fileExists(editionDir(id) / "read")

proc markRead*(id: string) =
  try: writeFile editionDir(id) / "read", ""
  except CatchableError: discard

proc listEditionIds*(): seq[string] =
  ## Newest first. Ids sort chronologically within a day only via the slot suffix, so sort by
  ## the stored createdAt-independent key: date, then slot rank.
  for kind, path in walkDir(editionsDir()):
    if kind == pcDir and fileExists(path / "edition.json"): result.add path.extractFilename
  proc rank(id: string): string =
    # yyyy-MM-dd-morning < yyyy-MM-dd-evening ; specials (yyyy-MM-dd-HHmm-special) by time
    let date = id[0 .. 9]
    let rest = id[11 .. ^1]
    if rest == "morning": date & "-0700"
    elif rest == "evening": date & "-1800"
    else: date & "-" & rest[0 .. 3]
  result.sort(proc(left, right: string): int = cmp(rank(right), rank(left)))

proc pruneEditions*(keep: int) =
  let ids = listEditionIds()
  for i in keep ..< ids.len:
    try: removeDir editionDir(ids[i])
    except CatchableError: discard
