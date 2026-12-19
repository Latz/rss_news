import std/[json, times, tables, os, strutils, sequtils, sets, algorithm]
import unittest2
from std/unicode import validateUtf8
import model, dedup, store, config, junk, trend, i18n, daemonfeed, prepare
import ../tools/i18nextract
import ai/aiservice
import ai/embeddings
import ai/topics
import categories
import eventlog
import localrank
import ui/layout
import feedcore/[feedbody]
import fetcher/imagefetch

initLanguages("de")   # the German texts below are pinned; the English ones are checked in "i18n" with inLang

template inLang(code: string, body: untyped) =
  setLanguage(code, "en-US")
  try: body
  finally: setLanguage("de", "en-US")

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
    let articleA = hl("A", "http://a")
    check mergeNew(board, @[articleA, hl("B", "http://b")], seen, feeds).len == 2
    check board[0].feedTitle == "Name" and board[0].category == "Energie"   # the article's own <category> wins over the feed's
    check mergeNew(board, @[articleA, hl("C", "http://c")], seen, feeds).len == 1
    check mergeNew(board, @[hl("D", "http://d", cat = "")], seen, feeds).len == 1
    check board[^1].category == "Umwelt"   # no <category>: the feeds.json category (the AI replaces both when it rates)
    # aged out of the cache but still in `seen`: not resurrected
    var small: seq[Headline]
    check mergeNew(small, @[articleA], seen, feeds).len == 0
  test "seen trimming keeps newest":
    var seen = initTable[string, int64]()
    for i in 0 ..< 10: seen["k" & $i] = i
    let trimmed = trimSeen(seen, 3)
    check trimmed.len == 3 and "k9" in trimmed and "k0" notin trimmed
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
    # the first version's placeholder categories of its sample feeds are dropped, a chosen one stays
    let old = parseFeeds("""{"feeds":[{"url":"https://www.deutschlandfunk.de/nachrichten-100.rss","category":"Umwelt"},
                                      {"url":"https://www.deutschlandfunk.de/nachrichten-100.rss","category":"Politik"}]}""")
    check old.feeds[0].category == "" and old.feeds[1].category == "Politik"
    check old.categories == @["Politik"]

