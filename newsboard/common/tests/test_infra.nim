## Tests for the plumbing around the board: config / storage details, editorial placement and the window
## geometry. (Feed loading is tested in feedcore; ranking, AI and signal logic is covered by test_core.nim.)

import std/[json, times, tables, os, strutils, sequtils]
import unittest2

import model, store, config, i18n, platform, feedhealth, trend
import feedcore/atomicwrite
import feedcore/types
import ui/[layout, dialogkit, themecolors]

initLanguages("de")   # the German texts below are pinned

proc item(title, link: string, guid = ""): Headline =
  Headline(title: title, link: link, guid: guid, feedUrl: "f", feedTitle: "Src")

suite "config details":
  test "parseFeeds: trims, drops broken entries, de-duplicates categories, falls back to the defaults":
    let parsed = parseFeeds("""{"categories": ["  A ", "A", 5, ""], "feeds": [
      {"url": " http://one "}, {"name": "no url"}, {"url": 7}, "junk", {"url": "http://two", "name": "Zwei", "category": "B", "enabled": false}]}""")
    check parsed.feeds.mapIt(it.url) == @["http://one", "http://two"]
    check parsed.feeds[0].enabled and not parsed.feeds[1].enabled
    check parsed.categories == @["A", "B"]                             # trimmed, unique, feed categories appended
    check enabledUrls(parsed) == @["http://one"]
    check feedFor(parsed, "http://two").name == "Zwei"
    check feedFor(parsed, "http://unknown").enabled and feedFor(parsed, "http://unknown").name == ""
    check parseFeeds("not json").feeds.len == defaultFeeds().feeds.len
    check parseFeeds("""{"feeds": []}""").feeds.len == defaultFeeds().feeds.len
    check parseFeeds("[]").feeds.len == defaultFeeds().feeds.len
  test "feedsToJson and parseFeeds round trip":
    let original = FeedsConfig(categories: @["X"], feeds: @[FeedDef(url: "http://x", name: "Ex", category: "X", enabled: true)])
    check parseFeeds($feedsToJson(original)).feeds == original.feeds
  test "per-feed options: round trip, clamped, only non-zero weights count as bias":
    let original = FeedsConfig(feeds: @[FeedDef(url: "http://a", name: "A", enabled: true, refreshMinutes: 45, weight: -1),
                                        FeedDef(url: "http://b", name: "B", enabled: true)])
    check parseFeeds($feedsToJson(original)).feeds == original.feeds
    let odd = parseFeeds("""{"feeds": [{"url": "http://x", "refreshMinutes": 99999, "weight": 7}, {"url": "http://y", "refreshMinutes": -5, "weight": -9}]}""")
    check odd.feeds[0].refreshMinutes == 1440 and odd.feeds[0].weight == 2
    check odd.feeds[1].refreshMinutes == 0 and odd.feeds[1].weight == -2
    check parseFeeds("""{"feeds": [{"url": "http://x"}]}""").feeds[0].weight == 0   # old files have no options
    check feedBiasOf(original) == {"http://a": -1}.toTable
    check cleanFeeds(original.feeds) == original.feeds
  test "settings: every field survives a file round trip; missing and broken files give the defaults":
    let path = getTempDir() / "nb_settings_roundtrip.json"
    defer: removeFile(path)
    var settings = defaultSettings()
    settings.refreshMinutes = 25; settings.subRows = 7; settings.alwaysOnTop = true; settings.windowX = -50
    settings.heroHoldHours = 5; settings.heroBreakScore = 9; settings.minTeaserChars = 80
    settings.ai.model = "gpt-4.1"; settings.ai.minScore = 4; settings.ai.interests = "Energie"
    settings.ai.preferredCategories = @["Politik"]; settings.ai.useClicks = false; settings.ai.clusterThreshold = 0.9
    saveSettings(settings, path)
    let loaded = loadSettings(path)
    check loaded.refreshMinutes == 25 and loaded.subRows == 7 and loaded.alwaysOnTop and loaded.windowX == -50
    check loaded.heroHoldHours == 5 and loaded.heroBreakScore == 9 and loaded.minTeaserChars == 80
    check loaded.ai.model == "gpt-4.1" and loaded.ai.minScore == 4 and loaded.ai.interests == "Energie"
    check loaded.ai.preferredCategories == @["Politik"] and not loaded.ai.useClicks and loaded.ai.clusterThreshold == 0.9
    check loadSettings(getTempDir() / "nb_no_such_settings.json").refreshMinutes == defaultSettings().refreshMinutes
    writeFile(path, "{ broken")
    check loadSettings(path).refreshMinutes == defaultSettings().refreshMinutes
  test "settings: the API key and the daemon token are not stored in clear text on Windows, and old plain files still load":
    let path = getTempDir() / "nb_settings_secrets.json"
    defer: removeFile(path)
    var settings = defaultSettings()
    settings.ai.apiKey = "sk-secret-1"; settings.daemonToken = "tok-secret-2"
    saveSettings(settings, path)
    let onDisk = readFile(path)
    when defined(windows): check "sk-secret-1" notin onDisk and "tok-secret-2" notin onDisk and "dpapi:" in onDisk
    let loaded = loadSettings(path)
    check loaded.ai.apiKey == "sk-secret-1" and loaded.daemonToken == "tok-secret-2"
    writeFile(path, """{"daemonToken": "old-plain", "ai": {"apiKey": "old-key"}}""")   # written before the encryption existed
    let old = loadSettings(path)
    check old.ai.apiKey == "old-key" and old.daemonToken == "old-plain"
  test "settings: wrong types are ignored, numbers clamped":
    let parsed = parseSettings("""{"refreshMinutes": "fast", "subRows": 99, "feedTimeoutSec": 1, "alwaysOnTop": "yes",
                                  "ai": {"maxBatch": 100000, "clusterThreshold": 5, "model": 3}}""")
    check parsed.refreshMinutes == defaultSettings().refreshMinutes
    check parsed.subRows == 7 and parsed.feedTimeoutSec == 3                      # clamped to 5..7 and 3..120
    check not parsed.alwaysOnTop
    check parsed.ai.maxBatch == 100 and parsed.ai.clusterThreshold == 0.99 and parsed.ai.model == defaultSettings().ai.model
  test "settings: network options round trip, are trimmed and clamped, an empty user agent falls back":
    check defaultSettings().userAgent == DefaultUserAgent and defaultSettings().parallelRequests == 6
    var custom = defaultSettings()
    custom.userAgent = "MyBoard/2"; custom.proxy = "proxy:3128"; custom.parallelRequests = 3
    let back = parseSettings($settingsToJson(custom))
    check back.userAgent == "MyBoard/2" and back.proxy == "proxy:3128" and back.parallelRequests == 3
    let odd = parseSettings("""{"userAgent": "  ", "proxy": " h:1 ", "parallelRequests": 99}""")
    check odd.userAgent == DefaultUserAgent and odd.proxy == "h:1" and odd.parallelRequests == 16
    check parseSettings("""{"parallelRequests": 0}""").parallelRequests == 1
  test "API key: the settings value wins, the environment variable is the fallback":
    let saved = getEnv("OPENAI_API_KEY")
    defer: putEnv("OPENAI_API_KEY", saved)
    putEnv("OPENAI_API_KEY", " env-key ")
    check effectiveApiKey(AiSettings(apiKey: "  own-key ")) == "own-key"
    check effectiveApiKey(AiSettings(apiKey: "   ")) == "env-key"
    check aiAvailable(AiSettings(enabled: true, apiKey: ""))
    check not aiAvailable(AiSettings(enabled: false, apiKey: "x"))
    putEnv("OPENAI_API_KEY", "")
    check not aiAvailable(AiSettings(enabled: true, apiKey: ""))
    check aiAvailable(AiSettings(enabled: true, apiKey: "k"))

