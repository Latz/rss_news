import std/[unittest, json, times, tables, os, strutils, sequtils, sets]
import newsboard/[model, dedup, store, config, junk]
import newsboard/ai/aiservice
import newsboard/ai/embeddings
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
    check userLines.anyIt(it.startsWith("1|S1|vor 1 Std|Titel|"))
    check userLines.anyIt(it == "Quellen: S1=Src")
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
  test "prompt carries the current date, weekday and age caps":
    let items = toAiItems(@[hl("Titel", "l")])
    let noon = dateTime(2026, mOct, 3, 12, 30, 0, zone = local()).toTime()   # a Saturday
    let body = parseJson(buildRequestBody(items, cats, "m", now = noon))
    check body["messages"][1]["content"].getStr().startsWith("Aktuelle Zeit: 2026-10-03 12:30 (Samstag, Ortszeit)")
    let sys = body["messages"][0]["content"].getStr()
    check "unabhaengig vom Alter" in sys and "timeless" in sys and "Bonus unter 6 Stunden" in sys
    check "hoechstens 5" notin sys   # the old in-prompt age caps are gone: the app applies the age adjustment
  test "prompt penalises opinion pieces, clickbait and substance-free news":
    let sys = parseJson(buildRequestBody(toAiItems(@[hl("T", "l")]), cats, "m"))["messages"][0]["content"].getStr()
    check "Abzuege: Ziehe 2 Punkte" in sys and "Clickbait" in sys and "Meinungsstuecken" in sys and "ohne Substanz" in sys
  test "source codes: one per distinct name, legend once, long names not repeated":
    var a = hl("Eins", "1"); a.feedTitle = "Deutschlandfunk"
    var b = hl("Zwei", "2"); b.feedTitle = "Spiegel"
    var c = hl("Drei", "3"); c.feedTitle = "Deutschlandfunk"
    var d = hl("Vier", "4"); d.feedTitle = ""
    let items = toAiItems(@[a, b, c, d])
    let user = parseJson(buildRequestBody(items, cats, "m"))["messages"][1]["content"].getStr()
    check "Quellen: S1=Deutschlandfunk, S2=Spiegel\n" in user
    check user.count("Deutschlandfunk") == 1 and user.count("Spiegel") == 1
    check "1|S1|" in user and "2|S2|" in user and "3|S1|" in user and "4|S0|" in user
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
  test "similar scores prefer topic variety, clearly higher scores still win":
    proc topic(title, cat: string, score, ageH: int): Headline =
      result = hl(title, title, score, ageH, cat)
      result.aiDone = true
      result.feedUrl = title   # distinct feeds: keep the per-source cap out of this test
    var board = @[topic("Hero", "Politik", 9, 1), topic("Tech", "Technik", 5, 1)]
    for i in 0 ..< 4: board.add(topic("Pol" & $i, "Politik", 6, 2))
    board.add(topic("Sport", "Sport", 2, 2))
    let v = selectView(board, AllTab, 24 * 3600, 3)
    check v.hero == 0
    check 1 in v.rows                    # Technik (5) beats a 4th-ranked Politik (6) because the topic is new...
    check 6 notin v.rows                 # ...but Sport (2) is too much lower than Politik to be preferred
    var board2 = board
    board2[1].score = 2                  # Technik now clearly less important: no variety bonus can save it
    check 1 notin selectView(board2, AllTab, 24 * 3600, 3).rows
  test "no AI scores: topics still alternate":
    var board: seq[Headline]
    for i in 0 ..< 4:
      var a = hl("a" & $i, "a" & $i, 0, 1 + i, "Politik"); a.feedUrl = "fa" & $i; board.add(a)
    var t = hl("t", "t", 0, 6, "Technik"); t.feedUrl = "ft"; board.add(t)
    let v = selectView(board, AllTab, 24 * 3600, 2)
    check 4 in v.rows                    # the older Technik article makes it in next to the newest Politik ones
  test "timeAdjust: fresh bonus, stale penalty, timeless exempt":
    check timeAdjust(2 * 3600, false) == FreshBonus
    check timeAdjust(12 * 3600, false) == 0
    check timeAdjust(30 * 3600, false) == -StalePenalty
    check timeAdjust(30 * 3600, true) == 0
    check timeAdjust(6 * 3600, false) == 0 and timeAdjust(24 * 3600, false) == 0   # boundaries are neutral
  test "stale high score sinks below a fresh lower one; timeless keeps its place; stale falls under minScore":
    proc rated(title: string, score, ageH: int): Headline =
      result = hl(title, title, score, ageH)
      result.aiDone = true
      result.feedUrl = title
    let week = 7 * 24 * 3600
    var board = @[rated("alt9", 9, 30), rated("frisch7", 7, 2)]
    check selectView(board, AllTab, week, 3).hero == 1           # 9-2=7 vs 7+1=8
    board[0].timeless = true
    check selectView(board, AllTab, week, 3).hero == 0           # 9 vs 8
    let old4 = @[rated("alt4", 4, 30), rated("frisch5", 5, 3)]
    let v = selectView(old4, AllTab, week, 3, minScore = 3)      # 4-2=2 < 3 hidden, 5+1=6 shown
    check v.hidden == 1 and v.hero == 1
    check selectView(@[rated("x", 10, 1)], AllTab, week, 3).info[0].effScore == 10   # clamped
  test "relative time":
    let n = getTime()
    check relativeTime(n - initDuration(minutes = 5), n) == "vor 5 Min"
    check relativeTime(n - initDuration(hours = 3), n) == "vor 3 Std"

