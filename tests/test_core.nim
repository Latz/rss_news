import std/[unittest, json, times, tables, os, strutils, sequtils]
import newsboard/[model, dedup, store, config]
import newsboard/ai/aiservice
import newsboard/ui/layout

proc hl(title, link: string, score = 0, ageH = 1, cat = "Energie"): Headline =
  Headline(title: title, link: link, feedTitle: "Src", category: cat, score: score,
           publishedTime: getTime() - initDuration(hours = ageH), feedUrl: "f")

suite "dedup":
  test "guid beats link, links normalised":
    check headlineKey(Headline(guid: "g1", feedUrl: "f", link: "http://x/")) == "f#g1"
    check headlineKey(Headline(link: "HTTP://Example.com/a/#top")) == headlineKey(Headline(link: "http://example.com/a"))

suite "store":
  test "mergeNew adds only unseen articles":
    var board: seq[Headline]
    var seen = initTable[string, int64]()
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "f", name: "Name", category: "Umwelt", enabled: true)])
    let a = hl("A", "http://a")
    check mergeNew(board, @[a, hl("B", "http://b")], seen, feeds).len == 2
    check board[0].feedTitle == "Name" and board[0].category == "Umwelt"
    check mergeNew(board, @[a, hl("C", "http://c")], seen, feeds).len == 1
    # aged out of the cache but still in `seen`: not resurrected
    var small: seq[Headline]
    check mergeNew(small, @[a], seen, feeds).len == 0
  test "seen trimming keeps newest":
    var s = initTable[string, int64]()
    for i in 0 ..< 10: s["k" & $i] = i
    let t = trimSeen(s, 3)
    check t.len == 3 and "k9" in t and "k0" notin t
  test "article json roundtrip":
    var h = hl("T", "http://t", 7)
    h.aiDone = true; h.aiSummary = "kurz"
    let back = headlineFromJson(toJson(h))
    check back.title == "T" and back.score == 7 and back.aiDone and back.aiSummary == "kurz"

suite "config":
  test "bad json falls back, ranges clamped":
    check parseSettings("{nope").refreshMinutes == 10
    check parseSettings("""{"subRows": 99}""").subRows == 7
    check parseFeeds("{}").feeds.len >= 5
    check parseFeeds("""{"feeds":[{"url":"u","category":"X"}]}""").categories == @["X"]

