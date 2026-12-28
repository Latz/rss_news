## settings.json read and written, and the colour themes. Also run on Linux (../../Wayland/tests/test_prefs.nim).
##
## Input:  settings.json files in a throw-away folder: missing, complete, damaged, with unknown keys.
## Output: the test results.
import std/[os, json, strutils, math]
import unittest2
import feedbackend
import ../../common/src/feedmatrix/[prefs/prefs, prefs/theme]
import ../../../reader2/Windows/src/reader2/settings

let dir = getTempDir() / ("feedmatrix_prefs_" & $getCurrentProcessId())

proc fresh(): string =
  ## Empties the test folder.
  ## Input:  none (dir)
  ## Output: the path of a settings.json that does not exist yet
  removeDir(dir)
  createDir(dir)
  dir / "settings.json"

suite "settings.json":
  test "written and read back, including the daemon":
    let path = fresh()
    var p = defaultPrefs()
    p.font = "Consolas"; p.fontPt = 17; p.readView = "text"; p.wrapHeadlines = true
    p.daemon = DaemonSettings(setting: dsRemote, url: "host:8765/rpc", token: "secret", insecure: true)
    let text = writePrefs(path, p)
    check readFile(path) == text
    let back = parsePrefs(text)
    check back.ok and back.prefs.font == "Consolas" and back.prefs.fontPt == 17 and back.prefs.readView == "text" and back.prefs.wrapHeadlines
    check back.prefs.daemon.setting == dsRemote and back.prefs.daemon.url == "http://host:8765"
    check back.prefs.daemon.token == "secret" and back.prefs.daemon.insecure
    when defined(windows): check "secret" notin text   # the token is not stored in the clear (DPAPI; Linux keeps it as typed)

  test "pane widths are stored and clamped":
    var p = defaultPrefs()
    check p.navCols == 32 and p.readPct == 55
    p.navCols = 40; p.readPct = 60
    let back = parsePrefs(writePrefs(fresh(), p))
    check back.prefs.navCols == 40 and back.prefs.readPct == 60
    let wild = parsePrefs("""{"navCols": 5, "readPct": 500}""")
    check wild.prefs.navCols == 20 and wild.prefs.readPct == 80

  test "theme is stored, an unknown name gives the default":
    var p = defaultPrefs()
    check p.theme == DefaultTheme   # Windows: blue-dark, Linux: auto
    p.theme = "amber-light"
    check parsePrefs(writePrefs(fresh(), p)).prefs.theme == "amber-light"
    check parsePrefs("""{"theme": "pink"}""").prefs.theme == DefaultTheme

  test "language is stored, missing or empty means the one of the system":
    var p = defaultPrefs()
    check p.language == "auto"
    p.language = "de"
    check parsePrefs(writePrefs(fresh(), p)).prefs.language == "de"
    check parsePrefs("""{"language": ""}""").prefs.language == "auto"

  test "every theme keeps its text readable (WCAG contrast)":
    proc lum(c: uint32): float =
      ## The relative luminance of a colour (WCAG).
      ## Input:  c: 0xRRGGBB
      ## Output: 0 = black to 1 = white
      for (shift, w) in [(16, 0.2126), (8, 0.7152), (0, 0.0722)]:
        let v = float(c shr shift and 0xff) / 255
        result += w * (if v <= 0.03928: v / 12.92 else: pow((v + 0.055) / 1.055, 2.4))
    proc contrast(a, b: uint32): float =
      ## The contrast of two colours (WCAG).
      ## Input:  a, b: 0xRRGGBB
      ## Output: 1 to 21
      (max(lum(a), lum(b)) + 0.05) / (min(lum(a), lum(b)) + 0.05)
    for (name, t) in Palettes:
      checkpoint name
      check contrast(t.text, t.bg) >= 7 and contrast(t.dim, t.bg) >= 4.5 and contrast(t.accent, t.bg) >= 4.5
      check (lum(t.bg) < 0.2) == t.dark

  test "dense display is stored, missing means normal":
    var p = defaultPrefs()
    check p.density == 1
    p.density = 3
    check parsePrefs(writePrefs(fresh(), p)).prefs.density == 3
    check parsePrefs("""{"layout": "light"}""").prefs.density == 0
    check parsePrefs("""{"layout": "bogus"}""").prefs.density == 1
    check parsePrefs("""{}""").prefs.density == 1

  test "markAboveRead is stored, missing means off":
    var p = defaultPrefs()
    check not p.markAboveRead
    p.markAboveRead = true
    check parsePrefs(writePrefs(fresh(), p)).prefs.markAboveRead
    p.featuredCount = 7
    check parsePrefs(writePrefs(fresh(), p)).prefs.featuredCount == 7
    check parsePrefs("""{"featuredCount": 999}""").prefs.featuredCount == 50
    check parsePrefs("""{"featuredCount": 0}""").prefs.featuredCount == 0
    check parsePrefs("""{"featuredCount": -4}""").prefs.featuredCount == 0
    check parsePrefs("""{}""").prefs.featuredCount == 10
    p.showErrors = false
    check not parsePrefs(writePrefs(fresh(), p)).prefs.showErrors
    check parsePrefs("""{}""").prefs.showErrors
    check not parsePrefs("""{}""").prefs.markAboveRead

  test "fetch threads are stored and clamped":
    var p = defaultPrefs()
    check p.fetchWorkers == 16
    p.fetchWorkers = 8
    check parsePrefs(writePrefs(fresh(), p)).prefs.fetchWorkers == 8
    check parsePrefs("""{"fetchWorkers": 99}""").prefs.fetchWorkers == 16
    check parsePrefs("""{"fetchWorkers": 0}""").prefs.fetchWorkers == 1
    check p.blindSearch == "standard"
    p.blindSearch = "full"
    check parsePrefs(writePrefs(fresh(), p)).prefs.blindSearch == "full"
    check parsePrefs("""{"blindSearch": "deep"}""").prefs.blindSearch == "standard"

  test "the last source is stored":
    var p = defaultPrefs()
    check p.lastSource == "all"
    p.lastSource = "feed:12"
    check parsePrefs(writePrefs(fresh(), p)).prefs.lastSource == "feed:12"

  test "saved searches: broken ones are dropped, missing or double ids replaced":
    let searches = parsePrefs("""{"searches": [{"id": 4, "name": "A", "words": "a"}, {"name": "B", "words": "b"}, {"id": 4, "name": "C", "words": "c"},
                                               {"id": 9, "name": "", "words": "x"}, {"id": 9, "name": "y"}, 7]}""").prefs.searches
    var p = defaultPrefs()
    p.searches = searches
    check searches.len == 3 and searches[0].id == 4 and searches[1].id == 5 and searches[2].id == 6 and searches[2].name == "C"
    check parsePrefs(writePrefs(fresh(), p)).prefs.searches == searches

  test "feeds with an alert are stored, entries of the wrong type dropped":
    var p = defaultPrefs()
    p.alerts = @["https://a.example/rss"]
    check parsePrefs(writePrefs(fresh(), p)).prefs.alerts == p.alerts
    check parsePrefs("""{"alerts": [5, "https://a.example/rss"]}""").prefs.alerts == p.alerts

  test "the feed bars are off unless switched on":
    var p = defaultPrefs()
    check not p.feedBars
    p.feedBars = true
    check parsePrefs(writePrefs(fresh(), p)).prefs.feedBars

  test "feed ranking is off unless switched on":
    var p = defaultPrefs()
    check not p.rankFeeds
    p.rankFeeds = true
    check parsePrefs(writePrefs(fresh(), p)).prefs.rankFeeds

  test "mouse mode is off unless switched on":
    var p = defaultPrefs()
    check not p.mouseMode
    p.mouseMode = true
    check parsePrefs(writePrefs(fresh(), p)).prefs.mouseMode

  test "pictures for all feeds are off unless switched on":
    var p = defaultPrefs()
    check not p.imagesAll
    p.imagesAll = true
    check parsePrefs(writePrefs(fresh(), p)).prefs.imagesAll

  test "mouse mode and pictures for all feeds of the wrong type give the default":
    let parsed = parsePrefs("""{"mouseMode": "yes", "imagesAll": 1}""")
    check parsed.ok and not parsed.prefs.mouseMode and not parsed.prefs.imagesAll

  test "it is plain JSON with natural types":
    let path = fresh()
    discard writePrefs(path, defaultPrefs())
    let root = parseJson(readFile(path))
    check root["fontSize"].kind == JInt and root["readView"].kind == JString and root["font"].kind == JString

  test "the read view: auto by default, an unknown name gives auto":
    check defaultPrefs().readView == "auto"
    check parsePrefs("""{"readView": "nope"}""").prefs.readView == "auto"

  test "unknown keys survive a save; unchanged settings do not touch the file":
    let path = fresh()
    writeFile(path, """{"future": {"a": [1, 2]}, "fontSize": 20}""")
    var p = defaultPrefs()
    p.fontPt = 20
    discard writePrefs(path, p)
    check parseJson(readFile(path))["future"]["a"].len == 2
    let stamp = getLastModificationTime(path)
    sleep(30)
    discard writePrefs(path, p)
    check getLastModificationTime(path) == stamp

  test "missing, wrongly typed and out-of-range values give defaults or are clamped":
    check parsePrefs("{}").prefs == defaultPrefs()
    check parsePrefs("""{"font": 5, "fontSize": "big", "feedDaemon": "weird"}""").prefs == defaultPrefs()
    check parsePrefs("""{"fontSize": 1}""").prefs.fontPt == 8 and parsePrefs("""{"fontSize": 999}""").prefs.fontPt == 40
    check parsePrefs("""{"font": "  "}""").prefs.font == DefaultFont

  test "text that is not a JSON object is not accepted":
    for text in ["", "{", "[]", "42", "null", "\"x\""]: check not parsePrefs(text).ok

  test "a broken file is replaced by a save, a copy stays":
    let path = fresh()
    writeFile(path, "{ this is not json")
    discard writePrefs(path, defaultPrefs())
    check parsePrefs(readFile(path)).ok and readFile(path & ".bad") == "{ this is not json"

  test "no file: defaults, and the file is created":
    let path = fresh()
    let (p, text) = readPrefs(path)
    check p == defaultPrefs() and readFile(path) == text

  test "an existing file is read":
    let path = fresh()
    writeFile(path, """{"font": "New"}""")
    check readPrefs(path).prefs.font == "New"

removeDir(dir)
