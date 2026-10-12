import std/[os, times, tables, sets, strformat]
import unittest2
import midashigawa_common/seenfile
import feedcore/appdata

var counter = 0
proc tempPath(name: string): string =
  inc counter
  getTempDir() / &"mgcommon_seen_{name}_{counter}.json"

template withTempFile(path: untyped, name: string, body: untyped) =
  let path = tempPath(name)
  try:
    body
  finally:
    if fileExists(path): removeFile(path)

suite "appdata":
  test "files live in the config dir under the app's own directory":
    check appDataFile("midashigawa", "seen.json") == getConfigDir() / "midashigawa" / "seen.json"

suite "seenfile.loadSeenItems / saveSeenItems":
  test "missing file returns an empty table":
    check loadSeenItems(tempPath("noseen")).len == 0

  test "malformed JSON returns an empty table":
    withTempFile(path, "badseen"):
      writeFile(path, "not json at all")
      check loadSeenItems(path).len == 0

  test "old plain-array format migrates keys to epoch time":
    withTempFile(path, "oldformat"):
      writeFile(path, """["https://a.example/1", "https://a.example/2"]""")
      let items = loadSeenItems(path)
      check items.len == 2
      check items["https://a.example/1"] == fromUnix(0)

  test "object format round-trips key -> Time":
    withTempFile(path, "currentformat"):
      var items = initOrderedTable[string, Time]()
      items["https://a.example/1"] = fromUnix(1000)
      items["https://a.example/2"] = fromUnix(2000)
      saveSeenItems(items, path)
      let loaded = loadSeenItems(path)
      check loaded.len == 2
      check loaded["https://a.example/1"] == fromUnix(1000)
      check loaded["https://a.example/2"] == fromUnix(2000)

  test "saving caps to the newest 500 entries":
    withTempFile(path, "capped"):
      var items = initOrderedTable[string, Time]()
      for i in 0 ..< 505: items["key" & $i] = fromUnix(i.int64)
      saveSeenItems(items, path)
      let loaded = loadSeenItems(path)
      check loaded.len == MaxSeenKeys
      for i in 0 ..< 5: check not loaded.hasKey("key" & $i)
      check loaded.hasKey("key504") and loaded.hasKey("key5")

  test "headlines still listed in a feed are never trimmed, however old":
    withTempFile(path, "keepold"):
      var items = initOrderedTable[string, Time]()
      for i in 0 ..< 505: items["key" & $i] = fromUnix(i.int64)
      saveSeenItems(items, path, keep = toHashSet(["key0", "key1"]))
      let loaded = loadSeenItems(path)
      check loaded.len == 500
      check loaded["key0"] == fromUnix(0) and loaded["key1"] == fromUnix(1)
      for i in 2 ..< 7: check not loaded.hasKey("key" & $i)
      check loaded.hasKey("key7") and loaded.hasKey("key504")

  test "more listed headlines than the cap are all kept":
    withTempFile(path, "keepall"):
      var items = initOrderedTable[string, Time]()
      var keep = initHashSet[string]()
      for i in 0 ..< 510:
        items["key" & $i] = fromUnix(i.int64)
        keep.incl("key" & $i)
      items["unlisted"] = fromUnix(9999)
      saveSeenItems(items, path, keep = keep)
      let loaded = loadSeenItems(path)
      check loaded.len == 510 and not loaded.hasKey("unlisted")