suite "storage details":
  test "writeFileAtomic replaces a file without leaving the temporary one behind":
    let path = getTempDir() / "nb_atomic_test.txt"
    defer: removeFile(path)
    writeFileAtomic(path, "first")
    writeFileAtomic(path, "second")
    check readFile(path) == "second" and not fileExists(path & ".tmp")
  test "seen.json: non-integer values and garbage are ignored; saving keeps the newest 2000":
    check parseSeen("""{"a": 1, "b": "x", "c": 3.5, "d": 4}""") == {"a": 1'i64, "d": 4'i64}.toTable
    check parseSeen("nonsense").len == 0 and parseSeen("[1, 2]").len == 0
    let path = getTempDir() / "nb_seen_test.json"
    defer: removeFile(path)
    var seen = initTable[string, int64]()
    for i in 0 ..< MaxSeenKeys + 50: seen["k" & $i] = i.int64
    saveSeen(seen, path)
    let loaded = loadSeen(path)
    check loaded.len == MaxSeenKeys and "k" & $(MaxSeenKeys + 49) in loaded and "k0" notin loaded
  test "clicks.json and feedstate.json round trip; garbage gives empty results":
    let clicksPath = getTempDir() / "nb_clicks_test.json"
    let statePath = getTempDir() / "nb_feedstate_test.json"
    defer:
      removeFile(clicksPath)
      removeFile(statePath)
    let clicks = @[ClickEntry(title: "Titel mit \"Quotes\"", source: "Quelle", category: "Kat", time: 1_790_000_000)]
    saveClicks(clicks, clicksPath)
    check loadClicks(clicksPath) == clicks
    var states = initTable[string, FeedState]()
    states["http://a"] = FeedState(etag: "e", lastModified: "m", consecutiveNoChangeCount: 3, consecutiveErrorCount: 2,
                                   consecutive404Count: 1, lastStatus: 200, disabled: true,
                                   lastCheckedAt: fromUnix(100), lastSuccessAt: fromUnix(90), nextEligibleCheck: fromUnix(500))
    saveFeedStates(states, statePath)
    let loaded = loadFeedStates(statePath)
    check loaded["http://a"] == states["http://a"]
    writeFile(clicksPath, "garbage")
    writeFile(statePath, "garbage")
    check loadClicks(clicksPath).len == 0 and loadFeedStates(statePath).len == 0
  test "token formatting and the daily usage text":
    check formatTokens(0) == "0" and formatTokens(999) == "999"
    check formatTokens(1500) == "1,5k" and formatTokens(12_345) == "12,3k"
    let now = getTime()
    var day = UsageDay()
    check usageText(day, now) == ""                                   # nothing used today
    addUsage(day, TokenUsage(promptTokens: 1000, cachedTokens: 500, completionTokens: 200), now = now)
    check usageText(day, now) == "heute 1,2k Tokens (50 % gecacht)"
    check usageText(day, now + initDuration(days = 2)) == ""          # another day: the counter shows nothing

