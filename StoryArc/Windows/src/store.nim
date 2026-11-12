## Flat-file persistence next to the executable: feeds.txt (URLs) and articles.tsv.
## Line format: ts \t feed \t link \t title \t snippet
import std/[os, strutils, sets, hashes]
from feedbackend import DaemonSetting, dsAuto, dsNever, dsRemote
import winsys
import model

const defaultFeeds = """
https://feeds.bbci.co.uk/news/world/rss.xml
https://feeds.npr.org/1001/rss.xml
https://www.tagesschau.de/index~rss2.xml
https://www.heise.de/rss/heise-atom.xml
https://feeds.arstechnica.com/arstechnica/index
https://www.theverge.com/rss/index.xml
"""

const MaxStored* = 20000   ## articles kept in articles.tsv and in memory (clusterjob drops older ones)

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
  daemon*: DaemonSetting     ## dsAuto = local feeddaemon when it runs, dsNever = own fetching, dsRemote = external daemon
  daemonUrl*, daemonToken*: string   ## dsRemote; kept when switched off, so the address is not lost
  daemonInsecure*: bool      ## dsRemote: accept an untrusted TLS certificate

proc normalizeDaemonUrl*(url: string): string =
  ## "host:8766" -> "http://host:8766"; trailing slashes and a pasted "/rpc" are dropped. "" stays "".
  result = url.strip
  if result.len == 0: return
  if "://" notin result: result = "http://" & result
  while result.endsWith("/"): result.setLen(result.len - 1)
  if result.endsWith("/rpc"): result.setLen(result.len - 4)
  while result.endsWith("/"): result.setLen(result.len - 1)

proc feedDaemonNever*(): bool

proc loadSettings*(): Settings =
  ## settings.txt next to the exe: `glass=on|off`, `glassAlpha=0.72`, `sort=recency|size`, `view=time|stream`,
  ## `panel=on|off`, `feedDaemon=auto|never|remote`, `daemonUrl`, `daemonToken` (DPAPI, "dpapi:..."),
  ## `daemonInsecure=1`; missing or unreadable -> glass on, timeline, panel on, local daemon when it runs.
  ## Without a feedDaemon key the older `# feedDaemon=never` line in feeds.txt still counts.
  result = Settings(glass: true, glassAlpha: 0.72, panel: true, daemon: if feedDaemonNever(): dsNever else: dsAuto)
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
    of "feeddaemon":
      case pair[1].strip().toLowerAscii
      of "never": result.daemon = dsNever
      of "remote": result.daemon = dsRemote
      of "auto": result.daemon = dsAuto
      else: discard
    of "daemonurl": result.daemonUrl = normalizeDaemonUrl(pair[1])
    of "daemontoken": result.daemonToken = unprotectSecret(pair[1].strip())
    of "daemoninsecure": result.daemonInsecure = pair[1].strip() == "1"
    else: discard

proc saveSettings*(settings: Settings) =
  writeFile(appDir() / "settings.txt", "glass=" & (if settings.glass: "on" else: "off") & "\nglassAlpha=" &
            formatFloat(settings.glassAlpha, ffDecimal, 2) & "\nsort=" &
            (if settings.sortBySize: "size" else: "recency") & "\nview=" & (if settings.streamView: "stream" else: "time") &
            "\npanel=" & (if settings.panel: "on" else: "off") &
            "\nfeedDaemon=" & ["auto", "never", "remote"][ord(settings.daemon)] &   # DaemonSetting order
            "\ndaemonUrl=" & normalizeDaemonUrl(settings.daemonUrl) & "\ndaemonToken=" & protectSecret(settings.daemonToken) &
            "\ndaemonInsecure=" & (if settings.daemonInsecure: "1" else: "0") & "\n")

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

proc articlesText*(arts: seq[Article]): string =
  ## Contents of articles.tsv: the newest MaxStored articles.
  var text = newStringOfCap(arts.len * 200)
  let start = max(0, arts.len - MaxStored)
  for i in start ..< arts.len:
    template article: untyped = arts[i]
    text.addInt article.ts
    text.add '\t'
    text.addInt article.feed
    text.add '\t'
    text.add article.link
    text.add '\t'
    text.add article.title
    text.add '\t'
    text.add article.snippet
    text.add '\n'
  text

proc writeArticlesText*(text: string) =
  ## Replaces articles.tsv in one step (a reader never sees half a file).
  let tmp = appDir() / "articles.tsv.tmp"
  writeFile(tmp, text)
  moveFile(tmp, appDir() / "articles.tsv")

proc saveArticles*(arts: seq[Article]) = writeArticlesText(articlesText(arts))

proc linkSet*(arts: seq[Article]): HashSet[Hash] =
  for article in arts: result.incl hash(article.link)
