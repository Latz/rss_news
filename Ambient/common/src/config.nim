import std/[os, strutils]
import types, appdir
export appdir   ## appDir(): the platform's folder for feeds.txt, the state file and feeds.db

const DefaultFeeds = """# GlanceNews feeds: one per line, "Name | URL". Lines starting with # are ignored.
Heise | https://www.heise.de/rss/heise-atom.xml
Tagesschau | https://www.tagesschau.de/index~rss2.xml
Spiegel | https://www.spiegel.de/schlagzeilen/index.rss
Zeit | https://newsfeed.zeit.de/index
Golem | https://rss.golem.de/rss.php?feed=RSS2.0
"""

proc hostOf(url: string): string =
  var r = url
  let p = r.find("://")
  if p >= 0: r = r[p + 3 .. ^1]
  r = r.split('/')[0]
  if r.startsWith("www."): r = r[4 .. ^1]
  r

proc parseFeedLines*(text: string): seq[FeedSource] =
  for raw in text.splitLines:
    let line = raw.strip
    if line.len == 0 or line[0] == '#': continue
    let bar = line.find('|')
    if bar > 0:
      result.add FeedSource(name: line[0 ..< bar].strip, url: line[bar + 1 .. ^1].strip)
    elif line.startsWith("http"):
      result.add FeedSource(name: hostOf(line), url: line)

proc loadFeeds*(): seq[FeedSource] =
  let path = appDir() / "feeds.txt"
  if not fileExists(path):
    try: writeFile(path, DefaultFeeds)
    except IOError: discard
  try: result = parseFeedLines(readFile(path))
  except IOError: result = parseFeedLines(DefaultFeeds)

proc feedDaemonNever*(): bool =
  ## `feedDaemon=never` anywhere in feeds.txt (e.g. as a comment line) keeps GlanceNews off the feeddaemon.
  try:
    for l in lines(appDir() / "feeds.txt"):
      if l.strip.replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true
  except IOError: discard

proc saveFeeds*(feeds: seq[FeedSource], never: bool) =
  var s = "# GlanceNews feeds: one per line, \"Name | URL\". Lines starting with # are ignored.\n"
  if never: s.add "# feedDaemon=never\n"
  for f in feeds: s.add f.name & " | " & f.url & "\n"
  try: writeFile(appDir() / "feeds.txt", s)
  except IOError: discard

type SavedState* = object
  x*, y*: int
  pinned*: bool
  valid*: bool

proc loadState*(): SavedState =
  try:
    let p = readFile(appDir() / "glancenews.state").splitWhitespace
    if p.len >= 3:
      return SavedState(x: parseInt(p[0]), y: parseInt(p[1]), pinned: p[2] == "1", valid: true)
  except CatchableError: discard
  SavedState(pinned: true)

proc saveState*(s: SavedState) =
  try: writeFile(appDir() / "glancenews.state", $s.x & " " & $s.y & " " & (if s.pinned: "1" else: "0"))
  except IOError: discard