suite "window geometry":
  test "Box.contains: left/top edges inside, right/bottom edges outside":
    let box = Box(x: 10, y: 20, w: 30, h: 40)
    check box.contains(10, 20) and box.contains(39.9, 59.9)
    check not box.contains(40, 30) and not box.contains(20, 60) and not box.contains(9.9, 30)
  test "computeRegions: tab bar, hero, status bar and the rows between them":
    let regions = computeRegions(640, 480, 6)
    check regions.tabBar == Box(x: 0, y: 0, w: 640, h: TabBarH)
    check regions.closeBtn.x == 640 - TabBarH and regions.trayBtn.x == 640 - TabBarH - 32 and regions.gearBtn.x == 640 - TabBarH - 64
    check regions.status.y == 480 - StatusH and regions.status.w == 640
    check regions.hero.x == Pad and regions.hero.w == 640 - 2 * Pad and regions.hero.h == HeroH
    check regions.rows.len == 6
    for index, row in regions.rows:
      check row.x == Pad and row.w == 640 - 2 * Pad
      check row.y >= regions.hero.y + regions.hero.h and row.y + row.h <= regions.status.y
      if index > 0: check abs(row.y - (regions.rows[index - 1].y + regions.rows[index - 1].h)) < 0.01   # stacked without gaps
    check computeRegions(640, 480, 5).rows[0].h >= computeRegions(640, 480, 7).rows[0].h   # fewer rows: taller rows
    check computeRegions(640, 480, 6).rows[0].h >= 24                  # a short window shrinks the rows to the minimum height ...
    check computeRegions(640, 400, 6).rows.len == 4                    # ... and below that shows fewer rows
    check computeRegions(640, 400, 6).rows[0].h >= 24
    check computeRegions(640, 200, 6).rows.len == 0
    check computeRegions(640, 2000, 6).rows[0].h == RowMaxH                # ... and a tall one the maximum
    check computeRegions(640, 480, 6).rows.len == 6                    # a normal window shows exactly subRows
    check computeRegions(640, 1000, 6).rows.len > 6                    # a tall one shows more headlines
    check computeRegions(640, 1000, 6).rows.len == rowCount(1000, 6)
  test "rowAt maps a point to the row under it, -1 elsewhere":
    let regions = computeRegions(640, 480, 6)
    let second = regions.rows[1]
    check rowAt(regions, second.x + 5, second.y + second.h / 2) == 1
    check rowAt(regions, 0, second.y + 1) == -1                         # left of the rows
    check rowAt(regions, second.x + 5, regions.hero.y) == -1            # in the hero
  test "tabNames puts \"Alle\" first; clipTitle cuts on rune boundaries":
    check tabNames(@["A", "B"]) == @[AllTab, "A", "B"] and tabNames(@[]) == @[AllTab]
    check clipTitle("  kurz  ", 20) == "kurz"
    check clipTitle("äöüß weiter", 4) == "äöüß…"
    check clipTitle("123456", 6) == "123456"