suite "ai":
  let cats = @["Energie", "Umwelt"]
  test "request is one batch with strict schema":
    let items = toAiItems(@[hl("Titel | mit pipe", "l"), hl("Zwei", "l2")])
    let body = parseJson(buildRequestBody(items, cats, "gpt-4o-mini"))
    check body["response_format"]["json_schema"]["strict"].getBool()
    check body["messages"][1]["content"].getStr().count('\n') >= 3
    check items[0].title == "Titel / mit pipe"
    check "Interests: Energie" in buildRequestBody(items, cats, "m", "Energie")
    check "Interests:" notin buildRequestBody(items, cats, "m")
  test "age labels":
    let n = getTime()
    check ageLabel(n - initDuration(minutes = 20), n) == "20 min ago"
    check ageLabel(n - initDuration(hours = 3), n) == "3 h ago"
    check ageLabel(n - initDuration(days = 1), n) == "1 day ago"
    check ageLabel(n - initDuration(days = 2), n) == "2 days ago"
    check ageLabel(fromUnix(0), n) == "unknown"
  test "prompt has scale bands, calibration anchors and age column":
    let body = parseJson(buildRequestBody(toAiItems(@[hl("Titel", "l")]), cats, "m"))
    let sys = body["messages"][0]["content"].getStr()
    check "9-10" in sys and "1-3" in sys and "Calibration examples" in sys and ",10]" in sys
    let userLines = body["messages"][1]["content"].getStr().splitLines()
    check userLines.anyIt(it.startsWith("1|S1|1 h ago|Titel|"))
    check userLines.anyIt(it == "Sources: S1=Src")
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
    let stats = clickStats(clicks)
    check stats.total == 5
    check stats.categories.mapIt(it.name) == @["Energie", "Umwelt"]
    check stats.sources.mapIt(it.name) == @["Heise", "Spiegel"]
    check abs(stats.categories[0].n - 3.0) < 0.01 and abs(stats.sources[1].n - 2.0) < 0.01   # all clicks are fresh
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
    let stats = clickStats(clicks, now, 14.0)
    check stats.categories[0].name == "Neu"   # 1 fresh click beats 3 clicks from two months ago
    check stats.total == 4
  test "click statistics go into the prompt, only with enough clicks":
    let items = toAiItems(@[hl("Titel", "l")])
    let stats = ClickStats(total: 20, categories: @[(name: "Energie", n: 7.26), (name: "Umwelt", n: 3.0)],
                           sources: @[(name: "Heise", n: 9.0)])
    let body = parseJson(buildRequestBody(items, cats, "m", "", stats))
    check "Clicks: 20 Categories[Energie 7.3, Umwelt 3.0] Sources[Heise 9.0]" in
          body["messages"][1]["content"].getStr()
    check "Clicks:" notin buildRequestBody(items, cats, "m")
    check "Clicks:" notin buildRequestBody(items, cats, "m", "", ClickStats(total: 2,
          categories: @[(name: "Energie", n: 2.0)]))
    check "Zuletzt vom Leser angeklickt" notin buildRequestBody(items, cats, "m", "", stats)
  test "prompt carries the current date, weekday and age caps":
    let items = toAiItems(@[hl("Titel", "l")])
    let noon = dateTime(2026, mOct, 3, 12, 30, 0, zone = local()).toTime()   # a Saturday
    let body = parseJson(buildRequestBody(items, cats, "m", now = noon))
    check "Time: 2026-10-03 12:30 Saturday" in body["messages"][1]["content"].getStr()
    let sys = body["messages"][0]["content"].getStr()
    check "independently of age" in sys and "timeless" in sys and "bonus < 6 h" in sys
    check "hoechstens 5" notin sys   # the old in-prompt age caps are gone: the app applies the age adjustment
  test "prompt penalises opinion pieces, clickbait and substance-free news":
    let sys = parseJson(buildRequestBody(toAiItems(@[hl("T", "l")]), cats, "m"))["messages"][0]["content"].getStr()
    check "Penalty" in sys and "s -2" in sys and "clickbait" in sys and "opinion pieces" in sys and "without substance" in sys
  test "source codes: one per distinct name, legend once, long names not repeated":
    var articleA = hl("Eins", "1"); articleA.feedTitle = "Deutschlandfunk"
    var articleB = hl("Zwei", "2"); articleB.feedTitle = "Spiegel"
    var articleC = hl("Drei", "3"); articleC.feedTitle = "Deutschlandfunk"
    var articleD = hl("Vier", "4"); articleD.feedTitle = ""
    let items = toAiItems(@[articleA, articleB, articleC, articleD])
    let user = parseJson(buildRequestBody(items, cats, "m"))["messages"][1]["content"].getStr()
    check "Sources: S1=Deutschlandfunk, S2=Spiegel\n" in user
    check user.count("Deutschlandfunk") == 1 and user.count("Spiegel") == 1
    check "1|S1|" in user and "2|S2|" in user and "3|S1|" in user and "4|S0|" in user
  test "valid response parsed, clamped, new category accepted, spelling aligned":
    let content = $(%*{"items": [
      {"i": 1, "c": "energie", "s": 42, "u": "x"},
      {"i": 2, "c": "Quatsch", "s": 5, "u": "y"},
      {"i": 9, "c": "Energie", "s": 5, "u": "z"}]})
    let resp = $(%*{"choices": [{"message": {"content": content}}]})
    let outcome = parseAiResponse(resp, @[1, 2], cats)
    check outcome.ok and outcome.ratings.len == 2
    check outcome.ratings[0].score == 10 and outcome.ratings[0].category == "Energie" and outcome.ratings[1].category == "Quatsch"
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
    let view = selectView(board, AllTab, 24 * 3600, 6)
    check view.hero == 3
    check view.rows.len == 3
    check selectView(board, "Energie", 24 * 3600, 6).hero == 2
  test "perCategory caps the stories of one category, hero included":
    check selectView(board, AllTab, 24 * 3600, 6, perCategory = 2).rows.len == 2
    check selectView(board, AllTab, 24 * 3600, 6, perCategory = 0).rows.len == 3
  test "no ai scores -> newest; stale -> newest anyway":
    let raw = @[hl("a", "1", 0, 5), hl("b", "2", 0, 1)]
    check selectView(raw, AllTab, 24 * 3600, 6).hero == 1
    check selectView(raw, AllTab, 60, 6).hero == 1
    check selectView(raw, "Nope", 3600, 6).hero == -1
  test "one feed cannot fill all rows":
    var many: seq[Headline]
    for i in 0 ..< 10: many.add(hl("a" & $i, "a" & $i, 0, 1))
    for i in 0 ..< 3:
      var other = hl("b" & $i, "b" & $i, 0, 5); other.feedUrl = "other"; many.add(other)
    let view = selectView(many, AllTab, 86400, 6)
    var fromOther = 0
    for i in view.rows:
      if many[i].feedUrl == "other": inc fromOther
    check fromOther == 2 and view.rows.len == 6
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
    let view = selectView(board, AllTab, 24 * 3600, 3)
    check view.hero == 0
    check 1 in view.rows                    # Technik (5) beats a 4th-ranked Politik (6) because the topic is new...
    check 6 notin view.rows                 # ...but Sport (2) is too much lower than Politik to be preferred
    var board2 = board
    board2[1].score = 2                  # Technik now clearly less important: no variety bonus can save it
    check 1 notin selectView(board2, AllTab, 24 * 3600, 3).rows
  test "no AI scores: topics still alternate":
    var board: seq[Headline]
    for i in 0 ..< 4:
      var articleA = hl("a" & $i, "a" & $i, 0, 1 + i, "Politik"); articleA.feedUrl = "fa" & $i; board.add(articleA)
    var techStory = hl("t", "t", 0, 6, "Technik"); techStory.feedUrl = "ft"; board.add(techStory)
    let view = selectView(board, AllTab, 24 * 3600, 2)
    check 4 in view.rows                    # the older Technik article makes it in next to the newest Politik ones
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
    let view = selectView(old4, AllTab, week, 3, minScore = 3)      # 4-2=2 < 3 hidden, 5+1=6 shown
    check view.hidden == 1 and view.hero == 1
    check selectView(@[rated("x", 10, 1)], AllTab, week, 3).info[0].effScore == 10   # clamped
  test "hero: hours-old story yields to a fresh one of similar score; clearly higher / timeless stays":
    proc rated(title: string, score, ageH: int): Headline =
      result = hl(title, title, score, ageH)
      result.aiDone = true
      result.feedUrl = title
    let week = 7 * 24 * 3600
    var board = @[rated("alt9", 9, 11), rated("frisch8", 8, 0)]   # 9 - 1.25 = 7.75 vs 8 + 1 (fresh bonus)
    check selectView(board, AllTab, week, 3).hero == 1
    board = @[rated("alt10", 10, 11), rated("frisch8", 7, 0)]     # 10 - 1.25 = 8.75 vs 8
    check selectView(board, AllTab, week, 3).hero == 0
    board = @[rated("alt9", 9, 11), rated("frisch8", 7, 0)]       # 9 - 1.25 = 7.75 vs 8 : fresh wins
    check selectView(board, AllTab, week, 3).hero == 1
    board[0].timeless = true                                      # no age penalty: 9 vs 8
    check selectView(board, AllTab, week, 3).hero == 0
    board[0].timeless = false
    check selectView(board, AllTab, week, 3, heroAgePenalty = 0.0).hero == 0        # penalty off: 9 vs 8
    check selectView(board, AllTab, week, 3, heroAgePenalty = 1.0).hero == 1        # strong penalty
    check parseSettings("{}").heroAgePenaltyPct == 25
    check parseSettings("""{"heroAgePenaltyPct": 500}""").heroAgePenaltyPct == 100  # clamped
    check parseSettings("""{"heroAgePenaltyPct": 40}""").heroAgePenaltyPct == 40
  test "sticky hero: stays during the hold time unless another story reaches the break score":
    proc rated(title: string, score, ageH: int): Headline =
      result = hl(title, title, score, ageH)
      result.aiDone = true
      result.feedUrl = title
    let week = 7 * 24 * 3600
    let hold = 3 * 3600
    let now = getTime()
    let pinned = HeroLock(key: "a", since: now - initDuration(hours = 1))
    let expired = HeroLock(key: "a", since: now - initDuration(hours = 4))
    let ratedStory = rated("a", 6, 2)                                  # effective 7 (fresh bonus)
    check headlineKey(ratedStory) == "a"
    let slightlyBetter = @[ratedStory, rated("b", 7, 1)]               # effective 8
    check selectView(slightlyBetter, AllTab, week, 3, now).hero == 1                       # no lock: flips
    check selectView(slightlyBetter, AllTab, week, 3, now, lock = pinned, holdSeconds = hold).hero == 0
    check selectView(slightlyBetter, AllTab, week, 3, now, lock = pinned, holdSeconds = hold).heroKey == "a"
    check selectView(slightlyBetter, AllTab, week, 3, now, lock = expired, holdSeconds = hold).hero == 1
    check selectView(slightlyBetter, AllTab, week, 3, now, lock = pinned, holdSeconds = 0).hero == 1   # off
    let breaking = @[ratedStory, rated("c", 9, 1)]                     # effective 10 = break score
    check selectView(breaking, AllTab, week, 3, now, lock = pinned, holdSeconds = hold).hero == 1
    let bothTop = @[rated("a", 9, 2), rated("c", 9, 1)]       # 10 vs 10: no flicker
    check selectView(bothTop, AllTab, week, 3, now, lock = pinned, holdSeconds = hold).hero == 0
    # the pinned story is gone from the view (hidden by minScore / other tab): lock is ignored
    check selectView(slightlyBetter, AllTab, week, 3, now, minScore = 8, lock = pinned, holdSeconds = hold).hero == 1
    check selectView(slightlyBetter, AllTab, 3600, 3, now, lock = pinned, holdSeconds = hold).hero == 1   # too old for hero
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
    let known = @[AiItem(id: 1001, source: "Zeit", age: "2 h ago", title: "Bekannte Meldung")]
    let reasoningOff = parseJson(buildRequestBody(items, cats, "m", "", ClickStats(), known, false))
    let props = reasoningOff["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]
    check props["properties"].hasKey("r") and props["properties"].hasKey("h")
    check not props["properties"].hasKey("w")
    check "w" notin props["required"].getElems().mapIt(it.getStr())
    let user = reasoningOff["messages"][1]["content"].getStr()
    check "1001|S2|2 h ago|Bekannte Meldung" in user and "New:" in user
    check "Sources: S1=Src, S2=Zeit" in user
    check "story_ref" in reasoningOff["messages"][0]["content"].getStr()
    check "reasoning" notin reasoningOff["messages"][0]["content"].getStr()
    let reasoningOn = parseJson(buildRequestBody(items, cats, "m", "", ClickStats(), @[], true))
    check reasoningOn["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["properties"].hasKey("w")
    check "reasoning" in reasoningOn["messages"][0]["content"].getStr()
    check "Bereits bekannte" notin reasoningOn["messages"][1]["content"].getStr()

  test "parse: headline, reasoning, story_ref validated":
    let content = $(%*{"items": [
      {"i": 1, "c": "Energie", "s": 8, "u": "a", "r": 1001,
       "h": "Neutrale Ueberschrift", "w": "weil"},
      {"i": 2, "c": "Energie", "s": 5, "u": "b", "r": 77,
       "h": "", "w": ""}]})
    let resp = $(%*{"choices": [{"message": {"content": content}}]})
    let outcome = parseAiResponse(resp, @[1, 2], cats, @[1001])
    check outcome.ok and outcome.ratings[0].storyRef == 1001 and outcome.ratings[0].headline == "Neutrale Ueberschrift"
    check outcome.ratings[0].reasoning == "weil"
    check outcome.ratings[1].storyRef == 0   # unknown reference is dropped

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
    let view = selectView(board, AllTab, 24 * 3600, 6)
    check 1 notin view.rows and view.hero != 1                    # the member is folded away
    check view.info[0].others == @["B"] and view.info[0].members == 2
    check view.info[0].effScore == 8                           # 6 + one extra source + fresh bonus
    check view.hero == 2 or view.hero == 0                        # tie between Lead(7) and Solo(7): newer story wins
    check view.info[view.hero].effScore == 8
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
    var view = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check view.info[0].others.len == 0 and view.info[0].members == 2    # same publisher: no cross-coverage
    check view.info[0].effScore == 6
    board[2].clusterOf = headlineKey(board[0])
    view = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check view.info[0].others == @["Dritt"] and view.info[0].effScore == 7
    board[3].clusterOf = headlineKey(board[0])
    view = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check view.info[0].others.len == 2 and view.info[0].effScore == 8   # 3 independent publishers: +2

  test "content types: sponsored hidden, roundup capped, breaking/analysis preferred":
    let week = 7 * 24 * 3600
    var board = @[story("Werbung", "ad.de", 9, 10, "sponsored"), story("Rueckblick", "r.de", 9, 10, "roundup"),
                  story("Eilmeldung", "e.de", 5, 10, "breaking"), story("Analyse", "t.de", 5, 10, "analysis"),
                  story("Normal", "n.de", 5, 10, "standard"), story("Alt-unklassifiziert", "u.de", 5, 10, "")]
    let view = selectView(board, AllTab, week, 6)
    check view.hidden == 1 and view.hero != 0 and 0 notin view.rows         # sponsored is gone even with minScore 0
    check selectView(board, AllTab, week, 6, minScore = 0).hidden == 1
    var all = view.rows
    all.add(view.hero)
    var eff: seq[int] = @[0, 0, 0, 0, 0, 0]
    for i in all: eff[i] = view.info[i].effScore
    check eff[1] == RoundupCap                                       # 9 capped to 5
    check eff[2] == 5 + PreferredBonus and eff[3] == 5 + PreferredBonus
    check eff[4] == 5 and eff[5] == 5                                # standard / unclassified untouched
    check view.hero != 1                                                # the capped roundup does not win the hero

  test "content_type: parsed, unknown values become standard, schema enum and prompt definitions":
    let content = $(%*{"items": [
      {"i": 1, "c": "Energie", "s": 5, "u": "a", "r": 1,
       "h": "", "t": false, "k": "roundup"},
      {"i": 2, "c": "Energie", "s": 5, "u": "b", "r": 2,
       "h": "", "t": false, "k": "irgendwas"}]})
    let outcome = parseAiResponse($(%*{"choices": [{"message": {"content": content}}]}), @[1, 2], cats)
    check outcome.ratings[0].contentType == "roundup" and outcome.ratings[1].contentType == "standard"
    let body = parseJson(buildRequestBody(toAiItems(@[hl("T", "l")]), cats, "m"))
    let props = body["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]
    check props["properties"]["k"]["enum"].getElems().mapIt(it.getStr()) == @ContentTypes
    check "k" in props["required"].getElems().mapIt(it.getStr())
    let sys = body["messages"][0]["content"].getStr()
    check "sponsored" in sys and "roundup" in sys and "link dump" in sys and "first report" in sys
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
    let fingerprintA = fingerprint(item("Der Bundestag beschließt Haushalt 2027!", "", "a"))
    let fingerprintB = fingerprint(item("bundestag beschließt: Haushalt 2027", "", "b"))
    let fingerprintC = fingerprint(item("Bundestag beschließt Rentenreform", "", "c"))
    check fingerprintA.titleHash.len > 0 and nearDuplicate(fingerprintA, fingerprintB) and not nearDuplicate(fingerprintA, fingerprintC)
    check fingerprint(item("Eilmeldung Rücktritt", "", "d")).titleHash == ""    # 2 words: too short to hash

  test "jaccard: one edited word stays above 85 %, a different story stays below":
    let fingerprintA = fingerprint(item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor", wire, "a"))
    let edited = fingerprint(item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor",
                                  wire.replace("mehrere tausend", "viele tausend"), "b"))
    let other = fingerprint(item("Handball: Berlin siegt knapp",
                                 "Die Fuechse Berlin haben am Mittwoch ein enges Spiel gegen Kiel gewonnen und die Tabellenspitze erobert.", "c"))
    check jaccard(fingerprintA.shingles, edited.shingles) >= NearDupThreshold and nearDuplicate(fingerprintA, edited)
    check jaccard(fingerprintA.shingles, other.shingles) < 0.2 and not nearDuplicate(fingerprintA, other)
    check jaccard(initHashSet[string](), fingerprintA.shingles) == 0.0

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
    let view = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check view.info[0].members == 3 and view.info[0].others.len == 2

  test "mergeNew in slices with one MergeIndex gives the same board as one call":
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "a", name: "A", enabled: true), FeedDef(url: "b", name: "B", enabled: true)])
    let start = @[item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor", wire, "http://a/1", "a")]
    let now = fromUnix(1_800_000_000)
    let incoming = @[item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor!", wire, "http://b/9", "b"),
                     item("Handball: Berlin siegt knapp", "Die Fuechse Berlin gewannen am Mittwoch gegen Kiel.", "http://b/10", "b"),
                     item("Bundesregierung stellt Eckpunkte fuer Stromnetze vor", wire, "http://a/1", "a"),   # already on the board
                     item("Handball: Berlin siegt knapp", "Die Fuechse Berlin gewannen am Mittwoch gegen Kiel.", "http://a/7", "a"),
                     item("Stromnetze: Eckpunkte der Bundesregierung", wire, "http://a/8", "a")]
    var whole = start
    var wholeSeen = initTable[string, int64]()
    discard mergeNew(whole, incoming, wholeSeen, feeds, now = now)
    var sliced = start
    var slicedSeen = initTable[string, int64]()
    var index = initMergeIndex(sliced)
    for first in countup(0, incoming.high, 2):
      check index.covers(sliced)
      discard mergeNew(sliced, index, incoming[first .. min(first + 1, incoming.high)], slicedSeen, feeds, now = now)
    check sliced == whole and slicedSeen == wholeSeen
    check whole[3].clusterOf == headlineKey(whole[2])   # the copy from the second slice found the first slice's article
    check not index.covers(start)

  test "sharedCount counts the common items either way round":
    let small = toHashSet(["a", "b"])
    let large = toHashSet(["b", "c", "a", "d"])
    check sharedCount(small, large) == 2 and sharedCount(large, small) == 2
    check sharedCount(small, initHashSet[string]()) == 0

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
  test "window opacity: default, saved with the settings, clamped to 30..100":
    check defaultSettings().windowOpacity == DefaultWindowOpacity and DefaultWindowOpacity == 74
    check parseSettings("{}").windowOpacity == 74
    var settings = defaultSettings()
    settings.windowOpacity = 55
    check parseSettings($settingsToJson(settings)).windowOpacity == 55
    check parseSettings("""{"windowOpacity": 5}""").windowOpacity == MinWindowOpacity
    check parseSettings("""{"windowOpacity": 500}""").windowOpacity == 100
    check parseSettings("""{"windowOpacity": "dunkel"}""").windowOpacity == 74
  test "colour scheme: default auto, saved with the settings, unknown values fall back to auto":
    check defaultSettings().theme == "auto" and parseSettings("{}").theme == "auto"
    var settings = defaultSettings()
    for name in ["dark", "light", "auto"]:
      settings.theme = name
      check parseSettings($settingsToJson(settings)).theme == name
    check parseSettings("""{"theme": "sepia"}""").theme == "auto"
    check parseSettings("""{"theme": 3}""").theme == "auto"
  test "feed daemon: local by default, \"never\" / \"remote\" and the external address survive a round trip":
    let defaults = parseSettings("{}")
    check defaults.useDaemon and not defaults.daemonRemote and defaults.daemonUrl == "" and defaults.daemonToken == ""
    check not parseSettings("""{"feedDaemon": "never"}""").useDaemon
    let remote = parseSettings("""{"feedDaemon": "remote", "daemonUrl": "server:8765/", "daemonToken": " abc "}""")
    check remote.daemonRemote and not remote.useDaemon
    check remote.daemonUrl == "http://server:8765" and remote.daemonToken == "abc"
    let again = parseSettings($settingsToJson(remote))
    check again.daemonRemote and again.daemonUrl == remote.daemonUrl and again.daemonToken == "abc"
    check normalizeDaemonUrl("https://h/rpc") == "https://h" and normalizeDaemonUrl("  ") == ""
    check parseSettings("""{"feedDaemon": 5, "daemonUrl": 7}""").daemonUrl == ""
  test "a literal None / null description is no teaser; a real teaser stays":
    check stripPlaceholder("None") == "" and stripPlaceholder(" null ") == "" and stripPlaceholder("N/A") == ""
    check stripPlaceholder("None of the above was expected.") == "None of the above was expected."
    check stripPlaceholder("") == ""
    var board: seq[Headline]
    var seen = initTable[string, int64]()
    var item = hl("Rollerfahrer stirbt", "http://z")
    item.summary = "None"
    item.body = "None"   # content:encoded of the same feed: the hero shows the body when it is longer than the summary
    discard mergeNew(board, @[item], seen, FeedsConfig())
    check board.len == 1 and board[0].summary == "" and board[0].body == ""
    let reloaded = headlineFromJson(toJson(Headline(title: "T", link: "l", summary: "None", body: "None")))
    check reloaded.summary == "" and reloaded.body == ""
  test "mergeNew: ads and empty podcasts are classified locally and skip the AI; paywall text is stripped":
    var board: seq[Headline]
    var seen = initTable[string, int64]()
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "f", name: "F", enabled: true)])
    let advertisement = Headline(title: "Anzeige: Jetzt Vorteil sichern", link: "http://f/1", feedUrl: "f")
    let pod = Headline(title: "Podcast: Folge 3 zur Energiewende", link: "http://f/2", feedUrl: "f", summary: "Kurz.")
    let news = Headline(title: "Kanzler tritt zurück", link: "http://f/3", feedUrl: "f",
                        summary: "Der Kanzler hat seinen Rücktritt erklärt. Lesen Sie weiter mit Abo.")
    discard mergeNew(board, @[advertisement, pod, news], seen, feeds)
    check board.len == 3
    check board[0].contentType == "sponsored" and board[0].aiDone
    check board[1].contentType == "roundup" and board[1].aiDone
    check board[2].aiDone == false and board[2].summary == "Der Kanzler hat seinen Rücktritt erklärt."
    check pendingForAi(board, 10) == @[2]
    let view = selectView(board, AllTab, 7 * 24 * 3600, 6)
    check view.hidden == 1 and 0 notin view.rows and view.hero != 0         # the ad never shows
  test "minTeaserChars is off by default and drops short items (remembering them) when set":
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "f", name: "F", enabled: true)])
    let short = Headline(title: "Nur Titel", link: "http://f/1", feedUrl: "f", summary: "Kurz")
    let long = Headline(title: "Mit Teaser", link: "http://f/2", feedUrl: "f", summary: "x".repeat(120))
    var firstBoard: seq[Headline]; var firstSeen = initTable[string, int64]()
    discard mergeNew(firstBoard, @[short, long], firstSeen, feeds)
    check firstBoard.len == 2
    var secondBoard: seq[Headline]; var secondSeen = initTable[string, int64]()
    discard mergeNew(secondBoard, @[short, long], secondSeen, feeds, minTeaserChars = 100)
    check secondBoard.len == 1 and secondBoard[0].title == "Mit Teaser" and headlineKey(short) in secondSeen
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
    let embeddingBody = parseJson(buildEmbeddingBody(@["a", "b"], "text-embedding-3-small"))
    check embeddingBody["dimensions"].getInt() == EmbeddingDims and embeddingBody["input"].len == 2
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
    let settings = parseSettings("""{"ai": {"embeddings": true, "embeddingModel": "m", "clusterThreshold": 0.9}}""")
    check settings.ai.embeddings and settings.ai.embeddingModel == "m" and settings.ai.clusterThreshold == 0.9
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

