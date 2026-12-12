import unittest2
import ../feeds

suite "Feed-Parsing (Adapter auf feedcore)":
  # feedcore liefert neueste Eintraege zuerst.
  test "RSS 2.0":
    let feed = parseFeed(readFile("testdata/sample_rss.xml"))
    check feed.title == "Beispiel-Nachrichten"
    check feed.items.len == 3  # Item ohne Titel behaelt feedcore mit Datum/Abrufzeit als Titel
    check feed.items[2].title.len > 0
    check feed.items[1].title == "Bundestag beschließt Haushalt"
    check feed.items[1].guid == "abc-1"
    check feed.items[1].summary == "Der Bundestag hat den Haushalt beschlossen."
    check feed.items[1].published == 1136210645  # 2006-01-02T14:04:05Z
    check feed.items[0].guid == "https://example.org/a/2"  # Fallback auf Link
    check feed.items[0].published == 1136275200

  test "Atom":
    let feed = parseFeed(readFile("testdata/sample_atom.xml"))
    check feed.title == "Beispiel-Atom"
    check feed.items.len == 2
    check feed.items[1].link == "https://example.org/atom/1"
    check feed.items[1].guid == "tag:example.org,2024:1"
    check feed.items[1].summary == "Ein schneller Chip."
    check feed.items[1].published == 1714552200  # 2024-05-01T08:30:00Z
    check feed.items[0].title == "Update ohne ID"  # CDATA
    check feed.items[0].guid == "https://example.org/atom/2"
    check feed.items[0].published == 1714641330

  test "Unbekanntes Format und defektes XML":
    expect FeedError:
      discard parseFeed("<html><body>nix</body></html>")
    expect FeedError:
      discard parseFeed("")
