import std/[strutils]
import unittest2
import std/[times, algorithm]
from feedcore/parser import parsePublished
import std/tables
import ../src/[types, anim, selection, feeds, config, theme, layout, settings, impressions]

proc parseDate(text: string): int64 = parsePublished(text).toUnix

const Rss = """<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>T</title><link>https://a.example</link>
<item><title>Eilmeldung: Gro&amp;szlig;er Test</title><link>https://a.example/1</link>
<description><![CDATA[<p>Erster Satz hier ist lang genug. Zweiter Satz folgt hier. Dritter Satz.</p>]]></description>
<pubDate>Mon, 05 Oct 2026 10:00:00 +0200</pubDate></item>
<item><title>Bundestag beschliesst neues Gesetz heute</title><link>https://a.example/2</link>
<pubDate>Mon, 05 Oct 2026 09:00:00 GMT</pubDate></item>
</channel></rss>"""

const AtomX = """<feed xmlns="http://www.w3.org/2005/Atom"><title>B</title><id>tag:b.example,2026:f</id><updated>2026-10-05T08:30:00+02:00</updated><entry>
<title>Bundestag beschliesst neues Gesetz</title><link rel="alternate" href="https://b.example/x"/>
<published>2026-10-05T08:30:00+02:00</published><summary>Kurz.</summary></entry></feed>"""

suite "anim":
  test "easing endpoints and monotonic":
    check easeOutCubic(0) == 0
    check easeOutCubic(1) == 1
    check easeOutCubic(0.5) == 0.875'f32
    check easeOutCubic(2) == 1

suite "dates":
  test "rfc822 and iso agree":
    check parseDate("Mon, 05 Oct 2026 10:00:00 +0200") == parseDate("2026-10-05T08:00:00Z")
    check parseDate("Thu, 01 Jan 1970 00:00:00 GMT") == 0
    check parseDate("2026-10-05T10:00:00+02:00") == parseDate("2026-10-05T08:00:00Z")
    check parseDate("garbage") == 0