suite "token optimisation":
  let cats = @["Energie", "Umwelt"]
  proc rated(title, summary: string, ageH = 3): Headline =
    Headline(title: title, summary: summary, link: title, feedUrl: title, feedTitle: "Q", aiDone: true, score: 6,
             publishedTime: getTime() - initDuration(hours = ageH))

  test "schema: short property names only, w only with reasoning, summary rule in the prompt":
    let items = toAiItems(@[hl("Titel", "l")])
    let reasoningOff = parseJson(buildRequestBody(items, cats, "m"))
    let schemaOff = reasoningOff["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]
    check schemaOff["properties"].len == 8
    check schemaOff["required"].getElems().mapIt(it.getStr()) == @["i", "c", "s", "u", "r", "h", "t", "k"]
    check not schemaOff["properties"].hasKey("importance_score") and not schemaOff["properties"].hasKey("one_line_summary")
    let reasoningOn = parseJson(buildRequestBody(items, cats, "m", reasoning = true))
    check reasoningOn["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["required"].getElems().mapIt(it.getStr()).contains("w")
    let sys = reasoningOff["messages"][0]["content"].getStr()
    check """{"items":[{"i":1,"c":"Category","s":7,"u":"","r":0,"h":"","t":false,"k":"standard"}]}""" in sys   # one-line example + field table explain the short names
    check chr(34) & "s" & chr(34) & ":" & chr(34) & "importance_score" in sys and chr(34) & "u" & chr(34) & ":" & chr(34) & "one_line_summary" in sys
    check "ONLY if s >= " & $SummaryMinScore in sys

  test "short-key answer with empty summaries parses; usage is read":
    let content = $(%*{"items": [
      {"i": 1, "c": "Energie", "s": 8, "u": "Nur bei hohem Score.", "r": 1, "h": "", "t": false, "k": "breaking"},
      {"i": 2, "c": "Energie", "s": 3, "u": "", "r": 2, "h": "", "t": false, "k": "standard"}]})
    let resp = $(%*{"choices": [{"message": {"content": content}}],
                    "usage": {"prompt_tokens": 1500, "completion_tokens": 90, "prompt_tokens_details": {"cached_tokens": 1024}}})
    let outcome = parseAiResponse(resp, @[1, 2], cats)
    check outcome.ok and outcome.ratings[0].summary == "Nur bei hohem Score." and outcome.ratings[1].summary == ""
    check outcome.usage == TokenUsage(promptTokens: 1500, cachedTokens: 1024, completionTokens: 90)
    let bare = parseAiResponse($(%*{"choices": [{"message": {"content": content}}], "usage": {"prompt_tokens": 10, "completion_tokens": 5}}), @[1, 2], cats)
    check bare.usage.cachedTokens == 0 and bare.usage.promptTokens == 10
    check parseAiResponse($(%*{"choices": [{"message": {"content": content}}]}), @[1, 2], cats).usage == TokenUsage()

  test "cache-friendly request: system prompt, schema and the first user lines do not depend on items or time":
    let articleA = parseJson(buildRequestBody(toAiItems(@[hl("Erste Meldung", "a")]), cats, "m", "Energiewende",
                                       ClickStats(), @[], false, dateTime(2026, mOct, 3, 10, 0, 0, zone = local()).toTime()))
    let articleB = parseJson(buildRequestBody(toAiItems(@[hl("Ganz andere Meldung", "b"), hl("Noch eine", "c")]), cats, "m", "Energiewende",
                                       ClickStats(total: 9, categories: @[(name: "Energie", n: 4.0)], sources: @[(name: "Q", n: 4.0)]),
                                       @[AiItem(id: 1001, source: "Z", title: "Bekannt")], false,
                                       dateTime(2026, mOct, 4, 18, 45, 0, zone = local()).toTime()))
    check articleA["messages"][0]["content"] == articleB["messages"][0]["content"]
    check articleA["response_format"] == articleB["response_format"]
    let userMessageA = articleA["messages"][1]["content"].getStr()
    let userMessageB = articleB["messages"][1]["content"].getStr()
    let stable = "Categories: [Energie, Umwelt]" & chr(10) & "Interests: Energiewende" & chr(10)
    check userMessageA.startsWith(stable) and userMessageB.startsWith(stable)
    check userMessageA.find("Time: ") == stable.len                                  # the first changing line follows right after

  test "known context is pruned to stories related to the new articles":
    let board = @[hl("neu", "n"),
                  rated("Bundestag beschliesst Haushalt 2027 nach langer Debatte", "Der Haushalt wurde verabschiedet"),
                  rated("Fuechse Berlin gewinnen Handballspiel gegen Kiel", "Sport"),
                  rated("Neue Studie zur Solarenergie in Deutschland", "Photovoltaik waechst")]
    var fresh = Headline(title: "Haushalt 2027: Bundestag verabschiedet den Etat", summary: "Der Haushalt wurde verabschiedet", link: "x", feedUrl: "x")
    let all = knownContext(board, @[0])
    check all.indices == @[1, 2, 3]                                               # no new items given: everything recent qualifies
    let pruned = knownContext(board, @[0], @[fresh])
    check pruned.indices == @[1] and pruned.items[0].id == KnownIdBase + 1        # only the Bundestag story is related
    check knownContext(board, @[0], @[Headline(title: "Voellig anderes Thema", link: "y", feedUrl: "y")]).indices.len == 0
    # a long list is capped
    var many: seq[Headline] = @[hl("neu", "n")]
    for i in 0 ..< 30: many.add(rated("Bundestag Haushalt Etat Debatte " & $i, "Haushalt Etat Bundestag"))
    check knownContext(many, @[0], @[fresh]).indices.len == MaxKnown
    # no known block is sent when nothing is related
    let body = parseJson(buildRequestBody(toAiItems(@[hl("T", "l")]), cats, "m", known = @[]))
    check "Bereits bekannte" notin body["messages"][1]["content"].getStr()

  test "daily usage counter: add, format, midnight rollover, persistence":
    let noon = dateTime(2026, mOct, 3, 12, 0, 0, zone = local()).toTime()
    let nextDay = noon + initDuration(days = 1)
    var day: UsageDay
    check usageText(day, noon) == ""
    addUsage(day, TokenUsage(promptTokens: 2000, cachedTokens: 1000, completionTokens: 400), now = noon)
    addUsage(day, TokenUsage(promptTokens: 2000, completionTokens: 600), embedTokens = 500, now = noon)
    check day.requests == 2 and day.promptTokens == 4000 and day.cachedTokens == 1000 and day.completionTokens == 1000
    check usageText(day, noon) == "heute 5,5k Tokens (25 % gecacht)"
    check usageText(day, nextDay) == ""                                           # yesterday's numbers are not shown today
    addUsage(day, TokenUsage(promptTokens: 100, completionTokens: 50), now = nextDay)
    check day.requests == 1 and day.promptTokens == 100 and day.date != ""       # rolled over
    check formatTokens(999) == "999" and formatTokens(1000) == "1,0k" and formatTokens(12345) == "12,3k"
    let path = getTempDir() / "newsboard_usage_test.json"
    saveUsage(day, path)
    check loadUsage(path) == day
    removeFile(path)
    check loadUsage(path) == UsageDay()

suite "signals":
  proc rated(title: string, score, ageH: int, feedUrl: string): Headline =
    result = hl(title, title, score, ageH)
    result.aiDone = true
    result.feedUrl = feedUrl
  test "breaking only at the top effective score, only for rated stories":
    let week = 7 * 24 * 3600
    let board = @[rated("a", 9, 2, "http://one.de/rss"), rated("b", 5, 12, "http://two.de/rss"), hl("raw", "r", 0, 1), rated("c", 8, 2, "http://three.de/rss")]
    let view = selectView(board, AllTab, week, 3)
    check isBreaking(board[0], view.info[0])          # 9 + fresh bonus = 10
    check not isBreaking(board[3], view.info[3])      # 8 + fresh bonus = 9: strong, but not breaking
    check isBreaking(board[2], ClusterInfo(effScore: HeuristicMaxScore))   # unrated (no AI): the heuristic maximum counts
    check not isBreaking(board[2], ClusterInfo(effScore: HeuristicMaxScore - 1))
    check not isBreaking(board[1], ClusterInfo(effScore: BreakingScore - 1, members: 1))
  test "sourceIdx lists one article per other publisher, parallel to others":
    let week = 7 * 24 * 3600
    var board = @[rated("lead", 7, 2, "http://one.de/rss"), rated("copy1", 5, 2, "http://two.de/rss"),
                  rated("copy2", 5, 2, "http://www.two.de/other"), rated("copy3", 5, 2, "http://three.de/rss")]
    for i in 1 .. 3: board[i].clusterOf = headlineKey(board[0])
    let view = selectView(board, AllTab, week, 3)
    let info = view.info[view.hero]
    check info.pubs.len == 3 and info.others.len == 2 and info.sourceIdx.len == 2
    check info.sourceIdx == @[1, 3]                # copy2 shares a publisher with copy1
  test "leadScores holds every shown lead, unrated ones under their own trend key":
    let board = @[rated("a", 6, 2, "f1"), hl("raw", "r", 0, 1), rated("c", 3, 30, "f3")]
    let view = selectView(board, AllTab, 7 * 24 * 3600, 3)
    check view.leadScores.len == 3
    check view.leadScores.anyIt(it.key == "u:" & headlineKey(board[1]))
    check (key: headlineKey(board[0]), score: view.info[view.hero].effScore) in view.leadScores
  test "trend: rising needs a drop-free climb of MinRise within the window":
    let now = getTime()
    var history: ScoreHistory
    recordScores(history, @[(key: "a", score: 5)], now - initDuration(hours = 2))
    check not isRising(history, "a", 5, now)
    check not isRising(history, "a", 6, now)       # +1 is not enough
    check isRising(history, "a", 7, now)
    check not isRising(history, "unknown", 9, now)
    check not isRising(history, "a", 7, now + initDuration(hours = 2))   # sample left the 3 h window
  test "trend: samples only on change or after the gap, old stories are forgotten":
    let now = getTime()
    var history: ScoreHistory
    recordScores(history, @[(key: "a", score: 5)], now)
    recordScores(history, @[(key: "a", score: 5)], now + initDuration(minutes = 5))
    check history["a"].len == 1
    recordScores(history, @[(key: "a", score: 6)], now + initDuration(minutes = 6))
    check history["a"].len == 2
    recordScores(history, @[(key: "b", score: 4)], now + initDuration(hours = 13))
    check not history.hasKey("a") and history.hasKey("b")
  test "trend: json round trip, garbage tolerated":
    var history: ScoreHistory
    recordScores(history, @[(key: "k", score: 4)], fromUnix(1_700_000_000))
    let restored = parseTrend($(%*{"k": [[1_700_000_000, 4]], "bad": "x", "worse": [[1]]}))
    check restored["k"] == history["k"] and not restored.hasKey("bad") and not restored.hasKey("worse")
    check parseTrend("not json").len == 0

suite "fallback scoring":
  proc item(title, feedUrl: string, ageH = 1): Headline =
    result = hl(title, title, 0, ageH)
    result.feedUrl = feedUrl
  test "heuristicScore: more publishers and a longer title raise it, age lowers it, bounded 1..7":
    let hour = 3600'i64
    check heuristicScore(1, hour) == 4
    check heuristicScore(2, hour) > heuristicScore(1, hour)
    check heuristicScore(10, hour, titleChars = 120) == HeuristicMaxScore
    check heuristicScore(1, hour, titleChars = 110) > heuristicScore(1, hour)   # informative headline
    check heuristicScore(1, hour, titleChars = 20) < heuristicScore(1, hour)    # gloss, teaser
    check heuristicScore(1, hour, titleChars = 500) == heuristicScore(1, hour, titleChars = MaxTitleCharsCounted)
    check heuristicScore(1, 24 * hour) < heuristicScore(1, hour)
    check heuristicScore(1, 400 * hour) == 1
    check heuristicScore(1, -hour) == 4          # a clock skew counts as fresh
    check heuristicScore(0, hour) == heuristicScore(1, hour)
  test "countMentions: distinct publishers on the same story within 24 h":
    var board = @[item("Bundestag beschliesst neues Energiegesetz fuer Haushalte", "http://a.de/rss"),
                  item("Neues Energiegesetz fuer Haushalte vom Bundestag beschlossen", "http://b.de/rss"),
                  item("Energiegesetz fuer Haushalte: Bundestag beschliesst Reform", "http://www.b.de/other"),   # same publisher as b
                  item("Heimatverein feiert fuenfzigjaehriges Bestehen mit Fest", "http://c.de/rss"),
                  item("Bundestag beschliesst neues Energiegesetz fuer Haushalte", "http://d.de/rss", 40)]       # too old
    countMentions(board)
    check board[0].mentions == 2 and board[1].mentions == 2 and board[2].mentions == 2
    check board[3].mentions == 1 and board[4].mentions == 1
  test "unrated: a story covered by several publishers beats a newer single report; AI top rating beats any fallback":
    let week = 7 * 24 * 3600
    var board = @[item("Einzelmeldung ueber lokales Strassenfest am Marktplatz", "http://x.de/rss", 1),
                  item("Bundestag beschliesst neues Energiegesetz fuer Haushalte", "http://a.de/rss", 3),
                  item("Neues Energiegesetz fuer Haushalte vom Bundestag beschlossen", "http://b.de/rss", 3),
                  item("Energiegesetz Haushalte Bundestag beschliesst Reform heute", "http://c.de/rss", 3)]
    countMentions(board)
    let view = selectView(board, AllTab, week, 3)
    check board[view.hero].title.startsWith("Bundestag") or board[view.hero].title.startsWith("Neues") or board[view.hero].title.startsWith("Energie")
    check view.info[view.hero].effScore > heuristicScore(1, 3600)
    var rated = board
    rated.add(hl("KI top", "top", 8, 1))
    rated[^1].aiDone = true
    check rated[selectView(rated, AllTab, week, 3).hero].title == "KI top"

suite "json guardrails":
  let cats = @["Energie"]
  proc wrap(content: string): string = $(%*{"choices": [{"message": {"content": content}}]})
  const full = """{"items":[{"i":1,"c":"Energie","s":7,"u":"","r":0,"h":"","t":false,"k":"standard"},""" &
               """{"i":2,"c":"Energie","s":4,"u":"","r":0,"h":"","t":false,"k":"standard"}]}"""
  test "markdown fence and surrounding prose are stripped":
    check parseAiResponse(wrap("```json\n" & full & "\n```"), @[1, 2], cats).ratings.len == 2
    check parseAiResponse(wrap("Hier das Ergebnis: " & full & " Viel Erfolg!"), @[1, 2], cats).ratings.len == 2
    check unwrapJson("no json here") == "no json here"
  test "truncated answer keeps the complete items":
    let cut = full[0 ..< full.len - 25]            # second item is cut off mid-object
    let outcome = parseAiResponse(wrap(cut), @[1, 2], cats)
    check outcome.ok and outcome.ratings.len == 1 and outcome.ratings[0].id == 1 and outcome.ratings[0].score == 7
    check not parseAiResponse(wrap("""{"items":[{"i":1,"c":"Ene"""), @[1], cats).ok   # nothing complete
  test "braces and escaped quotes inside strings do not confuse the salvage":
    let tricky = "{\"items\":[{\"i\":1,\"c\":\"Energie\",\"s\":6,\"u\":\"mit } und \\\"Klammer\\\" {\",\"r\":0,\"h\":\"\",\"t\":false,\"k\":\"standard\"},{\"i\":2,\"c\":\"Ene"
    let outcome = parseAiResponse(wrap(tricky), @[1, 2], cats)
    check outcome.ratings.len == 1 and outcome.ratings[0].summary == "mit } und \"Klammer\" {"
  test "schema: entries without integer id or numeric score are dropped, float scores rounded":
    let outcome = parseAiResponse(wrap("""{"items":[{"i":"1","s":5},{"i":1},{"i":2,"s":7.6,"c":"Energie"}]}"""), @[1, 2], cats)
    check outcome.ratings.len == 1 and outcome.ratings[0].id == 2 and outcome.ratings[0].score == 8

suite "hero text":
  const rss = """<?xml version="1.0"?><rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel>
    <title>T</title><link>http://x</link><description>d</description>
    <item><title>A</title><link>http://x/a</link><description>Kurzer Teaser</description>
      <content:encoded><![CDATA[<p>Langer <b>Volltext</b> mit Absaetzen.</p><p>Zweiter Absatz.</p>]]></content:encoded></item>
    <item><title>B</title><link>http://x/b</link><description>Nur Teaser</description></item></channel></rss>"""
  const atom = """<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><id>i</id><title>T</title><updated>2026-01-01T00:00:00Z</updated>
    <entry><id>1</id><title>A</title><link href="http://x/a"/><updated>2026-01-01T00:00:00Z</updated><summary>Teaser</summary>
      <content type="html">&lt;p&gt;Atom &lt;i&gt;Volltext&lt;/i&gt;&lt;/p&gt;</content></entry></feed>"""
  test "RSS content:encoded and Atom content become plain-text body; missing node gives empty body":
    let items = parseFeedBody(rss, 10, 0).items
    check items.len == 2
    for item in items:
      if item.title == "A": check item.body.contains("Langer Volltext mit Absaetzen.") and '<' notin item.body
      else: check item.body == "" and item.summary == "Nur Teaser"
    let atomItems = parseFeedBody(atom, 10, 0).items
    check atomItems.len == 1 and atomItems[0].body == "Atom Volltext" and atomItems[0].summary == "Teaser"
  test "body is capped on a UTF-8 boundary":
    let long = "<?xml version=\"1.0\"?><rss version=\"2.0\" xmlns:content=\"c\"><channel><title>T</title><link>l</link><description>d</description>" &
               "<item><title>A</title><content:encoded>" & "ä".repeat(2000) & "</content:encoded></item></channel></rss>"
    let body = parseFeedBody(long, 10, 0).items[0].body
    check body.len <= MaxBodyBytes and body.len > MaxBodyBytes - 4 and body.len mod 2 == 0
  test "body survives the article cache; old cache without it loads":
    var h = hl("A", "http://a")
    h.body = "Volltext"
    check headlineFromJson(toJson(h)).body == "Volltext"
    check headlineFromJson(%*{"title": "alt"}).body == ""
  test "mergeNew strips paywall calls from the body":
    var board: seq[Headline]
    var seen = initTable[string, int64]()
    var h = hl("A", "http://a")
    h.body = "Erster Satz. Lesen Sie weiter mit Abo. Dritter Satz."
    discard mergeNew(board, @[h], seen, FeedsConfig(feeds: @[FeedDef(url: "f", enabled: true)]))
    check board[0].body == "Erster Satz. Dritter Satz."
  test "heroText prefers a body that adds to the teaser, then the AI line, then the teaser":
    var h = hl("A", "http://a")
    h.summary = "Teaser"
    check heroText(h) == "Teaser"
    h.aiSummary = "KI-Zeile"
    check heroText(h) == "KI-Zeile"
    h.body = "Teaser"                   # not longer than the teaser: no gain
    check heroText(h) == "KI-Zeile"
    h.body = "Teaser und deutlich mehr Inhalt"
    check heroText(h) == h.body
  test "feedBias: a feed's weight lifts or lowers its stories, within 1..10":
    var board = @[hl("Story A", "1", 5, 1), hl("Story B", "2", 5, 1)]
    for index in 0 .. 1: board[index].aiDone = true
    board[0].feedUrl = "fa"; board[1].feedUrl = "fb"
    check selectView(board, AllTab, 24 * 3600, 3).hero == 0
    let lifted = selectView(board, AllTab, 24 * 3600, 3, feedBias = {"fb": 2}.toTable)
    check lifted.hero == 1 and lifted.info[1].effScore == lifted.info[0].effScore + 2
    board[0].score = 10
    check selectView(board, AllTab, 24 * 3600, 3, feedBias = {"fa": 2}.toTable).info[0].effScore == 10   # clamped
    board[1].score = 1
    check selectView(board, AllTab, 24 * 3600, 3, feedBias = {"fb": -2}.toTable).info[1].effScore >= 1
  test "localSummary: first sentence of a long teaser, abbreviations do not end it, short teasers stay as they are":
    var h = hl("A", "http://a")
    h.summary = "Kurzer Teaser. Zweiter Satz."
    check localSummary(h) == ""                                  # fits as it is
    h.summary = "Dr. Müller sagte z. B. am Montag, die Lage sei ernst. " & "Weitere Details folgen später im Verlauf des Tages, wenn alle Zahlen vorliegen und geprüft wurden, hieß es."
    check localSummary(h) == "Dr. Müller sagte z. B. am Montag, die Lage sei ernst."
    h.summary = "Ein sehr langer Satz ohne Ende " & "wort ".repeat(40)
    let cut = localSummary(h, 60)
    check cut.len <= 63 and cut.endsWith("...") and cut.startsWith("Ein sehr langer Satz")
    h.summary = ""; h.body = "Aus dem Volltext. " & "x".repeat(200)
    check localSummary(h) == "Aus dem Volltext."
    h.body = ""
    check localSummary(h) == ""
  test "heroText and tooltipText shorten a long unrated teaser to its first sentence":
    var h = hl("A", "http://a")
    h.summary = "Erster Satz der Meldung. " & "Und danach kommt viel Text. ".repeat(30)
    check heroText(h) == "Erster Satz der Meldung."
    check tooltipText(h) == "Erster Satz der Meldung."
    h.aiSummary = "KI-Zeile"
    check tooltipText(h) == "KI-Zeile"

suite "hero image":
  test "imageUrl survives the article cache; old cache without it loads":
    var h = hl("A", "http://a")
    h.imageUrl = "http://h/a.jpg"
    check headlineFromJson(toJson(h)).imageUrl == "http://h/a.jpg"
    check headlineFromJson(%*{"title": "alt"}).imageUrl == ""
  test "looksLikeImage checks magic bytes; cache path is stable per url":
    check looksLikeImage("\xFF\xD8\xFF\xE0" & "x".repeat(20)) and looksLikeImage("\x89PNG\r\n\x1a\n" & "x".repeat(20))
    check not looksLikeImage("<html>" & "x".repeat(20)) and not looksLikeImage("short")
    check imageCachePath("http://h/a.jpg") == imageCachePath("http://h/a.jpg")
    check imageCachePath("http://h/a.jpg") != imageCachePath("http://h/b.jpg")

suite "reader feedback":
  proc wrap(content: string): string = $(%*{"choices": [{"message": {"content": content}}], "usage": {"prompt_tokens": 40, "completion_tokens": 9}})
  test "recordSignal: newest first, one signal per story, a later one replaces it":
    var signals: seq[SignalEntry]
    let articleA = hl("A", "http://a")
    let articleB = hl("B", "http://b")
    recordSignal(signals, articleA, skDismiss)
    recordSignal(signals, articleB, skSave)
    check signals.len == 2 and signals[0].title == "B"
    recordSignal(signals, articleA, skSave)                         # changed his mind
    check signals.len == 2 and signals[0].kind == skSave and signals[0].title == "A"
    check dismissedKeys(signals).len == 0
    recordSignal(signals, articleB, skDismiss)
    check dismissedKeys(signals) == toHashSet([headlineKey(articleB)])
    check signalTitles(signals, skSave, 5) == @["A"] and signalTitles(signals, skDismiss, 5) == @["B"]
  test "signals and topics survive a round trip; garbage tolerated":
    let path = getTempDir() / "nb_signals_test.json"
    defer: removeFile(path)
    var signals: seq[SignalEntry]
    recordSignal(signals, hl("A", "http://a"), skSave)
    saveSignals(signals, path)
    check loadSignals(path) == signals
    writeFile(path, "not json")
    check loadSignals(path).len == 0
    let topicsPath = getTempDir() / "nb_topics_test.json"
    defer: removeFile(topicsPath)
    saveTopics(TopicHints(boost: @["Rust", "Linux"], suppress: @["Promi-News"], updatedAt: 42, pending: 3), topicsPath)
    check loadTopics(topicsPath) == TopicHints(boost: @["Rust", "Linux"], suppress: @["Promi-News"], updatedAt: 42, pending: 3)
    check "user_interests" in readFile(topicsPath) and "boost_topics" in readFile(topicsPath)
    check loadTopics(getTempDir() / "nb_missing.json") == TopicHints()
  test "dismissed stories vanish from hero and rows":
    let board = @[hl("Top", "http://t", 9, 1), hl("Zwei", "http://z", 5, 2), hl("Drei", "http://d", 3, 3)]
    let week = 7 * 24 * 3600
    check selectView(board, AllTab, week, 3).hero == 0
    let view = selectView(board, AllTab, week, 3, dismissed = toHashSet([headlineKey(board[0])]))
    check view.hero == 1 and 0 notin view.rows
    check selectView(board, AllTab, week, 3, dismissed = toHashSet([headlineKey(board[0]), headlineKey(board[1]), headlineKey(board[2])])).hero == -1
  test "cleanTopics: single line, trimmed, unique, capped, never in both lists":
    check cleanTopics(@["  Rust ", "rust", "Linux\nKernel", "", "x".repeat(100)]) == @["Rust", "Linux Kernel", "x".repeat(MaxTopicChars)] or
          cleanTopics(@["  Rust ", "rust", "Linux\nKernel", ""]) == @["Rust", "Linux Kernel"]
    check cleanTopics(@["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"]).len == MaxTopics
    check cleanTopics(@["Rust", "Fussball"], exclude = @["rust"]) == @["Fussball"]
  test "parseTopicsResponse: lists, fence, usage; failures":
    let json = """{"boost_topics":["Rust","Linux Kernel"],"suppress_topics":["Promi-News","rust"]}"""
    let o = parseTopicsResponse(wrap("```json\n" & json & "\n```"))
    check o.ok and o.hints.boost == @["Rust", "Linux Kernel"] and o.hints.suppress == @["Promi-News"]
    check o.usage.promptTokens == 40
    check not parseTopicsResponse(wrap("""{"boost_topics":[],"suppress_topics":[]}""")).ok
    check not parseTopicsResponse(wrap("nonsense")).ok
    check not parseTopicsResponse("""{"error":{"message":"bad key"}}""").ok
  test "topicsDue needs enough new signals and a gap since the last run":
    let now = getTime()
    check not topicsDue(TopicHints(pending: MinPendingSignals - 1), now)
    check topicsDue(TopicHints(pending: MinPendingSignals), now)                       # never distilled
    check not topicsDue(TopicHints(pending: 20, updatedAt: now.toUnix() - 3600), now)  # too soon
    check topicsDue(TopicHints(pending: 20, updatedAt: now.toUnix() - MinDistillGapSeconds - 1), now)
  test "topics request carries titles and previous lists; rating prompt carries the hints":
    let body = parseJson(buildTopicsRequest(@["Rust 2.0 erscheint"], @["Transfer-Gerücht"], TopicHints(boost: @["Linux"]), "m"))
    let user = body["messages"][1]["content"].getStr()
    check "Rust 2.0 erscheint" in user and "Transfer-Gerücht" in user and "Boost: [Linux] Suppress: []" in user
    check body["response_format"]["json_schema"]["strict"].getBool()
    let cats = @["Energie"]
    let items = toAiItems(@[hl("T", "l")])
    let withHints = buildRequestBody(items, cats, "m", topics = TopicHints(boost: @["Rust"], suppress: @["Krypto"]))
    check "Boost: [Rust] Suppress: [Krypto]" in withHints
    let without = buildRequestBody(items, cats, "m")
    check "Boost: [" notin without and "Suppress: [" notin without

suite "auto categories":
  proc art(category: string, ageH = 1, title = "t"): Headline =
    result = hl(title & category & $ageH, "l" & category & $ageH & title, 5, ageH, category)
  test "cleanCategory: single line, clipped, empty -> Sonstiges, aligned to a known spelling":
    check cleanCategory("  Künstliche \n Intelligenz ") == "Künstliche Intelligenz"
    check cleanCategory("") == FallbackCategory and cleanCategory("  \n ") == FallbackCategory
    check cleanCategory("x".repeat(80)).len <= MaxCategoryChars
    check cleanCategory("umwelt", @["Energie", "Umwelt"]) == "Umwelt"
    check cleanCategory("Verkehr", @["Energie"]) == "Verkehr"
  test "parseAiResponse takes the AI's new categories":
    let resp = $(%*{"choices": [{"message": {"content": $(%*{"items": [{"i": 1, "c": "Gesundheit", "s": 5, "u": ""}]})}}]})
    check parseAiResponse(resp, @[1], @["Energie"]).ratings[0].category == "Gesundheit"
  test "updateTabs: preferred first and always there, the AI fills the free places":
    let now = getTime()
    var board: seq[Headline]
    for i in 0 ..< 3: board.add(art("Gesundheit", i + 1))
    for i in 0 ..< 2: board.add(art("Verkehr", i + 1))
    board.add(art("Einzeln", 1))                       # one article is not enough
    board.add(art("Alt", 60)); board.add(art("Alt", 61))   # outside the 48 h window
    let tabs = updateTabs(@["Politik", "Energie"], @[], board, now)
    check tabs == @["Politik", "Energie", "Gesundheit", "Verkehr"]
    check updateTabs(@[], @[], @[], now).len == 0
    check "Gesundheit" notin updateTabs(@["Gesundheit"], @[], board, now)[1 .. ^1]   # no duplicate of a preferred one
  test "updateTabs: cap at MaxTabs, stable order, empty tabs vanish, preferred spelling wins":
    let now = getTime()
    var board: seq[Headline]
    for name in ["A1", "B2", "C3", "D4", "E5", "F6", "G7", "H8", "I9", "J0"]:
      for i in 0 ..< 3: board.add(art(name, i + 1))
    check updateTabs(@["X"], @[], board, now).len == MaxTabs
    check updateTabs(@[], @[], board, now).len == MaxTabs
    # previous order is kept, a category without recent articles drops out
    let order = @["J0", "Zombie", "A1"]
    let tabs = updateTabs(@[], order, board, now)
    check tabs[0] == "J0" and tabs[1] == "A1" and "Zombie" notin tabs
    # one article of "umwelt" in the board, the reader prefers "Umwelt": one tab, preferred spelling
    var small = @[art("umwelt", 1), art("umwelt", 2)]
    check updateTabs(@["Umwelt"], @[], small, now) == @["Umwelt"]
    check automaticTabs(@["Umwelt", "Gesundheit"], @["umwelt"]) == @["Gesundheit"]
  test "updateTabs: folded copies and ads make no tab (the tab would stay empty)":
    let now = getTime()
    var board = @[art("Politik", 1), art("Palmer", 1), art("Palmer", 2), art("Werbung", 1), art("Werbung", 2)]
    board[1].clusterOf = headlineKey(board[0]); board[2].clusterOf = headlineKey(board[0])
    board[3].contentType = "sponsored"; board[4].contentType = "sponsored"
    check updateTabs(@[], @["Palmer"], board, now).len == 0
    board[2].clusterOf = "gone"   # its lead left the board: it is a story of its own again
    check updateTabs(@[], @["Palmer"], board, now) == @["Palmer"]
  test "updateTabs: hidden (dismissed, excluded) stories make no tab, nor do their copies":
    let now = getTime()
    var board = @[art("Palmer", 1), art("Palmer", 2), art("Politik", 1)]
    board[1].clusterOf = headlineKey(board[0])
    let hiddenKey = headlineKey(board[0])
    proc hidden(headline: Headline): bool = headlineKey(headline) == hiddenKey
    check updateTabs(@[], @["Palmer", "Politik"], board, now) == @["Palmer", "Politik"]
    check updateTabs(@[], @["Palmer", "Politik"], board, now, hidden) == @["Politik"]
  test "tabs survive a restart (categories.json)":
    let path = getTempDir() / "nb_categories_test.json"
    defer: removeFile(path)
    saveTabs(@["Gesundheit", "Verkehr"], path)
    check loadTabs(path) == @["Gesundheit", "Verkehr"]
    writeFile(path, "garbage")
    check loadTabs(path).len == 0 and loadTabs(getTempDir() / "nb_no_such.json").len == 0
  test "preferred categories: cleaned up, saved with the settings, +1 score in the view":
    check normalizeCategories(@[" Politik ", "politik", "", "Alle", "Sonstiges", "KI\n Forschung"]) == @["Politik", "KI Forschung"]
    check normalizeCategories(@["a", "b", "c", "d", "e", "f", "g", "h", "i", "j"]).len == MaxTabs
    # a long feed category: cut at a whole word, no dangling "in", so it meets the short form
    check normalizeCategories(@["Polizei und Feuerwehr in Bayern"]) == @["Polizei und Feuerwehr"]
    check normalizeCategories(@["Wirtschaft und Finanzen in Österreich"]) == @["Wirtschaft und Finanzen"]
    check clipCategory("Donaudampfschifffahrtsgesellschaftsöäü").len <= MaxCategoryChars
    check clipCategory("ääääääääääääääääääääää").validateUtf8() == -1   # never half a character
    check clipCategory("Politik") == "Politik"
    var settings = defaultSettings()
    settings.ai.preferredCategories = @["Politik", "Energie"]
    check parseSettings($settingsToJson(settings)).ai.preferredCategories == @["Politik", "Energie"]
    check defaultSettings().ai.preferredCategories.len == 0
    var board = @[hl("Neutral", "a", 5, 20, "Sport"), hl("Bevorzugt", "b", 5, 20, "politik")]
    for h in board.mitems:
      h.aiDone = true
      h.feedUrl = h.title
    let view = selectView(board, AllTab, 7 * 24 * 3600, 3, preferred = @["Politik"])
    check view.info[1].effScore == view.info[0].effScore + PreferredCategoryBonus
    check selectView(board, "POLITIK", 7 * 24 * 3600, 3).hero == 1             # tabs match case-insensitively
    let typical = "x".repeat(TypicalTitleChars - 1)                              # without the AI the wish counts too
    board = @[hl("N" & typical, "a", 0, 1, "Sport"), hl("B" & typical, "b", 0, 1, "politik")]
    for h in board.mitems: h.feedUrl = h.title
    let unrated = selectView(board, AllTab, 7 * 24 * 3600, 3, preferred = @["Politik"], avoided = @["Sport"])
    check unrated.info[1].effScore == unrated.info[0].effScore + PreferredCategoryBonus + AvoidedCategoryPenalty
  test "feedCategory: the first usable <category> of the feed, top level of a path":
    check feedCategory(@[]) == ""
    check feedCategory(@["", " Sonstiges ", " Politik "]) == "Politik"
    check feedCategory(@["Politik/Ausland", "Welt"]) == "Politik"
    check feedCategory(@["News > Welt"]) == "News"
    check feedCategory(@["Alle"]) == ""
  test "avoided categories: saved with the settings, -1 score in the view, named in the prompt":
    var settings = defaultSettings()
    settings.ai.avoidedCategories = @["Sport", "Boulevard"]
    check parseSettings($settingsToJson(settings)).ai.avoidedCategories == @["Sport", "Boulevard"]
    check defaultSettings().ai.avoidedCategories.len == 0
    var board = @[hl("Neutral", "a", 5, 20, "Politik"), hl("Weniger", "b", 5, 20, "sport")]
    for h in board.mitems:
      h.aiDone = true
      h.feedUrl = h.title
    let view = selectView(board, AllTab, 7 * 24 * 3600, 3, avoided = @["Sport"])
    check view.info[1].effScore == view.info[0].effScore - AvoidedCategoryPenalty
    let body = parseJson(buildRequestBody(toAiItems(@[hl("T", "l")]), @["Politik"], "m", avoided = @["Sport"]))
    check "Avoid: [Sport]" in body["messages"][1]["content"].getStr()
    check "Avoid:" notin parseJson(buildRequestBody(toAiItems(@[hl("T", "l")]), @["Politik"], "m"))["messages"][1]["content"].getStr()
  test "excluded terms: category or title word, word start only, hidden in the view and kept from the AI":
    var settings = defaultSettings()
    check defaultSettings().ai.excludedTerms == @["Sport", "Sports", "Fußball", "Soccer"]            # built-in default
    check parseSettings("{}").ai.excludedTerms == @["Sport", "Sports", "Fußball", "Soccer"]          # a settings.json without the key keeps it
    settings.ai.excludedTerms = @["Politik", "Wetter"]
    check parseSettings($settingsToJson(settings)).ai.excludedTerms == @["Politik", "Wetter"]
    settings.ai.excludedTerms = @[]
    check parseSettings($settingsToJson(settings)).ai.excludedTerms.len == 0     # the reader cleared the list: it stays empty
    check normalizeTerms(@[" Sport ", "sport", "", "Fuß  ball"]) == @["Sport", "Fuß ball"]
    check isExcluded(hl("Wetter heute", "a", 5, 20, "sport"), @["Sport"])                  # category, case-insensitive
    check isExcluded(hl("Fußball-EM: Deutschland gewinnt", "a", 5, 20, "Politik"), @["Fußball"])
    check isExcluded(hl("Der „Fußball“ ruft", "a", 5, 20, "Politik"), @["fußball"])         # quotes are a boundary
    check isExcluded(hl("Sportler des Jahres gewählt", "a", 5, 20, "Politik"), @["Sport"])  # the word may continue
    check not isExcluded(hl("Transport-Streik legt Bahn lahm", "a", 5, 20, "Politik"), @["Sport"])
    check not isExcluded(hl("KI im Alltag", "a", 5, 20, "Politik"), @["KI"])               # too short for a title match
    check isExcluded(hl("Alltag", "a", 5, 20, "KI"), @["KI"])                                # ... but fine as a category
    check not isExcluded(hl("Sport", "a", 5, 20, "Sport"), @[])
    var board = @[hl("Wahl", "a", 5, 20, "Politik"), hl("Bundesliga: Spieltag", "b", 5, 20, "Sport"), hl("Derby", "c", 5, 20, "Politik")]
    for h in board.mitems:
      h.aiDone = true
      h.feedUrl = h.title
    let view = selectView(board, AllTab, 7 * 24 * 3600, 3, excluded = @["Sport", "Derby"])
    check view.excluded == 2 and 1 notin view.rows and view.hero == 0
    var unrated = @[hl("Fußball heute", "a", 5, 20, "Politik"), hl("Wahl", "b", 5, 20, "Politik")]
    for h in unrated.mitems:
      h.feedUrl = h.title
    check pendingForAi(unrated, 10, excluded = @["Fußball"]) == @[1]
    check pendingForAi(unrated, 10) == @[0, 1]
  test "the rating prompt carries tabs, preferred categories and the rule for new ones":
    let items = toAiItems(@[hl("T", "l")])
    let body = parseJson(buildRequestBody(items, @["Energie", "Gesundheit"], "m", preferred = @["Politik"]))
    let user = body["messages"][1]["content"].getStr()
    check "Categories: [Energie, Gesundheit]" in user and "Preferred: [Politik]" in user
    check "Preferred:" notin parseJson(buildRequestBody(items, @["Energie"], "m"))["messages"][1]["content"].getStr()
    check "create a new one" in body["messages"][0]["content"].getStr()
    check not body["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["properties"]["c"].hasKey("enum")
    check "fewer than " & $MaxTabs & " categories" in body["messages"][0]["content"].getStr()

suite "row tooltip":
  test "tooltipSources: own source first, then the story's other publishers, no empty or double names":
    var h = hl("A", "http://a")
    h.feedTitle = "Spiegel"
    check tooltipSources(h, ClusterInfo(others: @["Zeit", "Spiegel", "", "Heise"])) == @["Spiegel", "Zeit", "Heise"]
    check tooltipSources(h, ClusterInfo()) == @["Spiegel"]
    h.feedTitle = ""
    h.feedUrl = "https://www.tagesschau.de/rss"
    check tooltipSources(h, ClusterInfo(others: @["Zeit"])) == @["tagesschau.de", "Zeit"]    # no name: the publisher
    h.feedUrl = ""
    check tooltipSources(h, ClusterInfo()).len == 0
  test "tooltipText: AI one-liner, else teaser, else full content":
    var h = hl("A", "http://a")
    check tooltipText(h) == ""
    h.body = "Volltext"
    check tooltipText(h) == "Volltext"
    h.summary = "Teaser"
    check tooltipText(h) == "Teaser"
    h.aiSummary = "KI-Zeile"
    check tooltipText(h) == "KI-Zeile"

suite "trend tooltip":
  test "trendExplanation names the real numbers and how long ago the low was":
    let now = getTime()
    var history: ScoreHistory
    recordScores(history, @[(key: "a", score: 5)], now - initDuration(hours = 2))
    check trendExplanation(history, "a", 7, now) == "Aufsteigend: Relevanz von 5 auf 7 gestiegen (seit ca. 2 Std)."
    var recent: ScoreHistory
    recordScores(recent, @[(key: "a", score: 4)], now - initDuration(minutes = 3))
    check trendExplanation(recent, "a", 6, now) == "Aufsteigend: Relevanz von 4 auf 6 gestiegen (seit wenigen Minuten)."
    var middle: ScoreHistory
    recordScores(middle, @[(key: "a", score: 4)], now - initDuration(minutes = 40))
    check "seit ca. 40 Min" in trendExplanation(middle, "a", 6, now)
  test "trendExplanation is empty unless the story is rising":
    let now = getTime()
    var history: ScoreHistory
    recordScores(history, @[(key: "a", score: 5)], now - initDuration(hours = 1))
    check trendExplanation(history, "a", 6, now) == ""                      # +1 is not rising
    check trendExplanation(history, "unknown", 9, now) == ""
    check trendExplanation(history, "a", 7, now + initDuration(hours = 3)) == ""   # the low left the 3 h window
    check isRising(history, "a", 7, now) == (trendExplanation(history, "a", 7, now).len > 0)
  test "the latest sample at the low is where the climb started":
    let now = getTime()
    var history: ScoreHistory
    recordScores(history, @[(key: "a", score: 5)], now - initDuration(hours = 2))
    recordScores(history, @[(key: "a", score: 6)], now - initDuration(minutes = 90))
    recordScores(history, @[(key: "a", score: 5)], now - initDuration(minutes = 30))
    check "von 5 auf 8" in trendExplanation(history, "a", 8, now) and "seit ca. 30 Min" in trendExplanation(history, "a", 8, now)

suite "local ranking":
  let now = getTime()
  proc click(title, source: string, ageDays = 0): ClickEntry =
    ClickEntry(title: title, source: source, category: "", time: now.toUnix() - ageDays * 86400)
  proc story(title, source: string, ageH = 1): Headline =
    result = hl(title, title, 0, ageH)
    result.feedTitle = source
    result.feedUrl = source
  test "interest profile: read and saved topics rise, dismissed ones sink, too little history changes nothing":
    var clicks: seq[ClickEntry]
    for i in 0 ..< 6: clicks.add(click("Rust Compiler neue Version veroeffentlicht", "heise"))
    var signals: seq[SignalEntry]
    recordSignal(signals, story("Fussball Transfer Geruecht Bundesliga", "Sport1"), skDismiss, now)
    let profile = buildInterest(clicks, signals, now)
    check profile.events == 7
    check interestBonus(profile, story("Rust Compiler Update", "heise")) > 0
    check interestBonus(profile, story("Bundesliga Transfer Neuigkeiten", "Sport1")) < 0
    check interestBonus(profile, story("Wetter morgen sonnig", "Wetterdienst")) == 0
    check interestBonus(buildInterest(clicks[0 ..< 3], @[], now), story("Rust Compiler Update", "heise")) == 0
    for h in [story("Rust Rust Rust Compiler", "heise"), story("Bundesliga Transfer", "Sport1")]:
      check abs(interestBonus(profile, h)) <= MaxInterestBonus
  test "interest profile: old events count less, saves count more than clicks":
    var oldClicks: seq[ClickEntry]
    for i in 0 ..< 6: oldClicks.add(click("Windkraft Ausbau Genehmigung", "Zeit", ageDays = 90))
    var freshClicks: seq[ClickEntry]
    for i in 0 ..< 6: freshClicks.add(click("Windkraft Ausbau Genehmigung", "Zeit"))
    check buildInterest(oldClicks, @[], now).words["windkraft"] < buildInterest(freshClicks, @[], now).words["windkraft"] / 10
    var saved: seq[SignalEntry]
    recordSignal(saved, story("Windkraft Ausbau Genehmigung", "Zeit"), skSave, now)
    check buildInterest(@[], saved, now).words["windkraft"] > buildInterest(@[click("Windkraft Ausbau Genehmigung", "Zeit")], @[], now).words["windkraft"]
  test "rating model: sources and words the AI rated high are predicted high, few samples shrink":
    var board: seq[Headline]
    proc rated(title, source: string, score: int): Headline =
      result = story(title, source)
      result.aiDone = true
      result.score = score
    for i in 0 ..< 10: board.add(rated("Krise Regierung Verhandlungen Tag " & $i, "Tagesschau", 8))
    for i in 0 ..< 10: board.add(rated("Promi Urlaub Bilder Woche " & $i, "Boulevard", 2))
    let model = trainRatingModel(board)
    check model.samples == 20 and abs(model.mean - 5.0) < 1e-9
    check predictBase(model, story("Etwas ganz anderes", "Tagesschau")) > predictBase(model, story("Etwas ganz anderes", "Boulevard"))
    check predictBase(model, story("Krise im Land", "Unbekannt")) > predictBase(model, story("Promi Nachrichten", "Unbekannt"))
    check predictBase(model, story("Etwas ganz anderes", "Neue Quelle")) == DefaultBase     # unknown source and words: centred
    check predictBase(model, story("x", "Tagesschau")) < 8.0                                   # shrunk towards the mean
    check predictBase(trainRatingModel(board[0 ..< 5]), story("x", "Tagesschau")) == DefaultBase   # untrained
    var withAds = board
    withAds.add(rated("Anzeige", "Werbung", 1)); withAds[^1].contentType = "sponsored"
    check trainRatingModel(withAds).samples == 20                                              # ads are no training data
    # the rating history: outlives the board, so the model survives switching the AI off
    var history: seq[RatingSample]
    check recordRatings(history, withAds) and history.len == 20                                # no ads, no unrated
    check not recordRatings(history, withAds)                                                 # nothing new
    check trainRatingModel(history).wordOffset == model.wordOffset
    let path = getTempDir() / "nb_ratings_test.json"
    saveRatings(history, path)
    check loadRatings(path) == history and loadRatings(path & ".missing").len == 0
    removeFile(path)
    var many: seq[Headline]
    for i in 0 ..< MaxStoredRatings + 5: many.add(rated("Meldung " & $i, "Zeit", 5))
    check recordRatings(history, many) and history.len == MaxStoredRatings and history[0].title == "Meldung 0"
  test "selectView: unrated stories follow the profile and the model, rated ones do not":
    let week = 7 * 24 * 3600
    var clicks: seq[ClickEntry]
    for i in 0 ..< 6: clicks.add(click("Rust Compiler neue Version", "heise"))
    let profile = buildInterest(clicks, @[], now)
    let board = @[story("Allgemeine Nachrichten des Tages", "Anderswo"), story("Rust Compiler Sicherheitsluecke gefunden", "heise")]
    check selectView(board, AllTab, week, 3, now).hero == 0                                    # equal: the newer/first wins
    let ranked = selectView(board, AllTab, week, 3, now, interest = profile)
    check ranked.hero == 1 and ranked.info[1].effScore > ranked.info[0].effScore
    check ranked.info[1].effScore <= HeuristicMaxScore                                          # still below confident AI ratings
    var rated = board
    for h in rated.mitems:
      h.aiDone = true
      h.score = 5
    check selectView(rated, AllTab, week, 3, now, interest = profile).info[1].effScore ==
          selectView(rated, AllTab, week, 3, now).info[1].effScore                              # the AI's rating is not touched
    # a learned model: the AI rated "Tagesschau" high before, so a new unrated Tagesschau story ranks above the rest
    var training: seq[Headline]
    for i in 0 ..< 20:
      var h = story("Training Meldung " & $i, (if i < 10: "Tagesschau" else: "Boulevard"))
      h.aiDone = true
      h.score = (if i < 10: 8 else: 2)
      training.add(h)
    let model = trainRatingModel(training)
    let unrated = @[story("Neue Meldung A", "Boulevard"), story("Neue Meldung B", "Tagesschau")]
    check selectView(unrated, AllTab, week, 3, now, ratingModel = model).hero == 1

suite "editorial placement and story dynamics":
  let now = getTime()
  proc unrated(title, source: string, ageMinutes = 60): Headline =
    result = hl(title, "http://" & source & "/" & title, 0, 0)
    result.publishedTime = now - initDuration(minutes = ageMinutes)
    result.feedTitle = source
    result.feedUrl = "https://www." & source & ".de/rss"
  test "editorialBonus: first places +1, long near the top +1, chronological feeds nothing":
    var h = unrated("A", "spiegel")
    check editorialBonus(h, now) == 0                                   # feedPos 0: chronological / unknown
    h.feedPos = 1
    check editorialBonus(h, now) == EditorialBonus
    h.feedPos = EditorialTopSlots + 1
    check editorialBonus(h, now) == 0                                   # not in the first places, not long on top
    h.topSince = now.toUnix() - LongTopSeconds
    check editorialBonus(h, now) == EditorialBonus                      # held its place near the top for two hours
    h.feedPos = EditorialKeepSlots + 1
    check editorialBonus(h, now) == 0
  test "countMentions counts a burst only for publishers within two hours":
    var board = @[unrated("Erdbeben erschuettert Stadt im Sueden schwer", "a", 10),
                  unrated("Erdbeben erschuettert Stadt im Sueden schwer heute", "b", 40),
                  unrated("Schweres Erdbeben erschuettert Stadt im Sueden", "c", 90),
                  unrated("Erdbeben erschuettert Stadt im Sueden schwer", "d", 600)]   # same story, ten hours earlier
    countMentions(board)
    check board[0].mentions == 4 and board[0].burst == 3
    check board[3].mentions == 4 and board[3].burst == 1
    check burstBonus(board[0], 600) == BurstBonus
    check burstBonus(board[0], BurstMaxAgeSeconds + 1) == 0              # the story is no longer fresh
    check burstBonus(board[3], 600) == 0
  test "selectView: placement and burst lift unrated stories only, the cap stays":
    let week = 7 * 24 * 3600
    var board = @[unrated("Allgemeine Meldung eins", "x", 30), unrated("Allgemeine Meldung zwei", "y", 30)]
    board[1].feedPos = 1
    let view = selectView(board, AllTab, week, 3, now)
    check view.info[1].effScore == view.info[0].effScore + EditorialBonus and view.hero == 1
    for h in board.mitems:
      h.burst = 5
      h.mentions = 10
    check selectView(board, AllTab, week, 3, now).info[1].effScore == HeuristicMaxScore
    var rated = board
    for h in rated.mitems:
      h.aiDone = true
      h.score = 5
    let ratedView = selectView(rated, AllTab, week, 3, now)
    check ratedView.info[0].effScore == ratedView.info[1].effScore     # the AI's rating ignores feed position and burst
  test "trendKey: unrated stories keep their own history, the rating does not look like a climb":
    var h = unrated("Meldung", "x", 30)
    check trendKey(h) == "u:" & headlineKey(h)
    var history: ScoreHistory
    recordScores(history, @[(key: trendKey(h), score: 3)], now - initDuration(hours = 1))
    h.aiDone = true
    h.score = 9
    check trendKey(h) == headlineKey(h)
    check not isRising(history, trendKey(h), 9, now)                   # 3 (local) -> 9 (AI) is not a trend
    check isRising(history, "u:" & headlineKey(h), 5, now)               # the unrated history itself does rise

suite "i18n":
  const sample = """
# comment
msgid ""
msgstr ""
"Language: xx\n"
"X-Language-Name: Testisch\n"
"X-Decimal-Separator: ,\n"
"Plural-Forms: nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2);\n"

msgid "Hello"
msgstr "Hallo-xx"

msgid "Found {0} of {1}"
msgstr "{1} insgesamt, {0} gefunden"

#, fuzzy
msgid "Fuzzy text"
msgstr "should not be used"

msgid "Untranslated"
msgstr ""

msgctxt "menu"
msgid "Open"
msgstr "Oeffnen-xx"

msgid "Two\nlines"
msgstr ""
"Zwei\n"
"Zeilen \"zitiert\""

msgid "{0} file"
msgid_plural "{0} files"
msgstr[0] "{0} Datei"
msgstr[1] "{0} Dateien"
msgstr[2] "{0} Dateien-xx"
"""
  setup:
    registerCatalog(parsePo(sample, "xx"))
  teardown:
    setLanguage("de", "en-US")
  test "po parser: header, escapes, continuation lines, context, fuzzy and empty entries":
    let catalog = parsePo(sample, "yy")
    check catalog.code == "xx" and catalog.name == "Testisch" and catalog.decimal == ","   # the header wins over the file name
    check catalog.translated("Hello") and catalog.translated("Open", "menu") and not catalog.translated("Open")
    check not catalog.translated("Fuzzy text") and not catalog.translated("Untranslated") and catalog.translated("Two\nlines")
    check parsePo("msgid \"A\"\nmsgstr \"B\"\n", "zz").code == "zz"      # no header: the code of the file name
  test "tr: the translation, English when there is none":
    setLanguage("xx", "en-US")
    check tr("Hello") == "Hallo-xx" and tr("Untranslated") == "Untranslated" and tr("Fuzzy text") == "Fuzzy text"
    check tr("Two\nlines") == "Zwei\nZeilen \"zitiert\""
    check trc("menu", "Open") == "Oeffnen-xx" and trc("other", "Open") == "Open" and tr("Open") == "Open"
    check tr("Never translated at all") == "Never translated at all"
    setLanguage("en", "de-DE")
    check tr("Hello") == "Hello" and trc("menu", "Open") == "Open"
  test "trf: placeholders may be reordered, a text without placeholders is untouched":
    setLanguage("xx", "en-US")
    check trf("Found {0} of {1}", 3, 10) == "10 insgesamt, 3 gefunden"
    check trf("Hello") == "Hallo-xx"
    setLanguage("en", "en-US")
    check trf("Found {0} of {1}", 3, "ten") == "Found 3 of ten"
  test "trn: plural forms follow the language's rule":
    setLanguage("en", "en-US")
    check trn("{0} file", "{0} files", 1) == "1 file" and trn("{0} file", "{0} files", 0) == "0 files" and trn("{0} file", "{0} files", 5) == "5 files"
    setLanguage("xx", "en-US")
    check trn("{0} file", "{0} files", 1) == "1 Datei" and trn("{0} file", "{0} files", 3) == "3 Dateien"
    check trn("{0} file", "{0} files", 5) == "5 Dateien-xx" and trn("{0} file", "{0} files", 11) == "11 Dateien-xx" and trn("{0} file", "{0} files", 21) == "21 Datei"
    setLanguage("de", "en-US")
    check trn("Embeddings for {0} story…", "Embeddings for {0} stories…", 1) == "Embeddings für 1 Meldung…"
    check trn("Embeddings for {0} story…", "Embeddings for {0} stories…", 2) == "Embeddings für 2 Meldungen…"
  test "plural expressions of common languages":
    check pluralIndex("n != 1", 1) == 0 and pluralIndex("n != 1", 0) == 1 and pluralIndex("n != 1", 2) == 1
    check pluralIndex("n > 1", 0) == 0 and pluralIndex("n > 1", 1) == 0 and pluralIndex("n > 1", 2) == 1          # French
    check pluralIndex("0", 7) == 0                                                                                 # Japanese
    let polish = "n==1 ? 0 : n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2"
    check pluralIndex(polish, 1) == 0 and pluralIndex(polish, 3) == 1 and pluralIndex(polish, 5) == 2 and pluralIndex(polish, 22) == 1
    check pluralIndex("garbage ((", 1) == 0 and pluralIndex("garbage ((", 4) == 1                                 # falls back to English
  test "matching a Windows locale to the available languages":
    check matchLanguage("de-DE", @["en", "de"]) == "de" and matchLanguage("de-AT", @["en", "de"]) == "de"
    check matchLanguage("pt-PT", @["en", "pt-BR"]) == "pt-BR" and matchLanguage("pt-BR", @["pt", "pt-BR"]) == "pt-BR"
    check matchLanguage("fr-FR", @["en", "de"]) == "en" and matchLanguage("", @["de"]) == "en"
    check matchLanguage("zh_CN", @["zh-cn"]) == "zh-cn"
  test "the setting: auto follows the system, a known code wins, an unknown code means auto":
    check resolveCode("auto", "de-DE") == "de" and resolveCode("auto", "fr-FR") == "en" and resolveCode("", "de-DE") == "de"
    check resolveCode("en", "de-DE") == "en" and resolveCode("DE", "en-US") == "de" and resolveCode("xx", "en-US") == "xx"
    check resolveCode("fr", "de-DE") == "de" and resolveCode("fr", "es-ES") == "en"
    setLanguage("auto", "de-AT")
    check currentCode() == "de" and languageSetting() == "auto" and tr("Cancel") == "Abbrechen"
    setLanguage("en", "de-AT")
    check currentCode() == "en" and languageSetting() == "en" and tr("Cancel") == "Cancel"
    check languageChoices()[0] == (code: "en", name: "English") and languageChoices().anyIt(it.code == "de" and it.name == "Deutsch")
  test "settings: language is auto or a language code, anything else falls back to auto":
    check defaultSettings().language == "auto" and parseSettings("{}").language == "auto"
    var settings = defaultSettings()
    for name in ["auto", "en", "de", "fr", "pt-BR", "zh-Hans"]:
      settings.language = name
      check parseSettings($settingsToJson(settings)).language == name
    for bad in ["\"german\"", "\"d\"", "\"en-\"", "\"de-DE-x\"", "\"de de\"", "\"\"", "3", "null"]:
      check parseSettings("{\"language\": " & bad & "}").language == "auto"
  test "decimal separator and the token line follow the language":
    let noon = dateTime(2026, mOct, 3, 12, 0, 0, zone = local()).toTime()
    var day: UsageDay
    addUsage(day, TokenUsage(promptTokens: 2000, cachedTokens: 1000, completionTokens: 400), now = noon)
    addUsage(day, TokenUsage(promptTokens: 2000, completionTokens: 600), embedTokens = 500, now = noon)
    check decimalSeparator() == ","
    inLang("en"):
      check decimalSeparator() == "."
      check usageText(day, noon) == "today 5.5k tokens (25 % cached)"
      check formatTokens(999) == "999" and formatTokens(12345) == "12.3k"
  test "tab and category names: the stored ids stay, the display follows the language":
    check AllTab == "Alle" and FallbackCategory == "Sonstiges"
    check allTabLabel() == "Alle" and displayCategory("Sonstiges") == "Sonstiges" and displayCategory("Energie") == "Energie"
    inLang("en"):
      check allTabLabel() == "All" and displayCategory("Sonstiges") == "Other" and displayCategory("Energie") == "Energie"
    check normalizeCategories(@["All", "Other", "alle", "Sonstiges", "Umwelt"]) == @["Umwelt"]
  test "cleanCategory maps an English 'nothing fits' answer to the stored fallback":
    for answer in ["Other", "other", "Misc", "Miscellaneous", "Sonstige", ""]:
      check cleanCategory(answer) == FallbackCategory
    check cleanCategory("Environment") == "Environment"
  test "relative time in English":
    let n = getTime()
    inLang("en"):
      check relativeTime(n - initDuration(seconds = 10), n) == "just now"
      check relativeTime(n - initDuration(minutes = 5), n) == "5 min ago"
      check relativeTime(n - initDuration(hours = 3), n) == "3 h ago"
      check relativeTime(n - initDuration(hours = 30), n) == "yesterday"
  test "trend tooltip in English":
    let now = getTime()
    var history: ScoreHistory
    recordScores(history, @[(key: "a", score: 5)], now - initDuration(hours = 2))
    inLang("en"):
      check trendExplanation(history, "a", 7, now) == "Rising: relevance up from 5 to 7 (for about 2 h)."
  test "feed source text of the shared daemon client: translated parts, unknown parts stay":
    check localizeFeedText("Feed daemon active") == "Feed-Daemon aktiv"
    check localizeFeedText("Built-in fetching (daemon switched off)") == "Eingebauter Abruf (Daemon abgeschaltet)"
    inLang("en"):
      check localizeFeedText("Feed daemon active") == "Feed daemon active"
      check localizeFeedText("Built-in fetching (Port belegt)") == "Built-in fetching (Port belegt)"
      check localizeFeedText("Feed daemon active · last fetch 2026-10-03 12:00 · 5 feeds · 0 unacknowledged") ==
            "Feed daemon active · last fetch 2026-10-03 12:00 · 5 feeds · 0 unacknowledged"
  test "AI texts: the prompts are English in every language, only the answer language follows the interface":
    let now = getTime()
    var enPrompt = ""
    inLang("en"):
      let englishTexts = promptTexts()
      enPrompt = systemPrompt(false, englishTexts)
      check ageLabel(now - initDuration(hours = 3), now, englishTexts) == "3 h ago" and ageLabel(fromUnix(0), now, englishTexts) == "unknown"
      check ageLabel(now - initDuration(days = 1), now, englishTexts) == "1 day ago" and ageLabel(now - initDuration(days = 2), now, englishTexts) == "2 days ago"
      check "headline in English" in systemPrompt(false, englishTexts) and "{lang}" notin systemPrompt(false, englishTexts)
      check systemPrompt(false, englishTexts) == systemPrompt(false, promptTexts())             # the cached prefix stays identical between calls
      check systemPrompt(true, englishTexts).len > systemPrompt(false, englishTexts).len                  # the reasoning field is spliced in
      check "Sonstiges" in systemPrompt(false, englishTexts)                                    # the stored fallback keeps its name in every prompt
      let items = toAiItems(@[hl("Title", "l")], texts = englishTexts)
      let english = parseJson(buildRequestBody(items, @["Politik"], "m", texts = englishTexts))["messages"][1]["content"].getStr()
      check english.startsWith("Categories: [Politik]") and "New:\n" in english
      check buildRequestBody(items, @["Politik"], "m", preferred = @["Energie"], texts = englishTexts).contains("Preferred: [Energie]")
      let topicsEn = parseJson(buildTopicsRequest(@["a"], @["b"], TopicHints(), "m", englishTexts))["messages"]
      check "topics in English" in topicsEn[0]["content"].getStr() and topicsEn[1]["content"].getStr().startsWith("So far:")
    # German interface: same English prompt, only the answer language changes; no label or age is translated
    let germanTexts = promptTexts()
    check ageLabel(now - initDuration(hours = 3), now, germanTexts) == "3 h ago" and ageLabel(now - initDuration(days = 2), now, germanTexts) == "2 days ago"
    check "headline in Deutsch" in systemPrompt(false, germanTexts) and "English" notin systemPrompt(false, germanTexts)
    check systemPrompt(false, germanTexts).replace("Deutsch", "English") == enPrompt
    let german = parseJson(buildRequestBody(toAiItems(@[hl("Title", "l")]), @["Politik"], "m"))["messages"][1]["content"].getStr()
    check german.startsWith("Categories: [Politik]") and "New:\n" in german
    let topicsDe = parseJson(buildTopicsRequest(@["a"], @["b"], TopicHints(), "m"))["messages"]
    check "topics in Deutsch" in topicsDe[0]["content"].getStr() and topicsDe[1]["content"].getStr().startsWith("So far:")
  test "a language file without any prompt text still gets a complete prompt in its own language name":
    initLanguages("de")
    registerCatalog(parsePo("msgid \"\"\nmsgstr \"\"\n\"X-Language-Name: Francais\\n\"\n", "fr"))
    setLanguage("fr", "fr-FR")
    check "headline in Francais" in systemPrompt(false, promptTexts())
    setLanguage("de", "en-US")

suite "translation files":
  let root = currentSourcePath().parentDir.parentDir
  test "every text in the source has a German translation, and the German file has no leftovers":
    let messages = extractAll(sourceDirs(root))
    check messages.len > 100
    let german = parsePo(readFile(root / "lang" / "de.po"), "de")
    var missing, leftovers: seq[string]
    var wanted = initHashSet[string]()
    for message in messages:
      let key = if message.context.len > 0: message.context & ContextSeparator & message.msgid else: message.msgid
      wanted.incl(key)
      if not german.translated(message.msgid, message.context): missing.add(message.msgid)
    for key in german.keys:
      if key notin wanted: leftovers.add(key)
    check missing == newSeq[string]()
    check leftovers == newSeq[string]()
  test "the template lang/newsboard.pot is current (run nim r tools/mkpot.nim)":
    check readFile(root / "lang" / "newsboard.pot").replace("\r\n", "\n") == potText(extractAll(sourceDirs(root)))
  test "a language file in a folder is found and replaces a built-in one":
    let dir = getTempDir() / "newsboard_lang_test"
    createDir(dir)
    writeFile(dir / "xx.po", "msgid \"\"\nmsgstr \"\"\n\"X-Language-Name: Dateisprache\\n\"\n\nmsgid \"Cancel\"\nmsgstr \"Abbruch-xx\"\n")
    initLanguages("xx", @[dir])
    check currentCode() == "xx" and tr("Cancel") == "Abbruch-xx" and languageChoices().anyIt(it.name == "Dateisprache")
    writeFile(dir / "de.po", "msgid \"Cancel\"\nmsgstr \"Ersetzt\"\n")
    initLanguages("de", @[dir])
    check tr("Cancel") == "Ersetzt"                     # the folder's de.po replaced the built-in German
    initLanguages("de")
    check tr("Cancel") == "Abbrechen"
    removeDir(dir)

suite "title event matching":
  proc story(title, link: string, ageMinutes = 0, feed = "f"): Headline =
    Headline(title: title, link: link, feedUrl: feed, feedTitle: feed,
             publishedTime: fromUnix(1_800_000_000 - ageMinutes.int64 * 60))

  let diesel = [
    story("Trump kündigt Dieselimport aus Russland an und lockert Sanktionen", "http://a/1", 60, "a"),
    story("Trump kündigt große Dieselieferungen aus Russland an", "http://b/1", 55, "b"),
    story("Trump kündigt große Dieselieferungen aus Russland nach Telefonat mit Putin an", "http://c/1", 50, "c")]

  test "reworded headlines of one event become one story led by the oldest":
    var board = @[diesel[2], diesel[1], diesel[0]]
    check clusterSimilarTitles(board) == 2
    check board[2].clusterOf == ""
    check board[1].clusterOf == headlineKey(board[2])
    check board[0].clusterOf == headlineKey(board[2])

  test "same person, different event stays apart; a generic verb plus a country is not enough":
    var board = @[story("Trump besucht China", "http://d/1", 10), diesel[0],
                  story("Trump kündigt Zölle gegen Russland an", "http://e/1", 5)]
    check clusterSimilarTitles(board) == 0
    check board.allIt(it.clusterOf == "")

  test "the same event days apart is not folded":
    var board = @[diesel[1], diesel[0]]
    board[0].publishedTime = board[1].publishedTime + initDuration(days = 3)
    check clusterSimilarTitles(board) == 0

  test "an older report outside the window is skipped, the ones inside still fold":
    var old = diesel[2]
    old.link = "http://c/0"
    old.publishedTime = diesel[0].publishedTime - initDuration(days = 3)
    var board = @[diesel[1], old, diesel[0]]
    check clusterSimilarTitles(board) == 1
    check board[0].clusterOf == headlineKey(board[2])   # joins the oldest report within the day, not the one 3 days back
    check board[1].clusterOf == "" and board[2].clusterOf == ""

  test "advertising is left alone, existing stories are not reassigned":
    var board = @[diesel[1], diesel[0]]
    board[0].contentType = "sponsored"
    check clusterSimilarTitles(board) == 0
    board[0].contentType = ""
    board[0].clusterOf = "keep-me"
    check clusterSimilarTitles(board) == 0 and board[0].clusterOf == "keep-me"

  test "a lead that joins an older story takes its followers along":
    var board = @[diesel[2], diesel[1], diesel[0]]
    board[0].clusterOf = headlineKey(board[1])      # the newest already follows the middle one
    check clusterSimilarTitles(board) == 1          # only the middle lead joins the oldest story
    check board[1].clusterOf == headlineKey(board[2])
    check board[0].clusterOf == headlineKey(board[2])   # its follower was moved to the new lead
    check board[2].clusterOf == ""

suite "AI grouping":
  test "answer parsed, best rated member leads, followers move along, bad ids ignored":
    let answer = parseGroupResponse($(%*{"choices": [{"message": {"content": """{"groups":[[1,2,9],[3]]}"""}}]}))
    check answer.ok and answer.grouping and answer.groups == @[@[1, 2, 9], @[3]]
    var board = @[hl("A", "https://a/1", 5), hl("B", "https://b/1", 8), hl("C", "https://c/1", 7), hl("D", "https://d/1", 3)]
    board[3].clusterOf = headlineKey(board[0])
    check applyGroups(board, @[0, 1, 2], answer.groups) == 1
    check board[0].clusterOf == headlineKey(board[1]) and board[3].clusterOf == headlineKey(board[1])
    check board[1].clusterOf == "" and board[2].clusterOf == ""

  test "only rated, recent, visible leads are compared":
    var board = @[hl("A", "https://a/1"), hl("B", "https://b/1"), hl("C", "https://c/1", ageH = 30), hl("Sport", "https://d/1")]
    for headline in board.mitems: headline.aiDone = true
    board[1].aiDone = false
    check groupCandidates(board, @["sport"]) == @[0]
    check "1|A" in parseJson(buildGroupRequest(@["A"], "m"))["messages"][1]["content"].getStr()
    check not parseGroupResponse("""{"error":{"message":"nope"}}""").ok

suite "clicking a headline":
  test "the link is opened, and before the click callback runs":
    var events: seq[string]
    activateArticle(hl("A", "https://t/a"), proc (url: string) = events.add("open " & url),
                    proc (headline: Headline) = events.add("click " & headline.title))
    check events == @["open https://t/a", "click A"]

  test "re-ranking the board in the callback does not change what was opened":
    var board = @[hl("A", "https://t/a"), hl("B", "https://t/b")]
    var opened: seq[string]
    activateArticle(board[0], proc (url: string) = opened.add(url),
                    proc (headline: Headline) = board.reverse())   # what refreshLocalRanking effectively does
    check opened == @["https://t/a"]

  test "a headline without a link opens nothing, but the click is still reported":
    var opened, clicked: seq[string]
    activateArticle(hl("A", ""), proc (url: string) = opened.add(url),
                    proc (headline: Headline) = clicked.add(headline.title))
    check opened.len == 0 and clicked == @["A"]

  test "missing callbacks are tolerated":
    activateArticle(hl("A", "https://t/a"), nil, nil)

  test "a click inside a row's box finds that row":
    var regions: Regions
    regions.rows = @[Box(x: 0, y: 100, w: 300, h: 40), Box(x: 0, y: 140, w: 300, h: 40)]
    check rowAt(regions, 10, 120) == 0 and rowAt(regions, 10, 150) == 1 and rowAt(regions, 10, 50) == -1

suite "sliced merge of the daemon articles":
  const words = ["Energie", "Wahl", "Bahn", "Klima", "Börse", "Impfung", "Streik", "Gipfel", "Wetter", "Rente", "Zinsen", "Brücke"]
  proc many(count: int): seq[Headline] =
    for i in 0 ..< count:
      result.add Headline(title: words[i mod 12] & " " & words[(i div 12) mod 12] & " Meldung " & $i & " " & words[(i * 7) mod 12],
                          link: "http://m/" & $i, feedUrl: "m", feedTitle: "M", summary: "Text " & $i,
                          publishedTime: fromUnix(1_800_000_000 - i.int64 * 600))

  test "slices of 100 give the same board as one merge":
    let feeds = FeedsConfig(feeds: @[FeedDef(url: "m", name: "Quelle M", enabled: true)])
    let stamp = fromUnix(1_800_000_000)
    let fetched = many(250)
    var whole: seq[Headline]
    var seenWhole = initTable[string, int64]()
    discard mergeNew(whole, fetched, seenWhole, feeds, now = stamp)
    var sliced: seq[Headline]
    var seenSliced = initTable[string, int64]()
    var offset = 0
    while offset < fetched.len:
      let upTo = min(offset + 100, fetched.len)
      discard mergeNew(sliced, fetched[offset ..< upTo], seenSliced, feeds, now = stamp)
      offset = upTo
    check sliced.len == whole.len and whole.len > 0
    check sliced.mapIt(headlineKey(it)) == whole.mapIt(headlineKey(it))
    check sliced.mapIt(it.clusterOf) == whole.mapIt(it.clusterOf)
    check seenSliced == seenWhole

  test "an article offered again in a later slice is not added twice":
    let feeds = FeedsConfig()
    var board: seq[Headline]
    var seen = initTable[string, int64]()
    let fetched = many(10)
    check mergeNew(board, fetched[0 ..< 6], seen, feeds).len > 0
    let before = board.len
    discard mergeNew(board, fetched[3 ..< 10], seen, feeds)
    check board.mapIt(headlineKey(it)).toHashSet.len == board.len and board.len >= before

  test "title clustering is stable: a second pass finds nothing new":
    var board = many(40)
    board[1].title = board[0].title & " Zusatz"      # reworded copy of the first
    board[1].publishedTime = board[0].publishedTime - initDuration(minutes = 5)
    discard clusterSimilarTitles(board)
    let clusters = board.mapIt(it.clusterOf)
    check clusterSimilarTitles(board) == 0
    check board.mapIt(it.clusterOf) == clusters

suite "worker helpers":
  test "wakeLater can be called repeatedly without a window":
    wakeLater(0, 1, 1)
    wakeLater(0, 1, 1)
    sleep(30)

  test "no read in flight at the start":
    check not prepBusy()
    check not pollPrepared().ready

suite "author pages":
  test "the byline is split into names, mail addresses and repeats dropped":
    check authorNames("") == newSeq[string]()
    check authorNames("Jane Doe") == @["Jane Doe"]
    check authorNames("jane@example.org (Jane Doe)") == @["Jane Doe"]
    check authorNames("Von Anna Meier und Ben Kurz") == @["Anna Meier", "Ben Kurz"]
    check authorNames("A. One, B. Two & C. Three") == @["A. One", "B. Two", "C. Three"]
    check authorNames("news@example.org") == newSeq[string]()
    check authorNames("Jane Doe, jane doe") == @["Jane Doe"]
    check authorNames("DIE ZEIT: News -") == @["DIE ZEIT: News"]
    check Headline(author: "Anna Meier and Ben Kurz").hasAuthor("ben kurz")
    check not Headline(author: "Anna Meier").hasAuthor("Anna")
  test "the author survives the article cache":
    var h = hl("T", "http://t")
    h.author = "Jane Doe"
    check headlineFromJson(toJson(h)).author == "Jane Doe"
    check headlineFromJson(%*{"title": "old"}).author == ""
  test "an article cached without a byline gets it from the next delivery":
    var board: seq[Headline]
    var seen = initTable[string, int64]()
    let feeds = FeedsConfig()
    discard mergeNew(board, @[hl("A", "http://a")], seen, feeds)
    var again = hl("A", "http://a")
    again.author = "Jane Doe"
    check mergeNew(board, @[again], seen, feeds).len == 0
    check board.len == 1 and board[0].author == "Jane Doe"
    var other = hl("A", "http://a")
    other.author = "Someone Else"
    discard mergeNew(board, @[other], seen, feeds)
    check board[0].author == "Jane Doe"   # a known byline is never replaced
  test "the author page shows all of the person's articles, folded and low-rated ones too":
    var board = @[hl("Lead story of the day", "1", 9, 1), hl("Copy of the lead", "2", 2, 2),
                  hl("Something unrelated entirely", "3", 1, 3), hl("Another piece", "4", 5, 4, "Umwelt")]
    board[1].clusterOf = headlineKey(board[0])
    for i in 0 .. 3: board[i].aiDone = true
    board[1].author = "Jane Doe"
    board[2].author = "Jane Doe, Ben Kurz"
    board[3].author = "Ben Kurz"
    let page = selectView(board, authorTab("jane doe"), 24 * 3600, 6, minScore = 5)
    var shown = page.rows
    if page.hero >= 0: shown.add(page.hero)
    check shown.sorted == @[1, 2]
    let normal = selectView(board, AllTab, 24 * 3600, 6, minScore = 5)
    check 1 notin normal.rows and normal.hero != 1 and 2 notin normal.rows
    check selectView(board, authorTab("Nobody"), 24 * 3600, 6).hero == -1
  test "author tabs: id, name and their place in the tab bar":
    check authorTab("Jane Doe").isAuthorTab and authorTab("Jane Doe").tabAuthor == "Jane Doe"
    check not AllTab.isAuthorTab and not "Politik".isAuthorTab and "Politik".tabAuthor == ""
    check tabNames(@["Politik"]) == @[AllTab, "Politik"]
    check tabNames(@["Politik"], authorTab("X")) == @[AllTab, authorTab("X"), "Politik"]
    check tabNames(@["Politik"], "Politik") == @[AllTab, "Politik"]

suite "ai response helpers and event log":
  test "salvageItems keeps the complete objects of a cut-off answer and respects braces inside strings":
    let cut = """{"items":[{"i":1,"s":5,"u":"a } brace \" quote"},{"i":2,"s":7},{"i":3,"s"""
    let items = salvageItems(cut)
    check items.len == 2
    check items[0]["u"].getStr() == "a } brace \" quote"
    check items[1]["i"].getInt() == 2
    check salvageItems("no marker here").len == 0
    check salvageItems("""{"items": nothing""").len == 0
    check salvageItems("""{"items":[{"i":1,"s":}, {"i":2,"s":3}]}""").len == 1   # a broken object is skipped
  test "unwrapJson strips fences and surrounding prose, keeps a cut-off tail":
    check unwrapJson("```json\n{\"a\":1}\n```") == "{\"a\":1}"
    check unwrapJson("Here: {\"a\":1} done") == "{\"a\":1}"
    check unwrapJson("{\"a\":[1,") == "{\"a\":[1,"
    check unwrapJson("plain") == "plain"
  test "parseUsage reads the token counts and tolerates a missing or odd usage block":
    let usage = parseUsage(parseJson("""{"usage":{"prompt_tokens":10,"completion_tokens":4,"prompt_tokens_details":{"cached_tokens":6}}}"""))
    check (usage.promptTokens, usage.completionTokens, usage.cachedTokens) == (10, 4, 6)
    check parseUsage(parseJson("{}")).promptTokens == 0
    check parseUsage(parseJson("""{"usage":5}""")).promptTokens == 0
    check parseUsage(parseJson("[]")).promptTokens == 0
  test "sourceCodes numbers sources by first appearance and builds the legend":
    let items = @[AiItem(id: 1, source: "Zeit"), AiItem(id: 2, source: ""), AiItem(id: 3, source: "Spiegel")]
    let known = @[AiItem(id: 1001, source: "Zeit"), AiItem(id: 1002, source: "Taz")]
    let (codes, legend) = sourceCodes(items, known)
    check codes["Zeit"] == "S1" and codes["Spiegel"] == "S2" and codes["Taz"] == "S3"
    check legend == "Sources: S1=Zeit, S2=Spiegel, S3=Taz\n"
    check sourceCodes(@[AiItem(id: 1)], @[]).legend == ""
  test "plausiblySameStory: three shared words or 12 percent, never with an empty side":
    check plausiblySameStory(toHashSet(["a", "b", "c", "x"]), toHashSet(["a", "b", "c", "y", "z", "w", "v", "u"]))
    check plausiblySameStory(toHashSet(["a", "b"]), toHashSet(["a", "b", "c", "d"]))   # 2 of 4 words
    check not plausiblySameStory(toHashSet(["a", "b"]), toHashSet(["c", "d"]))
    check not plausiblySameStory(initHashSet[string](), toHashSet(["a"]))
  test "event log: timestamped lines, newlines flattened, repeats and blanks dropped, capped":
    logEvent("  first\nline ")
    logEvent("first line")
    logEvent("   ")
    let lines = logLines()
    check lines.len == 1 and lines[0].endsWith("  first line") and lines[0].len == "HH:mm:ss  ".len + 10
    for n in 1 .. MaxLogLines + 5: logEvent("event " & $n)
    check logLines().len == MaxLogLines and logLines()[^1].endsWith("event " & $(MaxLogLines + 5))

suite "small pure helpers":
  test "displayTime: publish time, else first seen":
    let seen = fromUnix(1_000_000)
    check Headline(publishedTime: fromUnix(2_000_000), firstSeenTime: seen).displayTime() == fromUnix(2_000_000)
    check Headline(firstSeenTime: seen).displayTime() == seen

  test "sameCategory ignores case and never matches empty names":
    check sameCategory("umwelt", "Umwelt")
    check not sameCategory("", "")
    check not sameCategory("Energie", "Politik")

  test "fillIn replaces numbered placeholders":
    check fillIn("{0} of {1}: {0}", "a", 3) == "a of 3: a"
    check fillIn("no placeholders") == "no placeholders"

  test "chatUrl tolerates spaces and trailing slashes":
    check chatUrl(" https://api.example.com/v1/ ") == "https://api.example.com/v1/chat/completions"
    check chatUrl("https://api.example.com/v1") == "https://api.example.com/v1/chat/completions"

  test "validLanguageSetting":
    for good in ["auto", "de", "en-US", "pt-BR", "fil"]: check validLanguageSetting(good)
    for bad in ["", "d", "english", "de-", "de-US-x", "1e", "de_DE"]: check not validLanguageSetting(bad)

  test "junk.judge: advertising, short podcast, normal article":
    check judge(Headline(title: "Anzeige: Neues Sofa", summary: "kaufen")) == jkAdvertising
    check judge(Headline(title: "Podcast: Der Tag", summary: "kurz")) == jkPodcastNoContent
    check judge(Headline(title: "Stadtrat beschliesst Radwege", summary: "Der Rat hat entschieden.")) == jkKeep

  test "titleStems / sameEvent: reworded headlines of one event match, others do not":
    let first = titleStems("Hochwasser im Flusstal: Pegel sinken wieder deutlich")
    let reworded = titleStems("Pegel im Flusstal sinken: Hochwasser vorbei")
    let other = titleStems("Neuer Solarpark mit 200 Megawatt angekuendigt")
    check sameEvent(first, reworded)
    check not sameEvent(first, other)
    check not sameEvent(first, initHashSet[string]())

  test "sameEvent: a section kicker (\"Literatur: ...\") does not dilute the overlap":
    let plain = "Schriftsteller und Zeichner Janosch ist tot"
    let kicked = "Literatur: Schriftsteller und Künstler Janosch ist tot"
    check not sameEvent(titleStems(plain), titleStems(kicked))   # without the kicker rule: 3 of 6 stems
    check sameEvent(titleStems(plain), titleStems(kicked), kickerStems(plain), kickerStems(kicked))
    check kickerStems(plain).len == 0
    check kickerStems("Der Vater der Tigerente ist tot: Janosch verstorben").len == 0   # long lead-in, no kicker
    check kickerStems("Janosch: Janosch ist tot").len == 0                                # shared with the rest
    var board = @[art("Business-Ticker: Cyberangriff auf Kühlhäuser von Metzgerei", "https://a.example/1", "FAZ", ageH = 2),
                  art("Kriminalität: Cyberangriff auf Kühlhäuser von Metzgerei - hoher Schaden", "https://b.example/1", "Zeit")]
    check clusterSimilarTitles(board) == 1
    check board[1].clusterOf == headlineKey(board[0])

  test "NearDuplicateIndex answers like a linear scan":
    let texts = [
      "Der Stadtrat hat am Abend ein Paket fuer neue Radwege und sichere Kreuzungen beschlossen",
      "Der Stadtrat hat am Abend ein Paket fuer neue Radwege und sichere Kreuzungen beschlossen.",
      "Ein Solarpark mit 200 Megawatt entsteht auf einer ehemaligen Deponie in der Region",
      "kurz"]
    var index: NearDuplicateIndex
    var prints: seq[Fingerprint]
    for text in texts:
      let print = fingerprint(Headline(title: text, summary: text))
      var scan = -1
      for position, earlier in prints:
        if nearDuplicate(print, earlier): scan = position; break
      check firstNearDuplicate(index, print) == scan
      index.add(print); prints.add(print)
    check nearDuplicate(prints[0], prints[1]) and not nearDuplicate(prints[0], prints[2])
