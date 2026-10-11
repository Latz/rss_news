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
  var s = newStringOfCap(arts.len * 600)
  for a in arts.values:
    s.add [escField(a.id), $a.publishedAt, $a.location.point.lat, $a.location.point.lon,
           $a.location.confidence, (if a.location.isExplicitGeoRSS: "1" else: "0"),
           $a.importanceScore, (if a.readStatus: "1" else: "0"), (if a.bookmarked: "1" else: "0"),
           a.category, escField(a.publisher), escField(a.location.locationName), escField(a.url),
           escField(a.title), escField(a.teaser)].join("\t")
    s.add '\n'
  let tmp = articlesPath() & ".tmp"
  writeFile(tmp, s)
  moveFile(tmp, articlesPath())

proc loadArticles*(cutoff: int64): Table[string, Article] =
  result = initTable[string, Article]()
  let p = articlesPath()
  if not fileExists(p): return
  for line in lines(p):
    let f = line.split('\t')
    if f.len < 15: continue
    try:
      var a = Article(id: unescField(f[0]), publishedAt: parseBiggestInt(f[1]),
                      category: f[9], publisher: unescField(f[10]), url: unescField(f[12]),
                      title: unescField(f[13]), teaser: unescField(f[14]),
                      importanceScore: int8(parseInt(f[6])), readStatus: f[7] == "1", bookmarked: f[8] == "1")
      a.location = ArticleLocation(point: GeoPoint(lat: parseFloat(f[2]), lon: parseFloat(f[3])),
                                   confidence: parseFloat(f[4]).float32, isExplicitGeoRSS: f[5] == "1",
                                   locationName: unescField(f[11]))
      if a.publishedAt >= cutoff or a.bookmarked: result[a.id] = a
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
    let l = line.strip()
    if l.len == 0 or l[0] == '#': continue
    let f = l.split('|')
    if f.len < 5: continue
    try:
      result.add Feed(name: f[0].strip, url: f[1].strip,
                      home: GeoPoint(lat: parseFloat(f[2]), lon: parseFloat(f[3])),
                      regional: f[4].strip == "1", defaultCategory: if f.len > 5: f[5].strip else: "")
    except ValueError: discard

proc feedDaemonNever*(): bool =
  ## `feedDaemon=never` anywhere in feeds.txt (e.g. as a comment line) keeps NewsRadar off the feeddaemon.
  if not fileExists(feedsPath()): return false
  for line in lines(feedsPath()):
    if line.strip().replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true

proc appendFeeds*(added: seq[Feed]) =
  ## Feeds that only the daemon knew: appended without a home point (not regional, no default category).
  var s = ""
  for f in added: s.add [f.name.replace("|", "/"), f.url, "0", "0", "0", ""].join("|") & "\n"
  let fh = open(feedsPath(), fmAppend)
  defer: fh.close()
  fh.write s

proc loadFences*(): seq[Geofence] =
  if not fileExists(fencesPath()):
    return @[Geofence(name: "Kassel + 25 km", center: GeoPoint(lat: KasselLat, lon: KasselLon), radiusKm: 25)]
  for line in lines(fencesPath()):
    let f = line.split('|')
    if f.len < 4: continue
    try:
      result.add Geofence(name: f[0], center: GeoPoint(lat: parseFloat(f[1]), lon: parseFloat(f[2])),
                          radiusKm: parseFloat(f[3]))
    except ValueError: discard

proc saveFences*(fences: seq[Geofence]) =
  var s = ""
  for f in fences:
    s.add "$1|$2|$3|$4\n" % [f.name.replace("|", "/"), $f.center.lat, $f.center.lon, $f.radiusKm]
  writeFile(fencesPath(), s)
