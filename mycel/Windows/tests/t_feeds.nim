import std/unittest
import ../feeds

suite "Feed-Parsing":
  test "RSS 2.0":
    let f = parseFeed(readFile("testdata/sample_rss.xml"))
    check f.title == "Beispiel-Nachrichten"
    check f.items.len == 2  # Item ohne Titel wird verworfen
    check f.items[0].title == "Bundestag beschließt Haushalt"
    check f.items[0].guid == "abc-1"
    check f.items[0].summary == "Der Bundestag hat den Haushalt beschlossen."
    check f.items[0].published == 1136210645  # 2006-01-02T14:04:05Z
    check f.items[1].guid == "https://example.org/a/2"  # Fallback auf Link
    check f.items[1].published == 1136275200

  test "Atom":
    let f = parseFeed(readFile("testdata/sample_atom.xml"))
    check f.title == "Beispiel-Atom"
    check f.items.len == 2
    check f.items[0].link == "https://example.org/atom/1"
    check f.items[0].guid == "tag:example.org,2024:1"
    check f.items[0].summary == "Ein schneller Chip."
    check f.items[0].published == 1714552200  # 2024-05-01T08:30:00Z
    check f.items[1].title == "Update ohne ID"  # CDATA
    check f.items[1].guid == "https://example.org/atom/2"
    check f.items[1].published == 1714641330

  test "Unbekanntes Format und defektes XML":
    expect FeedError:
      discard parseFeed("<html><body>nix</body></html>")
    expect FeedError:
      discard parseFeed("")

  test "Datumsformate":
    check parseRfc822("Mon, 02 Jan 2006 15:04:05 +0100") == 1136210645
    check parseRfc822("02 Jan 06 15:04 GMT") == 1136214240
    check parseRfc822("Quatsch") == 0
    check parseIso8601("2024-05-01") == 1714521600
    check parseIso8601("kaputt") == 0

  test "HTML entfernen":
    check stripHtml("<p>Hallo&nbsp;<b>Welt</b> &amp; Co</p>") == "Hallo Welt & Co"
