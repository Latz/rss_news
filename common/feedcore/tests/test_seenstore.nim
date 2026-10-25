import unittest2
import std/[os, times, tables, sets, strformat, json]
import feedcore/seenstore

var counter = 0
proc tempPath(name: string): string =
  inc counter
  getTempDir() / &"feedcore_seen_{name}_{counter}.json"

template withTempFile(path: untyped, name: string, body: untyped) =
  let path = tempPath(name)
  try:
    body
  finally:
    if fileExists(path): removeFile(path)

suite "seenstore.loadSeen / saveSeen":
  test "missing file and malformed JSON return an empty table":
    check loadSeen(tempPath("noseen")).len == 0
    withTempFile(path, "badseen"):
      writeFile(path, "not json at all")
      check loadSeen(path).len == 0

  test "old plain-array format migrates keys to time 0":
    withTempFile(path, "oldformat"):
      writeFile(path, """["https://a.example/1", "https://a.example/2"]""")
      let items = loadSeen(path)
      check items.len == 2 and items["https://a.example/1"] == 0

  test "object format round-trips key -> unix time":
    withTempFile(path, "currentformat"):
      var items = initOrderedTable[string, int64]()
      items["https://a.example/1"] = 1000
      items["https://a.example/2"] = 2000
      saveSeen(items, path)
      let loaded = loadSeen(path)
      check loaded.len == 2 and loaded["https://a.example/1"] == 1000 and loaded["https://a.example/2"] == 2000

  test "headlines still listed in a feed are never trimmed, however old":
    withTempFile(path, "keepold"):
      var items = initOrderedTable[string, int64]()
      for i in 0 ..< 505: items["key" & $i] = i.int64
      saveSeen(items, path, keysToKeep = toHashSet(["key0", "key1"]))
      let loaded = loadSeen(path)
      check loaded.len == 500 and loaded["key0"] == 0 and loaded["key1"] == 1
      for i in 2 ..< 7: check not loaded.hasKey("key" & $i)
      check loaded.hasKey("key7") and loaded.hasKey("key504")

  test "more listed headlines than the cap are all kept":
    withTempFile(path, "keepall"):
      var items = initOrderedTable[string, int64]()
      var keep = initHashSet[string]()
      for i in 0 ..< 510:
        items["key" & $i] = i.int64
        keep.incl("key" & $i)
      items["unlisted"] = 9999
      saveSeen(items, path, keysToKeep = keep)
      let loaded = loadSeen(path)
      check loaded.len == 510 and not loaded.hasKey("unlisted")

suite "seenstore: unix-seconds API and custom cap":
  test "non-integer values and garbage are ignored":
    check parseSeen("""{"a": 1, "b": "x", "c": 3.5, "d": 4}""").len == 2
    check parseSeen("nonsense").len == 0 and parseSeen("[1, 2]").len == 0
  test "a custom cap is honoured and the newest keys survive":
    withTempFile(path, "cap2000"):
      var seen = initTable[string, int64]()
      for i in 0 ..< 2050: seen["k" & $i] = i.int64
      saveSeen(seen, path, maxKeys = 2000)
      let loaded = loadSeen(path)
      check loaded.len == 2000 and "k2049" in loaded and "k0" notin loaded
  test "trimSeen keeps the newest":
    var seen = initTable[string, int64]()
    for i in 0 ..< 10: seen["k" & $i] = i
    let trimmed = trimSeen(seen, 3)
    check trimmed.len == 3 and "k9" in trimmed and "k0" notin trimmed