proc art(title, link, source: string, score = 0, ageH = 1, done = false): Headline =
  result = hl(title, link, score, ageH)
  result.feedTitle = source
  result.feedUrl = "https://" & source.toLowerAscii() & ".example/rss"   # one publisher per source name
  result.aiDone = done

suite "story clustering":
  let cats = @["Energie", "Umwelt"]

  test "schema and prompt: story_ref/headline always, reasoning only on request, known context block":
    let items = toAiItems(@[hl("Titel", "l")])
    let known = @[AiItem(id: 1001, source: "Zeit", age: "vor 2 Std", title: "Bekannte Meldung")]
    let off = parseJson(buildRequestBody(items, cats, "m", "", ClickStats(), known, false))
    let props = off["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]
    check props["properties"].hasKey("story_ref") and props["properties"].hasKey("headline")
    check not props["properties"].hasKey("reasoning")
    check "reasoning" notin $props["required"]
    let user = off["messages"][1]["content"].getStr()
    check "1001|S2|vor 2 Std|Bekannte Meldung" in user and "Zu bewertende Meldungen:" in user
    check "Quellen: S1=Src, S2=Zeit" in user
    check "story_ref" in off["messages"][0]["content"].getStr()
    check "reasoning" notin off["messages"][0]["content"].getStr()
    let on = parseJson(buildRequestBody(items, cats, "m", "", ClickStats(), @[], true))
    check on["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["properties"].hasKey("reasoning")
    check "reasoning" in on["messages"][0]["content"].getStr()
    check "Bereits bekannte" notin on["messages"][1]["content"].getStr()

  test "parse: headline, reasoning, story_ref validated":
    let content = $(%*{"items": [
      {"id": 1, "category": "Energie", "importance_score": 8, "one_line_summary": "a", "story_ref": 1001,
       "headline": "Neutrale Ueberschrift", "reasoning": "weil"},
      {"id": 2, "category": "Energie", "importance_score": 5, "one_line_summary": "b", "story_ref": 77,
       "headline": "", "reasoning": ""}]})
    let resp = $(%*{"choices": [{"message": {"content": content}}]})
    let o = parseAiResponse(resp, @[1, 2], cats, @[1001])
    check o.ok and o.ratings[0].storyRef == 1001 and o.ratings[0].headline == "Neutrale Ueberschrift"
    check o.ratings[0].reasoning == "weil"
    check o.ratings[1].storyRef == 0   # unknown reference is dropped

  test "knownContext: rated recent leads only, not the batch":
    var board = @[art("neu", "n", "A"), art("lead", "l1", "B", 7, 2, true), art("alt", "l2", "C", 7, 48, true),
                  art("mitglied", "l3", "D", 6, 3, true), art("lead2", "l4", "E", 4, 5, true)]
    board[3].clusterOf = headlineKey(board[1])
    let ctx = knownContext(board, @[0])
    check ctx.indices == @[1, 4]
    check ctx.items[0].id == KnownIdBase + 1 and ctx.items[1].id == KnownIdBase + 2

  test "applyRatings clusters new->new, new->known, re-points followers, survives cycles":
    var board = @[art("A", "a", "S1"), art("B", "b", "S2"), art("C", "c", "S3"), art("K", "k", "S4", 6, 2, true)]
    func rating(id, storyRef: int, headline = ""): AiRating =
      AiRating(id: id, category: "Energie", score: 7, summary: "s", storyRef: storyRef, headline: headline)
    # batch ids 1..3 -> board 0..2; known id 1001 -> board 3
    let out1 = AiOutcome(ok: true, ratings: @[rating(1, 1, "Kopf A"), rating(2, 1), rating(3, 1001)])
    applyRatings(board, @[0, 1, 2], out1, @[3])
    check board[0].heroTitle == "Kopf A" and board[0].clusterOf == ""
    check board[1].clusterOf == headlineKey(board[0])          # B -> A
    check board[2].clusterOf == headlineKey(board[3])          # C -> known K
    # now A joins K's story: B (follower of A) must follow to K
    var board2 = board
    applyRatings(board2, @[0], AiOutcome(ok: true, ratings: @[rating(1, 1001)]), @[3])
    check board2[0].clusterOf == headlineKey(board2[3])
    check board2[1].clusterOf == headlineKey(board2[3])
    # mutual references do not create a cycle
    var board3 = @[art("A", "a", "S1"), art("B", "b", "S2")]
    applyRatings(board3, @[0, 1], AiOutcome(ok: true, ratings: @[rating(1, 2), rating(2, 1)]))
    check (board3[0].clusterOf == "") != (board3[1].clusterOf == "")   # exactly one is the lead
    # vanished articles (-1) are skipped, not crashed on
    var board4 = @[art("A", "a", "S1")]
    applyRatings(board4, @[-1, 0], AiOutcome(ok: true, ratings: @[rating(1, 2), rating(2, 1)]))
    check board4[0].aiDone

  test "selectView folds stories, adds a source bonus, honours minScore":
    var board = @[art("Lead", "l", "A", 6, 2, true), art("Zweit", "m", "B", 6, 1, true),
                  art("Solo", "s", "C", 7, 3, true), art("Rauschen", "r", "D", 2, 1, true),
                  art("Unbewertet", "u", "E", 0, 1, false)]
    board[1].clusterOf = headlineKey(board[0])
    let v = selectView(board, AllTab, 24 * 3600, 6)
    check 1 notin v.rows and v.hero != 1                    # the member is folded away
    check v.info[0].others == @["B"] and v.info[0].members == 2
    check v.info[0].effScore == 8                           # 6 + one extra source + fresh bonus
    check v.hero == 2 or v.hero == 0                        # tie between Lead(7) and Solo(7): newer story wins
    check v.info[v.hero].effScore == 8
    let hidden = selectView(board, AllTab, 24 * 3600, 6, minScore = 5)
    check hidden.hidden == 1 and 3 notin hidden.rows and hidden.hero != 3
    check 4 in hidden.rows or hidden.hero == 4              # unrated is never hidden
    check selectView(board, AllTab, 24 * 3600, 6).hidden == 0

suite "settings and storage for clustering":
  test "ai settings: reasoning and minScore":
    check parseSettings("""{"ai": {"minScore": 99, "reasoning": true}}""").ai.minScore == 10
    check parseSettings("""{"ai": {"reasoning": true}}""").ai.reasoning
    check parseSettings("{}").ai.minScore == 0 and not parseSettings("{}").ai.reasoning
    let back = parseSettings($settingsToJson(Settings(ai: AiSettings(minScore: 4, reasoning: true))))
    check back.ai.minScore == 4 and back.ai.reasoning
  test "articles keep heroTitle, reasoning and clusterOf":
    var h = art("T", "t", "S", 7, 1, true)
    h.heroTitle = "Kopf"; h.reasoning = "weil"; h.clusterOf = "k"; h.timeless = true
    let back = headlineFromJson(toJson(h))
    check back.heroTitle == "Kopf" and back.reasoning == "weil" and back.clusterOf == "k" and back.timeless

suite "cross-coverage and content types":
  let cats = @["Energie", "Umwelt"]
  proc story(title, host: string, score = 6, ageH = 10, kind = "standard"): Headline =
    result = hl(title, title, score, ageH)
    result.feedTitle = title
    result.feedUrl = "https://" & host & "/feed"
    result.aiDone = true
    result.contentType = kind

  test "publisherOf: registrable domain, www and subdomains stripped, co.uk kept":
    check publisherOf(Headline(feedUrl: "https://www.theguardian.com/environment/rss")) == "theguardian.com"
    check publisherOf(Headline(feedUrl: "https://newsfeed.zeit.de/index")) == "zeit.de"
    check publisherOf(Headline(feedUrl: "https://feeds.bbc.co.uk/news/rss.xml")) == "bbc.co.uk"
    check publisherOf(Headline(feedUrl: "https://spiegel.de/a")) == publisherOf(Headline(feedUrl: "https://www.spiegel.de/b"))
    check publisherOf(Headline(feedUrl: "", feedTitle: "Nur Titel")) == "Nur Titel"
    check publisherOf(Headline(feedUrl: "kein-host")) == "kein-host"

  test "independent = different publisher: two feeds of one publisher count once, three publishers give +2":
    var board = @[story("Lead", "a.de"), story("Zweit", "www.a.de"), story("Dritt", "b.de"), story("Viert", "c.de")]
    board[1].clusterOf = headlineKey(board[0])
    var v = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check v.info[0].others.len == 0 and v.info[0].members == 2    # same publisher: no cross-coverage
    check v.info[0].effScore == 6
    board[2].clusterOf = headlineKey(board[0])
    v = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check v.info[0].others == @["Dritt"] and v.info[0].effScore == 7
    board[3].clusterOf = headlineKey(board[0])
    v = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check v.info[0].others.len == 2 and v.info[0].effScore == 8   # 3 independent publishers: +2

  test "content types: sponsored hidden, roundup capped, breaking/analysis preferred":
    let week = 7 * 24 * 3600
    var board = @[story("Werbung", "ad.de", 9, 10, "sponsored"), story("Rueckblick", "r.de", 9, 10, "roundup"),
                  story("Eilmeldung", "e.de", 5, 10, "breaking"), story("Analyse", "t.de", 5, 10, "analysis"),
                  story("Normal", "n.de", 5, 10, "standard"), story("Alt-unklassifiziert", "u.de", 5, 10, "")]
    let v = selectView(board, AllTab, week, 6)
    check v.hidden == 1 and v.hero != 0 and 0 notin v.rows         # sponsored is gone even with minScore 0
    check selectView(board, AllTab, week, 6, minScore = 0).hidden == 1
    var all = v.rows
    all.add(v.hero)
    var eff: seq[int] = @[0, 0, 0, 0, 0, 0]
    for i in all: eff[i] = v.info[i].effScore
    check eff[1] == RoundupCap                                       # 9 capped to 5
    check eff[2] == 5 + PreferredBonus and eff[3] == 5 + PreferredBonus
    check eff[4] == 5 and eff[5] == 5                                # standard / unclassified untouched
    check v.hero != 1                                                # the capped roundup does not win the hero

  test "content_type: parsed, unknown values become standard, schema enum and prompt definitions":
    let content = $(%*{"items": [
      {"id": 1, "category": "Energie", "importance_score": 5, "one_line_summary": "a", "story_ref": 1,
       "headline": "", "timeless": false, "content_type": "roundup"},
      {"id": 2, "category": "Energie", "importance_score": 5, "one_line_summary": "b", "story_ref": 2,
       "headline": "", "timeless": false, "content_type": "irgendwas"}]})
    let o = parseAiResponse($(%*{"choices": [{"message": {"content": content}}]}), @[1, 2], cats)
    check o.ratings[0].contentType == "roundup" and o.ratings[1].contentType == "standard"
    let body = parseJson(buildRequestBody(toAiItems(@[hl("T", "l")]), cats, "m"))
    let props = body["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]
    check props["properties"]["content_type"]["enum"].getElems().mapIt(it.getStr()) == @ContentTypes
    check "content_type" in $props["required"]
    let sys = body["messages"][0]["content"].getStr()
    check "sponsored" in sys and "roundup" in sys and "Linkschleuder" in sys and "Erstbericht" in sys
    check "leere Teaser, Werbung" notin sys                         # ads are a type now, not a penalty

  test "applyRatings stores the type; knownContext skips sponsored; storage roundtrip":
    var board = @[story("Neu", "n.de", 5, 1, ""), story("Bekannt", "b.de", 6, 2, "standard"),
                  story("Anzeige", "ad.de", 6, 2, "sponsored")]
    board[0].aiDone = false
    applyRatings(board, @[0], AiOutcome(ok: true, ratings: @[AiRating(id: 1, category: "Energie", score: 5,
                 summary: "s", contentType: "breaking")]))
    check board[0].contentType == "breaking"
    let ctx = knownContext(board, @[0])
    check ctx.indices == @[1]
    check headlineFromJson(toJson(board[2])).contentType == "sponsored"

suite "near-duplicate detection":
  proc item(title, summary, link: string, feed = "f"): Headline =
    Headline(title: title, summary: summary, link: link, feedUrl: feed, feedTitle: feed)
  let wire = "Die Bundesregierung hat am Mittwoch in Berlin neue Eckpunkte fuer den Ausbau der Stromnetze vorgestellt. " &
             "Demnach sollen bis 2030 mehrere tausend Kilometer Leitungen gebaut werden, Genehmigungen schneller erteilt werden. " &
             "Die Opposition kritisierte den Plan als unzureichend, Verbaende der Energiewirtschaft begruessten ihn dagegen ausdruecklich."

  test "normalizedWords: case, punctuation, stopwords, umlauts, digits":
    check normalizedWords("Der Bundestag beschließt: Haushalt 2027!") == @["bundestag", "beschließt", "haushalt", "2027"]
    check normalizedWords("  ") == newSeq[string]()
    check normalizedWords("A b the of") == newSeq[string]()

  test "same normalised title is a duplicate, different titles are not":
    let a = fingerprint(item("Der Bundestag beschließt Haushalt 2027!", "", "a"))
    let b = fingerprint(item("bundestag beschließt: Haushalt 2027", "", "b"))
    let c = fingerprint(item("Bundestag beschließt Rentenreform", "", "c"))
    check a.titleHash.len > 0 and nearDuplicate(a, b) and not nearDuplicate(a, c)
    check fingerprint(item("Eilmeldung Rücktritt", "", "d")).titleHash == ""    # 2 words: too short to hash

  test "jaccard: one edited word stays above 85 %, a different story stays below":
    let a = fingerprint(item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor", wire, "a"))
    let edited = fingerprint(item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor",
                                  wire.replace("mehrere tausend", "viele tausend"), "b"))
    let other = fingerprint(item("Handball: Berlin siegt knapp",
                                 "Die Fuechse Berlin haben am Mittwoch ein enges Spiel gegen Kiel gewonnen und die Tabellenspitze erobert.", "c"))
    check jaccard(a.shingles, edited.shingles) >= NearDupThreshold and nearDuplicate(a, edited)
    check jaccard(a.shingles, other.shingles) < 0.2 and not nearDuplicate(a, other)
    check jaccard(initHashSet[string](), a.shingles) == 0.0

  test "mergeNew folds near-duplicates into the existing story without sending them to the AI":
    var board = @[item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor", wire, "http://a/1", "a")]
    board[0].aiDone = false
    var seen = initTable[string, int64]()
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "a", name: "A", enabled: true), FeedDef(url: "b", name: "B", enabled: true)])
    let dup = item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor!", wire, "http://b/9", "b")
    let fresh = item("Handball: Berlin siegt knapp", "Die Fuechse Berlin gewannen am Mittwoch gegen Kiel.", "http://b/10", "b")
    let added = mergeNew(board, @[dup, fresh], seen, feeds)
    check added.len == 2 and board.len == 3
    check board[1].clusterOf == headlineKey(board[0])               # folded into the lead
    check board[2].clusterOf == ""
    check pendingForAi(board, 10) == @[0, 2]                         # the copy never goes to the AI
    check headlineKey(board[1]) in seen
    # a third copy attaches to the lead, not to the copy
    let third = item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor", wire, "http://c/3", "c")
    discard mergeNew(board, @[third], seen, FeedsConfig(feeds: @[FeedDef(url: "c", name: "C", enabled: true)]))
    check board[3].clusterOf == headlineKey(board[0])
    # the view shows one story with the other publishers listed
    let v = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check v.info[0].members == 3 and v.info[0].others.len == 2

suite "junk filter":
  test "advertising markers count only as a prefix or a bracketed tag":
    check isAdvertising("Anzeige: Neue Matratze im Test", "")
    check isAdvertising("[Werbung] Gewinnspiel: Jetzt mitmachen", "")
    check isAdvertising("Sponsored | So sparen Sie Energie", "")
    check isAdvertising("Tolles Produkt (Anzeige)", "")
    check isAdvertising("Ein Titel", "Advertorial - Unser Partner stellt vor")
    check not isAdvertising("KI-Update kompakt: Gemini 4 Argon, ChatGPT-Werbung, Manus", "")
    check not isAdvertising("Anzeigenmarkt wächst deutlich", "")
    check not isAdvertising("Werbung der Zukunft: Was bleibt", "")
    check not isAdvertising("Carpodgo T4 Plus im Test: Perfekt zum Nachrüsten", "Der Sponsored-Link im Text")
  test "podcast titles only at the start, with a number for episodes":
    check isPodcastTitle("Podcast: Die Woche in Berlin") and isPodcastTitle("Folge 12: Netzausbau") and isPodcastTitle("Episode 7 - Gast")
    check not isPodcastTitle("Mini-PCs im Test | c't Podcast") and not isPodcastTitle("Folgen der Dürre in Spanien")
    check not isPodcastTitle("Podcasting wird erwachsen")
  test "paywall boilerplate is cut out, the rest of the teaser stays":
    check stripPaywallBoilerplate("Der Kanzler tritt zurück. Lesen Sie weiter mit Abo.") == "Der Kanzler tritt zurück."
    check stripPaywallBoilerplate("Nur für Abonnenten sichtbar") == ""
    check stripPaywallBoilerplate("Normale Meldung ohne Werbung im Text.") == "Normale Meldung ohne Werbung im Text."
  test "mergeNew: ads and empty podcasts are classified locally and skip the AI; paywall text is stripped":
    var board: seq[Headline]
    var seen = initTable[string, int64]()
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "f", name: "F", enabled: true)])
    let ad = Headline(title: "Anzeige: Jetzt Vorteil sichern", link: "http://f/1", feedUrl: "f")
    let pod = Headline(title: "Podcast: Folge 3 zur Energiewende", link: "http://f/2", feedUrl: "f", summary: "Kurz.")
    let news = Headline(title: "Kanzler tritt zurück", link: "http://f/3", feedUrl: "f",
                        summary: "Der Kanzler hat seinen Rücktritt erklärt. Lesen Sie weiter mit Abo.")
    discard mergeNew(board, @[ad, pod, news], seen, feeds)
    check board.len == 3
    check board[0].contentType == "sponsored" and board[0].aiDone
    check board[1].contentType == "roundup" and board[1].aiDone
    check board[2].aiDone == false and board[2].summary == "Der Kanzler hat seinen Rücktritt erklärt."
    check pendingForAi(board, 10) == @[2]
    let v = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check v.hidden == 1 and 0 notin v.rows and v.hero != 0         # the ad never shows
  test "minTeaserChars is off by default and drops short items (remembering them) when set":
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "f", name: "F", enabled: true)])
    let short = Headline(title: "Nur Titel", link: "http://f/1", feedUrl: "f", summary: "Kurz")
    let long = Headline(title: "Mit Teaser", link: "http://f/2", feedUrl: "f", summary: "x".repeat(120))
    var b0: seq[Headline]; var s0 = initTable[string, int64]()
    discard mergeNew(b0, @[short, long], s0, feeds)
    check b0.len == 2
    var b1: seq[Headline]; var s1 = initTable[string, int64]()
    discard mergeNew(b1, @[short, long], s1, feeds, minTeaserChars = 100)
    check b1.len == 1 and b1[0].title == "Mit Teaser" and headlineKey(short) in s1
    check parseSettings("""{"minTeaserChars": 99999}""").minTeaserChars == 2000 and parseSettings("{}").minTeaserChars == 0

