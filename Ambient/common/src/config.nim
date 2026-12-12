import std/[os, strutils]
from feedcore/feedrules import stripUtmSource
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
  var trimmed = url
  let schemeEnd = trimmed.find("://")
  if schemeEnd >= 0: trimmed = trimmed[schemeEnd + 3 .. ^1]
  trimmed = trimmed.split('/')[0]
  if trimmed.startsWith("www."): trimmed = trimmed[4 .. ^1]
  trimmed

proc parseFeedLines*(text: string): seq[FeedSource] =
  for raw in text.splitLines:
    let line = raw.strip
    if line.len == 0 or line[0] == '#': continue
    let bar = line.find('|')
    if bar > 0:
      result.add FeedSource(name: line[0 ..< bar].strip, url: stripUtmSource(line[bar + 1 .. ^1].strip))
    elif line.startsWith("http"):
      result.add FeedSource(name: hostOf(line), url: stripUtmSource(line))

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
    for line in lines(appDir() / "feeds.txt"):
      if line.strip.replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true
  except IOError: discard

proc saveFeeds*(feeds: seq[FeedSource], never: bool) =
  var text = "# GlanceNews feeds: one per line, \"Name | URL\". Lines starting with # are ignored.\n"
  if never: text.add "# feedDaemon=never\n"
  for feed in feeds: text.add feed.name & " | " & feed.url & "\n"
  try: writeFile(appDir() / "feeds.txt", text)
  except IOError: discard

type SavedState* = object
  x*, y*: int
  pinned*: bool
  valid*: bool

proc loadState*(): SavedState =
  try:
    let parts = readFile(appDir() / "glancenews.state").splitWhitespace
    if parts.len >= 3:
      return SavedState(x: parseInt(parts[0]), y: parseInt(parts[1]), pinned: parts[2] == "1", valid: true)
  except CatchableError: discard
  SavedState(pinned: true)

proc saveState*(state: SavedState) =
  try: writeFile(appDir() / "glancenews.state", $state.x & " " & $state.y & " " & (if state.pinned: "1" else: "0"))
  except IOError: discard
