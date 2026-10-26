## Tests for config.nim's load/save round-trip and fallback behavior.
## Uses temp files, never the real ~/.config/desktopticker paths -- see
## config.nim's `path` default-argument overrides.

import std/[os, json, tables, times]
import unittest2
import desktopticker/config

proc tempPath(name: string): string =
  getTempDir() / ("desktopticker_test_" & $getCurrentProcessId() & "_" & name)

suite "config":
  test "defaultConfig has sane values":
    let cfg = defaultConfig()
    check cfg.feeds.len > 0
    check cfg.refreshIntervalMinutes > 0
    check cfg.tickerWidth > 0
    check cfg.screenName == ""

  test "save/load round-trip preserves values":
    let path = tempPath("config.json")
    defer: removeFile(path)
    var cfg = defaultConfig()
    cfg.feeds = @["https://example.com/feed.xml", "https://example.org/feed2.xml"]
    cfg.fontPointSize = 42
    cfg.windowX = 123
    cfg.windowY = -45
    cfg.screenName = "TESTSCREEN-1"
    cfg.removeOldItems = true
    cfg.windowOpacity = 0.42
    cfg.ageBasis = "published"

    saveConfig(cfg, path)
    let loaded = loadConfig(path)

    check loaded == cfg

  test "loadConfig falls back to defaults when the file doesn't exist":
    let cfg = loadConfig(tempPath("does-not-exist.json"))
    check cfg == defaultConfig()

  test "loadConfig falls back to defaults for malformed JSON":
    let path = tempPath("malformed.json")
    defer: removeFile(path)
    writeFile(path, "{ this is not valid json")
    check loadConfig(path) == defaultConfig()

  test "loadConfig keeps defaults for fields missing from an older config":
    let path = tempPath("partial.json")
    defer: removeFile(path)
    writeFile(path, """{"fontPointSize": 99}""")
    let cfg = loadConfig(path)
    check cfg.fontPointSize == 99
    check cfg.tickerWidth == defaultConfig().tickerWidth # untouched field

  test "loadConfig falls back to the default ageBasis for an invalid value":
    let path = tempPath("bad_agebasis.json")
    defer: removeFile(path)
    writeFile(path, """{"ageBasis": "yesterday"}""")
    check loadConfig(path).ageBasis == defaultConfig().ageBasis

  test "loadConfig accepts a valid non-default ageBasis":
    let path = tempPath("published_agebasis.json")
    defer: removeFile(path)
    writeFile(path, """{"ageBasis": "published"}""")
    check loadConfig(path).ageBasis == "published"

  test "seen items save/load round-trip, including first-seen times":
    let path = tempPath("seen.json")
    defer: removeFile(path)
    var items = initOrderedTable[string, Time]()
    items["https://a.example/1"] = fromUnix(1_700_000_000)
    items["https://b.example/2"] = fromUnix(1_700_000_100)
    saveSeenItems(items, path)
    let loaded = loadSeenItems(path)
    check loaded.len == 2
    check loaded["https://a.example/1"] == fromUnix(1_700_000_000)
    check loaded["https://b.example/2"] == fromUnix(1_700_000_100)

  test "seen items cap keeps only the newest (by first-seen time) entries":
    let path = tempPath("seen_capped.json")
    defer: removeFile(path)
    var items = initOrderedTable[string, Time]()
    for i in 0 ..< 600:
      items["key" & $i] = fromUnix(1_700_000_000 + i)
    saveSeenItems(items, path)
    let loaded = loadSeenItems(path)
    check loaded.len == 500
    check not loaded.hasKey("key99") # oldest 100 trimmed off
    check loaded.hasKey("key100")
    check loaded.hasKey("key599")

  test "loadSeenItems returns empty for a missing file":
    check loadSeenItems(tempPath("no-such-seen-file.json")).len == 0

  test "loadSeenItems migrates the old plain-array format to epoch times":
    ## Before "old" was measured from first-seen time, seen.json was just
    ## a flat JSON array of dedup keys with no timestamps. Those keys
    ## should still load, treated as already-seen-at-the-epoch so they
    ## read as old immediately rather than looking brand new after an
    ## upgrade.
    let path = tempPath("seen_legacy.json")
    defer: removeFile(path)
    writeFile(path, $(%*["https://a.example/1", "https://b.example/2"]))
    let loaded = loadSeenItems(path)
    check loaded.len == 2
    check loaded["https://a.example/1"] == fromUnix(0)
    check loaded["https://b.example/2"] == fromUnix(0)

suite "age settings":
  test "configuredMaxAgeSeconds combines days and hours":
    check configuredMaxAgeSeconds(2, 3) == 2 * 86400 + 3 * 3600

  test "configuredMaxAgeSeconds with both zero is zero":
    check configuredMaxAgeSeconds(0, 0) == 0

  test "removeAfterSeconds is the threshold when removeOldItems is on":
    check removeAfterSeconds(true, 3600) == 3600

  test "removeAfterSeconds is 0 when removeOldItems is off":
    check removeAfterSeconds(false, 3600) == 0

  test "dimOldAfterSeconds is the threshold when removeOldItems is off":
    check dimOldAfterSeconds(false, 3600) == 3600

  test "dimOldAfterSeconds is 0 when removeOldItems is on":
    check dimOldAfterSeconds(true, 3600) == 0

  test "removeAfterSeconds and dimOldAfterSeconds are mutually exclusive":
    for removeOldItems in [true, false]:
      check (removeAfterSeconds(removeOldItems, 3600) == 0) !=
            (dimOldAfterSeconds(removeOldItems, 3600) == 0)

  test "ageSettingsChanged is false when nothing differs":
    let before = defaultConfig()
    let after = defaultConfig()
    check not ageSettingsChanged(before, after)

  test "ageSettingsChanged is true when ageBasis differs":
    var before = defaultConfig()
    var after = defaultConfig()
    before.ageBasis = "added"
    after.ageBasis = "published"
    check ageSettingsChanged(before, after)

  test "ageSettingsChanged is true when removeOldItems differs":
    var before = defaultConfig()
    var after = defaultConfig()
    before.removeOldItems = false
    after.removeOldItems = true
    check ageSettingsChanged(before, after)

  test "ageSettingsChanged is true when oldAfterDays differs":
    var before = defaultConfig()
    var after = defaultConfig()
    before.oldAfterDays = 1
    after.oldAfterDays = 2
    check ageSettingsChanged(before, after)

  test "ageSettingsChanged is true when oldAfterHours differs":
    var before = defaultConfig()
    var after = defaultConfig()
    before.oldAfterHours = 1
    after.oldAfterHours = 2
    check ageSettingsChanged(before, after)