suite "embedding clustering":
  proc mk(title, summary: string, vec: seq[float], rated = false): Headline =
    Headline(title: title, link: title, feedUrl: title, feedTitle: title, summary: summary,
             emb: quantize(vec), aiDone: rated)
  let cats = @["Energie"]

  test "quantize and cosine":
    check quantize(@[3.0, 4.0]) == @[6000'i16, 8000'i16]
    check quantize(@[0.0, 0.0]).len == 0
    check abs(cosine(quantize(@[1.0, 2.0, 3.0]), quantize(@[1.0, 2.0, 3.0])) - 1.0) < 1e-3
    check abs(cosine(quantize(@[1.0, 0.0]), quantize(@[0.0, 1.0]))) < 1e-3
    check cosine(quantize(@[1.0, 0.0]), quantize(@[1.0, 0.0, 0.0])) == 0.0   # different model / dimensions
    check cosine(@[], quantize(@[1.0])) == 0.0

  test "request: dimensions only for text-embedding-3, inputs as array":
    let b3 = parseJson(buildEmbeddingBody(@["a", "b"], "text-embedding-3-small"))
    check b3["dimensions"].getInt() == EmbeddingDims and b3["input"].len == 2
    check not parseJson(buildEmbeddingBody(@["a"], "text-embedding-ada-002")).hasKey("dimensions")
    check embeddingsUrl("https://api.openai.com/v1/") == "https://api.openai.com/v1/embeddings"
    check embeddingText(Headline(title: "Titel", summary: "")) == "Titel"
    check embeddingText(Headline(title: "Titel", summary: "Teaser")) == "Titel. Teaser"

  test "response: ordered by index, short or broken answers fail":
    let shuffled = $(%*{"data": [{"index": 1, "embedding": [0.0, 1.0]}, {"index": 0, "embedding": [1.0, 0.0]}]})
    let ok = parseEmbeddingResponse(shuffled, 2)
    check ok.ok and ok.vectors[0] == @[10000'i16, 0'i16] and ok.vectors[1] == @[0'i16, 10000'i16]
    check not parseEmbeddingResponse($(%*{"data": [{"index": 0, "embedding": [1.0, 0.0]}]}), 2).ok   # incomplete
    check not parseEmbeddingResponse($(%*{"data": [{"index": 0, "embedding": [0.0, 0.0]}]}), 1).ok   # zero vector
    check not parseEmbeddingResponse("""{"error": {"message": "bad key"}}""", 1).ok
    check not parseEmbeddingResponse("garbage", 1).ok

  test "similar new articles fold into the rated story; unrelated ones stay; longer teaser leads between unrated":
    var board = @[mk("A", "kurz", @[1.0, 0.0, 0.0, 0.0], rated = true),
                  mk("B", "Kopie von A", @[0.95, 0.31, 0.0, 0.0]),
                  mk("C", "kurz", @[0.0, 1.0, 0.0, 0.0]),
                  mk("D", "viel ausfuehrlicherer Teaser zu C mit mehr Details", @[0.0, 0.98, 0.2, 0.0])]
    let merges = clusterByEmbedding(board, @[1, 2, 3], 0.82)
    check merges == 2
    check board[1].clusterOf == headlineKey(board[0]) and board[0].clusterOf == ""    # rated lead wins
    check board[2].clusterOf == headlineKey(board[3]) and board[3].clusterOf == ""    # longer description leads
    check pendingForAi(board, 10) == @[3]                                              # A is rated, B and C are followers

  test "threshold decides; followers move with a losing lead; same story is merged once":
    let near = @[mk("X", "x", @[1.0, 0.0]), mk("Y", "y", @[0.8, 0.6])]                 # cosine 0.80
    var strict = near
    check clusterByEmbedding(strict, @[1], 0.82) == 0 and strict[1].clusterOf == ""
    var loose = near
    check clusterByEmbedding(loose, @[1], 0.78) == 1
    var board = @[mk("X", "unrated", @[1.0, 0.0]), mk("Y", "member of X", @[0.99, 0.1]),
                  mk("Z", "rated newcomer", @[0.98, 0.15], rated = true)]
    board[1].clusterOf = headlineKey(board[0])
    check clusterByEmbedding(board, @[2], 0.82) == 1                                   # one merge, not one per neighbour
    check board[2].clusterOf == "" and board[0].clusterOf == headlineKey(board[2])
    check board[1].clusterOf == headlineKey(board[2])                                   # X's follower moved to the new lead
    var mismatched = @[mk("P", "p", @[1.0, 0.0]), mk("Q", "q", @[1.0, 0.0, 0.0])]
    check clusterByEmbedding(mismatched, @[1], 0.5) == 0                                # different dimensions never match

  test "settings and storage":
    check not parseSettings("{}").ai.embeddings and parseSettings("{}").ai.clusterThreshold == 0.82
    let s = parseSettings("""{"ai": {"embeddings": true, "embeddingModel": "m", "clusterThreshold": 0.9}}""")
    check s.ai.embeddings and s.ai.embeddingModel == "m" and s.ai.clusterThreshold == 0.9
    check parseSettings("""{"ai": {"clusterThreshold": 0.2}}""").ai.clusterThreshold == 0.5
    check parseSettings("""{"ai": {"clusterThreshold": 3}}""").ai.clusterThreshold == 0.99
    check embeddingsEnabled(AiSettings(enabled: true, apiKey: "k", embeddings: true))
    check not embeddingsEnabled(AiSettings(enabled: true, apiKey: "k", embeddings: false))
    check not embeddingsEnabled(AiSettings(enabled: false, apiKey: "k", embeddings: true))
    let h = mk("T", "t", @[1.0, 2.0, 2.0])
    check headlineFromJson(toJson(h)).emb == h.emb