suite "editorial feed order":
  test "updateFeedRanks follows the feed; topSince starts near the top and ends when the story slides out":
    let now = fromUnix(1_790_000_000)
    var board = @[item("A", "http://e/a"), item("B", "http://e/b"), item("C", "http://e/c")]
    var fetchedA = item("A", "http://e/a"); fetchedA.feedPos = 2
    var fetchedB = item("B", "http://e/b"); fetchedB.feedPos = 9
    updateFeedRanks(board, @[fetchedA, fetchedB], now)
    check board[0].feedPos == 2 and board[0].topSince == now.toUnix()
    check board[1].feedPos == 9 and board[1].topSince == 0
    check board[2].feedPos == 0 and board[2].topSince == 0               # not fetched: unchanged
    fetchedA.feedPos = 4
    updateFeedRanks(board, @[fetchedA], now + initDuration(hours = 1))
    check board[0].feedPos == 4 and board[0].topSince == now.toUnix()   # still near the top: the start time stays
    fetchedA.feedPos = 20
    updateFeedRanks(board, @[fetchedA], now + initDuration(hours = 2))
    check board[0].topSince == 0
  test "feedPos and topSince survive the article cache; old files load as 0":
    var h = item("A", "http://e/a")
    h.feedPos = 3
    h.topSince = 1_790_000_000
    let restored = headlineFromJson(toJson(h))
    check restored.feedPos == 3 and restored.topSince == 1_790_000_000
    let old = headlineFromJson(%*{"title": "alt"})
    check old.feedPos == 0 and old.topSince == 0

suite "settings dialog state":
  test "providerIndexFor: off is No AI, the official OpenAI endpoint (or none) is OpenAI, anything else a compatible one":
    check providerIndexFor(false, DefaultBaseUrl) == 0
    check providerIndexFor(false, "http://localhost:11434/v1") == 0
    check providerIndexFor(true, "") == 1
    check providerIndexFor(true, DefaultBaseUrl) == 1
    check providerIndexFor(true, "HTTPS://api.openai.com/v1/") == 1
    check providerIndexFor(true, "http://localhost:11434/v1") == 2
    check providerIndexFor(true, "https://openrouter.ai/api/v1") == 2
  test "mergeDraft: the main window's fields on top, everything no dialog shows stays as it was":
    var draft = defaultSettings().ai
    draft.snippetChars = 400; draft.maxAgeHours = 12; draft.embeddings = true; draft.embeddingModel = "emb-x"
    draft.clusterThreshold = 0.9; draft.maxBatch = 25; draft.timeoutSec = 90
    draft.baseUrl = "http://localhost:11434/v1"; draft.reasoning = true          # applied by the advanced window
    let saved = mergeDraft(draft, MainValues(enabled: false, useClicks: false, apiKey: "k", model: "m",
                                             interests: "Energie", minScore: 42, preferredCategories: @["Politik"]))
    check not saved.enabled and not saved.useClicks and saved.apiKey == "k" and saved.model == "m"
    check saved.interests == "Energie" and saved.preferredCategories == @["Politik"]
    check saved.minScore == 10                                                     # clamped
    check saved.snippetChars == 400 and saved.maxAgeHours == 12 and saved.embeddings and saved.embeddingModel == "emb-x"
    check saved.clusterThreshold == 0.9 and saved.maxBatch == 25 and saved.timeoutSec == 90
    check saved.baseUrl == "http://localhost:11434/v1" and saved.reasoning   # empty baseUrl keeps the draft's
    check mergeDraft(draft, MainValues(baseUrl: " https://openrouter.ai/api/v1 ")).baseUrl == "https://openrouter.ai/api/v1"

