## Offline tests of the AI rating logic.  nim c -r tests/test_ai.nim
import std/[json, strutils, os]
import ../src/[ai, types, analytics]

proc story(id: uint64, title: string, t: int64 = 1000, feed: int32 = 0, cover: uint8 = 0): Story =
  Story(id: id, title: title, t: t, feed: feed, cover: cover, summary: "")

proc reply(items: string): string =
  $(%*{"choices": [{"message": {"content": items}}],
       "usage": {"prompt_tokens": 100, "completion_tokens": 20, "prompt_tokens_details": {"cached_tokens": 64}}})

block clipping:
  doAssert clip("short", 50) == "short"
  doAssert clip("one two three four five six", 12).endsWith("...")
  doAssert clip("First sentence. Second sentence here.", 18) == "First sentence."
  let cut = clip("ääääääääää", 5)          # never splits a UTF-8 sequence
  doAssert cut.endsWith("...") and cut.len <= 8

block junk:
  doAssert isAdvertising("Anzeige: Neue Matratzen", "")
  doAssert isAdvertising("[Werbung] Rabatt", "")
  doAssert isAdvertising("Tolle Uhr (Anzeige)", "")
  doAssert not isAdvertising("Anzeigenmarkt wächst", "")
  doAssert not isAdvertising("ChatGPT-Werbung kommt", "")
  var cfg = defaultAiCfg()
  var ss = @[story(1, "Anzeige: Kaufen"), story(2, "Regierung beschließt Gesetz")]
  doAssert markJunk(ss, cfg, 1000) == 1
  doAssert ss[0].aiDone and ss[0].ctype == CtSponsored and ss[0].score == 100
  doAssert not ss[1].aiDone

block exclusion:
  doAssert isExcluded("Bundesliga: Fußball heute", ["fußball"])
  doAssert isExcluded("FUSSBALL", ["fussball"])
  doAssert not isExcluded("Wirtschaft", ["fußball"])
  doAssert not isExcluded("Wirtschaft", [])
  doAssert isExcluded("Show HN: my tool", ["/^show hn/"])           # regex entries, case-insensitive
  doAssert isExcluded("Bitcoin and cryptocurrency", [r"/\bcrypto(currency)?\b/"])
  doAssert not isExcluded("Cryptography news", [r"/\bcrypto(currency)?\b/"])
  doAssert validIgnore("/^ok$/").len == 0 and validIgnore("word").len == 0 and validIgnore("/(/").len > 0
  doAssert not isExcluded("anything", ["/(/"])                      # an invalid regex never matches

block excludedCategory:
  var cfg = defaultAiCfg()
  cfg.excluded = @["sports"]
  var s = story(1, "Team wins final")
  s.cat = "Sports"
  doAssert not hiddenByAi(s, cfg, 1000)                   # not rated yet: no category to match
  s.aiDone = true
  doAssert hiddenByAi(s, cfg, 1000)                       # AI category matches the ignore list
  s.cat = "Politics"
  doAssert not hiddenByAi(s, cfg, 1000)
  cfg.excluded = @["/^spor/"]
  s.cat = "Sports"
  doAssert hiddenByAi(s, cfg, 1000)                       # regex entries work on the category too

block pending:
  var cfg = defaultAiCfg()
  cfg.maxBatch = 2
  cfg.maxAgeHours = 1
  cfg.excluded = @["sport"]
  let now = 10_000'i64
  var ss = @[story(1, "a", now - 10), story(2, "Sport heute", now - 20), story(3, "c", now - 30),
             story(4, "d", now - 40), story(5, "old", now - 7200)]
  ss[2].aiDone = true
  doAssert pendingForAi(ss, cfg, now) == @[0, 3]          # excluded, rated skipped, capped at 2
  cfg.maxBatch = 10
  ss[3].aiTries = MaxAiTries.uint8
  ss[0].lead = 99
  doAssert pendingForAi(ss, cfg, now).len == 0            # folded, out of retries, rated, excluded, too old

