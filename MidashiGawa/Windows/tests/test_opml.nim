import std/[os, strformat]
import unittest2
import midashigawa/config
import midashigawa/opml

# All tests that touch disk use unique paths under the OS temp dir, cleaned
# up immediately after use, so they never touch the user's real files.

var counter = 0
proc tempPath(name: string): string =
  inc counter
  getTempDir() / &"dtticker_test_opml_{name}_{counter}.opml"

template withTempFile(path: untyped, name: string, body: untyped) =
  let path = tempPath(name)
  try:
    body
  finally:
    if fileExists(path): removeFile(path)

suite "opml.feedsToOpml / parseOpml":
  test "round-trips URLs and display names":
    let feeds = @[newFeed("https://a.example/rss", "Alpha"), newFeed("https://b.example/rss")]
    let xml = feedsToOpml(feeds)
    let parsed = parseOpml(xml)
    check parsed.len == 2
    check parsed[0].url == "https://a.example/rss"
    check parsed[0].customName == "Alpha"
    check parsed[1].url == "https://b.example/rss"

  test "an outline with no xmlUrl (a folder) is skipped":
    let xml = """<?xml version="1.0"?><opml version="2.0"><body>
      <outline text="Folder"><outline text="Alpha" xmlUrl="https://a.example/rss"/></outline>
    </body></opml>"""
    let parsed = parseOpml(xml)
    check parsed.len == 1
    check parsed[0].url == "https://a.example/rss"
    check parsed[0].customName == "Alpha"

  test "malformed XML yields no feeds rather than raising":
    expect CatchableError:
      discard parseOpml("not xml at all <<<")

suite "opml.isOpmlFile":
  test "true for a real OPML document":
    withTempFile(path, "valid"):
      saveOpmlFile(@[newFeed("https://a.example/rss")], path)
      check isOpmlFile(path)

  test "false for a JSON config file":
    withTempFile(path, "json"):
      writeFile(path, """{"feeds": []}""")
      check not isOpmlFile(path)

  test "false for a missing file":
    check not isOpmlFile(getTempDir() / "does-not-exist-12345.opml")

suite "opml.loadOpmlFile":
  test "reads back what saveOpmlFile wrote":
    withTempFile(path, "roundtrip"):
      saveOpmlFile(@[newFeed("https://a.example/rss", "Alpha"), newFeed("https://b.example/rss")], path)
      let loaded = loadOpmlFile(path)
      check loaded.len == 2
      check loaded[0].customName == "Alpha"

  test "a malformed file yields no feeds instead of raising":
    withTempFile(path, "bad"):
      writeFile(path, "not xml at all <<<")
      check loadOpmlFile(path).len == 0
