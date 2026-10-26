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
  let path = appDir() / "settings.txt"
  if not fileExists(path): return
  for line in lines(path):
    let pair = line.strip().split('=', 1)
    if pair.len != 2: continue
    case pair[0].strip().toLowerAscii
    of "glass": result.glass = pair[1].strip().toLowerAscii notin ["off", "false", "0", "no"]
    of "glassalpha":
      try: result.glassAlpha = clamp(parseFloat(pair[1].strip()).float32, 0.25'f32, 1'f32)
      except ValueError: discard
    of "sort": result.sortBySize = pair[1].strip().toLowerAscii == "size"
    of "view": result.streamView = pair[1].strip().toLowerAscii == "stream"
    of "panel": result.panel = pair[1].strip().toLowerAscii notin ["off", "false", "0", "no"]
    else: discard

proc saveSettings*(settings: Settings) =
  writeFile(appDir() / "settings.txt", "glass=" & (if settings.glass: "on" else: "off") & "\nglassAlpha=" &
            formatFloat(settings.glassAlpha, ffDecimal, 2) & "\nsort=" &
            (if settings.sortBySize: "size" else: "recency") & "\nview=" & (if settings.streamView: "stream" else: "time") &
            "\npanel=" & (if settings.panel: "on" else: "off") & "\n")

proc loadFeeds*(): seq[string] =
  let path = appDir() / "feeds.txt"
  if not fileExists(path): writeFile(path, "# one feed URL per line\n" & defaultFeeds.strip() & "\n")
  for line in lines(path):
    let trimmed = line.strip()
    if trimmed.len > 0 and trimmed[0] != '#': result.add trimmed

proc feedDaemonNever*(): bool =
  ## `feedDaemon=never` anywhere in feeds.txt (e.g. as a comment line) keeps StoryArc off the feeddaemon.
  let path = appDir() / "feeds.txt"
  if not fileExists(path): return false
  for line in lines(path):
    if line.strip().replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true

proc saveFeeds*(urls: seq[string], never: bool) =
  var text = "# one feed URL per line\n"
  if never: text.add "# feedDaemon=never\n"
  for url in urls: text.add url & "\n"
  writeFile(appDir() / "feeds.txt", text)

proc parseLine*(line: string, article: var Article): bool =
  let fields = line.split('\t')
  if fields.len < 4: return false
  try:
    article = Article(ts: parseBiggestInt(fields[0]), feed: int16(parseInt(fields[1])), link: fields[2], title: fields[3],
                snippet: if fields.len > 4: fields[4] else: "", parent: -1)
    return true
  except ValueError:
    return false

proc loadArticles*(): seq[Article] =
  let path = appDir() / "articles.tsv"
  if not fileExists(path): return
  for line in lines(path):
    var article: Article
    if parseLine(line, article): result.add article

proc saveArticles*(arts: seq[Article]) =
  var text = newStringOfCap(arts.len * 200)
  let start = max(0, arts.len - MaxStored)
  for i in start ..< arts.len:
    let article = arts[i]
    text.add $article.ts & '\t' & $article.feed & '\t' & article.link & '\t' & article.title & '\t' & article.snippet & '\n'
  let tmp = appDir() / "articles.tsv.tmp"
  writeFile(tmp, text)
  moveFile(tmp, appDir() / "articles.tsv")

proc linkSet*(arts: seq[Article]): HashSet[Hash] =
  for article in arts: result.incl hash(article.link)