suite "parsing":
  test "rss":
    var item = parseFeed(Rss, "A", 1_800_000_000'i64 * 10)
    item.sort(proc (left, right: HeadlineItem): int = cmp(left.url, right.url))   # feedcore returns newest first
    check item.len == 2
    check item[0].title == "Eilmeldung: Gro&szlig;er Test".replace("&szlig;", "ß") or item[0].title.startsWith("Eilmeldung")
    check item[0].priority == plBreaking
    check item[0].summary == "Erster Satz hier ist lang genug. Zweiter Satz folgt hier."
    check item[1].priority == plNormal
  test "atom":
    let item = parseFeed(AtomX, "B", 1_800_000_000'i64 * 10)
    check item.len == 1
    check item[0].url == "https://b.example/x"
  test "rejects non-http links":
    check parseFeed("<rss><channel><title>T</title><link>https://a.example</link><item><title>x</title><link>javascript:alert(1)</link></item></channel></rss>", "A", 0).len == 0

suite "clustering and selection":
  test "cluster merges across publishers":
    let now = parseDate("2026-10-05T12:00:00Z")
    let all = parseFeed(Rss, "A", now) & parseFeed(AtomX, "B", now)
    let merged = mergeClusters(all, now)
    check merged.len == 2
    var found = false
    for item in merged:
      if item.publishers.len == 2:
        found = true
        check item.priority == plHigh
    check found
  test "pickNext avoids current and prefers breaking":
    let now = 1_000_000'i64
    var items = @[
      HeadlineItem(id: "a", pubTime: now, priority: plNormal),
      HeadlineItem(id: "b", pubTime: now, priority: plBreaking),
      HeadlineItem(id: "c", pubTime: now, priority: plLow)]
    check pickNext(items, 0, now) == 1
    check pickNext(items, 1, now) == 0
    items[1].impressionCount = 10
    check pickNext(items, 0, now) == 2 or pickNext(items, 0, now) == 1
  test "empty and single":
    var empty: seq[HeadlineItem]
    check pickNext(empty, -1, 0) == -1
    var one = @[HeadlineItem(id: "x")]
    check pickNext(one, 0, 0) == 0

suite "config":
  test "feed lines":
    let feeds = parseFeedLines("# c\nHeise | https://h.de/rss\nhttps://www.example.com/feed\n")
    check feeds.len == 2
    check feeds[0].name == "Heise"
    check feeds[1].name == "example.com"

suite "text":
  test "decodeEntities":
    check decodeEntities("a &amp; b &lt;c&gt; &quot;d&quot; &#65;&#x42;") == "a & b <c> \"d\" AB"
    check decodeEntities("x &unknown; y &") == "x &unknown; y &"
    check decodeEntities("plain") == "plain"
  test "stripTags keeps a lone <":
    check collapseWs(stripTags("<p>one</p><br/>two")) == "one two"
    check stripTags("3 < 4") == "3 < 4"
  test "cleanText unwraps CDATA, tags and entities":
    check cleanText("<![CDATA[<b>Gro&amp;szlig;</b>  Test]]>") == "Gro&szlig; Test"
    check cleanText("  a \n\t b \xA0 c ") == "a b c"
  test "summarize":
    check summarize("") == ""
    check summarize("Erster Satz hier ist lang genug. Zweiter Satz folgt hier. Dritter Satz.") ==
      "Erster Satz hier ist lang genug. Zweiter Satz folgt hier."
    check summarize("Titel: Der Rest des Textes.", "Titel") == "Der Rest des Textes."
    let long = summarize(repeat("wort ", 100))
    check long.len <= 175
    check long.endsWith("…")
  test "priorityFromTitle":
    check priorityFromTitle("EILMELDUNG: x") == plBreaking
    check priorityFromTitle("+++ x +++") == plBreaking
    check priorityFromTitle("Live: Debatte") == plBreaking
    check priorityFromTitle("Ruhiger Tag") == plNormal

suite "scoring":
  let now = 1_000_000'i64
  test "newer scores higher, priority weighs more":
    let fresh = HeadlineItem(pubTime: now, priority: plNormal)
    let old = HeadlineItem(pubTime: now - 24 * 3600, priority: plNormal)
    check scoreOf(fresh, now) > scoreOf(old, now)
    check scoreOf(HeadlineItem(pubTime: now, priority: plBreaking), now) >
          scoreOf(HeadlineItem(pubTime: now, priority: plHigh), now)
    check scoreOf(HeadlineItem(pubTime: now, priority: plLow), now) <
          scoreOf(fresh, now)
  test "more publishers add up to a cap":
    let one = scoreOf(HeadlineItem(pubTime: now, publishers: @["a"]), now)
    let two = scoreOf(HeadlineItem(pubTime: now, publishers: @["a", "b"]), now)
    let ten = scoreOf(HeadlineItem(pubTime: now, publishers: @["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"]), now)
    check two > one
    check ten - one <= 0.9'f32 + 0.001'f32
  test "impressions and cooldown lower the score":
    let base = HeadlineItem(pubTime: now, priority: plNormal)
    var seen = base
    seen.impressionCount = 2
    check scoreOf(seen, now) < scoreOf(base, now)
    var recent = base
    recent.lastShownTimestamp = now - 10
    var earlier = base
    earlier.lastShownTimestamp = now - 3600
    check scoreOf(recent, now) < scoreOf(earlier, now)
  test "a tie goes to the one shown longest ago":
    var items = @[
      HeadlineItem(id: "a", pubTime: now, lastShownTimestamp: now - 3600),
      HeadlineItem(id: "b", pubTime: now, lastShownTimestamp: now - 7200),
      HeadlineItem(id: "c", pubTime: now, lastShownTimestamp: now - 3600)]
    check pickNext(items, 2, now) == 1

suite "clustering edge cases":
  let now = 2_000_000'i64
  proc item(id, title, pub: string, age: int64, prio = plNormal): HeadlineItem =
    HeadlineItem(id: id, title: title, publisher: pub, publishers: @[pub], url: id, pubTime: now - age, priority: prio)
  test "duplicate URLs are dropped":
    let merged = mergeClusters(@[item("u1", "Erste Meldung heute morgen", "A", 100),
                            item("u1", "Erste Meldung heute morgen", "B", 200)], now)
    check merged.len == 1
  test "older than 48 hours is dropped":
    let merged = mergeClusters(@[item("u1", "Alte Meldung ganz alt", "A", 49 * 3600)], now)
    check merged.len == 0
  test "older than 24 hours becomes low priority":
    let merged = mergeClusters(@[item("u1", "Gestrige Meldung von gestern", "A", 25 * 3600)], now)
    check merged.len == 1
    check merged[0].priority == plLow
  test "similar titles of one publisher are merged without listing it twice":
    let merged = mergeClusters(@[item("u1", "Bundestag beschliesst neues Gesetz heute", "A", 100),
                            item("u2", "Bundestag beschliesst neues Gesetz heute morgen", "A", 200)], now)
    check merged.len == 1
    check merged[0].publishers == @["A"]
  test "unrelated titles stay apart, newest first":
    let merged = mergeClusters(@[item("u1", "Wetter morgen sonnig warm", "A", 500),
                            item("u2", "Börse schliesst deutlich höher", "B", 100)], now)
    check merged.len == 2
    check merged[0].id == "u2"
  test "at most 200 items":
    var many: seq[HeadlineItem]
    for i in 0 ..< 300:
      many.add item("u" & $i, "Meldung " & $i & " " & $(i * 7919) & " einzigartig" & repeat("x", i), "A", int64(i))
    check mergeClusters(many, now).len == 200

suite "theme":
  proc lum(c: Color): float = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
  test "palettes follow the flag":
    check paletteFor(true).dark
    check not paletteFor(false).dark
  test "text contrasts with the glass in both palettes":
    for palette in [DarkPalette, LightPalette]:
      for text in [palette.ink, palette.summary, palette.pillText]:
        check abs(lum(text) - lum(palette.tint)) > 0.6
  test "dark is dark, light is light":
    check lum(DarkPalette.tint) < 0.2
    check lum(LightPalette.tint) > 0.8
    check lum(DarkPalette.ink) > lum(DarkPalette.tint)
    check lum(LightPalette.ink) < lum(LightPalette.tint)

suite "layout":
  test "heightAt runs from the collapsed to the expanded height":
    check heightAt(0) == H0.float
    check heightAt(1) == H1.float
    check heightAt(0.5) > H0.float and heightAt(0.5) < H1.float
    check heightAt(0.3) < heightAt(0.6)
  test "flipsUp: only near the bottom, and only with room above":
    # work area 27 .. 1080
    check not flipsUp(100, 158, 66, 27, 1080)            # plenty of room below
    check not flipsUp(922, 158, 66, 27, 1080)            # exactly fits
    check flipsUp(923, 158, 66, 27, 1080)                # one pixel too low
    check flipsUp(1014, 158, 66, 27, 1080)               # collapsed widget at the very bottom
    check not flipsUp(50, 158, 66, 100, 150)             # no room above either: stay put
    check not flipsUp(60, 158, 66, 27, 100)              # small screen: header would leave the top
  test "popover and button move above the header when flipped":
    check popoverOffset(false) == 0
    check popoverOffset(true) == -H0.float
    let down = buttonBox(false)
    let upBox = buttonBox(true)
    check upBox.top == down.top - H0.float
    check upBox.bottom - upBox.top == down.bottom - down.top
    check upBox.bottom <= H1.float - H0.float           # inside the popover area above the header
  test "the header stays at one place in the tall window while the content grows":
    for step in 0 .. 20:
      let h = heightAt(step / 20)
      for flip in [false, true]:
        check abs(contentTop(flip, h) + headerOffset(flip, h) - (H1 - H0).float) < 1e-9
  test "the content fits into the tall window":
    for step in 0 .. 20:
      let h = heightAt(step / 20)
      for flip in [false, true]:
        check contentTop(flip, h) >= 0
        check contentTop(flip, h) + h <= (2 * H1 - H0).float + 1e-9
  test "tall window round trip":
    for scale in 1 .. 3:
      let window = tallWindow(500, scale)
      check window.height == (2 * H1 - H0) * scale
      check baseFromTall(window.y, scale) == 500
  test "windowTop grows upwards when flipped and keeps the bottom edge":
    let bottom = 1000 + 66
    for hpx in [66, 100, 158]:
      check windowTop(1000, hpx, 66, true, 27, 1080) + hpx == bottom
  test "windowTop pushes a window that does not fit up, and not above the work area":
    check windowTop(100, 158, 66, false, 27, 1080) == 100
    check windowTop(990, 158, 66, false, 27, 1080) == 1080 - 158
    check windowTop(10, 158, 66, false, 27, 100) == 27
  test "baseFromWindow undoes windowTop":
    for flip in [false, true]:
      for hpx in [66, 120, 158]:
        let y = windowTop(600, hpx, 66, flip, 27, 1080)
        check baseFromWindow(y, hpx, 66, flip) == 600

suite "settings":
  test "defaults for an empty or unknown file":
    check parseSettings("") == DefaultSettings
    check parseSettings("# nur ein Kommentar\nfoo = bar\n") == DefaultSettings
  test "values, case and spaces":
    let parsed = parseSettings("rotate_seconds=45\n Refresh_Minutes =  20 \nTHEME = Light\n")
    check parsed == Settings(rotateSec: 45, refreshMin: 20, theme: tmLight)
  test "bad values keep the default, out of range values are clamped":
    check parseSettings("rotate_seconds = abc\ntheme = pink").rotateSec == DefaultSettings.rotateSec
    check parseSettings("theme = pink").theme == tmSystem
    check parseSettings("rotate_seconds = 1").rotateSec == MinRotateSec
    check parseSettings("rotate_seconds = 99999").rotateSec == MaxRotateSec
    check parseSettings("refresh_minutes = 0").refreshMin == MinRefreshMin
    check parseSettings("refresh_minutes = 9999").refreshMin == MaxRefreshMin
  test "serialize round trip":
    for theme in ThemeMode:
      let settings = Settings(rotateSec: 12, refreshMin: 3, theme: theme)
      check parseSettings(serialize(settings)) == settings
  test "external feeddaemon":
    let remote = Settings(rotateSec: 30, refreshMin: 10, daemonUrl: "http://192.168.0.26:8766", daemonToken: "AbC-123",
                          daemonInsecure: true)
    check parseSettings(serialize(remote)) == remote               # the token keeps its case
    check parseSettings("daemon_url = 192.168.0.26:8766/rpc/").daemonUrl == "http://192.168.0.26:8766"
    check normalizeDaemonUrl("  ") == ""

suite "impressions":
  const Now = 1_800_000_000'i64
  test "remember and recall":
    var s: SeenStore
    s.remember(HeadlineItem(id: "https://a.example/1", impressionCount: 2, lastShownTimestamp: Now - 60))
    s.remember(HeadlineItem(id: "https://a.example/2"))            # never shown: not stored
    check s.len == 1
    var fresh = HeadlineItem(id: "https://a.example/1")
    s.recall(fresh)
    check fresh.impressionCount == 2
    check fresh.lastShownTimestamp == Now - 60
    var other = HeadlineItem(id: "https://a.example/3")
    s.recall(other)
    check other.impressionCount == 0
  test "round trip drops expired stories":
    var s: SeenStore
    s["https://a.example/new"] = Seen(count: 3, last: Now - 3600)
    s["https://a.example/old"] = Seen(count: 1, last: Now - (KeepDays + 1) * 86_400)
    let back = parseSeen(serializeSeen(s, Now), Now)
    check back.len == 1
    check back["https://a.example/new"] == Seen(count: 3, last: Now - 3600)
  test "garbage lines are skipped":
    let s = parseSeen("x\ty\tz\n\n" & $Now & "\t0\tzero\n" & $Now & "\t2\t\n" & $Now & "\t1\ta b\tc\n", Now)
    check s.len == 1
    check s["a b\tc"] == Seen(count: 1, last: Now)
