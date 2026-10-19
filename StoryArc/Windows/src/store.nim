## Flat-file persistence next to the executable: feeds.txt (URLs) and articles.tsv.
## Line format: ts \t feed \t link \t title \t snippet
import std/[os, strutils, sets, hashes]
import model

const defaultFeeds = """
https://feeds.bbci.co.uk/news/world/rss.xml
https://feeds.npr.org/1001/rss.xml
https://www.tagesschau.de/index~rss2.xml
https://www.heise.de/rss/heise-atom.xml
https://feeds.arstechnica.com/arstechnica/index
https://www.theverge.com/rss/index.xml
"""

const MaxStored = 20000

proc appDir*(): string =
  ## Next to the executable; STORYARC_DIR overrides it (tests).
  result = getEnv("STORYARC_DIR")
  if result.len == 0: result = getAppDir()

type Settings* = object
  glass*: bool               ## frosted-glass window (blur behind + translucent tint)
  glassAlpha*: float32       ## opacity of the window surface 0.25 .. 1
  sortBySize*: bool          ## story order: false = by recency, true = by number of articles
  streamView*: bool          ## false = timeline, true = streamgraph
  panel*: bool               ## chronicle panel of the selected story on the right

proc loadSettings*(): Settings =
  ## settings.txt next to the exe: `glass=on|off`, `glassAlpha=0.72`, `sort=recency|size`, `view=time|stream`,
  ## `panel=on|off`; missing or unreadable -> glass on, timeline, panel on.
  result = Settings(glass: true, glassAlpha: 0.72, panel: true)
  let p = appDir() / "settings.txt"
  if not fileExists(p): return
  for l in lines(p):
    let kv = l.strip().split('=', 1)
    if kv.len != 2: continue
    case kv[0].strip().toLowerAscii
    of "glass": result.glass = kv[1].strip().toLowerAscii notin ["off", "false", "0", "no"]
    of "glassalpha":
      try: result.glassAlpha = clamp(parseFloat(kv[1].strip()).float32, 0.25'f32, 1'f32)
      except ValueError: discard
    of "sort": result.sortBySize = kv[1].strip().toLowerAscii == "size"
    of "view": result.streamView = kv[1].strip().toLowerAscii == "stream"
    of "panel": result.panel = kv[1].strip().toLowerAscii notin ["off", "false", "0", "no"]
    else: discard

proc saveSettings*(s: Settings) =
  writeFile(appDir() / "settings.txt", "glass=" & (if s.glass: "on" else: "off") & "\nglassAlpha=" &
            formatFloat(s.glassAlpha, ffDecimal, 2) & "\nsort=" &
            (if s.sortBySize: "size" else: "recency") & "\nview=" & (if s.streamView: "stream" else: "time") &
            "\npanel=" & (if s.panel: "on" else: "off") & "\n")

proc loadFeeds*(): seq[string] =
  let p = appDir() / "feeds.txt"
  if not fileExists(p): writeFile(p, "# one feed URL per line\n" & defaultFeeds.strip() & "\n")
  for l in lines(p):
    let s = l.strip()
    if s.len > 0 and s[0] != '#': result.add s

proc feedDaemonNever*(): bool =
  ## `feedDaemon=never` anywhere in feeds.txt (e.g. as a comment line) keeps StoryArc off the feeddaemon.
  let p = appDir() / "feeds.txt"
  if not fileExists(p): return false
  for l in lines(p):
    if l.strip().replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true

proc saveFeeds*(urls: seq[string], never: bool) =
  var s = "# one feed URL per line\n"
  if never: s.add "# feedDaemon=never\n"
  for u in urls: s.add u & "\n"
  writeFile(appDir() / "feeds.txt", s)

proc parseLine*(line: string, a: var Article): bool =
  let f = line.split('\t')
  if f.len < 4: return false
  try:
    a = Article(ts: parseBiggestInt(f[0]), feed: int16(parseInt(f[1])), link: f[2], title: f[3],
                snippet: if f.len > 4: f[4] else: "", parent: -1)
    return true
  except ValueError:
    return false

proc loadArticles*(): seq[Article] =
  let p = appDir() / "articles.tsv"
  if not fileExists(p): return
  for l in lines(p):
    var a: Article
    if parseLine(l, a): result.add a

proc saveArticles*(arts: seq[Article]) =
  var s = newStringOfCap(arts.len * 200)
  let start = max(0, arts.len - MaxStored)
  for i in start ..< arts.len:
    let a = arts[i]
    s.add $a.ts & '\t' & $a.feed & '\t' & a.link & '\t' & a.title & '\t' & a.snippet & '\n'
  let tmp = appDir() / "articles.tsv.tmp"
  writeFile(tmp, s)
  moveFile(tmp, appDir() / "articles.tsv")

proc linkSet*(arts: seq[Article]): HashSet[Hash] =
  for a in arts: result.incl hash(a.link)
