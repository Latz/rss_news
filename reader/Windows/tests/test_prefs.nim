import std/[os, json, strutils]
import unittest2
import feedbackend
import reader/prefs
import ../../../reader2/Windows/src/reader2/settings

let dir = getTempDir() / ("reader_prefs_" & $getCurrentProcessId())

proc fresh(): string =
  removeDir(dir)
  createDir(dir)
  dir / "settings.json"

suite "settings.json":
  test "written and read back, including the daemon":
    let path = fresh()
    var p = defaultPrefs()
    p.font = "Consolas"; p.fontPt = 17; p.pageText = false; p.wrapHeadlines = true
    p.daemon = DaemonSettings(setting: dsRemote, url: "host:8765/rpc", token: "secret", insecure: true)
    let text = writePrefs(path, p)
    check readFile(path) == text
    let back = parsePrefs(text)
    check back.ok and back.prefs.font == "Consolas" and back.prefs.fontPt == 17 and not back.prefs.pageText and back.prefs.wrapHeadlines
    check back.prefs.daemon.setting == dsRemote and back.prefs.daemon.url == "http://host:8765"
    check back.prefs.daemon.token == "secret" and back.prefs.daemon.insecure
    check "secret" notin text                       # the token is not stored in the clear

  test "pane widths are stored and clamped":
    var p = defaultPrefs()
    check p.navCols == 32 and p.readPct == 55
    p.navCols = 40; p.readPct = 60
    let back = parsePrefs(writePrefs(fresh(), p))
    check back.prefs.navCols == 40 and back.prefs.readPct == 60
    let wild = parsePrefs("""{"navCols": 5, "readPct": 500}""")
    check wild.prefs.navCols == 20 and wild.prefs.readPct == 80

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

  test "the feed bars are off unless switched on":
    var p = defaultPrefs()
    check not p.feedBars
    p.feedBars = true
    check parsePrefs(writePrefs(fresh(), p)).prefs.feedBars

  test "it is plain JSON with natural types":
    let path = fresh()
    discard writePrefs(path, defaultPrefs())
    let root = parseJson(readFile(path))
    check root["fontSize"].kind == JInt and root["pageText"].kind == JBool and root["font"].kind == JString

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
    check parsePrefs("""{"font": 5, "fontSize": "big", "pageText": "yes", "feedDaemon": "weird"}""").prefs == defaultPrefs()
    check parsePrefs("""{"fontSize": 1}""").prefs.fontPt == 8 and parsePrefs("""{"fontSize": 999}""").prefs.fontPt == 40
    check parsePrefs("""{"font": "  "}""").prefs.font == DefaultFont

  test "text that is not a JSON object is not accepted":
    for text in ["", "{", "[]", "42", "null", "\"x\""]: check not parsePrefs(text).ok

  test "a broken file is replaced by a save, a copy stays":
    let path = fresh()
    writeFile(path, "{ this is not json")
    discard writePrefs(path, defaultPrefs())
    check parsePrefs(readFile(path)).ok and readFile(path & ".bad") == "{ this is not json"

  test "no file: settings.txt of earlier versions is taken over and written as settings.json":
    let path = fresh()
    writeFile(dir / "settings.txt", "font=Consolas\nfontSize=15\npageText=0\nfeedDaemon=never\n")
    let (p, text) = readPrefs(path, dir)
    check p.font == "Consolas" and p.fontPt == 15 and not p.pageText and p.daemon.setting == dsNever
    check fileExists(path) and readFile(path) == text and fileExists(dir / "settings.txt")

  test "no file and no settings.txt: defaults, and the file is created":
    let path = fresh()
    let (p, _) = readPrefs(path, dir)
    check p == defaultPrefs() and fileExists(path)

  test "an existing file wins over settings.txt":
    let path = fresh()
    writeFile(dir / "settings.txt", "font=Old\n")
    writeFile(path, """{"font": "New"}""")
    check readPrefs(path, dir).prefs.font == "New"

removeDir(dir)