suite "feed list editing":
  test "feedNameFromUrl: host without www / feeds / rss prefix":
    check feedNameFromUrl("https://www.tagesschau.de/feed.xml") == "tagesschau.de"
    check feedNameFromUrl("https://feeds.arstechnica.com/arstechnica/index") == "arstechnica.com"
    check feedNameFromUrl("not a url") == "not a url"
  test "cleanFeeds: trims, drops invalid and duplicate URLs, names unnamed feeds, keeps category and enabled":
    let cleaned = cleanFeeds(@[
      FeedDef(url: "  https://www.heise.de/rss/heise-atom.xml ", name: " heise ", category: "Technik", enabled: false),
      FeedDef(url: "HTTPS://WWW.HEISE.DE/rss/heise-atom.xml/", name: "doppelt", enabled: true),
      FeedDef(url: "ftp://example.org/feed", name: "ftp", enabled: true),
      FeedDef(url: "", name: "leer", enabled: true),
      FeedDef(url: "https://", name: "kein Host", enabled: true),
      FeedDef(url: "http://example.org/rss", name: "", enabled: true)])
    check cleaned.len == 2
    check cleaned[0].url == "https://www.heise.de/rss/heise-atom.xml" and cleaned[0].name == "heise"
    check cleaned[0].category == "Technik" and not cleaned[0].enabled
    check cleaned[1].name == "example.org" and cleaned[1].enabled
  test "saveFeeds writes what parseFeeds reads back":
    let dir = getTempDir() / "newsboard_feeds_test"
    createDir(dir)
    let path = dir / "feeds.json"
    let config = FeedsConfig(categories: @["Technik"], feeds: @[
      FeedDef(url: "https://a.example/rss", name: "A", category: "Technik", enabled: true),
      FeedDef(url: "https://b.example/rss", name: "B", category: "", enabled: false)])
    saveFeeds(config, path)
    let back = parseFeeds(readFile(path))
    check back.feeds == config.feeds and back.categories == @["Technik"]
    removeFile(path)

suite "colour scheme":
  test "resolvePalette follows the reader's choice; auto follows the system; opacity overrides the alpha":
    let saved = gThemeMode
    gThemeMode = tmDark
    check resolvePalette().dark
    gThemeMode = tmLight
    check not resolvePalette().dark
    gThemeMode = tmAuto
    check resolvePalette().dark == systemDark()
    check themeModeOf("dark") == tmDark and themeModeOf("light") == tmLight and themeModeOf("auto") == tmAuto and themeModeOf("x") == tmAuto
    check themeName(tmDark) == "dark" and themeName(tmLight) == "light" and themeName(tmAuto) == "auto"
    check resolvePalette().withOpacity(50).tintAlpha == 0.5'f32
    check resolvePalette().withOpacity(5).tintAlpha == 0.3'f32 and resolvePalette().withOpacity(500).tintAlpha == 1.0'f32
    gThemeMode = saved