suite "ai":
  let cats = @["Energie", "Umwelt"]
  test "request is one batch with strict schema":
    let items = toAiItems(@[hl("Titel | mit pipe", "l"), hl("Zwei", "l2")])
    let body = parseJson(buildRequestBody(items, cats, "gpt-4o-mini"))
    check body["response_format"]["json_schema"]["strict"].getBool()
    check body["messages"][1]["content"].getStr().count('\n') >= 3
    check items[0].title == "Titel / mit pipe"
    check "Interessen des Lesers: Energie" in buildRequestBody(items, cats, "m", "Energie")
    check "Interessen des Lesers:" notin buildRequestBody(items, cats, "m")
  test "age labels":
    let n = getTime()
    check ageLabel(n - initDuration(minutes = 20), n) == "vor 20 Min"
    check ageLabel(n - initDuration(hours = 3), n) == "vor 3 Std"
    check ageLabel(n - initDuration(days = 1), n) == "vor 1 Tag"
    check ageLabel(n - initDuration(days = 2), n) == "vor 2 Tagen"
    check ageLabel(fromUnix(0), n) == "unbekannt"
  test "prompt has scale bands, calibration anchors and age column":
    let body = parseJson(buildRequestBody(toAiItems(@[hl("Titel", "l")]), cats, "m"))
    let sys = body["messages"][0]["content"].getStr()
    check "9-10" in sys and "1-3" in sys and "Kalibrierungsbeispiele" in sys and "-> 10" in sys
    let userLines = body["messages"][1]["content"].getStr().splitLines()
    check userLines.anyIt(it.startsWith("1|Src|vor 1 Std|Titel|"))
  test "recordClick: newest first, deduped, capped":
    var clicks: seq[ClickEntry]
    recordClick(clicks, hl("A", "a")); recordClick(clicks, hl("B", "b")); recordClick(clicks, hl("A", "a"))
    check clicks.len == 2 and clicks[0].title == "A" and clicks[1].title == "B"
    for i in 0 ..< 250: recordClick(clicks, hl("t" & $i, "l"))
    check clicks.len == MaxStoredClicks and clicks[0].title == "t249"
  test "clickStats counts per category and source":
    var clicks: seq[ClickEntry]
    for (t, src, cat) in [("a", "Heise", "Energie"), ("b", "Heise", "Energie"), ("c", "Spiegel", "Energie"),
                          ("d", "Spiegel", "Umwelt"), ("e", "Heise", "")]:
      var h = hl(t, t, cat = cat); h.feedTitle = src
      recordClick(clicks, h)
    let st = clickStats(clicks)
    check st.total == 5
    check st.categories.mapIt(it.name) == @["Energie", "Umwelt"]
    check st.sources.mapIt(it.name) == @["Heise", "Spiegel"]
    check abs(st.categories[0].n - 3.0) < 0.01 and abs(st.sources[1].n - 2.0) < 0.01   # all clicks are fresh
  test "click weight halves every half-life, newer interests win":
    let now = getTime()
    check abs(clickWeight(now.toUnix(), now.toUnix()) - 1.0) < 1e-9
    check abs(clickWeight(now.toUnix() - 14 * 86400, now.toUnix(), 14.0) - 0.5) < 1e-6
    check abs(clickWeight(now.toUnix() - 28 * 86400, now.toUnix(), 14.0) - 0.25) < 1e-6
    check clickWeight(now.toUnix() + 3600, now.toUnix()) == 1.0
    var clicks = @[ClickEntry(title: "n1", source: "A", category: "Neu", time: now.toUnix()),
                   ClickEntry(title: "o1", source: "B", category: "Alt", time: now.toUnix() - 60 * 86400),
                   ClickEntry(title: "o2", source: "B", category: "Alt", time: now.toUnix() - 60 * 86400),
                   ClickEntry(title: "o3", source: "B", category: "Alt", time: now.toUnix() - 60 * 86400)]
    let st = clickStats(clicks, now, 14.0)
    check st.categories[0].name == "Neu"   # 1 fresh click beats 3 clicks from two months ago
    check st.total == 4
  test "click statistics go into the prompt, only with enough clicks":
    let items = toAiItems(@[hl("Titel", "l")])
    let stats = ClickStats(total: 20, categories: @[(name: "Energie", n: 7.26), (name: "Umwelt", n: 3.0)],
                           sources: @[(name: "Heise", n: 9.0)])
    let body = parseJson(buildRequestBody(items, cats, "m", "", stats))
    check "Klickverhalten des Lesers (20 Klicks, juengere zaehlen mehr) - Kategorien: Energie 7.3, Umwelt 3.0; Quellen: Heise 9.0" in
          body["messages"][1]["content"].getStr()
    check "Klickverhalten des Lesers" notin buildRequestBody(items, cats, "m")
    check "Klickverhalten des Lesers" notin buildRequestBody(items, cats, "m", "", ClickStats(total: 2,
          categories: @[(name: "Energie", n: 2.0)]))
    check "Zuletzt vom Leser angeklickt" notin buildRequestBody(items, cats, "m", "", stats)
  test "valid response parsed, clamped, unknown category mapped":
    let content = $(%*{"items": [
      {"id": 1, "category": "Energie", "importance_score": 42, "one_line_summary": "x"},
      {"id": 2, "category": "Quatsch", "importance_score": 5, "one_line_summary": "y"},
      {"id": 9, "category": "Energie", "importance_score": 5, "one_line_summary": "z"}]})
    let resp = $(%*{"choices": [{"message": {"content": content}}]})
    let o = parseAiResponse(resp, @[1, 2], cats)
    check o.ok and o.ratings.len == 2
    check o.ratings[0].score == 10 and o.ratings[1].category == FallbackCategory
  test "garbage / error / refusal -> not ok":
    check not parseAiResponse("not json", @[1], cats).ok
    check not parseAiResponse("""{"error":{"message":"bad key"}}""", @[1], cats).ok
    check not parseAiResponse("""{"choices":[{"message":{"content":"{}","refusal":"no"}}]}""", @[1], cats).ok
  test "failure keeps raw data and counts a try":
    var board = @[hl("A", "a"), hl("B", "b")]
    applyRatings(board, @[0, 1], AiOutcome(ok: false, error: "x"))
    check board[0].aiTries == 1 and not board[0].aiDone and board[0].title == "A"
    applyRatings(board, @[0, 1], AiOutcome(ok: false))
    check pendingForAi(board, 10).len == 0
  test "success applies rating":
    var board = @[hl("A", "a")]
    applyRatings(board, @[0], AiOutcome(ok: true, ratings: @[AiRating(id: 1, category: "Umwelt", score: 8, summary: "s")]))
    check board[0].aiDone and board[0].score == 8 and board[0].category == "Umwelt"
  test "clip is utf8 safe":
    check clip("äääää", 3) == "ä..."

suite "layout":
  let board = @[hl("old important", "1", 9, 30), hl("fresh low", "2", 2, 1), hl("fresh high", "3", 8, 2),
                hl("other cat", "4", 10, 1, "Umwelt")]
  test "hero = highest score within age window":
    let v = selectView(board, AllTab, 24 * 3600, 6)
    check v.hero == 3
    check v.rows.len == 3
    check selectView(board, "Energie", 24 * 3600, 6).hero == 2
  test "no ai scores -> newest; stale -> newest anyway":
    let raw = @[hl("a", "1", 0, 5), hl("b", "2", 0, 1)]
    check selectView(raw, AllTab, 24 * 3600, 6).hero == 1
    check selectView(raw, AllTab, 60, 6).hero == 1
    check selectView(raw, "Nope", 3600, 6).hero == -1
  test "one feed cannot fill all rows":
    var many: seq[Headline]
    for i in 0 ..< 10: many.add(hl("a" & $i, "a" & $i, 0, 1))
    for i in 0 ..< 3:
      var o = hl("b" & $i, "b" & $i, 0, 5); o.feedUrl = "other"; many.add(o)
    let v = selectView(many, AllTab, 86400, 6)
    var fromOther = 0
    for i in v.rows:
      if many[i].feedUrl == "other": inc fromOther
    check fromOther == 2 and v.rows.len == 6
  test "rows capped":
    var many: seq[Headline]
    for i in 0 ..< 20: many.add(hl("t" & $i, $i))
    check selectView(many, AllTab, 86400, 5).rows.len == 5
  test "relative time":
    let n = getTime()
    check relativeTime(n - initDuration(minutes = 5), n) == "vor 5 Min"
    check relativeTime(n - initDuration(hours = 3), n) == "vor 3 Std"