block requestBody:
  var cfg = defaultAiCfg()
  cfg.model = "m1"
  cfg.interests = "nim\nrust"
  let items = @[AiItem(id: 1, source: "BBC", age: "1 h ago", title: "T1", snippet: "S1"),
                AiItem(id: 2, source: "Heise", age: "2 h ago", title: "T2", snippet: "")]
  let known = @[AiItem(id: 1001, source: "BBC", age: "3 h ago", title: "K1")]
  let body = parseJson(buildRequestBody(items, @["Tech", ""], cfg, known, "2026-10-10 12:00 Saturday"))
  doAssert body["model"].getStr == "m1"
  doAssert body["temperature"].getInt == 0
  doAssert body["response_format"]["json_schema"]["strict"].getBool
  doAssert body["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["required"].len == 9      # incl. the keywords field
  let user = body["messages"][1]["content"].getStr
  doAssert user.startsWith("Categories: [Tech]\nInterests: nim rust\n")
  doAssert "Sources: S1=BBC, S2=Heise" in user
  doAssert "Known (story_ref only):\n1001|S1|3 h ago|K1" in user
  doAssert "New:\n1|S1|1 h ago|T1|S1\n2|S2|2 h ago|T2|" in user
  doAssert "{lang}" notin body["messages"][0]["content"].getStr
  doAssert "English" in body["messages"][0]["content"].getStr

block parsing:
  let good = reply("""{"items":[{"i":1,"c":"Tech","s":15,"u":"sum","r":0,"h":"","t":true,"k":"breaking"},
    {"i":2,"c":"other","s":0.4,"u":"","r":1001,"h":"head","t":false,"k":"bogus"},
    {"i":9,"c":"X","s":5,"u":"","r":0,"h":"","t":false,"k":"standard"},
    {"i":3,"s":"x"}]}""")
  let o = parseAiResponse(good, @[1, 2, 3], @["tech"], @[1001])
  doAssert o.ok and o.ratings.len == 2                    # unknown id and non-numeric score dropped
  doAssert o.ratings[0].score == 10.0 and o.ratings[0].category == "tech" and o.ratings[0].timeless
  doAssert o.ratings[0].contentType == CtBreaking
  doAssert o.ratings[1].score == 1.0 and o.ratings[1].category == FallbackCategory
  doAssert o.ratings[1].storyRef == 1001 and o.ratings[1].contentType == CtStandard
  doAssert o.promptTokens == 100 and o.cachedTokens == 64 and o.completionTokens == 20

  let fenced = reply("```json\n{\"items\":[{\"i\":1,\"c\":\"A\",\"s\":5}]}\n```")
  doAssert parseAiResponse(fenced, @[1], @[]).ok

  let cutOff = reply("""{"items":[{"i":1,"c":"A","s":5,"u":"x"},{"i":2,"c":"B","s":6,"u":"unfin""")
  let salvaged = parseAiResponse(cutOff, @[1, 2], @[])
  doAssert salvaged.ok and salvaged.ratings.len == 1 and salvaged.ratings[0].id == 1

  doAssert not parseAiResponse("""{"error":{"message":"bad key\nmore"}}""", @[1], @[]).ok
  doAssert parseAiResponse("""{"error":{"message":"bad key\nmore"}}""", @[1], @[]).error == "bad key"
  let refusal = $(%*{"choices": [{"message": {"content": "", "refusal": "no"}}]})
  doAssert parseAiResponse(refusal, @[1], @[]).error == "refused"
  doAssert not parseAiResponse("not json", @[1], @[]).ok
  doAssert not parseAiResponse(reply("""{"items":[]}"""), @[1], @[]).ok

block applying:
  var ss = @[story(10, "lead", 900), story(11, "follower", 800), story(12, "unrated", 700),
             story(13, "known lead", 600)]
  ss[3].aiDone = true
  ss[3].score = 600
  let o = AiOutcome(ok: true, ratings: @[
    AiRating(id: 1, category: "Tech", score: 8, summary: "s", headline: "h", storyRef: 0, contentType: CtAnalysis),
    AiRating(id: 2, category: "Tech", score: 5, storyRef: 1),
    AiRating(id: 3, category: "Tech", score: 4, storyRef: 1001)])
  # batch = stories 0,1,2 ; known context 1001 = story 3
  applyRatings(ss, @[0, 1, 2], o, @[3])
  doAssert ss[0].aiDone and ss[0].score == 800 and ss[0].ctype == CtAnalysis and ss[0].cat == "Tech"
  doAssert ss[1].lead == 10                               # folded into story 0
  doAssert ss[2].lead == 13                               # folded into the known lead
  doAssert ss[0].lead == 0

  var ss2 = @[story(1, "a"), story(2, "b")]
  applyRatings(ss2, @[0, 1], AiOutcome(ok: false, error: "boom"))
  doAssert ss2[0].aiTries == 1 and ss2[1].aiTries == 1 and not ss2[0].aiDone
  applyRatings(ss2, @[0, -1], AiOutcome(ok: true, ratings: @[AiRating(id: 1, score: 3, category: "X")]))
  doAssert ss2[0].aiDone and ss2[1].aiTries == 1          # vanished story (-1) is skipped safely

block ranking:
  let now = 100_000'i64
  proc near(a, b: float): bool = abs(a - b) < 0.001
  var s = story(1, "x", now - 600, cover = 1)
  s.aiDone = true
  s.score = 635                                           # AI score 6.35 (kept in hundredths)
  doAssert near(aiScore(s), 6.35)
  doAssert near(effScore(s, now), 6.35 + (1.0 - 600 / 21600))      # fresh: +1 fading to 0 at 6 h
  doAssert effInt(s, now) == 7
  s.t = now - 30 * 3600
  doAssert near(effScore(s, now), 6.35 - 0.5)             # older than 24 h: fading to -2 at 48 h
  doAssert effInt(s, now) == 6
  s.t = now - 60 * 3600
  doAssert near(effScore(s, now), 4.35)                   # -2 at most
  s.timeless = true
  doAssert near(effScore(s, now), 6.35)                   # timeless: no age penalty
  s.timeless = false
  s.t = now - 10 * 3600
  s.cover = 5
  doAssert near(effScore(s, now), 8.35) and effInt(s, now) == 8      # +2 for the sources (capped)
  s.ctype = CtBreaking
  doAssert near(effScore(s, now), 8.35) and effInt(s, now) == 8      # sources + breaking: bonuses together capped at +2
  s.t = now - 600
  doAssert near(effScore(s, now), 8.35)                   # ... also with the freshness bonus on top
  s.t = now - 30 * 3600
  doAssert near(effScore(s, now), 6.35 + 2.0 - 0.5)       # the staleness penalty is not capped away
  s.t = now - 10 * 3600
  s.ctype = CtRoundup
  doAssert near(effScore(s, now), 5.0)                    # roundups never exceed 5
  s.score = 1000
  s.ctype = CtAnalysis
  doAssert near(effScore(s, now), 12.0)                   # no clamp at 10: top stories keep their order
  doAssert effInt(s, now) == 10                           # the interface still shows 1..10
  # the fine value ranks stories that the interface shows with the same whole number
  var a = story(10, "a", now - 3600, cover = 1)
  var b = story(11, "b", now - 7200, cover = 1)
  for st in [addr a, addr b]:
    st[].aiDone = true
    st[].score = 600
  doAssert effInt(a, now) == effInt(b, now) and effScore(a, now) > effScore(b, now)
  b.score = 620
  doAssert effScore(b, now) > effScore(a, now)            # 0.20 more AI score outweighs one hour of freshness (0.17)
  var u = story(2, "unrated", now - 600, cover = 4)
  doAssert effScore(u, now) >= 1.0 and effScore(u, now) <= HeuristicMax.float   # heuristic stays below confident AI ratings
  doAssert effScore(story(3, "u", now - 600, cover = 1), now) <= effScore(u, now)

block hidden:
  var cfg = defaultAiCfg()
  var s = story(1, "Sport heute")
  doAssert not hiddenByAi(s, cfg, 2000)
  cfg.excluded = @["sport"]
  doAssert hiddenByAi(s, cfg, 2000)
  cfg.excluded = @[]
  s.aiDone = true
  s.score = 200
  s.ctype = CtSponsored
  doAssert hiddenByAi(s, cfg, 2000)
  s.ctype = CtStandard
  cfg.minScore = 5
  doAssert hiddenByAi(s, cfg, 1000 + 7200)
  s.score = 900
  doAssert not hiddenByAi(s, cfg, 1000 + 7200)

block decimals:
  let dec = parseAiResponse(reply("""{"items":[{"i":1,"c":"A","s":7.346},{"i":2,"c":"B","s":3}]}"""), @[1, 2], @[])
  doAssert dec.ok and dec.ratings[0].score == 7.35 and dec.ratings[1].score == 3.0   # two decimals kept
  var ds = @[story(1, "a"), story(2, "b")]
  applyRatings(ds, @[0, 1], dec)
  doAssert ds[0].score == 735 and ds[1].score == 300

block usage:
  doAssert fmtTok(0) == "0" and fmtTok(999) == "999"
  doAssert fmtTok(1000) == "1.0k" and fmtTok(1234) == "1.2k" and fmtTok(999_999) == "1.0M"
  doAssert fmtTok(1_500_000) == "1.5M"
  doAssert usageLine(0, 0, 0) == "in 0  out 0"
  doAssert usageLine(12_300, 0, 1200) == "in 12.3k  out 1.2k"
  doAssert usageLine(10_000, 6_400, 500) == "in 10.0k (64% cached)  out 500"
  doAssert usageLine(100, 500, 1) == "in 100 (100% cached)  out 1"   # never above 100 %

block providers:
  # nothing is built in: an empty config is unusable and says what is missing
  var c = defaultAiCfg()
  c.enabled = true
  doAssert c.baseUrl == "" and c.model == "" and c.api == "openai"
  doAssert aiProblem(c) == "no url" and not aiAvailable(c)
  c.baseUrl = "https://x.test/v1"
  doAssert aiProblem(c) == "no model"
  c.model = "m"
  doAssert aiProblem(c) == "no key"
  c.keyEnv = "SIGNALGRID_TEST_KEY_XYZ"
  putEnv("SIGNALGRID_TEST_KEY_XYZ", "")
  doAssert aiProblem(c) == "no key"
  putEnv("SIGNALGRID_TEST_KEY_XYZ", "k-env")
  doAssert effectiveKey(c) == "k-env" and aiAvailable(c)
  c.apiKey = "k-file"
  doAssert effectiveKey(c) == "k-file"                    # the file wins over the environment
  delEnv("SIGNALGRID_TEST_KEY_XYZ")

  # openai style: bearer token, structured-output modes
  let items = @[AiItem(id: 1, source: "S", age: "1 h ago", title: "T")]
  var o = c
  o.headers = @[("X-Title", "SignalGrid")]
  var (bearer, hdrs) = requestHeaders(o, "k1")
  doAssert bearer == "k1" and hdrs == @[("X-Title", "SignalGrid")]
  (bearer, hdrs) = requestHeaders(o, "none")
  doAssert bearer == ""                                    # local server: no credentials
  doAssert parseJson(buildRequestBody(items, @[], o))["response_format"]["type"].getStr == "json_schema"
  o.jsonMode = "object"
  doAssert parseJson(buildRequestBody(items, @[], o))["response_format"]["type"].getStr == "json_object"
  o.jsonMode = "none"
  doAssert not parseJson(buildRequestBody(items, @[], o)).hasKey("response_format")

  # anthropic style: x-api-key + version header, system prompt on top level, max_tokens required
  var a = c
  a.api = "anthropic"
  a.maxTokens = 2000
  (bearer, hdrs) = requestHeaders(a, "ak")
  doAssert bearer == "" and ("x-api-key", "ak") in hdrs and ("anthropic-version", "2023-06-01") in hdrs
  let ab = parseJson(buildRequestBody(items, @["Tech"], a))
  doAssert ab["max_tokens"].getInt == 2000 and ab["model"].getStr == "m"
  doAssert ab["system"].getStr.startsWith("Editor: prioritises headlines")
  doAssert ab["messages"].len == 1 and ab["messages"][0]["role"].getStr == "user"
  doAssert not ab.hasKey("response_format")
  doAssert "New:\n1|S1|1 h ago|T|" in ab["messages"][0]["content"].getStr

  let aresp = $(%*{"content": [{"type": "text", "text": "```json\n{\"items\":[{\"i\":1,\"c\":\"Tech\",\"s\":6}]}\n```"}],
                   "stop_reason": "end_turn",
                   "usage": {"input_tokens": 100, "cache_read_input_tokens": 400, "cache_creation_input_tokens": 0,
                             "output_tokens": 30}})
  let ar = parseAiResponse(aresp, @[1], @[])
  doAssert ar.ok and ar.ratings[0].score == 6
  doAssert ar.promptTokens == 500 and ar.cachedTokens == 400 and ar.completionTokens == 30
  doAssert parseAiResponse($(%*{"type": "error", "error": {"type": "authentication_error", "message": "invalid x-api-key"}}),
                           @[1], @[]).error == "invalid x-api-key"
  doAssert parseAiResponse($(%*{"content": [], "stop_reason": "refusal"}), @[1], @[]).error == "refused"

block misc:
  var uc = defaultAiCfg()
  uc.baseUrl = " https://x.test/v1/ "
  doAssert endpointUrl(uc) == "https://x.test/v1/chat/completions"
  uc.baseUrl = "https://x.test/v1/chat/completions"
  doAssert endpointUrl(uc) == "https://x.test/v1/chat/completions"     # full URL is kept
  uc.api = "anthropic"
  uc.baseUrl = "https://api.example.test/v1"
  doAssert endpointUrl(uc) == "https://api.example.test/v1/messages"
  doAssert cleanCategory("   ", @[]) == FallbackCategory
  doAssert cleanCategory("tECH", @["Tech"]) == "Tech"
  doAssert ageLabel(30) == "1 min ago" and ageLabel(7200) == "2 h ago" and ageLabel(86400) == "1 day ago"
  doAssert not aiAvailable(defaultAiCfg())                # disabled by default

block languagesAndKeywords:
  var cfg = defaultAiCfg()
  let auto = systemPrompt(cfg.lang, cfg.textLang, cfg.keywords)
  doAssert "language of the story's title" in auto and "{tlang}" notin auto and "@@" notin auto
  doAssert "category in English" in auto.toLowerAscii or "the category in English" in auto
  doAssert "\"w\":\"keywords" in auto
  doAssert "English" in systemPrompt("English", "German", true) and "in German" in systemPrompt("English", "German", true)
  let off = systemPrompt("English", "", false)
  doAssert "\"w\"" notin off and "@@" notin off
  cfg.keywords = false
  let body = parseJson(buildRequestBody(@[AiItem(id: 1, source: "S", age: "1 h ago", title: "T")], @[], cfg))
  doAssert body["response_format"]["json_schema"]["schema"]["properties"]["items"]["items"]["required"].len == 8
  doAssert cleanKeywords(" Merz, BUDGET ;germany, merz, a, b, c") == "merz, budget, germany, a"
  doAssert cleanKeywords("") == "" and cleanKeywords("x" .repeat(30)) == ""
  let o = parseAiResponse(reply("""{"items":[{"i":1,"c":"Tech","s":7,"u":"","r":0,"h":"","t":false,"k":"standard","w":"Merz, Budget"},
    {"i":2,"c":"Tech","s":5,"u":"","r":0,"h":"","t":false,"k":"standard"}]}"""), @[1, 2], @["tech"], @[])
  doAssert o.ok and o.ratings[0].keywords == "merz, budget" and o.ratings[1].keywords == ""
  var ss = @[story(1, "Merz verteidigt Haushalt"), story(2, "German government defends budget")]
  applyRatings(ss, @[0, 1], o)
  doAssert ss[0].kw == "merz, budget"

block crossLanguage:
  var de = story(1, "Merz verteidigt Haushalt", feed = 0)
  var en = story(2, "German government defends spending plan", feed = 1)
  var ss = @[de, en]
  recomputeCover(ss, 1000)
  doAssert ss[0].cover == 0 and ss[1].cover == 0          # no shared tokens: not recognised without keywords
  ss[0].kw = "merz, budget, germany"
  ss[1].kw = "merz, budget, germany"
  recomputeCover(ss, 1000)
  doAssert ss[0].cover == 2 and ss[1].cover == 2          # the language-neutral keywords meet
  doAssert related(ss, 0).len == 1

echo "test_ai: all passed"