suite "age pre-filter before the AI":
  proc old(title: string, ageH: int): Headline =
    Headline(title: title, link: title, feedUrl: "f", publishedTime: getTime() - initDuration(hours = ageH))

  test "pendingForAi skips articles older than maxAgeHours, 0 disables the filter":
    let board = @[old("frisch", 2), old("knapp drunter", 35), old("alt", 40), old("sehr alt", 200)]
    check pendingForAi(board, 10, 36) == @[0, 1]
    check pendingForAi(board, 10, 0) == @[0, 1, 2, 3]
    check pendingForAi(board, 10) == @[0, 1, 2, 3]                       # default: no limit
    check pendingForAi(board, 1, 36) == @[0]                              # batch cap still applies

  test "rated, retried-out and clustered articles stay out as before":
    var board = @[old("a", 1), old("b", 1), old("c", 1), old("d", 1)]
    board[0].aiDone = true
    board[1].aiTries = MaxAiTries
    board[2].clusterOf = "x"
    check pendingForAi(board, 10, 36) == @[3]

  test "no publish date falls back to firstSeenTime":
    var h = Headline(title: "t", link: "t", feedUrl: "f")                  # publishedTime = epoch 0
    h.firstSeenTime = getTime() - initDuration(hours = 5)
    check eligibleForAi(h, 36)
    h.firstSeenTime = getTime() - initDuration(hours = 100)
    check not eligibleForAi(h, 36) and eligibleForAi(h, 0)

  test "setting: default 36, clamped":
    check parseSettings("{}").ai.maxAgeHours == 36
    check parseSettings("""{"ai": {"maxAgeHours": 0}}""").ai.maxAgeHours == 0
    check parseSettings("""{"ai": {"maxAgeHours": 99999}}""").ai.maxAgeHours == 720
    check parseSettings($settingsToJson(Settings(ai: AiSettings(maxAgeHours: 12)))).ai.maxAgeHours == 12

