## Persistence under %APPDATA%\newsradar: article cache (TSV), feed list, geofences.
## Plain files instead of SQLite keep the exe free of any DLL; 5k articles load in a few ms.
import std/[os, strutils, tables]
import geo, util

const RetentionDays* = 30

proc dataDir*(): string =
  result = getEnv("APPDATA") / "newsradar"
  createDir(result)

proc articlesPath(): string = dataDir() / "articles.tsv"
proc feedsPath(): string = dataDir() / "feeds.txt"
proc fencesPath(): string = dataDir() / "geofences.txt"

proc saveArticles*(arts: Table[string, Article]) =
  var text = newStringOfCap(arts.len * 600)
  for article in arts.values:
    text.add [escField(article.id), $article.publishedAt, $article.location.point.lat, $article.location.point.lon,
           $article.location.confidence, (if article.location.isExplicitGeoRSS: "1" else: "0"),
           $article.importanceScore, (if article.readStatus: "1" else: "0"), (if article.bookmarked: "1" else: "0"),
           article.category, escField(article.publisher), escField(article.location.locationName), escField(article.url),
           escField(article.title), escField(article.teaser)].join("\t")
    text.add '\n'
  let tmp = articlesPath() & ".tmp"
  writeFile(tmp, text)
  moveFile(tmp, articlesPath())

proc loadArticles*(cutoff: int64): Table[string, Article] =
  result = initTable[string, Article]()
  let path = articlesPath()
  if not fileExists(path): return
  for line in lines(path):
    let fields = line.split('\t')
    if fields.len < 15: continue
    try:
      var article = Article(id: unescField(fields[0]), publishedAt: parseBiggestInt(fields[1]),
                      category: fields[9], publisher: unescField(fields[10]), url: unescField(fields[12]),
                      title: unescField(fields[13]), teaser: unescField(fields[14]),
                      importanceScore: int8(parseInt(fields[6])), readStatus: fields[7] == "1", bookmarked: fields[8] == "1")
      article.location = ArticleLocation(point: GeoPoint(lat: parseFloat(fields[2]), lon: parseFloat(fields[3])),
                                   confidence: parseFloat(fields[4]).float32, isExplicitGeoRSS: fields[5] == "1",
                                   locationName: unescField(fields[11]))
      if article.publishedAt >= cutoff or article.bookmarked: result[article.id] = article
    except ValueError: discard

const defaultFeeds = """
# NewsRadar feeds  --  name | url | home-lat | home-lon | regional(1/0) | default category (optional)
# Lines starting with # are ignored. Edit freely; restart or press R to reload.
HNA Kassel|https://www.hna.de/kassel/rssfeed.rdf|51.3127|9.4797|1|
hessenschau|https://www.hessenschau.de/index.rss|50.1109|8.6821|1|
tagesschau|https://www.tagesschau.de/index~rss2.xml|53.5511|9.9937|0|Politik
"""

proc loadFeeds*(): seq[Feed] =
  if not fileExists(feedsPath()): writeFile(feedsPath(), defaultFeeds)
  for line in lines(feedsPath()):
    let trimmed = line.strip()
    if trimmed.len == 0 or trimmed[0] == '#': continue
    let fields = trimmed.split('|')
    if fields.len < 5: continue
    try:
      result.add Feed(name: fields[0].strip, url: fields[1].strip,
                      home: GeoPoint(lat: parseFloat(fields[2]), lon: parseFloat(fields[3])),
                      regional: fields[4].strip == "1", defaultCategory: if fields.len > 5: fields[5].strip else: "")
    except ValueError: discard

proc feedDaemonNever*(): bool =
  ## `feedDaemon=never` anywhere in feeds.txt (e.g. as a comment line) keeps NewsRadar off the feeddaemon.
  if not fileExists(feedsPath()): return false
  for line in lines(feedsPath()):
    if line.strip().replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true

proc appendFeeds*(added: seq[Feed]) =
  ## Feeds that only the daemon knew: appended without a home point (not regional, no default category).
  var text = ""
  for fields in added: text.add [fields.name.replace("|", "/"), fields.url, "0", "0", "0", ""].join("|") & "\n"
  let file = open(feedsPath(), fmAppend)
  defer: file.close()
  file.write text

proc loadFences*(): seq[Geofence] =
  if not fileExists(fencesPath()):
    return @[Geofence(name: "Kassel + 25 km", center: GeoPoint(lat: KasselLat, lon: KasselLon), radiusKm: 25)]
  for line in lines(fencesPath()):
    let fields = line.split('|')
    if fields.len < 4: continue
    try:
      result.add Geofence(name: fields[0], center: GeoPoint(lat: parseFloat(fields[1]), lon: parseFloat(fields[2])),
                          radiusKm: parseFloat(fields[3]))
    except ValueError: discard

proc saveFences*(fences: seq[Geofence]) =
  var text = ""
  for fields in fences:
    text.add "$1|$2|$3|$4\n" % [fields.name.replace("|", "/"), $fields.center.lat, $fields.center.lon, $fields.radiusKm]
  writeFile(fencesPath(), text)
