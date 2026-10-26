import std/[unittest, os, strutils, times]
import infodrift/config

# Disk tests use unique paths under the OS temp dir and clean up after themselves.

var counter = 0
template withTempFile(path: untyped, body: untyped) =
  inc counter
  let path = getTempDir() / ("infodrift_test_readlater_" & $counter & ".json")
  try:
    body
  finally:
    for candidate in [path, path & ".bak", path & ".tmp"]:
      if fileExists(candidate): removeFile(candidate)

suite "readlaterstore":
  test "add, load, dedupe by URL":
    withTempFile(path):
      check addReadLater("A", "https://a.example/1", "Feed A", path)
      check addReadLater("B", "https://b.example/2", "Feed B", path)
      check addReadLater("A again", "https://a.example/1", "Feed A", path)
      let entries = loadReadLater(path)
      check entries.len == 2
      check entries[0].title == "A"
      check entries[0].id == entryId("https://a.example/1")
      check entries[0].savedAt.endsWith("Z")

  test "remove and clear":
    withTempFile(path):
      discard addReadLater("A", "https://a.example/1", "", path)
      discard addReadLater("B", "https://b.example/2", "", path)
      check removeReadLater(entryId("https://a.example/1"), path)
      check loadReadLater(path).len == 1
      check clearReadLater(path)
      check loadReadLater(path).len == 0

  test "a corrupt file reads as empty and is kept as .bak when saving":
    withTempFile(path):
      writeFile(path, "{ not json")
      check loadReadLater(path).len == 0
      check addReadLater("A", "https://a.example/1", "", path)
      check fileExists(path & ".bak")
      check loadReadLater(path).len == 1

  test "missing file and empty URL fail gracefully":
    withTempFile(path):
      check loadReadLater(path).len == 0
      check not addReadLater("A", "", "", path)

  test "markdown export is newest first and escapes brackets":
    let entries = @[
      ReadLaterEntry(id: "1", title: "Old [x]", url: "https://o", source: "S", savedAt: "2026-01-01T00:00:00Z"),
      ReadLaterEntry(id: "2", title: "New", url: "https://n", source: "", savedAt: "2026-02-02T00:00:00Z")]
    let markdown = exportMarkdown(entries)
    check markdown.find("[New](https://n)") < markdown.find("[Old \\[x\\]](https://o)")
    check "— S (2026-01-01)" in markdown

  test "relativeAge":
    let addedTime = parse("2026-10-22T12:00:00Z", "yyyy-MM-dd'T'HH:mm:ss'Z'", utc()).toTime
    check relativeAge("2026-10-22T12:00:00Z", addedTime + 30.seconds) == "just now"
    check relativeAge("2026-10-22T12:00:00Z", addedTime + 5.minutes) == "5m ago"
    check relativeAge("2026-10-22T12:00:00Z", addedTime + 2.hours) == "2h ago"
    check relativeAge("2026-10-22T12:00:00Z", addedTime + 3.days) == "3d ago"
    check relativeAge("garbage", addedTime) == ""