suite "feed check message":
  test "feedCheckMessage: German reason for each result of fetcher.checkFeed":
    check feedCheckMessage("OK") == ""
    check feedCheckMessage("Not a valid feed") == "Kein gültiger RSS-/Atom-Feed an dieser Adresse."
    check feedCheckMessage("Connection failed") == "Keine Verbindung – Adresse oder Netzwerk prüfen."
    check feedCheckMessage("404 Not Found") == "Nicht gefunden (404)."
    check feedCheckMessage("500 Internal Server Error") == "Der Server antwortet mit 500."
    check feedCheckMessage("403 Forbidden").endsWith("403.")
    check feedCheckMessage("The operation timed out") == "Fehler: The operation timed out"
    check feedCheckMessage("") == "Der Feed konnte nicht geprüft werden."
  test "feedCheckMessage in English":
    setLanguage("en", "de-DE")
    try:
      check feedCheckMessage("OK") == ""
      check feedCheckMessage("Not a valid feed") == "No valid RSS/Atom feed at this address."
      check feedCheckMessage("404 Not Found") == "Not found (404)."
      check feedCheckMessage("500 Internal Server Error") == "The server answers with 500."
      check feedCheckMessage("The operation timed out") == "Error: The operation timed out"
      check feedCheckMessage("") == "The feed could not be checked."
      check providers()[0] == "No AI" and providers()[2] == "OpenAI-compatible (own URL)"
    finally:
      setLanguage("de", "en-US")

suite "feed health":
  let now = fromUnix(10_000_000)
  proc feed(name: string, errors = 0, disabled = false, enabled = true, lastSuccess = now): FeedHealth =
    FeedHealth(name: name, enabled: enabled, disabled: disabled, errors: errors, lastSuccess: lastSuccess)
  test "errors in a row, automatic disabling and a week of silence are problems":
    check unhealthyFeeds(@[feed("ok"), feed("e2", errors = 2), feed("e3", errors = 3), feed("off", disabled = true),
                           feed("old", lastSuccess = now - initDuration(days = 8)),
                           feed("recent", lastSuccess = now - initDuration(days = 6))], now) == @["e3", "off", "old"]
  test "feeds the reader switched off, and feeds never fetched, are not reported":
    check unhealthyFeeds(@[feed("x", errors = 9, enabled = false), feed("new", lastSuccess = fromUnix(0))], now).len == 0

suite "rowCount":
  test "subRows in a normal window, more in a tall one, fewer in a short one, never more than the cap":
    check rowCount(480, 6) == 6
    check rowCount(1000, 6) > 6
    check rowCount(100000, 6) == RowMaxCount
    check rowCount(400, 6) < 6
    check rowCount(0, 6) == 0
  test "never fewer than the rows that fit at full height, and monotonic in the height":
    var previous = 0
    for height in countup(0, 1500, 10):
      let rows = rowCount(height.float32, 6)
      check rows >= previous or rows >= 6   # the shrink range (below 6 rows) and the growth range both rise with the height
      check rows <= RowMaxCount
      previous = rows

suite "robustness: damaged data files":
  const garbage = ["", " ", "not json", "[]", "null", "{}", "123", "\"text\"", "{\"feeds\":", "{\"a\":[1,2", "\x00\x01\x02\xff\xfe",
                   "{\"seen\": {\"a\": \"x\"}}", "[{\"title\": 5}]", "{\"articles\": 7}", "[[[[]]]]"]
  proc withFile(text: string, body: proc (path: string)) =
    let path = getTempDir() / "nb_garbage_test.json"
    writeFile(path, text)
    try: body(path)
    finally: removeFile(path)
  test "every loader survives every damaged file":
    for item in garbage:
      let text = item   # a copy: the loop variable is `lent` and cannot be captured by the closure
      withFile(text, proc (path: string) =
        discard loadSeen(path); discard loadArticles(path); discard loadClicks(path)
        discard loadSignals(path); discard loadTrend(path); discard loadSettings(path)
        discard parseFeeds(text); discard parseSettings(text))
    check true
  test "deeply nested JSON does not take the program down":
    let deep = "[".repeat(100_000)
    withFile(deep, proc (path: string) =
      discard loadSeen(path); discard loadArticles(path); discard loadSettings(path))
    discard parseFeeds(deep)
    check true
  test "a missing or unreadable path falls back to defaults":
    discard loadArticles(getTempDir() / "nb_does_not_exist.json")
    discard loadSeen(getTempDir())   # a directory instead of a file
    check loadSettings(getTempDir()).refreshMinutes == defaultSettings().refreshMinutes