suite "teaser cut for the AI":
  test "clip: whole sentence if it fits the last fifth, else word boundary, never mid-UTF-8":
    let text = "Erster Satz ist hier. Zweiter Satz folgt direkt danach und ist deutlich laenger als der Rest."
    check clip(text, 25) == "Erster Satz ist hier."          # ends on a sentence, no ellipsis
    check clip(text, 40) == "Erster Satz ist hier. Zweiter Satz..."   # no sentence end in range: word boundary
    check clip("kurz", 100) == "kurz"
    check clip("Abcdefghijklmnopqrstuvwxyz", 10) == "Abcdefghij..."     # no space: hard cut
    check clip("äääää", 3) == "ä..."
    check clip("Ein. Zwei", 4).len > 0                                   # tiny budgets do not crash
    check clip("x", 0) == "..."

  test "snippetChars: 200 default, larger values keep more, 0 sends titles only":
    let long = "Satz eins ist ziemlich lang und erzaehlt etwas. ".repeat(12)         # ~570 chars
    let h = Headline(title: "T", summary: long, link: "l")
    check toAiItems(@[h])[0].snippet.len <= MaxSnippetChars + 3
    check toAiItems(@[h], snippetChars = 400)[0].snippet.len > MaxSnippetChars
    check toAiItems(@[h], snippetChars = 400)[0].snippet.len <= 403
    check toAiItems(@[h], snippetChars = 0)[0].snippet == ""
    check parseSettings("{}").ai.snippetChars == 200
    check parseSettings("""{"ai": {"snippetChars": 400}}""").ai.snippetChars == 400
    check parseSettings("""{"ai": {"snippetChars": 5000}}""").ai.snippetChars == 800
